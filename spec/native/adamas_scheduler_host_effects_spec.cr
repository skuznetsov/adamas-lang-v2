require "../support/hosted_cleanup"
require "../../src/adamas_v2/native/scheduler/host_effects"

private HOST_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "protected no alloc scheduler calls on Darwin" do
  %w(f r w x).each do |name|
    it "rejects the #{name.upcase}_OK macro collision before publication" do
      source = "fun #{name}() : Int32 no alloc\n sleep_ms(1)\n 42\nend\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source,
        "identifier '#{name.upcase}_OK' that expands to a macro", "UnsupportedSyntax")
    end
  end

  {"debug", "release"}.each do |mode|
    timer = %w(___error _clock_gettime_nsec_np _poll)
    read = %w(___error _close _fcntl _poll _read)
    timed_read = read + %w(_clock_gettime_nsec_np)
    {
      "expiry" => timer, "timeouts" => timer, "deadlines" => timer,
      "direct" => read, "admission" => read, "typed_race" => timed_read,
      "events" => timed_read, "cancel" => timed_read,
      "writing" => read + %w(_write), "heap_probe" => timed_read + %w(_write),
      "pressure" => timer + %w(_close _fcntl _write),
    }.each do |name, imports|
      it "limits imports and runs #{name} in #{mode}" do
        source = File.read(File.join(HOST_FIXTURES, "#{name}.adm"))
        source = source.sub(/fun [^\n]+ : Int32\n/) { |line| line.chomp + " no alloc\n" }
        source.should contain("no alloc")
        client_name = name == "typed_race" ? "race" : name
        client = File.read(File.join(HOST_FIXTURES, "#{client_name}.c"))
        client = client.sub("CLOCK_MONOTONIC", "CLOCK_MONOTONIC_RAW") if name.in?("events", "deadlines")
        observer = File.join(HOST_FIXTURES, "heap_observe.c") if name == "heap_probe"
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_imports: imports, interposer: observer)
      end
    end

    it "retains ordinary duplex writes in #{mode}" do
      path = File.join(HOST_FIXTURES, "writing")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm").sub(" no alloc", ""), File.read("#{path}.c"))
    end

    it "actually takes the failure edge when a test-owned guard changes in #{mode}" do
      source = "fun sentinel() : Int32 no alloc\n sleep_ms(1)\n 42\nend\n"
      client = <<-C
        #define _DARWIN_C_SOURCE
        #include "scalar_export.h"
        #include <time.h>
        #include <unistd.h>
        /* Only this executable supplies a test canary and a recording
         * failure handler. No stack memory is modified by the witness. */
        uintptr_t __stack_chk_guard = 17;
        static int changed;
        _Noreturn void __stack_chk_fail(void) { _exit(changed == 1 ? 0 : 41); }
        uint64_t clock_gettime_nsec_np(clockid_t id) {
            if (id != CLOCK_MONOTONIC_RAW) _exit(42);
            ++changed;
            ++__stack_chk_guard;
            return 0;
        }
        int main(void) {
            struct sentinel_result out;
            sentinel(&out);
            _exit(43);
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_imports: timer)
    end

    it "keeps a literal zero wait independent of the clock in #{mode}" do
      source = <<-ADM
        fun immediate() : Int32 no alloc
          sleep_ms(0)
          ch = Channel(Int32).new
          ch.receive_for(0, 42)
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
            struct immediate_result out;
            return immediate(&out) != IMMEDIATE_OK || out.value != 42;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_imports: [] of String)
    end

    it "observes two real dynamic deadlines and rejects negative durations in #{mode}" do
      source = <<-ADM
        def pause_for(ms : Int32) : Int32 no alloc
          sleep_ms(ms)
          0
        end
        fun delay(ms : Int32) : Int32
          w = spawn pause_for(ms)
          ch = Channel(Int32).new
          w.join + ch.receive_for(ms, 42)
        end
        ADM
      client = <<-C
        #define _DARWIN_C_SOURCE
        #include "scalar_export.h"
        #include <time.h>
        #include <unistd.h>
        int main(void) {
            alarm(10);
            struct delay_result out;
            uint64_t before = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
            if (delay(5, &out) != DELAY_OK || out.value != 42) return 1;
            uint64_t after = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
            if (!before || after < before + 10000000) return 2;
            if (delay(0, &out) != DELAY_OK || out.value != 42) return 3;
            return delay(-1, &out) != DELAY_INVALID || out.value != 0;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_imports: timer)
    end

    it "moves a write-only descriptor across recursive workers without read or timer imports in #{mode}" do
      source = <<-ADM
        def forward(n : Int32, sink : BorrowedInt32) : Int32
          if n == 0
            return sink.await_write(42, 1)
          end
          child = spawn forward(n - 1, sink)
          child.join
        end
        fun output(n : Int32, slot : BorrowedInt32) : Int32 no alloc
          worker = spawn forward(n, slot)
          worker.join
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>
        int main(void) {
            alarm(10);
            int p[2];
            if (pipe(p) || fcntl(p[1], F_SETFL, O_NONBLOCK)) return 1;
            int32_t sink = p[1];
            struct output_result out;
            if (output(3, &sink, &out) != OUTPUT_OK || sink != -1 || out.value != 1) return 2;
            unsigned char b;
            return read(p[0], &b, 1) != 1 || b != 42 || read(p[0], &b, 1) || close(p[0]);
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_imports: %w(___error _close _fcntl _poll _write))
    end
  end

  {"read", "write", "poll", "close", "malloc", "clock_gettime_nsec_np"}.each do |name|
    it "refuses source calls to #{name} even with I/O enabled" do
      source = "fun bad(fd : BorrowedInt32) : Int32 no alloc\n sleep_ms(1)\n fd.await_write(#{name}(), 1)\nend\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "unverified expression", "NoAllocUnproven")
    end
  end

  {"spawn(move_fd(fd)).join, 1", "12, spawn(move_fd(fd)).join"}.each do |args|
    it "rejects a descriptor moved while computing #{args}" do
      source = "def move_fd(fd : BorrowedInt32) : Int32\n 1\nend\nfun bad(fd : BorrowedInt32) : Int32 no alloc\n fd.await_write(#{args})\nend\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "moved descriptor")
    end
  end
