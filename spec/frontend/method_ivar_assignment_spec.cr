require "../spec_helper"
require "json"
require "digest/sha256"

private def method_ivar_assignment_rows : Array(JSON::Any)
  JSON.parse(File.read("spec/frontend/fixtures/method_ivar_assignment_status_cases.json"))["cases"].as_a
end

private def method_ivar_assignment_parse(source : String, name : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-ivar-assignment", "mem://method-ivar-assignment/#{name}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_ivar_expected_status(name : String) : AdamasV2::ParseStatus
  case name
  when "source_revision_private_initialize",
       "public_nominal_method_assignment",
       "private_nominal_method_assignment",
       "protected_nominal_method_assignment",
       "public_method_local_assignment_preservation",
       "public_receiver_call_do_block_assignment",
       "receiver_qualified_method_assignment",
       "direct_nominal_member_assignment",
       "compound_instance_variable_assignment",
       "top_level_assignment",
       "top_level_function_assignment",
       "unbound_rhs_name_then_read",
       "previously_bound_rhs_name_then_read",
       "semicolon_separated_method_statements",
       "public_if_body_assignment",
       "module_private_method_assignment"
    AdamasV2::ParseStatus::Complete
  else
    AdamasV2::ParseStatus::Unsupported
  end
end

private def method_ivar_assignment_targets(tree : AdamasV2::SyntaxTree) : Array(String)
  tree.nodes.compact_map do |node|
    next unless node.kind == AdamasV2::SyntaxNodeKind::Assign
    children = node.children
    next unless children.size == 2
    target = tree.resolve(children.first)
    next unless target.kind == AdamasV2::SyntaxNodeKind::InstanceVariable
    target.name.not_nil!
  end
end

private def method_ivar_nodes_named(
  tree : AdamasV2::SyntaxTree,
  kind : AdamasV2::SyntaxNodeKind,
  name : String,
) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind == kind && node.name == name }
end

