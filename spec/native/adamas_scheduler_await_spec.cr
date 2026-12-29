require "../support/hosted_cleanup"

private AWAIT_WORKER = <<-ADM
  enum FetchError
    Bad(code : Int32)
  end

  def fetch(code : Int32) : Int32 fails FetchError no alloc
    if code < 0
      fail => FetchError::Bad(code)
    end
    code
  end
  ADM

describe "await on scheduled tasks" do
  {"debug", "release"}.each do |mode|
    it "overlaps two launches, repeats a wait and forwards a typed result in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "awaiting.adm")),
        File.read(File.join(path, "awaiting.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "observes the same errors, cancellation, overflow and slot reuse as join" do
    path = File.join(__DIR__, "fixtures/hosted_scheduler/typed_join")
    source = File.read("#{path}.adm").gsub(/\b(\w+)\.join\b/) { |_, m| "await(#{m[1]})" }
    source.should_not contain(".join")
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, File.read("#{path}.c"),
      scheduler_selectors: [] of Int32)
  end

  it "releases a moved writer before resuming either arm of match await" do
    path = File.join(__DIR__, "fixtures/hosted_scheduler/typed_pipe")
    source = File.read("#{path}.adm").sub("match job.join", "match await job")
    source.should contain("match await job")
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, File.read("#{path}.c"),
      scheduler_selectors: [362, 369, 396, 397, 399, 406, 417])
  end

  it "receives the handle once even when observing it requires another suspension" do
    source = <<-ADM
      #{AWAIT_WORKER.sub("if code < 0", "sleep_ms(3)\n  if code < 0")}
      fun receive_once(code : Int32) : Int32 no alloc
        scope do
          handles = Channel(Task(FetchError)).new
          sender = spawn do
            job = spawn fetch(code)
            handles.send(job)
          end
          match await handles.receive
          when ok(n) then n + 1
          when FetchError::Bad(e) then e
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct receive_once_replay_plan plan = {0};
          struct receive_once_replay_result out;
          if (receive_once_replay(41, &plan, &out) || out.value != 42 || out.cleanup || plan.elapsed_ms != 3) return 1;
          if (receive_once_replay(-73, &plan, &out) || out.value != -73 || out.cleanup || plan.elapsed_ms != 3) return 2;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "propagates either the original failure or a nested try await inside then" do
    source = <<-ADM
      #{AWAIT_WORKER}
      fun chain(code : Int32) : Int32 no alloc
        scope do
          job = spawn fetch(code)
          chained = job.then do |value|
            n = try (await spawn fetch(value - 1))
            n + 2
          end
          match await chained
          when ok(n) then n
          when FetchError::Bad(e) then e
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct chain_result out;
          if (chain(41, &out) || out.value != 42 || out.cleanup) return 1;
          if (chain(0, &out) || out.value != -1 || out.cleanup) return 2;
          if (chain(-73, &out) || out.value != -73 || out.cleanup) return 3;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "uses the ordinary call precedence in arithmetic and can await a continuation" do
    source = <<-ADM
      fun compose() : Int32 no alloc
        scope do
          a = spawn do
            21
          end
          b = a.then { |n| n - 1 }
          last = await a.then { |n| n - 20 }
          (await a) + await(b) + last
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct compose_result out;
          return compose(&out) || out.value != 42 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "preserves a worker and a local named await" do
    source = <<-ADM
      def await(n : Int32) : Int32 no alloc
        n + 1
      end
      fun ordinary() : Int32 no alloc
        task = spawn await(40)
        await = 1
        task.join + await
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
    {"await()", "exactly one task"},
    {"await(a, a)", "exactly one task"},
    {"await 41", "requires a task handle"},
    {"await a.join", "requires a task handle"},
    {"await a + 1", "arithmetic requires Int32"},
    {"a.await", "invalid scheduled receiver"},
    {"try await a", "requires a fallible join"},
    {"await job", "a fallible await requires match or try"},
    {"scope do\n await job.then { |v| v + 1 }\nend", "a fallible await requires match or try"},
    {"try await job", "enclosing fallible worker"},
    {"match await job\nwhen ok(n) then n\nend", "non-exhaustive"},
    {"match await job\nwhen ok(n) if await(a) > 0 then n\nelse 0\nend", "guard must be pure"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} (#{reason}) before publication" do
      source = "#{AWAIT_WORKER}\na = spawn do\n 1\nend\njob = spawn fetch(41)\n#{body}\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "rejects propagation into a different nominal error domain" do
    source = <<-ADM
      #{AWAIT_WORKER}
      enum Other
        Bad(code : Int32)
      end
      def wrong() : Int32 fails Other no alloc
        job = spawn fetch(-1)
        try await job
      end
      yield_now()
      0
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "expected Other")
  end

  it "checks the operand and even a recovery arm that never executes" do
    {"await(opaque())", "match await job\nwhen ok(n) then n\nelse opaque()\nend"}.each do |body|
      source = "#{AWAIT_WORKER}\njob = spawn fetch(41)\n#{body}\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
    end
  end

  it "does not reinterpret a shadowed ordinary call as a join" do
    source = <<-ADM
      def await(job : Task) : Int32 no alloc
        job.join
      end
      job = spawn do
        42
      end
      await(job)
      ADM
    export = <<-ADM
      fun await() : Int32 no alloc
        job = spawn do
          42
        end
        await(job)
      end
      ADM
    {source, export}.each do |program|
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(program, "unverified expression 'await'", "NoAllocUnproven")
    end
  end
end
