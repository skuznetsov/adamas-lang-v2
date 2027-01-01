require "file_utils"
require "./project_native_instance_slice_compiler"
require "./scalar_restriction_preflight"
require "./scalar_ir"
require "./scalar_program"
require "./scalar_lowering"
require "./scalar_function_lowering"
require "./project_scalar_lowering"
require "./project_scalar_emission_plan"
require "./project_native_call_graph_builder"
require "./project_native_call_graph_emission_plan"
require "./llvm_scalar_backend"
require "./scheduler/backend"

module AdamasV2
  class NativeCompileResult
    getter executable_path : String?
    getter diagnostic : NativeDiagnostic?
    getter explanation : SchedulerExplanation?
    getter export_paths : NamedTuple(object_path: String, header_path: String)?

    def initialize(
      @executable_path : String?,
      @diagnostic : NativeDiagnostic?,
      *,
      @export_paths : NamedTuple(object_path: String, header_path: String)? = nil,
      @explanation : SchedulerExplanation? = nil,
    )
      unless {@executable_path, @diagnostic, @export_paths, @explanation}.count { |outcome| !outcome.nil? } == 1
        raise ArgumentError.new("native compile result requires exactly one outcome")
      end
    end

    def success? : Bool
      @diagnostic.nil?
    end
  end

  # Compiles a revision through the bounded parser/lowerer and a pinned LLVM
  # toolchain. Callers cannot inject parse trees or scalar IR.
  class NativeSliceCompiler
    def initialize(
      @toolchain_manifest : String,
      @pinned_environment : PinnedCrystalSourceEnvironment? = nil,
      *,
      @scalar_optimization : ScalarOptimizationMode = ScalarOptimizationMode::Direct,
      @instance_optimization : NativeInstanceOptimizationMode = NativeInstanceOptimizationMode::Direct,
      @scheduler_replay : Bool = false,
      @scheduler_profile : Bool = false,
      @scheduler_explain : Bool = false,
    )
    end

    # Project compilation stays source-only: callers supply the captured and
    # parsed closure, while ownership, admission, lowering, and emission remain
    # inside this compiler boundary.
    def compile(
      parsed : ParsedSourceSnapshot,
      output_directory : String,
      target : String,
      mode : String = "debug",
      harness : Bool = false,
    ) : NativeCompileResult
      staging = nil.as(String?)
      if @scheduler_profile && @scheduler_replay
        return failure(NativeDiagnosticCode::UnsupportedSyntax, "scheduler profile cannot be combined with scheduler replay")
      end
      return failure(NativeDiagnosticCode::InvalidScalarTree, "project snapshot must be an exact ParsedSourceSnapshot") unless parsed.class == ParsedSourceSnapshot

      return failure(NativeDiagnosticCode::BackendFailure, "mode must be debug or release") unless mode.in?("debug", "release")

      toolchain = NativeToolchain.new(@toolchain_manifest)
      unless target == toolchain.target
        return failure(NativeDiagnosticCode::TargetMismatch, "requested target does not match the native toolchain manifest")
      end

      destination = @scheduler_explain ? File.join(Dir.tempdir, "explain") : File.expand_path(output_directory)
      if !@scheduler_explain && (File.exists?(destination) || File.symlink?(destination))
        return failure(NativeDiagnosticCode::OutputExists, "native output destination already exists")
      end

      case seal = ProjectSourceOrigins.seal(parsed, project_source_budget)
      when ProjectSourceOriginsSealed
        origins = seal.origins
      when ProjectSourceOriginsUnavailable
        code = seal.reason.budget_exceeded? ? NativeDiagnosticCode::BudgetExceeded : NativeDiagnosticCode::UnsupportedSyntax
        return failure(code, seal.message)
      when ProjectSourceOriginsRejected
        diagnostic = seal.diagnostic
        code = project_source_diagnostic_code(diagnostic.code)
        return NativeCompileResult.new(nil, NativeDiagnostic.new(code, diagnostic.message, diagnostic.span))
      else
        return failure(NativeDiagnosticCode::InvalidScalarTree, "project source validation returned an unsupported result")
      end

      freestanding = SchedulerKernel.freestanding?(target)
      if freestanding && (@scheduler_replay || @scheduler_profile || harness || @pinned_environment)
        return failure(NativeDiagnosticCode::TargetMismatch,
          "freestanding requires an Adamas export without replay, profiling, a harness or a Crystal environment")
      end
      restrictions = ScalarRestrictionNativePreflight.new(origins)
      # Only a fully lowered, sealed scheduler program may vouch for its
      # passive declaration nodes. Other project routes get no exemptions.
      if restrictions.scheduler_eligible?
        scheduled = SchedulerProgram.lower?(origins, replay: @scheduler_replay, profile: @scheduler_profile,
          explain: @scheduler_explain, freestanding: freestanding)
      end
      if @scheduler_explain && !scheduled
        return failure(NativeDiagnosticCode::UnsupportedSyntax, "explain requires a scheduled Adamas program")
      end
      if @scheduler_profile && (!scheduled || scheduled.name.nil? || !scheduled.no_alloc?)
        return failure(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduler profile requires a scheduled no alloc Adamas export")
      end
      # An async declaration must never reach a synchronous lowering path,
      # even in a required unit or alongside an incompatible contract.
      if !scheduled && (worker = restrictions.async_worker)
        return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
          "async def requires a scheduled Adamas program with compatible contracts", worker))
      end
      if @scheduler_replay && (!scheduled || scheduled.name.nil? || !scheduled.no_alloc?)
        return failure(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduler replay requires a scheduled no alloc Adamas export")
      end
      elf = SchedulerKernel.elf?(target)
      if freestanding && (!scheduled || !scheduled.name || !scheduled.no_alloc?)
        return failure(NativeDiagnosticCode::TargetMismatch, "freestanding requires a closed no alloc Adamas export")
      end
      if SchedulerKernel.linux?(target) && (!scheduled || !scheduled.no_alloc? || @pinned_environment)
        return failure(NativeDiagnosticCode::TargetMismatch,
          "Linux requires a closed no alloc Adamas scheduler without a Crystal source environment")
      end
      # A checked named contract has no native lowering. This is a terminal
      # diagnostic, even when aggregate macro coverage is incomplete.
      if clause = restrictions.named_constraint
        diagnostic = ProjectNativeGenericDiagnostic.named_constraint(origins, project_source_budget, clause)
        return NativeCompileResult.new(nil, diagnostic)
      end
      if private_span = restrictions.private_inference
        if origins.origin_count != 1 || origins.adamas_modules? || !origins.root_origin.tree.root_c_exports.empty? ||
           restrictions.required? || restrictions.user_contract || restrictions.cleanup || restrictions.method_contract || restrictions.no_raise_method
          return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
            "inferred private signatures require a single scalar graph without exports or effect contracts", private_span))
        end
      end
      # A fully lowered scheduler uses only the pinned frontend's declaration
      # inventory. It never resolves Crystal calls for a cross target. This
      # admission cannot flow into the ordinary target-dependent lanes.
      source_target = elf ? PinnedCrystalProfileLock::TARGET : target
      macro_call_admission = ProjectNativeMacroCallAdmission.capture_project(
        origins, project_source_budget, source_target, @pinned_environment, scheduled,
      )
      if refusal = macro_call_admission.project_effects_refusal
        return NativeCompileResult.new(nil, NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          refusal.message,
          refusal.span,
        ))
      end

      if scheduled
        if elf
          toolchain.verify_elf_scheduler!
        elsif toolchain.target == PinnedCrystalProfileLock::TARGET
          toolchain.verify!
        else
          return failure(NativeDiagnosticCode::TargetMismatch, "unsupported scheduler target")
        end
        parent = File.dirname(destination)
        FileUtils.mkdir_p(parent)
        task_stage = create_staging_directory(parent, File.basename(destination))
        staging = task_stage
        result = LLVMScalarBackend.new(toolchain, @toolchain_manifest).compile_scheduler(scheduled, task_stage, destination, mode, harness)
        if @scheduler_explain
          # The normal ensure removes this private stage on every return.
          return result unless result.success?
          return NativeCompileResult.new(nil, nil, explanation: scheduled.explanation)
        end
        File.rename(task_stage, destination)
        staging = nil
        return result
      end
      if restrictions.user_contract && (collision = restrictions.collision)
        return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::InvalidContract,
          "a declaration conflicts with contract syntax. Use an explicit receiver for a method call or rename the conflicting declaration", collision))
      end
      if clause = restrictions.cleanup
        if restrictions.has_classes? && !restrictions.scalar_export_objects?(origins)
          return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
            "scope cleanup requires a concrete scalar function outside the instance runtime", clause))
        end
        return compile_scalar_project(origins, destination, toolchain, mode, harness, macro_call_admission)
      end
      if profile = restrictions.mixed_profile(origins)
        plan = begin
          MixedStackPlan.build(origins, profile, macro_call_admission, @pinned_environment)
        rescue abort : ScalarBudgetExceeded
          return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, abort.message.not_nil!, abort.range))
        rescue error : ArgumentError | IndexError | OverflowError
          return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree,
            "mixed stack validation failed: #{error.message}", profile.tree.resolve(profile.tree.root).span))
        end
        toolchain.verify!
        parent = File.dirname(destination)
        FileUtils.mkdir_p(parent)
        mixed_stage = create_staging_directory(parent, File.basename(destination))
        staging = mixed_stage
        executable_path = LLVMScalarBackend.new(toolchain, @toolchain_manifest).compile(plan, mixed_stage, harness, mode)
        File.rename(mixed_stage, destination)
        staging = nil
        return NativeCompileResult.new(File.join(destination, File.basename(executable_path)), nil)
      end
      if span = restrictions.no_raise_method
        return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::NoRaiseUnproven,
          "cannot prove no raise for an instance method outside a closed stack program", span))
      end
      if clause = restrictions.user_contract
        if restrictions.has_classes? && !restrictions.scalar_export_objects?(origins)
          return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::InvalidContract,
            "contracts with classes require a closed stack program with immutable scalar fields", clause))
        end
        return compile_scalar_project(origins, destination, toolchain, mode, harness, macro_call_admission)
      end
      if restrictions.method_contract && (restrictions.required? || !origins.root_origin.tree.root_c_exports.empty?)
        return restrictions.unproved_method
      end
      # Graph and instance lookup do not implement Adamas file visibility.
      if origins.adamas_modules? || !origins.root_origin.tree.root_c_exports.empty?
        return compile_scalar_project(origins, destination, toolchain, mode, harness, macro_call_admission)
      end

      instance_staging_factory = Proc(String).new do
        parent = File.dirname(destination)
        FileUtils.mkdir_p(parent)
        staging = create_staging_directory(parent, File.basename(destination))
        staging.not_nil!
      end
      # Every promise must reach a lowering that checks it, even if unused.
      instance = if restrictions.required? || restrictions.private_inference
                   ProjectNativeInstanceSliceNotSelected.new
                 else
                   ProjectNativeInstanceSliceCompiler.new(@toolchain_manifest, @pinned_environment, @instance_optimization).compile(
                     origins, target, mode, instance_staging_factory, macro_call_admission,
                   )
                 end
      case instance
      when ProjectNativeInstanceSliceNotSelected
        return restrictions.unproved_method if restrictions.method_contract
        # Existing graph and scalar routes remain eligible only when the
        # source selector found no declared-class constructor candidate.
      when ProjectNativeInstanceSliceRefused
        return NativeCompileResult.new(nil, instance.diagnostic)
      when ProjectNativeInstanceSliceReady
        relative = instance.executable_relative_path
        published_path = NativeInstanceArtifactPaths.resolve_relative(staging.not_nil!, relative)
        unless published_path && File.file?(published_path.not_nil!) && !File.symlink?(published_path.not_nil!)
          return failure(NativeDiagnosticCode::BackendFailure, "selected instance executable path failed stage-relative publication validation")
        end
        File.rename(staging.not_nil!, destination)
        staging = nil
        return NativeCompileResult.new(File.join(destination, relative), nil)
      else
        return failure(NativeDiagnosticCode::InvalidScalarTree, "instance dispatch returned an unsupported outcome")
      end

      # Qualified and generic root calls select the graph lane.
      # Any selected refusal is terminal; only NotSelected reaches the legacy
      # inventory/lowering path below.
      case graph = ProjectNativeCallGraphBuilder.build(
        origins,
        project_source_budget,
        macro_call_admission: macro_call_admission,
      )
      when ProjectNativeCallGraphNotSelected
        if private_span = restrictions.private_inference
          return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
            "inferred private signature was not checked by the scalar graph", private_span))
        end
        # Preserve the independent legacy entry point for programs outside the
        # common source-authenticated graph profile.
      when ProjectNativeCallGraphRefused
        return NativeCompileResult.new(nil, graph.diagnostic)
      when ProjectNativeCallGraphReady
        graph_plan = begin
          ProjectNativeCallGraphEmissionPlan.build(graph.program)
        rescue abort : ScalarBudgetExceeded
          return NativeCompileResult.new(nil, NativeDiagnostic.new(
            NativeDiagnosticCode::BudgetExceeded,
            abort.message || "graph emission budget exceeded",
            abort.range,
          ))
        rescue error : ArgumentError | IndexError | OverflowError
          return NativeCompileResult.new(nil, NativeDiagnostic.new(
            NativeDiagnosticCode::InvalidScalarTree,
            "graph emission validation failed: #{error.message}",
            origins.root_origin.tree.resolve(origins.root_origin.tree.root).span,
          ))
        end

        toolchain.verify!
        parent = File.dirname(destination)
        FileUtils.mkdir_p(parent)
        graph_staging = create_staging_directory(parent, File.basename(destination))
        staging = graph_staging
        executable_path = LLVMScalarBackend.new(toolchain, @toolchain_manifest).compile(graph_plan, graph_staging, harness, mode)
        File.rename(graph_staging, destination)
        staging = nil
        return NativeCompileResult.new(File.join(destination, File.basename(executable_path)), nil)
      else
        return failure(NativeDiagnosticCode::InvalidScalarTree, "graph dispatch returned an unsupported outcome")
      end

      compile_scalar_project(origins, destination, toolchain, mode, harness, macro_call_admission)
    rescue abort : NativeBackendAbort
      NativeCompileResult.new(nil, NativeDiagnostic.new(abort.code, abort.message || "native compilation failed", abort.range))
    rescue error : Exception
      NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::BackendFailure, "native compilation failed: #{error.message}"))
    ensure
      staging.try do |owned_stage|
        FileUtils.rm_rf(owned_stage) if File.exists?(owned_stage)
      end
    end

    def compile(
      revision : SourceRevision,
      output_directory : String,
      target : String,
      mode : String = "debug",
      harness : Bool = false,
    ) : NativeCompileResult
      staging = nil.as(String?)
      if @scheduler_profile && @scheduler_replay
        return failure(NativeDiagnosticCode::UnsupportedSyntax, "scheduler profile cannot be combined with scheduler replay")
      end
      if @scheduler_explain
        return failure(NativeDiagnosticCode::UnsupportedSyntax, "explain requires a sealed Adamas scheduler project")
      end
      if @scheduler_profile
        return failure(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduler profile requires a sealed Adamas scheduler export")
      end
      if @scheduler_replay
        return failure(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduler replay requires a sealed Adamas scheduler export")
      end
      return failure(NativeDiagnosticCode::BackendFailure, "mode must be debug or release") unless mode.in?("debug", "release")

      toolchain = NativeToolchain.new(@toolchain_manifest)
      unless target == toolchain.target
        return failure(NativeDiagnosticCode::TargetMismatch, "requested target does not match the native toolchain manifest")
      end

      destination = File.expand_path(output_directory)
      if File.exists?(destination) || File.symlink?(destination)
        return failure(NativeDiagnosticCode::OutputExists, "native output destination already exists")
      end

      if SchedulerKernel.elf?(target)
        return failure(NativeDiagnosticCode::TargetMismatch, "ELF requires a sealed Adamas scheduler project")
      end
      parse_result = Parser.new(revision).parse
      unless parse_result.status.complete?
        issue = parse_result.issue.not_nil!
        code = issue.code.unsupported_syntax? ? NativeDiagnosticCode::UnsupportedSyntax : NativeDiagnosticCode::ParseFailure
        return NativeCompileResult.new(nil, NativeDiagnostic.new(code, issue.message, issue.range))
      end

      syntax_tree = parse_result.tree.not_nil!
      macro_call_admission = ProjectNativeMacroCallAdmission.for_revision(target, @pinned_environment)
      if refusal = macro_call_admission.revision_effects_refusal(revision, syntax_tree)
        return NativeCompileResult.new(nil, NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          refusal.message,
          refusal.span || syntax_tree.resolve(syntax_tree.root).span,
        ))
      end
      lowering = ScalarProgramLowerer.new(
        revision,
        syntax_tree,
        parse_result: parse_result,
        macro_call_admission: macro_call_admission,
      ).lower
      unless program = lowering.program
        return NativeCompileResult.new(nil, lowering.diagnostic)
      end

      toolchain.verify!
      parent = File.dirname(destination)
      FileUtils.mkdir_p(parent)
      scalar_staging = create_staging_directory(parent, File.basename(destination))
      staging = scalar_staging
      executable_path = LLVMScalarBackend.new(toolchain, @toolchain_manifest).compile(program, scalar_staging, harness, mode)
      File.rename(scalar_staging, destination)
      staging = nil
      NativeCompileResult.new(File.join(destination, File.basename(executable_path)), nil)
    rescue abort : NativeBackendAbort
      NativeCompileResult.new(nil, NativeDiagnostic.new(abort.code, abort.message || "native compilation failed", abort.range))
    rescue error : Exception
      NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::BackendFailure, "native compilation failed: #{error.message}"))
    ensure
      staging.try do |owned_stage|
        FileUtils.rm_rf(owned_stage) if File.exists?(owned_stage)
      end
    end

    private def compile_scalar_project(
      origins : ProjectSourceOrigins,
      destination : String,
      toolchain : NativeToolchain,
      mode : String,
      harness : Bool,
      macro_call_admission : ProjectNativeMacroCallAdmission,
    ) : NativeCompileResult
      staging = nil.as(String?)
      inventory = ProjectFunctionInventory.build(origins)
      scalar_budget = ScalarCompileBudget.new
      nominal_methods = nil.as(ProjectNominalStaticMethodInventory?)
      if !origins.adamas_modules? && dependency_has_class?(origins)
        begin
          nominal_methods = ProjectNominalStaticMethodInventory.build(
            origins,
            project_source_budget,
            scalar_budget,
          )
        rescue error : ProjectNominalStaticMethodInventoryError
          return NativeCompileResult.new(nil, error.diagnostic)
        rescue error : ScalarBudgetExceeded
          return NativeCompileResult.new(
            nil,
            NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, error.message.not_nil!, error.range),
          )
        end
      end
      lowering = ProjectScalarProgramLowerer.new(
        origins,
        inventory,
        origins.root_origin,
        nominal_method_inventory: nominal_methods,
        macro_call_admission: macro_call_admission,
      ).lower(scalar_budget)
      unless program = lowering.program
        unavailable = lowering.unavailable || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project lowering returned no outcome")
        return NativeCompileResult.new(nil, unavailable.diagnostic)
      end

      if !program.export && program.main.result_type.u_int64?
        result_ref = program.main.resolve(program.main.root).children.last
        return NativeCompileResult.new(nil, NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "a UInt64 program result requires a scalar C export",
          program.main.resolve(result_ref).span
        ))
      end

      emission_plan = begin
        ProjectScalarEmissionPlan.build(program)
      rescue abort : ScalarBudgetExceeded
        return NativeCompileResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, abort.message || "project emission budget exceeded", abort.range))
      rescue error : ArgumentError | IndexError | OverflowError
        return NativeCompileResult.new(nil, NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "project emission validation failed: #{error.message}",
          origins.root_origin.tree.resolve(origins.root_origin.tree.root).span
        ))
      end

      if export = program.export
        unless toolchain.target == PinnedCrystalProfileLock::TARGET
          return NativeCompileResult.new(nil, NativeDiagnostic.new(
            NativeDiagnosticCode::TargetMismatch, "scalar C export requires the hosted ARM64 macOS target", export.span
          ))
        end
      end

      toolchain.verify!
      parent = File.dirname(destination)
      FileUtils.mkdir_p(parent)
      staging = create_staging_directory(parent, File.basename(destination))
      backend = LLVMScalarBackend.new(toolchain, @toolchain_manifest)
      result = if program.export
                 paths = backend.compile_export(emission_plan, staging, mode, @scalar_optimization)
                 NativeCompileResult.new(nil, nil, export_paths: {
                   object_path: File.join(destination, File.basename(paths[:object_path])),
                   header_path: File.join(destination, File.basename(paths[:header_path])),
                 })
               else
                 executable_path = backend.compile(emission_plan, staging, harness, mode)
                 NativeCompileResult.new(File.join(destination, File.basename(executable_path)), nil)
               end
      File.rename(staging, destination)
      staging = nil
      result
    ensure
      staging.try do |owned_stage|
        FileUtils.rm_rf(owned_stage) if File.exists?(owned_stage)
      end
    end

    private def create_staging_directory(parent : String, destination_name : String) : String
      100.times do |attempt|
        path = File.join(parent, ".#{destination_name}.adamas-native-#{Process.pid}-#{attempt}")
        begin
          Dir.mkdir(path, @scheduler_explain ? 0o700 : 0o777)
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

    private def project_source_budget : ProjectNominalIndexBudget
      ProjectNominalIndexBudget.new(
        max_units: 8,
        max_nodes: 20_000_i64,
        max_require_edges: 16_i64,
        max_events: 20_000_i64,
        max_unit_depth: 4,
        max_ast_depth: 256,
        max_total_source_bytes: 65_536_i64,
      )
    end

    private def dependency_has_class?(origins : ProjectSourceOrigins) : Bool
      root = origins.root_origin
      origins.origins.any? do |origin|
        next false if origin.same?(root)
        origin.tree.nodes.any?(&.kind.class_def?)
      end
    end

    private def project_source_diagnostic_code(code : String) : NativeDiagnosticCode
      case code
      when "BudgetExceeded"
        NativeDiagnosticCode::BudgetExceeded
      when "ParseFailure", "ParserOwnershipMismatch"
        NativeDiagnosticCode::ParseFailure
      when "UnsupportedRequire", "UnknownExternalDependency", "UnsupportedProfile", "NotReady"
        NativeDiagnosticCode::UnsupportedSyntax
      else
        NativeDiagnosticCode::InvalidScalarTree
      end
    end
  end
end
