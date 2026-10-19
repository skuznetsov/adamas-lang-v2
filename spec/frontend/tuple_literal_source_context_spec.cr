require "../spec_helper"

private def tuple_source_context_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def tuple_source_context_method_body_ancestor!(
  tree : AdamasV2::SyntaxTree,
  descendant : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode
  child_ref = descendant.ref
  loop do
    parent = tree.nodes.find { |node| node.children.includes?(child_ref) }.not_nil!
    return parent if parent.kind.to_s == "MethodBody"
    child_ref = parent.ref
  end
end

describe "tuple literal source indexing after type syntax" do
  it "publishes tuples after prior union parameter and result annotations" do
    cases = {
      {
        "union-parameter-before-tuple",
        "class PriorUnionParameterTupleProbe\n  def values(items : Int32 | String)\n    {71, 72}\n  end\nend\n",
        "{71, 72}",
        ["71", "72"] of String,
      },
      {
        "union-result-before-tuple",
        "class PriorUnionResultTupleProbe\n  def values() : Int32 | String\n    {73, 74}\n  end\nend\n",
        "{73, 74}",
        ["73", "74"] of String,
      },
    }

    cases.each do |label, source, tuple_spelling, elements|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("tuple-source-context", "mem://tuple-source-context/#{label}", "root"),
        source.to_slice
      )
      result = AdamasV2::Parser.new(revision).parse
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
      result.issue.should be_nil
      result.root.should_not be_nil
      tree = result.tree.not_nil!

      tuples = tree.nodes.select do |node|
        node.kind == AdamasV2::SyntaxNodeKind::TupleLiteral && tuple_source_context_text(revision, node.span) == tuple_spelling
      end
      tuples.size.should eq(1), "expected one tuple spanning #{tuple_spelling.inspect}"
      tuple = tuples.first
      tuple.span.validate_for!(revision)
      tuple_source_context_text(revision, tuple.span).should eq(tuple_spelling)
      tuple.children.size.should eq(elements.size)
      tuple.children.each_with_index do |child_ref, index|
        child = tree.resolve(child_ref)
        child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        child.span.validate_for!(revision)
        tuple_source_context_text(revision, child.span).should eq(elements[index])
      end
    end
  end

  it "publishes a tuple body under a brace-block parameter after the pipe" do
    call_block_text = "items.map { |item| {item, 2} }"
    tuple_spelling = "{item, 2}"
    source = "class TupleBraceBlockSourceContextProbe\n  def values(items : Array(Int32))\n    #{call_block_text}\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("tuple-source-context", "mem://tuple-source-context/brace-block-tuple", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "brace-block tuple: #{issue}"
    result.issue.should be_nil
    result.root.should_not be_nil
    tree = result.tree.not_nil!

    call_blocks = tree.nodes.select do |node|
      node.kind.call_with_block? && tuple_source_context_text(revision, node.span) == call_block_text
    end
    call_blocks.size.should eq(1)
    call_block = call_blocks.first
    call_block.span.validate_for!(revision)
    call_block.children.size.should eq(2)

    call = tree.resolve(call_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("map")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    tuple_source_context_text(revision, call.span).should eq("items.map")
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("items")

    block = tree.resolve(call_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    tuple_source_context_text(revision, block.header_span.not_nil!).should eq("|item|")
    tuple_source_context_text(revision, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    tuple = tree.resolve(block.children.first)
    tuple.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    tuple.span.validate_for!(revision)
    tuple_source_context_text(revision, tuple.span).should eq(tuple_spelling)
    tuple.children.size.should eq(2)
    first = tree.resolve(tuple.children[0])
    first.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    first.name.should eq("item")
    tuple_source_context_text(revision, first.span).should eq("item")
    second = tree.resolve(tuple.children[1])
    second.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    tuple_source_context_text(revision, second.span).should eq("2")

    method_body = tuple_source_context_method_body_ancestor!(tree, call_block)
    method_body.span.validate_for!(revision)
    tuple_source_context_text(revision, method_body.span).should contain(call_block_text)
  end
end
