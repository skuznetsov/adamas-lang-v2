require "../spec_helper"

private def statement_source_integrity_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("statement-source-integrity", "mem://statement-source-integrity/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "statement-source-integrity-#{label}")
  left_start = source.index("left").not_nil!.to_i64
  right_start = source.rindex("right").not_nil!.to_i64
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  left = AdamasV2::SyntaxNode.new(
    left_ref,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, left_start, left_start + "left".bytesize.to_i64),
    "left",
    nil,
    [] of AdamasV2::NodeRef
  )
  right = AdamasV2::SyntaxNode.new(
    right_ref,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, right_start, right_start + "right".bytesize.to_i64),
    "right",
    nil,
    [] of AdamasV2::NodeRef
  )
  root = AdamasV2::SyntaxNode.new(
    root_ref,
    AdamasV2::SyntaxNodeKind::Expressions,
    AdamasV2::SourceSpan.new(revision, left_start, right.span.end_byte),
    nil,
    nil,
    [left_ref, right_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, [left, right, root])
end

private def statement_source_integrity_widened_var(source : String, name : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("statement-source-integrity", "mem://statement-source-integrity/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "statement-source-integrity-#{label}")
  root_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  root = AdamasV2::SyntaxNode.new(
    root_ref,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    name,
    nil,
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, [root])
end

describe "source-authenticated statement shapes" do
  it "accepts complete statement separators and rejects incomplete or non-separator gaps" do
    {
      {"lf", "left\nright"},
      {"crlf", "left\r\nright"},
      {"semicolon", "left; right"},
      {"comment-lf", "left # comment\nright"},
    }.each do |label, source|
      tree = statement_source_integrity_tree(source, "valid-#{label}")
      tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    end

    {
      {"horizontal", "left     right"},
      {"operator", "left + right"},
      {"incomplete-comment", "left # unfinished right"},
    }.each do |label, source|
      expect_raises(ArgumentError) do
        statement_source_integrity_tree(source, "invalid-#{label}")
      end
    end
  end

  it "rejects a Var whose source span does not spell its stored name" do
    expect_raises(ArgumentError) do
      statement_source_integrity_widened_var("left << right", "right", "widened-var")
    end
  end
end
