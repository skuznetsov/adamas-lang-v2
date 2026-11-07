require "../spec_helper"

private def generic_annotation_owner_guard_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-annotation-owner-guard", "mem://generic-annotation-owner-guard/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_annotation_owner_guard_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  shift : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte + shift, span.end_byte + shift)
end

private def generic_annotation_owner_guard_copy_subtree(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  shift : Int64,
  output : Array(AdamasV2::SyntaxNode),
) : AdamasV2::NodeRef
  original = tree.nodes
  reachable = Array(Bool).new(original.size, false)
  pending = [root.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if reachable[index]

    reachable[index] = true
    original[index].children.each { |child| pending << child.index.to_i32 }
  end

  remapped = Hash(Int32, AdamasV2::NodeRef).new
  original.each_with_index do |node, index|
    next unless reachable[index]

    ref = AdamasV2::NodeRef.new(arena, output.size.to_i64)
    children = node.children.map { |child| remapped[child.index.to_i32] }
    output << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      generic_annotation_owner_guard_shift_span(node.span, revision, shift),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| generic_annotation_owner_guard_shift_span(span, revision, shift) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| generic_annotation_owner_guard_shift_span(span, revision, shift) },
      node.integer_literal
    )
    remapped[index.to_i32] = ref
  end
  remapped[root.index.to_i32]
end

private def generic_annotation_owner_guard_append(
  nodes : Array(AdamasV2::SyntaxNode),
  arena : AdamasV2::ArenaId,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
  name : String? = nil,
  call_form : AdamasV2::CallForm? = nil,
  name_span : AdamasV2::SourceSpan? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::NodeRef
  ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    kind,
    span,
    name,
    nil,
    children,
    call_form,
    name_span,
    false,
    false,
    false,
    nil,
    end_span
  )
  ref
end

