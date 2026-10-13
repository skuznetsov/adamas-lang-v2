module AdamasV2
  # Raised only when the product entrypoint cannot construct its file-backed
  # provider for a missing or non-directory project root.
  class ProjectRootUnavailable < Exception
  end

  class ProductCompileResult
    getter snapshot : ParsedSourceSnapshot
    getter native_result : NativeCompileResult?

    def initialize(@snapshot : ParsedSourceSnapshot, @native_result : NativeCompileResult?)
    end

    def compiled? : Bool
      @snapshot.readiness.ready_for_semantic_phase? && @native_result.try(&.success?) == true
    end
  end

  # Orchestrates one immutable source snapshot into the bounded native path.
  class ProductCompiler
    @session : CompileSession
    @native_compiler : NativeSliceCompiler

    def initialize(*, session : CompileSession, native_compiler : NativeSliceCompiler)
      @session = session
      @native_compiler = native_compiler
    end

    def compile(*, root_path : String, output_directory : String, target : String, mode : String) : ProductCompileResult
      snapshot = @session.run(root_path: root_path, target: target)
      unless snapshot.readiness.ready_for_semantic_phase? && !snapshot.sources.contains_pinned_sources?
        return ProductCompileResult.new(snapshot, nil)
      end

      native_result = @native_compiler.compile(
        snapshot,
        output_directory,
        target,
        mode,
        harness: false
      )
      ProductCompileResult.new(snapshot, native_result)
    end
  end
end
