require "../spec_helper"

private def parse_when_implicit_receiver(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("when-implicit-receiver-#{label}", "mem://when-implicit-receiver/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def when_implicit_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

module AdamasV2
  def self.validate_when_implicit_call_shape_for_spec!(source : String, name : String, marker_delta : Int64 = 0_i64) : Nil
    revision = SourceRevision.capture(
      SourceUnitKey.new("when-implicit-call-shape", "mem://when-implicit-call-shape", "root"),
      source.to_slice
    )
    arena = ArenaId.create(revision, "when-implicit-call-shape")
    dot = source.index('.').not_nil!.to_i64
    name_start = source.index(name).not_nil!.to_i64
    name_span = SourceSpan.new(revision, name_start, name_start + name.bytesize.to_i64)
    marker_ref = NodeRef.new(arena, 0_i64)
    marker_point = dot + marker_delta
    marker = SyntaxNode.new(marker_ref, SyntaxNodeKind::WhenImplicitReceiver, SourceSpan.new(revision, marker_point, marker_point), nil, nil, [] of NodeRef)
    call_ref = NodeRef.new(arena, 1_i64)
    call = SyntaxNode.new(
      call_ref, SyntaxNodeKind::Call, SourceSpan.new(revision, dot, name_span.end_byte), name, nil,
      [marker_ref], CallForm::Receiver, name_span
    )
    nodes = [marker, call]
    input = SyntaxNodeShapeInput.new(revision, call, [marker], [] of SyntaxNode)
    SyntaxNodeShapeValidator.new(revision, nodes).validate!(input)
  end

  def self.validate_when_implicit_marker_shape_for_spec!(source : String, marker_delta : Int64 = 0_i64) : Nil
    revision = SourceRevision.capture(
      SourceUnitKey.new("when-implicit-marker-shape", "mem://when-implicit-marker-shape", "root"),
      source.to_slice
    )
    arena = ArenaId.create(revision, "when-implicit-marker-shape")
    dot = source.index('.').not_nil!.to_i64
    marker_point = dot + marker_delta
    marker_ref = NodeRef.new(arena, 0_i64)
    marker = SyntaxNode.new(marker_ref, SyntaxNodeKind::WhenImplicitReceiver, SourceSpan.new(revision, marker_point, marker_point), nil, nil, [] of NodeRef)
    input = SyntaxNodeShapeInput.new(revision, marker, [] of SyntaxNode, [] of SyntaxNode)
    SyntaxNodeShapeValidator.new(revision, [marker]).validate!(input)
  end

  def self.validate_when_implicit_owner_for_spec!(
    revision : SourceRevision,
    nodes : Array(SyntaxNode),
    parents : Array(Int32),
  ) : Nil
    layout = SyntaxSourceLayout.new(revision)
    tuple_source_index = DelimitedListSourceIndex.new(revision, nodes)
    tuple_validator = TupleLiteralValidator.new(revision, tuple_source_index, layout, nodes)
    CaseWhenOwnershipValidator.new(revision, layout, nodes, tuple_validator).validate_ownership!(nodes, parents)
  end
end

private def expect_when_implicit_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = parse_when_implicit_receiver(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.tree.not_nil!
end

private def assert_when_implicit_marker(
  source : String,
  tree : AdamasV2::SyntaxTree,
  expected_calls : Array(Tuple(String, AdamasV2::CallForm)),
) : Nil
  nodes = tree.nodes
  markers = nodes.select { |node| node.kind.to_s == "WhenImplicitReceiver" }
  markers.size.should eq(expected_calls.size)
  markers.sort_by(&.span.start_byte).each do |marker|
    marker.span.start_byte.should eq(marker.span.end_byte)
    source.byte_slice(marker.span.start_byte.to_i32, 1).should eq(".")
  end

  headers = nodes.select(&.kind.when_header?).sort_by(&.span.start_byte)
  headers.size.should eq(1)
  conditions = headers.first.children.map { |ref| tree.resolve(ref) }
  implicit_calls = conditions.select do |node|
    node.kind.call? && node.children.first?.try { |ref| tree.resolve(ref).kind.to_s == "WhenImplicitReceiver" } == true
  end
  implicit_calls.map { |call| {call.name.not_nil!, call.call_form.not_nil!} }.should eq(expected_calls)
  implicit_calls.each_with_index do |call, index|
    call.children.should_not be_empty
    receiver = tree.resolve(call.children.first)
    receiver.kind.to_s.should eq("WhenImplicitReceiver")
    call.span.start_byte.should eq(receiver.span.start_byte)
    name_span = call.name_span.not_nil!
    name_span.start_byte.should eq(receiver.span.start_byte + 1)
    when_implicit_text(source, call.span).should start_with(".#{call.name}")
    when_implicit_text(source, name_span).should eq(call.name)
  end

  parent_indices = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |parent, parent_index|
    parent.children.each { |child| parent_indices[child.index.to_i32] = parent_index.to_i32 }
  end
  markers.each do |marker|
    parent_index = parent_indices[marker.ref.index.to_i32]
    parent_index.should be >= 0
    parent = nodes[parent_index]
    parent.kind.call?.should be_true
    parent.children.first?.should eq(marker.ref)
  end
end

private def assert_when_implicit_tree_free_refusal(source : String, label : String) : Nil
  result = parse_when_implicit_receiver(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label} unexpectedly parsed"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
end

describe "subject-bound When implicit receiver syntax" do
  it "admits ordered ordinary receiver selectors, predicates, and positional arguments" do
    source = <<-CRYSTAL
      class WhenImplicitReceiverProbe
        def route(value : Int32) : Int32
          case value
          when .ready, .ready?, .accepts?(1), 7
            1
          else
            0
          end
        end
      end
      CRYSTAL

    tree = expect_when_implicit_complete(source, "ordinary-ordered-conditions")
    assert_when_implicit_marker(source, tree, [
      {"ready", AdamasV2::CallForm::Receiver},
      {"ready?", AdamasV2::CallForm::Receiver},
      {"accepts?", AdamasV2::CallForm::ReceiverParenthesized},
    ])
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    subject = tree.resolve(case_node.children.first)
    subject.kind.var?.should be_true
    subject.name.should eq("value")
    conditions = tree.resolve(tree.resolve(case_node.children[1]).children.first).children.map { |ref| tree.resolve(ref) }
    conditions.map(&.name).should eq(["ready", "ready?", "accepts?", nil])
    conditions[2].children.size.should eq(2)
    tree.resolve(conditions[2].children.last).value.should eq("1")
  end

  it "keeps named arguments tree-free when the existing owner cannot authenticate the zero-width receiver" do
    source = "class C\n  def f(value : Int32)\n    case value\n    when .ready(label: 2)\n      1\n    end\n  end\nend\n"
    result = parse_when_implicit_receiver(source, "named-argument-owner-boundary")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("When implicit receiver named arguments require a source-indexed receiver span")
  end

  it "admits the direct-self Case host without copying its subject into conditions" do
    source = <<-CRYSTAL
      class WhenImplicitSelfProbe
        def self.route(value : Int32) : Int32
          case value
          when .ready?
            1
          else
            0
          end
        end
      end
      CRYSTAL

    tree = expect_when_implicit_complete(source, "direct-self-host")
    assert_when_implicit_marker(source, tree, [{"ready?", AdamasV2::CallForm::Receiver}])
    tree.nodes.any?(&.kind.method_self_receiver?).should be_true
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    tree.resolve(case_node.children.first).kind.var?.should be_true
  end

  it "preserves explicit conditions and shorthand-block receiver ownership" do
    source = <<-CRYSTAL
      class WhenImplicitShorthandControl
        def route(value : Int32, values : Array(Int32)) : Int32
          case value
          when 0
            1
          else
            0
          end
          values.map(&.positive?)
          0
        end
      end
      CRYSTAL

    tree = expect_when_implicit_complete(source, "explicit-and-shorthand-control")
    tree.nodes.count { |node| node.kind.to_s == "WhenImplicitReceiver" }.should eq(0)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.case?).should eq(1)
  end

  it "keeps marker shape tied to the exact adjacent dot and an ordinary selector" do
    AdamasV2.validate_when_implicit_call_shape_for_spec!(".ready?", "ready?").should be_nil

    {". ready?", ".\nready?", ".\r\nready?"}.each do |source|
      error = expect_raises(ArgumentError) do
        AdamasV2.validate_when_implicit_call_shape_for_spec!(source, "ready?")
      end
      error.message.should eq("Call form or arity does not match the bounded grammar")
    end

    {".nil?", ".is_a?", ".123"}.each do |source|
      error = expect_raises(ArgumentError) do
        AdamasV2.validate_when_implicit_call_shape_for_spec!(source, source.byte_slice(1, source.bytesize - 1))
      end
      error.message.should eq("Call form or arity does not match the bounded grammar")
    end

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_when_implicit_marker_shape_for_spec!(".ready?", 1_i64)
    end
    error.message.should eq("WhenImplicitReceiver requires one source-owned dot point and no metadata or children")
  end

  it "keeps When marker ownership on a direct condition edge" do
    source = "class C\n  def f(value : Int32)\n    case value\n    when .ready?\n      1\n    end\n  end\nend\n"
    tree = expect_when_implicit_complete(source, "forged-condition-owner")
    nodes = tree.nodes
    marker = nodes.find { |node| node.kind.to_s == "WhenImplicitReceiver" }.not_nil!
    call = nodes.find { |node| node.kind.call? && node.children.first? == marker.ref }.not_nil!
    header_index = nodes.index! { |node| node.kind.when_header? && node.children.includes?(call.ref) }
    header = nodes[header_index]
    or_ref = AdamasV2::NodeRef.new(tree.arena_id, nodes.size.to_i64)
    forged_or = AdamasV2::SyntaxNode.new(or_ref, AdamasV2::SyntaxNodeKind::Or, call.span, nil, nil, [call.ref])
    forged_header_children = header.children.map { |child| child == call.ref ? or_ref : child }
    forged_header = AdamasV2::SyntaxNode.new(
      header.ref, header.kind, header.span, header.name, header.value, forged_header_children,
      header.call_form, header.name_span, header.path_is_absolute, header.is_struct, header.is_abstract,
      header.visibility, header.end_span, header.integer_literal, header.block_parameters, header.header_span
    )
    nodes[header_index] = forged_header
    nodes << forged_or
    parents = Array(Int32).new(nodes.size, -1)
    nodes.each_with_index do |node, parent_index|
      node.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
    end

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_when_implicit_owner_for_spec!(tree.revision, nodes, parents)
    end
    error.message.should eq("When implicit receiver Call must be a direct WhenHeader condition")
  end

  it "continues a leading-dot call on a When condition before the body boundary" do
    source = "class C\n  def f(value : Int32)\n    case value\n    when 1\n      .ready?\n    end\n  end\nend\n"
    tree = expect_when_implicit_complete(source, "condition-leading-dot-continuation")
    tree.nodes.count { |node| node.kind.to_s == "WhenImplicitReceiver" }.should eq(0)

    case_node = tree.nodes.find(&.kind.case?).not_nil!
    case_node.children.size.should eq(2)
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    subject.name.should eq("value")

    arm = tree.resolve(case_node.children.last)
    arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
    header, body = arm.children.map { |ref| tree.resolve(ref) }
    header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
    header.children.size.should eq(1)
    condition = tree.resolve(header.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    condition.call_form.should eq(AdamasV2::CallForm::Receiver)
    condition.name.should eq("ready?")
    condition.children.size.should eq(1)
    receiver = tree.resolve(condition.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver.value.should eq("1")

    receiver_start = source.index("1\n      .ready?").not_nil!.to_i64
    name_start = source.index("ready?").not_nil!.to_i64
    condition.span.start_byte.should eq(receiver_start)
    condition.span.end_byte.should eq(name_start + "ready?".bytesize.to_i64)
    condition.name_span.not_nil!.start_byte.should eq(name_start)
    condition.name_span.not_nil!.end_byte.should eq(name_start + "ready?".bytesize.to_i64)
    when_implicit_text(source, condition.span).should eq("1\n      .ready?")
    header.span.end_byte.should eq(condition.span.end_byte)

    body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
    body.children.should be_empty
    body.span.start_byte.should eq(body.span.end_byte)
    body.span.start_byte.should eq(case_node.end_span.not_nil!.start_byte)
  end

  it "keeps selected marker and receiver roots outside scalar native lowering" do
    source = "class C\n  def f(value : Int32)\n    case value\n    when .<(0x20)\n      1\n    end\n  end\nend\n"
    tree = expect_when_implicit_complete(source, "operator-native-fail-closed")
    marker = tree.nodes.find { |node| node.kind.to_s == "WhenImplicitReceiver" }.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.children.first? == marker.ref }.not_nil!

    {marker, call}.each do |selected|
      lowered = AdamasV2::ScalarLowerer.new(tree.revision).lower_roots(tree, [selected.ref], selected.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(selected.span.start_byte)
      range.end_byte.should eq(selected.span.end_byte)
    end
  end

  it "admits the measured parenthesized operator selector with exact marker and argument ownership" do
    source = "class C\n  def f(value : Int32)\n    case value\n    when .<(0x20), 0x7f\n      1\n    end\n  end\nend\n"
    tree = expect_when_implicit_complete(source, "parenthesized-operator-selector")
    assert_when_implicit_marker(source, tree, [{"<", AdamasV2::CallForm::ReceiverParenthesized}])

    case_node = tree.nodes.find(&.kind.case?).not_nil!
    arm = tree.resolve(case_node.children[1])
    header = tree.resolve(arm.children.first)
    conditions = header.children.map { |ref| tree.resolve(ref) }
    conditions.size.should eq(2)
    comparison = conditions.first
    comparison.name.should eq("<")
    comparison.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    comparison.children.size.should eq(2)
    marker, operand = comparison.children.map { |ref| tree.resolve(ref) }
    marker.kind.to_s.should eq("WhenImplicitReceiver")
    marker.span.start_byte.should eq(source.index(".<").not_nil!.to_i64)
    marker.span.end_byte.should eq(marker.span.start_byte)
    marker.span.end_byte.should eq(comparison.name_span.not_nil!.start_byte - 1)
    comparison.name_span.not_nil!.start_byte.should eq(marker.span.start_byte + 1)
    when_implicit_text(source, comparison.name_span.not_nil!).should eq("<")
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    operand.value.should eq("32")
    when_implicit_text(source, operand.span).should eq("0x20")
    conditions.last.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    conditions.last.value.should eq("127")
    when_implicit_text(source, conditions.last.span).should eq("0x7f")
  end

  it "admits the single-token generic-Call operator family in bare and positional receiver forms" do
    operators = [
      "===", "==", "!=", "<", "<=", ">", ">=", "<<", ">>", "+", "-", "*", "&", "|", "^", "~",
      "//", "&+", "&-", "&*",
    ]
    bare_selectors = operators.map { |operator| "." + operator }.join(", ")
    bare_source = "class C\n  def f(value : Int32)\n    case value\n    when #{bare_selectors}\n      1\n    end\n  end\nend\n"
    bare_tree = expect_when_implicit_complete(bare_source, "bare-operator-family")
    assert_when_implicit_marker(
      bare_source,
      bare_tree,
      operators.map { |operator| {operator, AdamasV2::CallForm::Receiver} },
    )
    bare_header = bare_tree.nodes.find(&.kind.when_header?).not_nil!
    bare_calls = bare_header.children.map { |ref| bare_tree.resolve(ref) }
    bare_calls.each do |call|
      call.children.size.should eq(1)
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
    end

    positional_selectors = operators.map { |operator| ".#{operator}(1)" }.join(", ")
    positional_source = "class C\n  def f(value : Int32)\n    case value\n    when #{positional_selectors}\n      1\n    end\n  end\nend\n"
    positional_tree = expect_when_implicit_complete(positional_source, "parenthesized-operator-family")
    assert_when_implicit_marker(
      positional_source,
      positional_tree,
      operators.map { |operator| {operator, AdamasV2::CallForm::ReceiverParenthesized} },
    )
    positional_header = positional_tree.nodes.find(&.kind.when_header?).not_nil!
    positional_calls = positional_header.children.map { |ref| positional_tree.resolve(ref) }
    positional_calls.each do |call|
      call.children.size.should eq(2)
      positional_tree.resolve(call.children.last).value.should eq("1")
      name_span = call.name_span.not_nil!
      when_implicit_text(positional_source, name_span).should eq(call.name)
      name_span.end_byte.should eq(name_span.start_byte + call.name.not_nil!.bytesize.to_i64)
    end
  end

  it "authenticates a complete operator token and rejects longer-token prefixes and non-code lookalikes" do
    AdamasV2.validate_when_implicit_call_shape_for_spec!(".<=", "<=").should be_nil
    AdamasV2.validate_when_implicit_call_shape_for_spec!(".//", "//").should be_nil

    { {"longer-token-prefix", ".<=", "<"},
     {"slash-assignment-prefix", ".//=", "//"},
     {"quoted-operator-text", "\".<\"", "<"},
     {"comment-operator-text", "# .<", "<"},
     {"quoted-slash-operator-text", "\".//\"", "//"},
     {"comment-slash-operator-text", "# .//", "//"},
     {"slash-run-cannot-fall-through-to-regex", ".///1/", "//"},
    }.each do |_label, source, claimed_name|
      expect_raises(ArgumentError) do
        AdamasV2.validate_when_implicit_call_shape_for_spec!(source, claimed_name)
      end
    end
  end

  it "keeps Not selectors deferred while malformed selectors reject" do
    {".!", ".!()"}.each_with_index do |selector, index|
      source = "class C\n  def f(value : Int32)\n    case value\n    when #{selector}\n      1\n    end\n  end\nend\n"
      deferred = parse_when_implicit_receiver(source, "deferred-not-selector-#{index}")
      deferred.status.should eq(AdamasV2::ParseStatus::Unsupported)
      deferred.tree.should be_nil
      deferred.root.should be_nil
      deferred.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end

    malformed_sources = {
      {"numeric-selector", "class C\n  def f(value : Int32)\n    case value\n    when .123\n      1\n    end\n  end\nend\n"},
      {"missing-selector", "class C\n  def f(value : Int32)\n    case value\n    when .\n      1\n    end\n  end\nend\n"},
    }
    malformed_sources.each do |label, source|
      malformed = parse_when_implicit_receiver(source, label)
      malformed.status.should eq(AdamasV2::ParseStatus::Rejected)
      malformed.tree.should be_nil
      malformed.root.should be_nil
    end
  end

  it "refuses leading-dot forms outside a subject-bearing When condition" do
    sources = {
      {"standalone", "class C\n  def f\n    .ready?\n  end\nend\n"},
      {"body-after-then", "class C\n  def f(value : Int32)\n    case value\n    when 1 then\n      .ready?\n    end\n  end\nend\n"},
      {"condition-argument", "class C\n  def f(value : Int32)\n    case value\n    when .accepts?(.ready?)\n      1\n    end\n  end\nend\n"},
      {"ordinary-call-argument", "class C\n  def f\n    consume(.ready?)\n  end\nend\n"},
      {"case-subject", "class C\n  def f\n    case .ready?\n    when 1\n      1\n    end\n  end\nend\n"},
      {"malformed-dot", "class C\n  def f(value : Int32)\n    case value\n    when .\n      1\n    end\n  end\nend\n"},
      {"space-after-dot", "class C\n  def f(value : Int32)\n    case value\n    when . ready?\n      1\n    end\n  end\nend\n"},
      {"newline-after-dot", "class C\n  def f(value : Int32)\n    case value\n    when .\n      ready?\n      1\n    end\n  end\nend\n"},
      {"second-dot-chain", "class C\n  def f(value : Int32)\n    case value\n    when .ready?.valid?\n      1\n    end\n  end\nend\n"},
      {"second-dot-chain-without-predicate", "class C\n  def f(value : Int32)\n    case value\n    when .ready.valid?\n      1\n    end\n  end\nend\n"},
      {"special-nil-predicate", "class C\n  def f(value : Int32)\n    case value\n    when .nil?\n      1\n    end\n  end\nend\n"},
      {"special-is-a-predicate", "class C\n  def f(value : Int32)\n    case value\n    when .is_a?(Int32)\n      1\n    end\n  end\nend\n"},
      {"special-responds-to-predicate", "class C\n  def f(value : Int32)\n    case value\n    when .responds_to?(:ready?)\n      1\n    end\n  end\nend\n"},
      {"special-as", "class C\n  def f(value : Int32)\n    case value\n    when .as(Int32)\n      1\n    end\n  end\nend\n"},
      {"special-as-question", "class C\n  def f(value : Int32)\n    case value\n    when .as?(Int32)\n      1\n    end\n  end\nend\n"},
      {"subjectless-case", "class C\n  def f\n    case\n    when .ready?\n      1\n    end\n  end\nend\n"},
    }

    sources.each do |label, source|
      assert_when_implicit_tree_free_refusal(source, label)
    end
  end
end
