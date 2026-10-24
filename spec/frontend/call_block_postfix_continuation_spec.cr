require "../spec_helper"

private def call_block_postfix_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("call-block-postfix-continuation", "mem://call-block-postfix-continuation/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def call_block_postfix_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def call_block_postfix_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = call_block_postfix_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message} at #{item.range.inspect}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.tree.not_nil!
end

describe "postfix calls after a do/end CallWithBlock" do
  it "parses a receiver suffix outside the completed block owner" do
    source = <<-CRYSTAL
      class PostfixProbe
        def run
          producer do
            1
          end.to_a
        end
      end
      CRYSTAL
    tree = call_block_postfix_complete!(source, "do-block-to-a")
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children.first).name.should eq("producer")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    call_block_postfix_text(tree.revision, block.end_span.not_nil!).should eq("end")

    suffix = tree.nodes.find { |node| node.kind.call? && node.name == "to_a" }.not_nil!
    suffix.children.should eq([wrapper.ref])
    call_block_postfix_text(tree.revision, suffix.span).should eq("producer do\n      1\n    end.to_a")
  end

  it "continues through a chained receiver suffix without changing block ownership" do
    source = <<-CRYSTAL
      class PostfixProbe
        def run
          producer do
            1
          end.to_a.first
        end
      end
      CRYSTAL
    tree = call_block_postfix_complete!(source, "do-block-to-a-first")
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    to_a = tree.nodes.find { |node| node.kind.call? && node.name == "to_a" }.not_nil!
    first = tree.nodes.find { |node| node.kind.call? && node.name == "first" }.not_nil!

    to_a.children.should eq([wrapper.ref])
    first.children.should eq([to_a.ref])
    call_block_postfix_text(tree.revision, first.span).should eq("producer do\n      1\n    end.to_a.first")
    tree.resolve(wrapper.children.last).kind.block?.should be_true
    call_block_postfix_text(tree.revision, tree.resolve(wrapper.children.last).end_span.not_nil!).should eq("end")
  end

  it "continues through a suffix after the second attached block" do
    source = <<-CRYSTAL
      class PostfixProbe
        def run
          producer do
            1
          end.to_a do
            2
          end.first
        end
      end
      CRYSTAL
    tree = call_block_postfix_complete!(source, "two-blocks-then-first")
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    first = tree.resolve(body.children.first)
    first.kind.call?.should be_true
    first.name.should eq("first")
    two = tree.resolve(first.children.first)
    two.kind.call_with_block?.should be_true
    two.children.size.should eq(2)

    suffix = tree.resolve(two.children.first)
    suffix.kind.call?.should be_true
    suffix.name.should eq("to_a")
    suffix.children.size.should eq(1)

    inner = tree.resolve(suffix.children.first)
    inner.kind.call_with_block?.should be_true
    tree.resolve(inner.children.first).name.should eq("producer")
    inner_block = tree.resolve(inner.children.last)
    outer_block = tree.resolve(two.children.last)
    inner_block.children.size.should eq(1)
    outer_block.children.size.should eq(1)
    call_block_postfix_text(tree.revision, tree.resolve(inner_block.children.first).span).should eq("1")
    call_block_postfix_text(tree.revision, tree.resolve(outer_block.children.first).span).should eq("2")
    call_block_postfix_text(tree.revision, inner_block.end_span.not_nil!).should eq("end")
    call_block_postfix_text(tree.revision, outer_block.end_span.not_nil!).should eq("end")
    call_block_postfix_text(tree.revision, first.span).should eq("producer do\n      1\n    end.to_a do\n      2\n    end.first")
  end

  it "repeats block and suffix attachment across three nested blocks" do
    source = <<-CRYSTAL
      class PostfixProbe
        def run
          producer do
            1
          end.to_a do
            2
          end.first do
            3
          end.last
        end
      end
      CRYSTAL
    tree = call_block_postfix_complete!(source, "three-block-suffixes")
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    last = tree.resolve(body.children.first)
    last.kind.call?.should be_true
    last.name.should eq("last")
    three = tree.resolve(last.children.first)
    three.kind.call_with_block?.should be_true
    three.children.size.should eq(2)

    first = tree.resolve(three.children.first)
    first.kind.call?.should be_true
    first.name.should eq("first")
    two = tree.resolve(first.children.first)
    two.kind.call_with_block?.should be_true
    two.children.size.should eq(2)

    to_a = tree.resolve(two.children.first)
    to_a.kind.call?.should be_true
    to_a.name.should eq("to_a")
    one = tree.resolve(to_a.children.first)
    one.kind.call_with_block?.should be_true
    one.children.size.should eq(2)
    tree.resolve(one.children.first).name.should eq("producer")

    blocks = [one.children.last, two.children.last, three.children.last].map { |ref| tree.resolve(ref) }
    blocks.size.should eq(3)
    blocks.each_with_index do |block, index|
      block.kind.block?.should be_true
      block.children.size.should eq(1)
      call_block_postfix_text(tree.revision, tree.resolve(block.children.first).span).should eq((index + 1).to_s)
      call_block_postfix_text(tree.revision, block.end_span.not_nil!).should eq("end")
      block.span.end_byte.should eq(block.end_span.not_nil!.end_byte)
    end
    one.span.end_byte.should eq(blocks[0].span.end_byte)
    two.span.end_byte.should eq(blocks[1].span.end_byte)
    three.span.end_byte.should eq(blocks[2].span.end_byte)
    call_block_postfix_text(tree.revision, last.span).should eq("producer do\n      1\n    end.to_a do\n      2\n    end.first do\n      3\n    end.last")
  end

  it "keeps a do/end block without a suffix as the original CallWithBlock root" do
    source = <<-CRYSTAL
      class PostfixProbe
        def run
          producer do
            1
          end
        end
      end
      CRYSTAL
    tree = call_block_postfix_complete!(source, "do-block-no-suffix")
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    body.children.should contain(wrapper.ref)
    tree.resolve(wrapper.children.first).name.should eq("producer")
  end

  it "preserves a floor-division suffix while parsing a do/end block" do
    source = <<-CRYSTAL
      class PostfixProbe
        def run
          producer do
            8 // 2
          end.to_a
        end
      end
      CRYSTAL
    tree = call_block_postfix_complete!(source, "do-block-floor-division")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    division = tree.resolve(block.children.first)
    division.kind.call?.should be_true
    division.call_form.should eq(AdamasV2::CallForm::Operator)
    division.name.should eq("//")
    division.children.size.should eq(2)
    left = tree.resolve(division.children[0])
    left.kind.number_literal?.should be_true
    left.value.should eq("8")
    right = tree.resolve(division.children[1])
    right.kind.number_literal?.should be_true
    right.value.should eq("2")
    suffix = tree.nodes.find { |node| node.kind.call? && node.name == "to_a" }.not_nil!
    suffix.children.should eq([wrapper.ref])
  end

  it "rejects an incomplete suffix without publishing a partial tree" do
    source = "class PostfixProbe\n  def run\n    producer do\n      1\n    end.to_a.first(\n  end\nend\n"
    result = call_block_postfix_parse(source, "do-block-malformed-suffix")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "rejects a missing final end after alternating block and suffix continuations" do
    source = "class PostfixProbe\n  def run\n    producer do\n      1\n    end.to_a do\n      2\n    end.first do\n      3\n    end.last\n"
    result = call_block_postfix_parse(source, "do-block-missing-final-end")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end
end
