require "../spec_helper"

private def elsif_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("elsif-ownership-#{label}", "mem://elsif-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def elsif_ownership_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def elsif_ownership_clone(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
  end_span : AdamasV2::SourceSpan?,
  name : String? = nil,
  value : String? = nil,
  call_form : AdamasV2::CallForm? = nil,
  name_span : AdamasV2::SourceSpan? = nil,
  path_is_absolute : Bool = false,
  is_struct : Bool = false,
  is_abstract : Bool = false,
  visibility : AdamasV2::DeclarationVisibility? = nil,
  integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = [] of AdamasV2::BlockParameterMetadata,
  header_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    name,
    value,
    children,
    call_form,
    name_span,
    path_is_absolute,
    is_struct,
    is_abstract,
    visibility,
    end_span,
    integer_literal,
    block_parameters,
    header_span
  )
end

private def elsif_ownership_expect_rejected(tree : AdamasV2::SyntaxTree, target : AdamasV2::NodeRef, &replacement : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode) : Nil
  nodes = tree.nodes
  original = tree.resolve(target)
  nodes[target.index.to_i] = yield original
  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
end

private def elsif_ownership_expect_message(
  tree : AdamasV2::SyntaxTree,
  target : AdamasV2::NodeRef,
  expected_message : String,
  &replacement : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : Nil
  nodes = tree.nodes
  original = tree.resolve(target)
  nodes[target.index.to_i] = yield original
  expect_raises(ArgumentError, expected_message) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
end

private def elsif_ownership_has_descendant?(tree : AdamasV2::SyntaxTree, ancestor : AdamasV2::NodeRef, target : AdamasV2::NodeRef) : Bool
  pending = [ancestor]
  until pending.empty?
    ref = pending.pop
    return true if ref == target
    tree.resolve(ref).children.each { |child| pending << child }
  end
  false
end

private def elsif_ownership_chain(source : String, label : String) : {AdamasV2::ParseResult, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode, AdamasV2::SyntaxNode}
  result = elsif_ownership_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  root = tree.nodes.find { |node| node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if first") }.not_nil!
  following = tree.resolve(root.children[2])
  following.kind.should eq(AdamasV2::SyntaxNodeKind::If)
  {result, tree, root, following}
end

private def elsif_ownership_rebase_subtree(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::SyntaxNode,
) : {AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode)}
  original_nodes = tree.nodes
  included = Set(Int32).new
  pending = [root.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next unless included.add?(index)

    original_nodes[index].children.each { |child| pending << child.index.to_i32 }
  end

  ordered_indices = included.to_a.sort
  arena = AdamasV2::ArenaId.create(tree.revision, "elsif-chain-detached-authentic")
  remapped_refs = Hash(Int32, AdamasV2::NodeRef).new
  ordered_indices.each_with_index do |old_index, new_index|
    remapped_refs[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end

  rebased_nodes = ordered_indices.map do |old_index|
    node = original_nodes[old_index]
    children = node.children.map { |child| remapped_refs.fetch(child.index.to_i32) { raise "missing child reference while rebasing elsif subtree" } }
    AdamasV2::SyntaxNode.new(
      remapped_refs.fetch(old_index) { raise "missing node reference while rebasing elsif subtree" },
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
      node.integer_literal,
      node.block_parameters,
      node.header_span
    )
  end
  {arena, remapped_refs.fetch(root.ref.index.to_i32) { raise "missing root reference while rebasing elsif subtree" }, rebased_nodes}
end

private def elsif_ownership_source : String
  <<-CRYSTAL
    class IfChainOwnershipProbe
      def choose(first : Bool, second : Bool) : Int32
        if first
          1
        elsif second
          2
        else
          3
        end
      end
    end
    CRYSTAL
end

private def elsif_ownership_callback_source : String
  <<-CRYSTAL
    class CallbackIfProbe
      def self.run(body : String) : Int32
        total = 0
        body.to_slice.each_with_index do |byte, index|
          if byte == 0x00_u8
            total = index
          elsif byte == 0x01_u8
            total = index + 1
          else
            total = index + 2
          end
        end
        total
      end
    end
    CRYSTAL
end

describe "elsif chain source ownership" do
  it "publishes each elsif as the preceding If's source-owned else child with one shared end token" do
    result, tree, root, following = elsif_ownership_chain(elsif_ownership_source, "direct-link")
    root.children.size.should eq(3)
    root.end_span.should_not be_nil
    following.end_span.should_not be_nil
    root.end_span.not_nil!.start_byte.should eq(following.end_span.not_nil!.start_byte)
    root.end_span.not_nil!.end_byte.should eq(following.end_span.not_nil!.end_byte)
    elsif_ownership_text(result, root.end_span.not_nil!).should eq("end")
    elsif_ownership_text(result, following.span).should start_with("elsif second")
    tree.resolve(root.children[2]).ref.should eq(following.ref)
  end

  it "admits a Case as the then statement of a source-linked terminal elsif" do
    source = <<-CRYSTAL
      class IfChainCaseOwnerProbe
        def choose(first : Bool, second : Bool, value : Int32) : Int32
          if first
            1
          elsif second
            case value
            when 1
              2
            else
              3
            end
          else
            4
          end
        end
      end
      CRYSTAL
    result = elsif_ownership_parse(source, "linked-case-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if first")
    end.not_nil!
    terminal = tree.resolve(root.children[2])
    terminal.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    elsif_ownership_text(result, terminal.span).should start_with("elsif second")
    tree.resolve(root.children[2]).ref.should eq(terminal.ref)
    terminal_case = tree.resolve(terminal.children[1])
    terminal_case.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    root.end_span.should eq(terminal.end_span)
    elsif_ownership_text(result, terminal.end_span.not_nil!).should eq("end")

    arena, detached_case, detached_nodes = elsif_ownership_rebase_subtree(tree, terminal_case)
    detached_case.owner.should eq(arena)
    detached_nodes.any?(&.kind.if?).should be_false
    expect_raises(ArgumentError, "source If chain member must identify one candidate If node") do
      AdamasV2::SyntaxTree.new(tree.revision, arena, detached_case, detached_nodes)
    end
  end

  it "keeps Case outside an ordinary nested explicit-else If link" do
    source = <<-CRYSTAL
      class IfChainOrdinaryCaseOwnerProbe
        def choose(outer : Bool, inner : Bool, value : Int32) : Int32
          if outer
          1
          else
          if inner
            2
          end
          end
          case value
          when 1
            4
          else
            5
          end
        end
      end
      CRYSTAL
    result = elsif_ownership_parse(source, "ordinary-case-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if outer")
    end.not_nil!
    nested = tree.resolve(outer.children[2])
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    outer.children[2].should eq(nested.ref)
    elsif_ownership_text(result, nested.span).should start_with("if inner")
    nested.end_span.should_not eq(outer.end_span)
    elsif_ownership_text(result, outer.end_span.not_nil!).should eq("end")
    elsif_ownership_text(result, nested.end_span.not_nil!).should eq("end")
    elsif_ownership_has_descendant?(tree, outer.ref, nested.ref).should be_true
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    elsif_ownership_has_descendant?(tree, outer.ref, case_node.ref).should be_false
    elsif_ownership_text(result, case_node.span).should start_with("case value")
  end

  it "admits a Case nested under an ordinary explicit-else If link" do
    source = <<-CRYSTAL
      class OrdinaryElseCaseOwnerProbe
        def choose(outer : Bool, inner : Bool, value : Int32) : Int32
          if outer
            1
          else
            if inner
              case value
              when 1
                2
              else
                3
              end
            end
          end
        end
      end
      CRYSTAL

    outer_else = source.index("else\n").not_nil!
    inner_if = source.index("if inner").not_nil!
    nested_case = source.index("case value").not_nil!
    outer_else.should be < inner_if
    inner_if.should be < nested_case
    result = elsif_ownership_parse(source, "ordinary-else-case-negative")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if outer")
    end.not_nil!
    outer_children = outer.children.map { |ref| tree.resolve(ref) }
    outer_children.size.should eq(3)
    outer_children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    outer_children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nested = outer_children[2]
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    elsif_ownership_text(result, nested.span).should start_with("if inner")
    nested_children = nested.children.map { |ref| tree.resolve(ref) }
    nested_children.size.should eq(3)
    nested_children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    elsif_ownership_text(result, nested_children[1].span).should start_with("case value")
    elsif_ownership_text(result, nested_children[1].end_span.not_nil!).should eq("end")
    elsif_ownership_has_descendant?(tree, outer.ref, nested_children[1].ref).should be_true
  end

  it "seals a source-authentic chain in its method slot and after detachment" do
    result, tree, root, following = elsif_ownership_chain(elsif_ownership_source, "method-slot-membership")
    root.children[2].should eq(following.ref)
    tree.if_chain_member?(root.ref).should be_true
    tree.if_chain_member?(following.ref).should be_true
    root_end = root.end_span.not_nil!
    following_end = following.end_span.not_nil!
    following_end.start_byte.should eq(root_end.start_byte)
    following_end.end_byte.should eq(root_end.end_byte)
    elsif_ownership_text(result, root.span).should start_with("if first")
    elsif_ownership_text(result, following.span).should start_with("elsif second")
    elsif_ownership_text(result, root_end).should eq("end")

    arena, detached_root, detached_nodes = elsif_ownership_rebase_subtree(tree, root)
    detached_root.index.should eq(detached_nodes.size.to_i64 - 1)
    detached_root.owner.should eq(arena)
    detached_root.should_not eq(root.ref)
    detached_nodes.any?(&.kind.method_body?).should be_false
    detached_nodes.any?(&.kind.method_def?).should be_false
    detached_nodes.any?(&.kind.call_with_block?).should be_false

    detached_tree = AdamasV2::SyntaxTree.new(tree.revision, arena, detached_root, detached_nodes)
    detached_chain = detached_tree.resolve(detached_root)
    detached_following = detached_tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("elsif second")
    end.not_nil!
    detached_chain.children[2].should eq(detached_following.ref)
    detached_tree.if_chain_member?(detached_chain.ref).should be_true
    detached_tree.if_chain_member?(detached_following.ref).should be_true
    detached_end = detached_chain.end_span.not_nil!
    detached_following_end = detached_following.end_span.not_nil!
    detached_following_end.start_byte.should eq(detached_end.start_byte)
    detached_following_end.end_byte.should eq(detached_end.end_byte)
    elsif_ownership_text(result, detached_chain.span).should start_with("if first")
    elsif_ownership_text(result, detached_following.span).should start_with("elsif second")
    elsif_ownership_text(result, detached_end).should eq("end")
  end

  it "seals a source-authentic callback chain and its detached If subtree" do
    source = elsif_ownership_callback_source
    result = elsif_ownership_parse(source, "callback-chain-membership")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    chain = tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if byte == 0x00_u8")
    end.not_nil!
    callback = tree.nodes.find do |node|
      node.kind.call_with_block? &&
        elsif_ownership_has_descendant?(tree, node.ref, chain.ref)
    end.not_nil!
    callback.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    callback.children.size.should eq(2)
    callback_block = tree.resolve(callback.children.last)
    callback_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    following = tree.resolve(chain.children[2])
    following.kind.if?.should be_true
    tree.if_chain_member?(chain.ref).should be_true
    tree.if_chain_member?(following.ref).should be_true
    chain_end = chain.end_span.not_nil!
    following_end = following.end_span.not_nil!
    following_end.start_byte.should eq(chain_end.start_byte)
    following_end.end_byte.should eq(chain_end.end_byte)
    elsif_ownership_text(result, chain.span).should start_with("if byte == 0x00_u8")
    elsif_ownership_text(result, following.span).should start_with("elsif byte == 0x01_u8")
    elsif_ownership_text(result, chain_end).should eq("end")
    elsif_ownership_has_descendant?(tree, callback_block.ref, chain.ref).should be_true
    elsif_ownership_has_descendant?(tree, callback_block.ref, following.ref).should be_true

    arena, detached_root, detached_nodes = elsif_ownership_rebase_subtree(tree, chain)
    detached_root.should_not eq(chain.ref)
    detached_nodes.any?(&.kind.method_body?).should be_false
    detached_nodes.any?(&.kind.method_def?).should be_false
    detached_nodes.any?(&.kind.call_with_block?).should be_false
    detached_nodes.any?(&.kind.block?).should be_false

    detached_tree = AdamasV2::SyntaxTree.new(tree.revision, arena, detached_root, detached_nodes)
    detached_chain = detached_tree.resolve(detached_root)
    detached_following = detached_tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("elsif byte == 0x01_u8")
    end.not_nil!
    detached_chain.children[2].should eq(detached_following.ref)
    detached_tree.if_chain_member?(detached_chain.ref).should be_true
    detached_tree.if_chain_member?(detached_following.ref).should be_true
    detached_end = detached_chain.end_span.not_nil!
    detached_following_end = detached_following.end_span.not_nil!
    detached_following_end.start_byte.should eq(detached_end.start_byte)
    detached_following_end.end_byte.should eq(detached_end.end_byte)
    elsif_ownership_text(result, detached_chain.span).should start_with("if byte == 0x00_u8")
    elsif_ownership_text(result, detached_following.span).should start_with("elsif byte == 0x01_u8")
    elsif_ownership_text(result, detached_end).should eq("end")

    callback_arena, detached_callback_root, detached_callback_nodes = elsif_ownership_rebase_subtree(tree, callback)
    detached_callback_root.should_not eq(callback.ref)
    detached_callback_nodes.any?(&.kind.method_body?).should be_false
    detached_callback_nodes.any?(&.kind.method_def?).should be_false
    detached_callback_tree = AdamasV2::SyntaxTree.new(
      tree.revision, callback_arena, detached_callback_root, detached_callback_nodes
    )
    detached_callback = detached_callback_tree.resolve(detached_callback_root)
    detached_callback.kind.call_with_block?.should be_true
    detached_callback.children.size.should eq(2)
    detached_callback_call = detached_callback_tree.resolve(detached_callback.children[0])
    detached_callback_call.kind.call?.should be_true
    detached_callback_block = detached_callback_tree.resolve(detached_callback.children[1])
    detached_callback_block.kind.block?.should be_true
    detached_callback_chain = detached_callback_tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if byte == 0x00_u8")
    end.not_nil!
    detached_callback_following = detached_callback_tree.nodes.find do |node|
      node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("elsif byte == 0x01_u8")
    end.not_nil!
    detached_callback_chain.children[2].should eq(detached_callback_following.ref)
    detached_callback_tree.if_chain_member?(detached_callback_chain.ref).should be_true
    detached_callback_tree.if_chain_member?(detached_callback_following.ref).should be_true
    detached_callback_chain_end = detached_callback_chain.end_span.not_nil!
    detached_callback_following_end = detached_callback_following.end_span.not_nil!
    detached_callback_following_end.start_byte.should eq(detached_callback_chain_end.start_byte)
    detached_callback_following_end.end_byte.should eq(detached_callback_chain_end.end_byte)
    elsif_ownership_text(result, detached_callback_chain_end).should eq("end")
    elsif_ownership_has_descendant?(detached_callback_tree, detached_callback_block.ref, detached_callback_chain.ref).should be_true
    elsif_ownership_has_descendant?(detached_callback_tree, detached_callback_block.ref, detached_callback_following.ref).should be_true
  end

  it "rejects a source-preserving child-edge mutation that removes ordered arm ownership" do
    _, tree, root, _ = elsif_ownership_chain(elsif_ownership_source, "edge-mutant")
    elsif_ownership_expect_rejected(tree, root.ref) do |node|
      reordered = [node.children[0], node.children[2], node.children[1]]
      elsif_ownership_clone(node, node.kind, node.span, reordered, node.end_span)
    end
  end

  it "rejects an end marker that is not the one source-owned by the complete chain" do
    source = elsif_ownership_source
    _, tree, root, following = elsif_ownership_chain(source, "end-mutant")
    wrong_end_start = source.rindex("end").not_nil!.to_i64
    wrong_end = AdamasV2::SourceSpan.new(tree.revision, wrong_end_start, wrong_end_start + 3)
    elsif_ownership_text(elsif_ownership_parse(source, "end-marker-check"), wrong_end).should eq("end")
    elsif_ownership_expect_rejected(tree, following.ref) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, wrong_end)
    end
    elsif_ownership_expect_rejected(tree, root.ref) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, nil)
    end
  end

  it "rejects a coherent later real end shared by every chain arm" do
    source = elsif_ownership_source
    _, tree, root, _ = elsif_ownership_chain(source, "coherent-later-end-mutant")
    arena, detached_root, detached_nodes = elsif_ownership_rebase_subtree(tree, root)
    wrong_end_start = source.rindex("end").not_nil!.to_i64
    wrong_end = AdamasV2::SourceSpan.new(tree.revision, wrong_end_start, wrong_end_start + 3)
    elsif_ownership_text(elsif_ownership_parse(source, "coherent-later-end-check"), wrong_end).should eq("end")

    chain_members = detached_nodes.select { |node| node.kind.if? && !node.end_span.nil? }
    chain_members.size.should eq(2)
    revised_nodes = detached_nodes.map do |node|
      if node.kind.if? && !node.end_span.nil?
        extended = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, wrong_end.end_byte)
        elsif_ownership_clone(node, node.kind, extended, node.children, wrong_end)
      else
        node
      end
    end
    revised_members = revised_nodes.select { |node| node.kind.if? && !node.end_span.nil? }
    revised_members.size.should eq(2)
    revised_members.each do |member|
      member.span.end_byte.should eq(wrong_end.end_byte)
      member.end_span.not_nil!.should eq(wrong_end)
    end

    expect_raises(ArgumentError, "if/elsif chain end span must match the source-authenticated final end") do
      AdamasV2::SyntaxTree.new(tree.revision, arena, detached_root, revised_nodes)
    end
  end

  it "does not grant shared-end authority to an ordinary nested If after else" do
    source = <<-CRYSTAL
      class IfChainNestedElseOwnership
        def choose(outer : Bool, inner : Bool) : Int32
          if outer
            1
          else
            if inner
              2
            else
              3
            end
          end
        end
      end
      CRYSTAL
    result = elsif_ownership_parse(source, "ordinary-nested-else")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find { |node| node.kind.if? && elsif_ownership_text(result, node.span).starts_with?("if outer") }.not_nil!
    nested = tree.resolve(outer.children[2])
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    nested.end_span.not_nil!.start_byte.should_not eq(outer.end_span.not_nil!.start_byte)
    nested.end_span.not_nil!.end_byte.should_not eq(outer.end_span.not_nil!.end_byte)
    elsif_ownership_expect_rejected(tree, nested.ref) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, outer.end_span)
    end
  end

  it "rejects an If-to-Unless kind mutation at the ordinary public shape guard" do
    _, tree, root, _ = elsif_ownership_chain(elsif_ownership_source, "kind-mutant")
    elsif_ownership_expect_rejected(tree, root.ref) do |node|
      elsif_ownership_clone(node, AdamasV2::SyntaxNodeKind::Unless, node.span, node.children, node.end_span)
    end
  end

  it "rejects each non-control metadata field independently at its earliest public guard" do
    _, tree, root, _ = elsif_ownership_chain(elsif_ownership_source, "neutral-metadata-mutants")
    common_control_message = "If requires condition, then, and else slots without unrelated metadata"

    elsif_ownership_expect_message(tree, root.ref, "only NumberLiteral nodes may carry integer spelling metadata") do |node|
      elsif_ownership_clone(
        node,
        node.kind,
        node.span,
        node.children,
        node.end_span,
        integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
      )
    end
    elsif_ownership_expect_message(tree, root.ref, "only Block, BeginRescue, RescueArm, BeginEnsure, EnsureArm, MethodBlockParameter, and ProcType nodes may carry a header span") do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, header_span: node.span)
    end
    elsif_ownership_expect_message(tree, root.ref, "only Block nodes may carry block-parameter metadata") do |node|
      block_parameter = AdamasV2::BlockParameterMetadata.new("fake", node.span)
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, block_parameters: [block_parameter])
    end

    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, name: "forged")
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, value: "forged")
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, call_form: AdamasV2::CallForm::Operator)
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, name_span: node.span)
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, path_is_absolute: true)
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, is_struct: true)
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, is_abstract: true)
    end
    elsif_ownership_expect_message(tree, root.ref, common_control_message) do |node|
      elsif_ownership_clone(node, node.kind, node.span, node.children, node.end_span, visibility: AdamasV2::DeclarationVisibility::Private)
    end
  end

  it "rejects an arm whose span no longer owns the elsif marker even when all tree references remain" do
    result, tree, _, following = elsif_ownership_chain(elsif_ownership_source, "span-mutant")
    wrong_start = following.span.start_byte + 1
    shortened = AdamasV2::SourceSpan.new(result.revision, wrong_start, following.span.end_byte)
    elsif_ownership_expect_rejected(tree, following.ref) do |node|
      elsif_ownership_clone(node, node.kind, shortened, node.children, node.end_span)
    end
  end
end
