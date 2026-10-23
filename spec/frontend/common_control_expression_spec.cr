require "../spec_helper"

private def common_control_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-control-expression", "mem://common-control-expression/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_control_expression_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_control_expression_rejected_at(source : String, label : String, keyword : String) : Nil
  result = common_control_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil

  issue = result.issue.not_nil!
  issue.range.should be_a(AdamasV2::SourceSpan)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  start_byte = source.index(keyword).not_nil!.to_i64
  span.start_byte.should eq(start_byte)
  span.end_byte.should eq(start_byte + keyword.bytesize.to_i64)
  common_control_expression_text(result, span).should eq(keyword)
end

describe "common control-expression syntax" do
  it "preserves Break and Next payload shapes and delimiter spans" do
    source = "break(1)\nnext (2)\n"
    result = common_control_expression_parse(source, "break-next-baseline")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }.sort_by(&.span.start_byte)
    transfers.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
    ])
    transfers.map { |node| common_control_expression_text(result, node.span) }.should eq([
      "break(1",
      "next (2)",
    ])

    adjacent_payload = tree.resolve(transfers[0].children.first)
    adjacent_payload.kind.number_literal?.should be_true
    common_control_expression_text(result, adjacent_payload.span).should eq("1")

    spaced_payload = tree.resolve(transfers[1].children.first)
    spaced_payload.kind.expressions_paren?.should be_true
    common_control_expression_text(result, spaced_payload.span).should eq("(2)")
  end

  it "keeps identifier prefixes distinct and preserves direct/postfix method Return spans" do
    source = "def run\n  returning = 2\n  return 3\n  return 7 if ready?\nend\n"
    result = common_control_expression_parse(source, "method-return-keyword-and-postfix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
    tree.nodes.count(&.kind.return?).should eq(2)

    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.first).name == "returning"
    end.not_nil!
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("returning")
    common_control_expression_text(result, target.span).should eq("returning")

    direct = tree.nodes.find do |node|
      node.kind.return? && common_control_expression_text(result, node.span) == "return 3"
    end.not_nil!
    direct.children.size.should eq(1)
    common_control_expression_text(result, direct.span).should eq("return 3")
    direct_value = tree.resolve(direct.children.first)
    direct_value.kind.number_literal?.should be_true
    common_control_expression_text(result, direct_value.span).should eq("3")

    postfix = tree.nodes.find(&.kind.if?).not_nil!
    postfix.end_span.should be_nil
    returned = tree.resolve(postfix.children[1])
    returned.kind.return?.should be_true
    common_control_expression_text(result, returned.span).should eq("return 7")
    returned.children.size.should eq(1)
    postfix_value = tree.resolve(returned.children.first)
    postfix_value.kind.number_literal?.should be_true
    common_control_expression_text(result, postfix_value.span).should eq("7")
    common_control_expression_text(result, postfix.span).should eq("return 7 if ready?")
  end

  it "admits Return on the measured logical RHS and inside a grouped expression" do
    logical_source = "true && return 7\n"
    logical_result = common_control_expression_parse(logical_source, "return-logical-rhs")
    logical_result.status.should eq(AdamasV2::ParseStatus::Complete), logical_result.issue.try(&.message)
    logical_tree = logical_result.tree.not_nil!
    and_node = logical_tree.nodes.find(&.kind.and?).not_nil!
    and_node.children.size.should eq(2)
    logical_return = logical_tree.resolve(and_node.children.last)
    logical_return.kind.return?.should be_true
    common_control_expression_text(logical_result, logical_return.span).should eq("return 7")
    common_control_expression_text(logical_result, and_node.span).should eq("true && return 7")

    grouped_source = "(return 7)\n"
    grouped_result = common_control_expression_parse(grouped_source, "return-grouped")
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    group = grouped_tree.nodes.find(&.kind.expressions_paren?).not_nil!
    common_control_expression_text(grouped_result, group.span).should eq("(return 7)")
    group.children.size.should eq(1)
    grouped_return = grouped_tree.resolve(group.children.first)
    grouped_return.kind.return?.should be_true
    common_control_expression_text(grouped_result, grouped_return.span).should eq("return 7")
  end

  it "preserves empty, adjacent, and spaced Return-parenthesis shapes" do
    source = "class Probe\n  def empty_return\n    return()\n  end\n  def adjacent_return\n    return(value)\n  end\n  def spaced_return\n    return (value)\n  end\nend\n"
    result = common_control_expression_parse(source, "return-parenthesis-shapes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
    returns = tree.nodes.select(&.kind.return?).sort_by(&.span.start_byte)
    returns.size.should eq(3)

    empty = returns[0]
    empty.children.should be_empty
    common_control_expression_text(result, empty.span).should eq("return")

    adjacent = returns[1]
    adjacent.children.size.should eq(1)
    adjacent_payload = tree.resolve(adjacent.children.first)
    adjacent_payload.kind.call?.should be_true
    adjacent_payload.name.should eq("value")
    common_control_expression_text(result, adjacent_payload.span).should eq("value")
    common_control_expression_text(result, adjacent.span).should eq("return(value")

    spaced = returns[2]
    spaced.children.size.should eq(1)
    spaced_payload = tree.resolve(spaced.children.first)
    spaced_payload.kind.expressions_paren?.should be_true
    common_control_expression_text(result, spaced_payload.span).should eq("(value)")
    common_control_expression_text(result, spaced.span).should eq("return (value)")
  end

  it "admits each transfer form as a parameter default and named-argument value" do
    source = "def run(return_default = return 1, break_default = break, next_default = next)\n  consume(return_value: return item, break_value: break, next_value: next)\nend\n"
    result = common_control_expression_parse(source, "shared-transfer-defaults-and-named-values")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }

    defaults = tree.nodes.select(&.kind.parameter_default?).sort_by(&.span.start_byte)
    defaults.size.should eq(3)
    default_values = defaults.map do |default|
      default.children.size.should eq(1)
      tree.resolve(default.children.first).kind
    end
    default_values.should eq([
      AdamasV2::SyntaxNodeKind::Return,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
    ])

    named_arguments = tree.nodes.select(&.kind.named_argument?).sort_by(&.span.start_byte)
    named_arguments.map(&.name).should eq(["return_value", "break_value", "next_value"])
    named_values = named_arguments.map do |argument|
      argument.children.size.should eq(1)
      tree.resolve(argument.children.first).kind
    end
    named_values.should eq([
      AdamasV2::SyntaxNodeKind::Return,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
    ])
    named_arguments.map { |argument| common_control_expression_text(result, argument.span) }.should eq([
      "return_value: return item",
      "break_value: break",
      "next_value: next",
    ])

    transfers = tree.nodes.select do |node|
      node.kind.in?(AdamasV2::SyntaxNodeKind::Return, AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next)
    end.sort_by(&.span.start_byte)
    transfers.map { |node| common_control_expression_text(result, node.span) }.should eq([
      "return 1",
      "break",
      "next",
      "return item",
      "break",
      "next",
    ])

    # These exact whole-source forms were accepted by Pin. The transfer spans
    # deliberately omit the adjacent closing parenthesis; the parameter
    # parser authenticates that consumed delimiter separately.
    adjacent_default_cases = [
      {"def run(value = return(1))\n  value\nend\n", AdamasV2::SyntaxNodeKind::Return, "return(1"},
      {"def run(value = break(1))\n  value\nend\n", AdamasV2::SyntaxNodeKind::Break, "break(1"},
      {"def run(value = next(1))\n  value\nend\n", AdamasV2::SyntaxNodeKind::Next, "next(1"},
    ]
    adjacent_default_cases.each_with_index do |fixture, index|
      source = fixture[0]
      expected_kind = fixture[1]
      expected_transfer_text = fixture[2]
      adjacent_result = common_control_expression_parse(source, "adjacent-transfer-default-#{index}")
      adjacent_result.status.should eq(AdamasV2::ParseStatus::Complete), adjacent_result.issue.try(&.message)

      adjacent_tree = adjacent_result.tree.not_nil!
      adjacent_tree.nodes.each { |node| node.span.validate_for!(adjacent_result.revision) }
      defaults = adjacent_tree.nodes.select(&.kind.parameter_default?)
      defaults.size.should eq(1)
      defaults.first.children.size.should eq(1)
      transfer = adjacent_tree.resolve(defaults.first.children.first)
      transfer.kind.should eq(expected_kind)
      common_control_expression_text(adjacent_result, transfer.span).should eq(expected_transfer_text)
      transfer.children.size.should eq(1)
      payload = adjacent_tree.resolve(transfer.children.first)
      payload.kind.number_literal?.should be_true
      common_control_expression_text(adjacent_result, payload.span).should eq("1")
    end
  end

  it "admits Return as the measured PointerOf operand shape" do
    source = "class PointerProbe\n  def value\n    pointerof(return value)\n  end\nend\n"
    result = common_control_expression_parse(source, "pointerof-return-operand")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
    pointer = tree.nodes.find(&.kind.pointer_of?).not_nil!
    pointer.children.size.should eq(1)
    common_control_expression_text(result, pointer.span).should eq("pointerof(return value)")
    returned = tree.resolve(pointer.children.first)
    returned.kind.return?.should be_true
    returned.children.size.should eq(1)
    common_control_expression_text(result, returned.span).should eq("return value")
    value = tree.resolve(returned.children.first)
    value.kind.call?.should be_true
    value.name.should eq("value")
    common_control_expression_text(result, value.span).should eq("value")
  end

  it "treats transfer keyword spellings before a colon as named-argument keys" do
    source = "class Probe\n  def run\n    consume(return: 1, break: 2, next: 3)\n    message = \"\#{consume(return: 4, break: 5, next: 6)}\"\n    return 7\n    while ready\n      break\n      next\n    end\n  end\nend\n"
    result = common_control_expression_parse(source, "transfer-colon-named-keys")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    named_arguments = tree.nodes.select(&.kind.named_argument?).sort_by(&.span.start_byte)
    named_arguments.map(&.name).should eq(["return", "break", "next", "return", "break", "next"])
    named_arguments.each do |named|
      key_span = named.name_span.not_nil!
      common_control_expression_text(result, key_span).should eq(named.name)
      named.children.size.should eq(1)
      value = tree.resolve(named.children.first)
      value.kind.number_literal?.should be_true
    end
    tree.nodes.count(&.kind.return?).should eq(1)
    tree.nodes.count(&.kind.break?).should eq(1)
    tree.nodes.count(&.kind.next?).should eq(1)
  end

  it "parses bare transfers in ternary arms without turning named keys into transfers" do
    ["true ? return: 1", "true ? return : 1"].each_with_index do |expression, index|
      source = "class Probe\n  def run\n    #{expression}\n  end\nend\n"
      result = common_control_expression_parse(source, "ternary-bare-return-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      tree.nodes.each { |node| node.span.validate_for!(result.revision) }
      returned_nodes = tree.nodes.select(&.kind.return?)
      returned_nodes.size.should eq(1)
      returned = returned_nodes.first
      returned.children.should be_empty
      common_control_expression_text(result, returned.span).should eq("return")

      ternary = tree.nodes.find(&.kind.ternary?).not_nil!
      ternary.children.size.should eq(3)
      tree.resolve(ternary.children[1]).ref.should eq(returned.ref)
      false_branch = tree.resolve(ternary.children[2])
      false_branch.kind.number_literal?.should be_true
      common_control_expression_text(result, false_branch.span).should eq("1")
    end

    named_source = "class Probe\n  def run\n    consume(return: 1)\n  end\nend\n"
    named_result = common_control_expression_parse(named_source, "ternary-transfer-label-control")
    named_result.status.should eq(AdamasV2::ParseStatus::Complete), named_result.issue.try(&.message)
    named_tree = named_result.tree.not_nil!
    named_tree.nodes.count(&.kind.return?).should eq(0)
    named_arguments = named_tree.nodes.select(&.kind.named_argument?)
    named_arguments.size.should eq(1)
    named_arguments.first.name.should eq("return")
  end

  it "keeps all three transfers in measured nested ternary and logical RHS positions" do
    return_source = [
      "class Probe",
      "  def run",
      "    true ? false || return : 1",
      "  end",
      "end",
    ].join("\n") + "\n"
    return_result = common_control_expression_parse(return_source, "ternary-logical-return")
    return_result.status.should eq(AdamasV2::ParseStatus::Complete), return_result.issue.try(&.message)
    return_tree = return_result.tree.not_nil!
    return_ternary = return_tree.nodes.find(&.kind.ternary?).not_nil!
    return_ternary.children.size.should eq(3)
    return_true_arm = return_tree.resolve(return_ternary.children[1])
    return_true_arm.kind.or?.should be_true
    returned = return_tree.resolve(return_true_arm.children.last)
    returned.kind.return?.should be_true
    returned.children.should be_empty
    common_control_expression_text(return_result, returned.span).should eq("return")

    break_source = [
      "class Probe",
      "  def run",
      "    true ? false && break : 1",
      "  end",
      "end",
    ].join("\n") + "\n"
    break_result = common_control_expression_parse(break_source, "ternary-logical-break")
    break_result.status.should eq(AdamasV2::ParseStatus::Complete), break_result.issue.try(&.message)
    break_tree = break_result.tree.not_nil!
    break_ternary = break_tree.nodes.find(&.kind.ternary?).not_nil!
    break_true_arm = break_tree.resolve(break_ternary.children[1])
    break_true_arm.kind.and?.should be_true
    break_transfer = break_tree.resolve(break_true_arm.children.last)
    break_transfer.kind.break?.should be_true
    common_control_expression_text(break_result, break_transfer.span).should eq("break")

    nested_next_source = [
      "class Probe",
      "  def run",
      "    true ? false ? true || next : 2 : 3",
      "  end",
      "end",
    ].join("\n") + "\n"
    nested_next_result = common_control_expression_parse(nested_next_source, "nested-ternary-logical-next")
    nested_next_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_next_result.issue.try(&.message)
    nested_next_tree = nested_next_result.tree.not_nil!
    nested_next_ternaries = nested_next_tree.nodes.select(&.kind.ternary?).sort_by(&.span.start_byte)
    nested_next_ternaries.size.should eq(2)
    nested_next_inner = nested_next_tree.resolve(nested_next_ternaries.first.children[1])
    nested_next_inner.kind.ternary?.should be_true
    nested_next_true_arm = nested_next_tree.resolve(nested_next_inner.children[1])
    nested_next_true_arm.kind.or?.should be_true
    next_transfer = nested_next_tree.resolve(nested_next_true_arm.children.last)
    next_transfer.kind.next?.should be_true
    common_control_expression_text(nested_next_result, next_transfer.span).should eq("next")

    nested_return_source = [
      "class Probe",
      "  def run",
      "    true ? false ? return value : 2 : 3",
      "  end",
      "end",
    ].join("\n") + "\n"
    nested_return_result = common_control_expression_parse(nested_return_source, "nested-ternary-return-payload")
    nested_return_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_return_result.issue.try(&.message)
    nested_return_tree = nested_return_result.tree.not_nil!
    nested_return_ternaries = nested_return_tree.nodes.select(&.kind.ternary?).sort_by(&.span.start_byte)
    nested_return_ternaries.size.should eq(2)
    nested_return_inner = nested_return_tree.resolve(nested_return_ternaries.first.children[1])
    nested_return_inner.kind.ternary?.should be_true
    nested_return = nested_return_tree.resolve(nested_return_inner.children[1])
    nested_return.kind.return?.should be_true
    nested_return.children.size.should eq(1)
    return_payload = nested_return_tree.resolve(nested_return.children.first)
    return_payload.kind.call?.should be_true
    return_payload.name.should eq("value")
    common_control_expression_text(nested_return_result, nested_return.span).should eq("return value")

    hash_source = [
      "class Probe",
      "  def run",
      "    true ? {\"k\" => false || return} : 1",
      "  end",
      "end",
    ].join("\n") + "\n"
    hash_result = common_control_expression_parse(hash_source, "ternary-hash-logical-return")
    hash_result.status.should eq(AdamasV2::ParseStatus::Complete), hash_result.issue.try(&.message)
    hash_tree = hash_result.tree.not_nil!
    hash = hash_tree.nodes.find(&.kind.nonempty_hash_literal?).not_nil!
    hash.children.size.should eq(2)
    hash_logical = hash_tree.resolve(hash.children.last)
    hash_logical.kind.or?.should be_true
    hash_return = hash_tree.resolve(hash_logical.children.last)
    hash_return.kind.return?.should be_true

    false_next_source = [
      "class Probe",
      "  def run",
      "    true ? 0 : false || next",
      "  end",
      "end",
    ].join("\n") + "\n"
    false_next_result = common_control_expression_parse(false_next_source, "ternary-false-arm-logical-next")
    false_next_result.status.should eq(AdamasV2::ParseStatus::Complete), false_next_result.issue.try(&.message)
    false_next_tree = false_next_result.tree.not_nil!
    false_ternary = false_next_tree.nodes.find(&.kind.ternary?).not_nil!
    false_logical = false_next_tree.resolve(false_ternary.children[2])
    false_logical.kind.or?.should be_true
    false_transfer = false_next_tree.resolve(false_logical.children.last)
    false_transfer.kind.next?.should be_true
  end

  it "keeps named-call labels distinct from transfer atoms in ternary arms" do
    named_sources = [
      [
        "class Probe",
        "  def run",
        "    true ? consume(return: 1) : 2",
        "  end",
        "end",
      ].join("\n") + "\n",
      [
        "class Probe",
        "  def run",
        "    true ? false || consume(return: 1) : 2",
        "  end",
        "end",
      ].join("\n") + "\n",
    ]
    named_sources.each_with_index do |source, index|
      result = common_control_expression_parse(source, "ternary-named-call-label-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.control_transfer?).should eq(0)
      named_argument = tree.nodes.find(&.kind.named_argument?).not_nil!
      named_argument.name.should eq("return")
    end

    # Pin accepts this named-tuple form, but the current syntax model does not represent it.
    hash_label_source = [
      "class Probe",
      "  def run",
      "    true ? {return: 1} : 2",
      "  end",
      "end",
    ].join("\n") + "\n"
    hash_label_result = common_control_expression_parse(hash_label_source, "ternary-named-tuple-label-gap")
    hash_label_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    hash_label_result.tree.should be_nil
    hash_label_result.root.should be_nil
  end

  it "keeps transfer expressions only in hash value slots" do
    # These three whole-source forms were individually accepted by Pin.
    cases = [
      {
        [
          "class Probe",
          "  def run",
          "    {\"key\" => return value}",
          "  end",
          "end",
        ].join("\n") + "\n",
        AdamasV2::SyntaxNodeKind::Return,
        "return value",
      },
      {
        [
          "class Probe",
          "  def run",
          "    {\"key\" => break}",
          "  end",
          "end",
        ].join("\n") + "\n",
        AdamasV2::SyntaxNodeKind::Break,
        "break",
      },
      {
        [
          "class Probe",
          "  def run",
          "    {\"key\" => next}",
          "  end",
          "end",
        ].join("\n") + "\n",
        AdamasV2::SyntaxNodeKind::Next,
        "next",
      },
    ]

    cases.each_with_index do |fixture, index|
      source = fixture[0]
      expected_kind = fixture[1]
      expected_transfer_text = fixture[2]
      result = common_control_expression_parse(source, "hash-value-transfer-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      tree.nodes.each { |node| node.span.validate_for!(result.revision) }
      hashes = tree.nodes.select(&.kind.nonempty_hash_literal?)
      hashes.size.should eq(1)
      hash = hashes.first
      hash.children.size.should eq(2)
      expected_hash_text = "{\"key\" => #{expected_transfer_text}}"
      common_control_expression_text(result, hash.span).should eq(expected_hash_text)

      key = tree.resolve(hash.children[0])
      key.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
      common_control_expression_text(result, key.span).should eq("\"key\"")

      transfer = tree.resolve(hash.children[1])
      transfer.kind.should eq(expected_kind)
      common_control_expression_text(result, transfer.span).should eq(expected_transfer_text)
      tree.nodes.count { |node| node.kind.return? || node.kind.break? || node.kind.next? }.should eq(1)

      if expected_kind == AdamasV2::SyntaxNodeKind::Return
        transfer.children.size.should eq(1)
        payload = tree.resolve(transfer.children.first)
        payload.kind.call?.should be_true
        payload.name.should eq("value")
        common_control_expression_text(result, payload.span).should eq("value")
      else
        transfer.children.should be_empty
      end
    end

    # Hash keys retain the source-leading transfer guard; this is not a Pin
    # acceptance claim.
    key_source = [
      "class Probe",
      "  def run",
      "    {return value => \"key\"}",
      "  end",
      "end",
    ].join("\n") + "\n"
    common_control_expression_rejected_at(key_source, "hash-key-transfer-rejected", "return")
  end

  it "rejects a receiver suffix after adjacent Return parentheses at the transfer atom" do
    source = "class Probe\n  def run\n    return(1).foo\n  end\nend\n"
    result = common_control_expression_parse(source, "return-adjacent-receiver-rejected")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.range.should be_a(AdamasV2::SourceSpan)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    offending_atom = "return(1"
    expected_start = source.index(offending_atom).not_nil!.to_i64
    span.start_byte.should eq(expected_start)
    span.end_byte.should eq(expected_start + offending_atom.bytesize.to_i64)
    common_control_expression_text(result, span).should eq(offending_atom)
  end

  it "binds an operator outside an adjacent Return payload" do
    source = "class Probe\n  def run\n    return(1)+2\n  end\nend\n"
    result = common_control_expression_parse(source, "return-adjacent-payload-operator")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
    addition = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+" &&
        common_control_expression_text(result, node.span) == "return(1)+2"
    end.not_nil!
    addition.children.size.should eq(2)

    returned = tree.resolve(addition.children.first)
    returned.kind.return?.should be_true
    common_control_expression_text(result, returned.span).should eq("return(1")
    returned.children.size.should eq(1)
    payload = tree.resolve(returned.children.first)
    payload.kind.number_literal?.should be_true
    common_control_expression_text(result, payload.span).should eq("1")

    right = tree.resolve(addition.children.last)
    right.kind.number_literal?.should be_true
    common_control_expression_text(result, right.span).should eq("2")

    # These two token-layout controls exercise the signed-integer lexer path.
    # They are implementation-shape regressions, not additional Pin claims.
    attached_result = common_control_expression_parse("return+1\n", "return-attached-sign")
    attached_result.status.should eq(AdamasV2::ParseStatus::Complete), attached_result.issue.try(&.message)
    attached_tree = attached_result.tree.not_nil!
    attached_operator = attached_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+"
    end.not_nil!
    attached_return = attached_tree.resolve(attached_operator.children.first)
    attached_return.kind.return?.should be_true
    attached_return.children.should be_empty
    common_control_expression_text(attached_result, attached_return.span).should eq("return")
    attached_tree.resolve(attached_operator.children.last).kind.number_literal?.should be_true

    spaced_result = common_control_expression_parse("return +1\n", "return-spaced-sign")
    spaced_result.status.should eq(AdamasV2::ParseStatus::Complete), spaced_result.issue.try(&.message)
    spaced_tree = spaced_result.tree.not_nil!
    spaced_return = spaced_tree.nodes.find(&.kind.return?).not_nil!
    spaced_return.children.size.should eq(1)
    spaced_payload = spaced_tree.resolve(spaced_return.children.first)
    spaced_payload.kind.number_literal?.should be_true
    common_control_expression_text(spaced_result, spaced_return.span).should eq("return +1")
  end

  it "uses the consumed adjacent Return delimiter in an admitted While body" do
    source = "def run\n  while ready\n    return(1)\n    work\n  end\nend\n"
    result = common_control_expression_parse(source, "return-while-adjacent-delimiter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    while_node = tree.nodes.find(&.kind.while?).not_nil!
    while_span = while_node.span
    common_control_expression_text(result, while_span).should eq("while ready\n    return(1)\n    work\n  end")
    returned = tree.nodes.find(&.kind.return?).not_nil!
    returned.span.start_byte.should be > while_span.start_byte
    returned.span.end_byte.should be < while_span.end_byte
    common_control_expression_text(result, returned.span).should eq("return(1")
    work = tree.nodes.find { |node| node.kind.call? && node.name == "work" }.not_nil!
    work.span.start_byte.should be > returned.span.start_byte
    work.span.end_byte.should be < while_span.end_byte
    common_control_expression_text(result, work.span).should eq("work")
  end

  it "rejects direct Return in value-required assignment and positional-argument slots" do
    common_control_expression_rejected_at("value = return 7\n", "assignment-rhs-return", "return")
    source = "class Probe\n  def run\n    consume(return value)\n  end\nend\n"
    common_control_expression_rejected_at(source, "positional-argument-return", "return")
  end

  it "parses root Return structurally while native scalar lowering remains unsupported" do
    source = "return 7\n"
    result = common_control_expression_parse(source, "root-return-native-refusal")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    returned = tree.nodes.find(&.kind.return?).not_nil!
    common_control_expression_text(result, returned.span).should eq("return 7")
    returned.children.size.should eq(1)
    tree.resolve(returned.children.first).kind.number_literal?.should be_true

    lowering = AdamasV2::ScalarLowerer.new(result.revision).lower(tree)
    lowering.success?.should be_false
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    common_control_expression_text(result, diagnostic.range.as(AdamasV2::SourceSpan)).should eq("return 7")
  end
end

module AdamasV2
  describe "named-call source-index label-key control words" do
    it "omits label keys from keyword facts while retaining real transfer keywords" do
      source = "class Probe\n  def run\n    consume(return: 1, break: 2, next: 3)\n    message = \"\#{consume(return: 4, break: 5, next: 6)}\"\n    return 7\n    while ready\n      break\n      next\n    end\n  end\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("common-control-expression", "mem://common-control-expression/label-key-index", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)
      index.complete?.should be_true

      {
        {"return", "return 7"},
        {"break", "      break\n"},
        {"next", "      next\n"},
      }.each do |spelling, transfer_text|
        spans = index.keyword_spans(spelling).not_nil!
        spans.size.should eq(1)
        span = spans.first
        expected_start = source.index(transfer_text).not_nil!.to_i64 + transfer_text.index(spelling).not_nil!.to_i64
        span.start_byte.should eq(expected_start)
        span.end_byte.should eq(expected_start + spelling.bytesize.to_i64)
        String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(spelling)
      end
    end
  end
end
