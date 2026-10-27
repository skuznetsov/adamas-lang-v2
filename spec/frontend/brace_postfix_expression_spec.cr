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

  it "continues a bound receiver chain when the method selector starts on the next line" do
    control = "class ReceiverDotBreak\n  def identity(receiver : String) : String\n    receiver.to_s\n  end\nend\n"
    control_revision, control_tree = brace_postfix_expression_complete(control, "receiver-dot-same-line")
    control_call = brace_postfix_expression_node(control_revision, control_tree, "Call", "receiver.to_s")
    control_call.name.should eq("to_s")
    control_receiver = control_tree.resolve(control_call.children.first)
    control_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    control_receiver.name.should eq("receiver")

    line_broken = "class ReceiverDotBreak\n  def identity(receiver : String) : String\n    receiver\n      .to_s\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(line_broken, "receiver-dot-next-line")
    call = brace_postfix_expression_node(revision, tree, "Call", "receiver\n      .to_s")
    call.name.should eq("to_s")
    call.children.size.should eq(1)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")
    brace_postfix_expression_text(revision, call.name_span.not_nil!).should eq("to_s")
  end

  it "preserves receiver and member spans across line-break trivia before the dot" do
    cases = {
      {
        "crlf",
        "receiver\r\n      .to_s",
        "receiver\r\n      .to_s",
        "to_s",
        "receiver",
      },
      {
        "inline-comment",
        "receiver # receiver comment\n      .to_s",
        "receiver # receiver comment\n      .to_s",
        "to_s",
        "receiver",
      },
      {
        "blank-comment",
        "receiver\n\n      # comment before the selector\n      .to_s",
        "receiver\n\n      # comment before the selector\n      .to_s",
        "to_s",
        "receiver",
      },
    }

    cases.each do |label, expression, expected_call_text, expected_name, expected_receiver_text|
      source = "class ReceiverDotTrivia\n  def identity(receiver : String) : String\n    #{expression}\n  end\nend\n"
      revision, tree = brace_postfix_expression_complete(source, "receiver-dot-#{label}")
      call = brace_postfix_expression_node(revision, tree, "Call", expected_call_text)
      call.name.should eq(expected_name)
      call.children.size.should eq(1)
      name_span = call.name_span.not_nil!
      brace_postfix_expression_text(revision, name_span).should eq(expected_name)
      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      receiver.name.should eq("receiver")
      brace_postfix_expression_text(revision, receiver.span).should eq(expected_receiver_text)
      call.span.start_byte.should eq(receiver.span.start_byte)
      call.span.end_byte.should eq(name_span.end_byte)
    end
  end

  it "keeps each method name and receiver edge in a multiline receiver chain" do
    source = "class ReceiverDotChain\n  def identity(receiver : String) : String\n    receiver\n      .first\n      .second\n      .third\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "receiver-dot-chain")

    third_text = "receiver\n      .first\n      .second\n      .third"
    third = brace_postfix_expression_node(revision, tree, "Call", third_text)
    third.name.should eq("third")
    brace_postfix_expression_text(revision, third.name_span.not_nil!).should eq("third")

    second_text = "receiver\n      .first\n      .second"
    second = tree.resolve(third.children.first)
    second.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    second.name.should eq("second")
    brace_postfix_expression_text(revision, second.span).should eq(second_text)
    brace_postfix_expression_text(revision, second.name_span.not_nil!).should eq("second")

    first_text = "receiver\n      .first"
    first = tree.resolve(second.children.first)
    first.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    first.name.should eq("first")
    brace_postfix_expression_text(revision, first.span).should eq(first_text)
    brace_postfix_expression_text(revision, first.name_span.not_nil!).should eq("first")

    receiver = tree.resolve(first.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")
    brace_postfix_expression_text(revision, receiver.span).should eq("receiver")
  end

  it "keeps a real validator call chain and postfix-if owner across the line break" do
    call_text = "ReturnWhileOwnershipValidator.new(@revision, @nodes, @root)\n                       .valid_root_callable_owner?(method_index, parents)"
    source = "class LeadingDotProbe\n  def authenticated_method_owner?(method_index, parents)\n    return true if #{call_text}\n\n    false\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "validator-leading-dot")
    call = brace_postfix_expression_node(revision, tree, "Call", call_text)
    call.name.should eq("valid_root_callable_owner?")
    call.children.size.should eq(3)
    brace_postfix_expression_text(revision, call.name_span.not_nil!).should eq("valid_root_callable_owner?")

    receiver_call = tree.resolve(call.children.first)
    receiver_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver_call.name.should eq("new")
    brace_postfix_expression_text(revision, receiver_call.span).should eq(
      "ReturnWhileOwnershipValidator.new(@revision, @nodes, @root)"
    )
    brace_postfix_expression_text(revision, receiver_call.name_span.not_nil!).should eq("new")
    tree.resolve(receiver_call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(call.children[1]).name.should eq("method_index")
    tree.resolve(call.children[2]).name.should eq("parents")
    tree.nodes.any? do |node|
      node.kind.to_s == "If" && node.children.first? == call.ref
    end.should be_true
  end

  it "keeps line breaks before indexes and ordinary newlines as separate expressions" do
    source = "class ReceiverDotBoundaries\n  def separate(receiver : String)\n    receiver.first\n      [0]\n  end\nend\n"
    revision, tree = brace_postfix_expression_complete(source, "receiver-index-after-newline")
    call = brace_postfix_expression_node(revision, tree, "Call", "receiver.first")
    call.name.should eq("first")
    array = brace_postfix_expression_node(revision, tree, "NonemptyArrayLiteral", "[0]")
    array.children.size.should eq(1)
    brace_postfix_expression_text(revision, tree.resolve(array.children.first).span).should eq("0")
    expressions = tree.nodes.find do |node|
      node.kind.to_s == "Expressions" && node.children.size == 2 &&
        node.children[0] == call.ref && node.children[1] == array.ref
    end
    expressions.should_not be_nil

    separate_source = "class ReceiverDotBoundaries\n  def separate(receiver : String)\n    receiver\n      fallback.to_s\n  end\nend\n"
    separate_revision, separate_tree = brace_postfix_expression_complete(separate_source, "receiver-newline-separate")
    receiver = brace_postfix_expression_node(separate_revision, separate_tree, "Var", "receiver")
    fallback = brace_postfix_expression_node(separate_revision, separate_tree, "Call", "fallback.to_s")
    body = separate_tree.nodes.find do |node|
      node.kind.to_s == "Expressions" && node.children.size == 2 &&
        node.children[0] == receiver.ref && node.children[1] == fallback.ref
    end
    body.should_not be_nil
  end

  it "keeps direct shorthand IsA line boundaries while allowing chained IsA suffixes" do
    same_line_source = "class ReceiverDotIsA\n  def direct(values : Array(Int32))\n    values.map(&.is_a?(Int32).to_s)\n  end\nend\n"
    same_revision, same_tree = brace_postfix_expression_complete(same_line_source, "shorthand-direct-isa-same-line")
    same_to_s = same_tree.nodes.select { |node| node.kind.call? && node.name == "to_s" }
    same_to_s.size.should eq(1)
    same_predicate = same_tree.resolve(same_to_s.first.children.first)
    same_predicate.kind.to_s.should eq("IsAPredicate")
    same_tree.resolve(same_predicate.children.first).kind.to_s.should eq("ImplicitBlockReceiver")
    brace_postfix_expression_text(same_revision, same_to_s.first.name_span.not_nil!).should eq("to_s")

    { {"lf", "\n"}, {"crlf", "\r\n"} }.each do |label, newline|
      source = "class ReceiverDotIsA#{newline}  def chained(selection : Selection)#{newline}    selection.try(&.result.is_a?(Int32)#{newline}      .to_s)#{newline}  end#{newline}end#{newline}"
      revision, tree = brace_postfix_expression_complete(source, "shorthand-chained-isa-#{label}")
      to_s_nodes = tree.nodes.select { |node| node.kind.call? && node.name == "to_s" }
      to_s_nodes.size.should eq(1)
      to_s = to_s_nodes.first
      to_s.children.size.should eq(1)
      predicate = tree.resolve(to_s.children.first)
      predicate.kind.to_s.should eq("IsAPredicate")
      predicate.children.size.should eq(2)
      receiver = tree.resolve(predicate.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      receiver.name.should eq("result")
      tree.resolve(receiver.children.first).kind.to_s.should eq("ImplicitBlockReceiver")
      brace_postfix_expression_text(revision, to_s.name_span.not_nil!).should eq("to_s")
      brace_postfix_expression_text(revision, to_s.span).should eq(
        ".result.is_a?(Int32)#{newline}      .to_s"
      )
    end
  end

  it "keeps typed literal and shorthand suffix guards when a dot starts a later line" do
    {
      {"typed-hash", "{} of Int32 => String\n      .to_s"},
      {"typed-array", "[] of Int32\n      .to_s"},
      {"shorthand-is-a-suffix", "values.map(&.is_a?(Int32)\n      .to_s)"},
    }.each do |label, expression|
      source = "class ReceiverDotGuard\n  def guarded(values : Array(Int32))\n    #{expression}\n  end\nend\n"
      brace_postfix_expression_not_published(source, "receiver-dot-guard-#{label}")
    end

    crlf_source = "class ReceiverDotGuard\r\n  def guarded(values : Array(Int32))\r\n    values.map(&.is_a?(Int32)\r\n      .to_s)\r\n  end\r\nend\r\n"
    brace_postfix_expression_not_published(crlf_source, "receiver-dot-guard-shorthand-is-a-suffix-crlf")
  end

  it "does not publish a leading, semicolon-separated, or nameless dot" do
    {
      {"no-receiver", "class ReceiverDotMalformed\n  def malformed\n    .second\n  end\nend\n"},
      {"semicolon-boundary", "class ReceiverDotMalformed\n  def malformed(receiver : String)\n    receiver; .to_s\n  end\nend\n"},
      {"missing-name", "class ReceiverDotMalformed\n  def malformed(receiver : String)\n    receiver\n      .\n  end\nend\n"},
    }.each do |label, source|
      brace_postfix_expression_not_published(source, "receiver-dot-malformed-#{label}")
    end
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
