require "../support/hosted_cleanup"

private module LinuxSchedulerSpec
  STANDALONE = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/linux/standalone.adm"))
  TIMER      = "fun sentinel() : Int32 no alloc\n sleep_ms(2)\n 42\nend\n"

  def self.manifest(arch : String) : String
    File.expand_path("../../tools/native/linux-#{arch}.json", __DIR__)
  end

  def self.local_profile(dir : String, arch : String) : Tuple(String, JSON::Any)
    document = JSON.parse(File.read(manifest(arch)))
    path = File.join(dir, "tools", "native", "manifest.json")
    Dir.mkdir_p(File.dirname(path))
    oracle = document["oracle_manifest"]["path"].as_s
    Dir.mkdir_p(File.dirname(File.join(dir, oracle)))
    File.copy(File.expand_path("../../#{oracle}", __DIR__), File.join(dir, oracle))
    {path, document}
  end

  def self.compile(directory : String, source : String, arch : String, mode = "debug",
                   *, harness = false, profile = manifest(arch), replay = false) : AdamasV2::NativeCompileResult
    target = "#{arch}-unknown-linux-gnu"
    root = File.join(directory, "main.adm")
    File.write(root, source)
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root, target: target)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    AdamasV2::NativeSliceCompiler.new(profile, scheduler_replay: replay).compile(snapshot, File.join(directory, "out"), target, mode, harness: harness)
  end

  def self.check_elf(path : String, arch : String, kind : Int32) : Nil
    bytes = File.read(path).to_slice
    bytes[0, 7].should eq("\x7fELF\x02\x01\x01".to_slice)
    bytes[16].should eq(kind)
    bytes[18].should eq(arch == "x86_64" ? 62 : 183)
    tools = JSON.parse(File.read(manifest(arch)))["tools"]
    nm = File.join(File.dirname(tools["llc"]["path"].as_s), "llvm-nm")
    log = IO::Memory.new
    Process.run(nm, ["-ju", path], output: log, error: log).success?.should be_true, log.to_s
    log.to_s.strip.should eq(kind == 1 && arch == "aarch64" ? "__stack_chk_guard" : "")
  end
end

