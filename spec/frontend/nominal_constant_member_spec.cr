require "../spec_helper"
require "json"
require "digest/sha256"

private def nominal_constant_status_rows : Array(JSON::Any)
  JSON.parse(
    File.read("spec/frontend/fixtures/nominal_constant_member_status_cases.json")
  )["cases"].as_a
end

private def nominal_constant_parse(source : String, name : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nominal-constant", "mem://nominal-constant/#{name}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nominal_constant_expected_status(row : JSON::Any) : AdamasV2::ParseStatus
  name = row["name"].as_s
  case name
  when "rhs_local_assignment_then_name"
    return AdamasV2::ParseStatus::Complete
  when "rhs_local_self_read", "method_constant_rejection", "receiver_method_constant_rejection", "nested_constant_rhs_rejection"
    return AdamasV2::ParseStatus::Rejected
  when "top_level_constant_control"
    return AdamasV2::ParseStatus::Unsupported
  end

  case row["proposed_candidate_status"].as_s
  when "Complete"
    AdamasV2::ParseStatus::Complete
  when "Unsupported"
    AdamasV2::ParseStatus::Unsupported
  when "Rejected"
    AdamasV2::ParseStatus::Rejected
  else
    raise "unexpected proposed status in nominal constant fixture"
  end
end

private def nominal_constant_source_text(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nominal_constant_parent_indices(tree : AdamasV2::SyntaxTree) : Array(Int32)
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |parent, parent_index|
    parent.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
  end
  parents
end

private def nominal_constant_assert_owner(
  tree : AdamasV2::SyntaxTree,
  assignment : AdamasV2::SyntaxNode,
  parents : Array(Int32),
  label : String,
) : Nil
  member_index = parents[assignment.ref.index.to_i32]
  member_index.should be >= 0, label
  member = tree.nodes[member_index]

  if member.kind.visibility_modifier?
    member.children.should eq([assignment.ref]), label
    member.visibility.should_not be_nil, label
    member.visibility.not_nil!.in?(
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::DeclarationVisibility::Protected
    ).should be_true, label
    member_index = parents[member_index]
    member_index.should be >= 0, label
    member = tree.nodes[member_index]
  end

  member.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), label
  nominal_index = parents[member.ref.index.to_i32]
  nominal_index.should be >= 0, label
  nominal = tree.nodes[nominal_index]
  nominal.kind.in?(AdamasV2::SyntaxNodeKind::ClassDef, AdamasV2::SyntaxNodeKind::ModuleDef).should be_true, label
  nominal.children.last.should eq(member.ref), label
end

private def nominal_constant_assert_path_assignments(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : Array(AdamasV2::SyntaxNode)
  assignments = tree.nodes.select do |node|
    node.kind == AdamasV2::SyntaxNodeKind::Assign &&
      node.children.size == 2 &&
      tree.resolve(node.children.first).kind == AdamasV2::SyntaxNodeKind::Path
  end
  assignments.should_not be_empty, label
  parents = nominal_constant_parent_indices(tree)

  assignments.each do |assignment|
    children = assignment.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(2), label
    target = children[0]
    rhs = children[1]
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
    assignment.span.start_byte.should eq(target.span.start_byte), label
    assignment.span.end_byte.should eq(rhs.span.end_byte), label
    (target.span.end_byte <= rhs.span.start_byte).should be_true, label
    (rhs.span.start_byte < rhs.span.end_byte).should be_true, label
    nominal_constant_assert_owner(tree, assignment, parents, label)
  end
  assignments
end

private def nominal_constant_assert_single_rhs(
  result : AdamasV2::ParseResult,
  label : String,
  expected_rhs_source : String,
) : Tuple(AdamasV2::SyntaxTree, AdamasV2::SyntaxNode)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil, label
  tree = result.tree.not_nil!
  assignments = nominal_constant_assert_path_assignments(tree, label)
  assignments.size.should eq(1), label
  assignment = assignments.first
  target = tree.resolve(assignment.children.first)
  target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["VALUE"]), label
  nominal_constant_source_text(target.span, result.revision).should eq("VALUE"), label
  rhs = tree.resolve(assignment.children[1])
  nominal_constant_source_text(rhs.span, result.revision).should eq(expected_rhs_source), label
  {tree, rhs}
end

private def nominal_constant_assert_complete_tree(result : AdamasV2::ParseResult, label : String) : AdamasV2::SyntaxTree
  result.issue.should be_nil, label
  tree = result.tree
  tree.should_not be_nil, label
  tree.not_nil!
end

describe "direct nominal constant assignment" do
  nominal_constant_status_rows.each do |row|
    name = row["name"].as_s
    it "matches the reviewed candidate status for #{name}" do
      source = row["source"].as_s
      Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), name
      result = nominal_constant_parse(source, name)
      expected = nominal_constant_expected_status(row)
      result.status.should eq(expected), "#{name}: #{result.issue.try(&.message)}"

      if expected == AdamasV2::ParseStatus::Complete
        tree = nominal_constant_assert_complete_tree(result, name)
        if row["proposed_classification"].as_s == "admit"
          nominal_constant_assert_path_assignments(tree, name)
        end
        if name == "rhs_local_assignment_then_name"
          assignments = nominal_constant_assert_path_assignments(tree, name)
          assignments.size.should eq(1), name
          outer = assignments.first
          nominal_constant_source_text(outer.span, result.revision).should eq("VALUE = (temporary = 1)"), name
          rhs = tree.resolve(outer.children[1])
          rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen), name
          nominal_constant_source_text(rhs.span, result.revision).should eq("(temporary = 1)"), name
          rhs.children.size.should eq(1), name
          local_assignment = tree.resolve(rhs.children.first)
          local_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign), name
          nominal_constant_source_text(local_assignment.span, result.revision).should eq("temporary = 1"), name
          local_target = tree.resolve(local_assignment.children.first)
          local_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), name
          local_target.name.should eq("temporary"), name
          nominal_constant_source_text(local_target.span, result.revision).should eq("temporary"), name
          local_value = tree.resolve(local_assignment.children.last)
          local_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), name
          nominal_constant_source_text(local_value.span, result.revision).should eq("1"), name

          after_constant = tree.nodes.find do |node|
            node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "temporary" &&
              node.span.start_byte > outer.span.end_byte
          end.not_nil!
          nominal_constant_source_text(after_constant.span, result.revision).should eq("temporary"), name
        end
        if name == "binary_rhs"
          assignments = nominal_constant_assert_path_assignments(tree, name)
          assignments.size.should eq(1), name
          assignment = assignments.first
          target = tree.resolve(assignment.children.first)
          target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["VALUE"]), name
          operator = tree.resolve(assignment.children[1])
          operator.kind.should eq(AdamasV2::SyntaxNodeKind::Call), name
          operator.call_form.should eq(AdamasV2::CallForm::Operator), name
          operator.name.should eq("+"), name
          operator.children.size.should eq(2), name
          nominal_constant_source_text(operator.span, result.revision).should eq("1 + 2"), name
          nominal_constant_source_text(operator.name_span.not_nil!, result.revision).should eq("+"), name
          left = tree.resolve(operator.children[0])
          left.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), name
          nominal_constant_source_text(left.span, result.revision).should eq("1"), name
          right = tree.resolve(operator.children[1])
          right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), name
          nominal_constant_source_text(right.span, result.revision).should eq("2"), name
        end
        if name == "hash_rhs"
          assignments = nominal_constant_assert_path_assignments(tree, name)
          assignments.size.should eq(1), name
          assignment = assignments.first
          target = tree.resolve(assignment.children.first)
          target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["VALUE"]), name

          hash = tree.resolve(assignment.children[1])
          hash.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral), name
          nominal_constant_source_text(hash.span, result.revision).should eq("{\"key\" => 1}"), name
          hash.children.size.should eq(2), name

          key = tree.resolve(hash.children[0])
          key.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral), name
          nominal_constant_source_text(key.span, result.revision).should eq("\"key\""), name
          value = tree.resolve(hash.children[1])
          value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), name
          nominal_constant_source_text(value.span, result.revision).should eq("1"), name
          key.span.end_byte.should be <= value.span.start_byte
        end
        if name == "property_untyped_rhs_binding_order"
          assignments = nominal_constant_assert_path_assignments(tree, name)
          value_assignment = assignments.find do |assignment|
            target = tree.resolve(assignment.children.first)
            target.span.start_byte < assignment.span.end_byte &&
              String.new(tree.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i]) == "VALUE"
          end
          value_assignment.should_not be_nil, name
          rhs = tree.resolve(value_assignment.not_nil!.children[1])
          rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Call), name
          rhs.call_form.should eq(AdamasV2::CallForm::Implicit), name
          rhs.children.should be_empty, name

          later_property = tree.nodes.reverse.find do |node|
            node.kind == AdamasV2::SyntaxNodeKind::Call &&
              node.name == "property" &&
              node.call_form == AdamasV2::CallForm::NominalProperty
          end
          later_property.should_not be_nil, name
          argument = tree.resolve(later_property.not_nil!.children.first)
          argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var), name
          argument.name.should eq("prior"), name
        end
        if name == "prior_nominal_binding_isolated"
          assignments = nominal_constant_assert_path_assignments(tree, name)
          assignments.size.should eq(1), name
          assignment = assignments.first
          constant_rhs = tree.resolve(assignment.children[1])
          constant_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Call), name
          constant_rhs.call_form.should eq(AdamasV2::CallForm::Implicit), name
          constant_rhs.name.should eq("prior"), name
          constant_rhs.children.should be_empty, name
          (assignment.span.start_byte < constant_rhs.span.start_byte).should be_true, name
          (constant_rhs.span.end_byte <= assignment.span.end_byte).should be_true, name

          prior_vars = tree.nodes.select do |node|
            node.kind == AdamasV2::SyntaxNodeKind::Var && node.name == "prior"
          end
          prior_vars.size.should eq(2), name
          ordered_prior_vars = prior_vars.sort_by { |node| node.span.start_byte }
          ordered_prior_vars[0].span.start_byte.should be < assignment.span.start_byte
          ordered_prior_vars[1].span.start_byte.should be > assignment.span.end_byte
        end
      else
        result.tree.should be_nil, name
        result.issue.should_not be_nil, name
      end
    end
  end
