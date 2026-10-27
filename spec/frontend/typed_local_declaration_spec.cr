require "../spec_helper"

private def typed_local_public_result(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-local-public", "mem://typed-local/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def typed_local_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "typed local declarations" do
  it "admits the minimal nullable Path declaration and later read" do
    source = "class TypedLocalProbe\n  def value\n    else_arm : NodeRef? = nil\n    else_arm\n  end\nend\n"
    revision, result = typed_local_public_result(source, "nullable")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    body = tree.resolve(method.children.last)
    expressions = tree.resolve(body.children.first)
    expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements = expressions.children.map { |ref| tree.resolve(ref) }
    statements.size.should eq(2)

    declaration = statements.first
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypedLocalDeclaration)
    typed_local_text(revision, declaration.span).should eq("else_arm : NodeRef? = nil")
    target_ref, type_ref, initializer_ref = declaration.children
    target = tree.resolve(target_ref)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("else_arm")
    typed_local_text(revision, target.span).should eq("else_arm")

    nullable = tree.resolve(type_ref)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    typed_local_text(revision, nullable.span).should eq("NodeRef?")
    path = tree.resolve(nullable.children.first)
    path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    segment = tree.resolve(path.children.first)
    segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    segment.name.should eq("NodeRef")
    typed_local_text(revision, path.span).should eq("NodeRef")

    initializer = tree.resolve(initializer_ref)
    initializer.kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
    typed_local_text(revision, initializer.span).should eq("nil")
    statements.last.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    statements.last.name.should eq("else_arm")
  end

  it "admits the plain Path form under a private method owner" do
    source = "class TypedLocalPrivateProbe\n  private def value\n    count : Int32 = 1\n    count\n  end\nend\n"
    _revision, result = typed_local_public_result(source, "private-path")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end

  it "rejects an unspaced type colon before an assignment" do
    [
      {"value : Int32 = 1", "colon-space-control"},
      {"value :\tInt32 = 1", "colon-tab-control"},
      {"value:\tInt32 = 1", "colon-tab-no-leading-space-control"},
    ].each do |declaration, label|
      accepted_source = "class TypedLocalSpacingProbe\n  def value\n    #{declaration}\n    value\n  end\nend\n"
      _accepted_revision, accepted = typed_local_public_result(accepted_source, label)
      accepted.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{accepted.issue.try(&.message)}"
    end

    source = "class TypedLocalSpacingProbe\n  def value\n    value :Int32 = 1\n    value\n  end\nend\n"
    revision, result = typed_local_public_result(source, "missing-post-colon-space")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    equal_start = source.index("=").not_nil!.to_i64
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(equal_start)
    range.end_byte.should eq(equal_start + 1)
    typed_local_text(revision, range).should eq("=")
  end

  it "admits a source-owned IsAPredicate as a typed-local initializer" do
    source = "class TypedLocalIsAPredicateProbe\n  def check\n    answer : Bool = receiver.is_a?(Int32)\n  end\nend\n"
    revision, result = typed_local_public_result(source, "is-a-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    typed_local_text(revision, declaration.span).should eq("answer : Bool = receiver.is_a?(Int32)")
    target = tree.resolve(declaration.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("answer")
    type = tree.resolve(declaration.children[1])
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    initializer = tree.resolve(declaration.children[2])
    initializer.kind.should eq(AdamasV2::SyntaxNodeKind::IsAPredicate)
    predicate_text = "receiver.is_a?(Int32)"
    predicate_start = source.index(predicate_text).not_nil!.to_i64
    initializer.span.start_byte.should eq(predicate_start)
    initializer.span.end_byte.should eq(predicate_start + predicate_text.bytesize.to_i64)
    typed_local_text(revision, initializer.span).should eq(predicate_text)
    tree.resolve(initializer.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    tree.resolve(initializer.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end
end
