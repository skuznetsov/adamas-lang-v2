require "../spec_helper"

private def receiver_shorthand_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-shorthand-block", "mem://receiver-shorthand-block/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_shorthand_block_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_shorthand_block_collect_owned_receivers(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  receivers : Array(AdamasV2::SyntaxNode),
) : Nil
  node = tree.resolve(root)
  return if node.kind.shorthand_block?

  receivers << node if node.kind.implicit_block_receiver?
  node.children.each do |child|
    receiver_shorthand_block_collect_owned_receivers(tree, child, receivers)
  end
end

private def receiver_shorthand_block_assert_positive!(
  source : String,
  label : String,
  expected_count : Int32,
) : AdamasV2::SyntaxTree
  result = receiver_shorthand_block_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!

  blocks = tree.nodes.select { |node| node.kind.shorthand_block? }.sort_by(&.span.start_byte)
  receivers = tree.nodes.select { |node| node.kind.implicit_block_receiver? }
  owners = tree.nodes.select do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand
  end.sort_by(&.span.start_byte)
  blocks.size.should eq(expected_count)
  receivers.size.should eq(expected_count)
  owners.size.should eq(expected_count)

  marker_starts = [] of Int64
  cursor = 0
  while marker = source.index("&.", cursor)
    marker_starts << marker.to_i64
    cursor = marker + 2
  end
  marker_starts.size.should eq(expected_count)

  blocks.each_with_index do |block, index|
    block.name.should be_nil
    block.value.should be_nil
    block.name_span.should be_nil
    block.call_form.should be_nil
    block.children.size.should eq(1)
    body_ref = block.children.first
    body = tree.resolve(body_ref)
    marker_start = marker_starts[index]
    block.span.start_byte.should eq(marker_start)
    block.span.end_byte.should eq(body.span.end_byte)
    body.span.start_byte.should eq(marker_start + 1)
    owned_receivers = [] of AdamasV2::SyntaxNode
    receiver_shorthand_block_collect_owned_receivers(tree, body_ref, owned_receivers)
    receiver_refs = owned_receivers.select do |receiver|
      receiver.span.start_byte == marker_start + 1 &&
        receiver.span.end_byte == marker_start + 1 &&
        receiver.kind.implicit_block_receiver?
    end
    receiver_refs.size.should eq(1)
    receiver = receiver_refs.first
    receiver.name.should be_nil
    receiver.value.should be_nil
    receiver.name_span.should be_nil
    receiver.call_form.should be_nil
    receiver.children.should be_empty

    direct_suffixes = tree.nodes.select do |node|
      (node.kind.call? || node.kind.is_a_predicate? || node.kind.nil_predicate? || node.kind.nilable_cast? || node.kind.to_s == "Cast") &&
        node.children.first? == receiver.ref && node.span.start_byte == marker_start + 1
    end
    direct_suffixes.size.should eq(1)
    direct_suffix = direct_suffixes.first
    direct_suffix.span.start_byte.should eq(marker_start + 1)
    direct_suffix.span.end_byte.should be > direct_suffix.span.start_byte

    matching_owners = owners.select { |owner| owner.children.includes?(block.ref) }
    matching_owners.size.should eq(1)
    owner = matching_owners.first
    owner.children.size.should eq(2), "ordinary sibling arguments are outside the measured call form"
    owner.children.last.should eq(block.ref)
    owner.span.start_byte.should be <= block.span.start_byte
    owner.span.end_byte.should eq(block.span.end_byte + 1)
    receiver_shorthand_block_text(tree, AdamasV2::SourceSpan.new(tree.revision, block.span.end_byte, owner.span.end_byte)).should eq(")")
    name_span = owner.name_span.not_nil!
    receiver_shorthand_block_text(tree, name_span).should eq(owner.name)
    receiver_shorthand_block_text(tree, block.span).should start_with("&.")
  end

  tree.nodes.select(&.kind.call?).each do |call|
    call_name = call.name.not_nil!
    call_name_span = call.name_span.not_nil!
    receiver_shorthand_block_text(tree, call_name_span).should eq(call_name)
  end

  tree.nodes.any? do |node|
    node.kind.var? && node.name.try(&.matches?(/^__arg[0-9]+$/)) == true
  end.should be_false, "Pin's synthetic block Arg must not be authored as a candidate Var"
  tree
