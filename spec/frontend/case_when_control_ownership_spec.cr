require "../spec_helper"
require "json"
require "digest/sha256"

module AdamasV2
  # Keep the private ownership validator directly testable without widening the
  # production API. Graph construction and SyntaxTree validation stay separate.
  def self.validate_case_when_ownership_for_spec!(
    revision : SourceRevision,
    nodes : Array(SyntaxNode),
    parent_index : Array(Int32),
  ) : Nil
    CaseWhenOwnershipValidator.new(revision).validate_ownership!(nodes, parent_index)
  end
end

private record CaseWhenControlOwnerGraph,
  revision : AdamasV2::SourceRevision,
  nodes : Array(AdamasV2::SyntaxNode),
  parent_index : Array(Int32)

private def case_when_control_owner_rows : Array(JSON::Any)
  JSON.parse(File.read("spec/frontend/fixtures/case_when_control_candidate_statuses.json"))["cases"].as_a
end

private def case_when_control_owner_source(name : String) : String
  row = case_when_control_owner_rows.find { |entry| entry["name"].as_s == name }
  row.should_not be_nil
  selected = row.not_nil!
  source = selected["source"].as_s
  Digest::SHA256.hexdigest(source).should eq(selected["source_sha256"].as_s), name
  source
end

private def case_when_control_owner_tree(name : String) : AdamasV2::SyntaxTree
  source = case_when_control_owner_source(name)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-control-owner-spec", "mem://case-control-owner/#{name}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{result.issue.try(&.message)}"
  result.tree.not_nil!
end

private def case_when_control_owner_copy_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  children : Array(AdamasV2::NodeRef),
  end_span : AdamasV2::SourceSpan? = node.end_span,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, kind, node.span, node.name, node.value, children, node.call_form,
    name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, end_span, node.integer_literal
  )
end

private def case_when_control_owner_graph(
  revision : AdamasV2::SourceRevision,
  nodes : Array(AdamasV2::SyntaxNode),
) : CaseWhenControlOwnerGraph
  raise "owner graph cannot be empty" if nodes.empty?

  arena = nodes.first.ref.owner
  parents = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |node, parent_index|
    node.ref.owner.should eq(arena)
    node.ref.index.should eq(parent_index.to_i64)
    node.children.each do |child|
      child.owner.should eq(arena)
      child.index.should be >= 0
      child.index.should be < nodes.size
      child_index = child.index.to_i32
      nodes[child_index].ref.should eq(child)
      parents[child_index].should eq(-1), "forged owner graphs must have unique parents"
      parents[child_index] = parent_index.to_i32
    end
  end
  CaseWhenControlOwnerGraph.new(revision, nodes, parents)
end

