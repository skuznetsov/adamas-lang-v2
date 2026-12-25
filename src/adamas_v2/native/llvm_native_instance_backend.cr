require "digest/sha256"
require "file_utils"
require "json"
require "./llvm_native_instance_emitter"

module AdamasV2
  class NativeInstanceArtifact
    getter staging_directory : String
    getter executable_path : String
    getter llvm_ir_path : String
    getter bitcode_path : String
    getter optimized_bitcode_path : String
    getter object_path : String
    getter collector_path : String?
    getter optimization : String

    def initialize(
      @staging_directory : String,
      @executable_path : String,
      @llvm_ir_path : String,
      @bitcode_path : String,
      @optimized_bitcode_path : String,
      @object_path : String,
      @collector_path : String?,
      @optimization : String,
    )
    end
  end

  # Typed instance build pipeline kept separate from the scalar/call-graph
  # emitter. It consumes one exact plan and produces a relocatable runtime
  # bundle without mutating the product NativeSlice path.
  class LLVMNativeInstanceBackend
    @manifest_path : String
    @manifest_raw : String
    @manifest : JSON::Any
    @tool_paths : Hash(String, String)
    @tool_environment : Hash(String, String?)

    def initialize(
      manifest_path : String,
      @instance_optimization : NativeInstanceOptimizationMode = NativeInstanceOptimizationMode::Direct,
    )
      @manifest_path = File.expand_path(manifest_path)
      @manifest_raw = File.read(@manifest_path)
      @manifest = JSON.parse(@manifest_raw)
      @tool_paths = {} of String => String
      @tool_environment = {} of String => String?
      initialize_manifest_bindings!
    end

    def compile(
      plan : ProjectNativeInstanceEmissionPlan,
      staging_directory : String,
      mode : String = "release",
    ) : NativeInstanceArtifact
      unless plan.class == ProjectNativeInstanceEmissionPlan
        raise NativeInstanceEmissionError.new("InvalidPlan", "native instance backend requires an exact emission plan")
      end
      unless {"debug", "release", "release-o3"}.includes?(mode)
        raise NativeInstanceEmissionError.new("InvalidOptimization", "native instance backend mode must be debug, release, or release-o3")
      end
      plan.validate!
      facts = plan.runtime_facts
      NativeInstanceRuntimeFacts.assert_issued_current!(facts)
      unless Digest::SHA256.hexdigest(@manifest_raw) == facts.manifest_sha256 &&
             facts.target_key_sha256 == facts.target_facts.target_key_sha256 &&
             facts.target_facts.manifest_sha256 == facts.manifest_sha256
        raise NativeInstanceEmissionError.new("ManifestMismatch", "backend manifest differs from the exact target/runtime facts")
      end
      verify_tools!

      staging = File.expand_path(staging_directory)
      ensure_empty_or_new!(staging)
      work = File.join(staging, "work")
      bundle_root = File.join(staging, "bundle")
      binary_root = File.join(bundle_root, "bin")
      {work, binary_root}.each { |path| Dir.mkdir_p(path) }

      ir_path = File.join(work, "module.ll")
      bitcode_path = File.join(work, "module.bc")
      optimized_path = File.join(work, "module.opt.bc")
      object_path = File.join(work, "module.o")
      executable_path = File.join(binary_root, "program")
      emission = LLVMNativeInstanceEmitter.emit_with_runtime(plan, @instance_optimization)
      collector_path = File.join(bundle_root, facts.bundle_relative_library_path) if emission[:requires_collector]
      Dir.mkdir_p(File.dirname(collector_path)) if collector_path
      File.write(ir_path, emission[:ir])
      run_tool!("llvm_as", [ir_path, "-o", bitcode_path])
      passes = case mode
               when "release"
                 "default<O2>,verify"
               when "release-o3"
                 "default<O3>,verify"
               else
                 "verify"
               end
      target = facts.target_facts.normalized_llvm_triple
      cpu = NativeTargetCPU.tool_arguments(target)
      run_tool!("opt", cpu + ["-passes=#{passes}", bitcode_path, "-o", optimized_path])
      run_tool!("llc", cpu + ["-mtriple=#{target}", "-filetype=obj", optimized_path, "-o", object_path])

      link_arguments = @manifest["link_arguments"].as_a.map(&.as_s)
      if collector = collector_path
        File.copy(facts.library_path, collector)
        verify_file_sha256!(collector, facts.library_sha256, "bundled collector")
        run_tool!("clang", [object_path, collector, "-o", executable_path] + link_arguments + ["-Wl,-rpath,#{facts.executable_rpath}"])
        rewrite_runtime_install_name!(facts, executable_path)
      else
        run_tool!("clang", [object_path, "-o", executable_path] + link_arguments)
      end
      verify_bundle!(facts, executable_path, !collector_path.nil?)

      NativeInstanceArtifact.new(
        staging,
        executable_path,
        ir_path,
        bitcode_path,
        optimized_path,
        object_path,
        collector_path,
        mode,
      )
    rescue error : NativeInstanceEmissionError
      raise error
    rescue error : ProjectNativeInstanceEmissionPlanError
      raise NativeInstanceEmissionError.new(error.code, error.message.not_nil!)
    rescue error : NativeInstanceRuntimeFactsError | NativeTargetFactsError
      raise NativeInstanceEmissionError.new("NativeFactsRejected", "native instance facts became stale before or during compilation")
    rescue error : ArgumentError | IndexError | OverflowError | File::Error | IO::Error
      raise NativeInstanceEmissionError.new("NativeInstanceBuildFailed", "native instance build failed source, layout, or artifact validation")
    end

    private def initialize_manifest_bindings! : Nil
      target = @manifest["target"].as_s
      sdk = @manifest["sdk"]
      @tool_environment = {
        "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
        "SDKROOT"       => sdk["path"].as_s,
        "LDFLAGS"       => nil,
        "CPPFLAGS"      => nil,
      }
      {"llvm_as", "opt", "llc", "clang"}.each do |name|
        tool = @manifest["tools"][name]
        @tool_paths[name] = tool["path"].as_s
      end
      expected_link = [
        "-target", target,
        "-isysroot", sdk["path"].as_s,
        "-mmacosx-version-min=#{@manifest["minimum_macos_version"].as_s}",
        "-fuse-ld=/usr/bin/ld",
      ]
      unless @manifest["link_arguments"].as_a.map(&.as_s) == expected_link
        raise NativeInstanceEmissionError.new("InvalidLinkTarget", "manifest link arguments do not bind target, SDK, and deployment minimum")
      end
    rescue error : Exception
      raise NativeInstanceEmissionError.new("InvalidToolchainManifest", "native instance backend manifest lacks its required pinned tool facts")
    end

    private def verify_tools! : Nil
      {"llvm_as", "opt", "llc", "clang"}.each do |name|
        tool = @manifest["tools"][name]
        path = @tool_paths[name]
        verify_file_sha256!(path, tool["sha256"].as_s, "pinned #{name}")
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(path, tool["version_args"].as_a.map(&.as_s), output: stdout, error: stderr, env: @tool_environment)
        version = stdout.to_s + stderr.to_s
        unless status.success? && version.includes?(tool["version_contains"].as_s)
          raise NativeInstanceEmissionError.new("ToolVersionMismatch", "pinned #{name} version differs from the manifest")
        end
      end
    end

    private def ensure_empty_or_new!(staging : String) : Nil
      if File.symlink?(staging)
        raise NativeInstanceEmissionError.new("UnsafeStagingPath", "native instance staging directory cannot be a symlink")
      end
      if File.directory?(staging)
        entries = Dir.entries(staging).reject { |entry| entry == "." || entry == ".." }
        unless entries.empty?
          raise NativeInstanceEmissionError.new("StagingNotEmpty", "native instance staging directory must be new or empty")
        end
      elsif File.exists?(staging)
        raise NativeInstanceEmissionError.new("UnsafeStagingPath", "native instance staging path exists and is not a directory")
      else
        Dir.mkdir_p(staging)
      end
    end

    private def run_tool!(name : String, arguments : Array(String)) : Nil
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(@tool_paths[name], arguments, output: stdout, error: stderr, env: @tool_environment)
      unless status.success?
        raise NativeInstanceEmissionError.new("ToolFailure", "#{name} failed with exit #{status.exit_code}: #{stderr.to_s.strip}")
      end
    rescue error : NativeInstanceEmissionError
      raise error
    rescue error : Exception
      raise NativeInstanceEmissionError.new("ToolFailure", "cannot run pinned #{name}: #{error.message}")
    end

    private def rewrite_runtime_install_name!(facts : NativeInstanceRuntimeFacts, executable_path : String) : Nil
      tool = "/usr/bin/install_name_tool"
      unless File.file?(tool)
        raise NativeInstanceEmissionError.new("InstallNameToolMissing", "the system install_name_tool required to relocate the collector is unavailable")
      end
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(
        tool,
        ["-change", facts.library_install_name, facts.bundle_install_name, executable_path],
        output: stdout,
        error: stderr,
        env: @tool_environment,
      )
      unless status.success?
        raise NativeInstanceEmissionError.new("InstallNameRewriteFailed", "collector load command could not be rewritten: #{stderr.to_s.strip}")
      end
    end

    private def verify_bundle!(facts : NativeInstanceRuntimeFacts, executable_path : String, requires_collector : Bool) : Nil
      dependency_output = run_system! "/usr/bin/otool", ["-L", executable_path]
      dependency_paths = dependency_output.lines.skip(1).map do |line|
        line.strip.split(/\s+/, 2).first? ||
          raise NativeInstanceEmissionError.new("InvalidRuntimeDependency", "executable dependency entry is empty or malformed")
      end.to_a
      expected_dependencies = if requires_collector
                                (facts.dependency_install_names + [facts.bundle_install_name]).uniq.sort
                              else
                                ["/usr/lib/libSystem.B.dylib"]
                              end
      unless dependency_paths.sort == expected_dependencies
        raise NativeInstanceEmissionError.new("InvalidRuntimeDependency", "executable dependency names differ from the selected runtime profile")
      end
      load_commands = run_system! "/usr/bin/otool", ["-l", executable_path]
      rpaths = [] of String
      awaiting_rpath = false
      load_commands.each_line do |line|
        parts = line.strip.split(/\s+/)
        next if parts.empty?
        if parts == ["cmd", "LC_RPATH"]
          awaiting_rpath = true
        elsif awaiting_rpath && parts.first == "path"
          unless parts.size >= 3
            raise NativeInstanceEmissionError.new("InvalidRuntimeRPath", "executable has a malformed LC_RPATH path record")
          end
          rpaths << parts[1]
          awaiting_rpath = false
        elsif awaiting_rpath && parts.first == "cmd"
          raise NativeInstanceEmissionError.new("InvalidRuntimeRPath", "executable LC_RPATH command has no path record")
        end
      end
      expected_rpaths = requires_collector ? [facts.executable_rpath] : [] of String
      if awaiting_rpath || rpaths != expected_rpaths
        raise NativeInstanceEmissionError.new("InvalidRuntimeRPath", "executable rpaths differ from the selected runtime profile")
      end
      build = run_system! "/usr/bin/vtool", ["-show-build", executable_path]
      parsed = NativeInstanceRuntimeFacts::MachOBuildVersion.parse!(build)
      unless parsed.platform == "MACOS" &&
             parsed.minimum_macos_version == facts.minimum_macos_version &&
             parsed.sdk_version == facts.target_facts.sdk_version
        raise NativeInstanceEmissionError.new("InvalidRuntimeDeployment", "executable deployment target differs from the runtime facts")
      end
    rescue error : NativeInstanceRuntimeFactsError
      raise NativeInstanceEmissionError.new("InvalidRuntimeDeployment", "executable build-version metadata is ambiguous or incomplete")
    end

    private def run_system!(path : String, arguments : Array(String)) : String
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(path, arguments, output: stdout, error: stderr, env: @tool_environment)
      unless status.success?
        raise NativeInstanceEmissionError.new("ArtifactInspectionFailed", "#{File.basename(path)} failed with exit #{status.exit_code}: #{stderr.to_s.strip}")
      end
      stdout.to_s
    rescue error : NativeInstanceEmissionError
      raise error
    rescue error : Exception
      raise NativeInstanceEmissionError.new("ArtifactInspectionFailed", "cannot run #{File.basename(path)}: #{error.message}")
    end

    private def verify_file_sha256!(path : String, expected : String, subject : String) : Nil
      unless File.file?(path) && !File.symlink?(path)
        raise NativeInstanceEmissionError.new("MissingArtifactInput", "#{subject} is missing or symlinked")
      end
      actual = Digest::SHA256.hexdigest(File.read(path))
      unless actual == expected
        raise NativeInstanceEmissionError.new("ArtifactInputMismatch", "#{subject} SHA-256 differs from its manifest binding")
      end
    end
  end
end
