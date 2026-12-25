require "digest/sha256"
require "json"
require "./native_llvm_target_data"

module AdamasV2
  class NativeTargetFactsError < Exception
  end

  # The oldest processor every machine of a target has. Without it LLVM schedules
  # for a generic one. Clang and rustc use the same baseline for arm64 macOS.
  module NativeTargetCPU
    def self.tool_arguments(triple : String) : Array(String)
      return [] of String unless triple.matches?(/\A(?:arm64|aarch64)-apple-(?:darwin|macosx)[0-9.]*\z/)
      ["-mcpu=apple-m1"]
    end
  end

  # A validated, immutable snapshot of the target inputs used by the instance lane.
  # Construction is deliberately limited to `load`; query consumers recheck the
  # manifest and the pinned files before using the snapshot.
  class NativeTargetFacts
    @manifest_path : String
    @manifest_sha256 : String
    @declared_target : String
    @normalized_llvm_triple : String
    @llvm_data_layout : String
    @minimum_macos_version : String
    @sdk_path : String
    @sdk_version : String
    @sdk_settings_path : String
    @sdk_settings_sha256 : String
    @sdk_tapi_path : String
    @sdk_tapi_sha256 : String
    @sdk_digest_sha256 : String
    @llvm_version : String
    @clang_path : String
    @clang_sha256 : String
    @llvm_library_path : String
    @llvm_library_sha256 : String
    @target_key_sha256 : String

    private def initialize(
      @manifest_path : String,
      @manifest_sha256 : String,
      @declared_target : String,
      @normalized_llvm_triple : String,
      @llvm_data_layout : String,
      @minimum_macos_version : String,
      @sdk_path : String,
      @sdk_version : String,
      @sdk_settings_path : String,
      @sdk_settings_sha256 : String,
      @sdk_tapi_path : String,
      @sdk_tapi_sha256 : String,
      @sdk_digest_sha256 : String,
      @llvm_version : String,
      @clang_path : String,
      @clang_sha256 : String,
      @llvm_library_path : String,
      @llvm_library_sha256 : String,
      @target_key_sha256 : String,
    )
    end

    def self.load(manifest_path : String) : NativeTargetFacts
      path = File.expand_path(manifest_path)
      raw = File.read(path)
      manifest_sha256 = Digest::SHA256.hexdigest(raw)
      document = JSON.parse(raw)

      unless document["schema"].as_i == 1
        mismatch("unsupported native toolchain manifest schema")
      end

      extension = document["native_target_layout"]
      extension_schema = extension["schema"].as_i
      unless extension_schema == 1
        mismatch("unsupported native target layout extension schema")
      end
      extension_keys = extension.as_h.keys.sort
      unless extension_keys == ["llvm_data_layout", "normalized_llvm_triple", "schema"]
        mismatch("native target layout extension has an unexpected shape")
      end

      target = document["target"].as_s
      minimum_macos_version = document["minimum_macos_version"].as_s
      llvm_version = document["llvm_version"].as_s
      normalized_triple = extension["normalized_llvm_triple"].as_s
      expected_data_layout = extension["llvm_data_layout"].as_s
      if normalized_triple.empty? || expected_data_layout.empty?
        mismatch("native target layout facts must be non-empty")
      end

      sdk = document["sdk"]
      sdk_path = sdk["path"].as_s
      sdk_version = sdk["version"].as_s
      settings_path = sdk["settings_path"].as_s
      settings_sha256 = sdk["settings_sha256"].as_s
      unless File.expand_path(settings_path) == File.join(File.expand_path(sdk_path), "SDKSettings.json")
        mismatch("SDK settings path does not identify the declared SDK's SDKSettings.json")
      end
      verify_sha256!(settings_path, settings_sha256, "SDK settings")
      unless File.directory?(sdk_path)
        mismatch("declared macOS SDK is unavailable")
      end
      settings = JSON.parse(File.read(settings_path))
      unless settings["Version"].as_s? == sdk_version
        mismatch("SDK settings version differs from the native manifest")
      end

      sdk_tapi_input = document["link_inputs"].as_a.find do |input|
        input["name"].as_s == "SDK libSystem TAPI stub"
      end || mismatch("native manifest has no SDK libSystem TAPI stub")
      sdk_tapi_path = sdk_tapi_input["path"].as_s
      sdk_tapi_sha256 = sdk_tapi_input["sha256"].as_s
      expected_sdk_tapi_path = File.join(File.expand_path(sdk_path), "usr", "lib", "libSystem.B.tbd")
      unless File.expand_path(sdk_tapi_path) == expected_sdk_tapi_path
        mismatch("SDK TAPI stub path does not belong to the declared SDK")
      end
      verify_sha256!(sdk_tapi_path, sdk_tapi_sha256, "SDK libSystem TAPI stub")
      sdk_digest_sha256 = sdk_digest(
        sdk_path,
        sdk_version,
        settings_path,
        settings_sha256,
        sdk_tapi_path,
        sdk_tapi_sha256,
      )

      expected_link_arguments = [
        "-target", target,
        "-isysroot", sdk_path,
        "-mmacosx-version-min=#{minimum_macos_version}",
        "-fuse-ld=/usr/bin/ld",
      ]
      actual_link_arguments = document["link_arguments"].as_a.map(&.as_s)
      unless actual_link_arguments == expected_link_arguments
        mismatch("native link arguments do not bind the declared target, SDK, and deployment minimum")
      end
      mach_o = document["mach_o"]
      unless mach_o["platform"].as_s == "macOS" &&
             mach_o["minimum_version"].as_s == minimum_macos_version &&
             mach_o["sdk_version"].as_s == sdk_version
        mismatch("Mach-O expectations do not match the declared native target")
      end

      clang = document["tools"]["clang"]
      clang_path = clang["path"].as_s
      clang_sha256 = clang["sha256"].as_s
      verify_sha256!(clang_path, clang_sha256, "pinned clang executable")
      verify_clang_version!(clang_path, clang["version_args"].as_a.map(&.as_s), clang["version_contains"].as_s, sdk)
      clang_triple, clang_data_layout = query_clang_target(
        clang_path,
        target,
        minimum_macos_version,
        sdk_path,
        sdk["developer_dir"].as_s,
      )
      unless clang_triple == normalized_triple
        mismatch("pinned clang target triple differs from native target layout facts: #{clang_triple}")
      end
      unless clang_data_layout == expected_data_layout
        mismatch("pinned clang DataLayout differs from native target layout facts")
      end
      unless normalized_triple.starts_with?("arm64-apple-macosx") && mach_o["cpu_type"].as_s == "arm64"
        mismatch("this instance layout lane supports only the manifest's AArch64 macOS target")
      end

      llvm_input = document["link_inputs"].as_a.find do |input|
        input["name"].as_s == "LLVM shared library"
      end || mismatch("native manifest has no LLVM shared library input")
      llvm_library_path = llvm_input["path"].as_s
      llvm_library_sha256 = llvm_input["sha256"].as_s
      llvm_data_layout = NativeLLVMTargetData.inspect_target(
        llvm_library_path,
        llvm_library_sha256,
        llvm_version,
        normalized_triple,
      )
      unless llvm_data_layout == clang_data_layout
        mismatch("pinned LLVM TargetData differs from the pinned clang target query")
      end

      target_key_sha256 = target_key(
        manifest_sha256,
        target,
        normalized_triple,
        llvm_data_layout,
        minimum_macos_version,
        sdk_path,
        sdk_version,
        settings_path,
        settings_sha256,
        sdk_tapi_path,
        sdk_tapi_sha256,
        sdk_digest_sha256,
        llvm_version,
        clang_path,
        clang_sha256,
        llvm_library_path,
        llvm_library_sha256,
      )

      new(
        path,
        manifest_sha256,
        target,
        normalized_triple,
        llvm_data_layout,
        minimum_macos_version,
        sdk_path,
        sdk_version,
        settings_path,
        settings_sha256,
        sdk_tapi_path,
        sdk_tapi_sha256,
        sdk_digest_sha256,
        llvm_version,
        clang_path,
        clang_sha256,
        llvm_library_path,
        llvm_library_sha256,
        target_key_sha256,
      )
    rescue error : NativeTargetFactsError
      raise error
    rescue error : Exception
      mismatch("native target facts validation failed: #{error.message}")
    end

    def manifest_sha256 : String
      @manifest_sha256.dup
    end

    def declared_target : String
      @declared_target.dup
    end

    def normalized_llvm_triple : String
      @normalized_llvm_triple.dup
    end

    def llvm_data_layout : String
      @llvm_data_layout.dup
    end

    def minimum_macos_version : String
      @minimum_macos_version.dup
    end

    def sdk_version : String
      @sdk_version.dup
    end

    def sdk_settings_sha256 : String
      @sdk_settings_sha256.dup
    end

    def sdk_digest_sha256 : String
      @sdk_digest_sha256.dup
    end

    def llvm_version : String
      @llvm_version.dup
    end

    def llvm_library_path : String
      @llvm_library_path.dup
    end

    def llvm_library_sha256 : String
      @llvm_library_sha256.dup
    end

    def target_key_sha256 : String
      @target_key_sha256.dup
    end

    # Reject a loaded snapshot if its manifest, Clang, SDK settings, or LLVM
    # library have changed since validation.
    def assert_current! : Nil
      unless current_sha256_file(@manifest_path) == @manifest_sha256
        raise NativeTargetFactsError.new("native toolchain manifest changed after target facts were issued")
      end
      verify_current_sha256!(@clang_path, @clang_sha256, "pinned clang executable")
      verify_current_sha256!(@sdk_settings_path, @sdk_settings_sha256, "SDK settings")
      verify_current_sha256!(@sdk_tapi_path, @sdk_tapi_sha256, "SDK libSystem TAPI stub")
      verify_current_sha256!(@llvm_library_path, @llvm_library_sha256, "pinned LLVM shared library")
      unless File.directory?(@sdk_path)
        raise NativeTargetFactsError.new("declared macOS SDK is unavailable after target facts were issued")
      end
    rescue error : NativeTargetFactsError
      raise error
    rescue error : Exception
      raise NativeTargetFactsError.new("native target facts freshness check failed: #{error.message}")
    end

    private def verify_current_sha256!(path : String, expected : String, name : String) : Nil
      unless current_sha256_file(path) == expected
        raise NativeTargetFactsError.new("#{name} hash differs from the manifest")
      end
    end

    private def current_sha256_file(path : String) : String
      unless File.file?(path)
        raise NativeTargetFactsError.new("pinned native target input is missing: #{path}")
      end
      Digest::SHA256.hexdigest do |digest|
        File.open(path) do |file|
          digest.update(file)
        end
      end
    end

    private def self.verify_clang_version!(path : String, args : Array(String), expected : String, sdk : JSON::Any) : Nil
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(
        path,
        args,
        output: stdout,
        error: stderr,
        env: clang_environment(sdk["developer_dir"].as_s, sdk["path"].as_s),
        clear_env: true,
      )
      unless status.success? && (stdout.to_s + stderr.to_s).includes?(expected)
        mismatch("pinned clang version probe differs from the native manifest")
      end
    end

    private def self.query_clang_target(
      clang_path : String,
      target : String,
      minimum_macos_version : String,
      sdk_path : String,
      developer_dir : String,
    ) : Tuple(String, String)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      args = [
        "-target", target,
        "-isysroot", sdk_path,
        "-mmacosx-version-min=#{minimum_macos_version}",
        "-S", "-emit-llvm", "-o", "-", "-x", "c", "/dev/null",
      ]
      status = Process.run(
        clang_path,
        args,
        output: stdout,
        error: stderr,
        env: clang_environment(developer_dir, sdk_path),
        clear_env: true,
      )
      unless status.success?
        mismatch("pinned clang target query failed: #{stderr.to_s.strip}")
      end
      output = stdout.to_s
      {llvm_string_attribute(output, "triple"), llvm_string_attribute(output, "datalayout")}
    end

    private def self.clang_environment(developer_dir : String, sdk_path : String) : Hash(String, String)
      {
        "DEVELOPER_DIR" => developer_dir,
        "SDKROOT"       => sdk_path,
        "PATH"          => "/usr/bin:/bin",
        "LC_ALL"        => "C",
        "TMPDIR"        => ENV["TMPDIR"]? || Dir.tempdir,
      }
    end

    private def self.llvm_string_attribute(output : String, name : String) : String
      prefix = "target #{name} = "
      matches = output.lines.select(&.starts_with?(prefix))
      unless matches.size == 1
        mismatch("pinned clang target query omitted or duplicated target #{name}")
      end
      value = matches[0][prefix.bytesize..].strip
      unless value.starts_with?('"') && value.ends_with?('"') && value.bytesize >= 2
        mismatch("pinned clang target #{name} has an invalid LLVM IR spelling")
      end
      value[1...value.bytesize - 1]
    end

    private def self.verify_sha256!(path : String, expected : String, name : String) : Nil
      unless sha256_file(path) == expected
        mismatch("#{name} hash differs from the native manifest")
      end
    end

    private def self.sha256_file(path : String) : String
      unless File.file?(path)
        mismatch("pinned native target input is missing: #{path}")
      end
      Digest::SHA256.hexdigest do |digest|
        File.open(path) do |file|
          digest.update(file)
        end
      end
    end

    private def self.target_key(
      manifest_sha256 : String,
      target : String,
      normalized_triple : String,
      data_layout : String,
      minimum_macos_version : String,
      sdk_path : String,
      sdk_version : String,
      settings_path : String,
      settings_sha256 : String,
      sdk_tapi_path : String,
      sdk_tapi_sha256 : String,
      sdk_digest_sha256 : String,
      llvm_version : String,
      clang_path : String,
      clang_sha256 : String,
      llvm_library_path : String,
      llvm_library_sha256 : String,
    ) : String
      parts = [
        "adamas-native-target-key-v1",
        manifest_sha256,
        target,
        normalized_triple,
        data_layout,
        minimum_macos_version,
        sdk_path,
        sdk_version,
        settings_path,
        settings_sha256,
        sdk_tapi_path,
        sdk_tapi_sha256,
        sdk_digest_sha256,
        llvm_version,
        clang_path,
        clang_sha256,
        llvm_library_path,
        llvm_library_sha256,
      ]
      material = parts.map { |part| "#{part.bytesize}:#{part}" }.join
      Digest::SHA256.hexdigest(material)
    end

    private def self.sdk_digest(
      sdk_path : String,
      sdk_version : String,
      settings_path : String,
      settings_sha256 : String,
      sdk_tapi_path : String,
      sdk_tapi_sha256 : String,
    ) : String
      parts = [
        "adamas-native-sdk-digest-v1",
        sdk_path,
        sdk_version,
        settings_path,
        settings_sha256,
        sdk_tapi_path,
        sdk_tapi_sha256,
      ]
      material = parts.map { |part| "#{part.bytesize}:#{part}" }.join
      Digest::SHA256.hexdigest(material)
    end

    private def self.mismatch(message : String) : NoReturn
      raise NativeTargetFactsError.new(message)
    end
  end
end
