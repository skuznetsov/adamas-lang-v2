require "../support/hosted_cleanup"

private alias SplitContract = AdamasV2::SpecSupport::HostedCleanup

private def split_source(body : String) : String
  <<-ADM
    fun check_fields(feed : BorrowedInt32) : Int32 no alloc
      buffer = StaticArray(UInt8, 16).uninitialized
      n = await feed.read_into(buffer)
      #{body}
      n
    end
    ADM
end

describe "borrowed field and line contracts" do
  {"debug", "release"}.each do |mode|
    it "resumes both cursors after compaction and observes cancellation and parse failures in #{mode}" do
      fixtures = File.join(__DIR__, "fixtures/hosted_scheduler")
      SplitContract.check(mode, "c", File.read(File.join(fixtures, "split_stream.adm")),
        File.read(File.join(fixtures, "split_stream.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(fixtures, "heap_observe.c"))
    end
  end

  it "treats NUL, 255 and LF as ordinary split separators and restores the outer binding" do
    source = <<-ADM
      fun octets(input : BorrowedBytes) : Int32 no alloc
        count = 0
        input.slice.split(0_u8).each do |part|
          part.split(255_u8).each do |byte_run|
            byte_run.split(10_u8).each do |field|
              count = count * 10 + field.size + 1
            end
          end
          count += part.size
        end
        count
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          const uint8_t data[] = {13, 10, 255, 0, 0};
          struct octets_result r;
          return octets(data, sizeof(data), &r) || r.value != 21411 || r.detail || r.cleanup;
      }
      C
    SplitContract.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "propagates field-relative errors from an imported helper with nested loop exits" do
    source = <<-ADM
      import "./rows"
      fun total(input : BorrowedBytes) : Int32 no alloc
        match decode(input.slice(1))
        when ok(n) then n
        when ParseError::Invalid(i) then 0 - 100 - i
        else -1
        end
      end
      ADM
    rows = <<-ADM
      export def decode(bytes : Slice(UInt8)) : Int32 fails ParseError no alloc
        total = 0
        bytes.lines.each do |line|
          line.split(44_u8).each do |field|
            if field.size == 0
              next
            end
            if field[0] == 35
              break
            end
            if field[0] == 33
              return total
            end
            total += try parse_int(field)
          end
        end
        total
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <string.h>
      static int check(const char *text, int expected) {
          struct total_result r;
          return total((const uint8_t *)text, (int)strlen(text), &r) || r.value != expected || r.detail || r.cleanup;
      }
      int main(void) {
          return check("=,1,,2,#,bad\\r\\n3,!,bad", 6) || check("=1,234x,!", -103);
      }
      C
    SplitContract.check("release", "c", source, client, modules: {"rows.adm" => rows}, scheduler_selectors: [] of Int32)
  end

  it "keeps an owned prefix borrowed across a yield and permits release after the loop" do
    source = <<-ADM
      fun measure() : Int32
        match "one,two,".encode
        when ok(buffer)
          count = 0
          buffer.slice.split(44_u8).each do |field|
            yield_now()
            count += field.size + 1
          end
          buffer.release
          count
        else -1
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct measure_result r;
          return measure(&r) || r.value != 9 || r.detail || r.cleanup;
      }
      C
    SplitContract.check("release", "c", source, client)
    {"buffer.release", "moved = buffer.move"}.each do |body|
      SplitContract.refuse_descriptor(source.sub("yield_now()", body), "while a byte slice is borrowed")
    end
    SplitContract.refuse_descriptor(source.sub(": Int32\n", ": Int32 no alloc\n"), "allocates a ByteBuffer", "NoAllocUnproven")
  end

  {
    {"field = buffer.slice", "read-only"},
    {"return field", "cannot escape"},
    {"field[0] = 0", "read-only"},
    {"task = spawn do\nfield.size\nend\ntask.join", "cannot be captured"},
    {"ch = Channel(Int32).new(1)\nch.send(field)", "cannot escape"},
    {"await feed.read_into(buffer)", "while a byte slice is borrowed"},
    {"match format_into(buffer, 1)\nwhen ok(k) then k\nelse -1\nend", "while a byte slice is borrowed"},
  }.each do |body, reason|
    it "refuses #{body.lines.first} during a loan" do
      SplitContract.refuse_descriptor(split_source("buffer.slice.lines.each do |field|\n#{body}\nend"), reason)
    end
  end

  {
    {"buffer.slice.split(1)", "expected UInt8"},
    {"buffer.slice.split(1_u8, 2_u8)", "one UInt8 separator"},
    {"buffer.slice.split(await feed.read_into(buffer))", "while a byte slice is borrowed"},
    {"buffer.slice.lines(1)", "lines takes no arguments"},
    {"n.lines", "expected a borrowed Slice(UInt8)"},
  }.each do |operation, reason|
    it "checks the receiver and arguments of #{operation}" do
      SplitContract.refuse_descriptor(split_source("#{operation}.each do |v|\nn += v.size\nend"), reason)
    end
  end

  it "rejects escaping iterators, bad block shapes and suspended synchronous bodies" do
    SplitContract.refuse_descriptor(split_source("it = buffer.slice.split(0_u8)"), "immediate each block")
    SplitContract.refuse_descriptor(split_source("buffer.slice.lines.each do |a, b|\nn += 1\nend"), "one byte slice parameter")
    SplitContract.refuse_descriptor(split_source("buffer.slice.lines.each(1) do |a|\nn += 1\nend"), "no arguments")
    helper = <<-ADM
      def unused(bytes : Slice(UInt8)) : Int32 no alloc
        bytes.lines.each do |line|
          yield_now()
        end
        0
      end
      ADM
    SplitContract.refuse_descriptor(helper + "\n" + split_source("n += 1"), "cannot perform scheduler operations")
  end
end
