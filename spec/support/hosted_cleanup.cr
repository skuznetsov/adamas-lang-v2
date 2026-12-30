require "spec"
require "json"
require "../../src/adamas_v2"
require "./native_instance_bridge"
require "./toolchain_manifest"

module AdamasV2::SpecSupport::HostedCleanup
  def self.session(directory : String, *, project : Bool = false) : AdamasV2::CompileSession
    AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: directory, workspace_id: "hosted-scope-cleanup", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      experimental_adamas: true,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: project ? 8 : 1, max_require_edges: project ? 16 : 1, max_dependency_depth: project ? 4 : 1,
        max_file_bytes: 16_384_i64, max_aggregate_bytes: project ? 65_536_i64 : 16_384_i64,
        parse_budget: AdamasV2::ParseBudget.new,
      ),
    )
  end

  def self.refuse_descriptor(source : String, reason : String, code : String = "InvalidType") : Nil
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("descriptor-refusal") do |directory|
      root = File.join(directory, "main.adm")
      File.write(root, source)
      snapshot = session(directory).run(root_path: root)
      snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
      {"debug", "release"}.each do |mode|
        result = compiler.compile(snapshot, File.join(directory, mode), AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
        result.success?.should be_false, source
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq(code), diagnostic.message
        diagnostic.message.should contain(reason)
        diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
        Dir.children(directory).should eq(["main.adm"])
      end
    end
  end

  # Exercise the same logic with more words per pull and reversed enum tags.
  def self.descriptor_words(source : String, count : Int32) : String
    fields = Array.new(count * 2) { |i| "b#{i}" }
    types = fields.map { |name| "#{name} : Int32" }.join(", ")
    sum = Array.new(count) { |i| "b#{2 * i} * 256 + b#{2 * i + 1}" }.join(" + ")
    source.sub("Item(high : Int32, low : Int32)\n  End", "End\n  Item(#{types})")
      .gsub("Item(_, _)", "Item(#{fields.map { "_" }.join(", ")})")
      .sub("Item(high, low)", "Item(#{fields.join(", ")})")
      .sub("high * 256 + low", sum)
  end

  def self.check(mode : String, extension : String, source : String, client : String, *, trap : Bool = false, descriptor : Bool = false, pending : Bool = false, scheduler_selectors : Array(Int32)? = nil, interposer : String? = nil, replay : Bool = false, compare_native : Bool = false, profile : Bool = false, modules : Hash(String, String)? = nil) : Nil
    manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scope-cleanup") do |directory|
      root = File.join(directory, "main.adm")
      output = File.join(directory, "product")
      File.write(root, source)
      modules.try &.each { |name, body| File.write(File.join(directory, name), body) }
      witness = File.join(directory, "witness.c")
      File.write(witness, client)
      product = AdamasV2::ProductCompiler.new(
        session: session(directory, project: !modules.nil?), native_compiler: AdamasV2::NativeSliceCompiler.new(manifest_path, scheduler_replay: replay, scheduler_profile: profile),
      ).compile(root_path: root, output_directory: output, target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: mode)
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                        product.snapshot.diagnostics.first?.try(&.message)
      paths = product.native_result.not_nil!.export_paths.not_nil!
      manifest = JSON.parse(File.read(manifest_path))
      if descriptor || pending || scheduler_selectors
        header = File.read(paths[:header_path])
        if scheduler_selectors
          if scheduler_selectors.includes?(397)
            header.should contain("SIGPIPE")
            header.should match(/int32_t \* \/\* (read\/)?write \*\//)
          end
          if scheduler_selectors.includes?(396)
            header.should match(/int32_t \* \/\* read(\/write)? \*\//)
          end
        else
          header.should contain("exclusive descriptor slot")
        end
        nm = File.join(File.dirname(manifest["tools"]["clang"]["path"].as_s), "llvm-nm")
        symbols = IO::Memory.new
        Process.run(nm, ["-u", "-j", paths[:object_path]], output: symbols).success?.should be_true
        imports = pending ? %w(___error _clock_gettime_nsec_np _close _fcntl _poll _read) : %w(___error _close _read)
        imports = %w(___stack_chk_guard) if scheduler_selectors
        symbols.to_s.lines.map(&.strip).sort.should eq(imports)
        if expected = scheduler_selectors
          objdump = File.join(File.dirname(nm), "llvm-objdump")
          disassembly = IO::Memory.new
          Process.run(objdump, ["-d", "--no-show-raw-insn", "--no-print-imm-hex", paths[:object_path]], output: disassembly).success?.should be_true
          instructions = disassembly.to_s.lines.select { |line| line.matches?(/^\s*[0-9a-f]+:\s+/) }
          selectors = [] of Int32
          instructions.each_with_index do |line, index|
            next unless line.matches?(/\bsvc\b/)
            line.should match(/\bsvc\s+#(?:128|0x80)\s*$/)
            index.should be > 0
            previous = instructions[index - 1]
            match = previous.match(/\bmov\s+x16,\s*#(-?\d+)(?:\s|$)/)
            match.should_not be_nil, "unexpected syscall selector: #{previous}#{line}"
            selectors << match.not_nil![1].to_i
          end
          selectors.sort.should eq(expected.sort)
        end
      end
      sdk = manifest["sdk"]
      executable = File.join(directory, "witness-#{extension}")
      language = extension == "cpp" ? ["-std=c++17", "-x", "c++"] : ["-std=c11", "-x", "c"]
      arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path=")) +
                  language + ["-Wall", "-Wextra", "-Werror", "-I", File.dirname(paths[:header_path]),
                              witness, "-x", "none",
                              paths[:object_path], "-o", executable]
      if compare_native
        raise "native comparison requires replay" unless replay
        native = AdamasV2::NativeSliceCompiler.new(manifest_path).compile(
          product.snapshot, File.join(directory, "native"), AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
        native.success?.should be_true, native.diagnostic.try(&.message)
        built = native.export_paths.not_nil!
        File.rename(paths[:header_path], File.join(output, "replay_export.h"))
        File.copy(built[:header_path], paths[:header_path])
        arguments << built[:object_path]
      end
      log = IO::Memory.new
      clang = manifest["tools"]["clang"]["path"].as_s
      env = {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s}
      if interposer
        library = File.join(directory, "observe.dylib")
        flags = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
        flags += %w(-std=c11 -Wall -Wextra -Werror -dynamiclib) + [interposer, "-o", library]
        Process.run(clang, flags, env: env, output: log, error: log).success?.should be_true, log.to_s
        arguments << library
      end
      status = Process.run(clang, arguments, env: env, output: log, error: log)
      status.success?.should be_true, log.to_s
      log = IO::Memory.new
      status = Process.run(executable, output: log, error: log)
      if trap
        status.exit_signal?.should eq(Signal::TRAP), log.to_s
      else
        status.success?.should be_true, "witness exited #{status}: #{log}"
      end
      log.to_s.should eq("")
    end
  end
end
