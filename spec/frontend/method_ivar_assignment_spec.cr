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
       "unbound_rhs_name_then_read",
       "previously_bound_rhs_name_then_read",
       "semicolon_separated_method_statements",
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
      end
    end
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

  it "keeps the IVar permission out of private control and call-block continuations" do
    private_if = "class Holder\n  private def set\n    if true\n      @value = 1\n    end\n  end\nend\n"
    private_block = "class Holder\n  private def set\n    @items.each do\n      @value = 1\n    end\n  end\nend\n"
    method_ivar_assert_status(private_if, "private_if_body", AdamasV2::ParseStatus::Unsupported)
    method_ivar_assert_status(private_block, "private_call_block_body", AdamasV2::ParseStatus::Unsupported)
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

  it "keeps ClassVar compound assignment outside the permission and nests IVar assignment RHS" do
    private_classvar = "class Holder\n  private def bump : Int32\n    @@value += 1\n    1\n  end\nend\n"
    nested_local_rhs = "class Holder\n  private def set\n    local = @value = 1\n    local\n  end\nend\n"
    nested_call_block_rhs = "class Holder\n  private def set\n    result = values.tap do\n      @field = value\n    end\n    result\n  end\nend\n"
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
    method_ivar_assert_status(nested_call_block_rhs, "nested_call_block_rhs", AdamasV2::ParseStatus::Unsupported)
  end
end
