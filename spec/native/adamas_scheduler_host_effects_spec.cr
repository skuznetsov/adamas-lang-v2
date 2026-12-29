require "../support/scheduler_probe_profile"
require "../../src/adamas_v2/native/scheduler/host_effects"

private HOST_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def scheduler_kevent64_helper_ir : String
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("kevent64-ir") do |directory|
    c_path = File.join(HOST_FIXTURES, "kernel_probe.c")
    ir_path = File.join(directory, "kevent64.ll")
    log = IO::Memory.new
    root = File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__)
    args = manifest["link_arguments"].as_a.map(&.as_s).reject(&.starts_with?("-fuse-ld="))
    args += %w(-O0 -fno-builtin -fstack-protector-all -fno-jump-tables -std=c11 -S -emit-llvm -Xclang -disable-O0-optnone)
    args += ["-I", root, c_path, "-o", ir_path]
    Process.run(manifest["tools"]["clang"]["path"].as_s, args, output: log, error: log).success?.should be_true, log.to_s
    ir = File.read(ir_path)
    helper = ir.match(/(?ms)^define internal i32 @ad_sys_kevent64\(.*?^\}/).try(&.[0])
    helper.should_not be_nil, "Clang did not emit ad_sys_kevent64"
    helper.not_nil!.sub(/\) #\d+ \{/, ") #0 {")
  end
end

