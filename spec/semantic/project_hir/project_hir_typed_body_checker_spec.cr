require "../../spec_helper"
require "../../../src/adamas_v2"
require "../../../src/adamas_v2/semantic/project_hir/project_hir_typed_call_types"
require "../../../src/adamas_v2/semantic/project_callable_candidate_catalog"
require "../../../src/adamas_v2/semantic/project_hir/project_hir_primitive_authority"
require "../../../src/adamas_v2/semantic/project_hir/project_hir_typed_body_checker"
require "../../support/pinned_crystal_source_workspace"
require "file_utils"
require "random/secure"

private class ProjectHirTypedBodyCheckerSpecWorkspace
  getter root : String = ""
  @owned : Bool = false

  def initialize(@extension : String = "cr")
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-typed-body-checker-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive typed body checker source directory") unless @owned
  end

  def write(source : String) : Nil
    raise ArgumentError.new("source workspace is not owned") unless @owned && !File.symlink?(@root)
    File.write(path, source)
  end

  def path : String
    raise ArgumentError.new("source workspace is not owned") unless @owned && !File.symlink?(@root)
    File.join(@root, "root.#{@extension}")
  end

  def remove : Nil
    return unless @owned
    raise IO::Error.new("owned source workspace changed") if File.symlink?(@root) || !Dir.exists?(@root)
    File.delete(path) if File.file?(path) && !File.symlink?(path)
    Dir.delete(@root)
    @owned = false
  end
end

