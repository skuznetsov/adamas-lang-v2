require "../../spec_helper"
require "../../../src/adamas_v2"
require "../../../src/adamas_v2/semantic/project_hir/project_hir_typed_call_types"

private class ProjectHirTypedCallTypeSpecSource
  getter unit : AdamasV2::SourceUnitKey
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId
  getter token : AdamasV2::ProjectHirSnapshotToken

  def initialize(uri : String = "file:///project.cr")
    @unit = AdamasV2::SourceUnitKey.new("typed-call-type-spec", uri, "typed-call-type-root")
    @revision = AdamasV2::SourceRevision.capture(@unit, "source".to_slice)
    @arena = AdamasV2::ArenaId.create(@revision, "typed-call-type-spec")
    @token = AdamasV2::ProjectHirSnapshotToken.new
  end

  def ref(index : Int64) : AdamasV2::ProjectNominalNodeRef
    node = AdamasV2::NodeRef.new(@arena, index)
    AdamasV2::ProjectNominalNodeRef.new(@unit, @revision, @arena, node)
  end

  def handle(index : Int64) : AdamasV2::ProjectHirNodeHandle
    AdamasV2::ProjectHirNodeHandle.new(@token, ref(index))
  end

  def call_site(index : Int64 = 0_i64) : AdamasV2::ProjectDeclarationCallSite
    handle = handle(index)
    namespace = AdamasV2::ProjectNominalNamespaceRef.new(
      AdamasV2::ProjectNominalSnapshotIdentity.new,
      0_i64
    )
    span = AdamasV2::SourceSpan.new(@revision, 0_i64, 0_i64)
    AdamasV2::ProjectDeclarationCallSite.new(
      handle,
      handle,
      nil,
      [] of AdamasV2::ProjectHirNodeHandle,
      nil,
      namespace,
      nil,
      AdamasV2::ProjectDeclarationCallableOwnerCategory::Root,
      AdamasV2::ProjectDeclarationCallSiteInvocationKind::Call,
      nil,
      "call",
      AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan,
      span,
      span,
      nil,
      0,
      0_i64,
      nil,
      nil
    )
  end
end

private def project_hir_type_spec_key(
  source : ProjectHirTypedCallTypeSpecSource,
  *,
  receiver : AdamasV2::ProjectHirTypeKey? = nil,
  type_bindings : Array(AdamasV2::ProjectHirTypeBinding) = [] of AdamasV2::ProjectHirTypeBinding,
  value_bindings : Array(AdamasV2::ProjectHirValueBinding) = [] of AdamasV2::ProjectHirValueBinding,
  formal_mapping : Array(AdamasV2::ProjectHirFormalArgumentMapping) = [] of AdamasV2::ProjectHirFormalArgumentMapping,
  argument_types : Array(AdamasV2::ProjectHirTypeKey) = [] of AdamasV2::ProjectHirTypeKey,
  options : AdamasV2::ProjectHirSemanticOptionsKey = AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v1", "1.21.1"),
) : AdamasV2::ProjectHirProvisionalMethodInstanceKey
  AdamasV2::ProjectHirProvisionalMethodInstanceKey.new(
    source.ref(1_i64),
    receiver,
    type_bindings,
    value_bindings,
    formal_mapping,
    argument_types,
    AdamasV2::ProjectHirBlockContractKey.new(AdamasV2::ProjectHirBlockContractKind::NoBlock),
    options
  )
end