end

private def receiver_shorthand_block_assert_unsupported!(source : String, label : String) : Nil
  result = receiver_shorthand_block_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

describe "receiver shorthand block syntax" do
  it "preserves the source-owned production resolver expression under its private nominal owner" do
    source = "private class NominalRegistrationReadView\n  def affecting(parent_slot_id : Int64, name : String)\n    @footprints.select(&.could_affect?(parent_slot_id, name))\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "resolver-expression-typed-owner", 1)
    body_calls = tree.nodes.select { |node| node.kind.call? && node.name == "could_affect?" }
    body_calls.size.should eq(1)
    body_calls.first.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    body_calls.first.children.size.should eq(3)
    implicit = tree.resolve(body_calls.first.children.first)
    implicit.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    receiver_shorthand_block_text(tree, implicit.span).should eq("")
  end

  it "parses a shorthand after the non-consuming typed @values parameter rewrite" do
    source = "class ShorthandProbe\n  def copy(@values : Array(Int32)) : Int32\n    @values.map(&.positive?).size\n  end\nend\n"
    receiver_shorthand_block_assert_positive!(source, "typed-ivar-parameter-before-shorthand", 1)
  end

  it "keeps a chained suffix inside the shorthand body" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.strip.downcase).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "chained-shorthand-body", 1)
    body_call = tree.nodes.find { |node| node.kind.call? && node.name == "downcase" }.not_nil!
    body_call.call_form.should eq(AdamasV2::CallForm::Receiver)
  end

  it "allows ordinary parenthesized arguments on the shorthand body's receiver call" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.select(&.includes?(\"needle\")).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "shorthand-body-call-arguments", 1)
    body_call = tree.nodes.find { |node| node.kind.call? && node.name == "includes?" }.not_nil!
    body_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    body_call.children.size.should eq(2)
  end

  it "continues the outer expression after a shorthand call" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.to_s).upcase.size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "outer-call-chain-after-shorthand", 1)
    tree.nodes.any? { |node| node.kind.call? && node.name == "upcase" && node.call_form == AdamasV2::CallForm::Receiver }.should be_true
  end

  it "owns two shorthand blocks after the non-consuming typed @values rewrite" do
    source = "class ShorthandProbe\n  def probe(@values : Array(Int32)) : Int32\n    @values.map(&.positive?).map(&.to_s).size\n  end\nend\n"
    receiver_shorthand_block_assert_positive!(source, "two-shorthand-blocks-after-typed-ivar-rewrite", 2)
  end

  it "preserves the dedicated as? suffix node inside a shorthand body" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.as?(String)).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "special-as-question", 1)
    casts = tree.nodes.select(&.kind.nilable_cast?)
    casts.size.should eq(1)
    casts.first.children.size.should eq(2)
    tree.nodes.any? { |node| node.kind.call? && node.name == "as?" }.should be_false
  end

  it "admits the dedicated IsAPredicate as the direct shorthand body" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.select(&.is_a?(String)).size\n  end\nend\n"
    result = receiver_shorthand_block_parse(source, "is-a-shorthand-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    predicate.children.size.should eq(2)
    receiver = tree.resolve(predicate.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    marker_dot = source.index("&.").not_nil!.to_i64 + 1
    receiver.span.start_byte.should eq(marker_dot)
    receiver.span.end_byte.should eq(marker_dot)
    type = tree.resolve(predicate.children.last)
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver_shorthand_block_text(tree, type.span).should eq("String")
    receiver_shorthand_block_text(tree, predicate.span).should eq(".is_a?(String)")

    block = tree.nodes.find(&.kind.shorthand_block?).not_nil!
    block.children.should eq([predicate.ref])
  end

  it "admits a chained IsA predicate on the shorthand receiver spine" do
    source = "class SelectionProbe\n  def run(selection : Selection) : Bool\n    selection.try(&.result.is_a?(ProjectCallableLookupFound).to_s)\n  end\nend\n"
    result = receiver_shorthand_block_parse(source, "chained-is-a-receiver-spine")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    owner = tree.nodes.find { |node| node.kind.call? && node.name == "try" }.not_nil!
    owner.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    owner.children.size.should eq(2)
    block = tree.resolve(owner.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    marker_start = source.index("&.").not_nil!.to_i64
    block.span.start_byte.should eq(marker_start)
    suffix = tree.resolve(block.children.first)
    suffix.kind.call?.should be_true
    suffix.name.should eq("to_s")
    suffix.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver_predicate = tree.resolve(suffix.children.first)
    receiver_predicate.kind.should eq(AdamasV2::SyntaxNodeKind::IsAPredicate)
    receiver_predicate.children.size.should eq(2)
    result_call = tree.resolve(receiver_predicate.children.first)
    result_call.kind.call?.should be_true
    result_call.name.should eq("result")
    result_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    placeholder = tree.resolve(result_call.children.first)
    placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    placeholder.span.start_byte.should eq(marker_start + 1)
    placeholder.span.end_byte.should eq(marker_start + 1)
    type = tree.resolve(receiver_predicate.children.last)
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver_shorthand_block_text(tree, type.span).should eq("ProjectCallableLookupFound")
    receiver_shorthand_block_text(tree, receiver_predicate.span).should eq(".result.is_a?(ProjectCallableLookupFound)")
    receiver_shorthand_block_text(tree, owner.name_span.not_nil!).should eq("try")
  end

  it "allows an explicit inner block in the shorthand body without changing its receiver owner" do
    source = "class CandidateProbe\n  def run(candidates : Array(Int32), site : Int32) : Bool\n    candidates.try(&.any? { |candidate| candidate.same?(site) }.to_s)\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "explicit-inner-block-in-shorthand-body", 1)
    outer_call = tree.nodes.find { |node| node.kind.call? && node.name == "try" }.not_nil!
    shorthand = tree.resolve(outer_call.children.last)
    shorthand.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    suffix = tree.resolve(shorthand.children.first)
    suffix.kind.call?.should be_true
    suffix.name.should eq("to_s")
    suffix.call_form.should eq(AdamasV2::CallForm::Receiver)
    body = tree.resolve(suffix.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    body.children.size.should eq(2)
    inner_call = tree.resolve(body.children.first)
    inner_call.kind.call?.should be_true
    inner_call.name.should eq("any?")
    inner_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    inner_block = tree.resolve(body.children.last)
    inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    inner_block.block_parameters.map(&.name).should eq(["candidate"])
    body_call = tree.resolve(inner_block.children.first)
    body_call.kind.call?.should be_true
    body_call.name.should eq("same?")
    body_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    candidate = tree.resolve(body_call.children.first)
    candidate.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    candidate.name.should eq("candidate")
    site = tree.resolve(body_call.children.last)
    site.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    site.name.should eq("site")
    receiver_shorthand_block_text(tree, inner_block.span).should eq("{ |candidate| candidate.same?(site) }")
  end

  it "preserves the dedicated nil? suffix node inside a shorthand body" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.select(&.nil?).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "special-nil-question", 1)
    predicates = tree.nodes.select(&.kind.nil_predicate?)
    predicates.size.should eq(1)
    tree.nodes.any? { |node| node.kind.call? && node.name == "nil?" }.should be_false
  end

  it "allocates two source-ordered shorthand owners after the invalid @select rewrite" do
    source = "class ShorthandProbe\n  def probe(@select : Array(Int32)) : Int32\n    @select.map(&.positive?).map(&.to_s).size\n  end\nend\n"
    receiver_shorthand_block_assert_positive!(source, "two-shorthand-blocks-after-keyword-ivar-rewrite", 2)
  end

  it "allocates after an invalid typed parameter default across later method and class owners" do
    source = "class FirstOwner\n  def first(@select : Int32 = 0) : Int32\n    @values.map(&.to_s).size\n  end\n  def later : Int32\n    @values.map(&.to_s).size\n  end\nend\nclass LaterOwner\n  def later_owner : Int32\n    @values.map(&.to_s).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "parameter-default-then-cross-owner-shorthands", 3)
    blocks = tree.nodes.select { |node| node.kind.shorthand_block? }.sort_by(&.span.start_byte)
    blocks.map(&.span.start_byte).should eq(blocks.map(&.span.start_byte).sort)
  end

  it "allocates after two invalid typed IVar parameters" do
    source = "class MultipleInvalidIvarParams\n  def pair(@select : Int32, @case : Int32) : Int32\n    @values.map(&.positive?).size\n  end\nend\n"
    receiver_shorthand_block_assert_positive!(source, "two-invalid-ivar-parameters-before-shorthand", 1)
  end

  it "preserves the separate do/end CallWithBlock control" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map do\n      1\n    end\n  end\nend\n"
    result = receiver_shorthand_block_parse(source, "do-end-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.shorthand_block?).should eq(0)
  end

  it "composes shorthand in receiver-qualified and visibility-wrapped method bodies" do
    body = "@values.map(&.positive?)"
    ordinary = "class ShorthandProbe\n  def probe : Int32\n    #{body}\n  end\nend\n"
    receiver_shorthand_block_assert_positive!(ordinary, "ordinary-method-body-control", 1)

    {
      {"receiver-method-body", "def self.probe : Int32"},
      {"visibility-method-body", "private def probe : Int32"},
      {"visibility-receiver-method-body", "private def self.probe : Int32"},
    }.each do |(label, header)|
      source = "class ShorthandProbe\n  #{header}\n    #{body}\n  end\nend\n"
      tree = receiver_shorthand_block_assert_positive!(source, label, 1)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "probe" }.not_nil!
      has_self_receiver = method.children.any? do |child|
        tree.resolve(child).kind == AdamasV2::SyntaxNodeKind::MethodSelfReceiver
      end
      has_self_receiver.should eq(header.includes?("self.probe"))

      if header.starts_with?("private ")
        visibility = tree.nodes.find do |node|
          node.kind.visibility_modifier? && node.children.first? == method.ref
        end.not_nil!
        visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
      else
        tree.nodes.any? do |node|
          node.kind.visibility_modifier? && node.children.first? == method.ref
        end.should be_false
      end
    end
  end

  it "admits a preceding positional argument but rejects one after the shorthand" do
    preceding = "class ShorthandProbe\n  def probe : Int32\n    @values.map(0, &.positive?).size\n  end\nend\n"
    trailing = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.positive?, 0).size\n  end\nend\n"

    result = receiver_shorthand_block_parse(preceding, "ordinary-argument-before-shorthand")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    owners = tree.nodes.select do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    end
    owners.size.should eq(1)
    owner = owners.first
    owner.children.size.should eq(3)

    receiver = tree.resolve(owner.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    receiver.name.should eq("@values")
    receiver_shorthand_block_text(tree, receiver.span).should eq("@values")

    prefix = tree.resolve(owner.children[1])
    prefix.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_shorthand_block_text(tree, prefix.span).should eq("0")

    block = tree.resolve(owner.children[2])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    block.span.start_byte.should eq(preceding.index("&.").not_nil!.to_i64)
    receiver_shorthand_block_text(tree, block.span).should eq("&.positive?")
    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    body.kind.call?.should be_true
    body.name.should eq("positive?")
    body.call_form.should eq(AdamasV2::CallForm::Receiver)
    body.children.size.should eq(1)
    implicit_receiver = tree.resolve(body.children.first)
    implicit_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    implicit_receiver.span.start_byte.should eq(block.span.start_byte + 1)
    implicit_receiver.span.end_byte.should eq(implicit_receiver.span.start_byte)

    owner.name_span.not_nil!.start_byte.should eq(preceding.index("map").not_nil!.to_i64)
    receiver_shorthand_block_text(tree, owner.span).should eq("@values.map(0, &.positive?)")
    owner.span.end_byte.should eq(block.span.end_byte + 1)

    receiver_shorthand_block_assert_unsupported!(trailing, "ordinary-argument-after-shorthand")
  end

  it "composes shorthand inside an existing parameter default" do
    default = "class ShorthandDefaultProbe\n  def default(items : Int32 = @values.map(&.positive?).size) : Int32\n    items\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(default, "shorthand-in-measured-typed-default", 1)
    parameter = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::MethodParameter && node.name == "items"
    end.not_nil!
    parameter.children.size.should eq(2)
    default_node = tree.resolve(parameter.children.last)
    default_node.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default_node.children.size.should eq(1)
    size_call = tree.resolve(default_node.children.first)
    size_call.kind.call?.should be_true
    size_call.name.should eq("size")
    map_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand
    end.not_nil!
    map_call.children.last.should eq(tree.nodes.find(&.kind.shorthand_block?).not_nil!.ref)
    receiver_shorthand_block_text(tree, parameter.span).should contain("@values.map(&.positive?).size")
  end

  it "preserves the measured ordinary typed-default control without shorthand" do
    source = "class ShorthandDefaultProbe\n  def default(items : Int32 = @values.map(0).size) : Int32\n    items\n  end\nend\n"
    receiver_shorthand_block_assert_positive!(source, "method-default-without-shorthand-control", 0)
  end

  it "binds each nested shorthand body to its own source placeholder" do
    nested = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.map(&.positive?)).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(nested, "nested-shorthand-body", 2)
    blocks = tree.nodes.select(&.kind.shorthand_block?).sort_by(&.span.start_byte)
    blocks.size.should eq(2)
    map_calls = tree.nodes.select { |node| node.kind.call? && node.name == "map" }
    map_calls.size.should eq(2)
    map_calls.each do |call|
      call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
      call.children.size.should eq(2)
      blocks.any? { |block| call.children.last == block.ref }.should be_true
    end
  end

  it "composes a shorthand inside an existing explicit do-end callback" do
    source = "class ShorthandProbe\n  def probe(values : Array(Int32)) : Array(String)\n    values.each do\n      values.map(&.to_s)\n    end\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "do-end-callback-with-shorthand", 1)
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.block?).should eq(1)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    explicit_parent = tree.nodes.find(&.kind.call_with_block?).not_nil!
    explicit_parent.call_form.should be_nil
    explicit_call = tree.resolve(explicit_parent.children.first)
    explicit_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    explicit_call.call_form.should eq(AdamasV2::CallForm::Receiver)
  end

  it "admits explicit block arguments and receiver-command shorthand while keeping separated amp-dot markers outside this grammar" do
    explicit = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&predicate)\n  end\nend\n"
    command = "class ShorthandProbe\n  def probe(parent_slot_id : Int64, name : String)\n    @footprints.select &.could_affect?(parent_slot_id, name)\n  end\nend\n"
    spaced = "class ShorthandProbe\n  def probe : Int32\n    @values.map(& .positive?)\n  end\nend\n"
    line_broken = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&\n      .positive?)\n  end\nend\n"

    command_result = receiver_shorthand_block_parse(command, "receiver-command-shorthand")
    command_result.status.should eq(AdamasV2::ParseStatus::Complete), command_result.issue.try(&.message)
    command_tree = command_result.tree.not_nil!
    command_call = command_tree.nodes.find do |node|
      node.kind.call? && node.name == "select" && node.call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    command_call.children.size.should eq(2)
    receiver_shorthand_block_text(command_tree, command_call.span).should eq("@footprints.select &.could_affect?(parent_slot_id, name)")
    receiver = command_tree.resolve(command_call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    receiver.name.should eq("@footprints")
    shorthand = command_tree.resolve(command_call.children.last)
    shorthand.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_block_text(command_tree, shorthand.span).should eq("&.could_affect?(parent_slot_id, name)")
    body = command_tree.resolve(shorthand.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body.name.should eq("could_affect?")
    body.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    body.children.size.should eq(3)
    command_tree.resolve(body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    command_tree.resolve(body.children[1]).name.should eq("parent_slot_id")
    command_tree.resolve(body.children[2]).name.should eq("name")

    explicit_result = receiver_shorthand_block_parse(explicit, "explicit-block-argument")
    explicit_result.status.should eq(AdamasV2::ParseStatus::Complete), explicit_result.issue.try(&.message)
    explicit_result.issue.should be_nil
    explicit_tree = explicit_result.tree.not_nil!
    explicit_call = explicit_tree.nodes.find do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    explicit_call.children.size.should eq(2)
    explicit_receiver = explicit_tree.resolve(explicit_call.children.first)
    explicit_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    explicit_receiver.name.should eq("@values")
    explicit_argument = explicit_tree.resolve(explicit_call.children.last)
    explicit_argument.kind.to_s.should eq("BlockArgument")
    explicit_argument.children.size.should eq(1)
    receiver_shorthand_block_text(explicit_tree, explicit_argument.span).should eq("&predicate")
    explicit_operand = explicit_tree.resolve(explicit_argument.children.first)
    explicit_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    explicit_operand.name.should eq("predicate")
    explicit_operand.call_form.should eq(AdamasV2::CallForm::Implicit)
    explicit_operand.children.should be_empty
    marker_start = explicit.index("&predicate").not_nil!.to_i64
    explicit_argument.span.start_byte.should eq(marker_start)
    explicit_operand.span.start_byte.should eq(marker_start + 1)
    explicit_operand.span.end_byte.should eq(marker_start + "&predicate".bytesize)

    receiver_shorthand_block_assert_unsupported!(spaced, "amp-space-dot-control")
    receiver_shorthand_block_assert_unsupported!(line_broken, "amp-linebreak-dot-control")
  end

  it "composes ordinary Cast with the source-owned shorthand receiver" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.as(Array(String))).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "shorthand-ordinary-cast", 1)
    cast_nodes = tree.nodes.select { |node| node.kind.to_s == "Cast" }
    cast_nodes.size.should eq(1)
    cast = cast_nodes.first
    cast.children.size.should eq(2)
    cast.name.should be_nil
    cast.name_span.should be_nil
    cast.call_form.should be_nil

    receiver = tree.resolve(cast.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    target = tree.resolve(cast.children.last)
    target.kind.to_s.should eq("GenericType")
    receiver_shorthand_block_text(tree, cast.span).should eq(".as(Array(String))")
    receiver_shorthand_block_text(tree, target.span).should eq("Array(String)")
    tree.nodes.any? { |node| node.kind.call? && node.name == "as" }.should be_false
  end

  it "keeps responds_to? tree-free while admitting nested IsA arguments" do
    receiver_shorthand_block_assert_unsupported!(
      "class ShorthandProbe\n  def probe : Int32\n    @values.select(&.responds_to?(:size)).size\n  end\nend\n",
      "special-responds-to-guard"
    )

    source = "class ShorthandProbe\n  def probe : Int32\n    @values.select(&.map(value.is_a?(String))).size\n  end\nend\n"
    result = receiver_shorthand_block_parse(source, "nested-argument-is-a")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    block = tree.nodes.find(&.kind.shorthand_block?).not_nil!
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body.name.should eq("map")
    body.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    body.children.size.should eq(2)

    predicate = tree.resolve(body.children.last)
    predicate.kind.should eq(AdamasV2::SyntaxNodeKind::IsAPredicate)
    receiver = tree.resolve(predicate.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    receiver.name.should eq("value")
    receiver_shorthand_block_text(tree, predicate.span).should eq("value.is_a?(String)")
    target = tree.resolve(predicate.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver_shorthand_block_text(tree, target.span).should eq("String")
  end

  it "admits ordinary suffixes after an IsA predicate in the shorthand receiver spine" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.select(&.is_a?(String).positive?).size\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "is-a-followed-by-ordinary-suffix", 1)

    predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    predicate.span.start_byte.should eq(source.index(".is_a?").not_nil!.to_i64)
    receiver_shorthand_block_text(tree, predicate.span).should eq(".is_a?(String)")
    suffix = tree.nodes.find { |node| node.kind.call? && node.name == "positive?" }.not_nil!
    tree.resolve(suffix.children.first).ref.should eq(predicate.ref)
    receiver_shorthand_block_text(tree, suffix.span).should eq(".is_a?(String).positive?")
  end

  it "admits shorthand on either side of logical operators" do
    controls = [
      {"shorthand-left-and", "@values.map(&.positive?) && true"},
      {"shorthand-right-and", "true && @values.map(&.positive?)"},
      {"shorthand-left-or", "@values.map(&.positive?) || true"},
      {"shorthand-right-or", "true || @values.map(&.positive?)"},
      {"ordinary-and-control", "true && false"},
      {"ordinary-or-control", "true || false"},
    ]
    controls.each do |control|
      source = "class ShorthandProbe\n  def probe : Int32\n    #{control[1]}\n  end\nend\n"
      result = receiver_shorthand_block_parse(source, control[0])
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      result.tree.should_not be_nil
      unless control[0].starts_with?("ordinary-")
        result.tree.not_nil!.nodes.count(&.kind.shorthand_block?).should eq(1)
      end
    end
  end

  it "composes shorthand inside a class-variable compound assignment value" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @@count += @values.map(&.positive?)\n  end\nend\n"
    tree = receiver_shorthand_block_assert_positive!(source, "class-variable-op-assign-value", 1)
    assignment = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::OpAssign }.not_nil!
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@count")
    value = tree.resolve(assignment.children.last)
    value.kind.call?.should be_true
    value.name.should eq("map")
    value.children.last.should eq(tree.nodes.find(&.kind.shorthand_block?).not_nil!.ref)
  end

  it "composes shorthand with postfix if and unless expressions and conditions" do
    controls = [
      {"shorthand-expression-if", "@values.map(&.positive?) if true", AdamasV2::SyntaxNodeKind::If},
      {"shorthand-condition-if", "true if @values.map(&.positive?)", AdamasV2::SyntaxNodeKind::If},
      {"shorthand-expression-unless", "@values.map(&.positive?) unless false", AdamasV2::SyntaxNodeKind::Unless},
      {"shorthand-condition-unless", "true unless @values.map(&.positive?)", AdamasV2::SyntaxNodeKind::Unless},
    ]
    controls.each do |control|
      source = "class ShorthandProbe\n  def probe : Int32\n    #{control[1]}\n  end\nend\n"
      tree = receiver_shorthand_block_assert_positive!(source, control[0], 1)
      tree.nodes.any? { |node| node.kind == control[2] }.should be_true
    end

    [
      {"ordinary-postfix-if-control", "true if false"},
      {"ordinary-postfix-unless-control", "true unless false"},
    ].each do |control|
      source = "class ShorthandProbe\n  def probe : Int32\n    #{control[1]}\n  end\nend\n"
      result = receiver_shorthand_block_parse(source, control[0])
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      result.tree.should_not be_nil
    end
  end

  it "keeps instance-variable first suffixes outside the shorthand body grammar" do
    [
      {"instance-variable-suffix", "@values.map(&.@x)"},
      {"chained-instance-variable-suffix", "@values.map(&.@x.foo)"},
      {"ordinary-instance-variable-receiver-control", "@values.map(0).size"},
    ].each do |control|
      source = "class ShorthandProbe\n  def probe : Int32\n    #{control[1]}\n  end\nend\n"
      if control[0] == "ordinary-instance-variable-receiver-control"
        result = receiver_shorthand_block_parse(source, control[0])
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        result.issue.should be_nil
        result.tree.should_not be_nil
      else
        receiver_shorthand_block_assert_unsupported!(source, control[0])
      end
    end
  end
end
