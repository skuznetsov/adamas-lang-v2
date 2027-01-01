require "../support/hosted_cleanup"

private module FreestandingSpec
  BYTE = <<-ADM
    fun prefix(input : BorrowedBytes, index : Int32) : Int32 no alloc
      input[index] + 1
    end
    ADM
  TASK = <<-ADM
    async def worker(value : Int32) : Int32 no alloc
      yield_now()
      value + 1
    end

    fun increment(value : Int32) : Int32 no alloc
      scope do
        await worker(value)
      end
    end
    ADM

  def self.manifest(arch : String) : String
    File.expand_path("../../tools/native/freestanding-#{arch}.json", __DIR__)
  end

  def self.local_manifest(dir : String)
    document = JSON.parse(File.read(manifest("aarch64")))
    path = File.join(dir, "tools", "native", "manifest.json")
    Dir.mkdir_p(File.dirname(path))
    oracle = document["oracle_manifest"]["path"].as_s
    Dir.mkdir_p(File.dirname(File.join(dir, oracle)))
    File.copy(File.expand_path("../../#{oracle}", __DIR__), File.join(dir, oracle))
    {path, document}
  end

  def self.compile(dir : String, source : String, arch : String, mode = "release", *,
                   manifest = self.manifest(arch), explain = false, replay = false, profile = false, harness = false)
    target = "#{arch}-unknown-none-elf"
    root = File.join(dir, "main.adm")
    File.write(root, source)
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(dir).run(root_path: root, target: target)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    AdamasV2::NativeSliceCompiler.new(manifest, scheduler_explain: explain, scheduler_replay: replay, scheduler_profile: profile)
      .compile(snapshot, File.join(dir, "out"), target, mode, harness)
  end
end

