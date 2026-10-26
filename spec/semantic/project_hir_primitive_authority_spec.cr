require "spec"
require "../../src/adamas_v2"
require "../../src/adamas_v2/semantic/project_hir/project_hir_typed_call_types"
require "../../src/adamas_v2/semantic/project_hir/project_hir_primitive_authority"
require "../support/native_instance_bridge"
require "../support/pinned_crystal_source_workspace"

private def primitive_authority_snapshot(source : String) : AdamasV2::ProjectHirSourceSnapshot
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("project-hir-primitive-authority") do |root|
    path = File.join(root, "main.cr")
    File.write(path, source)
    provider = AdamasV2::FileSourceProvider.new(
      project_root: root,
      workspace_id: "project-hir-primitive-authority-spec",
      resolution_root_id: "project-hir-primitive-authority-spec-root"
    )
    budget = AdamasV2::CompileSessionBudget.new(
      max_units: 1,
      max_require_edges: 1,
      max_dependency_depth: 1,
      max_file_bytes: 32_768_i64,
      max_aggregate_bytes: 32_768_i64,
      parse_budget: AdamasV2::ParseBudget.new(max_nesting: 48, max_nodes: 8_000, max_ast_depth: 160)
    )
    parsed = AdamasV2::CompileSession.new(
      source_provider: provider,
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: budget
    ).run(root_path: path)
    unless parsed.readiness.ready_for_semantic_phase?
      diagnostics = parsed.diagnostics.map { |diagnostic| "#{diagnostic.code}: #{diagnostic.message}" }.join("; ")
      raise "fixture did not reach semantic phase: #{source} (#{diagnostics})"
    end
    parsed.diagnostic_count.should eq(0)
    parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
    hir_budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1,
      max_nodes: 8_000_i64,
      max_require_edges: 1_i64,
      max_events: 8_000_i64,
      max_unit_depth: 1,
      max_ast_depth: 160,
      max_total_source_bytes: 32_768_i64
    )
    captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, hir_budget)
    captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
    captured.as(AdamasV2::ProjectHirSourceSnapshot)
  end
end

private def primitive_authority_unit(snapshot : AdamasV2::ProjectHirSourceSnapshot) : AdamasV2::SourceUnitKey
  event = snapshot.nominal_index.source_declaration_events.first?
  event ? event.source_ref.unit_key : raise "fixture has no source-owned declaration"
end

private def primitive_authority_path_handle(
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  terminal_name : String,
) : AdamasV2::ProjectHirNodeHandle
  primitive_authority_named_path_handle(snapshot, [terminal_name], true)
end

private def primitive_authority_named_path_handle(
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  segments : Array(String),
  absolute : Bool,
) : AdamasV2::ProjectHirNodeHandle
  unit = primitive_authority_unit(snapshot)
  tree = snapshot.tree_for(unit)
  node = tree.nodes.find do |candidate|
    candidate.kind.path? && candidate.path_is_absolute == absolute && candidate.children.size == segments.size &&
      candidate.children.each_with_index.all? do |child, index|
        segment = tree.resolve(child)
        segment.kind.path_segment? && segment.children.empty? && segment.name == segments[index]
      end
  end
  node ? snapshot.handle(unit, tree, node.ref) : raise "fixture has no #{absolute ? "absolute " : "relative "}#{segments.join("::")} path"
end

private def primitive_authority_literal_handle(
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  spelling : String,
) : AdamasV2::ProjectHirNodeHandle
  unit = primitive_authority_unit(snapshot)
  tree = snapshot.tree_for(unit)
  node = tree.nodes.find do |candidate|
    (candidate.kind.number_literal? && candidate.integer_literal.try(&.raw_spelling) == spelling) ||
      (candidate.kind.bool_literal? && candidate.value == spelling)
  end
  node ? snapshot.handle(unit, tree, node.ref) : raise "fixture has no literal #{spelling}"
end