describe "ProjectHir typed-call data types" do
  it "keys forall variables by exact declaration identity and position" do
    source = ProjectHirTypedCallTypeSpecSource.new
    same_unit_new_revision = ProjectHirTypedCallTypeSpecSource.new
    variable = AdamasV2::ProjectHirForallTypeVariableKey.new(source.ref(4_i64), 0)
    same_variable = AdamasV2::ProjectHirForallTypeVariableKey.new(source.ref(4_i64), 0)
    other_position = AdamasV2::ProjectHirForallTypeVariableKey.new(source.ref(4_i64), 1)
    other_snapshot = AdamasV2::ProjectHirForallTypeVariableKey.new(same_unit_new_revision.ref(4_i64), 0)

    variable.should eq(same_variable)
    variable.hash.should eq(same_variable.hash)
    variable.should_not eq(other_position)
    variable.should_not eq(other_snapshot)
    AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32).should_not eq(
      AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Bool)
    )
  end

  it "compares every provisional instance field and owns its arrays" do
    source = ProjectHirTypedCallTypeSpecSource.new
    declaration = source.ref(1_i64)
    variable = AdamasV2::ProjectHirForallTypeVariableKey.new(declaration, 0)
    foreign_variable = AdamasV2::ProjectHirForallTypeVariableKey.new(source.ref(2_i64), 0)
    int32 = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
    bool = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Bool)
    binding = AdamasV2::ProjectHirTypeBinding.new(variable, int32)
    value_binding = AdamasV2::ProjectHirValueBinding.new(0, AdamasV2::ProjectHirInt32ValueKey.new(7))
    mapping = AdamasV2::ProjectHirFormalArgumentMapping.new(0, 0)
    bindings = [binding]
    values = [value_binding]
    mappings = [mapping]
    argument_types = [int32] of AdamasV2::ProjectHirTypeKey
    key = project_hir_type_spec_key(
      source,
      type_bindings: bindings,
      value_bindings: values,
      formal_mapping: mappings,
      argument_types: argument_types
    )
    equal_key = project_hir_type_spec_key(
      source,
      type_bindings: [binding],
      value_bindings: [value_binding],
      formal_mapping: [mapping],
      argument_types: [int32] of AdamasV2::ProjectHirTypeKey
    )

    key.should eq(equal_key)
    key.hash.should eq(equal_key.hash)

    bindings.clear
    values.clear
    mappings.clear
    argument_types.clear
    key.type_bindings.size.should eq(1)
    key.value_bindings.size.should eq(1)
    key.formal_argument_mapping.size.should eq(1)
    key.argument_type_keys.should eq([int32])
    key.type_bindings.clear
    key.value_bindings.clear
    key.formal_argument_mapping.clear
    key.argument_type_keys.clear
    key.should eq(equal_key)

    project_hir_type_spec_key(source, receiver: int32).should_not eq(key)
    project_hir_type_spec_key(source, type_bindings: [AdamasV2::ProjectHirTypeBinding.new(variable, bool)]).should_not eq(key)
    project_hir_type_spec_key(source, value_bindings: [AdamasV2::ProjectHirValueBinding.new(0, AdamasV2::ProjectHirBoolValueKey.new(true))]).should_not eq(
      project_hir_type_spec_key(source, value_bindings: [value_binding])
    )
    project_hir_type_spec_key(source, formal_mapping: [AdamasV2::ProjectHirFormalArgumentMapping.new(0, 1)], argument_types: [int32, int32]).should_not eq(
      project_hir_type_spec_key(source, formal_mapping: [mapping], argument_types: [int32, int32])
    )
    project_hir_type_spec_key(source, argument_types: [bool]).should_not eq(project_hir_type_spec_key(source, argument_types: [int32]))
    project_hir_type_spec_key(source, options: AdamasV2::ProjectHirSemanticOptionsKey.new("cold-typed-call-v2", "1.21.1")).should_not eq(
      project_hir_type_spec_key(source)
    )
    expect_raises(ArgumentError, "type binding parameter belongs to another declaration") do
      project_hir_type_spec_key(source, type_bindings: [AdamasV2::ProjectHirTypeBinding.new(foreign_variable, int32)])
    end

    other_snapshot = ProjectHirTypedCallTypeSpecSource.new
    project_hir_type_spec_key(other_snapshot).should_not eq(project_hir_type_spec_key(source))
  end

  it "keeps semantic option strings immutable across construction, getters, and hash lookup" do
    source = ProjectHirTypedCallTypeSpecSource.new
    profile_id = String.new("cold-typed-call-v1".to_slice)
    language_version = String.new("1.21.1".to_slice)
    options = AdamasV2::ProjectHirSemanticOptionsKey.new(profile_id, language_version)
    key = project_hir_type_spec_key(source, options: options)
    lookup = {} of AdamasV2::ProjectHirProvisionalMethodInstanceKey => String
    lookup[key] = "retained"
    original_hash = key.hash

    profile_id.to_unsafe[0] = 'X'.ord.to_u8
    language_version.to_unsafe[0] = 'X'.ord.to_u8
    profile_copy = options.profile_id
    language_copy = options.language_version
    profile_copy.to_unsafe[0] = 'Y'.ord.to_u8
    language_copy.to_unsafe[0] = 'Y'.ord.to_u8
    key_profile_copy = key.semantic_options.profile_id
    key_language_copy = key.semantic_options.language_version
    key_profile_copy.to_unsafe[0] = 'Z'.ord.to_u8
    key_language_copy.to_unsafe[0] = 'Z'.ord.to_u8

    options.profile_id.should eq("cold-typed-call-v1")
    options.language_version.should eq("1.21.1")
    key.hash.should eq(original_hash)
    lookup[key].should eq("retained")
  end

  it "keeps candidate dependencies outside instance identity and returns defensive copies" do
    source = ProjectHirTypedCallTypeSpecSource.new
    key = project_hir_type_spec_key(source)
    candidate_refs = [source.ref(10_i64)]
    barrier_refs = [source.ref(11_i64)]
    dependency = AdamasV2::ProjectHirCandidateSetDependency.new(
      source.ref(0_i64),
      AdamasV2::ProjectDeclarationCoverageState::Partial,
      candidate_refs,
      barrier_refs
    )
    deps = AdamasV2::ProjectHirTypedCallDependencySet.new(
      [dependency],
      [] of AdamasV2::ProjectHirNestedCallDependency
    )

    candidate_refs.clear
    barrier_refs.clear
    dependency.candidate_declaration_refs.size.should eq(1)
    dependency.unknown_barrier_refs.size.should eq(1)
    deps.candidate_sets.clear
    deps.candidate_sets.size.should eq(1)
    deps.nested_calls.clear
    deps.nested_calls.should be_empty
    key.should eq(project_hir_type_spec_key(source))
  end

  it "keeps formal applicability, body outcomes, and closure outcomes distinct" do
    source = ProjectHirTypedCallTypeSpecSource.new
    site = source.call_site
    candidate = source.ref(20_i64)
    int32 = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
    variable = AdamasV2::ProjectHirForallTypeVariableKey.new(candidate, 0)
    type_binding = AdamasV2::ProjectHirTypeBinding.new(variable, int32)
    mapping = AdamasV2::ProjectHirFormalArgumentMapping.new(0, 0)
    type_bindings = [type_binding]
    formal_mapping = [mapping]
    applicable = AdamasV2::ProjectHirFormalApplicable.new(site, candidate, type_bindings, [] of AdamasV2::ProjectHirValueBinding, formal_mapping)
    type_bindings.clear
    formal_mapping.clear

    applicable.call_site.same?(site).should be_true
    applicable.candidate_declaration_ref.should eq(candidate)
    applicable.type_bindings.should eq([type_binding])
    applicable.formal_argument_mapping.should eq([mapping])
    applicable.value_bindings.should be_empty

    source_ref = source.ref(21_i64)
    diagnostic = AdamasV2::ProjectHirTypedCallDiagnostic.new("DeclaredResultMismatch", source_ref, "checked result differs")
    body_result = AdamasV2::ProjectHirBodyDiagnostic.new(diagnostic)
    body_result.should be_a(AdamasV2::ProjectHirBodyDiagnostic)
    # Formal applicability contains no body result or diagnostic field.
    applicable.should be_a(AdamasV2::ProjectHirFormalApplicable)

    deps = AdamasV2::ProjectHirTypedCallDependencySet.new(
      [] of AdamasV2::ProjectHirCandidateSetDependency,
      [] of AdamasV2::ProjectHirNestedCallDependency
    )
    roots = [AdamasV2::ProjectHirTypedCallRootResult.new(source.ref(0_i64), project_hir_type_spec_key(source), int32)]
    ready = AdamasV2::ProjectHirTypedCallReady.new(roots, deps)
    roots.clear
    ready.roots.size.should eq(1)
    ready.roots.clear
    ready.roots.size.should eq(1)

    budget = AdamasV2::ProjectHirTypedCallBudget.new(max_work_items: 1, max_active_depth: 1, max_distinct_instances: 1)
    expect_raises(ArgumentError) do
      AdamasV2::ProjectHirTypedCallBudgetExceeded.new(budget, 1, 0, 0, deps)
    end
    AdamasV2::ProjectHirTypedCallBudgetExceeded.new(budget, 2, 1, 1, deps)
    expect_raises(ArgumentError) do
      AdamasV2::ProjectHirTypedCallBudget.new(max_work_items: 0, max_active_depth: 1, max_distinct_instances: 1)
    end
    expect_raises(ArgumentError) { AdamasV2::ProjectHirFormalArgumentMapping.new(-1, 0) }
  end

  it "copies diagnostic strings and represents pending calls without a selected target" do
    source = ProjectHirTypedCallTypeSpecSource.new
    code = String.new("DeclaredResultMismatch".to_slice)
    message = String.new("checked result differs".to_slice)
    diagnostic = AdamasV2::ProjectHirTypedCallDiagnostic.new(code, source.ref(1_i64), message)

    code.to_unsafe[0] = 'X'.ord.to_u8
    message.to_unsafe[0] = 'X'.ord.to_u8
    code_copy = diagnostic.code
    message_copy = diagnostic.message
    code_copy.to_unsafe[0] = 'Y'.ord.to_u8
    message_copy.to_unsafe[0] = 'Y'.ord.to_u8
    diagnostic.code.should eq("DeclaredResultMismatch")
    diagnostic.message.should eq("checked result differs")

    site = source.call_site(7_i64)
    request = AdamasV2::ProjectHirPendingNestedCallRequest.new(site)
    pending_requests = [request]
    deps = AdamasV2::ProjectHirTypedCallDependencySet.new(
      [] of AdamasV2::ProjectHirCandidateSetDependency,
      [] of AdamasV2::ProjectHirNestedCallDependency
    )
    pending = AdamasV2::ProjectHirBodyPending.new(deps, pending_requests)
    pending_requests.clear

    request.call_site.same?(site).should be_true
    request.call_ref.should eq(site.call.source_ref)
    pending.pending_call_requests.size.should eq(1)
    pending.pending_call_requests.first.call_ref.should eq(site.call.source_ref)
    pending.pending_call_requests.clear
    pending.pending_call_requests.size.should eq(1)
    pending.dependencies.nested_calls.should be_empty
  end
end
