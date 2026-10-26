require "../spec_helper"

private def index_write_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("indexed-write", "mem://indexed-write/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def index_write_method(body : String) : String
  "class IndexWriteSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    #{body}\n  end\nend\n"
end

private def index_write_range_method(body : String) : String
  "class IndexWriteRangeSpec\n  def write(items : Array(Int32), lower : Int32, upper : Int32, value : Int32) : Int32\n    #{body}\n  end\nend\n"
end

private def index_write_expect_unsupported(source : String, label : String) : Nil
  result = index_write_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  result.tree.should be_nil, "#{label}: an unsupported source published a partial tree"
  result.root.should be_nil, "#{label}: an unsupported source published a root"
end

private def index_write_expect_rejected_at(source : String, label : String, marker : String) : Nil
  result = index_write_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  issue = result.issue.not_nil!
  result.tree.should be_nil, "#{label}: rejected source published a partial tree"
  result.root.should be_nil, "#{label}: rejected source published a root"

  marker_start = source.index(marker).not_nil!.to_i64
  issue_span = issue.range.as(AdamasV2::SourceSpan)
  issue_span.validate_for!(result.revision)
  issue_span.start_byte.should eq(marker_start), "#{label}: expected '#{marker}' at byte #{marker_start}, got [#{issue_span.start_byte}, #{issue_span.end_byte}) for #{issue.message}"
  issue_span.end_byte.should eq(marker_start + marker.bytesize), "#{label}: expected '#{marker}' span, got [#{issue_span.start_byte}, #{issue_span.end_byte}) for #{issue.message}"
end

private def index_write_expect_unpublished(source : String, label : String) : Nil
  result = index_write_parse(source)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label} unexpectedly parsed completely"
  result.issue.should_not be_nil, "#{label} returned no parse issue"
  result.tree.should be_nil, "#{label} published a partial tree"
  result.root.should be_nil, "#{label} published a root"
end

private def index_write_node(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.index_write?) == true
  end.not_nil!
end

private def index_write_text(revision : AdamasV2::SourceRevision, node : AdamasV2::SyntaxNode) : String
  index_write_span_text(revision, node.span)
end

private def index_write_span_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def index_write_copy_node(
  node : AdamasV2::SyntaxNode,
  *,
  children : Array(AdamasV2::NodeRef),
  integer_literal : AdamasV2::IntegerLiteralPayload?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    integer_literal,
    node.block_parameters,
    node.header_span
  )
end