describe AdamasV2::ProjectHirTypedBodyChecker do
  it "checks an exact source-owned parameter body against its declared primitive result" do
    source_workspace = ProjectHirTypedBodyCheckerSpecWorkspace.new
    pin_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      source_workspace.write(<<-CR)
        def identity(value : ::Int32) : ::Int32
          value
        end

        def generic(value : T) : T forall T
          value
        end

        def leaf(value : ::Int32) : ::Int32
          value
        end

        def wrapped(value : ::Int32) : ::Int32
          leaf(value)
        end

        def returns_after_expression(value : ::Int32) : ::Int32
          7_i32
          return value
        end

        def unsupported_decimal_literal(value : ::Int32) : ::Int32
          7
        end

        def returns_before_tail(value : ::Int32) : ::Int32
          return value
          7
        end

        def mismatch(value : ::Int32) : ::Int32
          true
        end

        def caller
          identity(7)
          generic("not checked here")
          leaf(5)
          wrapped(1)
          returns_after_expression(2)
          unsupported_decimal_literal(4)
          returns_before_tail(3)
          mismatch(3)
        end
        CR
      provider = AdamasV2::FileSourceProvider.new(
        project_root: source_workspace.root,
        workspace_id: "project-hir-typed-body-checker-spec",
        resolution_root_id: "project-hir-typed-body-checker-spec-root"
      )
      parsed = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 2,
          max_require_edges: 2_i64,
          max_dependency_depth: 1,
          max_file_bytes: 16_384_i64,
          max_aggregate_bytes: 32_768_i64,
          parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
        )
      ).run(root_path: source_workspace.path)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.diagnostic_count.should eq(0)
      parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }

      snapshot = AdamasV2::ProjectHirSourceSnapshot.capture(
        parsed,
        AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 2,
          max_nodes: 4_000_i64,
          max_require_edges: 2_i64,
          max_events: 4_000_i64,
          max_unit_depth: 1,
          max_ast_depth: 128,
          max_total_source_bytes: 32_768_i64
        )
      ).as(AdamasV2::ProjectHirSourceSnapshot)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)
      event = index.inventory.events.find do |candidate|
        candidate.name == "identity"
      end.not_nil!
      template = catalog.templates.find { |candidate| candidate.event.same?(event) }.not_nil!
      site = index.inventory.call_sites.find { |candidate| candidate.name == "identity" }.not_nil!
      mapping = [AdamasV2::ProjectHirFormalArgumentMapping.new(0, 0)]
      formal = AdamasV2::ProjectHirFormalApplicable.new(
        site,
        event.source_ref,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping
      )

      pin_source_root = ENV["CRYSTAL_PATH"].split(':').last
      raise "pinned source root is unavailable to this spec process" unless pin_source_root
      {"int.cr", "bool.cr", "primitives.cr"}.each do |name|
        FileUtils.cp(File.join(pin_source_root, name), File.join(pin_workspace.pin_src_root, name))
      end
      environment = pin_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      authority = AdamasV2::ProjectHirPrimitiveAuthority.bind(snapshot, environment)
      authority.should be_a(AdamasV2::ProjectHirPrimitiveAuthority)
      primitive_authority = authority.as(AdamasV2::ProjectHirPrimitiveAuthority)

      int32 = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
      key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )

      checked = AdamasV2::ProjectHirTypedBodyChecker.check(
        index,
        snapshot,
        site,
        template,
        formal,
        key,
        primitive_authority,
        environment
      )
      checked.should be_a(AdamasV2::ProjectHirBodyChecked)
      checked.as(AdamasV2::ProjectHirBodyChecked).result_type.should eq(int32)

      bool = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Bool)
      bool_argument_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [bool] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      wrong_concrete = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, site, template, formal, bool_argument_key, primitive_authority, environment
      )
      wrong_concrete.should be_a(AdamasV2::ProjectHirBodyUnknown)

      wrong_profile_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("other-profile", environment.profile.crystal_version)
      )
      wrong_profile = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, site, template, formal, wrong_profile_key, primitive_authority, environment
      )
      wrong_profile.should be_a(AdamasV2::ProjectHirBodyUnknown)

      unadmitted_value = AdamasV2::ProjectHirValueBinding.new(
        0, AdamasV2::ProjectHirInt32ValueKey.new(1)
      )
      value_bound_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [unadmitted_value],
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      value_bound = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, site, template, formal, value_bound_key, primitive_authority, environment
      )
      value_bound.should be_a(AdamasV2::ProjectHirBodyUnknown)

      generic_event = index.inventory.events.find { |candidate| candidate.name == "generic" }.not_nil!
      generic_template = catalog.templates.find { |candidate| candidate.event.same?(generic_event) }.not_nil!
      generic_site = index.inventory.call_sites.find { |candidate| candidate.name == "generic" }.not_nil!
      generic_variable = AdamasV2::ProjectHirForallTypeVariableKey.new(generic_event.source_ref, 0)
      bool_binding = AdamasV2::ProjectHirTypeBinding.new(generic_variable, bool)
      generic_mapping = [AdamasV2::ProjectHirFormalArgumentMapping.new(0, 0)]
      generic_formal = AdamasV2::ProjectHirFormalApplicable.new(
        generic_site,
        generic_event.source_ref,
        [bool_binding],
        [] of AdamasV2::ProjectHirValueBinding,
        generic_mapping
      )
      generic_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        generic_event.source_ref,
        nil,
        [bool_binding],
        [] of AdamasV2::ProjectHirValueBinding,
        generic_mapping,
        [bool] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      generic_checked = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, generic_site, generic_template, generic_formal, generic_key, primitive_authority, environment
      )
      generic_checked.should be_a(AdamasV2::ProjectHirBodyChecked)
      generic_checked.as(AdamasV2::ProjectHirBodyChecked).result_type.should eq(bool)

      unresolved_argument = AdamasV2::ProjectHirForallTypeVariableKey.new(generic_event.source_ref, 1)
      unresolved_binding = AdamasV2::ProjectHirTypeBinding.new(generic_variable, unresolved_argument)
      unresolved_formal = AdamasV2::ProjectHirFormalApplicable.new(
        generic_site,
        generic_event.source_ref,
        [unresolved_binding],
        [] of AdamasV2::ProjectHirValueBinding,
        generic_mapping
      )
      unresolved_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        generic_event.source_ref,
        nil,
        [unresolved_binding],
        [] of AdamasV2::ProjectHirValueBinding,
        generic_mapping,
        [unresolved_argument] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      unresolved_type = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, generic_site, generic_template, unresolved_formal, unresolved_key, primitive_authority, environment
      )
      unresolved_type.should be_a(AdamasV2::ProjectHirBodyUnknown)

      # This checker validates the generic body under a coherent T=Bool
      # context. The source actual is a String, so the demand owner must reject
      # that call before Ready; body checking does not infer call arguments.
      returning_event = index.inventory.events.find { |candidate| candidate.name == "returns_after_expression" }.not_nil!
      returning_template = catalog.templates.find { |candidate| candidate.event.same?(returning_event) }.not_nil!
      returning_site = index.inventory.call_sites.find { |candidate| candidate.name == "returns_after_expression" }.not_nil!
      returning_formal = AdamasV2::ProjectHirFormalApplicable.new(
        returning_site,
        returning_event.source_ref,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping
      )
      returning_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        returning_event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      returning_result = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, returning_site, returning_template, returning_formal, returning_key, primitive_authority, environment
      )
      returning_result.should be_a(AdamasV2::ProjectHirBodyChecked)
      returning_result.as(AdamasV2::ProjectHirBodyChecked).result_type.should eq(int32)

      decimal_event = index.inventory.events.find { |candidate| candidate.name == "unsupported_decimal_literal" }.not_nil!
      decimal_template = catalog.templates.find { |candidate| candidate.event.same?(decimal_event) }.not_nil!
      decimal_site = index.inventory.call_sites.find { |candidate| candidate.name == "unsupported_decimal_literal" }.not_nil!
      decimal_formal = AdamasV2::ProjectHirFormalApplicable.new(
        decimal_site,
        decimal_event.source_ref,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping
      )
      decimal_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        decimal_event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      decimal_result = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, decimal_site, decimal_template, decimal_formal, decimal_key, primitive_authority, environment
      )
      decimal_result.should be_a(AdamasV2::ProjectHirBodyUnknown)
      decimal_result.as(AdamasV2::ProjectHirBodyUnknown).reason.should eq(
        AdamasV2::ProjectHirBodyCheckUnknownReason::UnsupportedPrimitiveBinding
      )

      early_event = index.inventory.events.find { |candidate| candidate.name == "returns_before_tail" }.not_nil!
      early_template = catalog.templates.find { |candidate| candidate.event.same?(early_event) }.not_nil!
      early_site = index.inventory.call_sites.find { |candidate| candidate.name == "returns_before_tail" }.not_nil!
      early_formal = AdamasV2::ProjectHirFormalApplicable.new(
        early_site,
        early_event.source_ref,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping
      )
      early_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        early_event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      early_result = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, early_site, early_template, early_formal, early_key, primitive_authority, environment
      )
      early_result.should be_a(AdamasV2::ProjectHirBodyUnknown)

      wrong_position_binding = AdamasV2::ProjectHirTypeBinding.new(
        AdamasV2::ProjectHirForallTypeVariableKey.new(generic_event.source_ref, 1), bool
      )
      wrong_position_formal = AdamasV2::ProjectHirFormalApplicable.new(
        generic_site,
        generic_event.source_ref,
        [wrong_position_binding],
        [] of AdamasV2::ProjectHirValueBinding,
        generic_mapping
      )
      wrong_position_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        generic_event.source_ref,
        nil,
        [wrong_position_binding],
        [] of AdamasV2::ProjectHirValueBinding,
        generic_mapping,
        [bool] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      wrong_position = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, generic_site, generic_template, wrong_position_formal, wrong_position_key, primitive_authority, environment
      )
      wrong_position.should be_a(AdamasV2::ProjectHirBodyUnknown)

      wrapped_event = index.inventory.events.find { |candidate| candidate.name == "wrapped" }.not_nil!
      wrapped_template = catalog.templates.find { |candidate| candidate.event.same?(wrapped_event) }.not_nil!
      wrapped_site = index.inventory.call_sites.find { |candidate| candidate.name == "wrapped" }.not_nil!
      wrapped_formal = AdamasV2::ProjectHirFormalApplicable.new(
        wrapped_site,
        wrapped_event.source_ref,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping
      )
      wrapped_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        wrapped_event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      wrapped_result = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, wrapped_site, wrapped_template, wrapped_formal, wrapped_key, primitive_authority, environment
      )
      wrapped_result.should be_a(AdamasV2::ProjectHirBodyPending)
      pending_request = wrapped_result.as(AdamasV2::ProjectHirBodyPending).pending_call_requests.first
      pending_request.call_site.name.should eq("leaf")
      pending_request.call_ref.should eq(pending_request.call_site.call.source_ref)
      leaf_sites = index.inventory.call_sites.select { |candidate| candidate.name == "leaf" }
      leaf_sites.size.should eq(2)
      wrapped_leaf_site = leaf_sites.find do |candidate|
        candidate.enclosing_callable.try(&.source_ref) == wrapped_event.source_ref
      end.not_nil!
      pending_request.call_site.same?(wrapped_leaf_site).should be_true

      mismatch_event = index.inventory.events.find { |candidate| candidate.name == "mismatch" }.not_nil!
      mismatch_template = catalog.templates.find { |candidate| candidate.event.same?(mismatch_event) }.not_nil!
      mismatch_site = index.inventory.call_sites.find { |candidate| candidate.name == "mismatch" }.not_nil!
      mismatch_formal = AdamasV2::ProjectHirFormalApplicable.new(
        mismatch_site,
        mismatch_event.source_ref,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping
      )
      mismatch_key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
        mismatch_event.source_ref,
        nil,
        [] of AdamasV2::ProjectHirTypeBinding,
        [] of AdamasV2::ProjectHirValueBinding,
        mapping,
        [int32] of AdamasV2::ProjectHirTypeKey,
        AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
        AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", environment.profile.crystal_version)
      )
      mismatch_result = AdamasV2::ProjectHirTypedBodyChecker.check(
        index, snapshot, mismatch_site, mismatch_template, mismatch_formal, mismatch_key, primitive_authority, environment
      )
      mismatch_result.should be_a(AdamasV2::ProjectHirBodyDiagnostic)
      mismatch_result.as(AdamasV2::ProjectHirBodyDiagnostic).diagnostic.code.should eq("DeclaredResultMismatch")
    ensure
      source_workspace.remove
      pin_workspace.remove
    end
  end

  it "keeps explicit scalar formals distinct when their actuals have the same type" do
    source_workspace = ProjectHirTypedBodyCheckerSpecWorkspace.new("adm")
    pin_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      source = <<-ADAMAS
        def same(left: type T, right: T) -> T
          return right
        end
        def wrong(left: type T, right: type U) -> T
          right
        end
        def id(x : type T) -> T
          x
        end
        def relay(x : type U, y : type V) -> U
          same(id(x), x)
        end
        def mixed(x : type U, y : type V) -> U
          same(x, y)
        end
        def missing(x : type U, y : type V) -> U
          absent(x)
        end
        def probe
          same(1_i32, 2_i32)
          wrong(1_i32, 2_i32)
          relay(1_i32, 2_i32)
          mixed(1_i32, 2_i32)
          missing(1_i32, 2_i32)
        end
        ADAMAS
      source_workspace.write(source)
      provider = AdamasV2::FileSourceProvider.new(
        project_root: source_workspace.root,
        workspace_id: "adamas-typed-body-spec",
        resolution_root_id: "adamas-typed-body-spec-root",
      )
      parsed = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 2,
          max_require_edges: 2,
          max_dependency_depth: 1,
          max_file_bytes: 4_096_i64,
          max_aggregate_bytes: 4_096_i64,
          parse_budget: AdamasV2::ParseBudget.new(32, 4_000, 64),
        ),
        experimental_adamas: true,
      ).run(root_path: source_workspace.path)
      parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
      source_budget = AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 2,
        max_nodes: 4_000_i64,
        max_require_edges: 2_i64,
        max_events: 4_000_i64,
        max_unit_depth: 1,
        max_ast_depth: 64,
        max_total_source_bytes: 4_096_i64,
      )
      snapshot = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, source_budget).as(AdamasV2::ProjectHirSourceSnapshot)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)
      pin_source_root = ENV["CRYSTAL_PATH"].split(':').last
      {"int.cr", "bool.cr", "primitives.cr"}.each do |name|
        FileUtils.cp(File.join(pin_source_root, name), File.join(pin_workspace.pin_src_root, name))
      end
      environment = pin_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      authority = AdamasV2::ProjectHirPrimitiveAuthority.bind(snapshot, environment)
      message = authority.as?(AdamasV2::ProjectHirPrimitiveAuthorityRefusal).try(&.message)
      authority.should be_a(AdamasV2::ProjectHirPrimitiveAuthority), message
      primitive_authority = authority.as(AdamasV2::ProjectHirPrimitiveAuthority)
      int32 = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
      actuals = [int32, int32] of AdamasV2::ProjectHirTypeKey

      probe = catalog.templates.find { |t| t.event.name == "probe" }.not_nil!
      {"same", "wrong", "relay", "mixed", "missing"}.each do |name|
        template = catalog.templates.find { |candidate| candidate.event.name == name }.not_nil!
        site = index.inventory.call_sites.find do |candidate|
          candidate.name == name && candidate.enclosing_callable.try(&.source_ref) == probe.event.source_ref
        end.not_nil!
        formal = AdamasV2::ProjectHirTypeUnifier.match_formals(index, site, template, actuals, snapshot)
          .as(AdamasV2::ProjectHirFormalApplicable)
        key = AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
          template.event.source_ref, nil, formal.type_bindings, formal.value_bindings, formal.formal_argument_mapping, actuals,
          AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
          AdamasV2::ProjectHirSemanticOptionsKey.new(AdamasV2::ProjectHirTypedBodyChecker::PROFILE_ID, environment.profile.crystal_version)
        )
        body = AdamasV2::ProjectHirTypedBodyChecker.check(index, snapshot, site, template, formal, key, primitive_authority, environment)
        case name
        when "same"
          body.as(AdamasV2::ProjectHirBodyChecked).result_type.should eq(int32)
        when "relay"
          requests = body.as(AdamasV2::ProjectHirBodyPending).pending_call_requests
          requests.map(&.call_site.name).should eq(["id", "same"])
          rigid = AdamasV2::ProjectHirForallTypeVariableKey.new(template.event.source_ref, 0)
          requests.each do |request|
            request.enclosing_instance.should eq(key)
            application = request.symbolic_application.not_nil!
            application.call_site.same?(request.call_site).should be_true
            binding = application.type_bindings.first
            binding.argument.should eq(rigid)
            binding.parameter.declaration_ref.should eq(application.candidate_declaration_ref)
            binding.parameter.should_not eq(rigid)
          end
          # A valid ordinal in this snapshot still belongs to a different
          # declaration. A non-generic caller cannot invent a rigid actual.
          inner = requests.last.call_site
          expect_raises(ArgumentError, /exact site/) do
            AdamasV2::ProjectHirPendingNestedCallRequest.new(inner, requests.first.symbolic_application, key)
          end
          expect_raises(ArgumentError, /enclosing instance/) do
            AdamasV2::ProjectHirPendingNestedCallRequest.new(inner, requests.last.symbolic_application)
          end
          same = catalog.templates.find { |t| t.event.name == "same" }.not_nil!
          foreign = AdamasV2::ProjectHirForallTypeVariableKey.new(same.event.source_ref, 0)
          AdamasV2::ProjectHirTypeUnifier.match_formals(index, inner, same, [foreign, foreign], snapshot)
            .should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
          AdamasV2::ProjectHirTypeUnifier.match_formals(index, site, template, [rigid, rigid], snapshot)
            .should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

          int = AdamasV2::ProjectCallableScalarType::Int32
          bool = AdamasV2::ProjectCallableScalarType::Bool
          unscoped = AdamasV2::ProjectCallableBatchSession.new(index)
          unscoped.select(inner, [int, int]).should be_a(AdamasV2::ProjectCallableLookupUnknown)
          unscoped.finish.should be_a(AdamasV2::ProjectCallableBatchBlocked)
          batch = AdamasV2::ProjectCallableBatchSession.new(index)
          first = batch.select_generic_body_call(inner, [int, int], [int, int])
          first.should be_a(AdamasV2::ProjectCallableLookupFound)
          batch.select_generic_body_call(inner, [int, int], [int, int]).should eq(first)
          batch.select_generic_body_call(inner, [bool, bool], [bool, int]).should be_a(AdamasV2::ProjectCallableLookupFound)
          selections = batch.finish.as(AdamasV2::ProjectCallableBatchReconciled).selections
          selections.map(&.enclosing_bindings).should eq([[int, int], [bool, int]])
          batch.select_generic_body_call(inner, [bool, bool], [int, int]).should be_a(AdamasV2::ProjectCallableLookupUnknown)
          batch.finish.should be_a(AdamasV2::ProjectCallableBatchBlocked)
        when "mixed"
          diagnostic = body.as(AdamasV2::ProjectHirBodyDiagnostic).diagnostic
          diagnostic.message.should eq("mixed: same.T requires mixed.U, got mixed.V")
          snapshot.resolve(snapshot.handle(diagnostic.source_ref)).name.should eq("y")
        when "missing"
          body.should be_a(AdamasV2::ProjectHirBodyUnknown)
        else
          diagnostic = body.as(AdamasV2::ProjectHirBodyDiagnostic).diagnostic
          diagnostic.code.should eq("AdamasScalarGenericBody")
          diagnostic.message.should eq("returned parameter does not have the declared result type variable")
        end
      end
    ensure
      source_workspace.remove
      pin_workspace.remove
    end
  end
end
