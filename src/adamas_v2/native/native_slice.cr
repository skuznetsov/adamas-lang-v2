require "file_utils"
require "./scalar_ir"
require "./scalar_program"
require "./scalar_lowering"
require "./scalar_function_lowering"
require "./llvm_scalar_backend"

module AdamasV2
  class NativeCompileResult
    getter executable_path : String?
    getter diagnostic : NativeDiagnostic?

    def initialize(@executable_path : String?, @diagnostic : NativeDiagnostic?)
      raise ArgumentError.new("native compile result requires exactly one outcome") if @executable_path.nil? == @diagnostic.nil?
    end

    def success? : Bool
      !@executable_path.nil?
    end
  end

  # Compiles a revision through the bounded parser/lowerer and a pinned LLVM
  # toolchain. Callers cannot inject parse trees or scalar IR.
  class NativeSliceCompiler
    def initialize(@toolchain_manifest : String)
    end

    def compile(
      revision : SourceRevision,
      output_directory : String,
      target : String,
      mode : String = "debug",
      harness : Bool = false,
    ) : NativeCompileResult
      staging = nil.as(String?)
      return failure(NativeDiagnosticCode::BackendFailure, "mode must be debug or release") unless mode.in?("debug", "release")

      toolchain = NativeToolchain.new(@toolchain_manifest)
      unless target == toolchain.target
        return failure(NativeDiagnosticCode::TargetMismatch, "requested target does not match the native toolchain manifest")
      end

      destination = File.expand_path(output_directory)
      if File.exists?(destination) || File.symlink?(destination)
        return failure(NativeDiagnosticCode::OutputExists, "native output destination already exists")
      end

      parse_result = Parser.new(revision).parse
      unless parse_result.status.complete?
        issue = parse_result.issue.not_nil!
        code = issue.code.unsupported_syntax? ? NativeDiagnosticCode::UnsupportedSyntax : NativeDiagnosticCode::ParseFailure
        return NativeCompileResult.new(nil, NativeDiagnostic.new(code, issue.message, issue.range))
      end

      syntax_tree = parse_result.tree.not_nil!
      lowering = ScalarProgramLowerer.new(revision, syntax_tree, parse_result: parse_result).lower
      unless program = lowering.program
        return NativeCompileResult.new(nil, lowering.diagnostic)
      end

      toolchain.verify!
      parent = File.dirname(destination)
      FileUtils.mkdir_p(parent)
      staging = create_staging_directory(parent, File.basename(destination))
      executable_path = LLVMScalarBackend.new(toolchain, @toolchain_manifest).compile(program, staging, harness, mode)
      File.rename(staging, destination)
      staging = nil
      NativeCompileResult.new(File.join(destination, File.basename(executable_path)), nil)
    rescue abort : NativeBackendAbort
      NativeCompileResult.new(nil, NativeDiagnostic.new(abort.code, abort.message || "native compilation failed"))
    rescue error : Exception
      NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::BackendFailure, "native compilation failed: #{error.message}"))
    ensure
      FileUtils.rm_rf(staging) if staging && File.exists?(staging)
    end

    private def create_staging_directory(parent : String, destination_name : String) : String
      100.times do |attempt|
        path = File.join(parent, ".#{destination_name}.adamas-native-#{Process.pid}-#{attempt}")
        begin
          Dir.mkdir(path)
          return path
        rescue error : File::Error
          raise error unless File.exists?(path)
        end
      end
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "cannot reserve a unique native staging directory")
    end

    private def failure(code : NativeDiagnosticCode, message : String) : NativeCompileResult
      NativeCompileResult.new(nil, NativeDiagnostic.new(code, message))
    end
  end
end
