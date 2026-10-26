require "../spec_helper"

private def common_call_block_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-expression", "mem://common-call-block-expression/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_call_block_expression_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = common_call_block_expression_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result
end

private def common_call_block_expression_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_call_block_expression_wrapper!(
  tree : AdamasV2::SyntaxTree,
  call_name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call_with_block? && node.children.size == 2 &&
      tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == call_name
  end.not_nil!
end

private def common_call_block_expression_postfix_condition!(
  tree : AdamasV2::SyntaxTree,
  control_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  control = tree.nodes.find { |node| node.kind == control_kind }.not_nil!
  condition = tree.resolve(control.children.first)
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
  condition
end

private def common_call_block_expression_assert_parenthesized_inner_do!(
  source : String,
  label : String,
  named : Bool,
) : Nil
  result = common_call_block_expression_complete!(source, label)
  tree = result.tree.not_nil!
  owner = tree.resolve(result.root.not_nil!)
  owner.kind.call?.should be_true, label
  owner.name.should eq("consume"), label
  owner.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect), label
  owner.children.size.should eq(1), label
  common_call_block_expression_text(result, owner.span).should eq(source.rstrip), label

  argument = tree.resolve(owner.children.first)
  if named
    argument.kind.named_argument?.should be_true, label
    argument.name.should eq("items"), label
    argument.children.size.should eq(1), label
    argument = tree.resolve(argument.children.first)
  end
  argument.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock), label
  argument.children.size.should eq(2), label
  inner_call = tree.resolve(argument.children.first)
  inner_call.kind.call?.should be_true, label
  inner_call.name.should eq("all?"), label
  common_call_block_expression_text(result, argument.span).should eq("values.all? do |item|\n item\nend"), label
end

private def common_call_block_expression_clone(
  donor : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
  remapped : Hash(Int32, AdamasV2::NodeRef),
  ref : AdamasV2::NodeRef,
) : AdamasV2::NodeRef
  old_index = ref.index.to_i32
  return remapped[old_index] if remapped.has_key?(old_index)

  original = donor.resolve(ref)
  children = original.children.map do |child|
    common_call_block_expression_clone(donor, revision, arena, nodes, remapped, child)
  end
  copy_span = ->(span : AdamasV2::SourceSpan?) do
    span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
  end
  block_parameters = original.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(parameter.name, copy_span.call(parameter.name_span).not_nil!)
  end
  new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    new_ref,
    original.kind,
    AdamasV2::SourceSpan.new(revision, original.span.start_byte, original.span.end_byte),
    original.name,
    original.value,
    children,
    original.call_form,
    copy_span.call(original.name_span),
    original.path_is_absolute,
    original.is_struct,
    original.is_abstract,
    original.visibility,
    copy_span.call(original.end_span),
    original.integer_literal,
    block_parameters,
    copy_span.call(original.header_span)
  )
  remapped[old_index] = new_ref
end

