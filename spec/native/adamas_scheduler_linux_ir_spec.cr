require "spec"
require "json"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2/native/scheduler/linux_host_effects"

private def with_linux_scheduler_scratch(&block : String ->) : Nil
  directory = File.join(Dir.tempdir, "scheduler-linux-ir-#{Random::Secure.rand(UInt64).to_s(16)}")
  Dir.mkdir(directory, 0o700)
  begin
    yield directory
  ensure
    FileUtils.rm_r(directory)
  end
end

private def linux_scheduler_ir(directory : String, target : String, io : Bool, timer : Bool, read : Bool, write : Bool, *, watches = false) : String
  root = File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__)
  arch = target.partition('-')[0]
  manifest = JSON.parse(File.read(File.expand_path("../../tools/native/linux-#{arch}.json", __DIR__)))
  clang = manifest["tools"]["clang"]["path"].as_s
  include_dir = File.join(directory, "include")
  Dir.mkdir_p(include_dir)
  header = File.join(include_dir, "stdint.h")
  File.copy(manifest["stdint"]["path"].as_s, header) unless File.exists?(header)
  source = String.build do |s|
    s << "#define AD_NO_ALLOC 1\n#define AD_ADMISSION_FDS 4\n"
    { {"IO", io}, {"TIMER", timer}, {"READ", read}, {"WRITE", write},
     {"MUX", watches}, {"MUX_IO", watches} }.each do |name, enabled|
      s << "#define AD_HAS_#{name} #{enabled ? 1 : 0}\n"
    end
    s << File.read(File.join(root, "types.h")) << "\n"
    s << File.read(File.join(root, "kernel.h")).sub(%(#include "linux_kernel.h"), File.read(File.join(root, "linux_kernel.h"))) << "\n"
    runtime = File.read(File.join(root, "runtime.c"))
    reactor = File.read(File.join(root, "reactor.c"))
    s << runtime.sub(%q(#include "reactor.c"), reactor) << "\n" << File.read(File.join(root, "channels.c")) << "\n"
    s << File.read(File.join(root, "multiplex.c")) << "\n"
    s << "static int ad_slot_access(int index) { (void)index; return 3; }\n" if io
    s << "static void ad_step(ad_run *r, ad_task *t) { ad_finish(r, t, 42); }\n"
    s << "int probe(void) { ad_run r; ad_init(&r); ad_execute(&r, NULL, 0); return r.error; }\n"
  end
  path = File.join(directory, "probe.c")
  ir = File.join(directory, "probe.ll")
  File.write(path, source)
  log = IO::Memory.new
  args = ["--no-default-config", "--target=#{target}", "-std=c11", "-Werror", "-ffreestanding", "-nostdinc", "-isystem", include_dir,
          "-fno-builtin", "-fPIC", "-fstack-protector-all", "-fno-jump-tables", "-Xclang", "-disable-O0-optnone",
          "-S", "-emit-llvm", path, "-o", ir]
  Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
  File.read(ir)
end

describe "Linux scheduler IR boundary" do
  {AdamasV2::SchedulerKernel::LINUX_X86_64, AdamasV2::SchedulerKernel::LINUX_AARCH64}.each do |target|
    it "permits polling without a transfer helper for a listener on #{target}" do
      with_linux_scheduler_scratch do |directory|
        ir = linux_scheduler_ir(directory, target, true, false, false, false, watches: true)
        profile = AdamasV2::LinuxSchedulerHostEffects.new(true, false, false, false, target, watch: true, admission_fds: 4)
        traps = Set(String).new
        profile.failure(ir, traps).should be_nil
        traps.should eq(%w(ad_sys_flags ad_sys_close ad_sys_poll ad_sys_epoll_create ad_sys_epoll_ctl ad_sys_epoll_wait).to_set)
        ir.should contain("@ad_mux_scan(")
        {"1", "5", "0", "-1", "%7"}.each do |count|
          changed = ir.sub("i64 noundef 4, i32 noundef 0)", "i64 noundef #{count}, i32 noundef 0)")
          profile.failure(changed).should eq("unverified poll call in ad_execute")
        end
        {"1", "%7"}.each do |timeout|
          changed = ir.sub("i64 noundef 4, i32 noundef 0)", "i64 noundef 4, i32 noundef #{timeout})")
          profile.failure(changed).should eq("unverified poll call in ad_execute")
        end
        prefix = ir.sub("i64 noundef 1, i32 noundef 0)", "i64 noundef 4, i32 noundef 0)")
        profile.failure(prefix).should eq("unverified poll call in ad_reject_prefix")
        unwatched = AdamasV2::LinuxSchedulerHostEffects.new(true, false, false, false, target, admission_fds: 4)
        unwatched.failure(ir).should eq("unexpected kernel helper ad_sys_epoll_create")
        no_watches = ir.sub(/call i32 @ad_poll_wait\(ptr noundef %\d+, i64 noundef %\d+,/, "call i32 @ad_poll_wait(ptr noundef null, i64 noundef 0,")
        profile.failure(no_watches).should eq("unverified poll call in ad_poll")
        ir.gsub("@ad_reactor_open(", "@ad_reactor_open_wrong(").tap do |changed|
          profile.failure(changed).should_not be_nil
        end
        ir.gsub("@ad_reactor_update(", "@ad_reactor_update_wrong(").tap do |changed|
          profile.failure(changed).should_not be_nil
        end
        ir.gsub("@ad_reactor_wait(", "@ad_reactor_wait_wrong(").tap do |changed|
          profile.failure(changed).should_not be_nil
        end
        ir.gsub("@ad_reactor_close(", "@ad_reactor_close_wrong(").tap do |changed|
          profile.failure(changed).should_not be_nil
        end
        bad_count = ir.sub(/call i32 @ad_sys_epoll_wait\((i32 noundef %\d+, ptr noundef %\d+, )i32 noundef %\d+/, "call i32 @ad_sys_epoll_wait(\\1i32 noundef 1")
        bad_count.should_not eq(ir)
        profile.failure(bad_count).should eq("unverified kernel call ad_sys_epoll_wait in ad_reactor_wait")
        transitions = if target == AdamasV2::SchedulerKernel::LINUX_X86_64
                        {"movl $$524288, %edi" => "movl $$524287, %edi",
                         "movl $$291, %eax"    => "movl $$292, %eax",
                         "movl $$233, %eax"    => "movl $$234, %eax",
                         "movl $$281, %eax"    => "movl $$282, %eax",
                         "xorl %r8d, %r8d"     => "xorl %r8d, %r9d",
                         "movl $$8, %r9d"      => "movl $$7, %r9d"}
                      else
                        {"mov x0, #524288" => "mov x0, #524287",
                         "mov x8, #20"     => "mov x8, #19",
                         "mov x8, #21"     => "mov x8, #20",
                         "mov x8, #22"     => "mov x8, #23",
                         "mov x4, #0"      => "mov x4, #1",
                         "mov x5, #8"      => "mov x5, #7"}
                      end
        transitions.each do |before, after|
          ir.should contain(before)
          profile.failure(ir.sub(before, after)).should_not be_nil
        end
        if target == AdamasV2::SchedulerKernel::LINUX_X86_64
          create_template = ir.lines.find { |line| line.includes?("movl $$524288, %edi") }.not_nil!
          create_template.should contain("~{rdi}")
          bad_clobber = create_template.sub("~{rdi}", "~{rsi}")
          profile.failure(ir.sub(create_template, bad_clobber)).should_not be_nil
        end
      end
    end

    it "checks actual Clang IR and rejects altered kernel transitions on #{target}" do
      with_linux_scheduler_scratch do |directory|
        {
          {true, true, true, true}     => %w(ad_sys_flags ad_sys_close ad_sys_read ad_sys_write ad_sys_poll ad_sys_clock ad_sys_epoll_create ad_sys_epoll_ctl ad_sys_epoll_wait),
          {false, true, false, false}  => %w(ad_sys_poll ad_sys_clock),
          {true, false, true, false}   => %w(ad_sys_flags ad_sys_close ad_sys_read ad_sys_poll ad_sys_epoll_create ad_sys_epoll_ctl ad_sys_epoll_wait),
          {true, false, false, true}   => %w(ad_sys_flags ad_sys_close ad_sys_write ad_sys_poll ad_sys_epoll_create ad_sys_epoll_ctl ad_sys_epoll_wait),
          {false, false, false, false} => [] of String,
        }.each do |flags, expected|
          ir = linux_scheduler_ir(directory, target, *flags)
          profile = AdamasV2::LinuxSchedulerHostEffects.new(*flags, target, admission_fds: 4)
          traps = Set(String).new
          profile.failure(ir, traps).should be_nil
          traps.should eq(expected.to_set)
          profile.failure(ir.gsub("sspreq", "nounwind")).should_not be_nil
          profile.failure(ir + "\ndeclare i64 @malloc(i64)\n").should_not be_nil
          if flags == {false, true, false, false}
            injected = ir.sub("@ad_poll_wait(ptr noundef null, i64 noundef 0,", "@ad_poll_wait(ptr noundef %1, i64 noundef %2,")
            profile.failure(injected).should eq("unverified poll call in ad_poll")
          end
          next unless flags == {true, true, true, true}
          changes = if target == AdamasV2::SchedulerKernel::LINUX_X86_64
                      {"movl $$0, %eax" => "movl $$2, %eax", "movl $$3, %esi" => "movl $$4, %esi",
                       "movl $$7, %edi" => "movl $$1, %edi", "~{r11}" => "~{r12}", "syscall" => "sysenter"}
                    else
                      {"mov x8, #63" => "mov x8, #62", "mov x1, #3" => "mov x1, #4",
                       "mov x0, #7" => "mov x0, #1", "~{x8}" => "~{x9}", "svc #0" => "svc #1"}
                    end
          changes.each do |before, after|
            ir.should contain(before)
            profile.failure(ir.sub(before, after)).should_not be_nil
          end
          AdamasV2::LinuxSchedulerHostEffects.new(*flags, target + "-other").failure(ir).should_not be_nil
        end
      end
    end
  end
end
