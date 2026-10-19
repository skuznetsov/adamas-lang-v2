require "../spec_helper"

private def brace_postfix_expression_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("brace-postfix-expression-spec", "mem://brace-postfix-expression/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def brace_postfix_expression_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def brace_postfix_expression_complete(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree}
  revision, result = brace_postfix_expression_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  tree = result.tree.not_nil!
  tree.nodes.each { |node| node.span.validate_for!(revision) }
  {revision, tree}
end

private def brace_postfix_expression_node(
  revision : AdamasV2::SourceRevision,
  tree : AdamasV2::SyntaxTree,
  kind : String,
  source_text : String,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind.to_s == kind && brace_postfix_expression_text(revision, node.span) == source_text
  end
  matches.size.should eq(1), "expected one #{kind} spanning #{source_text.inspect}"
  matches.first
end

private def brace_postfix_expression_not_published(source : String, label : String) : Nil
  _revision, result = brace_postfix_expression_parse(source, label)
  result.status.complete?.should be_false, "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
end

describe "shared brace call-block postfix expressions" do
  it "composes a bare method expression with logical OR" do
    source = "class BracePostfixCandidate\n  def expression\n    value.try { |v| v.valid? } || false\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "bare-method-or")
    or_node = brace_postfix_expression_node(revision, tree, "Or", "value.try { |v| v.valid? } || false")
    or_node.children.size.should eq(2)

    call_block = tree.resolve(or_node.children.first)
    call_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, call_block.span).should eq("value.try { |v| v.valid? }")
    bool = tree.resolve(or_node.children.last)
    bool.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    brace_postfix_expression_text(revision, bool.span).should eq("false")
  end

  it "keeps the whole mixed OR/AND expression under a direct assignment RHS" do
    source = "class BracePostfixCandidate\n  def assignment(value : Value, guard : Bool) : Bool\n    result = value.try { |v| v.valid? } || false && guard\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "assignment-or-and")
    assign = tree.nodes.find(&.kind.assign?).not_nil!
    assign.children.size.should eq(2)
    brace_postfix_expression_text(revision, assign.span).should eq(
      "result = value.try { |v| v.valid? } || false && guard"
    )

    target = tree.resolve(assign.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("result")
    rhs = tree.resolve(assign.children.last)
    rhs.kind.to_s.should eq("Or")
    brace_postfix_expression_text(revision, rhs.span).should eq("value.try { |v| v.valid? } || false && guard")
    rhs.children.size.should eq(2)

    call_block = tree.resolve(rhs.children.first)
    call_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, call_block.span).should eq("value.try { |v| v.valid? }")
    and_node = tree.resolve(rhs.children.last)
    and_node.kind.to_s.should eq("And")
    and_node.children.size.should eq(2)
    brace_postfix_expression_text(revision, and_node.span).should eq("false && guard")
    tree.resolve(and_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    guard = tree.resolve(and_node.children.last)
    guard.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    guard.name.should eq("guard")
  end

  it "composes an assignment RHS call-block with logical OR" do
    source = "class BracePostfixCandidate\n  def assignment\n    result = values.last?.try { |v| v.span.end_byte } || fallback.span.end_byte\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "assignment-or")
    assign = tree.nodes.find(&.kind.assign?).not_nil!
    assign.children.size.should eq(2)
    target = tree.resolve(assign.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    brace_postfix_expression_text(revision, target.span).should eq("result")
    rhs = tree.resolve(assign.children.last)
    rhs.kind.to_s.should eq("Or")
    rhs.children.size.should eq(2)
    call_block = tree.resolve(rhs.children.first)
    call_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, call_block.span).should eq("values.last?.try { |v| v.span.end_byte }")
    brace_postfix_expression_text(revision, assign.span).should eq(
      "result = values.last?.try { |v| v.span.end_byte } || fallback.span.end_byte"
    )
  end

  it "retains a full receiver chain under the attached brace block" do
    source = "class BracePostfixCandidate\n  def receiver_chain\n    image.slots.each { |slot| slot.view(identity) }\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "receiver-chain")
    wrapper = brace_postfix_expression_node(
      revision,
      tree,
      "CallWithBlock",
      "image.slots.each { |slot| slot.view(identity) }"
    )
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("each")
    brace_postfix_expression_text(revision, call.span).should eq("image.slots.each")
    chain = tree.resolve(call.children.first)
    chain.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    chain.name.should eq("slots")
    brace_postfix_expression_text(revision, chain.span).should eq("image.slots")
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    brace_postfix_expression_text(revision, block.end_span.not_nil!).should eq("}")
  end

  it "uses the call-block as a direct assignment RHS without another operator" do
    source = "class BracePostfixCandidate\n  def assignment\n    result = value.try { |v| v.valid? }\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "assignment-direct")
    assign = tree.nodes.find(&.kind.assign?).not_nil!
    assign.children.size.should eq(2)
    brace_postfix_expression_text(revision, assign.span).should eq("result = value.try { |v| v.valid? }")
    rhs = tree.resolve(assign.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, rhs.span).should eq("value.try { |v| v.valid? }")
  end

  it "continues postfix receiver dispatch from the attached call-block" do
    source = "class BracePostfixReceiver\n  def identity_after(value : Value) : Value\n    value.try { |v| v }.identity\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "postfix-identity")
    identity = brace_postfix_expression_node(revision, tree, "Call", "value.try { |v| v }.identity")
    identity.name.should eq("identity")
    identity.children.size.should eq(1)
    receiver = tree.resolve(identity.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, receiver.span).should eq("value.try { |v| v }")
  end

  it "continues a binary operator from the attached call-block" do
    source = "class BracePostfixReceiver\n  def add_offset(value : Value, offset : Int32) : Int32\n    value.try { |v| v.span.end_byte } + offset\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "postfix-add")
    plus = brace_postfix_expression_node(
      revision,
      tree,
      "Call",
      "value.try { |v| v.span.end_byte } + offset"
    )
    plus.call_form.should eq(AdamasV2::CallForm::Operator)
    plus.name.should eq("+")
    plus.children.size.should eq(2)
    receiver = tree.resolve(plus.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, receiver.span).should eq("value.try { |v| v.span.end_byte }")
    offset = tree.resolve(plus.children.last)
    offset.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    offset.name.should eq("offset")
    brace_postfix_expression_text(revision, plus.span).should eq(
      "value.try { |v| v.span.end_byte } + offset"
    )
  end

  it "keeps a parenthesized call-block argument under its receiver call" do
    source = "class BracePostfixReceiver\n  def consume_nested(receiver : Receiver, value : Value)\n    receiver.consume((value.try { |v| v.identity }))\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "nested-parenthesized-receiver-argument")
    consume = brace_postfix_expression_node(revision, tree, "Call", "receiver.consume((value.try { |v| v.identity }))")
    consume.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    consume.name.should eq("consume")
    consume.children.size.should eq(2)
    receiver = tree.resolve(consume.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")
    arguments = tree.resolve(consume.children.last)
    arguments.kind.to_s.should eq("ExpressionsParen")
    brace_postfix_expression_text(revision, arguments.span).should eq("(value.try { |v| v.identity })")
    arguments.children.size.should eq(1)
    call_block = tree.resolve(arguments.children.first)
    call_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    brace_postfix_expression_text(revision, call_block.span).should eq("value.try { |v| v.identity }")
    block = tree.resolve(call_block.children.last)
    brace_postfix_expression_text(revision, block.end_span.not_nil!).should eq("}")
  end

  it "does not publish an OR across LF or CRLF before the operator" do
    cases = {
      {
        "comment-lf",
        "class BracePostfixLineBreak\n  def line_break(value : Value) : Bool\n    value.try { |v| v.valid? } # trailing brace-block comment\n      || false\n  end\nend\n",
      },
      {
        "crlf",
        "class BracePostfixLineBreak\r\n  def line_break(value : Value) : Bool\r\n    value.try { |v| v.valid? }\r\n      || false\r\n  end\r\nend\r\n",
      },
    }

    cases.each do |label, source|
      brace_postfix_expression_not_published(source, label)
    end
  end

  it "ignores braces inside a block string and keeps the source closing brace" do
    source = "class BracePostfixString\n  def string_body(value : Value) : String\n    value.try { |v| \"} { not block delimiters\" } || \"{}\"\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "braces-in-string")
    or_node = brace_postfix_expression_node(
      revision,
      tree,
      "Or",
      "value.try { |v| \"} { not block delimiters\" } || \"{}\""
    )
    call_block = tree.resolve(or_node.children.first)
    block = tree.resolve(call_block.children.last)
    brace_postfix_expression_text(revision, block.end_span.not_nil!).should eq("}")
    brace_postfix_expression_text(revision, block.span).should eq("{ |v| \"} { not block delimiters\" }")
    strings = tree.nodes.select { |node| node.kind.to_s == "StringLiteral" }
    strings.map { |node| brace_postfix_expression_text(revision, node.span) }.should contain("\"} { not block delimiters\"")
    strings.map { |node| brace_postfix_expression_text(revision, node.span) }.should contain("\"{}\"")
  end

  it "keeps tuple and typed-hash braces in their literal slots" do
    source = "class BracePostfixLiterals\n  def tuple\n    {1, 2}\n  end\n  def typed_hash\n    {} of Int32 => String\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "tuple-hash-controls")
    tuple = brace_postfix_expression_node(revision, tree, "TupleLiteral", "{1, 2}")
    tuple.children.size.should eq(2)
    brace_postfix_expression_node(revision, tree, "HashLiteral", "{} of Int32 => String").children.size.should eq(2)
    tree.nodes.none? { |node| node.kind.call_with_block? }.should be_true
  end

  it "does not publish malformed close, adjacent-call, and empty-header layouts" do
    sources = {
      {"missing-close", "class BracePostfixMalformed\n  def missing(value : Value)\n    value.try { |v| v.valid?\n  end\nend\n"},
      {"mismatched-close", "class BracePostfixMalformed\n  def mismatched(value : Value)\n    value.try { |v| v.valid? ) }\n  end\nend\n"},
      {"adjacent-call", "class BracePostfixMalformed\n  def adjacent(value : Value)\n    value.try { |v| v.valid? } fallback()\n  end\nend\n"},
      {"empty-header", "class BracePostfixMalformed\n  def empty_header\n    call() { || 1 }\n  end\nend\n"},
    }
    sources.each do |label, source|
      brace_postfix_expression_not_published(source, label)
    end
  end
end