private def primitive_authority_parameter_annotation_handle(
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  method_name : String,
) : AdamasV2::ProjectHirNodeHandle
  unit = primitive_authority_unit(snapshot)
  tree = snapshot.tree_for(unit)
  method = tree.nodes.find do |candidate|
    candidate.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef) && candidate.name == method_name
  end
  raise "fixture has no method #{method_name}" unless method
  method_node = method.not_nil!
  raise "fixture method #{method_name} has an unsupported receiver shape" unless method_node.children.size == 2
  signature = tree.resolve(method_node.children.first)
  signature_kind = method_node.kind.function_def? ? AdamasV2::SyntaxNodeKind::FunctionSignature : AdamasV2::SyntaxNodeKind::MethodSignature
  parameter_kind = method_node.kind.function_def? ? AdamasV2::SyntaxNodeKind::Parameter : AdamasV2::SyntaxNodeKind::MethodParameter
  raise "fixture method #{method_name} has no parameter signature" unless signature.kind == signature_kind && !signature.children.empty?
  parameter = tree.resolve(signature.children.first)
  raise "fixture method #{method_name} has no first parameter" unless parameter.kind == parameter_kind && !parameter.children.empty?
  type_node = tree.resolve(parameter.children.first)
  raise "fixture method #{method_name} parameter is not a path annotation" unless type_node.kind.path?
  snapshot.handle(unit, tree, type_node.ref)
end

private def primitive_authority_known(
  authority : AdamasV2::ProjectHirPrimitiveAuthority,
  resolution : AdamasV2::ProjectHirPrimitiveResolution,
) : AdamasV2::ProjectHirPrimitiveEvidence
  resolution.should be_a(AdamasV2::ProjectHirPrimitiveKnown)
  evidence = resolution.as(AdamasV2::ProjectHirPrimitiveKnown).evidence
  AdamasV2::ProjectHirPrimitiveAuthority.assert_issued_current!(authority, evidence)
  evidence
end

private def primitive_authority_expect_refusal(
  sources : AdamasV2::ProjectHirSourceSnapshot,
  code : AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode,
) : Nil
  result = AdamasV2::ProjectHirPrimitiveAuthority.bind(
    sources,
    AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
  )
  result.should be_a(AdamasV2::ProjectHirPrimitiveAuthorityRefusal)
  result.as(AdamasV2::ProjectHirPrimitiveAuthorityRefusal).code.should eq(code)
end

