require "../support/hosted_cleanup"

private G6E_LOAN_IO_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "G6e byte buffer loans across scheduler I/O" do
  it "ends a named view after write_all and refills the same no alloc buffer" do
    source = <<-ADM
      fun refill_after_write(feed : BorrowedInt32, sink : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4).uninitialized
        original = await feed.read_into(buffer, 3)
        if original != 3
          return -1
        end
        view = buffer.slice(0, original)
        sent = 0
        match await sink.write_all(view)
        when ok(count) then sent = count
        when WriteError::Failed(code, count) then return -10000 + code * 10 + count
        end
        fresh = await feed.read_into(buffer, 3)
        if fresh != 3
          return -2
        end
        if sent != original
          return -3
        end
        sent * 1000000 + fresh * 10000 + buffer[0] * 100 + buffer[1]
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <stdint.h>
      #include <string.h>
      #include <unistd.h>
      extern uint64_t heap_observed_allocations(void), heap_observed_releases(void);
      int main(void) {
        int input[2], output[2];
        static const unsigned char bytes[] = {0x80, 0xff, 0x01, 0xa2, 0xc3, 0x7e};
        if (pipe(input) || pipe(output) || fcntl(input[0], F_SETFL, O_NONBLOCK) ||
            fcntl(output[1], F_SETFL, O_NONBLOCK) ||
            write(input[1], bytes, sizeof(bytes)) != (ssize_t)sizeof(bytes) || close(input[1])) return 1;
        int32_t feed = input[0], sink = output[1];
        struct refill_after_write_result out = {0};
        uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
        if (refill_after_write(&feed, &sink, &out) || feed != -1 || sink != -1 ||
            out.value != 3046395 || out.detail || out.cleanup) return 2;
        if (heap_observed_allocations() != allocations || heap_observed_releases() != releases) return 3;
        unsigned char written[4] = {0};
        if (read(output[0], written, sizeof(written)) != 3 || memcmp(written, bytes, 3) ||
            read(output[0], written, 1) != 0 || close(output[0])) return 4;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [362, 369, 396, 397, 399, 406, 417],
      interposer: File.join(G6E_LOAN_IO_FIXTURES, "heap_observe.c"))
  end

  it "refuses reading the named view after refilling its buffer" do
    source = <<-ADM
      fun stale_after_refill(feed : BorrowedInt32, sink : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4).uninitialized
        n = await feed.read_into(buffer, 3)
        view = buffer.slice(0, n)
        match await sink.write_all(view)
        when ok(sent) then
          fresh = await feed.read_into(buffer, 3)
          view[0] + fresh
        when WriteError::Failed(code, sent) then code + sent
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source,
      "while a byte slice is borrowed")
  end

  {
    "later argument" => "decode(view, await feed.read_into(buffer))",
    "subslice bound" => "decode(view.slice(await feed.read_into(buffer)), 0)",
    "read limit"     => "await feed.read_into(buffer, view[0])",
    "short circuit"  => "if (await feed.read_into(buffer)) > 0 && view[0] == 65\nreturn 1\nend\n0",
  }.each do |operand, body|
    it "protects the named slice during evaluation of the #{operand}" do
      source = <<-ADM
        def decode(v : Bytes, i : Int32) : Int32 no alloc
          v[i]
        end
        fun invalid_refill(feed : BorrowedInt32) : Int32 no alloc
          buffer = StaticArray(UInt8, 4).uninitialized
          n = await feed.read_into(buffer)
          view = buffer.slice(0, n)
          #{body}
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source,
        "while a byte slice is borrowed")
    end
  end

  it "refuses a view used by a suspending read_into limit" do
    source = <<-ADM
      async def write_count(feed : BorrowedInt32, sink : BorrowedInt32) : Int32 fails WriteError no alloc
        buffer = StaticArray(UInt8, 4).uninitialized
        n = await feed.read_into(buffer, 3)
        view = buffer.slice(0, n)
        await feed.read_into(buffer, try await sink.write_all(view))
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source,
      "while a byte slice is borrowed")
  end
end
