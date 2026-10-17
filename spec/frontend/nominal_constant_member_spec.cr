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
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
    rhs = children[1]
    allowed_rhs = rhs.kind.in?(
      AdamasV2::SyntaxNodeKind::StringLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::BoolLiteral,
      AdamasV2::SyntaxNodeKind::Path
    ) || (
      rhs.kind == AdamasV2::SyntaxNodeKind::Call &&
      rhs.call_form == AdamasV2::CallForm::Implicit &&
      rhs.children.empty?
    )
    allowed_rhs.should be_true, label
    nominal_constant_assert_owner(tree, assignment, parents, label)
  end
  assignments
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
  {
    "binary RHS remains outside the slice"                     => "module M\n  VALUE = true && false\nend\n",
    "receiver nil predicate remains outside the slice"         => "module M\n  VALUE = prior.nil?\nend\n",
    "NilLiteral RHS remains outside the slice"                 => "module M\n  VALUE = nil\nend\n",
    "parenthesized RHS remains outside the slice"              => "module M\n  VALUE = (1)\nend\n",
    "implicit argument continuation remains outside the slice" => "module M\n  VALUE = prior argument\nend\n",
    "blank-line RHS remains outside the slice"                 => "module M\n  VALUE =\n\n  1\nend\n",
    "trivia-separated target Path remains outside the slice"   => "module M\n  Other ::VALUE = 1\nend\n",
    "trivia-separated RHS Path remains outside the slice"      => "module M\n  VALUE = Other ::VALUE\nend\n",
  }.each do |label, source|
    it "returns a tree-free Unsupported result when #{label}" do
      result = nominal_constant_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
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

describe "Legacy compound assignment control" do
  it "keeps eager and ordinary method-path compound assignments on the old route" do
    constant_source = "module M\n  VALUE += 1\nend\n"
    constant_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nominal-constant", "mem://nominal-constant/legacy-compound", "root"),
      constant_source.to_slice
    )
    AdamasV2::Lexer.new(constant_revision).lex.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)

    method_source = "class C\n  def value\n    Other::VALUE += 1\n  end\nend\n"
    result = nominal_constant_parse(method_source, "legacy method Path compound")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.issue.not_nil!.message.should eq("source suffix is outside the parser slice")
  end
end