describe "freestanding scheduler exports" do
  {"aarch64", "x86_64"}.each do |arch|
    {"debug", "release"}.each do |mode|
      it "publishes a closed #{arch} byte reader and proves a yielding task in #{mode}" do
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-export") do |dir|
          product = FreestandingSpec.compile(dir, FreestandingSpec::BYTE, arch, mode)
          product.success?.should be_true, product.diagnostic.try(&.message)
          paths = product.export_paths.not_nil!
          Dir.children(File.join(dir, "out")).sort.should eq(%w(scalar_export.h scalar_export.o))
          File.read(paths[:header_path]).should contain("struct prefix_result")
          object = File.read(paths[:object_path]).to_slice
          object[0, 8].should eq("\x7fELF\x02\x01\x01\x00".to_slice)
          object[16].should eq(1)
          object[18].should eq(arch == "aarch64" ? 183 : 62)
          manifest = JSON.parse(File.read(FreestandingSpec.manifest(arch)))
          nm = File.join(File.dirname(manifest["tools"]["llc"]["path"].as_s), "llvm-nm")
          log = IO::Memory.new
          Process.run(nm, ["-gj", paths[:object_path]], output: log, error: log).success?.should be_true, log.to_s
          log.to_s.lines.should eq(["prefix"])
        end
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-explain") do |dir|
          result = FreestandingSpec.compile(dir, FreestandingSpec::TASK, arch, mode, explain: true)
          result.success?.should be_true, result.diagnostic.try(&.message)
          proof = result.explanation.not_nil!
          proof.no_alloc?.should be_true
          proof.ir_kernel_helpers.should be_empty
          proof.heap.not_nil!.peak_bytes.should eq(0)
          proof.awaits.size.should eq(1)
          proof.memory.run_bytes.should be > 0
          Dir.children(dir).should eq(["main.adm"])
        end
      end
    end
  end

  it "checks scalar exports and local read-only literals through the same invocation ABI" do
    parser = <<-ADM
      fun parsed() : Int32 no alloc
        match parse_int("42")
        when ok(n) then n
        else -1
        end
      end
      ADM
    {"aarch64", "x86_64"}.each do |arch|
      {"fun d1(x : Int32) : Int32 no alloc\n  x + 1\nend\n", parser}.each do |source|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-leaf") do |dir|
          result = FreestandingSpec.compile(dir, source, arch, "debug", explain: true)
          result.success?.should be_true, result.diagnostic.try(&.message)
          result.explanation.not_nil!.no_alloc?.should be_true
          Dir.children(dir).should eq(["main.adm"])
        end
      end
    end
  end

  it "requires a root promise and refuses host effects and instrumentation before publication" do
    missing = FreestandingSpec::TASK.sub("fun increment(value : Int32) : Int32 no alloc", "fun increment(value : Int32) : Int32")
    {
      {missing, "explicit no alloc"},
      {"scope do\n  1\nend\n", "named fun"},
      {"fun timer() : Int32 no alloc\n  sleep_ms(1)\n  0\nend\n", "timers"},
      {"fun descriptor(fd : BorrowedInt32) : Int32 no alloc\n  0\nend\n", "descriptors"},
      {"fun allocate() : Int32 no alloc\n  ByteBuffer.new(4)\n  1\nend\n", "alloc"},
    }.each do |source, reason|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-refuse") do |dir|
        result = FreestandingSpec.compile(dir, source, "aarch64")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.message.should contain(reason)
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        Dir.children(dir).should eq(["main.adm"])
      end
    end
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-instrumentation") do |dir|
      {true, false}.each do |replay|
        result = FreestandingSpec.compile(dir, FreestandingSpec::TASK, "x86_64", replay: replay, profile: !replay)
        result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
      end
      result = FreestandingSpec.compile(dir, FreestandingSpec::TASK, "x86_64", harness: true)
      result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
      linux = File.expand_path("../../tools/native/linux-x86_64.json", __DIR__)
      result = FreestandingSpec.compile(dir, FreestandingSpec::TASK, "x86_64", manifest: linux)
      result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
      Dir.children(dir).should eq(["main.adm"])
    end
  end

  it "binds the profile and the disassembler to the bare target" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-pin") do |dir|
      path, document = FreestandingSpec.local_manifest(dir)
      document.as_h["profile"] = JSON::Any.new("linux-scheduler-no-alloc-v1")
      File.write(path, document.to_json)
      result = FreestandingSpec.compile(dir, FreestandingSpec::BYTE, "aarch64", manifest: path)
      result.diagnostic.not_nil!.code.to_s.should eq("ToolchainMismatch")
      path, document = FreestandingSpec.local_manifest(dir)
      document["tools"]["llvm_objdump"].as_h["sha256"] = JSON::Any.new("0" * 64)
      File.write(path, document.to_json)
      result = FreestandingSpec.compile(dir, FreestandingSpec::BYTE, "aarch64", manifest: path)
      result.diagnostic.not_nil!.message.should contain("llvm_objdump executable hash")
      Dir.children(dir).sort.should eq(%w(main.adm tools))
    end
  end

  {"malloc", "noredzone", "neon", "alignment", "memset"}.each do |fault|
    it "refuses #{fault} drift before either publication or explanation" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("free-injection") do |dir|
        path, document = FreestandingSpec.local_manifest(dir)
        tool = document["tools"][fault == "memset" ? "llc" : "clang"].as_h
        wrapper = File.join(File.dirname(path), "inject")
        # Exercise the production gates on both sides of O2. Keep the
        # clean header and target. Only the selected stage is changed.
        change, reason = case fault
                         when "malloc"
                           {<<-SH, "unverified call malloc"}
                             awk '{print} /^define .*@prefix[(]/ { print "  %unused = call ptr @malloc(i64 1)" }
                               END { print "declare ptr @malloc(i64)" }' "$out" > "$out.tmp"
                             mv "$out.tmp" "$out"
                             SH
                         when "noredzone", "neon", "alignment"
                           pattern = case fault
                                     when "neon"      then "s/-neon/+neon/g"
                                     when "alignment" then "s/+strict-align/-strict-align/g"
                                     else                  "s/ noredzone / /g"
                                     end
                           {<<-SH, "missing freestanding function attributes"}
                             sed '#{pattern}' "$out" > "$out.tmp"
                             mv "$out.tmp" "$out"
                             SH
                         else
                           {<<-SH, "unproved import memset"}
                             printf '.text\\n.globl prefix\\n.type prefix,%%function\\nprefix:\\n bl memset\\n ret\\n.size prefix,.-prefix\\n' |
                               "#{document["tools"]["clang"]["path"].as_s}" --no-default-config -target aarch64-unknown-none-elf -x assembler -c - -o "$out"
                             SH
                         end
        File.write(wrapper, <<-SH)
          #!/bin/sh
          set -eu
          "#{tool["path"].as_s}" "$@"
          for out do :; done
          case "$out" in
            */build/scheduled.#{fault == "memset" ? "o" : "ll"})
              #{change}
              ;;
          esac
          SH
        File.chmod(wrapper, 0o700)
        tool["path"] = JSON::Any.new(wrapper)
        tool["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(wrapper)))
        File.write(path, document.to_json)
        {false, true}.each do |explain|
          result = FreestandingSpec.compile(dir, FreestandingSpec::BYTE, "aarch64", manifest: path, explain: explain)
          result.explanation.should be_nil
          diagnostic = result.diagnostic.not_nil!
          diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
          diagnostic.message.should contain(reason)
          Dir.children(dir).sort.should eq(%w(main.adm tools))
        end
      end
    end
  end
end
