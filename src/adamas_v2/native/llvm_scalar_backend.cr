require "digest/sha256"
require "file_utils"
require "json"

module AdamasV2
  private class NativeBackendAbort < Exception
    getter code : NativeDiagnosticCode

    def initialize(@code : NativeDiagnosticCode, message : String)
      super(message)
    end
  end

  private class NativeToolchain
    getter target : String

    @manifest_path : String
    @root : String
    @document : JSON::Any
    @target : String

    def initialize(@manifest_path : String)
      @manifest_path = File.expand_path(@manifest_path)
      @root = File.expand_path("../..", File.dirname(@manifest_path))
      @document = JSON.parse(File.read(@manifest_path))
      @target = @document["target"].as_s
    end

    def verify! : Nil
      verify_oracle_manifest!
      verify_sdk!
      verify_declared_arguments!
      verify_tools!
      verify_resolved_linker!
      verify_link_inputs!
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, "native toolchain verification failed: #{error.message}")
    end

    def tool_path(name : String) : String
      @document["tools"][name]["path"].as_s
    end

    def link_arguments : Array(String)
      @document["link_arguments"].as_a.map(&.as_s)
    end

    private def verify_oracle_manifest! : Nil
      reference = @document["oracle_manifest"]
      path = File.expand_path(File.join(@root, reference["path"].as_s))
      verify_hash!(path, reference["sha256"].as_s, "pinned oracle manifest")
    end

    private def verify_sdk! : Nil
      sdk = @document["sdk"]
      settings_path = sdk["settings_path"].as_s
      verify_hash!(settings_path, sdk["settings_sha256"].as_s, "SDK settings")
      settings = JSON.parse(File.read(settings_path))
      version = settings["Version"].as_s?
      unless version == sdk["version"].as_s
        mismatch("SDK settings version differs from the native manifest")
      end

      configured_sdk = File.expand_path(sdk["path"].as_s)
      unless File.directory?(configured_sdk)
        mismatch("declared macOS SDK is unavailable")
      end
      verify_hash!(@document["link_inputs"].as_a.find { |input| input["name"].as_s == "SDK libSystem TAPI stub" }.not_nil!["path"].as_s,
        @document["link_inputs"].as_a.find { |input| input["name"].as_s == "SDK libSystem TAPI stub" }.not_nil!["sha256"].as_s,
        "SDK libSystem TAPI stub")
    end

    private def verify_tools! : Nil
      @document["tools"].as_h.each do |name, tool|
        path = tool["path"].as_s
        verify_hash!(path, tool["sha256"].as_s, "#{name} executable")
        args = tool["version_args"].as_a.map(&.as_s)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        environment = {
          "DEVELOPER_DIR" => @document["sdk"]["developer_dir"].as_s,
          "SDKROOT"       => @document["sdk"]["path"].as_s,
          "LDFLAGS"       => nil,
          "CPPFLAGS"      => nil,
        }
        status = Process.run(path, args, output: stdout, error: stderr, env: environment)
        unless status.success?
          mismatch("#{name} version probe failed: #{stderr.to_s.strip}")
        end
        version_output = stdout.to_s + stderr.to_s
        unless version_output.includes?(tool["version_contains"].as_s)
          mismatch("#{name} version output differs from the native manifest: #{version_output.inspect}")
        end
      end
      unless @document["llvm_version"].as_s == "22.1.8"
        mismatch("unsupported LLVM version in native manifest")
      end
    end

    private def verify_resolved_linker! : Nil
      linker = @document["resolved_linker"]
      expected_path = linker["path"].as_s
      environment = tool_environment
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(linker["resolver"].as_s, linker["resolver_args"].as_a.map(&.as_s), output: stdout, error: stderr, env: environment)
      unless status.success? && stdout.to_s.strip == expected_path
        mismatch("xcrun did not resolve the declared native linker: #{stdout.to_s.strip}")
      end

      verify_hash!(expected_path, linker["sha256"].as_s, "resolved linker executable")
      version_stdout = IO::Memory.new
      version_stderr = IO::Memory.new
      version_status = Process.run(expected_path, linker["version_args"].as_a.map(&.as_s), output: version_stdout, error: version_stderr, env: environment)
      version_output = version_stdout.to_s + version_stderr.to_s
      unless version_status.success? && version_output.includes?(linker["version_contains"].as_s)
        mismatch("resolved linker version differs from the native manifest: #{version_output.inspect}")
      end
    end

    private def verify_link_inputs! : Nil
      @document["link_inputs"].as_a.each do |input|
        verify_hash!(input["path"].as_s, input["sha256"].as_s, input["name"].as_s)
      end
    end

    private def verify_declared_arguments! : Nil
      sdk = @document["sdk"]
      expected = [
        "-target", @target,
        "-isysroot", sdk["path"].as_s,
        "-mmacosx-version-min=#{@document["minimum_macos_version"].as_s}",
        "-fuse-ld=/usr/bin/ld",
      ]
      unless link_arguments == expected
        mismatch("native link arguments must explicitly pin target, SDK, deployment minimum, and /usr/bin/ld")
      end
      unless @document["tools"]["linker"]["path"].as_s == "/usr/bin/ld"
        mismatch("native linker path must be /usr/bin/ld")
      end
      resolved_linker = @document["resolved_linker"]
      unless resolved_linker["resolver"].as_s == "/usr/bin/xcrun" &&
             resolved_linker["resolver_args"].as_a.map(&.as_s) == ["--find", "ld"] &&
             resolved_linker["path"].as_s == File.join(sdk["developer_dir"].as_s, "usr/bin/ld")
        mismatch("resolved linker must be the explicit DeveloperDir tool selected by xcrun")
      end
      mach_o = @document["mach_o"]
      unless mach_o["cpu_type"].as_s == "arm64" &&
             mach_o["platform"].as_s == "macOS" &&
             mach_o["minimum_version"].as_s == @document["minimum_macos_version"].as_s &&
             mach_o["sdk_version"].as_s == sdk["version"].as_s
        mismatch("Mach-O expectations do not match the declared native target")
      end
    end

    private def verify_hash!(path : String, expected : String, name : String) : Nil
      unless File.file?(path)
        mismatch("#{name} is missing: #{path}")
      end
      actual = Digest::SHA256.hexdigest(File.read(path))
      unless actual == expected
        mismatch("#{name} hash differs from the native manifest: #{path}")
      end
    end

    private def tool_environment : Hash(String, String?)
      {
        "DEVELOPER_DIR" => @document["sdk"]["developer_dir"].as_s,
        "SDKROOT"       => @document["sdk"]["path"].as_s,
        "LDFLAGS"       => nil,
        "CPPFLAGS"      => nil,
      }
    end

    private def mismatch(message : String) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, message)
    end
  end

  private class ScalarLLVMEmitter
    @tree : ScalarTree
    @harness : Bool
    @lines : Array(String)
    @next_temporary : Int32
    @next_label : Int32

    def initialize(@tree : ScalarTree, @harness : Bool)
      @lines = [] of String
      @next_temporary = 0
      @next_label = 0
    end

    def emit : String
      @lines << "source_filename = \"adamas-v2-scalar\""
      @lines << "declare { i32, i1 } @llvm.sadd.with.overflow.i32(i32, i32)"
      @lines << "declare { i32, i1 } @llvm.smul.with.overflow.i32(i32, i32)"
      @lines << "declare void @llvm.trap()"
      if @harness
        @lines << "declare i32 @printf(ptr, ...)"
        add_format("fmt_no_value", "NO_VALUE\n")
        add_format("fmt_value", "VALUE %d\n")
        add_format("fmt_overflow", "OVERFLOW\n")
      end
      @lines << ""
      emit_evaluator
      @lines << ""
      @harness ? emit_harness_main : emit_product_main
      @lines.join("\n") + "\n"
    end

    private def emit_evaluator : Nil
      @lines << "define i1 @adamas_eval(ptr %out, ptr %has_value) {"
      @lines << "entry:"
      @tree.local_count.times do |slot|
        @lines << "  %local#{slot} = alloca i32, align 4"
      end
      @lines << "  store i1 false, ptr %has_value, align 1"
      root = @tree.resolve(@tree.root)
      last_value = nil.as(String?)
      root.children.each do |child|
        last_value = emit_value(child)
      end
      if value = last_value
        @lines << "  store i32 #{value}, ptr %out, align 4"
        @lines << "  store i1 true, ptr %has_value, align 1"
      end
      @lines << "  ret i1 false"
      @lines << "}"
    end

    private def emit_value(ref : NodeRef) : String?
      node = @tree.resolve(ref)
      case node.kind
      when .sequence?
        last = nil.as(String?)
        node.children.each { |child| last = emit_value(child) }
        last
      when .group?
        emit_value(node.children.first)
      when .int32_literal?
        node.value.not_nil!.to_s
      when .local_read?
        temporary = temp
        @lines << "  #{temporary} = load i32, ptr %local#{node.local_slot.not_nil!}, align 4"
        temporary
      when .assign?
        value = emit_value(node.children.first).not_nil!
        @lines << "  store i32 #{value}, ptr %local#{node.local_slot.not_nil!}, align 4"
        value
      when .add_checked?, .multiply_checked?
        left = emit_value(node.children.first).not_nil!
        right = emit_value(node.children.last).not_nil!
        intrinsic = node.kind.add_checked? ? "sadd" : "smul"
        pair = temp
        result = temp
        overflow = temp
        label_id = @next_label
        @next_label += 1
        overflow_label = "overflow.#{label_id}"
        continue_label = "continue.#{label_id}"
        @lines << "  #{pair} = call { i32, i1 } @llvm.#{intrinsic}.with.overflow.i32(i32 #{left}, i32 #{right})"
        @lines << "  #{result} = extractvalue { i32, i1 } #{pair}, 0"
        @lines << "  #{overflow} = extractvalue { i32, i1 } #{pair}, 1"
        @lines << "  br i1 #{overflow}, label %#{overflow_label}, label %#{continue_label}"
        @lines << "#{overflow_label}:"
        @lines << "  ret i1 true"
        @lines << "#{continue_label}:"
        result
      else
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unknown scalar node in LLVM emitter")
      end
    end

    private def emit_product_main : Nil
      @lines << "define i32 @main() {"
      @lines << "entry:"
      @lines << "  %out = alloca i32, align 4"
      @lines << "  %has_value = alloca i1, align 1"
      @lines << "  %overflow_result = call i1 @adamas_eval(ptr %out, ptr %has_value)"
      @lines << "  br i1 %overflow_result, label %overflow_path, label %success"
      @lines << "overflow_path:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      @lines << "success:"
      @lines << "  ret i32 0"
      @lines << "}"
    end

    private def emit_harness_main : Nil
      @lines << "define i32 @main() {"
      @lines << "entry:"
      @lines << "  %out = alloca i32, align 4"
      @lines << "  %has_value = alloca i1, align 1"
      @lines << "  %overflow_result = call i1 @adamas_eval(ptr %out, ptr %has_value)"
      @lines << "  br i1 %overflow_result, label %overflow_path, label %success"
      @lines << "overflow_path:"
      emit_printf("fmt_overflow")
      @lines << "  ret i32 0"
      @lines << "success:"
      @lines << "  %present = load i1, ptr %has_value, align 1"
      @lines << "  br i1 %present, label %print_value, label %print_no_value"
      @lines << "print_no_value:"
      emit_printf("fmt_no_value")
      @lines << "  br label %exit"
      @lines << "print_value:"
      @lines << "  %value = load i32, ptr %out, align 4"
      emit_printf("fmt_value", "%value")
      @lines << "  br label %exit"
      @lines << "exit:"
      @lines << "  ret i32 0"
      @lines << "}"
    end

    private def emit_printf(name : String, value : String? = nil) : Nil
      text = name.sub("fmt_", "")
      format = {"no_value" => "NO_VALUE\n", "value" => "VALUE %d\n", "overflow" => "OVERFLOW\n"}[text]
      length = format.bytesize + 1
      pointer = temp
      @lines << "  #{pointer} = getelementptr inbounds [#{length} x i8], ptr @#{name}, i64 0, i64 0"
      if value
        @lines << "  call i32 (ptr, ...) @printf(ptr #{pointer}, i32 #{value})"
      else
        @lines << "  call i32 (ptr, ...) @printf(ptr #{pointer})"
      end
    end

    private def add_format(name : String, text : String) : Nil
      bytes = text.to_slice
      escaped = String.build do |output|
        bytes.each do |byte|
          if byte >= 0x20_u8 && byte <= 0x7e_u8 && byte != '"'.ord.to_u8 && byte != '\\'.ord.to_u8
            output << byte.chr
          else
            output << '\\'
            output << byte.to_s(16).upcase.rjust(2, '0')
          end
        end
        output << "\\00"
      end
      @lines << "@#{name} = private unnamed_addr constant [#{bytes.size + 1} x i8] c\"#{escaped}\", align 1"
    end

    private def temp : String
      name = "%t#{@next_temporary}"
      @next_temporary += 1
      name
    end
  end

  private class LLVMScalarBackend
    @manifest : JSON::Any

    def initialize(@toolchain : NativeToolchain, manifest_path : String)
      @manifest = JSON.parse(File.read(manifest_path))
    end

    def compile(tree : ScalarTree, staging : String, harness : Bool, mode : String) : String
      ir_path = File.join(staging, "module.ll")
      bitcode_path = File.join(staging, "module.bc")
      optimized_path = File.join(staging, "module.opt.bc")
      object_path = File.join(staging, "module.o")
      executable_path = File.join(staging, "program")
      File.write(ir_path, ScalarLLVMEmitter.new(tree, harness).emit)

      run!("llvm_as", [ir_path, "-o", bitcode_path])
      passes = mode == "release" ? "default<O2>,verify" : "verify"
      run!("opt", ["-passes=#{passes}", bitcode_path, "-o", optimized_path])
      run!("llc", ["-mtriple=#{@toolchain.target}", "-filetype=obj", optimized_path, "-o", object_path])
      run!("clang", [object_path, "-o", executable_path] + @toolchain.link_arguments)
      validate_mach_o!(executable_path)
      executable_path
    end

    private def run!(name : String, args : Array(String)) : Nil
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      sdk = @manifest["sdk"]
      environment = {
        "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
        "SDKROOT"       => sdk["path"].as_s,
        "LDFLAGS"       => nil,
        "CPPFLAGS"      => nil,
      }
      status = Process.run(@toolchain.tool_path(name), args, output: stdout, error: stderr, env: environment)
      unless status.success?
        message = "#{name} failed (#{status.exit_code}): #{stderr.to_s.strip}"
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, message)
      end
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "cannot run #{name}: #{error.message}")
    end

    private def validate_mach_o!(path : String) : Nil
      contents = File.read(path)
      bytes = contents.to_slice
      unless bytes.size >= 32 && little_u32(bytes, 0) == 0xfeedfacf_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked output is not a 64-bit little-endian Mach-O")
      end
      unless little_u32(bytes, 4) == 0x0100000c_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O CPU type is not arm64")
      end
      unless little_u32(bytes, 12) == 2_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O file type is not an executable")
      end
      command_count = little_u32(bytes, 16)
      command_bytes_end = 32_i64 + little_u32(bytes, 20).to_i64
      if command_bytes_end > bytes.size
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "truncated Mach-O load-command area")
      end
      cursor = 32
      build_version_count = 0
      command_count.times do
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "truncated Mach-O load command") if cursor + 8 > command_bytes_end
        command = little_u32(bytes, cursor)
        command_size = little_u32(bytes, cursor + 4)
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "invalid Mach-O load command size") if command_size < 8 || cursor + command_size > command_bytes_end
        if command == 0x32_u32
          raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "invalid LC_BUILD_VERSION size") if command_size < 24
          platform = little_u32(bytes, cursor + 8)
          minimum = little_u32(bytes, cursor + 12)
          sdk = little_u32(bytes, cursor + 16)
          expected = @manifest["mach_o"]
          unless platform == 1 && minimum == packed_version(expected["minimum_version"].as_s) && sdk == packed_version(expected["sdk_version"].as_s)
            raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O deployment or SDK version differs from the native manifest")
          end
          build_version_count += 1
        end
        cursor += command_size
      end
      unless cursor == command_bytes_end
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "Mach-O load-command sizes do not match sizeofcmds")
      end
      unless build_version_count == 1
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O must have one LC_BUILD_VERSION command")
      end
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "cannot validate linked Mach-O: #{error.message}")
    end

    private def little_u32(bytes : Bytes, offset : Int32) : UInt32
      raise IndexError.new("truncated 32-bit Mach-O field") if offset < 0 || offset + 4 > bytes.size
      bytes[offset].to_u32 |
        (bytes[offset + 1].to_u32 << 8) |
        (bytes[offset + 2].to_u32 << 16) |
        (bytes[offset + 3].to_u32 << 24)
    end

    private def packed_version(version : String) : UInt32
      parts = version.split('.').map(&.to_u32)
      raise ArgumentError.new("version requires major and minor components") if parts.size < 2 || parts.size > 3
      patch = parts[2]? || 0_u32
      raise ArgumentError.new("version component is outside Mach-O encoding") if parts[0] > 0xffff_u32 || parts[1] > 0xff_u32 || patch > 0xff_u32
      (parts[0] << 16) | (parts[1] << 8) | patch
    end
  end
end
