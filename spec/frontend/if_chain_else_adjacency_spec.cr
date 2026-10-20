require "../spec_helper"

private def if_else_fixture_source(chain : Bool, form : String) : String
  source = "class Probe\n  def run : Int32\n    if true\n      1\n"
  if chain
    source += "    elsif false\n      2\n"
  end
  if form == " end"
    source + "    else end\n  end\nend\n"
  else
    source + "    else#{form}\n    end\n  end\nend\n"
  end
end

private def if_else_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("if-else-adjacency-#{label}", "mem://if-else-adjacency/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def if_else_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def if_else_rebuild(
  tree : AdamasV2::SyntaxTree,
  label : String,
  source : String,
  span_overrides : Hash(Int32, Tuple(Int64, Int64)) = Hash(Int32, Tuple(Int64, Int64)).new,
  end_span_overrides : Hash(Int32, Tuple(Int64, Int64)?) = Hash(Int32, Tuple(Int64, Int64)?).new,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("if-else-adjacency-rebased-#{label}", "mem://if-else-adjacency-rebased/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "if-else-adjacency-rebased-#{label}")
  old_nodes = tree.nodes
  refs = Hash(Int32, AdamasV2::NodeRef).new
  old_nodes.each_with_index do |node, new_index|
    refs[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end
  span_for = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  end
  nodes = old_nodes.map do |node|
    index = node.ref.index.to_i32
    children = node.children.map { |child| refs[child.index.to_i32] }
    span = if override = span_overrides[index]?
             AdamasV2::SourceSpan.new(revision, override[0], override[1])
           else
             span_for.call(node.span)
           end
    end_span = if end_span_overrides.has_key?(index)
                 if override = end_span_overrides[index]?
                   AdamasV2::SourceSpan.new(revision, override[0], override[1])
                 else
                   nil
                 end
               else
                 node.end_span.try { |value| span_for.call(value) }
               end
    name_span = node.name_span.try { |value| span_for.call(value) }
    header_span = node.header_span.try { |value| span_for.call(value) }
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[index], node.kind, span, node.name, node.value, children, node.call_form,
      name_span, node.path_is_absolute, node.is_struct, node.is_abstract, node.visibility,
      end_span, node.integer_literal, block_parameters, header_span
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def if_else_chain(source : String, label : String) : Tuple(AdamasV2::ParseResult, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode, AdamasV2::SyntaxNode)
  result = if_else_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!
  root = tree.nodes.find do |node|
    node.kind.if? && if_else_text(result.revision, node.span).starts_with?("if true")
  end.not_nil!
  has_elsif = if_else_text(result.revision, root.span).includes?("elsif false")
  terminal = has_elsif ? tree.resolve(root.children[2]) : root
  {result, tree, root, terminal}
end

describe "source-owned elsif else-body adjacency" do
  it "publishes all eight Pin-valid adjacent, separated, and empty else forms" do
    fixtures = [
      {"01-nonchain-else-paren", false, "(3)", AdamasV2::SyntaxNodeKind::ExpressionsParen, "(3)", 4_i64, false},
      {"02-chain-else-paren", true, "(3)", AdamasV2::SyntaxNodeKind::ExpressionsParen, "(3)", 4_i64, false},
      {"03-nonchain-else-minus", false, "-3", AdamasV2::SyntaxNodeKind::NumberLiteral, "-3", 4_i64, false},
      {"04-chain-else-minus", true, "-3", AdamasV2::SyntaxNodeKind::NumberLiteral, "-3", 4_i64, false},
      {"05-nonchain-else-semicolon", false, "; 3", AdamasV2::SyntaxNodeKind::NumberLiteral, "3", 6_i64, false},
      {"06-chain-else-semicolon", true, "; 3", AdamasV2::SyntaxNodeKind::NumberLiteral, "3", 6_i64, false},
      {"07-nonchain-empty-else-end", false, " end", AdamasV2::SyntaxNodeKind::Nop, "", 5_i64, true},
      {"08-chain-empty-else-end", true, " end", AdamasV2::SyntaxNodeKind::Nop, "", 5_i64, true},
    ]

    fixtures.each do |label, chain, form, body_kind, body_source, body_offset, empty|
      source = if_else_fixture_source(chain, form)
      result, tree, root, terminal = if_else_chain(source, label)
      root.children.size.should eq(3)
      terminal.children.size.should eq(3)
      if chain
        terminal.kind.should eq(AdamasV2::SyntaxNodeKind::If)
        tree.resolve(root.children[2]).ref.should eq(terminal.ref)
        tree.if_chain_member?(root.ref).should be_true
        tree.if_chain_member?(terminal.ref).should be_true
        root.end_span.should eq(terminal.end_span)
      else
        terminal.ref.should eq(root.ref)
        tree.if_chain_member?(root.ref).should be_false
      end

      condition = tree.resolve(terminal.children[0])
      then_body = tree.resolve(terminal.children[1])
      else_body = tree.resolve(terminal.children[2])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      if chain
        if_else_text(result.revision, then_body.span).should eq("2")
      else
        if_else_text(result.revision, then_body.span).should eq("1")
      end
      else_body.kind.should eq(body_kind)
      if_else_text(result.revision, else_body.span).should eq(body_source)
      else_marker = source.index("else").not_nil!.to_i64
      else_body.span.start_byte.should eq(else_marker + body_offset)
      end_span = terminal.end_span.not_nil!
      if_else_text(result.revision, end_span).should eq("end")
      terminal.span.end_byte.should eq(end_span.end_byte)
      if empty
        else_body.children.should be_empty
        else_body.span.start_byte.should eq(end_span.start_byte)
        else_body.span.end_byte.should eq(end_span.start_byte)
      else
        else_body.span.end_byte.should be < end_span.start_byte
      end
    end
  end

  it "rejects an else marker whose source bytes no longer spell the authored keyword after fresh rehoming" do
    source = if_else_fixture_source(true, "; 3")
    result, tree, _, terminal = if_else_chain(source, "bad-else-marker-control")
    baseline = if_else_rebuild(tree, "unchanged-else-marker", source)
    baseline_ifs = baseline.nodes.select(&.kind.if?)
    baseline_ifs.size.should eq(2)
    baseline_root = baseline_ifs.find do |node|
      if_else_text(baseline.revision, node.span).starts_with?("if true")
    end.not_nil!
    baseline_terminal = baseline.resolve(baseline_root.children[2])
    baseline.if_chain_member?(baseline_root.ref).should be_true
    baseline.if_chain_member?(baseline_terminal.ref).should be_true

    marker = source.index("else").not_nil!
    forged_bytes = source.to_slice.dup
    forged_bytes[marker] = '#'.ord.to_u8
    forged_source = String.new(forged_bytes)
    expect_raises(ArgumentError) do
      if_else_rebuild(tree, "forged-else-marker", forged_source)
    end
    terminal.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
  end

  it "rejects an else body shifted past its source-owned first byte after fresh rehoming" do
    source = if_else_fixture_source(true, "; 3")
    _, tree, _, terminal = if_else_chain(source, "shifted-body-control")
    baseline = if_else_rebuild(tree, "unchanged-body-control", source)
    baseline.nodes.select(&.kind.if?).size.should eq(2)
    body = tree.resolve(terminal.children[2])
    index = body.ref.index.to_i32
    moved = {index => {body.span.start_byte + 1, body.span.end_byte + 1}}
    expect_raises(ArgumentError) do
      if_else_rebuild(tree, "shifted-body", source, moved)
    end
  end

  it "rejects a terminal end span shifted off its source token after fresh rehoming" do
    source = if_else_fixture_source(true, "; 3")
    _, tree, _, terminal = if_else_chain(source, "shifted-end-control")
    baseline = if_else_rebuild(tree, "unchanged-end-control", source)
    baseline.nodes.select(&.kind.if?).size.should eq(2)
    end_span = terminal.end_span.not_nil!
    index = terminal.ref.index.to_i32
    moved_end = Hash(Int32, Tuple(Int64, Int64)?).new
    moved_end[index] = {end_span.start_byte + 1, end_span.end_byte}
    expect_raises(ArgumentError) do
      if_else_rebuild(tree, "shifted-end", source, Hash(Int32, Tuple(Int64, Int64)).new, moved_end)
    end
  end
end
