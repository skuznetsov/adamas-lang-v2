require "spec"
require "../../src/adamas_v2"

private def nonlocal_assignment_profile_parse(source : String, label : String)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "nonlocal-assignment-profile",
      "mem://nonlocal-assignment-profile/#{label}",
      "root"
    ),
    source.to_slice
  )
  parse = AdamasV2::Parser.new(revision).parse
  parse.status.should eq(AdamasV2::ParseStatus::Complete)
  parse.issue.should be_nil
  {revision, parse.tree.not_nil!}
end

private def nonlocal_assignment_profile_expect_unsupported(
  source : String,
  label : String,
  target_kind : AdamasV2::SyntaxNodeKind,
  target_name : String,
  expected_source : String,
) : Nil
  revision, tree = nonlocal_assignment_profile_parse(source, label)
  assignments = tree.nodes.select do |node|
    next false unless node.kind.assign?

    target = tree.resolve(node.children.first)
    target_name_matches = if target_kind == AdamasV2::SyntaxNodeKind::Path
                            target.children.any? do |segment_ref|
                              tree.resolve(segment_ref).name == target_name
                            end
                          else
                            target.name == target_name
                          end
    target.kind == target_kind && target_name_matches
  end
  assignments.size.should eq(1)

  assignment = assignments.first
  source.byte_slice(
    assignment.span.start_byte.to_i32,
    (assignment.span.end_byte - assignment.span.start_byte).to_i32
  ).should eq(expected_source)

  result = AdamasV2::ScalarLowerer.new(revision).lower_roots(
    tree,
    [assignment.ref],
    assignment.span
  )
  result.tree.should be_nil
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  range = diagnostic.range.not_nil!.as(AdamasV2::SourceSpan)
  range.start_byte.should eq(assignment.span.start_byte)
  range.end_byte.should eq(assignment.span.end_byte)
end

describe "nonlocal assignment scalar profile" do
  it "classifies a valid InstanceVariable assignment as UnsupportedSyntax" do
    nonlocal_assignment_profile_expect_unsupported(
      "class InstanceAssignmentProfile\n  def set\n    @value = 1\n  end\nend\n",
      "instance-variable",
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@value",
      "@value = 1"
    )
  end

  it "classifies a valid ClassVariable assignment as UnsupportedSyntax" do
    nonlocal_assignment_profile_expect_unsupported(
      "class ClassAssignmentProfile\n  @@value = 1\nend\n",
      "class-variable",
      AdamasV2::SyntaxNodeKind::ClassVariable,
      "@@value",
      "@@value = 1"
    )
  end

  it "classifies a valid nominal constant assignment as UnsupportedSyntax" do
    nonlocal_assignment_profile_expect_unsupported(
      "class ConstantAssignmentProfile\n  Count = 1\nend\n",
      "nominal-constant",
      AdamasV2::SyntaxNodeKind::Path,
      "Count",
      "Count = 1"
    )
  end

  it "keeps an invalid lowering root classified as InvalidScalarTree" do
    revision, tree = nonlocal_assignment_profile_parse("1\n", "invalid-root")
    foreign_arena = AdamasV2::ArenaId.create(revision, "foreign-syntax")
    foreign_root = AdamasV2::NodeRef.new(foreign_arena, 0_i64)

    result = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [foreign_root],
      tree.resolve(tree.root).span
    )
    result.tree.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)
  end
end