private def method_ivar_source_text(node : AdamasV2::SyntaxNode, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def method_ivar_assert_assignment_source!(
  result : AdamasV2::ParseResult,
  target_name : String,
  expected_assignment : String,
  expected_value : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  assignment = tree.nodes.find do |node|
    next false unless node.kind.assign? && node.children.size == 2
    target = tree.resolve(node.children.first)
    target.kind.instance_variable? && target.name == target_name
  end.not_nil!

  method_ivar_source_text(assignment, result.revision).should eq(expected_assignment)
  target = tree.resolve(assignment.children.first)
  target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
  target.name.should eq(target_name)
  method_ivar_source_text(target, result.revision).should eq(target_name)
  value = tree.resolve(assignment.children.last)
  method_ivar_source_text(value, result.revision).should eq(expected_value)
  assignment
end

private def method_ivar_assert_postfix_assignment!(
  result : AdamasV2::ParseResult,
  control_kind : AdamasV2::SyntaxNodeKind,
  condition_source : String,
) : Nil
  tree = result.tree.not_nil!
  method = tree.nodes.find { |node| node.kind.method_def? && node.name == "set" }.not_nil!
  body = tree.resolve(method.children.last)
  body.kind.method_body?.should be_true
  body.children.size.should eq(1)

  control = tree.resolve(body.children.first)
  control.kind.should eq(control_kind)
  control.children.size.should eq(3)

  condition = tree.resolve(control.children[0])
  String.new(result.revision.bytes[condition.span.start_byte.to_i...condition.span.end_byte.to_i]).should eq(condition_source)

  assignment = tree.resolve(control.children[1])
  assignment.kind.assign?.should be_true
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children[0])
  target.kind.instance_variable?.should be_true
  target.name.should eq("@value")
  value = tree.resolve(assignment.children[1])
  value.kind.number_literal?.should be_true
  String.new(result.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")
  tree.resolve(control.children[2]).kind.nop?.should be_true
end

private def method_ivar_assert_status(
  source : String,
  name : String,
  expected : AdamasV2::ParseStatus,
) : AdamasV2::SyntaxTree?
  result = method_ivar_assignment_parse(source, name)
  result.status.should eq(expected), "#{name}: #{result.issue.try(&.message)}"
  if expected == AdamasV2::ParseStatus::Complete
    result.tree.should_not be_nil, name
    result.tree
  else
    result.tree.should be_nil, name
    result.issue.should_not be_nil, name
    nil
  end
end

describe "method-body instance-variable assignment" do
  it "uses the byte-identical measured 19-row corpus" do
    corpus = File.read("spec/frontend/fixtures/method_ivar_assignment_status_cases.json")
    Digest::SHA256.hexdigest(corpus).should eq("77d31ec1c1c2c4c0c0d3ae717c536236adaf66141eb05a58709a9fedc47fbc1c")
    input = JSON.parse(corpus)
    input["status"].as_s.should eq("PROPOSED_UNEXECUTED")
    rows = input["cases"].as_a
    rows.size.should eq(19)
    rows.sum { |row| row["source"].as_s.bytesize }.should eq(1_184)
  end

  method_ivar_assignment_rows.each do |row|
    name = row["id"].as_s
    it "matches the reviewed target status for #{name}" do
      source = row["source"].as_s
      result = method_ivar_assignment_parse(source, name)
      expected = method_ivar_expected_status(name)
      result.status.should eq(expected), "#{name}: #{result.issue.try(&.message)}"
      if expected == AdamasV2::ParseStatus::Complete
        result.tree.should_not be_nil, name
      else
        result.tree.should be_nil, name
        result.issue.should_not be_nil, name
      end

      case name
      when "source_revision_private_initialize"
        method_ivar_assignment_targets(result.tree.not_nil!).sort.should eq(["@bytes", "@id", "@valid_utf8"])
      when "private_nominal_method_assignment", "protected_nominal_method_assignment", "module_private_method_assignment"
        method_ivar_assignment_targets(result.tree.not_nil!).should eq(["@value"])
      when "top_level_assignment"
        tree = result.tree.not_nil!
        assignment = method_ivar_assert_assignment_source!(result, "@value", "@value = 1", "1")
        tree.root.should eq(assignment.ref)
      when "direct_nominal_member_assignment"
        tree = result.tree.not_nil!
        assignment = method_ivar_assert_assignment_source!(result, "@value", "@value = 1", "1")
        nominal_body = tree.nodes.find do |node|
          node.kind == AdamasV2::SyntaxNodeKind::NominalBody
        end.not_nil!
        nominal_body.children.should eq([assignment.ref])
      when "compound_instance_variable_assignment"
        # This frozen corpus role records the pre-widening policy.
        tree = result.tree.not_nil!
        compound = tree.nodes.find(&.kind.op_assign?).not_nil!
        compound.name.should eq("+")
        compound.children.size.should eq(2)
        target = tree.resolve(compound.children.first)
        target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
        target.name.should eq("@field")
        value = tree.resolve(compound.children.last)
        value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        value.value.should eq("1")
        method_ivar_source_text(compound, result.revision).should eq("@field += 1")
        operator_span = compound.name_span.not_nil!
        operator_span.validate_for!(result.revision)
        String.new(result.revision.bytes[operator_span.start_byte.to_i...operator_span.end_byte.to_i]).should eq("+=")
      when "top_level_function_assignment"
        tree = result.tree.not_nil!
        assignment = method_ivar_assert_assignment_source!(result, "@value", "@value = 1", "1")
        function = tree.nodes.find { |node| node.kind.function_def? && node.name == "set" }.not_nil!
        function_body = tree.resolve(function.children.last)
        function_body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
        function_body.children.size.should eq(1)
        body_expression = tree.resolve(function_body.children.first)
        body_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
        body_expression.children.first.should eq(assignment.ref)
        return_value = tree.resolve(body_expression.children.last)
        method_ivar_source_text(return_value, result.revision).should eq("1")
      when "public_if_body_assignment"
        tree = result.tree.not_nil!
        assignment = method_ivar_assert_assignment_source!(result, "@value", "@value = 1", "1")
        if_node = tree.nodes.find(&.kind.if?).not_nil!
        if_node.children.size.should eq(3)
        if_node.children[1].should eq(assignment.ref)
      end
    end
  end

  it "admits an IVar assignment in a private method If body" do
    private_if = "class Holder\n  private def set\n    if true\n      @value = 1\n    end\n  end\nend\n"
    result = method_ivar_assignment_parse(private_if, "private_if_body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    assignment = method_ivar_assert_assignment_source!(result, "@value", "@value = 1", "1")
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    if_node.children.size.should eq(3)
    if_node.children[1].should eq(assignment.ref)
    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    tree.resolve(visibility.children.first).kind.method_def?.should be_true
  end

  it "admits an IVar assignment in an ordinary CallWithBlock RHS" do
    nested_call_block_rhs = "class Holder\n  private def set\n    result = values.tap do\n      @field = value\n    end\n    result\n  end\nend\n"
    result = method_ivar_assignment_parse(nested_call_block_rhs, "nested_call_block_rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    assignment = method_ivar_assert_assignment_source!(result, "@field", "@field = value", "value")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.should contain(assignment.ref)
    call_with_block = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.size == 2 && node.children.last == block.ref
    end.not_nil!
    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("tap")
    call_with_block.span.start_byte.should eq(call.span.start_byte)
    call_with_block.span.end_byte.should eq(block.span.end_byte)
  end

  it "leaves an unbound RHS name and later read as implicit calls" do
    row = method_ivar_assignment_rows.find { |candidate| candidate["id"].as_s == "unbound_rhs_name_then_read" }.not_nil!
    tree = method_ivar_assert_status(row["source"].as_s, "unbound_rhs_name_then_read", AdamasV2::ParseStatus::Complete).not_nil!
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Call, "value").size.should eq(2)
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Var, "value").should be_empty
    method_ivar_assignment_targets(tree).should eq(["@field"])
  end

  it "keeps an earlier local binding through the IVar assignment" do
    row = method_ivar_assignment_rows.find { |candidate| candidate["id"].as_s == "previously_bound_rhs_name_then_read" }.not_nil!
    tree = method_ivar_assert_status(row["source"].as_s, "previously_bound_rhs_name_then_read", AdamasV2::ParseStatus::Complete).not_nil!
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Call, "value").should be_empty
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Var, "value").size.should eq(3)
    method_ivar_assignment_targets(tree).should eq(["@field"])
  end

  it "does not bind a bare name that shares the IVar target's basename" do
    source = "class Holder\n  private def set\n    @value = value\n    value\n  end\nend\n"
    tree = method_ivar_assert_status(source, "private_same_basename_rhs", AdamasV2::ParseStatus::Complete).not_nil!
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Call, "value").size.should eq(2)
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Var, "value").should be_empty
    method_ivar_assignment_targets(tree).should eq(["@value"])
  end

  it "admits an IVar assignment in a private each do-block body" do
    private_block = "class Holder\n  private def set\n    @items.each do\n      @value = 1\n    end\n  end\nend\n"
    result = method_ivar_assignment_parse(private_block, "private_call_block_body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    assignment = method_ivar_assert_assignment_source!(result, "@value", "@value = 1", "1")
    assignment.children.size.should eq(2)
    assignment_value = tree.resolve(assignment.children.last)
    assignment_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.should eq([assignment.ref])
    call_with_block = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.size == 2 && node.children.last == block.ref
    end.not_nil!
    call = tree.resolve(call_with_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("each")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.span.start_byte.should eq(call_with_block.span.start_byte)
    call_with_block.span.end_byte.should eq(block.span.end_byte)
    method_ivar_source_text(call, result.revision).should eq("@items.each")
    method_ivar_source_text(call_with_block, result.revision).should eq("@items.each do\n      @value = 1\n    end")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "set" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.should eq([call_with_block.ref])
    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    visibility.children.should eq([method.ref])
  end

  it "uses the shared postfix If shape for private IVar assignments" do
    private_if = "class Holder\n  private def set\n    @value = 1 if true\n  end\nend\n"
    result = method_ivar_assignment_parse(private_if, "private_postfix_if")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    method_ivar_assert_postfix_assignment!(result, AdamasV2::SyntaxNodeKind::If, "true")
  end

  it "uses the shared postfix Unless shape for private IVar assignments" do
    private_unless = "class Holder\n  private def set\n    @value = 1 unless false\n  end\nend\n"
    result = method_ivar_assignment_parse(private_unless, "private_postfix_unless")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    method_ivar_assert_postfix_assignment!(result, AdamasV2::SyntaxNodeKind::Unless, "false")
  end

  it "preserves public postfix if assignments" do
    public_if = "class Holder\n  def set\n    @value = 1 if true\n  end\nend\n"
    method_ivar_assert_status(public_if, "public_postfix_if_preservation", AdamasV2::ParseStatus::Complete)
  end

  it "preserves public postfix unless assignments" do
    public_unless = "class Holder\n  def set\n    @value = 1 unless false\n  end\nend\n"
    method_ivar_assert_status(public_unless, "public_postfix_unless_preservation", AdamasV2::ParseStatus::Complete)
  end

  it "keeps ClassVar compound assignment unsupported and admits nested IVar assignment RHS" do
    private_classvar = "class Holder\n  private def bump : Int32\n    @@value += 1\n    1\n  end\nend\n"
    nested_local_rhs = "class Holder\n  private def set\n    local = @value = 1\n    local\n  end\nend\n"
    method_ivar_assert_status(private_classvar, "private_classvar_compound", AdamasV2::ParseStatus::Unsupported)
    tree = method_ivar_assert_status(nested_local_rhs, "nested_ivar_assignment_rhs", AdamasV2::ParseStatus::Complete).not_nil!
    outer = tree.nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2
      target = tree.resolve(node.children[0])
      target.kind.var? && target.name == "local"
    end.not_nil!
    inner = tree.resolve(outer.children[1])
    inner.kind.assign?.should be_true
    inner.children.size.should eq(2)
    inner_target = tree.resolve(inner.children[0])
    inner_target.kind.instance_variable?.should be_true
    inner_target.name.should eq("@value")
    inner_value = tree.resolve(inner.children[1])
    inner_value.kind.number_literal?.should be_true
    method_ivar_nodes_named(tree, AdamasV2::SyntaxNodeKind::Var, "local").size.should eq(2)
    method_ivar_assignment_targets(tree).should eq(["@value"])
  end
end