describe "common CallWithBlock expression placement" do
  it "keeps do and brace blocks on the logical RHS call" do
    [
      {"logical-do", "flag && values.all? do |item|\n  item\nend\n", "do |item|\n  item\nend"},
      {"logical-brace", "flag && values.all? { |item| item }\n", "{ |item| item }"},
    ].each do |label, source, block_text|
      result = common_call_block_expression_complete!(source, label)
      tree = result.tree.not_nil!
      logical = tree.resolve(result.root.not_nil!)
      logical.kind.should eq(AdamasV2::SyntaxNodeKind::And), label
      logical.children.size.should eq(2), label
      tree.resolve(logical.children.first).name.should eq("flag"), label

      wrapper = tree.resolve(logical.children.last)
      wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock), label
      wrapper.children.size.should eq(2), label
      call = tree.resolve(wrapper.children.first)
      block = tree.resolve(wrapper.children.last)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
      call.name.should eq("all?"), label
      call.call_form.should eq(AdamasV2::CallForm::Receiver), label
      call.children.size.should eq(1), label
      tree.resolve(call.children.first).name.should eq("values"), label
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block), label
      block.block_parameters.map(&.name).should eq(["item"]), label
      block.children.size.should eq(1), label
      tree.resolve(block.children.first).kind.var?.should be_true, label
      tree.resolve(block.children.first).name.should eq("item"), label
      common_call_block_expression_text(result, block.span).should eq(block_text), label
    end
  end

  it "keeps a brace call-block on the logical OR RHS" do
    source = "false || values.all? { |item| item }\n"
    result = common_call_block_expression_complete!(source, "logical-or-call-block-rhs")
    tree = result.tree.not_nil!
    logical = tree.resolve(result.root.not_nil!)
    logical.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    logical.children.size.should eq(2)
    left = tree.resolve(logical.children.first)
    left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    left.value.should eq("false")
    wrapper = tree.resolve(logical.children.last)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children.first).name.should eq("all?")
    common_call_block_expression_text(result, wrapper.span).should eq("values.all? { |item| item }")
  end

  it "attaches command do to the outer call while brace attaches to the RHS call" do
    do_source = "consume flag && values.all? do |item|\n  item\nend\n"
    do_result = common_call_block_expression_complete!(do_source, "command-do-outer-owner")
    do_tree = do_result.tree.not_nil!
    do_wrapper = common_call_block_expression_wrapper!(do_tree, "consume")
    do_owner = do_tree.resolve(do_wrapper.children.first)
    do_owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    do_owner.children.size.should eq(1)
    do_argument = do_tree.resolve(do_owner.children.first)
    do_argument.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    do_argument.children.size.should eq(2)
    do_tree.resolve(do_argument.children.last).kind.call?.should be_true
    do_tree.resolve(do_argument.children.last).kind.call_with_block?.should be_false
    common_call_block_expression_text(do_result, do_wrapper.span).should eq(do_source.rstrip)

    brace_source = "consume flag && values.all? { |item| item }\n"
    brace_result = common_call_block_expression_complete!(brace_source, "command-brace-rhs-owner")
    brace_tree = brace_result.tree.not_nil!
    brace_owner = brace_tree.resolve(brace_result.root.not_nil!)
    brace_owner.kind.call?.should be_true
    brace_owner.name.should eq("consume")
    brace_owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    brace_owner.children.size.should eq(1)
    brace_argument = brace_tree.resolve(brace_owner.children.first)
    brace_argument.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    brace_argument.children.size.should eq(2)
    brace_rhs = brace_tree.resolve(brace_argument.children.last)
    brace_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_tree.resolve(brace_rhs.children.first).name.should eq("all?")
    common_call_block_expression_text(brace_result, brace_rhs.span).should eq("values.all? { |item| item }")
  end

  it "admits call-block expressions in a named value and a conditional condition" do
    named_source = "consume(items: values.all? { |item| item })\n"
    named_result = common_call_block_expression_complete!(named_source, "named-value")
    named_tree = named_result.tree.not_nil!
    named_root = named_tree.resolve(named_result.root.not_nil!)
    named_root.kind.call?.should be_true
    named_root.name.should eq("consume")
    named_root.children.size.should eq(1)
    named = named_tree.resolve(named_root.children.first)
    named.kind.named_argument?.should be_true
    named.name.should eq("items")
    named.children.size.should eq(1)
    named_value = named_tree.resolve(named.children.first)
    named_value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    named_tree.resolve(named_value.children.first).name.should eq("all?")

    conditional_source = "if values.all? { |item| item }\n  true\nelse\n  false\nend\n"
    conditional_result = common_call_block_expression_complete!(conditional_source, "conditional-condition")
    conditional_tree = conditional_result.tree.not_nil!
    conditional = conditional_tree.resolve(conditional_result.root.not_nil!)
    conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    conditional.children.size.should eq(3)
    condition = conditional_tree.resolve(conditional.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    conditional_tree.resolve(condition.children.first).name.should eq("all?")
    block = conditional_tree.resolve(condition.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    conditional_tree.resolve(block.children.first).name.should eq("item")
  end

  it "admits brace call-blocks in postfix if and unless conditions" do
    source = "class Probe\n  def self.run(scopes, token)\n    touch if scopes.any? { |scope| scope == token }\n  end\nend\n"
    result = common_call_block_expression_complete!(source, "postfix-if-brace-call-block")
    tree = result.tree.not_nil!
    wrapper = common_call_block_expression_postfix_condition!(tree, AdamasV2::SyntaxNodeKind::If)
    call = tree.resolve(wrapper.children.first)
    call.name.should eq("any?")
    tree.resolve(call.children.first).name.should eq("scopes")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["scope"])
    block.block_parameters.first.name_span.validate_for!(result.revision)
    common_call_block_expression_text(result, block.block_parameters.first.name_span).should eq("scope")
    equality = tree.resolve(block.children.first)
    tree.resolve(equality.children.last).kind.var?.should be_true
    tree.resolve(equality.children.last).name.should eq("token")
  end

  it "admits brace call-blocks in postfix-unless conditions" do
    source = "class Probe\n  def self.run(scopes, token)\n    touch unless scopes.any? { |scope| scope == token }\n  end\nend\n"
    result = common_call_block_expression_complete!(source, "postfix-unless-brace-call-block")
    tree = result.tree.not_nil!
    wrapper = common_call_block_expression_postfix_condition!(tree, AdamasV2::SyntaxNodeKind::Unless)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["scope"])
    equality = tree.resolve(block.children.first)
    tree.resolve(equality.children.last).kind.var?.should be_true
    tree.resolve(equality.children.last).name.should eq("token")
  end

  it "keeps logical and grouped call-block conditions under postfix controls" do
    sources = {
      {"if", "ready? && values.any? { |item| item }", AdamasV2::SyntaxNodeKind::And},
      {"unless", "(ready? || values.any? { |item| item })", AdamasV2::SyntaxNodeKind::ExpressionsParen},
    }
    sources.each do |keyword, expression, expected_kind|
      source = "class Probe\n  def self.run(values)\n    touch #{keyword} #{expression}\n  end\nend\n"
      result = common_call_block_expression_complete!(source, "postfix-condition-composition-#{keyword}")
      tree = result.tree.not_nil!
      control_kind = keyword == "if" ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
      control = tree.nodes.find { |node| node.kind == control_kind }.not_nil!
      condition = tree.resolve(control.children.first)
      condition.kind.should eq(expected_kind)
      if condition.kind == AdamasV2::SyntaxNodeKind::ExpressionsParen
        group = condition
        disjunction = tree.resolve(group.children.first)
        disjunction.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
        condition = tree.resolve(disjunction.children.last)
      else
        condition = tree.resolve(condition.children.last)
      end
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      call = tree.resolve(condition.children.first)
      call.name.should eq("any?")
      block = tree.resolve(condition.children.last)
      block.block_parameters.map(&.name).should eq(["item"])
      tree.resolve(block.children.first).name.should eq("item")
    end
  end

  it "keeps postfix brace conditions inside ordinary brace and do callback bodies" do
    sources = {
      {"brace", "items.each { |item| touch item if values.any? { |value| value == item } }\n", "}"},
      {"do", "items.each do |item|\n  touch item unless values.any? { |value| value == item }\nend\n", "end"},
    }
    sources.each do |label, callback, outer_end|
      source = "class Probe\n  def self.run(items, values)\n    #{callback}  end\nend\n"
      result = common_call_block_expression_complete!(source, "postfix-condition-in-#{label}-callback")
      tree = result.tree.not_nil!
      outer = common_call_block_expression_wrapper!(tree, "each")
      block = tree.resolve(outer.children.last)
      block.block_parameters.map(&.name).should eq(["item"])
      control = tree.resolve(block.children.first)
      expected_control = label == "brace" ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
      control.kind.should eq(expected_control)
      condition = tree.resolve(control.children.first)
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      inner_block = tree.resolve(condition.children.last)
      inner_block.block_parameters.map(&.name).should eq(["value"])
      equality = tree.resolve(inner_block.children.first)
      tree.resolve(equality.children.last).kind.var?.should be_true
      tree.resolve(equality.children.last).name.should eq("item")
      common_call_block_expression_text(result, block.end_span.not_nil!).should eq(outer_end)
    end
  end

  it "keeps postfix controls nested in callback bodies and preserves block-local reads" do
    nested = <<-CRYSTAL
      class Probe
        def self.run(items, scopes)
          items.each { |item| item.children.each { |child| consume child if scopes.any? { |scope| scope == child } } }
        end
      end
      CRYSTAL
    result = common_call_block_expression_complete!(nested, "postfix-condition-nested-callback")
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    condition_block = tree.resolve(condition.children.last)
    condition_block.block_parameters.map(&.name).should eq(["scope"])
    equality = tree.resolve(condition_block.children.first)
    tree.resolve(equality.children.last).kind.var?.should be_true
    tree.resolve(equality.children.last).name.should eq("child")

    multi = <<-CRYSTAL
      class Probe
        def self.run(scopes)
          touch if scopes.any? { |scope|
            first = scope[0]
            first == "lib"
          }
        end
      end
      CRYSTAL
    multi_result = common_call_block_expression_complete!(multi, "postfix-condition-local-binding")
    multi_tree = multi_result.tree.not_nil!
    multi_control = multi_tree.nodes.find(&.kind.if?).not_nil!
    wrapper = multi_tree.resolve(multi_control.children.first)
    block = multi_tree.resolve(wrapper.children.last)
    block.children.size.should eq(2)
    assignment = multi_tree.resolve(block.children.first)
    assignment.kind.assign?.should be_true
    multi_tree.resolve(assignment.children.first).name.should eq("first")
    index_read = multi_tree.resolve(assignment.children.last)
    index_read.name.should eq("[]")
    multi_tree.resolve(index_read.children.first).kind.var?.should be_true
    final_call = multi_tree.resolve(block.children.last)
    final_call.name.should eq("==")
    local_read = multi_tree.resolve(final_call.children.first)
    local_read.kind.var?.should be_true
    local_read.name.should eq("first")
  end

  it "keeps a call-block receiver inside an indexed assignment and refuses it as a direct target" do
    source = "values.map { |item| item }[0] = 1\n"
    result = common_call_block_expression_complete!(source, "index-write-call-block-receiver")
    tree = result.tree.not_nil!
    write = tree.nodes.find! { |node| node.kind.call? && node.call_form.try(&.index_write?) == true }
    write.name.should eq("[]=")
    write.children.size.should eq(3)
    receiver = tree.resolve(write.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    common_call_block_expression_text(result, receiver.span).should eq("values.map { |item| item }")
    receiver_call = tree.resolve(receiver.children.first)
    receiver_call.kind.call?.should be_true
    receiver_call.name.should eq("map")
    receiver_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    block = tree.resolve(receiver.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    tree.resolve(block.children.first).name.should eq("item")
    tree.resolve(write.children[1]).value.should eq("0")
    tree.resolve(write.children[2]).value.should eq("1")

    donor_source = "values.map { |item| item }\n"
    donor_result = common_call_block_expression_complete!(donor_source, "direct-target-donor")
    donor = donor_result.tree.not_nil!
    donor_wrapper = donor.nodes.find!(&.kind.call_with_block?)
    target_source = "values.map { |item| item } = 1\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("common-call-block-expression", "mem://common-call-block-expression/direct-target-forgery", "root"),
      target_source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "direct-call-block-assignment-target")
    nodes = [] of AdamasV2::SyntaxNode
    target_ref = common_call_block_expression_clone(
      donor,
      revision,
      arena,
      nodes,
      {} of Int32 => AdamasV2::NodeRef,
      donor_wrapper.ref
    )
    value_start = target_source.rindex('1').not_nil!.to_i64
    value_span = AdamasV2::SourceSpan.new(revision, value_start, value_start + 1)
    value_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    payload = AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    nodes << AdamasV2::SyntaxNode.new(
      value_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      value_span,
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: payload
    )
    assign_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    assign_span = AdamasV2::SourceSpan.new(revision, 0_i64, value_span.end_byte)
    nodes << AdamasV2::SyntaxNode.new(
      assign_ref,
      AdamasV2::SyntaxNodeKind::Assign,
      assign_span,
      nil,
      nil,
      [target_ref, value_ref]
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, assign_ref, nodes)
    end
    error.message.should eq("Assign nodes require a source-owned variable target, value, and no payload")
  end

  it "retains call-block ownership in a Case subject" do
    case_source = "case values.all? { |item| item }\nwhen true\n  1\nelse\n  2\nend\n"
    case_result = common_call_block_expression_complete!(case_source, "case-subject-call-block")
    case_tree = case_result.tree.not_nil!
    case_node = case_tree.resolve(case_result.root.not_nil!)
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_node.children.size.should be >= 3
    subject = case_tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    common_call_block_expression_text(case_result, subject.span).should eq("values.all? { |item| item }")
  end

  it "keeps a do call-block under a root array element" do
    source = "[values.all? do |item|\n  item\nend]\n"
    result = common_call_block_expression_complete!(source, "root-array-do-element")
    tree = result.tree.not_nil!
    array = tree.resolve(result.root.not_nil!)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
    array.children.size.should eq(1)
    wrapper = tree.resolve(array.children.first)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children.first).name.should eq("all?")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    common_call_block_expression_text(result, array.span).should eq(source.rstrip)
    common_call_block_expression_text(result, wrapper.span).should eq("values.all? do |item|\n  item\nend")
  end

  it "keeps do call-blocks under tuple and hash values" do
    tuple_source = "{values.all? do |item|\n  item\nend, true}\n"
    tuple_result = common_call_block_expression_complete!(tuple_source, "root-tuple-do-element")
    tuple_tree = tuple_result.tree.not_nil!
    tuple = tuple_tree.resolve(tuple_tree.root)
    tuple.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    tuple.children.size.should eq(2)
    tuple_wrapper = tuple_tree.resolve(tuple.children.first)
    tuple_wrapper.kind.call_with_block?.should be_true
    tuple_tree.resolve(tuple.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    common_call_block_expression_text(tuple_result, tuple_wrapper.span).should eq("values.all? do |item|\n  item\nend")

    hash_source = "{1 => values.all? do |item|\n  item\nend}\n"
    hash_result = common_call_block_expression_complete!(hash_source, "root-hash-do-value")
    hash_tree = hash_result.tree.not_nil!
    hash = hash_tree.resolve(hash_tree.root)
    hash.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
    hash.children.size.should eq(2)
    hash_tree.resolve(hash.children.first).value.should eq("1")
    hash_wrapper = hash_tree.resolve(hash.children.last)
    hash_wrapper.kind.call_with_block?.should be_true
    hash_tree.resolve(hash_wrapper.children.first).name.should eq("all?")
    common_call_block_expression_text(hash_result, hash_wrapper.span).should eq("values.all? do |item|\n  item\nend")
  end

  it "preserves command do deferral across collection delimiters" do
    [
      {"command-array", "consume [values.all? do |item|\n  item\nend]\n"},
      {"command-array-tuple", "consume [{values.all? do |item|\n  item\nend, true}]\n"},
    ].each do |label, source|
      result = common_call_block_expression_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.issue.should_not be_nil, label
      result.root.should be_nil, label
      result.tree.should be_nil, label
    end
  end

  it "resets command do deferral inside root and command string interpolation" do
    root_source = "\"\#{values.all? do |item|\n  item\nend}\"\n"
    root_result = common_call_block_expression_complete!(root_source, "root-interpolation-do")
    root_tree = root_result.tree.not_nil!
    root_string = root_tree.resolve(root_tree.root)
    root_string.kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
    root_expression = root_tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    root_wrapper = root_tree.resolve(root_expression.children.first)
    root_wrapper.kind.call_with_block?.should be_true
    root_tree.resolve(root_wrapper.children.first).name.should eq("all?")
    common_call_block_expression_text(root_result, root_wrapper.span).should eq("values.all? do |item|\n  item\nend")

    command_source = "consume \"\#{values.all? do |item|\n  item\nend}\"\n"
    command_result = common_call_block_expression_complete!(command_source, "command-interpolation-do")
    command_tree = command_result.tree.not_nil!
    command = command_tree.resolve(command_tree.root)
    command.kind.call?.should be_true
    command.name.should eq("consume")
    command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    command.children.size.should eq(1)
    string = command_tree.resolve(command.children.first)
    string.kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
    expression = command_tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    wrapper = command_tree.resolve(expression.children.first)
    wrapper.kind.call_with_block?.should be_true
    command_call = command_tree.resolve(wrapper.children.first)
    command_call.name.should eq("all?")
    common_call_block_expression_text(command_result, wrapper.span).should eq("values.all? do |item|\n  item\nend")
  end

  it "attaches a parenthesized positional do block to the inner call" do
    source = "consume(values.all? do |item|\n item\nend)\n"
    common_call_block_expression_assert_parenthesized_inner_do!(source, "parenthesized-positional-do", false)
  end

  it "attaches a parenthesized named-value do block to the inner call" do
    source = "consume(items: values.all? do |item|\n item\nend)\n"
    common_call_block_expression_assert_parenthesized_inner_do!(source, "parenthesized-named-do", true)
  end

  it "keeps command do attached to the outer comma-argument call" do
    source = "execute left, right do |item|\n item\nend\n"
    result = common_call_block_expression_complete!(source, "comma-command-do-outer-owner")
    tree = result.tree.not_nil!
    wrapper = common_call_block_expression_wrapper!(tree, "execute")
    owner = tree.resolve(wrapper.children.first)
    owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    owner.children.size.should eq(2)
    owner.children.each_with_index do |ref, index|
      argument = tree.resolve(ref)
      argument.kind.call?.should be_true
      argument.call_form.should eq(AdamasV2::CallForm::Implicit)
      argument.name.should eq(index == 0 ? "left" : "right")
    end
    wrapper.children.size.should eq(2)
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    common_call_block_expression_text(result, wrapper.span).should eq(source.rstrip)
  end

  it "attaches braces to a zero-argument parenthesized call" do
    source = "consume() { true }\n"
    result = common_call_block_expression_complete!(source, "brace-zero-argument-call")
    tree = result.tree.not_nil!
    wrapper = tree.resolve(result.root.not_nil!)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(wrapper.children.first)
    call.name.should eq("consume")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.should be_empty
    common_call_block_expression_text(result, wrapper.span).should eq(source.rstrip)
  end

  it "attaches braces to a multi-argument parenthesized call" do
    source = "consume(1, 2) { true }\n"
    result = common_call_block_expression_complete!(source, "brace-multi-argument-call")
    tree = result.tree.not_nil!
    wrapper = tree.resolve(result.root.not_nil!)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(wrapper.children.first)
    call.name.should eq("consume")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(2)
    call.children.map { |ref| tree.resolve(ref).value }.should eq(["1", "2"])
    common_call_block_expression_text(result, wrapper.span).should eq(source.rstrip)
  end

  it "keeps a nested do body on the outer call block" do
    source = "consume(1) do |value|\n values.each do |item|\n  item\n end\nend\n"
    result = common_call_block_expression_complete!(source, "nested-do-block-body")
    tree = result.tree.not_nil!
    outer = tree.resolve(result.root.not_nil!)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    outer_call = tree.resolve(outer.children.first)
    outer_call.name.should eq("consume")
    outer_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    outer_call.children.size.should eq(1)
    outer_block = tree.resolve(outer.children.last)
    outer_block.kind.block?.should be_true
    outer_block.block_parameters.map(&.name).should eq(["value"])
    outer_block.children.size.should eq(1)
    inner = tree.resolve(outer_block.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    inner_call = tree.resolve(inner.children.first)
    inner_call.name.should eq("each")
    inner_block = tree.resolve(inner.children.last)
    inner_block.block_parameters.map(&.name).should eq(["item"])
    common_call_block_expression_text(result, outer.span).should eq(source.rstrip)
    common_call_block_expression_text(result, inner.span).should eq("values.each do |item|\n  item\n end")
    common_call_block_expression_text(result, inner_block.span).should eq("do |item|\n  item\n end")
  end

  it "keeps a logical expression inside an explicit grouped command argument" do
    source = "consume (flag && values.all? do |item|\n  item\nend)\n"
    result = common_call_block_expression_complete!(source, "grouped-logical-command-argument")
    tree = result.tree.not_nil!
    owner = tree.resolve(result.root.not_nil!)
    owner.name.should eq("consume")
    owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    owner.children.size.should eq(1)
    group = tree.resolve(owner.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    group.children.size.should eq(1)
    logical = tree.resolve(group.children.first)
    logical.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    logical.children.size.should eq(2)
    wrapper = tree.resolve(logical.children.last)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.resolve(wrapper.children.first).name.should eq("all?")
    common_call_block_expression_text(result, owner.span).should eq(source.rstrip)
    common_call_block_expression_text(result, wrapper.span).should eq("values.all? do |item|\n  item\nend")
  end

  it "rejects a forged parenthesized-direct form for a whitespace command argument" do
    source = "consume (flag && values.all? do |item|\n  item\nend)\n"
    result = common_call_block_expression_complete!(source, "whitespace-command-parenthesized-direct-donor")
    donor = result.tree.not_nil!
    root = donor.resolve(donor.root)
    root.kind.call?.should be_true
    root.name.should eq("consume")
    root.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    root.children.size.should eq(1)
    group = donor.resolve(root.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    group.children.size.should eq(1)
    logical = donor.resolve(group.children.first)
    logical.kind.should eq(AdamasV2::SyntaxNodeKind::And)

    revision = result.revision
    arena = AdamasV2::ArenaId.create(revision, "forged-whitespace-parenthesized-direct-call")
    nodes = [] of AdamasV2::SyntaxNode
    logical_ref = common_call_block_expression_clone(
      donor: donor,
      revision: revision,
      arena: arena,
      nodes: nodes,
      remapped: {} of Int32 => AdamasV2::NodeRef,
      ref: group.children.first
    )
    name_span = root.name_span.not_nil!
    forged_root_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      forged_root_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, root.span.start_byte, root.span.end_byte),
      root.name,
      root.value,
      [logical_ref],
      AdamasV2::CallForm::ParenthesizedDirect,
      AdamasV2::SourceSpan.new(revision, name_span.start_byte, name_span.end_byte)
    )

    nodes.each_with_index do |node, index|
      node.ref.owner.should eq(arena)
      node.ref.index.should eq(index.to_i64)
      node.span.validate_for!(revision)
      node.children.each do |child_ref|
        child_ref.owner.should eq(arena)
        child_ref.index.should be < node.ref.index
        child = nodes[child_ref.index.to_i]
        child.span.validate_for!(revision)
        node.span.start_byte.should be <= child.span.start_byte
        node.span.end_byte.should be >= child.span.end_byte
      end
    end

    # The source is a whitespace command with a grouped argument; this tree
    # reclassifies it as a parenthesized-direct call.
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, forged_root_ref, nodes)
    end
    error.message.should eq("Call form or arity does not match the bounded grammar")
  end

  it "rejects a forged inner do owner under a command logical argument" do
    source = "consume flag && values.all? do |item|\n  item\nend\n"
    result = common_call_block_expression_complete!(source, "command-do-owner-donor")
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    root.children.size.should eq(2)
    outer_call = tree.resolve(root.children.first)
    outer_call.kind.call?.should be_true
    outer_call.name.should eq("consume")
    outer_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    outer_call.children.size.should eq(1)
    logical = tree.resolve(outer_call.children.first)
    logical.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    logical.children.size.should eq(2)
    block = tree.resolve(root.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    inner_call = tree.resolve(logical.children.last)
    inner_call.kind.call?.should be_true
    inner_call.name.should eq("all?")
    common_call_block_expression_text(result, root.span).should eq(source.rstrip)

    revision = result.revision
    arena = AdamasV2::ArenaId.create(revision, "forged-inner-command-do-owner-postorder")
    nodes = [] of AdamasV2::SyntaxNode
    remapped = {} of Int32 => AdamasV2::NodeRef
    flag_ref = common_call_block_expression_clone(donor: tree, revision: revision, arena: arena, nodes: nodes, remapped: remapped, ref: logical.children.first)
    inner_call_ref = common_call_block_expression_clone(donor: tree, revision: revision, arena: arena, nodes: nodes, remapped: remapped, ref: inner_call.ref)
    block_ref = common_call_block_expression_clone(donor: tree, revision: revision, arena: arena, nodes: nodes, remapped: remapped, ref: block.ref)
    cloned_inner_call = nodes[inner_call_ref.index.to_i]
    cloned_block = nodes[block_ref.index.to_i]

    forged_inner_wrapper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      forged_inner_wrapper_ref,
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      AdamasV2::SourceSpan.new(revision, cloned_inner_call.span.start_byte, cloned_block.span.end_byte),
      nil,
      nil,
      [inner_call_ref, block_ref]
    )
    forged_logical_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      forged_logical_ref,
      AdamasV2::SyntaxNodeKind::And,
      AdamasV2::SourceSpan.new(revision, logical.span.start_byte, cloned_block.span.end_byte),
      nil,
      nil,
      [flag_ref, forged_inner_wrapper_ref]
    )
    forged_root_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      forged_root_ref,
      AdamasV2::SyntaxNodeKind::Call,
      root.span,
      outer_call.name,
      outer_call.value,
      [forged_logical_ref],
      outer_call.call_form,
      outer_call.name_span
    )

    nodes.each_with_index do |node, index|
      node.ref.owner.should eq(arena)
      node.ref.index.should eq(index.to_i64)
      node.span.validate_for!(revision)
      node.children.each do |child_ref|
        child_ref.owner.should eq(arena)
        child_ref.index.should be < node.ref.index
        child = nodes[child_ref.index.to_i]
        child.span.validate_for!(revision)
        node.span.start_byte.should be <= child.span.start_byte
        node.span.end_byte.should be >= child.span.end_byte
      end
    end

    # The source assigns this do block to outer `consume`; this alternate tree
    # moves it under the logical RHS call without changing any source bytes.
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, forged_root_ref, nodes)
    end
    error.message.should eq("Call form or arity does not match the bounded grammar")
  end
end
