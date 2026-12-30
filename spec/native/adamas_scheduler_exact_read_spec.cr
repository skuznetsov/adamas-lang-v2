require "../support/hosted_cleanup"

private EXACT_READ_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def exact_source(body : String, helper = "") : String
  <<-ADM
    #{helper}
    fun receive_exact(feed : BorrowedInt32) : Int32 no alloc
      buffer = StaticArray(UInt8, 4).uninitialized
      #{body}
    end
    ADM
end

describe "typed exact descriptor input" do
  {"debug", "release"}.each do |mode|
    {"exact_prefix", "exact_regions", "exact_observation", "exact_compact"}.each do |fixture|
      it "runs #{fixture} in #{mode} with the heap observer" do
        source = "#{fixture}.adm"
        if fixture == "exact_compact"
          source = "exact_compact/main.adm"
          modules = %w(worker.adm types.adm).to_h { |name| {name, File.read(File.join(EXACT_READ_FIXTURES, fixture, name))} }
        end
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
          File.read(File.join(EXACT_READ_FIXTURES, source)),
          File.read(File.join(EXACT_READ_FIXTURES, "#{fixture}.c")),
          scheduler_selectors: [] of Int32, replay: true, compare_native: true, modules: modules,
          interposer: File.join(EXACT_READ_FIXTURES, "heap_observe.c"))
      end
    end
  end

  it "keeps legacy SHORT run-wide in either order of a shared poll batch" do
    source = <<-ADM
      async def transfer(feed : BorrowedInt32, kind : Int32) : Int32 no alloc
        buffer = StaticArray(UInt8, 2).uninitialized
        if kind == 0
          match await feed.read_exactly_into(buffer, 2)
          when ok(n) then n
          when ExactReadError::Failed(code, got) then code + got
          else -1
          end
        else
          feed.await_bytes(2)
        end
      end

      fun mixed_read(a : BorrowedInt32, b : BorrowedInt32, slot : Int32) : Int32 no alloc
        scope do
          left = transfer(a, slot)
          right = transfer(b, 1 - slot)
          x = await left
          y = await right
          x + y
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      int main(void) {
        for (int slot = 0; slot < 2; ++slot) {
          struct mixed_read_replay_plan p = {0};
          struct mixed_read_replay_result out = {0};
          p.events[0] = (struct mixed_read_replay_event){1, 1-slot, MIXED_READ_REPLAY_READ, 7};
          p.events[1] = (struct mixed_read_replay_event){2, slot, MIXED_READ_REPLAY_READ_ERROR, EIO};
          p.events[2] = (struct mixed_read_replay_event){2, 1-slot, MIXED_READ_REPLAY_EOF, 0};
          p.count = 3;
          int status = mixed_read_replay(slot, &p, &out);
          if (status != MIXED_READ_REPLAY_SHORT || out.detail != 1 || out.value || out.cleanup) return 1;
          /* A prior SHORT stops the batch before the typed transfer. If
           * it comes second, the queued handler must never dispatch. */
          if (p.elapsed_ms != 2 || p.closed != 3 || p.consumed != (slot ? 5u : 7u)) return 2;
          for (int i = 0; i < p.steps; ++i)
            if (p.trace[i].at_ms >= 2) return 3;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  read = "await feed.read_exactly_into(buffer, 2)"
  handled = "match #{read}\nwhen ok(n) then n\nelse 0\nend"
  {
    {read, "read_exactly_into requires match or try"},
    {"try #{read}", "try requires an enclosing fallible worker"},
    {handled.sub("buffer, 2", "buffer"), "task-local byte buffer and Int32 count"},
    {handled.sub("buffer, 2", "2, 2"), "task-local byte buffer and Int32 count"},
    {handled.sub("buffer, 2", "buffer, true"), "expected Int32"},
    {"view = buffer.slice\n#{handled}\nview.size", "while a byte slice is borrowed"},
    {handled.sub("else 0\n", ""), "non-exhaustive scheduled match"},
    {handled.sub("else 0", "when ExactReadError::Failed(n) then n\nelse 0"), "wrong payload count"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} (#{reason})" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(exact_source(body), reason)
    end
  end

  it "rechecks the descriptor after a suspending count operand" do
    helper = <<-ADM
      async def move_feed(feed : BorrowedInt32) : Int32 no alloc
        feed.await_bytes(1)
        2
      end
      ADM
    body = handled.sub("buffer, 2", "buffer, await move_feed(feed)")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(exact_source("scope do\n#{body}\nend", helper),
      "a moved descriptor cannot be used again")
  end

  it "refuses a user-defined lookalike even when the layout agrees" do
    lookalike = <<-ADM
      enum ExactReadError
        End
        Truncated(got : Int32)
        Failed(code : Int32, got : Int32)
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(exact_source(handled, lookalike),
      "requires the built-in ExactReadError")
  end

  it "checks effects on the transport failure path" do
    body = handled.sub("else 0", "when ExactReadError::Failed(code, got) then opaque()\nelse 0")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(exact_source(body), "opaque", "NoAllocUnproven")
  end
end