private def case_when_control_owner_tree_graph(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  case_when_control_owner_graph(tree.revision, tree.nodes)
end

private def case_when_control_owner_wrap(
  tree : AdamasV2::SyntaxTree,
  target : AdamasV2::SyntaxNode,
  wrapper_kinds : Array(AdamasV2::SyntaxNodeKind),
) : CaseWhenControlOwnerGraph
  nodes = tree.nodes.dup
  graph = case_when_control_owner_graph(tree.revision, nodes)
  target_index = target.ref.index.to_i32
  parent_index = graph.parent_index[target_index]
  parent_index.should be >= 0
  parent = nodes[parent_index]
  wrapped_ref = target.ref

  wrapper_kinds.each do |kind|
    wrapper_ref = AdamasV2::NodeRef.new(target.ref.owner, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(wrapper_ref, kind, target.span, nil, nil, [wrapped_ref])
    wrapped_ref = wrapper_ref
  end

  replacement = parent.children.map { |child| child == target.ref ? wrapped_ref : child }
  replacement.count(wrapped_ref).should eq(1)
  nodes[parent_index] = case_when_control_owner_copy_node(parent, parent.kind, replacement)
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_case(tree : AdamasV2::SyntaxTree, innermost : Bool = false) : AdamasV2::SyntaxNode
  cases = tree.nodes.select(&.kind.case?)
  cases.should_not be_empty
  innermost ? cases.max_by(&.span.start_byte) : cases.min_by(&.span.start_byte)
end

private def case_when_control_owner_control(
  graph : CaseWhenControlOwnerGraph,
  case_node : AdamasV2::SyntaxNode,
) : Int32
  parent_index = graph.parent_index[case_node.ref.index.to_i32]
  parent_index.should be >= 0
  control = graph.nodes[parent_index]
  control.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless).should be_true
  control.children.should contain(case_node.ref)
  parent_index
end

private def case_when_control_owner_control_edit(
  tree : AdamasV2::SyntaxTree,
  children : Array(AdamasV2::NodeRef),
  end_span : AdamasV2::SourceSpan? = nil,
  preserve_end_span : Bool = true,
) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  case_node = case_when_control_owner_case(tree)
  control_index = case_when_control_owner_control(graph, case_node)
  control = graph.nodes[control_index]
  changed_end = preserve_end_span ? end_span || control.end_span : end_span
  nodes = graph.nodes.dup
  nodes[control_index] = case_when_control_owner_copy_node(control, control.kind, children, changed_end)
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_receiver_method(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  nodes = graph.nodes.dup
  body_index = nodes.index(&.kind.method_body?).not_nil!
  method_index = graph.parent_index[body_index]
  method_index.should be >= 0
  method = nodes[method_index]
  method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  receiver_ref = AdamasV2::NodeRef.new(method.ref.owner, nodes.size.to_i64)
  receiver = AdamasV2::SyntaxNode.new(
    receiver_ref, AdamasV2::SyntaxNodeKind::MethodSelfReceiver, method.span, nil, nil,
    [] of AdamasV2::NodeRef
  )
  children = method.children
  children.insert(1, receiver_ref)
  nodes[method_index] = case_when_control_owner_copy_node(method, method.kind, children)
  nodes << receiver
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_visibility_method(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  nodes = graph.nodes.dup
  method_index = nodes.index(&.kind.method_def?).not_nil!
  method = nodes[method_index]
  nominal_index = graph.parent_index[method_index]
  nominal_index.should be >= 0
  nominal = nodes[nominal_index]
  nominal.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  wrapper_ref = AdamasV2::NodeRef.new(method.ref.owner, nodes.size.to_i64)
  wrapper = AdamasV2::SyntaxNode.new(
    wrapper_ref, AdamasV2::SyntaxNodeKind::VisibilityModifier, method.span, nil, nil, [method.ref]
  )
  children = nominal.children.map { |child| child == method.ref ? wrapper_ref : child }
  nodes[nominal_index] = case_when_control_owner_copy_node(nominal, nominal.kind, children)
  nodes << wrapper
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_function_method(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  nodes = graph.nodes.dup
  method_index = nodes.index(&.kind.method_def?).not_nil!
  nominal_index = graph.parent_index[method_index]
  nominal_index.should be >= 0
  nominal = nodes[nominal_index]
  nodes[nominal_index] = case_when_control_owner_copy_node(
    nominal, AdamasV2::SyntaxNodeKind::FunctionBody, nominal.children
  )
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_call_block_method(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  nodes = graph.nodes.dup
  method_index = nodes.index(&.kind.method_def?).not_nil!
  method = nodes[method_index]
  nominal_index = graph.parent_index[method_index]
  nominal_index.should be >= 0
  nominal = nodes[nominal_index]

  call_ref = AdamasV2::NodeRef.new(method.ref.owner, nodes.size.to_i64)
  block_ref = AdamasV2::NodeRef.new(method.ref.owner, nodes.size.to_i64 + 1)
  call_block_ref = AdamasV2::NodeRef.new(method.ref.owner, nodes.size.to_i64 + 2)
  call = AdamasV2::SyntaxNode.new(
    call_ref, AdamasV2::SyntaxNodeKind::Call, method.span, "invoke", nil,
    ([] of AdamasV2::NodeRef), AdamasV2::CallForm::Implicit
  )
  block = AdamasV2::SyntaxNode.new(block_ref, AdamasV2::SyntaxNodeKind::Block, method.span, nil, nil, [method.ref])
  call_block = AdamasV2::SyntaxNode.new(
    call_block_ref, AdamasV2::SyntaxNodeKind::CallWithBlock, method.span, nil, nil, [call_ref, block_ref]
  )
  children = nominal.children.map { |child| child == method.ref ? call_block_ref : child }
  nodes[nominal_index] = case_when_control_owner_copy_node(nominal, nominal.kind, children)
  nodes.concat([call, block, call_block])
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_top_level_method(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  nodes = graph.nodes.dup
  method_index = nodes.index(&.kind.method_def?).not_nil!
  method = nodes[method_index]
  nominal_index = graph.parent_index[method_index]
  nominal_index.should be >= 0
  nominal = nodes[nominal_index]
  nominal_children = nominal.children.reject { |child| child == method.ref }
  nodes[nominal_index] = case_when_control_owner_copy_node(nominal, nominal.kind, nominal_children)
  owner_index = graph.parent_index[nominal_index]
  owner_index.should be >= 0
  owner = nodes[owner_index]
  owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
  owner_children = owner.children.map { |child| child == nominal.ref ? method.ref : child }
  nodes[owner_index] = case_when_control_owner_copy_node(owner, owner.kind, owner_children)
  case_when_control_owner_graph(tree.revision, nodes)
end

private def case_when_control_owner_detached_case(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  case_node = case_when_control_owner_case(tree)
  parent_index = graph.parent_index[case_node.ref.index.to_i32]
  parent_index.should be >= 0
  parent = graph.nodes[parent_index]
  children = parent.children.reject { |child| child == case_node.ref }
  nodes = graph.nodes.dup
  nodes[parent_index] = case_when_control_owner_copy_node(parent, parent.kind, children)
  result = case_when_control_owner_graph(tree.revision, nodes)
  result.parent_index[case_node.ref.index.to_i32].should eq(-1)
  result
end

private def case_when_control_owner_nested_control_in_assignment(tree : AdamasV2::SyntaxTree) : CaseWhenControlOwnerGraph
  graph = case_when_control_owner_tree_graph(tree)
  inner_case = case_when_control_owner_case(tree, innermost: true)
  control_index = case_when_control_owner_control(graph, inner_case)
  control = graph.nodes[control_index]
  case_when_control_owner_wrap(tree, control, [AdamasV2::SyntaxNodeKind::Assign])
end

private def case_when_control_owner_mutation_graphs : Array(Tuple(String, CaseWhenControlOwnerGraph, String))
  tree = case_when_control_owner_tree("if_singleton_then_case")
  graph = case_when_control_owner_tree_graph(tree)
  case_node = case_when_control_owner_case(tree)
  control_index = case_when_control_owner_control(graph, case_node)
  control = graph.nodes[control_index]
  control_children = control.children
  condition = control_children[0]
  nop = control_children[2]

  mutations = [] of Tuple(String, CaseWhenControlOwnerGraph, String)
  mutations << {
    "Case in an assignment-value owner",
    case_when_control_owner_wrap(tree, case_node, [AdamasV2::SyntaxNodeKind::Assign]),
    "Case control must occupy a direct nominal or Case-arm statement slot",
  }
  mutations << {
    "Case under unrelated nested Expressions",
    case_when_control_owner_wrap(
      tree, case_node, [AdamasV2::SyntaxNodeKind::Expressions, AdamasV2::SyntaxNodeKind::Expressions]
    ),
    "Case Expressions must be the exact block-control then body",
  }
  mutations << {
    "Case moved into the If condition slot",
    case_when_control_owner_control_edit(tree, [case_node.ref, condition, nop]),
    "Case control then edges require source-owned line-separated, non-semicolon gaps",
  }
  mutations << {
    "Case moved into an explicit else slot",
    case_when_control_owner_control_edit(tree, [condition, nop, case_node.ref]),
    "Case control owner must be a block If/Unless with its implicit Nop else",
  }
  mutations << {
    "Case under a missing-end or postfix-like control",
    case_when_control_owner_control_edit(tree, control_children, end_span: nil, preserve_end_span: false),
    "Case control owner must be a block If/Unless with its implicit Nop else",
  }
  mutations << {
    "Case under a postfix-shaped control",
    case_when_control_owner_control_edit(tree, [case_node.ref, condition], end_span: nil, preserve_end_span: false),
    "Case control owner must be a block If/Unless with its implicit Nop else",
  }
  mutations << {
    "Case in a three-child MethodDef with a misplaced receiver",
    case_when_control_owner_receiver_method(tree),
    "Case MethodBody must belong to an admitted nominal MethodDef",
  }
  mutations << {
    "Case under a visibility-wrapped MethodDef",
    case_when_control_owner_visibility_method(tree),
    "Case requires a source-authenticated receiver-free nominal method",
  }
  mutations << {
    "Case under a FunctionBody method owner",
    case_when_control_owner_function_method(tree),
    "Case requires a source-authenticated receiver-free nominal method",
  }
  mutations << {
    "Case under a CallWithBlock method transplant",
    case_when_control_owner_call_block_method(tree),
    "Case requires a source-authenticated receiver-free nominal method",
  }
  mutations << {
    "Case under a top-level ClassDef method transplant",
    case_when_control_owner_top_level_method(tree),
    "Case requires a source-authenticated receiver-free nominal method",
  }
  mutations << {
    "Detached Case subtree",
    case_when_control_owner_detached_case(tree),
    "Case control must reach an admitted nominal method or Case-arm statement slot",
  }

  nested_tree = case_when_control_owner_tree("case_arm_nested_control_case")
  mutations << {
    "Nested Case control crosses an assignment owner in its Case-arm route",
    case_when_control_owner_nested_control_in_assignment(nested_tree),
    "Case control must occupy a direct nominal or Case-arm statement slot",
  }
  mutations
end

describe "Case control ownership validation" do
  it "accepts actual Complete direct-control and recursive Case-arm trees" do
    {
      "if_singleton_then_case",
      "case_arm_nested_control_case",
      "case_else_nested_unless_case",
    }.each do |name|
      tree = case_when_control_owner_tree(name)
      graph = case_when_control_owner_tree_graph(tree)
      AdamasV2.validate_case_when_ownership_for_spec!(tree.revision, graph.nodes, graph.parent_index)
    end
  end

  it "rejects source-backed wrong-owner graphs only after their refs and unique parents are built" do
    mutations = case_when_control_owner_mutation_graphs
    mutations.size.should eq(13)
    mutations.each do |name, graph, expected_message|
      error = expect_raises(ArgumentError) do
        AdamasV2.validate_case_when_ownership_for_spec!(graph.revision, graph.nodes, graph.parent_index)
      end
      error.message.should eq(expected_message), name
    end
  end

  it "keeps generic reference and Case-shape failures separate from owner rejection" do
    tree = case_when_control_owner_tree("if_singleton_then_case")
    graph = case_when_control_owner_tree_graph(tree)
    case_node = case_when_control_owner_case(tree)
    control_index = case_when_control_owner_control(graph, case_node)

    invalid_ref_nodes = graph.nodes.dup
    control = invalid_ref_nodes[control_index]
    foreign_ref = AdamasV2::NodeRef.new(
      AdamasV2::ArenaId.create(tree.revision, "case-owner-invalid-ref"), 0_i64
    )
    invalid_children = control.children
    invalid_children[1] = foreign_ref
    invalid_ref_nodes[control_index] = case_when_control_owner_copy_node(control, control.kind, invalid_children)
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, invalid_ref_nodes)
    end

    malformed_nodes = graph.nodes.dup
    malformed_case = malformed_nodes[case_node.ref.index.to_i32]
    malformed_nodes[case_node.ref.index.to_i32] = case_when_control_owner_copy_node(
      malformed_case, malformed_case.kind, malformed_case.children, end_span: nil
    )
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, malformed_nodes)
    end
    error.message.should eq("Case requires a source-owned subject, ordered arms, and exact end token")
  end
end
