require "../spec_helper"

private def common_break_next_extent_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-break-next-consumed-extent", "mem://common-break-next-consumed-extent/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_break_next_extent_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_break_next_extent_close_byte(
  result : AdamasV2::ParseResult,
  transfer : AdamasV2::SyntaxNode,
) : Int64
  keyword_end = transfer.span.start_byte + (transfer.kind.break? ? "break" : "next").bytesize.to_i64
  return transfer.span.end_byte unless result.revision.byte_at(keyword_end) == '('.ord.to_u8

  cursor = if child_ref = transfer.children.first?
             result.tree.not_nil!.resolve(child_ref).span.end_byte
           else
             keyword_end + 1
           end
  while cursor < result.revision.byte_size && result.revision.byte_at(cursor).in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)
    cursor += 1
  end
  cursor
end

private def common_break_next_extent_transfer(
  result : AdamasV2::ParseResult,
  kind : AdamasV2::SyntaxNodeKind,
  expected_span_text : String,
  occurrence : Int32 = 0,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select do |node|
    node.kind == kind && common_break_next_extent_text(result, node.span) == expected_span_text
  end.sort_by(&.span.start_byte)
  matches[occurrence]?.not_nil!
end

describe "Break/Next consumed source extents" do
  it "authenticates adjacent parenthesized tails before prefix loop ends" do
    source = "while ready?\n  break()\nend\nuntil done?\n  next(1)\nend\n"
    result = common_break_next_extent_parse(source, "prefix-loop-tails")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    loops = tree.nodes.select { |node| node.kind.while? || node.kind.until? }.sort_by(&.span.start_byte)
    loops.size.should eq(2)
    transfers = [
      common_break_next_extent_transfer(result, AdamasV2::SyntaxNodeKind::Break, "break"),
      common_break_next_extent_transfer(result, AdamasV2::SyntaxNodeKind::Next, "next(1"),
    ]
    transfers.each_with_index do |transfer, index|
      close_byte = common_break_next_extent_close_byte(result, transfer)
      result.revision.byte_at(close_byte).should eq(')'.ord.to_u8)
      loops[index].span.end_byte.should be > close_byte
      common_break_next_extent_text(result, loops[index].span).should contain(index == 0 ? "break()" : "next(1)")
    end
  end

  it "uses the consumed close when a method body ends at a transfer" do
    source = "class TransferTail\n  def leave : Int32\n    next(1)\n  end\nend\n"
    result = common_break_next_extent_parse(source, "method-tail")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    transfer = common_break_next_extent_transfer(result, AdamasV2::SyntaxNodeKind::Next, "next(1")
    result.revision.byte_at(common_break_next_extent_close_byte(result, transfer)).should eq(')'.ord.to_u8)
    method.end_span.should_not be_nil
    method.end_span.not_nil!.start_byte.should be > transfer.span.end_byte
    common_break_next_extent_text(result, method.span).should contain("next(1)\n  end")
  end

  it "uses physical transfer ends before If branches and Case arms close" do
    source = <<-CRYSTAL
      if ready?
        break()
      else
        next(1)
      end
      case value
      when 1
        break()
      else
        next()
      end
      CRYSTAL
    result = common_break_next_extent_parse(source, "if-and-case-tails")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }
    transfers.size.should eq(4)
    transfers.each do |transfer|
      result.revision.byte_at(common_break_next_extent_close_byte(result, transfer)).should eq(')'.ord.to_u8)
      owner = transfer.span.start_byte < case_node.span.start_byte ? if_node : case_node
      owner.span.end_byte.should be > common_break_next_extent_close_byte(result, transfer)
    end
    common_break_next_extent_text(result, if_node.span).should contain("next(1)")
    common_break_next_extent_text(result, case_node.span).should contain("next()")
  end

  it "uses the consumed transfer end between Begin handler regions" do
    source = <<-CRYSTAL
      class TransferHandlerTail
        def handler : Int32
          begin
            break()
          rescue
            next(1)
          end
        end
      end
      CRYSTAL
    result = common_break_next_extent_parse(source, "begin-handler-tail")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    program_root = tree.resolve(tree.root)
    program_root.span.validate_for!(result.revision)
    program_root.span.start_byte.should eq(0_i64)
    program_root.span.end_byte.should be <= result.revision.byte_size
    handler = tree.nodes.find(&.kind.exception_handler?).not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }.sort_by(&.span.start_byte)
    transfers.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next])
    transfers.each do |transfer|
      close_byte = common_break_next_extent_close_byte(result, transfer)
      result.revision.byte_at(close_byte).should eq(')'.ord.to_u8)
      handler.span.end_byte.should be > close_byte
    end
    common_break_next_extent_text(result, handler.span).should contain("break()\n    rescue")
    common_break_next_extent_text(result, handler.span).should contain("next(1)\n    end")
  end

  it "authenticates consumed transfer ends through operator, logical, and hash-value wrappers" do
    source = "1 + break(2)\ntrue && next(1)\n{\"key\" => break(1)}\n"
    result = common_break_next_extent_parse(source, "expression-wrapper-tails")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }.sort_by(&.span.start_byte)
    transfers.size.should eq(3)
    transfers.each do |transfer|
      result.revision.byte_at(common_break_next_extent_close_byte(result, transfer)).should eq(')'.ord.to_u8)
    end
    plus = tree.nodes.find { |node| node.kind.call? && node.name == "+" }.not_nil!
    logical = tree.nodes.find(&.kind.and?).not_nil!
    hash = tree.nodes.find(&.kind.nonempty_hash_literal?).not_nil!
    tree.resolve(plus.children.last).kind.break?.should be_true
    tree.resolve(logical.children.last).kind.next?.should be_true
    tree.resolve(hash.children.last).kind.break?.should be_true
  end

  it "retains multiline adjacent payload parsing while validating the later separator" do
    source = "break(\n  1\n)\nnext(\n)\n"
    result = common_break_next_extent_parse(source, "multiline-empty-and-valued")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }.sort_by(&.span.start_byte)
    transfers.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next])
    transfers.map(&.children.size).should eq([1, 0])
    transfers.each do |transfer|
      result.revision.byte_at(common_break_next_extent_close_byte(result, transfer)).should eq(')'.ord.to_u8)
    end
  end
end