describe "source-owned indexed writes" do
  it "preserves indexed writes across complete trivia after the assignment token" do
    rhs_layouts = [
      {"newline", "items[0] =\n      value"},
      {"comment and newline", "items[0] = # RHS follows\n      value"},
      {"CRLF", "items[0] =\r\n      value"},
    ]

    rhs_layouts.each do |label, body|
      source = index_write_method(body)
      result = index_write_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      write = index_write_node(tree)
      write.call_form.should eq(AdamasV2::CallForm::IndexWrite), label
      write.children.size.should eq(3), label
      tree.resolve(write.children[0]).name.should eq("items"), label
      tree.resolve(write.children[1]).value.should eq("0"), label
      rhs = tree.resolve(write.children[2])
      rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      rhs.name.should eq("value"), label
      index_write_text(result.revision, write).should eq(body), label
    end
  end

  it "preserves the tuple-indexed instance-variable write with a receiver-call RHS" do
    source = "class IndexWriteTupleInstanceVariableSpec\n  def write(opening, token)\n    @annotation_definition_ends[{opening.start_byte, opening.end_byte}] =\n      SourceSpan.new(@revision, token.start_byte, token.end_byte)\n  end\nend\n"
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    write = index_write_node(tree)
    write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
    children = write.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(3)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    children[0].name.should eq("@annotation_definition_ends")
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    index_parts = children[1].children.map { |ref| tree.resolve(ref) }
    index_parts.map(&.name).should eq(["start_byte", "end_byte"])
    index_parts.each { |part| part.kind.call?.should be_true }
    children[2].kind.call?.should be_true
    children[2].name.should eq("new")
    index_write_text(result.revision, write).should eq(
      "@annotation_definition_ends[{opening.start_byte, opening.end_byte}] =\n      SourceSpan.new(@revision, token.start_byte, token.end_byte)"
    )
  end

  it "does not publish indexed writes when assignment trivia is not followed by an RHS" do
    index_write_expect_unpublished(
      index_write_method("items[0] =\n"),
      "missing indexed-write RHS"
    )
    index_write_expect_unpublished(
      index_write_method("items[0] =; value"),
      "semicolon after indexed-write assignment token"
    )
  end

  it "parses a direct method-body assignment without publishing an index-read parent" do
    source = index_write_method("items[0] = value")
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      write = tree.nodes.find! { |node| node.kind.call? && node.name == "[]=" }
      write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
      write.name.should eq("[]=")
      children = write.children.map { |ref| tree.resolve(ref) }
      children.size.should eq(3)
      children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      children[0].name.should eq("items")
      children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      children[1].value.should eq("0")
      children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      children[2].name.should eq("value")
      name_span = write.name_span.not_nil!
      name_span.validate_for!(result.revision)
      name_span.start_byte.should eq(name_span.end_byte)
      bracket_offset = source.index("items[0] = value").not_nil!.to_i64 + "items".bytesize
      name_span.start_byte.should eq(bracket_offset)
      write.span.start_byte.should eq(source.index("items[0] = value").not_nil!.to_i64)
      write.span.end_byte.should eq(write.span.start_byte + "items[0] = value".bytesize)
      tree.nodes.none? { |node| node.call_form.try(&.index_read?) == true }.should be_true
    end
  end

  it "parses sibling indexed writes through the shared statement grammar" do
    source = index_write_method("items[0] = value\n    items[1] = value")
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      writes = tree.nodes.select { |node| node.kind.call? && node.name == "[]=" }
      writes.size.should eq(2)
      writes.each { |write| write.children.size.should eq(3) }
      writes.each { |write| write.call_form.try(&.to_s).should eq("IndexWrite") }
    end
  end

  it "parses a method-local receiver call-block assignment with a bound block name" do
    source = "class IndexWriteBlockSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    items.each do |index|\n      items[index] = value\n    end\n    value\n  end\nend\n"
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      write = tree.nodes.find! { |node| node.kind.call? && node.name == "[]=" }
      write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
      children = write.children.map { |ref| tree.resolve(ref) }
      children.size.should eq(3)
      children[0].name.should eq("items")
      children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      children[1].name.should eq("index")
      children[2].name.should eq("value")
      block = tree.nodes.find!(&.kind.block?)
      block.block_parameters.map(&.name).should eq(["index"])
      tree.nodes.none? { |node| node.call_form.try(&.index_read?) == true }.should be_true
    end
  end

  it "rejects an IndexWrite carrying an integer-literal payload" do
    parsed = index_write_parse(index_write_method("items[0] = value"))
    tree = parsed.tree.not_nil!
    nodes = tree.nodes
    write_index = nodes.index! { |node| node.kind.call? && node.call_form.try(&.index_write?) == true }
    write = nodes[write_index]
    payload = AdamasV2::IntegerLiteralPayload.new("0", 0_i64, AdamasV2::IntegerLiteralKind::Decimal)
    nodes[write_index] = index_write_copy_node(write, children: write.children, integer_literal: payload)

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
  end

  it "parses sibling indexed writes inside an existing callback body" do
    source = "class IndexWriteBlockSequenceSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    items.each do |index|\n      items[index] = value\n      items[0] = value\n    end\n    value\n  end\nend\n"
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      writes = tree.nodes.select { |node| node.kind.call? && node.name == "[]=" }
      writes.size.should eq(2)
      writes.each { |write| write.children.size.should eq(3) }
      writes.each { |write| write.call_form.try(&.to_s).should eq("IndexWrite") }
    end
  end

  it "rejects an indexed assignment target after an ungrouped operator" do
    index_write_expect_rejected_at(
      index_write_method("items[0] + items[1] = value"),
      "ungrouped operator before indexed assignment",
      "="
    )
  end

  it "rejects grouped indexed and binary assignment targets" do
    {
      {"grouped index target", "(items[0]) = value"},
      {"grouped binary target", "(items[0] + items[1]) = value"},
    }.each do |label, body|
      index_write_expect_rejected_at(index_write_method(body), label, "=")
    end
  end

  it "preserves right-associative indexed assignment without publishing an index-read intermediate" do
    source = index_write_method("items[0] = items[1] = value")
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      writes = tree.nodes.select { |node| node.kind.call? && node.call_form.try(&.index_write?) == true }
      writes.size.should eq(2)
      outer = writes.find { |node| node.span.start_byte == source.index("items[0] =").not_nil!.to_i64 }.not_nil!
      inner = writes.find { |node| node.span.start_byte == source.index("items[1] =").not_nil!.to_i64 }.not_nil!
      outer.children.size.should eq(3)
      inner.children.size.should eq(3)
      tree.resolve(outer.children[0]).name.should eq("items")
      tree.resolve(outer.children[1]).value.should eq("0")
      tree.resolve(outer.children[2]).ref.should eq(inner.ref)
      tree.resolve(inner.children[0]).name.should eq("items")
      tree.resolve(inner.children[1]).value.should eq("1")
      tree.resolve(inner.children[2]).name.should eq("value")
      index_write_text(result.revision, outer).should eq("items[0] = items[1] = value")
      index_write_text(result.revision, inner).should eq("items[1] = value")
      tree.nodes.none? { |node| node.call_form.try(&.index_read?) == true }.should be_true
    end
  end

  it "keeps a grouped assignment operand distinct from its indexed target" do
    source = index_write_method("items[0] + (items[1] = value)")
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      write = index_write_node(tree)
      operator = tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.operator?) == true && node.name == "+" }.not_nil!
      grouped = tree.nodes.find(&.kind.expressions_paren?).not_nil!
      write.span.start_byte.should eq(source.index("items[1] = value").not_nil!.to_i64)
      tree.resolve(operator.children.last).ref.should eq(grouped.ref)
      tree.resolve(grouped.children.first).ref.should eq(write.ref)
      index_write_text(result.revision, write).should eq("items[1] = value")
      reads = tree.nodes.select { |node| node.call_form.try(&.index_read?) == true }
      reads.size.should eq(1)
      index_write_text(result.revision, reads.first).should eq("items[0]")
      index_write_text(result.revision, grouped).should eq("(items[1] = value)")
    end
  end

  it "wraps a completed indexed assignment in its postfix If control" do
    source = index_write_method("items[0] = value if true")
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      write = index_write_node(tree)
      postfix = tree.nodes.find do |node|
        node.kind.if? && node.children.size == 3 && node.children[1] == write.ref
      end.not_nil!
      tree.resolve(postfix.children[0]).kind.bool_literal?.should be_true
      tree.resolve(postfix.children[2]).kind.nop?.should be_true
      index_write_text(result.revision, postfix).should eq("items[0] = value if true")
    end
  end

  it "admits exclusive ranges in indexed plain-assignment targets" do
    result = index_write_parse(index_write_range_method("items[lower...upper] = value"))
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    range = tree.nodes.find(&.kind.range_literal?).not_nil!
    range.value.should eq("...")
    endpoints = range.children.map { |ref| tree.resolve(ref) }
    endpoints.size.should eq(2)
    endpoints[0].name.should eq("lower")
    endpoints[1].name.should eq("upper")
  end

  it "publishes scalar and range indexed compound targets as ordered OpAssign children" do
    {
      {index_write_method("items[0] += value"), "items[0] += value", "0", "scalar-index"},
      {index_write_range_method("items[lower...upper] += value"), "items[lower...upper] += value", "lower...upper", "range-index"},
    }.each do |source, expression, index_source, label|
      result = index_write_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.issue.should be_nil
      tree = result.tree.not_nil!
      assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
      assignment.name.should eq("+")
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      target.name.should eq("[]")
      target.call_form.should eq(AdamasV2::CallForm::IndexRead)
      target.children.size.should eq(2)
      tree.resolve(target.children.first).name.should eq("items")
      index = tree.resolve(target.children.last)
      if index_source == "lower...upper"
        index.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
      else
        index.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        index.value.should eq("0")
      end
      index_write_text(result.revision, target).should eq("items[#{index_source}]")
      value = tree.resolve(assignment.children.last)
      value.name.should eq("value")
      index_write_text(result.revision, assignment).should eq(expression)
      operator_span = assignment.name_span.not_nil!
      operator_span.validate_for!(result.revision)
      String.new(result.revision.bytes[operator_span.start_byte.to_i...operator_span.end_byte.to_i]).should eq("+=")
      if index.kind.range_literal?
        index.value.should eq("...")
        index.children.size.should eq(2)
        tree.resolve(index.children.first).name.should eq("lower")
        tree.resolve(index.children.last).name.should eq("upper")
      end
    end
  end

  it "admits an indexed assignment in an existing visibility-wrapped method body" do
    source = "class IndexWritePrivateSpec\n  private def write(items : Array(Int32), value : Int32) : Int32\n    items[0] = value\n  end\nend\n"
    result = index_write_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    if tree = result.tree
      write = index_write_node(tree)
      wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children.includes?(tree.nodes.find(&.kind.method_def?).not_nil!.ref) }.not_nil!
      wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
      wrapper.children.size.should eq(1)
      tree.resolve(wrapper.children.first).kind.method_def?.should be_true
      index_write_text(result.revision, write).should eq("items[0] = value")
    end
  end

  it "does not attach a call block to an indexed-write result" do
    source = "class IndexWriteCallBlockSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    items[0] = value do |index|\n      index\n    end\n  end\nend\n"
    index_write_expect_unsupported(source, "call block attached to indexed-write result")
  end

  it "keeps an indexed write inside its callback when the call block has a postfix modifier" do
    source = "class IndexWriteWrappedBlockSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    items.each do |index|\n      items[0] = index\n    end if true\n    value\n  end\nend\n"
    result = index_write_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && node.end_span.nil? }.not_nil!
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    index_write_text(result.revision, condition).should eq("true")

    callback = tree.resolve(control.children[1])
    callback.kind.call_with_block?.should be_true
    call = tree.resolve(callback.children[0])
    call.name.should eq("each")
    block = tree.resolve(callback.children[1])
    block.block_parameters.map(&.name).should eq(["index"])
    block.header_span.should_not be_nil
    index_write_span_text(result.revision, block.header_span.not_nil!).should eq("|index|")
    block.end_span.should_not be_nil
    index_write_span_text(result.revision, block.end_span.not_nil!).should eq("end")

    write = index_write_node(tree)
    block.children.should contain(write.ref)
    index_write_text(result.revision, write).should eq("items[0] = index")
    write.children.size.should eq(3)
    tree.resolve(write.children[0]).name.should eq("items")
    tree.resolve(write.children[1]).value.should eq("0")
    rhs = tree.resolve(write.children[2])
    rhs.kind.var?.should be_true
    rhs.name.should eq("index")
    tree.resolve(control.children[2]).kind.nop?.should be_true
  end

  it "uses the shared assignment production in measured expression and body positions" do
    admitted_controls = {
      {"function body", "def write(items : Int32, value : Int32) : Int32\n  0\nend\n"},
      {"self receiver method", "class IndexWriteSelfReceiverControlSpec\n  def self.write(items : Int32, value : Int32) : Int32\n    0\n  end\nend\n"},
    }
    admitted_controls.each do |entry|
      result = index_write_parse(entry[1])
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry[0]} control: #{result.issue.try(&.message)}"
      result.tree.should_not be_nil, "#{entry[0]} control did not publish a tree"
    end

    positive_cases = [
      {"local RHS", index_write_method("result = items[0] = value"), "items[0] = value"},
      {"parenthesized call argument", index_write_method("consume(items[0] = value)"), "items[0] = value"},
      {"index argument", index_write_method("items[index = 0] = value"), "items[index = 0] = value"},
      {"if body", index_write_method("if true\n      items[0] = value\n    else\n      value\n    end"), "items[0] = value"},
      {"receiver-free function body", "def write(items : Int32, value : Int32) : Int32\n  items[0] = value\nend\n", "items[0] = value"},
      {"self receiver method body", "class IndexWriteSelfReceiverSpec\n  def self.write(items : Int32, value : Int32) : Int32\n    items[0] = value\n  end\nend\n", "items[0] = value"},
    ]

    positive_cases.each do |label, source, expected_write|
      result = index_write_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      if tree = result.tree
        write = index_write_node(tree)
        index_write_text(result.revision, write).should eq(expected_write), label

        case label
        when "local RHS"
          local = tree.nodes.find do |node|
            node.kind.assign? && tree.resolve(node.children.first).kind.var? &&
              tree.resolve(node.children.first).name == "result"
          end.not_nil!
          tree.resolve(local.children.last).ref.should eq(write.ref)
        when "parenthesized call argument"
          consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
          consume.children.should contain(write.ref)
        when "index argument"
          target = tree.resolve(write.children[1])
          target.kind.assign?.should be_true
          tree.resolve(target.children.first).name.should eq("index")
          tree.resolve(target.children.last).value.should eq("0")
        when "if body"
          conditional = tree.nodes.find do |node|
            node.kind.if? && node.children.size == 3 && node.children[1] == write.ref
          end
          conditional.should_not be_nil
        when "receiver-free function body"
          function_body = tree.nodes.find(&.kind.function_body?).not_nil!
          function_body.children.should contain(write.ref)
        when "self receiver method body"
          method_body = tree.nodes.find(&.kind.method_body?).not_nil!
          method_body.children.should contain(write.ref)
        end
      end
    end
  end
end