describe "Linux scheduler no alloc publication" do
  it "proves the stack checks of a large AArch64 first-success dispatcher" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-first-success") do |dir|
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/first_success.adm"))
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
      LinuxSchedulerSpec.check_elf(result.export_paths.not_nil![:object_path], "aarch64", 1)
    end
  end

  {false, true}.each do |replay|
    it "emits the same AArch64 object and header for async calls and explicit spawn (replay=#{replay})" do
      reference = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/awaiting.adm"))
      source = reference.gsub("\ndef ", "\nasync def ").gsub("= spawn ", "= ")
      source.should contain("async def forward")
      source.should_not contain("spawn ")
      products = {source, reference}.map do |program|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-async") do |dir|
          result = LinuxSchedulerSpec.compile(dir, program, "aarch64", "release", replay: replay)
          result.success?.should be_true, result.diagnostic.try(&.message)
          paths = result.export_paths.not_nil!
          {Digest::SHA256.hexdigest(File.read(paths[:object_path])), File.read(paths[:header_path])}
        end
      end
      products.first.should eq(products.last)
    end

    it "emits the same AArch64 object and header for await and join (replay=#{replay})" do
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/awaiting.adm"))
      source.should contain("= await ")
      source.should contain("match await ")
      source.should contain("try await ")
      reference = source.gsub(/\bawait (\w+)\b/) { |_, m| "#{m[1]}.join" }
      reference.should_not match(/\bawait\b/)
      products = {source, reference}.map do |program|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-await") do |dir|
          result = LinuxSchedulerSpec.compile(dir, program, "aarch64", "release", replay: replay)
          result.success?.should be_true, result.diagnostic.try(&.message)
          paths = result.export_paths.not_nil!
          {Digest::SHA256.hexdigest(File.read(paths[:object_path])), File.read(paths[:header_path])}
        end
      end
      products.first.should eq(products.last)
    end
  end

  %w(ad_first_success ad_race_decide ad_issue_ticket ad_all_settled ad_then
    ad_as_completed ad_next_completed ad_notify_completed ad_settlement_child ad_settlement_row
    ad_spawn ad_scope_enter ad_scope_leave ad_scope_release ad_scope_abort
    ad_join ad_observe_join ad_finish_error ad_step ad_recv ad_receive_closed ad_expire
    ad_mux_arm ad_mux_wait ad_mux_scan ad_mux_schedule ad_poll
    ad_replay_poll ad_replay_transfer ad_replay_dispatch).each do |helper|
    it "refuses an allocation in #{helper} before publishing the scheduler" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-race-effect") do |dir|
        path, document = LinuxSchedulerSpec.local_profile(dir, "aarch64")
        clang = document["tools"]["clang"].as_h
        wrapper = File.join(File.dirname(path), "test-clang")
        # Inject into the actual unoptimized dispatcher module. An unused
        # allocation can disappear under O2, so a clean object is insufficient.
        File.write(wrapper, <<-SH)
          #!/bin/sh
          set -eu
          "#{clang["path"].as_s}" "$@"
          for output do :; done
          case "$output" in
            */build/scheduled.ll)
              awk '{print} /^define internal .*@#{helper}[(]/ { print "  %unexpected = call ptr @malloc(i64 16)" }
                END { print "declare ptr @malloc(i64)" }' "$output" > "$output.tmp"
              mv "$output.tmp" "$output"
              ;;
          esac
          SH
        File.chmod(wrapper, 0o700)
        clang["path"] = JSON::Any.new(wrapper)
        clang["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(wrapper)))
        File.write(path, document.to_json)
        replay = helper.starts_with?("ad_replay_")
        fixture = case helper
                  when "ad_as_completed", "ad_next_completed", "ad_notify_completed", "ad_settlement_child", "ad_settlement_row"
                    "completions"
                  when "ad_spawn", "ad_scope_enter", "ad_scope_leave", "ad_scope_release", "ad_scope_abort"
                    "regions"
                  when "ad_join", "ad_observe_join", "ad_finish_error"
                    "awaiting"
                  when "ad_step", "ad_recv", "ad_receive_closed", "ad_expire"
                    "listening"
                  when "ad_mux_arm", "ad_mux_wait", "ad_mux_scan", "ad_mux_schedule", "ad_poll"
                    "multiplex"
                  when "ad_all_settled" then "settled"
                  when "ad_then"        then "continuations"
                  else                       replay ? "first_pipe" : "first_success"
                  end
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler", "#{fixture}.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, replay: replay)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  {"x86_64", "aarch64"}.each do |arch|
    {"debug", "release"}.each do |mode|
      it "publishes only the checked #{arch} object and public header in #{mode}" do
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-scheduler") do |dir|
          source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/heap_probe.adm"))
          result = LinuxSchedulerSpec.compile(dir, source, arch, mode)
          result.success?.should be_true, result.diagnostic.try(&.message)
          Dir.children(File.join(dir, "out")).sort.should eq(%w(scalar_export.h scalar_export.o))
          paths = result.export_paths.not_nil!
          File.read(paths[:header_path]).should contain("struct heap_probe_result")
          LinuxSchedulerSpec.check_elf(paths[:object_path], arch, 1)
        end
      end

      it "links a standalone #{arch} worker in #{mode} with and without the test driver" do
        {true, false}.each do |harness|
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-standalone") do |dir|
            result = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::STANDALONE, arch, mode, harness: harness)
            result.success?.should be_true, result.diagnostic.try(&.message)
            Dir.children(File.join(dir, "out")).should eq(["program"])
            LinuxSchedulerSpec.check_elf(result.executable_path.not_nil!, arch, 2)
          end
        end
      end
    end

    it "accepts multiword channel traffic without any kernel entries on #{arch}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-channel") do |dir|
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/messages.adm"))
          .sub(/fun [^\n]+ : Int32\n/) { |line| line.chomp + " no alloc\n" }
        result = LinuxSchedulerSpec.compile(dir, source, arch, "release")
        result.success?.should be_true, result.diagnostic.try(&.message)
        path = result.export_paths.not_nil![:object_path]
        tools = JSON.parse(File.read(LinuxSchedulerSpec.manifest(arch)))["tools"]
        log = IO::Memory.new
        Process.run(tools["llvm_objdump"]["path"].as_s, ["-d", path], output: log).success?.should be_true
        log.to_s.should_not match(/\s(syscall|svc)\b/)
      end
    end

    it "rejects unproven effects, other native lanes, conflicting exports and target drift on #{arch}" do
      source = LinuxSchedulerSpec::TIMER
      {
        {source.sub(" no alloc", ""), "TargetMismatch"},
        {"1 + 2\n", "TargetMismatch"},
        {source.sub("42", "unverified()"), "NoAllocUnproven"},
        {source.sub("sentinel", "read"), "UnsupportedSyntax"},
        {source.sub("sentinel", "template"), "UnsupportedSyntax"},
        {source.sub("sentinel", "r"), "UnsupportedSyntax"},
      }.each do |sample, code|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-refusal") do |dir|
          result = LinuxSchedulerSpec.compile(dir, sample, arch)
          result.success?.should be_false, sample
          result.diagnostic.not_nil!.code.to_s.should eq(code), result.diagnostic.not_nil!.message
          Dir.children(dir).should eq(["main.adm"])
        end
      end
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-revision") do |dir|
        revision = AdamasV2::SourceRevision.capture(
          AdamasV2::SourceUnitKey.new("linux-spec", "mem://linux/entry.adm", "root"), source.to_slice)
        result = AdamasV2::NativeSliceCompiler.new(LinuxSchedulerSpec.manifest(arch))
          .compile(revision, File.join(dir, "out"), "#{arch}-unknown-linux-gnu")
        result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
        Dir.children(dir).should be_empty
      end
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-mismatch") do |dir|
        other = arch == "x86_64" ? "aarch64" : "x86_64"
        result = LinuxSchedulerSpec.compile(dir, source, arch, profile: LinuxSchedulerSpec.manifest(other))
        result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
        Dir.children(dir).should eq(["main.adm"])
      end
    end

    it "removes the stage if llc emits the wrong ELF machine for #{arch}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-late-refusal") do |dir|
        path, document = LinuxSchedulerSpec.local_profile(dir, arch)
        llc = document["tools"]["llc"].as_h
        wrapper = File.join(File.dirname(path), "test-llc")
        # Simulate a toolchain regression after IR verification. Write only
        # the e_machine field of the compiler's private output object.
        File.write(wrapper, <<-SH)
          #!/bin/sh
          set -eu
          "#{llc["path"].as_s}" "$@"
          if [ "$1" != "--version" ]; then
            for output do :; done
            case "$output" in
              */build/scheduled.o) printf '\\000\\000' | dd of="$output" bs=1 seek=18 conv=notrunc 2>/dev/null ;;
              *) exit 1 ;;
            esac
          fi
          SH
        File.chmod(wrapper, 0o700)
        llc["path"] = JSON::Any.new(wrapper)
        llc["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(wrapper)))
        File.write(path, document.to_json)
        result = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::TIMER, arch, profile: path)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("expected ELF64")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end

    it "refuses a changed disassembler pin before publishing for #{arch}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-tools") do |dir|
        path, document = LinuxSchedulerSpec.local_profile(dir, arch)
        document["tools"]["llvm_objdump"].as_h["sha256"] = JSON::Any.new("0" * 64)
        File.write(path, document.to_json)
        result = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::TIMER, arch, profile: path)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("ToolchainMismatch")
        diagnostic.message.should contain("llvm_objdump executable hash")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end
end
