require "../support/hosted_cleanup"

describe "structured scheduler scopes" do
  {"debug", "release"}.each do |mode|
    {"scoped", "cascade", "interleaved"}.each do |fixture|
      it "runs #{fixture} with checked objects and bounded storage in #{mode}" do
        path = File.join(__DIR__, "fixtures/hosted_scheduler", fixture)
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"),
          File.read("#{path}.c"), scheduler_selectors: [] of Int32)
      end
    end
  end

  {
    {"keep = spawn do\n 1\nend\nscope do\n keep = spawn do\n 2\n end\nend\nkeep.join", "outside its task scope"},
    {"c = Channel(Int32).new\nscope do\n c = Channel(Int32).new\nend\n0", "outside its task scope"},
    {"box = {Channel(Int32).new, 1}\nscope do\n if true\n box = {Channel(Int32).new, 2}\n end\nend\n0", "outside its task scope"},
    {"scope do\n task = spawn do\n 1\n end\nend\ntask.join", "unsupported scheduled expression 'task'"},
    {"scope do\n child = spawn do\n scope.cancel\n end\nend\n0", "requires an enclosing task scope"},
    {"scope do |x|\n 1\nend\n0", "without parameters"},
    {"fun missing() : Int32 no alloc\n scope do\n scope.cancel\n end\nend", "cannot produce an Int32 result"},
    {"fun moved(fd : BorrowedInt32) : Int32\n scope do\n w = spawn do\n fd.await_bytes(1)\n end\n end\n fd.await_bytes(1)\nend", "moved descriptor"},
    {"fun moved(fd : BorrowedInt32) : Int32\n while true\n scope do\n w = spawn do\n fd.await_bytes(1)\n end\n end\n end\n 0\nend", "unconditional spawn"},
  }.each do |source, reason|
    it "refuses #{source.lines.first} (#{reason}) before publication" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source + "\n", reason)
    end
  end

  it "bounds open scopes and rejects even an inactive handle variant on an outer FIFO" do
    source = <<-ADM
      enum Token
        None
        Work(job : Task)
      end

      fun limits(mode : Int32) : Int32 no alloc
        ch = Channel(Token).new(1)
        #{"scope do\n" * 64}
        if mode == 1
          scope do
            yield_now()
          end
        end
        if mode == 2
          ch.send(Token::None)
        end
        #{"end\n" * 64}
        42
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct limits_result out;
        if (limits(0, &out) != LIMITS_OK || out.value != 42) return 1;
        if (limits(1, &out) != LIMITS_LIMIT || out.value) return 2;
        if (limits(2, &out) != LIMITS_INVALID || out.value) return 3;
        return limits(0, &out) != LIMITS_OK || out.value != 42;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "compacts a wrapped ready queue and clears the entire recycled task" do
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scope-state") do |directory|
      executable = File.join(directory, "probe")
      args = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      args += %w(-std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-function)
      args += ["-I", File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__),
               File.join(__DIR__, "fixtures/hosted_scheduler/scope_state.c"), "-o", executable]
      log = IO::Memory.new
      Process.run(manifest["tools"]["clang"]["path"].as_s, args, output: log, error: log).success?.should be_true, log.to_s
      Process.run(executable, output: log, error: log).success?.should be_true, log.to_s
    end
  end

  it "rejects aggregate handle escapes even through inactive variants and aliases" do
    source = <<-ADM
      enum Entry
        Empty
        Work(job : Task)
      end
      alias OptionalEntry = Entry | Nil
      fun retain() : Int32 no alloc
        queue = Channel(OptionalEntry).new(1)
        queue.send(nil)
        old = queue.receive
        scope do
          job = spawn do
            1
          end
          old = Entry::Work(job)
        end
        42
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "outside its task scope")
  end

  it "checks even unreachable scoped children under no alloc" do
    source = <<-ADM
      fun checked() : Int32 no alloc
        scope do
          if false
            child = spawn do
              opaque()
            end
          end
        end
        42
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "unverified expression 'opaque'", "NoAllocUnproven")
  end
end
