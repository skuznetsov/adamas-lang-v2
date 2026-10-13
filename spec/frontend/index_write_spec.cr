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

private def index_write_expect_unsupported_at(source : String, label : String, marker : String) : Nil
  result = index_write_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  result.tree.should be_nil, "#{label}: an unsupported source published a partial tree"
  result.root.should be_nil, "#{label}: an unsupported source published a root"

  marker_start = source.index(marker).not_nil!.to_i64
  assignment_start = marker_start + "items[0] ".bytesize.to_i64
  issue_span = issue.range.as(AdamasV2::SourceSpan)
  issue_span.validate_for!(result.revision)
  issue_span.start_byte.should eq(assignment_start), "#{label}: expected '=' at byte #{assignment_start}, got [#{issue_span.start_byte}, #{issue_span.end_byte}) for #{issue.message}"
  issue_span.end_byte.should eq(assignment_start + 1), "#{label}: expected one-byte '=' span, got [#{issue_span.start_byte}, #{issue_span.end_byte}) for #{issue.message}"
end

private def index_write_expect_unsupported_suffix(source : String, label : String, suffix_marker : String) : Nil
  result = index_write_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  result.tree.should be_nil, "#{label}: an unsupported source published a partial tree"
  result.root.should be_nil, "#{label}: an unsupported source published a root"

  suffix_start = source.index(suffix_marker).not_nil!.to_i64
  issue_span = issue.range.as(AdamasV2::SourceSpan)
  issue_span.validate_for!(result.revision)
  issue.message.should eq("source suffix is outside the parser slice"), label
  issue_span.start_byte.should eq(suffix_start), "#{label}: expected unsupported suffix at byte #{suffix_start}, got [#{issue_span.start_byte}, #{issue_span.end_byte})"
  issue_span.end_byte.should eq(source.bytesize), "#{label}: expected unsupported suffix through EOF, got [#{issue_span.start_byte}, #{issue_span.end_byte})"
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

module AdamasV2
  def self.validate_index_write_ownership_for_spec!(nodes : Array(SyntaxNode)) : Nil
    parents = Array(Int32).new(nodes.size, -1)
    nodes.each_with_index do |node, parent_index|
      node.children.each do |child|
        child_index = child.index.to_i32
        parents[child_index] = parent_index.to_i32
      end
    end
    IndexWriteOwnershipValidator.new(nodes, parents).validate_ownership!
  end
end

describe "source-owned indexed writes" do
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

  it "grants a fresh indexed-write permission to each direct statement" do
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

  it "rejects a forged receiver-bearing method owner independently of parser admission" do
    parsed = index_write_parse(index_write_method("items[0] = value"))
    tree = parsed.tree.not_nil!
    nodes = tree.nodes
    method_index = nodes.index! { |node| node.kind.method_def? }
    method = nodes[method_index]
    receiver_ref = AdamasV2::NodeRef.new(tree.arena_id, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      receiver_ref,
      AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
      method.span,
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )
    nodes[method_index] = index_write_copy_node(
      method,
      children: [receiver_ref] + method.children,
      integer_literal: method.integer_literal
    )

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_index_write_ownership_for_spec!(nodes)
    end
    error.message.not_nil!.should contain("receiver-free")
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

  it "grants a fresh indexed-write permission to each direct statement in one block" do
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

  it "does not leak statement permission into an operator operand" do
    index_write_expect_unsupported(
      index_write_method("items[0] + items[1] = value"),
      "indexed write as an operator operand"
    )
  end

  it "does not leak statement permission into the assignment RHS" do
    index_write_expect_unsupported(
      index_write_method("items[0] = items[1] = value"),
      "chained indexed assignment in the RHS"
    )
  end

  it "does not treat a parenthesized indexed assignment as a direct statement" do
    index_write_expect_unsupported(
      index_write_method("(items[0] = value)"),
      "parenthesized indexed assignment"
    )
  end

  it "does not admit an indexed write as a postfix modifier operand" do
    index_write_expect_unsupported(
      index_write_method("items[0] = value if true"),
      "indexed write under a postfix modifier"
    )
  end

  it "keeps exclusive ranges out of indexed assignment and op-assignment targets" do
    {
      {"range indexed assignment", "items[lower...upper] = value"},
      {"range indexed op-assignment", "items[lower...upper] += value"},
    }.each do |label, body|
      result = index_write_parse(index_write_range_method(body))
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label} unexpectedly parsed"
      result.tree.should be_nil, "#{label} published a partial tree"
      result.root.should be_nil, "#{label} published a root"
      result.issue.should_not be_nil, "#{label} did not report a refusal"
    end
  end

  it "keeps visibility-wrapped method bodies outside the write owner corridor" do
    source = "class IndexWritePrivateSpec\n  private def write(items : Array(Int32), value : Int32) : Int32\n    items[0] = value\n  end\nend\n"
    index_write_expect_unsupported(source, "visibility-wrapped method indexed write")
  end

  it "does not attach a call block to an indexed-write result" do
    source = "class IndexWriteCallBlockSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    items[0] = value do |index|\n      index\n    end\n  end\nend\n"
    index_write_expect_unsupported(source, "call block attached to indexed-write result")
  end

  it "does not admit a write inside a call block wrapped by a postfix modifier" do
    source = "class IndexWriteWrappedBlockSpec\n  def write(items : Array(Int32), value : Int32) : Int32\n    items.each do |index|\n      items[0] = index\n    end if true\n    value\n  end\nend\n"
    index_write_expect_unsupported(source, "call-block write under a postfix modifier")
  end

  it "keeps write permission out of nested expressions, control slots, and other owners" do
    admitted_controls = {
      {"function body", "def write(items : Int32, value : Int32) : Int32\n  0\nend\n"},
      {"self receiver method", "class IndexWriteSelfReceiverControlSpec\n  def self.write(items : Int32, value : Int32) : Int32\n    0\n  end\nend\n"},
    }
    admitted_controls.each do |entry|
      result = index_write_parse(entry[1])
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry[0]} control: #{result.issue.try(&.message)}"
      result.tree.should_not be_nil, "#{entry[0]} control did not publish a tree"
    end

    cases = [
      {"local assignment RHS", index_write_method("result = items[0] = value")},
      {"call argument", index_write_method("consume(items[0] = value)")},
      {"if condition", index_write_method("if items[0] = value\n      value\n    else\n      value\n    end")},
      {"if body", index_write_method("if true\n      items[0] = value\n    else\n      value\n    end")},
      {"while condition", index_write_method("while items[0] = value\n      value\n    end")},
      {"while body", index_write_method("while true\n      items[0] = value\n    end")},
      {"deeper call block", index_write_method("items.each do |outer|\n      items.each do |inner|\n        items[inner] = value\n      end\n    end")},
      {"top-level statement", "items[0] = value\n"},
    ]

    cases.each do |entry|
      index_write_expect_unsupported(entry[1], entry[0])
    end

    index_write_expect_unsupported_suffix(
      "def write(items : Int32, value : Int32) : Int32\n  items[0] = value\nend\n",
      "receiver-free function body lacks indexed postfix grammar",
      "[0] = value"
    )
    index_write_expect_unsupported_at(
      "class IndexWriteSelfReceiverSpec\n  def self.write(items : Int32, value : Int32) : Int32\n    items[0] = value\n  end\nend\n",
      "self receiver method",
      "items[0] = value"
    )
  end
end
