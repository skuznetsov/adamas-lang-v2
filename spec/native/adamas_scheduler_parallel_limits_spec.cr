require "../support/hosted_cleanup"

describe "hosted scheduler parallel private await limits" do
  {"debug", "release"}.each do |mode|
    it "counts a private scalar await after root and 63 parallel siblings in #{mode}" do
      # Park every sibling before the first private launch, so only
      # that launch can produce LIMIT.
      launches = "worker(gate)\n" * 63
      source = <<-ADM
      async def leaf(n : Int32) : Int32 no alloc
        n + 1
      end

      async def worker(gate : Channel(Int32)) : Int32 no alloc
        n = gate.receive
        scope do
          await leaf(n)
        end
      end

      fun saturated() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          #{launches}
          gate.send(7)
          0
        end
      end
      ADM
      client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct saturated_result out;
          return saturated(&out) != SATURATED_LIMIT || out.value || out.detail || out.cleanup;
      }
      C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [] of Int32)
    end

    it "reuses private await task credit after each loop scope closes in #{mode}" do
      source = <<-ADM
      async def leaf(n : Int32) : Int32 no alloc
        n + 1
      end

      async def worker(n : Int32) : Int32 no alloc
        scope do
          await leaf(n)
        end
      end

      fun reuse(rounds : Int32) : Int32 no alloc
        index = 0
        total = 0
        while index < rounds
          scope do
            task = worker(index)
            total = total + task.join
          end
          index = index + 1
        end
        total
      end
      ADM
      client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct reuse_result out;
          return reuse(96, &out) || out.value != 4656 || out.detail || out.cleanup;
      }
      C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [] of Int32)
    end

    it "preserves the later visible task ID across an interleaved private await in #{mode}" do
      source = <<-ADM
      async def leaf(n : Int32) : Int32 no alloc
        n + 1
      end

      async def worker(n : Int32) : Int32 no alloc
        scope do
          await leaf(n)
        end
      end

      fun visible_id() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          park = Channel(Int32).new
          worker(5)
          notifier = spawn do
            gate.send(1)
            0
          end
          gate.receive
          victim = spawn do
            park.receive
          end
          victim.cancel
          victim.join
        end
      end
      ADM
      client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct visible_id_result out;
          return visible_id(&out) != VISIBLE_ID_CANCELLED || out.value || out.detail != 4 || out.cleanup;
      }
      C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [] of Int32)
    end
  end
end
