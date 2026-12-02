require "../spec_helper"

private def nominal_instance_variable_assignment_source_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nominal_instance_variable_assignment_result(
  source : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
)
  unit = AdamasV2::SourceUnitKey.new("nominal-instance-variable-assignment-spec", "mem://nominal-instance-variable-assignment", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "direct nominal-body instance-variable assignment" do
  it "parses a direct untyped assignment through the shared assignment grammar" do
    {
      {"class Counter\n  @value = 1\nend\n", "@value = 1", "1"},
      {"class Counter\n  @value = 1 + 2\nend\n", "@value = 1 + 2", "1 + 2"},
      {"class Counter\n  @value = # rhs continues\n    1\nend\n", "@value = # rhs continues\n    1", "1"},
    }.each do |source, assignment_text, value_text|
      result = nominal_instance_variable_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), source
      result.issue.should be_nil

      tree = result.tree.not_nil!
      assignment = tree.nodes.find(&.kind.assign?).not_nil!
      nominal_instance_variable_assignment_source_text(assignment.span, tree.revision).should eq(assignment_text)
      assignment.span.validate_for!(tree.revision)
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
      target.name.should eq("@value")
      nominal_instance_variable_assignment_source_text(target.span, tree.revision).should eq("@value")
      value = tree.resolve(assignment.children.last)
      nominal_instance_variable_assignment_source_text(value.span, tree.revision).should eq(value_text)
      nominal_body = tree.nodes.find(&.kind.nominal_body?).not_nil!
      nominal_body.children.should contain(assignment.ref)
    end
  end

  it "keeps typed declarations and existing constructor and property initializer forms separate" do
    {
      "class Counter\n  @value : Int32\nend\n",
      "class Counter\n  property count : Int32 = 0\nend\n",
      "class Counter\n  def initialize(@value : Int32 = 1)\n  end\nend\n",
      "class Counter\n  def initialize(@value : Int32 = 1)\n    @value = @value + 1\n  end\nend\n",
    }.each do |source|
      result = nominal_instance_variable_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.should_not be_nil
    end
  end

  it "publishes a typed instance-variable initializer in distinct target, type, and value slots" do
    source = "class Counter\n  @value : Int32 = 1\nend\n"
    result = nominal_instance_variable_assignment_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.type_declaration?).not_nil!
    nominal_instance_variable_assignment_source_text(declaration.span, tree.revision).should eq("@value : Int32 = 1")
    declaration.children.size.should eq(3)

    target = tree.resolve(declaration.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@value")
    nominal_instance_variable_assignment_source_text(target.span, tree.revision).should eq("@value")

    type = tree.resolve(declaration.children[1])
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nominal_instance_variable_assignment_source_text(type.span, tree.revision).should eq("Int32")

    value = tree.resolve(declaration.children[2])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_instance_variable_assignment_source_text(value.span, tree.revision).should eq("1")
    nominal_body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    nominal_body.children.should contain(declaration.ref)
  end

  it "owns a symbol literal after a typed instance variable's initializer separator" do
    AdamasV2::SourceLanguageProfile.each do |profile|
      [" ", " # valeur\n    "].each do |separator|
        declaration_text = "@value : Symbol =#{separator}:a"
        source = "# café\nclass Counter\n  #{declaration_text}\nend\n"
        result = nominal_instance_variable_assignment_result(source, profile)
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

        tree = result.tree.not_nil!
        body = tree.nodes.find(&.kind.nominal_body?).not_nil!
        body.children.size.should eq(1)
        declaration = tree.resolve(body.children.first)
        declaration.kind.type_declaration?.should be_true
        nominal_instance_variable_assignment_source_text(declaration.span, tree.revision).should eq(declaration_text)
        children = declaration.children.map { |ref| tree.resolve(ref) }
        children.map(&.kind).should eq([
          AdamasV2::SyntaxNodeKind::InstanceVariable,
          AdamasV2::SyntaxNodeKind::Path,
          AdamasV2::SyntaxNodeKind::SymbolLiteral,
        ])
        children.map { |child| nominal_instance_variable_assignment_source_text(child.span, tree.revision) }
          .should eq(["@value", "Symbol", ":a"])
      end
    end
  end

  it "keeps malformed and adjacent nominal-body instance-variable forms outside plain Assign" do
    {
      "class Counter\n  @value += 1\nend\n",
      "class Counter\n  @value, other = 1, 2\nend\n",
      "class Counter\n  @value == 1\nend\n",
      "class Counter\n  @value\n  = 1\nend\n",
    }.each do |source|
      result = nominal_instance_variable_assignment_result(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil, source
    end

    missing_rhs = nominal_instance_variable_assignment_result("class Counter\n  @value =\nend\n")
    missing_rhs.status.should_not eq(AdamasV2::ParseStatus::Complete)
    missing_rhs.tree.should be_nil
    missing_rhs.issue.should_not be_nil
  end
end
