require "../support/hosted_cleanup"

private ASYNC_FETCH = <<-ADM
  enum FetchError
    Bad(code : Int32)
  end

  async def fetch(value : Int32, delay : Int32) : Int32 fails FetchError no alloc
    sleep_ms(delay)
    if value < 0
      fail => FetchError::Bad(value)
    end
    value
  end
  ADM

describe "scoped Adamas async workers" do
  {"debug", "release"}.each do |mode|
    it "processes overlapping regions while a completion handler awaits a producer in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "regions.adm")),
        File.read(File.join(path, "regions.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "matches explicit spawn for serial and overlapping starts, typed propagation and repeated waits" do
    path = File.join(__DIR__, "fixtures/hosted_scheduler")
    source = File.read(File.join(path, "awaiting.adm")).gsub("\ndef ", "\nasync def ").gsub("= spawn ", "= ")
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source,
      File.read(File.join(path, "awaiting.c")), scheduler_selectors: [] of Int32,
      replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
  end

  it "composes first success, then, try await, completion order and input order in one tree" do
    source = <<-ADM
      #{ASYNC_FETCH}
      async def fastest() : Int32 fails FetchError no alloc
        scope do
          miss = fetch(-9, 1)
          hit = fetch(40, 4)
          slow = fetch(99, 30)
          try Task.first_success(miss, hit, slow)
        end
      end
      fun compose_async() : Int32 no alloc
        scope do
          updates = Channel(Int32).new(1)
          first = fastest()
          chained = first.then do |value|
            scope do
              number = try await fetch(value + 2, 1)
              updates.send(number)
              number
            end
          end
          failure = fetch(-7, 2)
          pending = Task.as_completed({chained, failure})
          trace = 0
          listen do
            on completed(pending) do |index, result|
              trace = trace * 10 + index + 1
              match result
              when ok(n) then
                if n != 42
                  return -1
                end
              when FetchError::Bad(code) then
                if code != -7
                  return -2
                end
              when cancelled then return -3
              end
            end
          end
          if updates.receive != 42
            return -6
          end
          rows = Task.all_settled({chained, failure})
          match rows[0]
          when ok(n) then trace = trace * 100 + n
          else return -4
          end
          match rows[1]
          when ok then -5
          when FetchError::Bad(code) then trace - code
          when cancelled then -7
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct compose_async_replay_plan p = {0};
          struct compose_async_replay_result out;
          return compose_async_replay(&p, &out) || out.value != 2149 || out.cleanup || p.elapsed_ms != 5;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "cancels a pending sibling on try but does not erase an already unobserved failure" do
    source = <<-ADM
      #{ASYNC_FETCH}
      async def forward(delay : Int32) : Int32 fails FetchError no alloc
        scope do
          sibling = fetch(-1, delay)
          try await fetch(-2, 2)
        end
      end
      fun forward_error(delay : Int32) : Int32 no alloc
        scope do
          match await forward(delay)
          when ok(n) then n
          when FetchError::Bad(code) then code
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct forward_error_replay_plan p = {0};
          struct forward_error_replay_result out;
          if (forward_error_replay(8, &p, &out) || out.value != -2 || p.elapsed_ms != 2 || out.cleanup) return 1;
          return forward_error_replay(1, &p, &out) != FORWARD_ERROR_REPLAY_INVALID ||
                 out.detail != 2 || out.value || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "keeps a first operand alive across try await and cancels its reader on propagation" do
    source = <<-ADM
      #{ASYNC_FETCH}
      async def read_byte(fd : BorrowedInt32) : Int32 no alloc
        fd.await_bytes(1)
      end
      async def combine(job : Task, offset : Int32) : Int32 no alloc
        (await job) + offset
      end
      async def prepare(fd : BorrowedInt32, code : Int32) : Int32 fails FetchError no alloc
        scope do
          pair = combine(read_byte(fd), try await fetch(code, 1))
          await pair
        end
      end
      fun operands(fd : BorrowedInt32, code : Int32) : Int32 no alloc
        scope do
          match await prepare(fd, code)
          when ok(n) then n
          when FetchError::Bad(err) then err
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct operands_replay_plan p = {0};
          struct operands_replay_result out;
          p.count = 1;
          p.events[0] = (struct operands_replay_event){3, 0, OPERANDS_REPLAY_READ, 40};
          if (operands_replay(2, &p, &out) || out.value != 42 || out.cleanup ||
              p.elapsed_ms != 3 || p.consumed != 1 || p.closed != 1) return 1;
          if (operands_replay(-7, &p, &out) || out.value != -7 || out.cleanup ||
              p.elapsed_ms != 1 || p.consumed || p.closed != 1) return 2;
          p.events[0].at_ms = 0;
          return operands_replay(-7, &p, &out) || out.value != -7 || out.cleanup ||
                 p.elapsed_ms != 1 || p.consumed != 1 || p.closed != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "keeps completed children until their scope closes and respects the 64 task limit" do
    source = <<-ADM
      async def one() : Int32 no alloc
        1
      end
      fun capacity(count : Int32) : Int32 no alloc
        scope do
          total = 0
          while total < count
            total += await one()
          end
          total
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct capacity_result out;
          if (capacity(63, &out) || out.value != 63 || out.cleanup) return 1;
          return capacity(64, &out) != CAPACITY_LIMIT || out.value || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "keeps ordinary identifiers and explicit workers named async" do
    source = <<-ADM
      def async(n : Int32) : Int32 no alloc
        n + 1
      end
      fun ordinary() : Int32 no alloc
        job = spawn async(40)
        async = 1
        job.join + async
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct ordinary_result out;
          return ordinary(&out) || out.value != 42 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  {
    {"job = work(1)", "requires an enclosing task scope"},
    {"await work(1)", "requires an enclosing task scope"},
    {"scope do\n spawn work(1)\nend", "already starts a task"},
    {"scope do\n job = work()\nend", "parentheses and matching arguments"},
    {"scope do\n job = work 1\nend", "parentheses and matching arguments"},
    {"scope do\n job = work(1)\n scope do\n job = work(2)\n end\nend", "outside its task scope"},
    {"scope do\n job = work(1)\n job + 1\nend", "arithmetic requires Int32"},
    {"scope do\n job = spawn do\n await work(1)\n end\nend", "requires an enclosing task scope"},
  }.each do |body, reason|
    it "rejects #{body.strip.gsub("\n", " ")} with #{reason}" do
      source = "async def work(value : Int32) : Int32 no alloc\n value\nend\n#{body}\n0\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "keeps the worker's failure domain and rejects discarded errors" do
    {"fetch(42, 0)" => "cannot be discarded", "await fetch(42, 0)" => "requires match or try"}.each do |body, reason|
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor("#{ASYNC_FETCH}\nscope do\n #{body}\nend\n0", reason)
    end
  end

  it "refuses a second or conditional descriptor transfer" do
    source = <<-ADM
      async def reader(fd : BorrowedInt32) : Int32 no alloc
        fd.await_bytes(1)
      end
      fun transfer(fd : BorrowedInt32) : Int32 no alloc
        scope do
          child = reader(fd)
          fd.await_bytes(1)
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "moved descriptor")
    listener = source.sub("child = reader(fd)", "listen do\n on readable(fd) do\n child = reader(fd)\n break\n end\n end")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(listener, "unconditional spawn")
  end

  it "checks uncalled workers, direct operands and dormant handlers before publication" do
    worker = "async def work(n : Int32) : Int32 no alloc\n n\nend\n"
    {worker.sub("\n n\n", "\n opaque()\n") + "0",
     worker + "scope do\n job = work(opaque())\nend\n0",
     worker + "scope do\n listen do\n on after_ms(1) do\n break\n end\n on after_ms(2) do\n job = work(opaque())\n end\n end\nend\n0"}.each do |source|
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
    end
  end

  it "cannot fall back to synchronous scalar lowering for an incompatible restriction" do
    source = "async def work() : Int32 no raise\n 42\nend\nwork()"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "async def requires", "UnsupportedSyntax")
  end
end
