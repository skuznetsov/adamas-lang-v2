require "../support/adamas_generic_inference"

private ADAMAS_PRIVATE_GENERIC_VALIDATION_SOURCE = <<-ADAMAS
  private def identity(value)
    value
  end

  identity(1_i32)
  other(1_i32)
  ADAMAS

private def adamas_private_generic_validation_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 1,
    max_nodes: 1_024_i64,
    max_require_edges: 1_i64,
    max_events: 2_048_i64,
    max_unit_depth: 1,
    max_ast_depth: 64,
    max_total_source_bytes: 16_384_i64,
  )
end

private def adamas_private_generic_validation_entry(
  bridge : AdamasV2::ProjectHirNativeSourceBridge,
  origin : AdamasV2::ProjectSourceOrigin,
  definition : AdamasV2::SyntaxNode,
  body : AdamasV2::SyntaxNode,
  scalar : AdamasV2::ScalarTree,
  result_type : AdamasV2::ScalarValueType = AdamasV2::ScalarValueType::Int32,
) : AdamasV2::ProjectNativeCallGraphCallable
  declaration = bridge.to_hir(origin.ref(definition.ref))
  body_handle = bridge.to_hir(origin.ref(body.ref))
  AdamasV2::ProjectNativeCallGraphCallable.issue(
    AdamasV2::FunctionRef.new(AdamasV2::FunctionProgramOwner.issue, 0_i64),
    declaration,
    origin,
    declaration,
    body_handle,
    scalar,
    [AdamasV2::ScalarValueType::Int32],
    result_type,
  )
end

private def with_adamas_private_generic_validation(source = ADAMAS_PRIVATE_GENERIC_VALIDATION_SOURCE, &)
  parsed = AdamasInvariantInferenceFixture.parse_invariant(source)
  budget = adamas_private_generic_validation_budget
  sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, budget).as(AdamasV2::ProjectSourceOriginsSealed)
  bridge = AdamasV2::ProjectHirNativeSourceBridge.capture(sealed.origins, budget).as(AdamasV2::ProjectHirNativeSourceBridge)
  origin = sealed.origins.root_origin
  tree = origin.tree
  definition = AdamasV2::ProjectHirPrivateGenericSignature.root_candidates(tree).first
  body = tree.resolve(definition.children.last)
  signature = tree.resolve(definition.children.first)
  parameter = tree.resolve(signature.children.first)
  expression = tree.resolve(body.children.first)
  scalar = AdamasV2::ScalarLowerer.new(origin.revision).lower_roots(
    tree,
    [expression.ref],
    body.span,
    [AdamasV2::ScalarParameter.new(parameter.name.not_nil!, AdamasV2::ScalarValueType::Int32,
      parameter.name_span || parameter.span, parameter.ref)],
  )
  scalar.success?.should be_true, scalar.diagnostic.try(&.message)
  parent_index = AdamasV2::ProjectNativeCallGraphSourceValidator.parent_indexes(
    sealed.origins,
    AdamasV2::ScalarCompileBudget.new,
  )[origin.unit_key]
  yield bridge, origin, definition, body, scalar.tree.not_nil!, parent_index
end

describe "G5 private generic native publication validation" do
  it "admits only the issued same-unit private identity proof and its exact call target" do
    with_adamas_private_generic_validation do |bridge, origin, definition, body, scalar, parents|
      entry = adamas_private_generic_validation_entry(bridge, origin, definition, body, scalar)
      AdamasV2::ProjectNativeCallGraphSourceValidator.validate_entry_shape!(bridge, entry, definition, body, parents)

      call = origin.tree.nodes.find { |node| node.kind.call? && node.name == "identity" }.not_nil!
      indexes = {origin.unit_key => parents}
      AdamasV2::ProjectNativeCallGraphSourceValidator.validate_call_target!(bridge, origin, call, entry, indexes)

      other_call = origin.tree.nodes.find { |node| node.kind.call? && node.name == "other" }.not_nil!
      expect_raises(ArgumentError, "graph call name differs from its exact selected declaration") do
        AdamasV2::ProjectNativeCallGraphSourceValidator.validate_call_target!(bridge, origin, other_call, entry, indexes)
      end
    end
  end

  it "refuses a forged result type and a substituted scalar body" do
    with_adamas_private_generic_validation do |bridge, origin, definition, body, scalar, parents|
      wrong_result = adamas_private_generic_validation_entry(
        bridge, origin, definition, body, scalar, AdamasV2::ScalarValueType::Bool,
      )
      expect_raises(ArgumentError, /private generic graph result/) do
        AdamasV2::ProjectNativeCallGraphSourceValidator.validate_entry_shape!(bridge, wrong_result, definition, body, parents)
      end

      # Valid scalar trees can use a different local at the exact read span
      # or a real literal from a caller in the same source revision.
      nodes = scalar.nodes
      read = nodes.first
      nodes[0] = AdamasV2::ScalarNode.new(read.ref, read.kind, read.span, nil, 1, read.name, read.children)
      wrong_slot = AdamasV2::ScalarTree.new(scalar.revision, scalar.arena_id, scalar.root, 2,
        nodes, scalar.local_types * 2, ["unused", read.name.not_nil!], language_profile: scalar.language_profile)
      literal = origin.tree.nodes.find(&.kind.number_literal?).not_nil!.span
      nodes[0] = AdamasV2::ScalarNode.new(read.ref, AdamasV2::ScalarNodeKind::Int32Literal, literal, 1, nil, nil, [] of AdamasV2::NodeRef)
      nodes[1] = AdamasV2::ScalarNode.new(scalar.root, AdamasV2::ScalarNodeKind::Sequence, literal, nil, nil, nil, [read.ref])
      constant = AdamasV2::ScalarTree.new(scalar.revision, scalar.arena_id, scalar.root, scalar.local_count,
        nodes, scalar.local_types, scalar.local_names, language_profile: scalar.language_profile)
      [wrong_slot, constant].each do |substituted|
        forged_body = adamas_private_generic_validation_entry(bridge, origin, definition, body, substituted)
        expect_raises(ArgumentError, /private generic graph scalar body/) do
          AdamasV2::ProjectNativeCallGraphSourceValidator.validate_entry_shape!(bridge, forged_body, definition, body, parents)
        end
      end
    end
  end

  it "rejects private publication when a same-named root callable could receive the call" do
    source = <<-ADAMAS
      private def identity(value)
        value
      end

      def identity(value : ::Int32) : ::Int32
        value
      end

      identity(1_i32)
      0_i32
      ADAMAS
    with_adamas_private_generic_validation(source) do |bridge, origin, definition, body, scalar, parents|
      entry = adamas_private_generic_validation_entry(bridge, origin, definition, body, scalar)
      expect_raises(ArgumentError, /requires a unique same-unit HIR signature/) do
        AdamasV2::ProjectNativeCallGraphSourceValidator.validate_entry_shape!(bridge, entry, definition, body, parents)
      end
    end
  end
end
