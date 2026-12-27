require "file_utils"
require "../semantic/project_native_instance_program"
require "./llvm_native_instance_backend"
require "./native_instance_runtime_facts"
require "./project_native_instance_emission_plan"
require "./project_native_instance_source_selector"

module AdamasV2
  abstract class ProjectNativeInstanceSliceCompileResult
  end

  class ProjectNativeInstanceSliceNotSelected < ProjectNativeInstanceSliceCompileResult
  end

  class ProjectNativeInstanceSliceReady < ProjectNativeInstanceSliceCompileResult
    getter artifact : NativeInstanceArtifact
    getter executable_relative_path : String

    def initialize(@artifact : NativeInstanceArtifact, executable_relative_path : String)
      @executable_relative_path = String.new(executable_relative_path.to_slice)
    end
  end

  class ProjectNativeInstanceSliceRefused < ProjectNativeInstanceSliceCompileResult
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
    end
  end

  # Validates a stage-relative path before NativeSlice can publish the stage.
  # The separate absolute-artifact conversion accepts only the backend's exact
  # in-stage output and returns a normalized relative path for final rename.
  module NativeInstanceArtifactPaths
    def self.resolve_relative(staging_directory : String, relative_path : String) : String?
      return nil if relative_path.empty? || relative_path.starts_with?("/")
      components = relative_path.split("/")
      return nil if components.any? { |part| part.empty? || part == "." || part == ".." }

      stage = File.expand_path(staging_directory)
      candidate = File.expand_path(File.join(stage, relative_path))
      prefix = stage.ends_with?("/") ? stage : stage + "/"
      return nil unless candidate.starts_with?(prefix)
      candidate
    rescue ArgumentError | File::Error
      nil
    end

    def self.relative_from_backend(staging_directory : String, artifact_path : String) : String?
      return nil unless artifact_path.starts_with?("/")
      return nil if artifact_path.split("/").includes?("..")
      stage = File.expand_path(staging_directory)
      raw = File.expand_path(artifact_path)
      prefix = stage.ends_with?("/") ? stage : stage + "/"
      return nil unless raw.starts_with?(prefix)

      relative = raw[prefix.size..]
      return nil unless resolve_relative(stage, relative) == raw
      relative
    rescue ArgumentError | File::Error
      nil
    end
  end

  # Owns selected-profile preparation and backend invocation. NativeSlice
  # supplies the stage factory and remains responsible for atomic publication
  # and exact-stage cleanup.
  class ProjectNativeInstanceSliceCompiler
    @manifest_path : String
    @pinned_environment : PinnedCrystalSourceEnvironment?

    def initialize(
      @manifest_path : String,
      @pinned_environment : PinnedCrystalSourceEnvironment?,
      @instance_optimization : NativeInstanceOptimizationMode = NativeInstanceOptimizationMode::Direct,
    )
    end

    def compile(
      origins : ProjectSourceOrigins,
      requested_target : String,
      mode : String,
      staging_factory : Proc(String),
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    ) : ProjectNativeInstanceSliceCompileResult
      case selection = ProjectNativeInstanceSourceSelector.select(origins)
      when ProjectNativeInstanceSourceSelectionNotSelected
        return ProjectNativeInstanceSliceNotSelected.new
      when ProjectNativeInstanceSourceSelectionRefused
        return ProjectNativeInstanceSliceRefused.new(selection.diagnostic)
      when ProjectNativeInstanceSourceSelectionSelected
        # Continue below; a selected candidate cannot return to graph/scalar.
      else
        return refused(NativeDiagnosticCode::InvalidScalarTree, "instance source selector returned an unknown outcome")
      end

      environment = @pinned_environment
      return refused(NativeDiagnosticCode::UnsupportedSyntax, "selected instance program requires the pinned Crystal source profile") unless environment

      inventory = case built = ProjectNativeInstanceInventory.build(origins, instance_source_budget)
                  when ProjectNativeInstanceInventoryBuilt
                    built.inventory
                  when ProjectNativeInstanceInventoryRejected
                    code = built.code == "NoRaiseUnproven" ? NativeDiagnosticCode::NoRaiseUnproven : NativeDiagnosticCode::UnsupportedSyntax
                    return refused(code, "selected instance inventory refused source: #{built.message}")
                  else
                    return refused(NativeDiagnosticCode::InvalidScalarTree, "selected instance inventory returned an unknown outcome")
                  end

      effective_macro_admission = macro_call_admission
      unless effective_macro_admission
        index = ProjectCallableIndex.from_snapshot(inventory.bridge.hir_snapshot)
        effective_macro_admission = ProjectNativeMacroCallAdmission.for_project(
          origins,
          inventory.bridge,
          index,
          requested_target,
          environment,
        )
      end
      if refusal = effective_macro_admission.not_nil!.project_effects_refusal
        return ProjectNativeInstanceSliceRefused.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          refusal.message,
          refusal.span,
        ))
      end

      bindings = case built = ProjectNativeCoreBindingSet.build(environment.not_nil!, inventory)
                 when ProjectNativeCoreBindingsBuilt
                   built.bindings
                 when ProjectNativeCoreBindingsRejected
                   return refused(NativeDiagnosticCode::UnsupportedSyntax, "selected instance core binding refused source profile: #{built.message}")
                 else
                   return refused(NativeDiagnosticCode::InvalidScalarTree, "selected instance core binding returned an unknown outcome")
                 end

      program = case built = ProjectNativeInstanceProgramBuilder.build(inventory, bindings, effective_macro_admission)
                when ProjectNativeInstanceProgramBuilt
                  built.program
                when ProjectNativeInstanceProgramRejected
                  code = case built.code
                         when "NoAllocUnproven"                then NativeDiagnosticCode::NoAllocUnproven
                         when "UseAfterForeignKeyConsumption"  then NativeDiagnosticCode::InvalidType
                         when "UnsupportedForeignKeyRebinding" then NativeDiagnosticCode::UnsupportedSyntax
                         end
                  if code && (source = built.source)
                    return ProjectNativeInstanceSliceRefused.new(NativeDiagnostic.new(
                      code,
                      built.message,
                      inventory.bridge.hir_snapshot.resolve(source).span,
                    ))
                  end
                  return refused(NativeDiagnosticCode::UnsupportedSyntax, "selected instance program refused source: #{built.message}")
                else
                  return refused(NativeDiagnosticCode::InvalidScalarTree, "selected instance program returned an unknown outcome")
                end

      facts = NativeInstanceRuntimeFacts.load(@manifest_path)
      unless facts.target_facts.declared_target == requested_target
        return refused(NativeDiagnosticCode::TargetMismatch, "selected instance target differs from the authenticated runtime profile")
      end

      plan = ProjectNativeInstanceEmissionPlan.build(program, facts)
      NativeInstanceOwnership.contract_frames(plan)
      staging = staging_factory.call
      artifact = LLVMNativeInstanceBackend.new(@manifest_path, @instance_optimization).compile(plan, staging, mode)
      executable_relative = validate_artifact!(artifact, staging, facts)
      remove_owned_work!(artifact, staging)
      verify_strict_signature!(artifact.executable_path)
      if collector = artifact.collector_path
        verify_strict_signature!(collector)
      end
      ProjectNativeInstanceSliceReady.new(artifact, executable_relative)
    rescue error : NativeInstanceContractError
      ProjectNativeInstanceSliceRefused.new(NativeDiagnostic.new(
        NativeDiagnosticCode::NoAllocUnproven, error.message.not_nil!, error.span,
      ))
    rescue error : NativeInstanceRuntimeFactsError | NativeTargetFactsError
      refused(NativeDiagnosticCode::TargetMismatch, "selected instance runtime or target facts were rejected: #{error.message}")
    rescue error : ProjectNativeInstanceEmissionPlanError | NativeInstanceEmissionError
      refused(NativeDiagnosticCode::BackendFailure, "selected instance backend refused its validated plan: #{error.message}")
    rescue error : ScalarBudgetExceeded
      ProjectNativeInstanceSliceRefused.new(NativeDiagnostic.new(
        NativeDiagnosticCode::BudgetExceeded,
        error.message || "selected instance compile budget exceeded",
        error.range,
      ))
    rescue error : ArgumentError | IndexError | OverflowError | File::Error | IO::Error
      refused(NativeDiagnosticCode::BackendFailure, "selected instance compilation failed validation or artifact checks: #{error.message}")
    rescue error : Exception
      refused(NativeDiagnosticCode::BackendFailure, "selected instance compilation failed: #{error.message}")
    end

    private def validate_artifact!(
      artifact : NativeInstanceArtifact,
      staging : String,
      facts : NativeInstanceRuntimeFacts,
    ) : String
      stage = File.expand_path(staging)
      physical_stage = File.realpath(stage)
      unless artifact.class == NativeInstanceArtifact && File.expand_path(artifact.staging_directory) == stage
        raise ArgumentError.new("instance artifact is not bound to the exact owned staging directory")
      end

      executable_relative = NativeInstanceArtifactPaths.relative_from_backend(stage, artifact.executable_path) ||
                            raise ArgumentError.new("instance executable path escapes its exact stage")
      unless executable_relative == File.join("bundle", "bin", "program")
        raise ArgumentError.new("instance artifact paths differ from the validated bundle layout")
      end
      paths = [artifact.executable_path]
      if collector = artifact.collector_path
        collector_relative = NativeInstanceArtifactPaths.relative_from_backend(stage, collector) ||
                             raise ArgumentError.new("instance collector path escapes its exact stage")
        unless collector_relative == File.join("bundle", facts.bundle_relative_library_path)
          raise ArgumentError.new("instance artifact paths differ from the validated bundle layout")
        end
        paths << collector
      elsif !facts.permits_local_arc? || Dir.children(File.join(stage, "bundle")) != ["bin"]
        raise ArgumentError.new("collector-free artifact requires the hybrid profile and an executable-only bundle")
      end
      paths.each do |path|
        unless File.file?(path) && !File.symlink?(path)
          raise ArgumentError.new("instance bundle executable or collector is missing or unsafe")
        end
        resolved = File.realpath(path)
        prefix = physical_stage.ends_with?("/") ? physical_stage : physical_stage + "/"
        raise ArgumentError.new("instance bundle artifact resolves outside its exact stage") unless resolved.starts_with?(prefix)
      end
      executable_relative
    end

    private def remove_owned_work!(artifact : NativeInstanceArtifact, staging : String) : Nil
      stage = File.expand_path(staging)
      expected_paths = [artifact.llvm_ir_path, artifact.bitcode_path, artifact.optimized_bitcode_path, artifact.object_path]
      expected_names = ["module.ll", "module.bc", "module.opt.bc", "module.o"]
      expected_paths.each_with_index do |path, index|
        relative = NativeInstanceArtifactPaths.relative_from_backend(stage, path)
        unless relative == File.join("work", expected_names[index])
          raise ArgumentError.new("instance compiler work path is outside its owned stage")
        end
      end
      work = File.join(stage, "work")
      raise ArgumentError.new("instance compiler work path is a symlink") if File.symlink?(work)
      FileUtils.rm_rf(work) if File.directory?(work)
      raise ArgumentError.new("instance compiler intermediates remain in the published stage") if File.exists?(work) ||
                                                                                                  !Dir.glob(File.join(stage, "**", "*.bc")).empty? ||
                                                                                                  !Dir.glob(File.join(stage, "**", "*.o")).empty?
    end

    private def verify_strict_signature!(path : String) : Nil
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(
        "/usr/bin/codesign",
        ["--verify", "--strict", "--verbose=2", path],
        output: stdout,
        error: stderr,
        env: {"PATH" => "/usr/bin:/bin", "LANG" => "C", "LC_ALL" => "C"},
      )
      raise ArgumentError.new("instance bundle artifact failed strict code-signature verification") unless status.success?
    end

    private def instance_source_budget : ProjectNominalIndexBudget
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

    private def refused(code : NativeDiagnosticCode, message : String) : ProjectNativeInstanceSliceRefused
      ProjectNativeInstanceSliceRefused.new(NativeDiagnostic.new(code, message))
    end
  end
end
