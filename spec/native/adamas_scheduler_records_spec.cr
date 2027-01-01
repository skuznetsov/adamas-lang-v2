require "../support/hosted_cleanup"

private alias RecordsContract = AdamasV2::SpecSupport::HostedCleanup
private RECORD_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def records_program : String
  <<-ADM
    async def count_lines(feed : BorrowedInt32) : Int32 fails RecordError
      buffer = StaticArray(UInt8, 8).uninitialized
      count = 0
      try await feed.each_line(buffer) do |line|
        count += line.size
      end
      count
    end

    fun records(feed : BorrowedInt32) : Int32
      scope do
        match await count_lines(feed)
        when ok(n) then n
        when RecordError::TooLong(limit) then 0 - limit
        when RecordError::Failed(code, got) then 0 - code - got
        end
      end
    end
    ADM
end

describe "bounded streaming records" do
  {"debug", "release"}.each do |mode|
    {1, 5}.each do |capacity|
      it "matches a whole-input oracle on pipes and replay partitions at capacity #{capacity} in #{mode}" do
        source = File.read(File.join(RECORD_FIXTURES, "record_stream.adm")).sub("UInt8, 5", "UInt8, #{capacity}")
        client = File.read(File.join(RECORD_FIXTURES, "record_stream.c")).sub("#define CAPACITY 5", "#define CAPACITY #{capacity}")
        RecordsContract.check(mode, "c", source, client, scheduler_selectors: [] of Int32,
          replay: true, compare_native: true, interposer: File.join(RECORD_FIXTURES, "heap_observe.c"))
      end
    end

    it "keeps partial input and yielded records valid across relocation and cancellation in #{mode}" do
      RecordsContract.check(mode, "c", File.read(File.join(RECORD_FIXTURES, "record_resume.adm")),
        File.read(File.join(RECORD_FIXTURES, "record_resume.c")), scheduler_selectors: [] of Int32,
        replay: true, interposer: File.join(RECORD_FIXTURES, "heap_observe.c"))
    end
  end

  {
    {"return line", "cannot escape"},
    {"line = buffer.slice", "read-only"},
    {"line[0] = 1", "read-only"},
    {"ch = Channel(Int32).new(1)\nch.send(line)", "cannot escape"},
    {"task = spawn do\nline.size\nend\ntask.join", "cannot be captured"},
    {"await feed.read_into(buffer)", "while a byte slice is borrowed"},
    {"feed.await_bytes(1)", "cannot read the descriptor"},
    {"count += buffer.size", "reserved read buffer"},
    {"count += buffer.slice.size", "reserved read buffer"},
    {"try await feed.each_line(buffer) do |part|\ncount += part.size\nend", "while a byte slice is borrowed"},
  }.each do |body, reason|
    it "refuses #{body.lines.first} while a record is live" do
      RecordsContract.refuse_descriptor(records_program.sub("count += line.size", body), reason)
    end
  end

  it "refuses a view of the old prefix used after the loop" do
    source = records_program.sub("count = 0", "held = buffer.slice\ncount = 0").sub("\n  count\n", "\n  count + held.size\n")
    RecordsContract.refuse_descriptor(source, "while a byte slice is borrowed")
  end

  {
    {"try await", "await", "try await statement"},
    {"try await", "try", "try await statement"},
    {"each_line(buffer)", "each_line(buffer, 1)", "one fixed read buffer"},
    {"each_line(buffer)", "each_record(buffer)", "a UInt8 separator"},
    {"each_line(buffer)", "each_record(buffer, 10)", "expected UInt8"},
    {"each_line(buffer)", "each_line(buffer.slice)", "one fixed read buffer"},
    {"|line|", "|line, extra|", "one byte slice parameter"},
  }.each do |from, to, reason|
    it "checks the record loop when replacing #{from} with #{to}" do
      RecordsContract.refuse_descriptor(records_program.sub(from, to), reason)
    end
  end

  {4096, 16384}.each do |capacity|
    it "compacts an overlapping suffix and accepts a full #{capacity}-byte record before CRLF" do
      source = records_program.sub("UInt8, 8", "UInt8, #{capacity}").sub("fails RecordError", "fails RecordError no alloc")
        .sub(" : Int32\n  scope", " : Int32 no alloc\n  scope")
        .sub("count += line.size", "count += line.size + line[0] + line[line.size - 1]")
      client = <<-'C'
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <string.h>
      #include <sys/socket.h>
      #include <unistd.h>
      #define CAPACITY 4096
      int main(void) {
          alarm(10);
          int fds[2], room = 65536;
          unsigned char bytes[CAPACITY + 5];
          memset(bytes, 'a', sizeof(bytes));
          bytes[1] = '\n';
          bytes[2] = 'b';
          bytes[CAPACITY + 1] = 'c';
          bytes[CAPACITY + 2] = '\r';
          bytes[CAPACITY + 3] = '\n';
          bytes[CAPACITY + 4] = 'd';
          if (socketpair(AF_UNIX, SOCK_STREAM, 0, fds) ||
              setsockopt(fds[1], SOL_SOCKET, SO_SNDBUF, &room, sizeof(room)) ||
              setsockopt(fds[0], SOL_SOCKET, SO_RCVBUF, &room, sizeof(room)) ||
              fcntl(fds[0], F_SETFL, O_NONBLOCK) || fcntl(fds[1], F_SETFL, O_NONBLOCK) ||
              write(fds[1], bytes, sizeof(bytes)) != (ssize_t)sizeof(bytes) || close(fds[1])) return 1;
          struct records_result out = {0};
          int expected = 1 + 2 * 'a' + CAPACITY + 'b' + 'c' + 1 + 2 * 'd';
          return records(&fds[0], &out) || fds[0] != -1 || out.value != expected || out.detail || out.cleanup;
      }
      C
      RecordsContract.check("release", "c", source, client.sub("#define CAPACITY 4096", "#define CAPACITY #{capacity}"))
    end
  end

  it "requires a fallible worker and the intrinsic error domain" do
    source = records_program.sub("fails RecordError", "").sub(/match await count_lines\(feed\).*?end/m, "await count_lines(feed)")
    RecordsContract.refuse_descriptor(source, "try requires an enclosing fallible worker")
    RecordsContract.refuse_descriptor("enum RecordError\nTooLong(limit : Int32)\nFailed(code : Int32, got : Int32)\nend\n" + records_program, "built-in RecordError")
  end

  it "snapshots the separator and clears the prefix only on an exit through the containing scope" do
    source = <<-ADM
      async def decode(feed : BorrowedInt32) : Int32 fails RecordError no alloc
        buffer = StaticArray(UInt8, 8).uninitialized
        separator = 255_u8
        count = 0
        scope do
          try await feed.each_record(buffer, separator) do |line|
            separator = 0_u8
            scope do
              scope.cancel
            end
            count = count * 10 + line[0] * line.size
            if count == 12
              scope.cancel
            end
          end
        end
        count + buffer.size * 100
      end
      fun records(feed : BorrowedInt32) : Int32 no alloc
        scope do
          match await decode(feed)
          when ok(result) then result
          else -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct records_replay_plan p = {0};
          struct records_replay_result out = {0};
          int bytes[] = {1, 255, 2, 255, 3, 0, 4};
          for (int i = 0; i < 7; ++i)
              p.events[p.count++] = (struct records_replay_event){0, 0, RECORDS_REPLAY_READ, bytes[i]};
          return records_replay(&p, &out) || out.value != 12 || out.detail || out.cleanup ||
                 p.closed != 1 || p.consumed != 127;
      }
      C
    RecordsContract.check("release", "c", source, client, scheduler_selectors: [] of Int32, replay: true)
  end
end
