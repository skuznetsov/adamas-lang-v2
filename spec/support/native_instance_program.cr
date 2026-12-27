require "spec"
require "../../src/adamas_v2"
require "./native_instance_bridge"

module AdamasV2::SpecSupport::NativeInstanceProgram
  def self.instance_program_budget : AdamasV2::ProjectNominalIndexBudget
    AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 8,
      max_nodes: 20_000_i64,
      max_require_edges: 16_i64,
      max_events: 20_000_i64,
      max_unit_depth: 4,
      max_ast_depth: 256,
      max_total_source_bytes: 65_536_i64,
    )
  end

  def self.capture_instance_program_origins(project_root : String, workspace_id : String, root : String = "main.cr") : AdamasV2::ProjectSourceOrigins
    provider = AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: workspace_id,
      resolution_root_id: "#{workspace_id}-root",
    )
    session = AdamasV2::CompileSession.new(
      source_provider: provider,
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 8,
        max_require_edges: 16,
        max_dependency_depth: 4,
        # The 460-pick control hits the planner cap in a single source unit.
        max_file_bytes: 32_768_i64,
        max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: root.ends_with?(".adm"),
    )
    parsed = session.run(root_path: File.expand_path(root, project_root))
    unless parsed.readiness == AdamasV2::CompileReadiness::ReadyForSemanticPhase
      detail = parsed.diagnostics.map { |diagnostic| "#{diagnostic.phase}/#{diagnostic.code}: #{diagnostic.message}" }.join("\n")
      raise "compile session is not ready: #{detail}"
    end
    parsed.diagnostic_count.should eq(0)
    sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, instance_program_budget)
    sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
    sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
  end

  def self.build(project_root : String, workspace_id : String, root : String = "main.cr") : Tuple(AdamasV2::ProjectSourceOrigins, AdamasV2::ProjectNativeInstanceProgram)
    origins = capture_instance_program_origins(project_root, workspace_id, root)
    {origins, build_from_origins(origins)}
  end

  def self.build_from_origins(origins : AdamasV2::ProjectSourceOrigins) : AdamasV2::ProjectNativeInstanceProgram
    built_inventory = AdamasV2::ProjectNativeInstanceInventory.build(origins, instance_program_budget)
    unless built_inventory.is_a?(AdamasV2::ProjectNativeInstanceInventoryBuilt)
      rejected = built_inventory.as(AdamasV2::ProjectNativeInstanceInventoryRejected)
      raise "inventory rejected: #{rejected.code}: #{rejected.message}"
    end
    inventory = built_inventory.as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
    environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
    bindings_result = AdamasV2::ProjectNativeCoreBindingSet.build(environment, inventory)
    unless bindings_result.is_a?(AdamasV2::ProjectNativeCoreBindingsBuilt)
      rejected = bindings_result.as(AdamasV2::ProjectNativeCoreBindingsRejected)
      raise "core bindings rejected: #{rejected.code}: #{rejected.message}"
    end
    bindings = bindings_result.as(AdamasV2::ProjectNativeCoreBindingsBuilt).bindings
    result = AdamasV2::ProjectNativeInstanceProgramBuilder.build(inventory, bindings)
    case result
    when AdamasV2::ProjectNativeInstanceProgramBuilt
      result.program
    when AdamasV2::ProjectNativeInstanceProgramRejected
      raise "program rejected: #{result.code}: #{result.message}"
    else
      raise "program builder returned an unknown result"
    end
  end
end