private def generic_annotation_owner_guard_getter_subtree(source : String) : {AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  result = generic_annotation_owner_guard_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
  {tree, getter}
end

private def generic_annotation_owner_guard_getter_in_method_body(source : String) : AdamasV2::SyntaxTree
  tree, getter = generic_annotation_owner_guard_getter_subtree(source)
  getter_text = String.new(tree.revision.bytes[getter.span.start_byte.to_i...getter.span.end_byte.to_i])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-annotation-owner-guard-method-body", "mem://generic-annotation-owner-guard/method-body", "root"),
    getter_text.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "method-body-owner-attack")
  nodes = [] of AdamasV2::SyntaxNode
  getter_ref = generic_annotation_owner_guard_copy_subtree(
    tree, getter.ref, revision, arena, 0_i64 - getter.span.start_byte, nodes
  )
  body_span = AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size)
  body_ref = generic_annotation_owner_guard_append(
    nodes, arena, AdamasV2::SyntaxNodeKind::MethodBody, body_span, [getter_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, body_ref, nodes)
end

private def generic_annotation_owner_guard_field_in_method_body(source : String) : AdamasV2::SyntaxTree
  result = generic_annotation_owner_guard_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  declaration = tree.nodes.find do |node|
    node.kind.type_declaration? && tree.resolve(node.children.first).kind.instance_variable?
  end.not_nil!
  declaration_text = String.new(tree.revision.bytes[declaration.span.start_byte.to_i...declaration.span.end_byte.to_i])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-annotation-owner-guard-field", "mem://generic-annotation-owner-guard/field-method-body", "root"),
    declaration_text.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "field-method-body-owner-attack")
  nodes = [] of AdamasV2::SyntaxNode
  declaration_ref = generic_annotation_owner_guard_copy_subtree(
    tree, declaration.ref, revision, arena, 0_i64 - declaration.span.start_byte, nodes
  )
  body_span = AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size)
  body_ref = generic_annotation_owner_guard_append(
    nodes, arena, AdamasV2::SyntaxNodeKind::MethodBody, body_span, [declaration_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, body_ref, nodes)
end

private def generic_annotation_owner_guard_getter_in_block(source : String) : AdamasV2::SyntaxTree
  tree, getter = generic_annotation_owner_guard_getter_subtree(source)
  getter_text = String.new(tree.revision.bytes[getter.span.start_byte.to_i...getter.span.end_byte.to_i])
  prefix = "runner.foo do\n  "
  block_source = "#{prefix}#{getter_text}\nend"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-annotation-owner-guard-block", "mem://generic-annotation-owner-guard/block", "root"),
    block_source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "block-owner-attack")
  nodes = [] of AdamasV2::SyntaxNode
  getter_ref = generic_annotation_owner_guard_copy_subtree(
    tree, getter.ref, revision, arena, prefix.bytesize.to_i64 - getter.span.start_byte, nodes
  )

  receiver_span = AdamasV2::SourceSpan.new(revision, 0_i64, 6_i64)
  receiver_ref = generic_annotation_owner_guard_append(
    nodes, arena, AdamasV2::SyntaxNodeKind::Var, receiver_span, name: "runner"
  )
  receiver_name_span = AdamasV2::SourceSpan.new(revision, 7_i64, 10_i64)
  receiver_call_span = AdamasV2::SourceSpan.new(revision, 0_i64, 10_i64)
  receiver_call_ref = generic_annotation_owner_guard_append(
    nodes,
    arena,
    AdamasV2::SyntaxNodeKind::Call,
    receiver_call_span,
    [receiver_ref],
    "foo",
    AdamasV2::CallForm::Receiver,
    receiver_name_span
  )

  block_start = "runner.foo ".bytesize.to_i64
  end_start = revision.byte_size - "end".bytesize
  block_span = AdamasV2::SourceSpan.new(revision, block_start, revision.byte_size)
  block_end = AdamasV2::SourceSpan.new(revision, end_start, revision.byte_size)
  block_ref = generic_annotation_owner_guard_append(
    nodes, arena, AdamasV2::SyntaxNodeKind::Block, block_span, [getter_ref], end_span: block_end
  )
  root_span = AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size)
  root = generic_annotation_owner_guard_append(
    nodes, arena, AdamasV2::SyntaxNodeKind::CallWithBlock, root_span, [receiver_call_ref, block_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def generic_annotation_owner_guard_invalid_getter_call(
  form : AdamasV2::CallForm,
  call_name : String,
  prefix : String,
  suffix : String,
  receiver : Bool = false,
) : AdamasV2::SyntaxTree
  source = "class Box\n  getter items : Array(NodeRef)\nend\n"
  tree, getter = generic_annotation_owner_guard_getter_subtree(source)
  declaration = tree.resolve(getter.children.first)
  declaration_text = String.new(tree.revision.bytes[declaration.span.start_byte.to_i...declaration.span.end_byte.to_i])
  forged_source = "#{prefix}#{declaration_text}#{suffix}"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-annotation-owner-guard-call", "mem://generic-annotation-owner-guard/#{call_name}", "root"),
    forged_source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "#{call_name}-owner-attack")
  nodes = [] of AdamasV2::SyntaxNode
  declaration_start = forged_source.index(declaration_text).not_nil!.to_i64
  declaration_ref = generic_annotation_owner_guard_copy_subtree(
    tree,
    declaration.ref,
    revision,
    arena,
    declaration_start - declaration.span.start_byte,
    nodes
  )

  children = [] of AdamasV2::NodeRef
  name_start = 0_i64
  if receiver
    receiver_span = AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64)
    receiver_ref = generic_annotation_owner_guard_append(
      nodes, arena, AdamasV2::SyntaxNodeKind::Var, receiver_span, name: "box"
    )
    children << receiver_ref
    name_start = 4_i64
  end
  children << declaration_ref
  name_end = name_start + call_name.bytesize.to_i64
  name_span = AdamasV2::SourceSpan.new(revision, name_start, name_end)
  call_span = AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size)
  call_ref = generic_annotation_owner_guard_append(
    nodes,
    arena,
    AdamasV2::SyntaxNodeKind::Call,
    call_span,
    children,
    call_name,
    form,
    name_span
  )
  AdamasV2::SyntaxTree.new(revision, arena, call_ref, nodes)
end

