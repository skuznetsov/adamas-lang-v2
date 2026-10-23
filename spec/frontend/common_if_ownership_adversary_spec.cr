require "../spec_helper"
require "set"

private def common_if_adversary_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-if-adversary-#{label}", "mem://common-if-adversary/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_if_adversary_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

# Rebuild only reachable nodes in a fresh source revision and arena. Edge overrides
# are expressed in the original tree's refs, then remapped with every surviving edge.
private def common_if_adversary_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  child_overrides : Hash(Int32, Array(AdamasV2::NodeRef))? = nil,
  span_overrides : Hash(Int32, Tuple(Int64, Int64))? = nil,
  end_span_overrides : Hash(Int32, AdamasV2::SourceSpan?)? = nil,
) : AdamasV2::SyntaxTree
  child_overrides ||= Hash(Int32, Array(AdamasV2::NodeRef)).new
  span_overrides ||= Hash(Int32, Tuple(Int64, Int64)).new
  end_span_overrides ||= Hash(Int32, AdamasV2::SourceSpan?).new

  source = String.new(tree.revision.bytes)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-if-adversary-rebased-#{label}", "mem://common-if-adversary-rebased/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "common-if-adversary-rebased-#{label}")
  old_nodes = tree.nodes
  included = Set(Int32).new
  pending = [tree.root.index.to_i32]
  until pending.empty?
    index = pending.pop
    next unless included.add?(index)

    old_children = child_overrides[index]? || old_nodes[index].children
    old_children.each do |child|
      raise "edge override escaped the original arena" unless child.owner == tree.arena_id
      pending << child.index.to_i32
    end
  end

  ordered_indices = included.to_a.sort
  refs = Hash(Int32, AdamasV2::NodeRef).new
  ordered_indices.each_with_index do |old_index, new_index|
    refs[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end
  span_for = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  end

  nodes = ordered_indices.map do |old_index|
    node = old_nodes[old_index]
    old_children = child_overrides[old_index]? || node.children
    children = old_children.map { |child| refs[child.index.to_i32] }
    range = span_overrides[old_index]?
    span = if range
             AdamasV2::SourceSpan.new(revision, range[0], range[1])
           else
             span_for.call(node.span)
           end
    original_end_span = if end_span_overrides.has_key?(old_index)
                          end_span_overrides[old_index]
                        else
                          node.end_span
                        end
    end_span = original_end_span.try { |candidate| span_for.call(candidate) }
    name_span = node.name_span.try { |candidate| span_for.call(candidate) }
    header_span = node.header_span.try { |candidate| span_for.call(candidate) }
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[old_index],
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      end_span,
      node.integer_literal,
      block_parameters,
      header_span
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def common_if_adversary_three_member_source : String
  <<-CRYSTAL
    class IfAdversaryThreeMember
      def choose(first : Bool, second : Bool, third : Bool) : Int32
        # elsif comment decoy
        "elsif string decoy" # elsif trailing comment decoy
        if first
          1
        elsif second
          2
        elsif third
          3
        else
          4
        end
      end
    end
    CRYSTAL
end

private def common_if_adversary_three_members(
  revision : AdamasV2::SourceRevision,
  tree : AdamasV2::SyntaxTree,
) : Tuple(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode, AdamasV2::SyntaxNode)
  members = tree.nodes.select do |node|
    text = common_if_adversary_text(revision, node.span)
    node.kind.if? && (text.starts_with?("if first") || text.starts_with?("elsif second") || text.starts_with?("elsif third"))
  end
  members.size.should eq(3)
  root = members.find { |node| common_if_adversary_text(revision, node.span).starts_with?("if first") }.not_nil!
  second = members.find { |node| common_if_adversary_text(revision, node.span).starts_with?("elsif second") }.not_nil!
  third = members.find { |node| common_if_adversary_text(revision, node.span).starts_with?("elsif third") }.not_nil!
  {root, second, third}
end

private def common_if_adversary_assert_three_member_chain(
  revision : AdamasV2::SourceRevision,
  tree : AdamasV2::SyntaxTree,
) : Tuple(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode, AdamasV2::SyntaxNode)
  root, second, third = common_if_adversary_three_members(revision, tree)
  root.children.size.should eq(3)
  second.children.size.should eq(3)
  third.children.size.should eq(3)
  tree.resolve(root.children[2]).ref.should eq(second.ref)
  tree.resolve(second.children[2]).ref.should eq(third.ref)
  common_if_adversary_text(revision, tree.resolve(root.children[0]).span).should eq("first")
  common_if_adversary_text(revision, tree.resolve(root.children[1]).span).should eq("1")
  common_if_adversary_text(revision, tree.resolve(second.children[0]).span).should eq("second")
  common_if_adversary_text(revision, tree.resolve(second.children[1]).span).should eq("2")
  common_if_adversary_text(revision, tree.resolve(third.children[0]).span).should eq("third")
  common_if_adversary_text(revision, tree.resolve(third.children[1]).span).should eq("3")
  terminal_else = tree.resolve(third.children[2])
  terminal_else.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  common_if_adversary_text(revision, terminal_else.span).should eq("4")
  ends = [root.end_span.not_nil!, second.end_span.not_nil!, third.end_span.not_nil!]
  ends.each { |ending| ending.validate_for!(revision) }
  ends.map { |ending| {ending.start_byte, ending.end_byte} }.uniq.size.should eq(1)
  common_if_adversary_text(revision, ends.first).should eq("end")
  root.span.end_byte.should eq(ends.first.end_byte)
  second.span.end_byte.should eq(ends.first.end_byte)
  third.span.end_byte.should eq(ends.first.end_byte)
  {root, second, third}
end

private def common_if_adversary_layout_source : String
  <<-CRYSTAL
    class IfAdversaryLayout
      def choose(flag : Bool) : Int32
        1 if flag
        if flag
          2
        else
          3
        end
      end
    end
    CRYSTAL
end

private def common_if_adversary_layout_controls(
  revision : AdamasV2::SourceRevision,
  tree : AdamasV2::SyntaxTree,
) : Tuple(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode)
  controls = tree.nodes.select { |node| node.kind.if? }
  controls.size.should eq(2)
  postfix = controls.find do |node|
    children = node.children.map { |ref| tree.resolve(ref) }
    children.size == 3 && children[1].span.start_byte == node.span.start_byte && children[0].span.start_byte > children[1].span.start_byte
  end.not_nil!
  block = controls.find { |node| node.ref != postfix.ref }.not_nil!
  postfix.children.size.should eq(3)
  postfix.end_span.should be_nil
  postfix_children = postfix.children.map { |ref| tree.resolve(ref) }
  common_if_adversary_text(revision, postfix.span).should eq("1 if flag")
  common_if_adversary_text(revision, postfix_children[1].span).should eq("1")
  common_if_adversary_text(revision, postfix_children[0].span).should eq("flag")
  postfix.span.start_byte.should eq(postfix_children[1].span.start_byte)
  postfix_children[0].span.start_byte.should be > postfix_children[1].span.start_byte
  tree.resolve(postfix.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)

  block.children.size.should eq(3)
  block_children = block.children.map { |ref| tree.resolve(ref) }
  common_if_adversary_text(revision, block.span).starts_with?("if flag").should be_true
  common_if_adversary_text(revision, block_children[0].span).should eq("flag")
  common_if_adversary_text(revision, block_children[1].span).should eq("2")
  common_if_adversary_text(revision, block_children[2].span).should eq("3")
  ending = block.end_span.not_nil!
  common_if_adversary_text(revision, ending).should eq("end")
  block.span.end_byte.should eq(ending.end_byte)
  {postfix, block}
end

# Pin 1.21.1 Parser.parse attempt 11 confirms the assignment-RHS If forms below.
# Direct Break/Next conditions remain tree-free refusals in this parser slice;
# these assertions make no lowering, destination, or runtime claim.
private IF_ADVERSARY_TRANSFER_POLICY_SOURCES = {
  "condition-break" => <<-CRYSTAL,
    class IfAdversaryConditionBreak
      def choose(ready : Bool) : Int32
        while ready
          if break
            1
          else
            2
          end
        end
        0
      end
    end
    CRYSTAL
  "condition-next" => <<-CRYSTAL,
    class IfAdversaryConditionNext
      def choose(ready : Bool) : Int32
        while ready
          if next
            1
          else
            2
          end
        end
        0
      end
    end
    CRYSTAL
  "assignment-rhs-break" => <<-CRYSTAL,
    class IfAdversaryAssignmentBreak
      def choose(ready : Bool) : Int32
        while ready
          result = if ready
            break
          else
            1
          end
        end
        0
      end
    end
    CRYSTAL
  "assignment-rhs-next" => <<-CRYSTAL,
    class IfAdversaryAssignmentNext
      def choose(ready : Bool) : Int32
        while ready
          result = if ready
            next
          else
            1
          end
        end
        0
      end
    end
    CRYSTAL
}

private def common_if_adversary_positive_transfer_source : String
  <<-CRYSTAL
    class IfAdversaryTransferSlots
      def choose(ready : Bool) : Int32
        while ready
          if ready
            break
          else
            next
          end
        end
        0
      end
    end
    CRYSTAL
end

private def common_if_adversary_nil_end_outcome(
  tree : AdamasV2::SyntaxTree,
  label : String,
  node : AdamasV2::SyntaxNode,
) : String
  overrides = Hash(Int32, AdamasV2::SourceSpan?).new
  overrides[node.ref.index.to_i32] = nil
  begin
    rebased = common_if_adversary_rebase_tree(tree, label, end_span_overrides: overrides)
    observed = rebased.nodes.find do |candidate|
      candidate.kind == node.kind && candidate.span.start_byte == node.span.start_byte
    end
    if observed && observed.end_span.nil?
      "accepted by SyntaxTree seal"
    else
      "accepted, but the exact node could not be reread"
    end
  rescue error : ArgumentError
    "rejected at first tree guard: #{error.message}"
  end
end

describe "common If/Unless adversarial ownership and geometry" do
  it "accepts and revalidates a source-authentic three-member elsif chain after a full rebase" do
    source = common_if_adversary_three_member_source
    parsed = common_if_adversary_parse(source, "three-member-authentic")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    common_if_adversary_assert_three_member_chain(parsed.revision, tree)
    tree.nodes.count { |node| node.kind.if? }.should eq(3)
    source.includes?("elsif string decoy").should be_true
    source.includes?("elsif trailing comment decoy").should be_true

    rebased = common_if_adversary_rebase_tree(tree, "three-member-authentic-control")
    common_if_adversary_assert_three_member_chain(rebased.revision, rebased)
    rebased.nodes.count { |node| node.kind.if? }.should eq(3)
  end

  it "rejects a source-authentic chain whose root child 2 skips the middle member" do
    parsed = common_if_adversary_parse(common_if_adversary_three_member_source, "three-member-skip")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    common_if_adversary_assert_three_member_chain(parsed.revision, tree)
    control = common_if_adversary_rebase_tree(tree, "three-member-skip-unchanged-control")
    common_if_adversary_assert_three_member_chain(control.revision, control)

    root, _second, third = common_if_adversary_three_members(parsed.revision, tree)
    children = root.children.dup
    children[2] = third.ref
    overrides = Hash(Int32, Array(AdamasV2::NodeRef)).new
    overrides[root.ref.index.to_i32] = children
    error = expect_raises(ArgumentError) do
      common_if_adversary_rebase_tree(tree, "three-member-skip-forgery", child_overrides: overrides)
    end
    error.message.should eq("If chain must link directly to the next source elsif member")
  end

  it "rejects two If nodes claiming the same middle source member" do
    parsed = common_if_adversary_parse(common_if_adversary_three_member_source, "three-member-duplicate")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    common_if_adversary_assert_three_member_chain(parsed.revision, tree)
    control = common_if_adversary_rebase_tree(tree, "three-member-duplicate-unchanged-control")
    common_if_adversary_assert_three_member_chain(control.revision, control)

    root, second, third = common_if_adversary_three_members(parsed.revision, tree)
    root.children[2].should eq(second.ref)
    spans = Hash(Int32, Tuple(Int64, Int64)).new
    spans[third.ref.index.to_i32] = {second.span.start_byte, third.span.end_byte}
    error = expect_raises(ArgumentError) do
      common_if_adversary_rebase_tree(tree, "three-member-duplicate-source-member", span_overrides: spans)
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "rejects a middle member whose child 2 no longer reaches the third source member" do
    parsed = common_if_adversary_parse(common_if_adversary_three_member_source, "three-member-missing-terminal")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    common_if_adversary_assert_three_member_chain(parsed.revision, tree)
    control = common_if_adversary_rebase_tree(tree, "three-member-missing-unchanged-control")
    common_if_adversary_assert_three_member_chain(control.revision, control)

    _root, second, third = common_if_adversary_three_members(parsed.revision, tree)
    children = second.children.dup
    children[2] = third.children[1]
    overrides = Hash(Int32, Array(AdamasV2::NodeRef)).new
    overrides[second.ref.index.to_i32] = children
    error = expect_raises(ArgumentError) do
      common_if_adversary_rebase_tree(tree, "three-member-missing-terminal-edge", child_overrides: overrides)
    end
    error.message.should eq("If chain must link directly to the next source elsif member")
  end

  it "keeps the parsed postfix and block If forms distinct by exact geometry" do
    source = common_if_adversary_layout_source
    parsed = common_if_adversary_parse(source, "postfix-block-layout")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    common_if_adversary_layout_controls(parsed.revision, tree)

    rebased = common_if_adversary_rebase_tree(tree, "postfix-block-authentic-control")
    common_if_adversary_layout_controls(rebased.revision, rebased)
  end

  it "rejects a postfix If borrowing the later block end and extended span" do
    parsed = common_if_adversary_parse(common_if_adversary_layout_source, "postfix-borrowed-end")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    postfix, block = common_if_adversary_layout_controls(parsed.revision, tree)
    block_end = block.end_span.not_nil!
    spans = Hash(Int32, Tuple(Int64, Int64)).new
    spans[postfix.ref.index.to_i32] = {postfix.span.start_byte, block.span.end_byte}
    ends = Hash(Int32, AdamasV2::SourceSpan?).new
    ends[postfix.ref.index.to_i32] = block_end

    error = expect_raises(ArgumentError) do
      common_if_adversary_rebase_tree(tree, "postfix-borrowed-block-end-forgery", span_overrides: spans, end_span_overrides: ends)
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "rejects a postfix If borrowing only the later block end at child-span ordering" do
    parsed = common_if_adversary_parse(common_if_adversary_layout_source, "postfix-borrowed-end-only")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    postfix, block = common_if_adversary_layout_controls(parsed.revision, tree)
    ends = Hash(Int32, AdamasV2::SourceSpan?).new
    ends[postfix.ref.index.to_i32] = block.end_span

    error = expect_raises(ArgumentError) do
      common_if_adversary_rebase_tree(tree, "postfix-borrowed-end-only-forgery", end_span_overrides: ends)
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "accepts a source-authentic explicit-else block If with nil end_span at the SyntaxTree seal" do
    parsed = common_if_adversary_parse(common_if_adversary_layout_source, "legacy-nil-end-observation")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    _postfix, block = common_if_adversary_layout_controls(parsed.revision, tree)
    control = common_if_adversary_rebase_tree(tree, "legacy-nil-end-authentic-control")
    common_if_adversary_layout_controls(control.revision, control)

    outcome = common_if_adversary_nil_end_outcome(tree, "legacy-nil-end-block-observation", block)
    outcome.should eq("accepted by SyntaxTree seal")
  end

  it "preserves source-authenticated If body transfers when the redundant block end_span is nil" do
    parsed = common_if_adversary_parse(common_if_adversary_positive_transfer_source, "legacy-transfer-nil-end-observation")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    while_node = tree.nodes.find { |node| node.kind.while? }.not_nil!
    while_node.children.size.should eq(2)
    control = tree.resolve(while_node.children[1])
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    control.children.size.should eq(3)
    common_if_adversary_text(parsed.revision, tree.resolve(control.children[0]).span).should eq("ready")
    break_node = tree.resolve(control.children[1])
    next_node = tree.resolve(control.children[2])
    break_node.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    next_node.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    common_if_adversary_text(parsed.revision, break_node.span).should eq("break")
    common_if_adversary_text(parsed.revision, next_node.span).should eq("next")
    (break_node.span.end_byte - break_node.span.start_byte).should eq("break".bytesize.to_i64)
    (next_node.span.end_byte - next_node.span.start_byte).should eq("next".bytesize.to_i64)

    authentic_end = control.end_span.not_nil!
    common_if_adversary_text(parsed.revision, authentic_end).should eq("end")
    authentic_end.start_byte.should eq(control.span.end_byte - "end".bytesize.to_i64)
    authentic_end.end_byte.should eq(control.span.end_byte)
    control_text = common_if_adversary_text(parsed.revision, control.span)
    control_text.should eq("if ready\n        break\n      else\n        next\n      end")
    else_start = control.span.start_byte + control_text.index("else").not_nil!.to_i64
    else_span = AdamasV2::SourceSpan.new(parsed.revision, else_start, else_start + "else".bytesize.to_i64)
    common_if_adversary_text(parsed.revision, else_span).should eq("else")
    break_node.span.end_byte.should be <= else_span.start_byte
    else_span.end_byte.should be <= next_node.span.start_byte

    ends = Hash(Int32, AdamasV2::SourceSpan?).new
    ends[control.ref.index.to_i32] = nil
    rebased = common_if_adversary_rebase_tree(
      tree,
      "legacy-transfer-nil-end-authentic-control",
      end_span_overrides: ends
    )
    rebased_while = rebased.nodes.find { |node| node.kind.while? }.not_nil!
    rebased_while.children.size.should eq(2)
    common_if_adversary_text(rebased.revision, rebased.resolve(rebased_while.children[0]).span).should eq("ready")
    rebased_if = rebased.resolve(rebased_while.children[1])
    rebased_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    rebased_if.end_span.should be_nil
    rebased_if.span.start_byte.should eq(control.span.start_byte)
    rebased_if.span.end_byte.should eq(control.span.end_byte)
    common_if_adversary_text(rebased.revision, rebased_if.span).should eq(control_text)
    rebased_end = AdamasV2::SourceSpan.new(
      rebased.revision,
      rebased_if.span.end_byte - "end".bytesize.to_i64,
      rebased_if.span.end_byte
    )
    common_if_adversary_text(rebased.revision, rebased_end).should eq("end")

    common_if_adversary_text(rebased.revision, rebased.resolve(rebased_if.children[0]).span).should eq("ready")
    rebased_break = rebased.resolve(rebased_if.children[1])
    rebased_next = rebased.resolve(rebased_if.children[2])
    rebased_break.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    rebased_next.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    common_if_adversary_text(rebased.revision, rebased_break.span).should eq("break")
    common_if_adversary_text(rebased.revision, rebased_next.span).should eq("next")
    rebased.resolve(rebased_if.children[1]).ref.should eq(rebased_break.ref)
    rebased.resolve(rebased_if.children[2]).ref.should eq(rebased_next.ref)
  end

  it "admits source-owned Unless in the ordinary direct method-call argument slot" do
    source = <<-CRYSTAL
      class IfAdversaryUnlessArgument
        def choose(flag : Bool) : Int32
          consume(unless flag
            1
          else
            2
          end)
        end

        def consume(value : Int32) : Int32
          value
        end
      end
      CRYSTAL
    parsed = common_if_adversary_parse(source, "unless-ordinary-argument")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.children.size.should eq(1)
    unless_node = tree.resolve(call.children.first)
    unless_node.kind.should eq(AdamasV2::SyntaxNodeKind::Unless)
    unless_node.children.size.should eq(3)
    common_if_adversary_text(parsed.revision, tree.resolve(unless_node.children[0]).span).should eq("flag")
    common_if_adversary_text(parsed.revision, tree.resolve(unless_node.children[1]).span).should eq("1")
    common_if_adversary_text(parsed.revision, tree.resolve(unless_node.children[2]).span).should eq("2")
  end

  {"condition-break", "condition-next"}.each do |label|
    it "keeps direct #{label} tree-free under an enclosing nominal While" do
      source = IF_ADVERSARY_TRANSFER_POLICY_SOURCES[label]
      parsed = common_if_adversary_parse(source, "transfer-policy-#{label}")
      parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      parsed.issue.should_not be_nil
      parsed.tree.should be_nil
      parsed.root.should be_nil
    end
  end

  {
    {"assignment-rhs-break", AdamasV2::SyntaxNodeKind::Break, "break"},
    {"assignment-rhs-next", AdamasV2::SyntaxNodeKind::Next, "next"},
  }.each do |label, transfer_kind, keyword|
    it "preserves the Pin-parsed assignment-RHS If shape for #{keyword}" do
      source = IF_ADVERSARY_TRANSFER_POLICY_SOURCES[label]
      parsed = common_if_adversary_parse(source, "transfer-policy-#{label}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      parsed.issue.should be_nil
      tree = parsed.tree.not_nil!
      tree.resolve(tree.root).ref.should eq(tree.root)

      expected_if = "if ready\n        #{keyword}\n      else\n        1\n      end"
      while_node = tree.nodes.find(&.kind.while?).not_nil!
      while_node.children.size.should eq(2)
      condition = tree.resolve(while_node.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      condition.name.should eq("ready")
      while_node.end_span.should be_nil
      while_text = common_if_adversary_text(parsed.revision, while_node.span)
      expected_while = "while ready\n      result = #{expected_if}\n    end"
      while_text.should eq(expected_while)
      while_end_start = while_node.span.end_byte - "end".bytesize.to_i64
      while_end = AdamasV2::SourceSpan.new(parsed.revision, while_end_start, while_node.span.end_byte)
      common_if_adversary_text(parsed.revision, while_end).should eq("end")
      while_node.span.end_byte.should eq(while_end.end_byte)
      assignment = tree.resolve(while_node.children[1])
      tree.resolve(while_node.children[1]).ref.should eq(assignment.ref)
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children[0])
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("result")

      conditional = tree.resolve(assignment.children[1])
      conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
      conditional.children.size.should eq(3)
      conditional_condition = tree.resolve(conditional.children[0])
      conditional_condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      conditional_condition.name.should eq("ready")
      transfer = tree.resolve(conditional.children[1])
      transfer.kind.should eq(transfer_kind)
      common_if_adversary_text(parsed.revision, transfer.span).should eq(keyword)
      (transfer.span.end_byte - transfer.span.start_byte).should eq(keyword.bytesize.to_i64)
      alternative = tree.resolve(conditional.children[2])
      alternative.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      common_if_adversary_text(parsed.revision, alternative.span).should eq("1")

      common_if_adversary_text(parsed.revision, conditional.span).should eq(expected_if)
      assignment_text = common_if_adversary_text(parsed.revision, assignment.span)
      assignment_text.should eq("result = #{expected_if}")
      assignment.span.end_byte.should eq(conditional.span.end_byte)
      assignment.span.end_byte.should be < while_end.start_byte
      tree.resolve(assignment.children[1]).ref.should eq(conditional.ref)
      tree.resolve(conditional.children[1]).ref.should eq(transfer.ref)
      ending = conditional.end_span.not_nil!
      common_if_adversary_text(parsed.revision, ending).should eq("end")
      ending.end_byte.should eq(conditional.span.end_byte)

      rebased = common_if_adversary_rebase_tree(tree, "assignment-rhs-#{label}")
      rebased_while = rebased.nodes.find(&.kind.while?).not_nil!
      rebased_assignment = rebased.resolve(rebased_while.children[1])
      rebased_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      rebased_if = rebased.resolve(rebased_assignment.children[1])
      rebased_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
      rebased_transfer = rebased.resolve(rebased_if.children[1])
      rebased_transfer.kind.should eq(transfer_kind)
      rebased.resolve(rebased_assignment.children[1]).ref.should eq(rebased_if.ref)
      rebased.resolve(rebased_if.children[1]).ref.should eq(rebased_transfer.ref)
      common_if_adversary_text(rebased.revision, rebased_if.span).should eq(expected_if)
    end
  end

  it "admits Break and Next on these exact If body edges under While child 1" do
    parsed = common_if_adversary_parse(common_if_adversary_positive_transfer_source, "positive-transfer-slots")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    while_node = tree.nodes.find { |node| node.kind.while? }.not_nil!
    while_node.children.size.should eq(2)
    body = tree.resolve(while_node.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    body.children.size.should eq(3)
    common_if_adversary_text(parsed.revision, tree.resolve(body.children[0]).span).should eq("ready")
    break_node = tree.resolve(body.children[1])
    next_node = tree.resolve(body.children[2])
    break_node.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    next_node.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    common_if_adversary_text(parsed.revision, break_node.span).should eq("break")
    common_if_adversary_text(parsed.revision, next_node.span).should eq("next")
  end
end