describe "ProjectHirPrimitiveAuthority" do
  it "binds locked primitive provenance only with complete declaration and call coverage" do
    snapshot = primitive_authority_snapshot(<<-CR)
      def identity(value : T) : T forall T
        value
      end

      def primitives(value : ::Int32, flag : ::Bool) : ::Int32
        value
      end

      def truth : ::Bool
        true
      end

      def untruth : ::Bool
        false
      end

      def unsupported_literals
        -1
        1_i64
        2147483648
        7
      end

      def caller : ::Int32
        identity(1_i32)
      end
      CR

    inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
    inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
    inventory.unknowns.should be_empty
    site = inventory.call_sites.find { |candidate| candidate.name == "identity" }.not_nil!
    site.enclosing_callable.should_not be_nil
    site.hook_barrier.should be_nil

    environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
    result = AdamasV2::ProjectHirPrimitiveAuthority.bind(snapshot, environment)
    result.should be_a(AdamasV2::ProjectHirPrimitiveAuthority)
    authority = result.as(AdamasV2::ProjectHirPrimitiveAuthority)
    AdamasV2::ProjectHirPrimitiveAuthority.assert_bound_to!(authority, snapshot, environment)

    # Binding is limited to primitive declaration collision checks; the
    # complete body-call inventory is retained unchanged.
    AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot).unknowns.map do |unknown|
      {unknown.node.source_ref, unknown.reason}
    end.should eq(inventory.unknowns.map { |unknown| {unknown.node.source_ref, unknown.reason} })

    int32 = primitive_authority_known(authority, authority.resolve_type_annotation(primitive_authority_path_handle(snapshot, "Int32")))
    int32.primitive_type.should eq(AdamasV2::ProjectHirPrimitiveType::Int32)
    bool = primitive_authority_known(authority, authority.resolve_type_annotation(primitive_authority_path_handle(snapshot, "Bool")))
    bool.primitive_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
    literal = primitive_authority_known(authority, authority.resolve_literal(primitive_authority_literal_handle(snapshot, "1_i32")))
    literal.int32_value.should eq(1)
    true_literal = primitive_authority_known(authority, authority.resolve_literal(primitive_authority_literal_handle(snapshot, "true")))
    true_literal.primitive_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
    true_literal.bool_value.should eq(true)
    false_literal = primitive_authority_known(authority, authority.resolve_literal(primitive_authority_literal_handle(snapshot, "false")))
    false_literal.primitive_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
    false_literal.bool_value.should eq(false)

    bindings = authority.core_source_bindings
    bindings.size.should eq(3)
    bindings.map(&.relative_path).should eq(["int.cr", "bool.cr", "primitives.cr"])
    bindings.clear
    bindings.first?.should be_nil
    authority.core_source_bindings.size.should eq(3)
    authority.core_source_bindings.last.sha256.should eq("62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf")

    # A second issuer is not allowed to consume evidence from the first one.
    second = AdamasV2::ProjectHirPrimitiveAuthority.bind(snapshot, environment).as(AdamasV2::ProjectHirPrimitiveAuthority)
    expect_raises(ArgumentError) do
      AdamasV2::ProjectHirPrimitiveAuthority.assert_issued_current!(second, int32)
    end
    reconstructed = AdamasV2::ProjectHirPrimitiveEvidence.new(
      int32.source_handle,
      int32.role,
      int32.primitive_type
    )
    expect_raises(ArgumentError) do
      AdamasV2::ProjectHirPrimitiveAuthority.assert_issued_current!(authority, reconstructed)
    end

    decimal_i64 = authority.resolve_literal(primitive_authority_literal_handle(snapshot, "1_i64"))
    decimal_i64.should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    large_decimal = authority.resolve_literal(primitive_authority_literal_handle(snapshot, "2147483648"))
    large_decimal.should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    unsuffixed_decimal = authority.resolve_literal(primitive_authority_literal_handle(snapshot, "7"))
    unsuffixed_decimal.should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
  end

  it "does not confuse a same-spelled nested primitive with the root primitive" do
    snapshot = primitive_authority_snapshot(<<-CR)
      def bare(value : Int32) : Int32
        value
      end

      module Other
        class Int32
        end
      end

      def nested(value : Other::Int32) : Other::Int32
        value
      end

      def identity(value : T) : T forall T
        value
      end

      def caller : ::Int32
        identity(2_i32)
      end
      CR

    result = AdamasV2::ProjectHirPrimitiveAuthority.bind(
      snapshot,
      AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
    )
    result.should be_a(AdamasV2::ProjectHirPrimitiveAuthority)

    authority = result.as(AdamasV2::ProjectHirPrimitiveAuthority)
    authority.resolve_type_annotation(
      primitive_authority_parameter_annotation_handle(snapshot, "bare")
    ).should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    authority.resolve_type_annotation(
      primitive_authority_parameter_annotation_handle(snapshot, "nested")
    ).should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    primitive_authority_known(
      authority,
      authority.resolve_type_annotation(primitive_authority_named_path_handle(snapshot, ["Int32"], true))
    ).primitive_type.should eq(AdamasV2::ProjectHirPrimitiveType::Int32)
  end

  it "keeps a source-authenticated SelfType outside primitive type authority" do
    snapshot = primitive_authority_snapshot(<<-CR)
      class SelfPrimitiveAuthorityGuard
        def digest(&callback : self -> self?) : Bytes
          callback
        end
      end
      CR

    result = AdamasV2::ProjectHirPrimitiveAuthority.bind(
      snapshot,
      AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
    )
    result.should be_a(AdamasV2::ProjectHirPrimitiveAuthority)
    authority = result.as(AdamasV2::ProjectHirPrimitiveAuthority)

    unit = primitive_authority_unit(snapshot)
    tree = snapshot.tree_for(unit)
    method = tree.nodes.find { |candidate| candidate.kind.method_def? && candidate.name == "digest" }.not_nil!
    signature = tree.resolve(method.children.first)
    block_parameter = signature.children.map { |ref| tree.resolve(ref) }
      .find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(block_parameter.children.first)
    inputs = tree.resolve(proc_type.children.first)
    self_type = tree.resolve(inputs.children.first)
    self_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)

    resolution = authority.resolve_type_annotation(snapshot.handle(unit, tree, self_type.ref))
    resolution.should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    resolution.as(AdamasV2::ProjectHirPrimitiveUnknown).reason.should eq(
      AdamasV2::ProjectHirPrimitiveUnknownReason::UnsupportedTypeSyntax
    )
  end

  it "binds each authority to one exact snapshot and environment object" do
    source = "def identity(value : ::Int32) : ::Int32\n  value\nend\n"
    snapshot = primitive_authority_snapshot(source)
    environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
    authority = AdamasV2::ProjectHirPrimitiveAuthority.bind(snapshot, environment)
      .as(AdamasV2::ProjectHirPrimitiveAuthority)
    foreign_snapshot = primitive_authority_snapshot(source)
    other_environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment

    AdamasV2::ProjectHirPrimitiveAuthority.assert_bound_to!(authority, snapshot, environment)
    expect_raises(ArgumentError) do
      AdamasV2::ProjectHirPrimitiveAuthority.assert_bound_to!(authority, foreign_snapshot, environment)
    end
    expect_raises(ArgumentError) do
      AdamasV2::ProjectHirPrimitiveAuthority.assert_bound_to!(authority, snapshot, other_environment)
    end
  end

  it "refuses a mutated private pinned-core copy during a fresh capture" do
    sources = primitive_authority_snapshot("def identity(value : ::Int32) : ::Int32\n  value\nend\n")
    pinned_src, _pinned_lib = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_roots
    workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      {"int.cr", "bool.cr", "primitives.cr"}.each do |relative_path|
        FileUtils.cp(File.join(pinned_src, relative_path), File.join(workspace.pin_src_root, relative_path))
      end
      copied_int = File.join(workspace.pin_src_root, "int.cr")
      File.write(copied_int, File.read(copied_int) + "\n")

      loaded = workspace.load_profile
      loaded.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      result = AdamasV2::ProjectHirPrimitiveAuthority.bind(
        sources,
        loaded.as(AdamasV2::PinnedCrystalSourceEnvironment)
      )
      result.should be_a(AdamasV2::ProjectHirPrimitiveAuthorityRefusal)
      result.as(AdamasV2::ProjectHirPrimitiveAuthorityRefusal).code.should eq(
        AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::CoreSourceMismatch
      )
    ensure
      workspace.remove
    end
  end

  it "refuses a root direct call even when a same-name ordinary method is captured" do
    snapshot = primitive_authority_snapshot(<<-CR)
      def identity(value : T) : T forall T
        value
      end

      identity(1_i32)
      CR

    inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
    inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
    inventory.unknowns.size.should eq(1)
    inventory.unknowns.first.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook)
    primitive_authority_expect_refusal(
      snapshot,
      AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage
    )
  end

  it "does not let a same-name ordinary method prove a pinned macro call harmless" do
    snapshot = primitive_authority_snapshot(<<-CR)
      def record(name)
        42
      end

      record(Foo)
      CR

    inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
    inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
    inventory.call_sites.any? { |site| site.name == "record" && !site.hook_barrier.nil? }.should be_true
    primitive_authority_expect_refusal(
      snapshot,
      AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage
    )
  end

  it "refuses root or canonically rooted nested Int32 and Bool contributions" do
    [
      {"class ::Int32\nend\n", AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::PrimitiveTypeCollision},
      {"module Outer\n  class ::Bool\n  end\nend\n", AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::PrimitiveTypeCollision},
      {"struct ::Int32\nend\n", AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::PrimitiveTypeCollision},
    ].each do |source, code|
      primitive_authority_expect_refusal(primitive_authority_snapshot(source), code)
    end
  end

  it "keeps unpaired calls, aliases, conditionals, and opaque hooks as blockers" do
    [
      "missing_name()\n",
      "alias LocalPrimitive = ::Int32\n",
      "if true\n  class ConditionalType\n  end\nend\n",
      "class WithExternal\n  include External\nend\n",
    ].each do |source|
      primitive_authority_expect_refusal(
        primitive_authority_snapshot(source),
        AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage
      )
    end
  end

  it "does not ignore a receiver-call barrier merely because a same-name root method exists" do
    snapshot = primitive_authority_snapshot(<<-CR)
      def identity(value : T) : T forall T
        value
      end

      receiver.identity(1_i32)
      CR

    primitive_authority_expect_refusal(
      snapshot,
      AdamasV2::ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage
    )
  end

  it "rejects foreign handles and leaves unsupported numeric syntax unknown" do
    source = <<-CR
      def primitives(value : ::Int32, flag : ::Bool) : ::Int32
        value
      end
      -1
      1_i64
      2147483648
      CR
    snapshot = primitive_authority_snapshot(source)
    authority = AdamasV2::ProjectHirPrimitiveAuthority.bind(
      snapshot,
      AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
    ).as(AdamasV2::ProjectHirPrimitiveAuthority)
    foreign = primitive_authority_snapshot(source)
    foreign_handle = primitive_authority_path_handle(foreign, "Int32")
    authority.resolve_type_annotation(foreign_handle).should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    authority.resolve_literal(primitive_authority_literal_handle(snapshot, "-1")).should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    authority.resolve_literal(primitive_authority_literal_handle(snapshot, "1_i64")).should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
    authority.resolve_literal(primitive_authority_literal_handle(snapshot, "2147483648")).should be_a(AdamasV2::ProjectHirPrimitiveUnknown)
  end
end