describe "protected no alloc scheduler calls on Darwin" do
  %w(f r w x).each do |name|
    it "rejects the #{name.upcase}_OK macro collision before publication" do
      source = "fun #{name}() : Int32 no alloc\n sleep_ms(1)\n 42\nend\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source,
        "identifier '#{name.upcase}_OK' that expands to a macro", "UnsupportedSyntax")
    end
  end

  {"debug", "release"}.each do |mode|
    timer = [-4, -89, 417] # continuous clock, timebase and poll
    read = [396, 399, 406, 417, 362, 369]
    timed_read = read + [-4, -89]
    {
      "expiry" => timer, "timeouts" => timer, "deadlines" => timer,
      "direct" => read, "admission" => read, "typed_race" => timed_read,
      "events" => timed_read, "cancel" => timed_read,
      "writing" => read + [397], "heap_probe" => timed_read + [397],
      "pressure" => timer + [399, 406, 397, 362, 369],
    }.each do |name, selectors|
      it "limits syscall selectors and runs #{name} in #{mode}" do
        source = File.read(File.join(HOST_FIXTURES, "#{name}.adm"))
        source = source.sub(/fun [^\n]+ : Int32\n/) { |line| line.chomp + " no alloc\n" }
        source.should contain("no alloc")
        client_name = name == "typed_race" ? "race" : name
        client_name += "_noalloc" if name.in?("deadlines", "direct", "admission", "events", "cancel")
        client = File.read(File.join(HOST_FIXTURES, "#{client_name}.c"))
        client = "#define AD_TEST_NO_ALLOC 1\n" + client if name == "writing"
        observer = File.join(HOST_FIXTURES, "heap_observe.c") if name == "heap_probe"
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_selectors: selectors, interposer: observer)
      end
    end

    it "retains ordinary duplex writes in #{mode}" do
      path = File.join(HOST_FIXTURES, "writing")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm").sub(" no alloc", ""), File.read("#{path}.c"))
    end

    it "takes the local stack guard failure edge in #{mode}" do
      source = "fun sentinel() : Int32 no alloc\n sleep_ms(1000)\n 42\nend\n"
      client = <<-C
        #define _DARWIN_C_SOURCE
        #include "scalar_export.h"
        #include <signal.h>
        #include <stdint.h>
        #include <sys/time.h>
        #include <unistd.h>
        /* Change the test-owned canary while protected scheduler frames are live. */
        uintptr_t __stack_chk_guard = 17;
        static volatile sig_atomic_t changed;
        static void change_guard(int sig) {
            (void)sig;
            if (changed) _exit(45);
            ++__stack_chk_guard;
            changed = 1;
            alarm(3);
        }
        static void observe_trap(int sig) {
            (void)sig;
            _exit(changed == 1 ? 0 : 41);
        }
        int main(void) {
            alarm(5);
            if (signal(SIGALRM, change_guard) == SIG_ERR ||
                signal(SIGTRAP, observe_trap) == SIG_ERR) return 42;
            struct itimerval t = {{0, 0}, {0, 5000}};
            if (setitimer(ITIMER_REAL, &t, NULL)) return 43;
            struct sentinel_result out;
            sentinel(&out);
            return 44;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_selectors: timer)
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
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_selectors: [] of Int32)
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
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_selectors: timer)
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
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, scheduler_selectors: [397, 399, 406, 417, 362, 369])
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
  it "pins the Darwin admission batch, rejected prefix and zero timeout" do
    profile = AdamasV2::SchedulerHostEffects.new(true, false, true, false, admission_fds: 4)
    ir = <<-'IR'
      define internal void @ad_execute() #0 {
        %2 = call i32 @ad_sys_poll(ptr noundef %1, i32 noundef 4, i32 noundef 0) #1
      }
      define internal void @ad_reject_prefix() #0 {
        %2 = call i32 @ad_sys_poll(ptr noundef %1, i32 noundef 1, i32 noundef 0) #1
      }
      define internal i32 @ad_sys_poll(ptr noundef %0, i32 noundef %1, i32 noundef %2) #0 {
        %19 = call { i64, i64, i64 } asm sideeffect "mov x16, #417\0A\09svc #0x80\0A\09cneg x0, x0, cs", "={x0},={x1},={x2},{x0},{x1},{x2},~{x16},~{x17},~{cc},~{memory}"(i64 %16, i64 %17, i64 %18) #4, !srcloc !19
      }
      attributes #0 = { noinline nounwind sspreq }
      IR
    profile.failure(ir).should be_nil
    {"1", "5", "0", "-1", "%7"}.each do |count|
      profile.failure(ir.sub("i32 noundef 4,", "i32 noundef #{count},")).should_not be_nil
    end
    {"1", "%7"}.each do |timeout|
      profile.failure(ir.sub("i32 noundef 0)", "i32 noundef #{timeout})")).should_not be_nil
    end
    profile.failure(ir.sub("i32 noundef 1,", "i32 noundef 4,")).should_not be_nil
    profile.failure(ir.sub("ad_reject_prefix", "ad_step")).should_not be_nil
    profile.failure(ir.sub("i32 noundef 4,", "i64 noundef 4,")).should_not be_nil
  end

  it "binds kernel templates, arguments and calls to the protected runtime on the pinned target" do
    profile = AdamasV2::SchedulerHostEffects.new(true, true, false, false)
    ir = <<-'IR'
      define internal i64 @ad_now() #0 {
        %1 = call i64 @ad_sys_ticks() #1
      }
      define internal void @ad_execute() #0 {
        %2 = call i32 @ad_sys_flags(i32 noundef %1) #1
      }
      define internal i64 @ad_sys_ticks() #0 {
        %2 = call i64 asm sideeffect "mov x16, #-4\0A\09svc #0x80", "={x0},~{x1},~{x16},~{x17},~{cc},~{memory}"() #2, !srcloc !12
      }
      define internal i32 @ad_sys_flags(i32 noundef %0) #0 {
        %7 = call i64 asm sideeffect "mov x1, #3\0A\09mov x2, #0\0A\09mov x16, #406\0A\09svc #0x80\0A\09cneg x0, x0, cs", "={x0},{x0},~{x1},~{x2},~{x16},~{x17},~{cc},~{memory}"(i64 %6) #2, !srcloc !9
      }
      attributes #0 = { noinline nounwind sspreq }
      IR
    traps = Set(String).new
    profile.failure(ir, traps).should be_nil
    traps.should eq(%w(ad_sys_ticks ad_sys_flags).to_set)
    profile.failure(ir, target: "aarch64-apple-darwin26.0.0").should_not be_nil
    AdamasV2::SchedulerHostEffects.new(true, false, true, true).failure(ir).should_not be_nil
    AdamasV2::SchedulerHostEffects.new(false, true, false, false).failure(ir).should_not be_nil
    {
      {"sspreq", "nounwind"}, {"x16, #-4", "x16, #-3"}, {"x16, #406", "x16, #397"},
      {"mov x1, #3", "mov x1, #4"}, {"mov x2, #0", "mov x2, #1"}, {"svc #0x80", "svc #1"},
      {"cneg x0, x0, cs", "cneg x0, x0, cc"}, {"~{memory}", "~{x3}"}, {"~{cc}", "~{x2}"},
      {"asm sideeffect", "asm"}, {"i64 %6", "i64 0"}, {"ad_execute", "ad_step"},
      {"@ad_sys_ticks", "%fp"}, {"@ad_sys_ticks", "@clock_gettime_nsec_np"},
      {"@ad_sys_ticks", "@__stack_chk_fail"}, {"@ad_sys_ticks", "@malloc"},
      {"i32 noundef %1", "i32 noundef 3"}, {"define internal i64 @ad_sys_ticks", "define i64 @ad_sys_ticks"},
    }.each do |from, to|
      profile.failure(ir.sub(from, to)).should_not be_nil, to
    end
    transition = ir.lines.find(&.includes?("asm sideeffect")).not_nil!
    profile.failure(ir.sub(transition, "")).should_not be_nil
    profile.failure(ir.sub(transition, "#{transition}\n#{transition}")).should_not be_nil
    profile.failure(ir + "\n#{transition}\n").should_not be_nil
    profile.failure(ir + "\nmodule asm \"svc #0x80\"\n").should_not be_nil
    profile.failure(ir + "\n@escaped = global ptr @ad_sys_ticks\n").should_not be_nil
    %w(read write poll close fcntl clock_gettime_nsec_np __error __stack_chk_fail memcpy memset malloc).each do |name|
      profile.failure(ir + "\ndeclare i64 @#{name}()\n").should_not be_nil, name
    end
  end

  it "pins kqueue and kevent64 selectors, callers and exact update/wait arguments" do
    profile = AdamasV2::SchedulerHostEffects.new(true, false, true, false, watch: true)
    ir = <<-'IR'
      define internal void @ad_reactor_open() #0 {
        %1 = call i32 @ad_sys_kqueue() #1
      }
      define internal i32 @ad_reactor_update(i32 noundef %0, ptr noundef %1) #0 {
        %2 = call i32 @ad_sys_kevent64(i32 noundef %0, ptr noundef %1, i32 noundef 1, ptr noundef null, i32 noundef 0, i32 noundef 0, ptr noundef null) #1
      }
      define internal i32 @ad_reactor_wait(i32 noundef %0, ptr noundef %1, i32 noundef %2, ptr noundef %3, i32 noundef %4, ptr noundef %5) #0 {
        %6 = call i32 @ad_sys_kevent64(i32 noundef %0, ptr noundef null, i32 noundef 0, ptr noundef %3, i32 noundef %4, i32 noundef 1, ptr noundef null) #1
        %7 = call i32 @ad_sys_kevent64(i32 noundef %0, ptr noundef null, i32 noundef 0, ptr noundef %3, i32 noundef %4, i32 noundef 0, ptr noundef %5) #1
      }
      define internal i32 @ad_reactor_close(i32 noundef %0) #0 {
        %9 = call i32 @ad_sys_close(i32 noundef %0) #1
      }
      define internal i32 @ad_sys_kqueue() #0 {
        %7 = call i64 asm sideeffect "mov x16, #362\0A\09svc #0x80\0A\09cneg x0, x0, cs", "={x0},~{x1},~{x16},~{x17},~{cc},~{memory}"() #2, !srcloc !7
      }
      define internal i32 @ad_sys_close(i32 noundef %0) #0 {
        %10 = call i64 asm sideeffect "mov x16, #399\0A\09svc #0x80\0A\09cneg x0, x0, cs", "={x0},{x0},~{x1},~{x16},~{x17},~{cc},~{memory}"(i64 %13) #2, !srcloc !10
      }
      attributes #0 = { noinline nounwind sspreq }
      IR

    ir = ir.sub("define internal i32 @ad_sys_close", "#{scheduler_kevent64_helper_ir}\ndefine internal i32 @ad_sys_close")

    traps = Set(String).new
    profile.failure(ir, traps).should be_nil
    traps.should eq(%w(ad_sys_close ad_sys_kqueue ad_sys_kevent64).to_set)
    AdamasV2::SchedulerHostEffects.new(false, false, false, false).failure(ir).should_not be_nil

    update = "%2 = call i32 @ad_sys_kevent64(i32 noundef %0, ptr noundef %1, i32 noundef 1, ptr noundef null, i32 noundef 0, i32 noundef 0, ptr noundef null) #1"
    immediate = "%6 = call i32 @ad_sys_kevent64(i32 noundef %0, ptr noundef null, i32 noundef 0, ptr noundef %3, i32 noundef %4, i32 noundef 1, ptr noundef null) #1"
    ordinary = "%7 = call i32 @ad_sys_kevent64(i32 noundef %0, ptr noundef null, i32 noundef 0, ptr noundef %3, i32 noundef %4, i32 noundef 0, ptr noundef %5) #1"
    {
      {"#362", "#361"}, {"#369", "#363"}, {"#369", "#368"}, {"={x0},~{x1},~{x16}", "={x0},~{x16}"},
      {"ad_reactor_open", "ad_execute"}, {"ad_reactor_close", "ad_execute"},
      {"ad_reactor_wait", "ad_step"},
      {update, update.sub("i32 noundef 1, ptr noundef null", "i32 noundef 2, ptr noundef null")},
      {update, update.sub("i32 noundef 0, ptr noundef null) #1", "i32 noundef 1, ptr noundef null) #1")},
      {update, update.sub("i32 noundef 0, ptr noundef null) #1", "i32 noundef 0, ptr noundef %5) #1")},
      {update, update.sub("ptr noundef %1, i32 noundef 1", "ptr noundef null, i32 noundef 1")},
      {immediate, immediate.sub("i32 noundef 1, ptr noundef null", "i32 noundef 0, ptr noundef null")},
      {immediate, immediate.sub("i32 noundef 1, ptr noundef null", "i32 noundef 1, ptr noundef %5")},
      {ordinary, ordinary.sub("i32 noundef 0, ptr noundef %5", "i32 noundef 1, ptr noundef %5")},
      {ordinary, ordinary.sub("i32 noundef 0, ptr noundef %5", "i32 noundef 0, ptr noundef null")},
      {"={x5},={x6},{x0}", "={x4},={x6},{x0}"},
      {"{x5},{x6},~{x16}", "{x5},{x5},~{x16}"},
      {"i64 %41, i64 %42) #", "i64 %42, i64 %41) #"},
      {"cneg x0, x0, cs", "cneg x0, x0, cc"},
    }.each do |from, to|
      profile.failure(ir.sub(from, to)).should_not be_nil, to
    end
    swapped_flags_timeout = ir
      .sub("%41 = load i64, ptr %20, align 8", "%41 = load i64, ptr %21, align 8")
      .sub("%42 = load i64, ptr %21, align 8", "%42 = load i64, ptr %20, align 8")
    profile.failure(swapped_flags_timeout).should_not be_nil
    narrow_flags = ir
      .sub("i32 noundef %5, ptr noundef %6) #0", "i16 noundef %5, ptr noundef %6) #0")
      .sub("%13 = alloca i32, align 4", "%13 = alloca i16, align 2")
      .sub("store i32 %5, ptr %13, align 4", "store i16 %5, ptr %13, align 2")
      .sub("%32 = load i32, ptr %13, align 4", "%32 = load i16, ptr %13, align 2")
      .sub("%33 = zext i32 %32 to i64", "%33 = zext i16 %32 to i64")
    profile.failure(narrow_flags).should_not be_nil
    profile.failure(ir.gsub("ad_sys_kevent64", "ad_sys_kevent")).should_not be_nil
    profile.failure(ir.sub(ordinary,
      "%14 = call ptr @malloc(i64 noundef 64)\n        #{ordinary}")).should_not be_nil
  end

  it "allows reactor close only with watches, while retaining descriptor close" do
    ir = <<-'IR'
      define internal i32 @ad_reactor_close(i32 noundef %0) #0 {
        %1 = call i32 @ad_sys_close(i32 noundef %0) #1
      }
      define internal i32 @ad_sys_close(i32 noundef %0) #0 {
        %2 = call i64 asm sideeffect "mov x16, #399\0A\09svc #0x80\0A\09cneg x0, x0, cs", "={x0},{x0},~{x1},~{x16},~{x17},~{cc},~{memory}"(i64 %3) #2, !srcloc !4
      }
      attributes #0 = { noinline nounwind sspreq }
      IR
    AdamasV2::SchedulerHostEffects.new(true, false, false, false).failure(ir).should_not be_nil
    AdamasV2::SchedulerHostEffects.new(true, false, false, false, watch: true).failure(ir).should be_nil
  end

  it "rejects an allocation in every Darwin reactor helper and separates flags from cleanup" do
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("darwin-reactor-ir") do |dir|
      root = File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__)
      source = File.join(dir, "reactor.c")
      output = File.join(dir, "reactor.ll")
      File.write(source, <<-C)
        #define AD_NO_ALLOC 1
        #define AD_HAS_IO 1
        #define AD_HAS_READ 1
        #define AD_HAS_WRITE 1
        #define AD_HAS_MUX_IO 0
        #define AD_ADMISSION_FDS 2
        #define AD_LOCAL_STEPS 1
        #define AD_IO_SPAN 1
        #include "types.h"
        #include "kernel.h"
        #include "runtime.c"
        #include "channels.c"
        #define AD_CHECKPOINT_FIRST 0
        #define AD_CHECKPOINT_WORDS 1
        #include "quantum.c"
        static int ad_may_span(const ad_task *t) { return t->pc < 2; }
        static int ad_span(ad_run *r, ad_lane *lane, int limit) {
            (void)r;
            lane->task->pc += limit;
            return limit;
        }
        static int ad_slot_access(int index) { (void)index; return 3; }
        static void ad_step(ad_run *r, ad_task **t) { ad_finish(r, *t, 42); }
        int probe(int32_t **slots, struct AD_METRICS *metrics) {
            ad_run r;
            ad_init(&r);
            r.metrics = metrics;
            ad_zero(metrics, sizeof(*metrics));
            ad_execute(&r, slots, 2);
            return r.error;
        }
        C
      args = manifest["link_arguments"].as_a.map(&.as_s).reject(&.starts_with?("-fuse-ld="))
      args += %w(-fno-builtin -fstack-protector-all -fno-jump-tables -std=c11 -S -emit-llvm -Xclang -disable-O0-optnone)
      log = IO::Memory.new
      args += AdamasV2::SpecSupport.scheduler_probe_profile(dir)
      args += ["-I", root, source, "-o", output]
      Process.run(manifest["tools"]["clang"]["path"].as_s, args, output: log, error: log).success?.should be_true, log.to_s
      ir = File.read(output)
      profile = AdamasV2::SchedulerHostEffects.new(true, false, true, true, admission_fds: 2)
      profile.failure(ir).should be_nil
      helpers = %w(open close update change forget prepare wait).map { |part| "ad_reactor_#{part}" }
      helpers.concat(%w(ad_io_turns ad_save_lane ad_restore_lane ad_profile_sample))
      helpers.each do |helper|
        start = ir.each_line.find { |line| line.starts_with?("define internal ") && line.includes?("@#{helper}(") }.not_nil!
        changed = ir.sub(start, start + "\n  %unexpected = call ptr @malloc(i64 16)")
        changed.should_not eq(ir)
        profile.failure(changed).should eq("unverified call malloc in #{helper}")
      end
      cleanup = ir.match(/define internal void @ad_reactor_close\(.*?\n\}/m).not_nil![0]
      changed = ir.sub(cleanup, cleanup.sub("@ad_sys_close(", "@ad_sys_flags("))
      changed.should_not eq(ir)
      profile.failure(changed).should eq("unverified kernel call ad_sys_flags in ad_reactor_close")
    end
  end
end