describe "generic annotation owner guards" do
  it "rejects an exact generic getter transplanted beneath MethodBody for the ownership reason" do
    error = expect_raises(ArgumentError) do
      generic_annotation_owner_guard_getter_in_method_body("class Box\n  getter items : Array(NodeRef)\nend\n")
    end
    error.message.not_nil!.should eq("typed nominal declaration must be a direct NominalBody member")
  end

  it "rejects direct and Nilable generic fields transplanted beneath MethodBody" do
    [
      "class Box\n  @items : Array(NodeRef)\nend\n",
      "class Box\n  @items : Array(NodeRef)?\nend\n",
    ].each do |source|
      error = expect_raises(ArgumentError) do
        generic_annotation_owner_guard_field_in_method_body(source)
      end
      error.message.not_nil!.should eq("typed nominal declaration must be a direct NominalBody member")
    end
  end

  it "rejects a generic getter inside a source-valid CallWithBlock Block for the ownership reason" do
    error = expect_raises(ArgumentError) do
      generic_annotation_owner_guard_getter_in_block("class Box\n  getter items : Array(NodeRef)\nend\n")
    end
    error.message.not_nil!.should eq("typed nominal declaration must be a direct NominalBody member")
  end

  it "walks through NilableType before rejecting a getter transplanted beneath MethodBody" do
    error = expect_raises(ArgumentError) do
      generic_annotation_owner_guard_getter_in_method_body("class Box\n  getter items : Array(NodeRef)?\nend\n")
    end
    error.message.not_nil!.should eq("typed nominal declaration must be a direct NominalBody member")
  end

  it "rejects a setter-like implicit Call at the typed getter owner boundary" do
    error = expect_raises(ArgumentError) do
      generic_annotation_owner_guard_invalid_getter_call(
        AdamasV2::CallForm::ImplicitArguments,
        "setter",
        "setter ",
        "",
        false
      )
    end
    error.message.not_nil!.should eq("typed getter declaration requires one source-owned getter Call")
  end

  it "rejects a direct parenthesized getter Call as a generic owner" do
    error = expect_raises(ArgumentError) do
      generic_annotation_owner_guard_invalid_getter_call(
        AdamasV2::CallForm::ParenthesizedDirect,
        "getter",
        "getter(",
        ")",
        false
      )
    end
    error.message.not_nil!.should eq("typed getter declaration requires one source-owned getter Call")
  end

  it "rejects a receiver parenthesized getter Call as a generic owner" do
    error = expect_raises(ArgumentError) do
      generic_annotation_owner_guard_invalid_getter_call(
        AdamasV2::CallForm::ReceiverParenthesized,
        "getter",
        "box.getter(",
        ")",
        true
      )
    end
    error.message.not_nil!.should eq("typed getter declaration requires one source-owned getter Call")
  end

  it "rejects a getter target name that does not own the TypeDeclaration source span" do
    source = "class Box\n  getter items : Array(NodeRef)\nend\n"
    result = generic_annotation_owner_guard_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    target = tree.nodes.find { |node| node.kind.var? && node.name == "items" }.not_nil!
    forged_target = AdamasV2::SyntaxNode.new(
      target.ref,
      target.kind,
      target.span,
      "different_name",
      target.value,
      target.children,
      target.call_form,
      target.name_span,
      target.path_is_absolute,
      target.is_struct,
      target.is_abstract,
      target.visibility,
      target.end_span,
      target.integer_literal
    )
    forged_nodes = tree.nodes.map { |node| node.ref == target.ref ? forged_target : node }
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
    error.message.not_nil!.should eq("Var nodes require a nonempty source-matching name and no children/value")
  end

  it "admits a visibility-wrapped typed getter but keeps member field annotations closed" do
    getter_source = "class Box\n  private getter items : Array(NodeRef)\nend\n"
    getter_result = generic_annotation_owner_guard_parse(getter_source)
    getter_result.status.should eq(AdamasV2::ParseStatus::Complete), getter_result.issue.try(&.message)
    getter_tree = getter_result.tree.not_nil!
    wrapper = getter_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    wrapper.children.size.should eq(1)
    getter = getter_tree.resolve(wrapper.children.first)
    getter.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    getter.name.should eq("getter")
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    declaration = getter_tree.resolve(getter.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    declaration.children.size.should eq(2)
    getter_tree.resolve(declaration.children.first).name.should eq("items")
    getter_tree.resolve(declaration.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)

    field_result = generic_annotation_owner_guard_parse("class Box\n  private @items : Array(NodeRef)\nend\n")
    field_result.status.should eq(AdamasV2::ParseStatus::Unsupported), field_result.issue.try(&.message)
    field_result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    field_result.tree.should be_nil

    enclosed = generic_annotation_owner_guard_parse("private class Box\n  @items : Array(NodeRef)\nend\n")
    enclosed.status.should eq(AdamasV2::ParseStatus::Complete), enclosed.issue.try(&.message)
    wrapper = enclosed.tree.not_nil!.resolve(enclosed.tree.not_nil!.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    wrapper.children.size.should eq(1)
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
  end
end
