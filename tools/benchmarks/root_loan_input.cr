require "json"
require "../../src/adamas_v2"
require "../../spec/support/native_instance_bridge"

# Build the same source-issued plan and runtime policy as the root-loan specs.
module RootLoanInput
  def self.build(source : String, manifest : String) : AdamasV2::ProjectNativeInstanceEmissionPlan
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-loan-input") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      document = JSON.parse(File.read(manifest))
      runtime = document["native_instance_runtime"].as_h
      runtime["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-chain-reuse-v9")
      runtime["profile_id"] = JSON::Any.new("bdwgc-8.2.12-partial-graph-locals-v1")
      policy_path = File.join(scratch, "toolchain-manifest.json")
      File.write(policy_path, document.to_json)

      bytes = Math.max(source.bytesize.to_i64, 65_536_i64)
      budget = AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 8, max_nodes: bytes, max_require_edges: 16_i64, max_events: bytes,
        max_unit_depth: 4, max_ast_depth: 256, max_total_source_bytes: bytes
      )
      provider = AdamasV2::FileSourceProvider.new(
        project_root: scratch, workspace_id: "root-loan", resolution_root_id: "root-loan-root"
      )
      session = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
          max_file_bytes: bytes, max_aggregate_bytes: bytes, parse_budget: AdamasV2::ParseBudget.new
        )
      )
      parsed = session.run(root_path: File.join(scratch, "main.cr"))
      unless parsed.readiness == AdamasV2::CompileReadiness::ReadyForSemanticPhase
        detail = parsed.diagnostics.map { |d| "#{d.phase}/#{d.code}: #{d.message}" }.join("; ")
        raise "compile session is not ready: #{detail}"
      end
      sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, budget)
      raise "source origins rejected" unless sealed.is_a?(AdamasV2::ProjectSourceOriginsSealed)
      inventory_result = AdamasV2::ProjectNativeInstanceInventory.build(sealed.origins, budget)
      unless inventory_result.is_a?(AdamasV2::ProjectNativeInstanceInventoryBuilt)
        rejected = inventory_result.as(AdamasV2::ProjectNativeInstanceInventoryRejected)
        raise "inventory rejected: #{rejected.code}: #{rejected.message}"
      end
      inventory = inventory_result.inventory
      environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
      bindings_result = AdamasV2::ProjectNativeCoreBindingSet.build(environment, inventory)
      unless bindings_result.is_a?(AdamasV2::ProjectNativeCoreBindingsBuilt)
        rejected = bindings_result.as(AdamasV2::ProjectNativeCoreBindingsRejected)
        raise "core bindings rejected: #{rejected.code}: #{rejected.message}"
      end
      program_result = AdamasV2::ProjectNativeInstanceProgramBuilder.build(inventory, bindings_result.bindings)
      unless program_result.is_a?(AdamasV2::ProjectNativeInstanceProgramBuilt)
        rejected = program_result.as(AdamasV2::ProjectNativeInstanceProgramRejected)
        raise "program rejected: #{rejected.code}: #{rejected.message}"
      end
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(policy_path)
      AdamasV2::ProjectNativeInstanceEmissionPlan.build(program_result.program, facts)
    end
  end
end
