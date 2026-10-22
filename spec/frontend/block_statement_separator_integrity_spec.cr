require "../spec_helper"

private def block_statement_separator_source(label : String, body : String) : String
  "class BlockStatementSeparatorProbe\n  def run\n    receiver.each do#{body}\n    end\n  end\nend\n"
end

private def block_statement_separator_parse(label : String, source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("block-statement-separator", "mem://block-separator/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def block_statement_separator_rebase_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def block_statement_separator_rebase_optional_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan?
  span.try { |value| block_statement_separator_rebase_span(value, revision) }
end

private def block_statement_separator_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("block-statement-separator", "mem://block-separator/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "block-statement-separator-#{label}")
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        block_statement_separator_rebase_span(parameter.name_span, revision)
      )
    end
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, node.ref.index),
      node.kind,
      block_statement_separator_rebase_span(node.span, revision),
      node.name,
      node.value,
      children,
      node.call_form,
      block_statement_separator_rebase_optional_span(node.name_span, revision),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      block_statement_separator_rebase_optional_span(node.end_span, revision),
      node.integer_literal,
      parameters,
      block_statement_separator_rebase_optional_span(node.header_span, revision)
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def block_statement_separator_assert_complete!(label : String, body : String, count : Int32) : AdamasV2::SyntaxTree
  source = block_statement_separator_source(label, body)
  result = block_statement_separator_parse(label, source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!
  block = tree.nodes.find(&.kind.block?).not_nil!
  block.children.size.should eq(count)
  tree
end

describe "direct do-block statement separators" do
  it "rejects a same-width forged horizontal gap between block statements" do
    source = block_statement_separator_source("newline-control", "\n      1\n      2")
    parsed = block_statement_separator_parse("newline-control", source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.issue.should be_nil
    original = parsed.tree.not_nil!

    control = block_statement_separator_rebase_tree(original, "rebased-control", source)
    control_block = control.nodes.find(&.kind.block?).not_nil!
    control_block.children.size.should eq(2)
    control.nodes[control_block.children[0].index.to_i32].kind.number_literal?.should be_true
    control.nodes[control_block.children[1].index.to_i32].kind.number_literal?.should be_true

    first = original.resolve(original.nodes.find(&.kind.block?).not_nil!.children[0])
    second = original.resolve(original.nodes.find(&.kind.block?).not_nil!.children[1])
    separator_start = first.span.end_byte
    separator_end = second.span.start_byte
    original.revision.byte_at(separator_start).should eq('\n'.ord.to_u8)

    forged_bytes = source.to_slice.dup
    forged_bytes[separator_start.to_i] = ' '.ord.to_u8
    forged_source = String.new(forged_bytes)
    forged_source.bytesize.should eq(source.bytesize)

    expect_raises(ArgumentError, "Block requires ordered body statements and exact source-owned delimiter spans") do
      block_statement_separator_rebase_tree(original, "horizontal-forgery", forged_source)
    end
  end

  it "keeps semicolon-separated statements with inline edge whitespace" do
    tree = block_statement_separator_assert_complete!("semicolon", "  1; 2  ", 2)
    block = tree.nodes.find(&.kind.block?).not_nil!
    source = tree.revision
    first = tree.resolve(block.children.first)
    last = tree.resolve(block.children.last)
    source.byte_at(first.span.start_byte - 1).should eq(' '.ord.to_u8)
    source.byte_at(last.span.end_byte).should eq(' '.ord.to_u8)
  end

  it "accepts comment trivia when followed by LF between statements" do
    tree = block_statement_separator_assert_complete!("comment-lf", "\n      1 # between\n      2", 2)
    tree.nodes.find(&.kind.block?).not_nil!.children.size.should eq(2)
  end

  it "accepts CRLF as a complete statement separator" do
    tree = block_statement_separator_assert_complete!("comment-crlf", "\r\n      1 # between\r\n      2", 2)
    tree.nodes.find(&.kind.block?).not_nil!.children.size.should eq(2)
  end

  it "accepts an empty do body" do
    tree = block_statement_separator_assert_complete!("empty", "\n      ", 0)
    tree.nodes.find(&.kind.block?).not_nil!.children.should be_empty
  end
end
