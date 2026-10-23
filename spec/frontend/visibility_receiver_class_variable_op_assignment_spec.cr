require "../spec_helper"

private def visibility_receiver_classvar_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-receiver-classvar", "mem://visibility-receiver-classvar/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def visibility_receiver_classvar_source_text(
  tree : AdamasV2::SyntaxTree,
  span : AdamasV2::SourceSpan,
) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def visibility_receiver_classvar_assert_wrapped_owner!(
  tree : AdamasV2::SyntaxTree,
  method_name : String,
  visibility : AdamasV2::DeclarationVisibility,
  owner_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
  method.children.size.should eq(3)
  receiver = tree.resolve(method.children.first)
  receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  visibility_receiver_classvar_source_text(tree, receiver.span).should eq("self")
  tree.resolve(method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)

  wrapper = tree.nodes.find do |node|
    node.kind.visibility_modifier? && node.children == [method.ref]
  end.not_nil!
  wrapper.visibility.should eq(visibility)
  visibility_text = visibility.private? ? "private" : "protected"
  visibility_receiver_classvar_source_text(tree, wrapper.span).should start_with(visibility_text)

  nominal_body = tree.nodes.find do |node|
    node.kind.nominal_body? && node.children.includes?(wrapper.ref)
  end.not_nil!
  owner = tree.nodes.find { |node| node.children.includes?(nominal_body.ref) }.not_nil!
  owner.kind.should eq(owner_kind)
  owner.children.last.should eq(nominal_body.ref)
  wrapper
end

private def visibility_receiver_classvar_assert_opassign!(
  result : AdamasV2::ParseResult,
  source : String,
  target_name : String,
  parent_kind : AdamasV2::SyntaxNodeKind,
  call_block_count : Int32,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  writes = tree.nodes.select(&.kind.op_assign?)
  writes.size.should eq(1)
  write = writes.first
  write.name.should eq("+")
  write.children.size.should eq(2)
  target = tree.resolve(write.children.first)
  target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
  target.name.should eq(target_name)
  value = tree.resolve(write.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  value.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt64)
  visibility_receiver_classvar_source_text(tree, write.span).should eq("#{target_name} += 1_u64")
  visibility_receiver_classvar_source_text(tree, write.name_span.not_nil!).should eq("+=")

  parent = tree.nodes.find { |node| node.children.includes?(write.ref) }.not_nil!
  parent.kind.should eq(parent_kind)
  tree.nodes.count(&.kind.call_with_block?).should eq(call_block_count)
  write
end

private def visibility_receiver_classvar_assert_preserved_operator!(
  source : String,
  label : String,
  visibility : AdamasV2::DeclarationVisibility,
  owner_kind : AdamasV2::SyntaxNodeKind,
  operator : String,
  parent_kind : AdamasV2::SyntaxNodeKind,
  call_block_count : Int32,
) : Nil
  result = visibility_receiver_classvar_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  visibility_receiver_classvar_assert_wrapped_owner!(tree, "mutate", visibility, owner_kind)

  writes = tree.nodes.select(&.kind.op_assign?)
  writes.size.should eq(1)
  write = writes.first
  write.name.should eq(operator)
  write.children.size.should eq(2)
  target = tree.resolve(write.children.first)
  target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
  target.name.should eq("@@counter")
  value = tree.resolve(write.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  value.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
  visibility_receiver_classvar_source_text(tree, value.span).should eq("2")

  operator_text = "#{operator}="
  operator_span = write.name_span.not_nil!
  visibility_receiver_classvar_source_text(tree, operator_span).should eq(operator_text)
  expected_operator_start = source.index(operator_text).not_nil!.to_i64
  operator_span.start_byte.should eq(expected_operator_start)
  operator_span.end_byte.should eq(expected_operator_start + operator_text.bytesize)
  visibility_receiver_classvar_source_text(tree, write.span).should eq("@@counter #{operator_text} 2")

  parent = tree.nodes.find { |node| node.children.includes?(write.ref) }.not_nil!
  parent.kind.should eq(parent_kind)
  tree.nodes.count(&.kind.call_with_block?).should eq(call_block_count)
end

private def visibility_receiver_classvar_selected_rows : Array(Tuple(String, String, AdamasV2::DeclarationVisibility, AdamasV2::SyntaxNodeKind, String, AdamasV2::SyntaxNodeKind, Int32))
  [
    {
      "issue_nonce_exact_visible_receiver_call_block",
      "class ArenaId\n  private def self.issue_nonce : UInt64\n    @@mutex.synchronize do\n      raise OverflowError.new(\"arena identity space exhausted\") if @@next_nonce == UInt64::MAX\n\n      @@next_nonce += 1_u64\n    end\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "@@next_nonce",
      AdamasV2::SyntaxNodeKind::Block,
      1,
    },
    {
      "issue_nonce_minimal_visible_receiver_call_block",
      "class ArenaId\n  private def self.issue_nonce : UInt64\n    @@mutex.synchronize do\n      @@next_nonce += 1_u64\n    end\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "@@next_nonce",
      AdamasV2::SyntaxNodeKind::Block,
      1,
    },
    {
      "private_class_direct_method_classvar_opassign",
      "class Box\n  private def self.bump : UInt64\n    @@counter += 1_u64\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "@@counter",
      AdamasV2::SyntaxNodeKind::MethodBody,
      0,
    },
    {
      "private_class_direct_method_local_rhs_classvar_opassign",
      "class Box\n  private def self.bump : UInt64\n    value = @@counter += 1_u64\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "@@counter",
      AdamasV2::SyntaxNodeKind::Assign,
      0,
    },
    {
      "protected_module_call_block_classvar_opassign",
      "module Box\n  protected def self.bump : UInt64\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Protected,
      AdamasV2::SyntaxNodeKind::ModuleDef,
      "@@counter",
      AdamasV2::SyntaxNodeKind::Block,
      1,
    },
    {
      "private_class_call_block_local_rhs_classvar_opassign",
      "class Box\n  private def self.bump : UInt64\n    @@mutex.synchronize do\n      value = @@counter += 1_u64\n    end\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "@@counter",
      AdamasV2::SyntaxNodeKind::Assign,
      1,
    },
    {
      "protected_class_nested_call_blocks_classvar_opassign",
      "class Box\n  protected def self.bump : UInt64\n    @@outer.synchronize do\n      @@inner.synchronize do\n        @@counter += 1_u64\n      end\n    end\n  end\nend\n",
      AdamasV2::DeclarationVisibility::Protected,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "@@counter",
      AdamasV2::SyntaxNodeKind::Block,
      2,
    },
  ]
end

private def visibility_receiver_classvar_assert_selected_row!(id : String) : Nil
  row = visibility_receiver_classvar_selected_rows.find { |candidate| candidate[0] == id }.not_nil!
  source = row[1]
  result = visibility_receiver_classvar_parse(source, id)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{id}: #{result.issue.try(&.message)}"
  result.tree.should_not be_nil
  tree = result.tree.not_nil!
  visibility_receiver_classvar_assert_wrapped_owner!(
    tree,
    id.starts_with?("issue_nonce_") ? "issue_nonce" : "bump",
    row[2],
    row[3]
  )
  visibility_receiver_classvar_assert_opassign!(result, source, row[4], row[5], row[6])
end

describe "visibility-wrapped self ClassVariable OpAssign slice" do
  it "records parser shape, source spans, and owner path for Pin row issue_nonce_exact_visible_receiver_call_block" do
    visibility_receiver_classvar_assert_selected_row!("issue_nonce_exact_visible_receiver_call_block")
  end

  it "records parser shape, source spans, and owner path for Pin row issue_nonce_minimal_visible_receiver_call_block" do
    visibility_receiver_classvar_assert_selected_row!("issue_nonce_minimal_visible_receiver_call_block")
  end

  it "records parser shape, source spans, and owner path for Pin row private_class_direct_method_classvar_opassign" do
    visibility_receiver_classvar_assert_selected_row!("private_class_direct_method_classvar_opassign")
  end

  it "records parser shape, source spans, and owner path for Pin row private_class_direct_method_local_rhs_classvar_opassign" do
    visibility_receiver_classvar_assert_selected_row!("private_class_direct_method_local_rhs_classvar_opassign")
  end

  it "records parser shape, source spans, and owner path for Pin row protected_module_call_block_classvar_opassign" do
    visibility_receiver_classvar_assert_selected_row!("protected_module_call_block_classvar_opassign")
  end

  it "records parser shape, source spans, and owner path for Pin row private_class_call_block_local_rhs_classvar_opassign" do
    visibility_receiver_classvar_assert_selected_row!("private_class_call_block_local_rhs_classvar_opassign")
  end

  it "records parser shape, source spans, and owner path for Pin row protected_class_nested_call_blocks_classvar_opassign" do
    visibility_receiver_classvar_assert_selected_row!("protected_class_nested_call_blocks_classvar_opassign")
  end

  it "records parser shape and source spans for selected row direct_class_self_call_block_control" do
    source = "class Box\n  def self.bump : UInt64\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n"
    result = visibility_receiver_classvar_parse(source, "direct_class_self_call_block_control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "bump" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    tree.nodes.count(&.kind.visibility_modifier?).should eq(0)
    visibility_receiver_classvar_assert_opassign!(
      result,
      source,
      "@@counter",
      AdamasV2::SyntaxNodeKind::Block,
      1
    )
  end

  it "preserves -= payload and its exact source span in a wrapped direct method" do
    source = "class Box\n  private def self.mutate : Int32\n    @@counter -= 2\n  end\nend\n"
    visibility_receiver_classvar_assert_preserved_operator!(
      source,
      "wrapped-direct-minus-assign-preservation",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef,
      "-",
      AdamasV2::SyntaxNodeKind::MethodBody,
      0
    )
  end

  it "preserves *= payload and its exact source span in a wrapped receiver-call Block" do
    source = "module Box\n  protected def self.mutate : Int32\n    @@mutex.synchronize do\n      @@counter *= 2\n    end\n  end\nend\n"
    visibility_receiver_classvar_assert_preserved_operator!(
      source,
      "wrapped-block-star-assign-preservation",
      AdamasV2::DeclarationVisibility::Protected,
      AdamasV2::SyntaxNodeKind::ModuleDef,
      "*",
      AdamasV2::SyntaxNodeKind::Block,
      1
    )
  end

  it "does not let an admitted sibling method authorize a receiver-free private write" do
    source = "class Box\n  protected def self.good : UInt64\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\n\n  private def bump : UInt64\n    @@counter += 1_u64\n  end\nend\n"
    result = visibility_receiver_classvar_parse(source, "same-unit-receiver-free-sibling-leak")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    second_method_start = source.index("private def bump").not_nil!
    forbidden_operator_start = source.index("+=", second_method_start).not_nil!.to_i64
    issue.range.start_byte.should eq(forbidden_operator_start)
    issue.range.end_byte.should eq(forbidden_operator_start + 2)
  end

  it "publishes a nested IVar assignment through two admitted receiver blocks" do
    source = "class Box\n  private def self.bump : Int32\n    @@outer.synchronize do\n      @@inner.synchronize do\n        @count = 1\n      end\n    end\n  end\nend\n"
    result = visibility_receiver_classvar_parse(source, "wrapped-nested-ivar-write")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    visibility_receiver_classvar_assert_wrapped_owner!(tree, "bump", AdamasV2::DeclarationVisibility::Private, AdamasV2::SyntaxNodeKind::ClassDef)

    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(2)
    outer_wrapper = wrappers.find do |wrapper|
      outer_call = tree.resolve(wrapper.children.first)
      outer_call.name == "synchronize" && tree.resolve(outer_call.children.first).name == "@@outer"
    end.not_nil!
    inner_wrapper = wrappers.find do |wrapper|
      inner_call = tree.resolve(wrapper.children.first)
      inner_call.name == "synchronize" && tree.resolve(inner_call.children.first).name == "@@inner"
    end.not_nil!

    outer_call = tree.resolve(outer_wrapper.children.first)
    outer_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    outer_block = tree.resolve(outer_wrapper.children.last)
    outer_block.children.should eq([inner_wrapper.ref])
    inner_call = tree.resolve(inner_wrapper.children.first)
    inner_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    inner_block = tree.resolve(inner_wrapper.children.last)
    assignment = tree.resolve(inner_block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@count")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    visibility_receiver_classvar_source_text(tree, assignment.span).should eq("@count = 1")
    visibility_receiver_classvar_source_text(tree, inner_wrapper.span).should eq("@@inner.synchronize do\n        @count = 1\n      end")
    visibility_receiver_classvar_source_text(tree, outer_wrapper.span).should eq("@@outer.synchronize do\n      @@inner.synchronize do\n        @count = 1\n      end\n    end")
  end

  it "admits ordinary body self in a private receiver-free method" do
    source = "class Probe\n  private def issue : Int32\n    self\n  end\nend\n"
    result = visibility_receiver_classvar_parse(source, "ordinary-private-body-self")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "issue" }.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    self_value = tree.resolve(body.children.first)
    self_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    self_value.name.should eq("self")
    visibility_receiver_classvar_source_text(tree, self_value.span).should eq("self")
  end

  it "keeps a class method receiver separate from body self" do
    source = "class Probe\n  private def self.issue : Probe\n    self\n  end\nend\n"
    result = visibility_receiver_classvar_parse(source, "private-class-method-body-self")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    visibility_receiver_classvar_assert_wrapped_owner!(
      tree,
      "issue",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef
    )

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "issue" }.not_nil!
    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    visibility_receiver_classvar_source_text(tree, receiver.span).should eq("self")
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    self_value = tree.resolve(body.children.first)
    self_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    self_value.name.should eq("self")
    visibility_receiver_classvar_source_text(tree, self_value.span).should eq("self")
  end

  it "keeps receiver-free visibility, argument, control, postfix, and nested RHS writes tree-free" do
    negatives = {
      {"ordinary-private-direct", "class Box\n  private def bump : UInt64\n    @@counter += 1_u64\n  end\nend\n"},
      {"ordinary-private-block", "class Box\n  private def bump : UInt64\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n"},
      {"wrapped-write-in-argument", "class Box\n  private def self.bump : UInt64\n    consume(@@counter += 1_u64)\n  end\nend\n"},
      {"wrapped-write-in-control-body", "class Box\n  private def self.bump : UInt64\n    if true\n      @@counter += 1_u64\n    end\n  end\nend\n"},
      {"wrapped-call-block-in-control-body", "class Box\n  private def self.bump : UInt64\n    if true\n      @@mutex.synchronize do\n        @@counter += 1_u64\n      end\n    end\n  end\nend\n"},
      {"wrapped-postfix-write", "class Box\n  private def self.bump : UInt64\n    @@counter += 1_u64 if true\n  end\nend\n"},
      {"wrapped-postfix-call-block", "class Box\n  private def self.bump : UInt64\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end if true\n  end\nend\n"},
      {"wrapped-second-local-rhs-layer", "class Box\n  private def self.bump : UInt64\n    @@mutex.synchronize do\n      outer = inner = @@counter += 1_u64\n    end\n  end\nend\n"},
      {"wrapped-nonself-receiver", "class Box\n  private def Box.bump : UInt64\n    @@counter += 1_u64\n  end\nend\n"},
      {"top-level-visibility-receiver", "private def self.bump : UInt64\n  @@counter += 1_u64\nend\n"},
      {"wrapped-parenthesized-write", "class Box\n  private def self.bump : UInt64\n    (@@counter += 1_u64)\n  end\nend\n"},
    }

    negatives.each do |(label, source)|
      result = visibility_receiver_classvar_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end
  end
end