end

describe "nominal constant boundary probes" do
  it "publishes the logical And RHS with its two boolean operands" do
    source = "module M\n  VALUE = true && false\nend\n"
    result = nominal_constant_parse(source, "nominal-constant-and-rhs")
    tree, rhs = nominal_constant_assert_single_rhs(result, "logical And RHS", "true && false")
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    rhs.children.size.should eq(2)
    left = tree.resolve(rhs.children[0])
    left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    nominal_constant_source_text(left.span, result.revision).should eq("true")
    right = tree.resolve(rhs.children[1])
    right.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    nominal_constant_source_text(right.span, result.revision).should eq("false")
  end

  it "publishes receiver nil? with the source-owned receiver child" do
    source = "module M\n  VALUE = prior.nil?\nend\n"
    result = nominal_constant_parse(source, "nominal-constant-nil-predicate-rhs")
    tree, rhs = nominal_constant_assert_single_rhs(result, "receiver nil? RHS", "prior.nil?")
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::NilPredicate)
    rhs.children.size.should eq(1)
    receiver = tree.resolve(rhs.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    receiver.name.should eq("prior")
    nominal_constant_source_text(receiver.span, result.revision).should eq("prior")
  end

  it "publishes NilLiteral in the nominal constant value slot" do
    source = "module M\n  VALUE = nil\nend\n"
    result = nominal_constant_parse(source, "nominal-constant-nil-rhs")
    _, rhs = nominal_constant_assert_single_rhs(result, "NilLiteral RHS", "nil")
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
    rhs.children.should be_empty
  end

  it "publishes a parenthesized RHS with its inner numeric expression" do
    source = "module M\n  VALUE = (1)\nend\n"
    result = nominal_constant_parse(source, "nominal-constant-parenthesized-rhs")
    tree, rhs = nominal_constant_assert_single_rhs(result, "parenthesized RHS", "(1)")
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    rhs.children.size.should eq(1)
    inner = tree.resolve(rhs.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_constant_source_text(inner.span, result.revision).should eq("1")
  end

  it "publishes the implicit argument call and its argument expression" do
    source = "module M\n  VALUE = prior argument\nend\n"
    result = nominal_constant_parse(source, "nominal-constant-implicit-arguments-rhs")
    tree, rhs = nominal_constant_assert_single_rhs(result, "implicit argument RHS", "prior argument")
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rhs.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    rhs.name.should eq("prior")
    rhs.children.size.should eq(1)
    argument = tree.resolve(rhs.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    argument.call_form.should eq(AdamasV2::CallForm::Implicit)
    argument.name.should eq("argument")
    argument.children.should be_empty
    nominal_constant_source_text(argument.span, result.revision).should eq("argument")
  end

  {
    "blank-line RHS remains outside the slice"             => "module M\n  VALUE =\n\n  1\nend\n",
    "trivia-separated target Path is wrong in Crystal too" => "module M\n  Other ::VALUE = 1\nend\n",
    "trivia-separated RHS Path is wrong in Crystal too"    => "module M\n  VALUE = Other ::VALUE\nend\n",
  }.each do |label, source|
    status = label.includes?("wrong") ? AdamasV2::ParseStatus::Rejected : AdamasV2::ParseStatus::Unsupported
    it "returns a tree-free #{status} result when #{label}" do
      result = nominal_constant_parse(source, label)
      result.status.should eq(status), label
      result.tree.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end
end

describe "Legacy colon scanner control" do
  it "keeps eager Legacy colon handling and method annotation parsing unchanged" do
    source = "class Box\n  def value(argument : Int32)\n    argument\n  end\nend\n"

    unit = AdamasV2::SourceUnitKey.new(
      "nominal-constant",
      "mem://nominal-constant/legacy-colon-method-argument",
      "root"
    )
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    lexed = AdamasV2::Lexer.new(revision).lex
    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    lexed.items.select(AdamasV2::LexToken).any? { |token| token.kind.colon? }.should be_true
    lexed.reconstruct(revision).should eq(source.to_slice)

    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = nominal_constant_assert_complete_tree(result, "legacy colon method argument")
    tree.nodes.any? do |node|
      node.kind == AdamasV2::SyntaxNodeKind::Path && node.children.any? do |ref|
        segment = tree.resolve(ref)
        segment.kind == AdamasV2::SyntaxNodeKind::PathSegment && segment.name == "Int32"
      end
    end.should be_true
  end
end

describe "compound assignment token and constant-target boundary" do
  it "recognizes compound tokens while retaining the ordinary constant-target refusal" do
    constant_source = "module M\n  VALUE += 1\nend\n"
    constant_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nominal-constant", "mem://nominal-constant/legacy-compound", "root"),
      constant_source.to_slice
    )
    lexed = AdamasV2::Lexer.new(constant_revision).lex
    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    compound = lexed.items.compact_map(&.as?(AdamasV2::LexToken)).find { |token| token.kind == AdamasV2::LexTokenKind::PlusAssign }.not_nil!
    compound.span.start_byte.should eq(constant_source.index("+=").not_nil!.to_i64)
    compound.span.end_byte.should eq(compound.span.start_byte + 2)
    String.new(compound.raw_bytes(constant_revision)).should eq("+=")
    lexed.reconstruct(constant_revision).should eq(constant_source.to_slice)

    method_source = "class C\n  def value\n    Other::VALUE += 1\n  end\nend\n"
    result = nominal_constant_parse(method_source, "legacy method Path compound")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    operator_start = method_source.index("+=").not_nil!.to_i64
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(operator_start)
    range.end_byte.should eq(operator_start + "+=".bytesize)
    String.new(result.revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq("+=")
  end
end
