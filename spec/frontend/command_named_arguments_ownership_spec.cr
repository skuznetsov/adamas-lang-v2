require "../spec_helper"

private def command_named_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("command-named-ownership-spec", "mem://command-named-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def command_named_ownership_clone(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def command_named_ownership_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.name == name && node.call_form == AdamasV2::CallForm::ImplicitArguments }.not_nil!
end

private def command_named_ownership_child(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  name : String,
) : AdamasV2::SyntaxNode
  call.children.map { |ref| tree.resolve(ref) }
    .find { |node| node.kind.to_s == "NamedArgument" && node.name == name }.not_nil!
end

private def command_named_ownership_rejects(tree : AdamasV2::SyntaxTree, nodes : Array(AdamasV2::SyntaxNode)) : String
  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
  error.message.not_nil!
end

describe "command-call named argument ownership" do
  it "authenticates the nearest command owner and source-authentic rebase" do
    source = <<-CRYSTAL
      class CommandNamedOwnershipProbe
        def run(data)
          outer prefix: inner data, pad: true
          receiver.encode data, mode: true
        end
      end
      CRYSTAL
    parsed = command_named_ownership_parse(source, "nearest-owner")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = command_named_ownership_call(tree, "outer")
    inner = command_named_ownership_call(tree, "inner")
    pad = command_named_ownership_child(tree, inner, "pad")
    prefix = command_named_ownership_child(tree, outer, "prefix")
    prefix.children.first.should eq(inner.ref)
    inner.children.should contain(pad.ref)
    tree.named_call_argument_member?(pad.ref).should be_true

    receiver = tree.nodes.find do |node|
      node.kind.call? && node.name == "encode" && node.call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    mode = command_named_ownership_child(tree, receiver, "mode")
    receiver.children.should contain(mode.ref)
    tree.named_call_argument_member?(mode.ref).should be_true

    unchanged = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    unchanged.named_call_argument_member?(pad.ref).should be_true
    unchanged.named_call_argument_member?(mode.ref).should be_true
  end

  it "rejects moving a source-authentic inner comma suffix to its enclosing call" do
    source = <<-CRYSTAL
      class CommandNamedOwnerTransplantProbe
        def run(data)
          outer prefix: inner data, pad: true
        end
      end
      CRYSTAL
    parsed = command_named_ownership_parse(source, "nearest-owner-transplant")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = command_named_ownership_call(tree, "outer")
    inner = command_named_ownership_call(tree, "inner")
    pad = command_named_ownership_child(tree, inner, "pad")
    prefix = command_named_ownership_child(tree, outer, "prefix")
    inner_data = tree.resolve(inner.children.first)
    inner.span.end_byte.should eq(pad.span.end_byte)
    prefix.span.end_byte.should eq(pad.span.end_byte)
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)

    # Make the attempted reparent locally plausible: the inner call and its
    # named value end at `data`, the enclosing named value also ends there, and
    # the intact `pad:` node follows it as the outer call's next argument. The
    # source-derived command comma ownership must still reject this tree.
    moved_inner = command_named_ownership_clone(
      inner,
      span: AdamasV2::SourceSpan.new(tree.revision, inner.span.start_byte, inner_data.span.end_byte),
      children: inner.children.reject { |ref| ref == pad.ref }
    )
    moved_prefix = command_named_ownership_clone(
      prefix,
      span: AdamasV2::SourceSpan.new(tree.revision, prefix.span.start_byte, inner_data.span.end_byte)
    )
    moved_outer = command_named_ownership_clone(outer, children: outer.children + [pad.ref])
    forged_nodes = tree.nodes.map do |node|
      if node.ref == inner.ref
        moved_inner
      elsif node.ref == prefix.ref
        moved_prefix
      elsif node.ref == outer.ref
        moved_outer
      else
        node
      end
    end
    error = command_named_ownership_rejects(tree, forged_nodes)
    error.should eq("NamedArgument must match one source-authenticated method-call argument")
  end

  it "ignores named-looking string and comment text while authenticating the real key" do
    source = <<-CRYSTAL
      class CommandNamedDecoyProbe
        def run
          label = "pad: false"
          # encode mode: false
          encode pad: true
        end
      end
      CRYSTAL
    parsed = command_named_ownership_parse(source, "literal-decoys")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    named = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
    named.size.should eq(1)
    named.first.name.should eq("pad")
    call = command_named_ownership_call(tree, "encode")
    call.children.should contain(named.first.ref)
    tree.named_call_argument_member?(named.first.ref).should be_true
  end
end
