require "../spec_helper"

private def nominal_typed_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-local-nominal-binding", "mem://typed-local-nominal-binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nominal_typed_binding_node_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def nominal_typed_binding_replace_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  call_form : AdamasV2::CallForm?,
  name_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    node.children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    node.external_parameter_name
  )
end

private def nominal_typed_binding_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| yield node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "typed local binding replay in nominal bodies" do
  it "replays a postfix declaration body before its trailing nominal condition" do
    source = <<-CR
      class NominalTypedPostfixProbe
        value : Int32 = 1 if value
        value
      end
      CR
    result = nominal_typed_binding_parse(source, "class-postfix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find do |node|
      node.kind.typed_local_declaration? && node.children.first?.try { |ref| tree.resolve(ref).name == "value" }
    end.not_nil!
    nominal_typed_binding_node_text(tree, declaration).should eq("value : Int32 = 1")

    control = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == declaration.span.start_byte
    end.not_nil!
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.var?.should be_true
    condition.name.should eq("value")

    later_start = source.rindex("value").not_nil!
    later = tree.nodes.find do |node|
      node.name == "value" && node.span.start_byte == later_start.to_i64
    end.not_nil!
    later.kind.var?.should be_true
  end

  it "rejects a forged implicit Call where the postfix condition must be a bound Var" do
    source = "class NominalTypedPostfixForgery\n  value : Int32 = 1 if value\nend\n"
    result = nominal_typed_binding_parse(source, "class-postfix-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == source.index("value :").not_nil!.to_i64
    end.not_nil!
    condition = tree.resolve(control.children[0])
    condition.kind.var?.should be_true

    error = expect_raises(ArgumentError) do
      nominal_typed_binding_rebuild_tree(tree) do |node|
        if node.ref == condition.ref
          nominal_typed_binding_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("bound local value")
  end

  it "replays a bound receiver read inside a nominal annotation OpAssign" do
    source = "class NominalReceiverOpAssignmentProbe\n  @[Marker(ghost.depth += 1)]\nend\n"
    result = nominal_typed_binding_parse(source, "annotation-receiver-op-assignment-unbound-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    getter = tree.resolve(assignment.children.first)
    getter.kind.call?.should be_true
    getter.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver = tree.resolve(getter.children.first)
    receiver.kind.call?.should be_true
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    receiver.name.should eq("ghost")
    receiver.children.should be_empty

    error = expect_raises(ArgumentError) do
      nominal_typed_binding_rebuild_tree(tree) do |node|
        if node.ref == receiver.ref
          nominal_typed_binding_replace_node(node, AdamasV2::SyntaxNodeKind::Var, nil, nil)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("unbound local ghost")
  end
end