end

describe AdamasV2::SchedulerHostEffects do
  it "binds stack protection, raw clock and descriptor flags to their runtime callers" do
    profile = AdamasV2::SchedulerHostEffects.new(true, true, false, false)
    ir = <<-'IR'
      define internal i64 @ad_now() #0 {
        %1 = call i64 @clock_gettime_nsec_np(i32 noundef 4) #1
      }
      define internal void @ad_execute() #0 {
        %2 = call i32 (i32, i32, ...) @"\01_fcntl"(i32 noundef %1, i32 noundef 3, i32 noundef 0) #1
      }
      attributes #0 = { noinline nounwind sspreq }
      IR
    imports = Set(String).new
    profile.failure(ir, imports).should be_nil
    imports.should eq(%w(_clock_gettime_nsec_np _fcntl).to_set)
    AdamasV2::SchedulerHostEffects.new(true, false, true, true).failure(ir).should_not be_nil
    AdamasV2::SchedulerHostEffects.new(false, true, false, false).failure(ir).should_not be_nil
    {
      {"sspreq", "nounwind"}, {"i32 noundef 4", "i32 noundef 6"},
      {"i32 noundef 3", "i32 noundef 4"}, {"ad_execute", "ad_step"},
      {"@clock_gettime_nsec_np", "%fp"}, {"@clock_gettime_nsec_np", "@malloc"},
      {"@clock_gettime_nsec_np", "@__stack_chk_fail"},
    }.each do |from, to|
      profile.failure(ir.sub(from, to)).should_not be_nil, to
    end
    profile.failure(ir + "\n@escaped = global ptr @clock_gettime_nsec_np\n").should_not be_nil
  end
end
