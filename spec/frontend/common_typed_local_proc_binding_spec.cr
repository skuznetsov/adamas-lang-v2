require "../spec_helper"

private def proc_typed_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-local-proc-binding", "mem://typed-local-proc-binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_typed_binding_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def proc_typed_binding_declaration(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.typed_local_declaration? && node.children.first?.try { |ref| tree.resolve(ref).name == name }
  end.not_nil!
end

private def proc_typed_binding_reference(
  tree : AdamasV2::SyntaxTree,
  name : String,
  source_start : Int32,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind == kind && node.name == name && node.span.start_byte == source_start.to_i64
  end.not_nil!
end

private def proc_typed_binding_replace_node(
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

private def proc_typed_binding_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      node.span,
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
      node.header_span,
      node.multi_assignment_layout,
      node.external_parameter_name
    )
    yield rebuilt
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

describe "typed local binding replay in Proc bodies" do
  it "treats an argument-root declaration as unbound but binds its grouped child" do
    direct = "->(seed : Int32) { consume(direct_value : Int32 = 1); direct_value }"
    direct_result = proc_typed_binding_parse(direct, "direct-argument")
    direct_result.status.should eq(AdamasV2::ParseStatus::Complete), direct_result.issue.try(&.message)
    direct_tree = direct_result.tree.not_nil!
    direct_declaration = proc_typed_binding_declaration(direct_tree, "direct_value")
    direct_declaration.children.size.should eq(3)
    proc_typed_binding_text(direct_tree, direct_declaration).should eq("direct_value : Int32 = 1")
    direct_later_start = direct.rindex("direct_value").not_nil!
    proc_typed_binding_reference(
      direct_tree,
      "direct_value",
      direct_later_start,
      AdamasV2::SyntaxNodeKind::Call
    ).call_form.should eq(AdamasV2::CallForm::Implicit)

    grouped = "->(seed : Int32) { consume((grouped_value : Int32 = 1)); grouped_value }"
    grouped_result = proc_typed_binding_parse(grouped, "grouped-argument")
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    grouped_declaration = proc_typed_binding_declaration(grouped_tree, "grouped_value")
    grouped_declaration.children.size.should eq(3)
    grouped_later_start = grouped.rindex("grouped_value").not_nil!
    proc_typed_binding_reference(
      grouped_tree,
      "grouped_value",
      grouped_later_start,
      AdamasV2::SyntaxNodeKind::Var
    ).name.should eq("grouped_value")
  end

  it "keeps a no-initializer argument-root unbound but binds its grouped child" do
    direct = "->(seed : Int32) { consume(direct_empty : Int32); direct_empty }"
    direct_result = proc_typed_binding_parse(direct, "direct-empty-argument")
    direct_result.status.should eq(AdamasV2::ParseStatus::Complete), direct_result.issue.try(&.message)
    direct_tree = direct_result.tree.not_nil!
    direct_declaration = proc_typed_binding_declaration(direct_tree, "direct_empty")
    direct_declaration.children.size.should eq(2)
    direct_later_start = direct.rindex("direct_empty").not_nil!
    proc_typed_binding_reference(
      direct_tree,
      "direct_empty",
      direct_later_start,
      AdamasV2::SyntaxNodeKind::Call
    ).call_form.should eq(AdamasV2::CallForm::Implicit)

    grouped = "->(seed : Int32) { consume((grouped_empty : Int32)); grouped_empty }"
    grouped_result = proc_typed_binding_parse(grouped, "grouped-empty-argument")
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    grouped_declaration = proc_typed_binding_declaration(grouped_tree, "grouped_empty")
    grouped_declaration.children.size.should eq(2)
    grouped_later_start = grouped.rindex("grouped_empty").not_nil!
    grouped_later = proc_typed_binding_reference(
      grouped_tree,
      "grouped_empty",
      grouped_later_start,
      AdamasV2::SyntaxNodeKind::Var
    )
    grouped_later.name.should eq("grouped_empty")

    error = expect_raises(ArgumentError) do
      proc_typed_binding_rebuild_tree(grouped_tree, "typed-local-proc-empty-later-call") do |node|
        if node.ref.index == grouped_later.ref.index
          proc_typed_binding_replace_node(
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
    error.message.not_nil!.should contain("Proc body binding")
  end

  it "checks a fresh initializer before binding and keeps a previous binding visible" do
    fresh = "->(seed : Int32) { fresh_value : Int32 = fresh_value; fresh_value }"
    fresh_result = proc_typed_binding_parse(fresh, "fresh-initializer")
    fresh_result.status.should eq(AdamasV2::ParseStatus::Complete), fresh_result.issue.try(&.message)
    fresh_tree = fresh_result.tree.not_nil!
    fresh_declaration = proc_typed_binding_declaration(fresh_tree, "fresh_value")
    fresh_rhs_start = fresh.index("= fresh_value").not_nil! + "= ".bytesize
    proc_typed_binding_reference(
      fresh_tree,
      "fresh_value",
      fresh_rhs_start,
      AdamasV2::SyntaxNodeKind::Call
    ).call_form.should eq(AdamasV2::CallForm::Implicit)
    fresh_later_start = fresh.rindex("fresh_value").not_nil!
    proc_typed_binding_reference(
      fresh_tree,
      "fresh_value",
      fresh_later_start,
      AdamasV2::SyntaxNodeKind::Var
    ).name.should eq("fresh_value")
    fresh_declaration.children.size.should eq(3)

    previous = "->(existing_value : Int32) { existing_value : Int32 = existing_value; existing_value }"
    previous_result = proc_typed_binding_parse(previous, "previous-binding")
    previous_result.status.should eq(AdamasV2::ParseStatus::Complete), previous_result.issue.try(&.message)
    previous_tree = previous_result.tree.not_nil!
    declaration_start = previous.index("existing_value :").not_nil!
    rhs_start = previous.index("= existing_value", declaration_start).not_nil! + "= ".bytesize
    proc_typed_binding_reference(
      previous_tree,
      "existing_value",
      rhs_start,
      AdamasV2::SyntaxNodeKind::Var
    ).name.should eq("existing_value")
  end

  it "replays authenticated postfix controls body before condition in grouped arguments" do
    source = "->(seed : Int32) { consume((branch_value : Int32 = 1 if branch_value)); branch_value }"
    result = proc_typed_binding_parse(source, "postfix-grouped-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    declaration = proc_typed_binding_declaration(tree, "branch_value")
    declaration.children.size.should eq(3)
    declaration_start = source.index("branch_value :").not_nil!
    control = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == declaration_start.to_i64
    end.not_nil!
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.var?.should be_true
    condition.name.should eq("branch_value")

    later_start = source.rindex("branch_value").not_nil!
    proc_typed_binding_reference(
      tree,
      "branch_value",
      later_start,
      AdamasV2::SyntaxNodeKind::Var
    ).name.should eq("branch_value")
  end

  it "rejects forged initializer and later-reference classifications" do
    source = "->(seed : Int32) { fresh_value : Int32 = fresh_value; fresh_value }"
    parsed = proc_typed_binding_parse(source, "forged-binding-guards")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    rhs_start = source.index("= fresh_value").not_nil! + "= ".bytesize
    rhs_call = proc_typed_binding_reference(
      tree,
      "fresh_value",
      rhs_start,
      AdamasV2::SyntaxNodeKind::Call
    )
    error = expect_raises(ArgumentError) do
      proc_typed_binding_rebuild_tree(tree, "typed-local-proc-fresh-rhs-var") do |node|
        if node.ref.index == rhs_call.ref.index
          proc_typed_binding_replace_node(node, AdamasV2::SyntaxNodeKind::Var, nil, nil)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")

    later_start = source.rindex("fresh_value").not_nil!
    later_var = proc_typed_binding_reference(
      tree,
      "fresh_value",
      later_start,
      AdamasV2::SyntaxNodeKind::Var
    )
    error = expect_raises(ArgumentError) do
      proc_typed_binding_rebuild_tree(tree, "typed-local-proc-later-call") do |node|
        if node.ref.index == later_var.ref.index
          proc_typed_binding_replace_node(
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
    error.message.not_nil!.should contain("Proc body binding")
  end

  it "binds a no-initializer declaration after its type child" do
    source = "->(seed : Int32) { later_value : Int32; later_value }"
    result = proc_typed_binding_parse(source, "no-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = proc_typed_binding_declaration(tree, "later_value")
    declaration.children.size.should eq(2)
    later_start = source.rindex("later_value").not_nil!
    proc_typed_binding_reference(
      tree,
      "later_value",
      later_start,
      AdamasV2::SyntaxNodeKind::Var
    ).name.should eq("later_value")
  end

  it "keeps a typed declaration at a CallWithBlock argument root unbound" do
    source = "->(seed : Int32) { work(callback_value : Int32 = 1) { 0 }; callback_value }"
    result = proc_typed_binding_parse(source, "call-with-block-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = proc_typed_binding_declaration(tree, "callback_value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("callback_value").not_nil!
    proc_typed_binding_reference(
      tree,
      "callback_value",
      later_start,
      AdamasV2::SyntaxNodeKind::Call
    ).call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "treats only an IndexWrite index as an argument value root" do
    source = "->(seed : Int32) { obj[index_value : Int32 = 1] = 2; index_value }"
    result = proc_typed_binding_parse(source, "index-write-argument-root")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    write = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexWrite
    end.not_nil!
    write.children.size.should eq(3)
    tree.resolve(write.children[1]).kind.typed_local_declaration?.should be_true
    tree.resolve(write.children[2]).kind.number_literal?.should be_true

    later_start = source.rindex("index_value").not_nil!
    proc_typed_binding_reference(
      tree,
      "index_value",
      later_start,
      AdamasV2::SyntaxNodeKind::Call
    ).call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "binds a typed local in an IndexWrite value rather than suppressing it as an index argument" do
    source = "->(seed : Int32) { obj[0] = (assigned_value : Int32 = 1); assigned_value }"
    result = proc_typed_binding_parse(source, "index-write-assigned-value")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    write = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexWrite
    end.not_nil!
    write.children.size.should eq(3)
    tree.resolve(write.children[1]).kind.number_literal?.should be_true

    declaration = proc_typed_binding_declaration(tree, "assigned_value")
    declaration.children.size.should eq(3)
    proc_typed_binding_text(tree, declaration).should eq("assigned_value : Int32 = 1")
    later_start = source.rindex("assigned_value").not_nil!
    proc_typed_binding_reference(
      tree,
      "assigned_value",
      later_start,
      AdamasV2::SyntaxNodeKind::Var
    ).name.should eq("assigned_value")
  end
end
