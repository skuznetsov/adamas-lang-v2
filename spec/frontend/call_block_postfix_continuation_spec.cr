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

describe "postfix controls and calls after CallWithBlock" do
  it "keeps postfix controls outside authenticated do/end and brace callback bodies" do
    loop_source = <<-CRYSTAL
      class PostfixControlProbe
        def self.consume(value : Int32) : Nil
        end

        def self.run(children : Array(Int32)) : Nil
          (children.size - 1).downto(0) do |index|
            consume(children[index])
          end unless children.empty?
        end
      end
      CRYSTAL
    loop_tree = call_block_postfix_complete!(loop_source, "downto-unless")
    loop_body = loop_tree.nodes.find { |node| node.kind.method_body? && !node.children.empty? }.not_nil!
    loop_control = loop_tree.resolve(loop_body.children.first)
    loop_control.kind.should eq(AdamasV2::SyntaxNodeKind::Unless)
    loop_control.children.size.should eq(3)
    loop_condition = loop_tree.resolve(loop_control.children[0])
    loop_condition.kind.call?.should be_true
    loop_condition.name.should eq("empty?")
    loop_condition.call_form.should eq(AdamasV2::CallForm::Receiver)
    loop_body_expression = loop_tree.resolve(loop_control.children[1])
    loop_body_expression.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    loop_call = loop_tree.resolve(loop_body_expression.children[0])
    loop_call.name.should eq("downto")
    loop_block = loop_tree.resolve(loop_body_expression.children[1])
    loop_block.kind.block?.should be_true
    loop_block.block_parameters.map(&.name).should eq(["index"])
    loop_block.header_span.should_not be_nil
    call_block_postfix_text(loop_tree.revision, loop_block.header_span.not_nil!).should eq("|index|")
    loop_block.end_span.should_not be_nil
    call_block_postfix_text(loop_tree.revision, loop_block.end_span.not_nil!).should eq("end")
    loop_block.span.end_byte.should eq(loop_block.end_span.not_nil!.end_byte)
    index_reads = loop_tree.nodes.select do |node|
      node.kind.var? && node.name == "index" &&
        loop_block.span.start_byte <= node.span.start_byte && node.span.end_byte <= loop_block.end_span.not_nil!.start_byte
    end
    index_reads.size.should eq(1)
    call_block_postfix_text(loop_tree.revision, index_reads.first.span).should eq("index")
    loop_else = loop_tree.resolve(loop_control.children[2])
    loop_else.kind.nop?.should be_true
    loop_else.span.start_byte.should eq(loop_condition.span.end_byte)
    loop_else.span.end_byte.should eq(loop_condition.span.end_byte)
    loop_control.span.start_byte.should eq(loop_body_expression.span.start_byte)
    loop_control.span.end_byte.should eq(loop_condition.span.end_byte)
    loop_control.end_span.should be_nil

    do_if_source = <<-CRYSTAL
      class PostfixControlProbe
        def self.run(children : Array(Int32), ready : Bool) : Nil
          children.each do |item|
            consume(item)
          end if ready
        end
      end
      CRYSTAL
    do_if_tree = call_block_postfix_complete!(do_if_source, "do-if")
    do_if_body = do_if_tree.nodes.find { |node| node.kind.method_body? && !node.children.empty? }.not_nil!
    do_if = do_if_tree.resolve(do_if_body.children.first)
    do_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    do_if.children.size.should eq(3)
    do_if_condition = do_if_tree.resolve(do_if.children[0])
    do_if_condition.kind.var?.should be_true
    do_if_condition.name.should eq("ready")
    do_if_wrapper = do_if_tree.resolve(do_if.children[1])
    do_if_wrapper.kind.call_with_block?.should be_true
    do_if_block = do_if_tree.resolve(do_if_wrapper.children[1])
    do_if_block.block_parameters.map(&.name).should eq(["item"])
    call_block_postfix_text(do_if_tree.revision, do_if_block.header_span.not_nil!).should eq("|item|")
    call_block_postfix_text(do_if_tree.revision, do_if_block.end_span.not_nil!).should eq("end")
    do_if_nop = do_if_tree.resolve(do_if.children[2])
    do_if_nop.kind.nop?.should be_true
    do_if_nop.span.start_byte.should eq(do_if_condition.span.end_byte)
    do_if_nop.span.end_byte.should eq(do_if_condition.span.end_byte)

    [
      {label: "brace-unless", control_kind: AdamasV2::SyntaxNodeKind::Unless, condition: "children.empty?"},
      {label: "brace-if", control_kind: AdamasV2::SyntaxNodeKind::If, condition: "ready"},
    ].each do |row|
      condition = row[:condition]
      source = <<-CRYSTAL
        class PostfixControlProbe
          def self.run(children : Array(Int32), ready : Bool) : Nil
            children.each { |item| consume(item) } #{row[:label] == "brace-if" ? "if ready" : "unless children.empty?"}
          end
        end
        CRYSTAL
      tree = call_block_postfix_complete!(source, row[:label])
      body = tree.nodes.find { |node| node.kind.method_body? && !node.children.empty? }.not_nil!
      control = tree.resolve(body.children.first)
      control.kind.should eq(row[:control_kind])
      control.children.size.should eq(3)
      condition_node = tree.resolve(control.children[0])
      if condition == "ready"
        condition_node.kind.var?.should be_true
        condition_node.name.should eq("ready")
      else
        condition_node.kind.call?.should be_true
        condition_node.name.should eq("empty?")
      end

      wrapper = tree.resolve(control.children[1])
      wrapper.kind.call_with_block?.should be_true
      call = tree.resolve(wrapper.children[0])
      call.name.should eq("each")
      block = tree.resolve(wrapper.children[1])
      block.block_parameters.map(&.name).should eq(["item"])
      call_block_postfix_text(tree.revision, block.header_span.not_nil!).should eq("|item|")
      call_block_postfix_text(tree.revision, block.end_span.not_nil!).should eq("}")
      block.span.end_byte.should eq(block.end_span.not_nil!.end_byte)

      nop = tree.resolve(control.children[2])
      nop.kind.nop?.should be_true
      nop.span.start_byte.should eq(condition_node.span.end_byte)
      nop.span.end_byte.should eq(condition_node.span.end_byte)
      control.span.start_byte.should eq(wrapper.span.start_byte)
      control.span.end_byte.should eq(condition_node.span.end_byte)
      control.end_span.should be_nil
    end
  end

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
