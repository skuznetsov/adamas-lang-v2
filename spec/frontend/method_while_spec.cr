require "../spec_helper"

module AdamasV2
  # Keep the production validator private while letting this spec exercise its
  # real complete-tree refusal pass on forged node arrays.
  def self.method_while_first_unadmitted_for_spec(
    revision : SourceRevision,
    nodes : Array(SyntaxNode),
    root : NodeRef,
  ) : SyntaxNode?
    ReturnWhileOwnershipValidator.new(
      revision,
      nodes,
      root,
      IfChainSourceIndex.new(revision)
    ).first_unadmitted
  end
end

private def method_while_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-while", "mem://method-while/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_while_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def method_while_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  kind : AdamasV2::SyntaxNodeKind,
  end_span : AdamasV2::SourceSpan?,
  span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span || node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def method_while_assert_forged_outer_end_gap_rejected!(tree : AdamasV2::SyntaxTree) : Nil
  nodes = tree.nodes
  loops = nodes.select(&.kind.while?).sort_by(&.span.start_byte)
  loops.size.should eq(2)
  outer = loops.first
  inner = loops.last
  return_node = nodes.find!(&.kind.return?)
  inner_end = inner.span.end_byte
  inner_end_start = inner_end - "end".bytesize.to_i64
  String.new(tree.revision.bytes[inner_end_start.to_i...inner_end.to_i]).should eq("end")
  inner.end_span.should be_nil
  outer.end_span.should be_nil
  forged_span = AdamasV2::SourceSpan.new(tree.revision, outer.span.start_byte, inner_end)
  forged_outer = method_while_copy_node(
    outer,
    [outer.children.first, return_node.ref],
    outer.kind,
    outer.end_span,
    forged_span
  )
  nodes[outer.ref.index.to_i32] = forged_outer

  reachable = Array(Bool).new(nodes.size, false)
  pending = [tree.root.index.to_i32]
  while index = pending.pop?
    next if reachable[index]
    reachable[index] = true
    nodes[index].children.each { |child| pending << child.index.to_i32 }
  end

  old_to_new = Array(Int32).new(nodes.size, -1)
  kept = [] of Int32
  nodes.each_with_index do |_, index|
    next unless reachable[index]
    old_to_new[index] = kept.size.to_i32
    kept << index.to_i32
  end

  forged_arena = AdamasV2::ArenaId.create(tree.revision, "method-while-forged-end-gap")
  reindexed = [] of AdamasV2::SyntaxNode
  kept.each_with_index do |old_index, new_index|
    node = nodes[old_index]
    children = [] of AdamasV2::NodeRef
    node.children.each do |child|
      mapped = old_to_new[child.index.to_i32]
      raise "reachable forged-tree child was not remapped" if mapped < 0
      children << AdamasV2::NodeRef.new(forged_arena, mapped.to_i64)
    end
    reindexed << AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(forged_arena, new_index.to_i64),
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
  root = AdamasV2::NodeRef.new(forged_arena, old_to_new[tree.root.index.to_i32].to_i64)
  AdamasV2::SyntaxTree.new(tree.revision, forged_arena, root, reindexed)
end

private def method_while_fake_control_wrapper_nodes(
  tree : AdamasV2::SyntaxTree,
  wrapper_kind : AdamasV2::SyntaxNodeKind,
) : Array(AdamasV2::SyntaxNode)
  nodes = tree.nodes
  return_node = nodes.find!(&.kind.return?)
  while_index = nodes.index! do |node|
    node.kind.while? && node.children[1]? == return_node.ref
  end
  while_node = nodes[while_index]
  fake_condition_ref = AdamasV2::NodeRef.new(tree.arena_id, nodes.size.to_i64)
  fake_else_ref = AdamasV2::NodeRef.new(tree.arena_id, (nodes.size + 1).to_i64)
  fake_control_ref = AdamasV2::NodeRef.new(tree.arena_id, (nodes.size + 2).to_i64)
  condition_span = AdamasV2::SourceSpan.new(tree.revision, return_node.span.start_byte, return_node.span.start_byte)
  else_span = AdamasV2::SourceSpan.new(tree.revision, return_node.span.end_byte, return_node.span.end_byte)
  fake_condition = AdamasV2::SyntaxNode.new(
    fake_condition_ref,
    AdamasV2::SyntaxNodeKind::Nop,
    condition_span,
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  fake_else = AdamasV2::SyntaxNode.new(
    fake_else_ref,
    AdamasV2::SyntaxNodeKind::Nop,
    else_span,
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  fake_control = AdamasV2::SyntaxNode.new(
    fake_control_ref,
    wrapper_kind,
    return_node.span,
    nil,
    nil,
    [fake_condition_ref, return_node.ref, fake_else_ref],
    end_span: return_node.span
  )

  children = while_node.children
  children[1] = fake_control_ref
  nodes[while_index] = method_while_copy_node(while_node, children, while_node.kind, while_node.end_span)
  nodes << fake_condition
  nodes << fake_else
  nodes << fake_control
  nodes
end

describe "method-body while boundary" do
  it "keeps nested method-level if and while nodes source-owned with ordered children" do
    source = <<-CRYSTAL
      class MethodWhileProbe
        def run
          i = 0
          total = 0
          while i < 3
            if i == 1
              j = 0
              while j < 2
                total = total + 1
                j = j + 1
              end
            else
              total = total + i
            end
            i = i + 1
          end
          total
        end
      end
      CRYSTAL

    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loops = tree.nodes.select(&.kind.while?).sort_by(&.span.start_byte)
    loops.size.should eq(2)

    outer = loops.first
    outer.children.size.should eq(2)
    outer_condition = tree.resolve(outer.children[0])
    outer_condition.kind.call?.should be_true
    outer_body = tree.resolve(outer.children[1])
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    outer_body.children.size.should eq(2)
    conditional = tree.resolve(outer_body.children[0])
    conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    conditional.children.size.should eq(3)

    then_body = tree.resolve(conditional.children[1])
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    then_body.children.size.should eq(2)
    then_body.children.last.should eq(loops.last.ref)
    inner = tree.resolve(then_body.children.last)
    inner.children.size.should eq(2)
    tree.resolve(inner.children[0]).kind.call?.should be_true
    inner_body = tree.resolve(inner.children[1])
    inner_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    inner_body.children.size.should eq(2)

    outer_text = "while i < 3\n      if i == 1\n        j = 0\n        while j < 2\n          total = total + 1\n          j = j + 1\n        end\n      else\n        total = total + i\n      end\n      i = i + 1\n    end"
    inner_text = "while j < 2\n          total = total + 1\n          j = j + 1\n        end"
    method_while_source_text(result, outer.span).should eq(outer_text)
    method_while_source_text(result, inner.span).should eq(inner_text)
    outer.span.start_byte.should eq(source.index("while i < 3").not_nil!.to_i64)
    inner.span.start_byte.should eq(source.index("while j < 2").not_nil!.to_i64)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "admits direct, if-nested, and unless-nested While inside do blocks with source-owned spans" do
    sources = [
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              while false
                1
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              if true
                while false
                  1
                end
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              unless false
                while false
                  1
                end
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
    ]

    sources.each do |source|
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.call_with_block?).should eq(1)
      tree.nodes.count(&.kind.while?).should eq(2)
      call_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
      block = tree.resolve(call_block.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      loop_node = tree.nodes.find do |candidate|
        candidate.kind.while? && candidate.span.start_byte >= block.span.start_byte && candidate.span.end_byte <= block.span.end_byte
      end.not_nil!
      loop_node.children.size.should eq(2)
      condition = tree.resolve(loop_node.children.first)
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      condition.value.should eq("false")
      loop_body = tree.resolve(loop_node.children.last)
      loop_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      loop_body.value.should eq("1")
      (loop_node.span.start_byte >= block.span.start_byte).should be_true
      (loop_node.span.end_byte <= block.span.end_byte).should be_true
      method_while_source_text(result, loop_node.span).should start_with("while false")
      loop_end_start = loop_node.span.end_byte - "end".bytesize.to_i64
      loop_end = AdamasV2::SourceSpan.new(result.revision, loop_end_start, loop_node.span.end_byte)
      method_while_source_text(result, loop_end).should eq("end")
      method_while_source_text(result, block.end_span.not_nil!).should eq("end")
      outside_loop = tree.nodes.find do |candidate|
        candidate.kind.while? && candidate.ref != loop_node.ref
      end.not_nil!
      outside_loop.span.start_byte.should be > call_block.span.end_byte
    end
  end

  it "restores method-level while admission after an ordinary do block" do
    source = <<-CRYSTAL
      class MethodWhileCallBlockResumeProbe
        def run
          loop do
            1
          end
          i = 0
          while i < 1
            i = i + 1
          end
          i
        end
      end
      CRYSTAL

    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.while?).should eq(1)
    call_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    tree.nodes.find(&.kind.while?).not_nil!.span.start_byte.should be > call_block.span.end_byte
  end

  it "accepts a physical semicolon as a method-body while separator" do
    source = "class MethodWhileSemicolonProbe\n  def run\n    while false; 1; end\n    7\n  end\nend\n"
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop = tree.nodes.find(&.kind.while?).not_nil!
    method_while_source_text(result, loop.span).should eq("while false; 1; end")
    tree.resolve(loop.children[0]).kind.bool_literal?.should be_true
    tree.resolve(loop.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "admits direct, nested, elsif, source-extracted, and nonfinal-method Returns through ordinary method While bodies" do
    expected_returns = {
      "return_while_direct"           => 1,
      "return_while_nested"           => 2,
      "return_while_elsif"            => 2,
      "return_while_lex_scan_witness" => 1,
      "return_while_nonfinal_method"  => 1,
    }

    expected_returns.each do |name, expected_count|
      source = File.read(File.join(__DIR__, "fixtures/parser_source_span_full_file", "#{name}.cr"))
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      returns = tree.nodes.select(&.kind.return?)
      returns.size.should eq(expected_count)
      returns.each do |node|
        method_while_source_text(result, node.span).should start_with("return")
      end
      tree.nodes.count(&.kind.while?).should be > 0
    end
  end

  it "rejects Pin-invalid Return value slots and keeps callback/proc owner routes tree-free" do
    value_required_sources = [
      <<-CRYSTAL,
        class ReturnWhileConditionRefusalProbe
          def run : Int32
            while return 1
              0
            end
            0
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileAssignmentRhsRefusalProbe
          def run : Int32
            value = 0
            while true
              value = return 1
            end
            value
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileOpAssignRhsRefusalProbe
          def run : Int32
            value = 0
            while true
              value += return 1
            end
            value
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileCallArgumentRefusalProbe
          def run : Int32
            value = 0
            while true
              consume(return value)
            end
            value
          end
        end
        CRYSTAL
    ]

    value_required_sources.each do |source|
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    end

    owner_policy_sources = [
      <<-CRYSTAL,
        class ReturnWhileCallbackRefusalProbe
          def run : Int32
            while true
              consume do
                return 1
              end
            end
            0
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileProcRefusalProbe
          def run : Int32
            while true
              callback = ->(value : Int32) { return value }
            end
            0
          end
        end
        CRYSTAL
    ]

    owner_policy_sources.each do |source|
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end
  end

  it "rejects same-byte forged If and Unless wrappers without a source opener" do
    source = <<-CRYSTAL
      class ReturnWhileSameByteForgeryProbe
        def run
          while true
            return 1
          end
        end
      end
      CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    return_node = tree.nodes.find!(&.kind.return?)

    [AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless].each do |wrapper_kind|
      forged_nodes = method_while_fake_control_wrapper_nodes(tree, wrapper_kind)
      offender = AdamasV2.method_while_first_unadmitted_for_spec(tree.revision, forged_nodes, tree.root)
      offender.should_not be_nil
      offender.not_nil!.ref.should eq(return_node.ref)
    end
  end

  it "rejects Returns whose nearest route is a While condition or a non-method owner" do
    source = <<-CRYSTAL
      class ReturnWhileNearestOwnerProbe
        def run
          while true
            return 1
          end
        end
      end
      CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    return_node = tree.nodes.find!(&.kind.return?)

    condition_nodes = tree.nodes
    while_index = condition_nodes.index!(&.kind.while?)
    while_node = condition_nodes[while_index]
    while_children = while_node.children
    original_condition = while_children[0]
    while_children[0] = return_node.ref
    while_children[1] = original_condition
    condition_nodes[while_index] = method_while_copy_node(while_node, while_children, while_node.kind, while_node.end_span)
    condition_offender = AdamasV2.method_while_first_unadmitted_for_spec(tree.revision, condition_nodes, tree.root)
    condition_offender.should_not be_nil
    condition_offender.not_nil!.ref.should eq(return_node.ref)

    wrong_owner_nodes = tree.nodes
    method_index = wrong_owner_nodes.index!(&.kind.method_def?)
    method_node = wrong_owner_nodes[method_index]
    wrong_owner_nodes[method_index] = method_while_copy_node(
      method_node,
      method_node.children,
      AdamasV2::SyntaxNodeKind::FunctionDef,
      method_node.end_span
    )
    owner_offender = AdamasV2.method_while_first_unadmitted_for_spec(tree.revision, wrong_owner_nodes, tree.root)
    owner_offender.should_not be_nil
    owner_offender.not_nil!.ref.should eq(return_node.ref)
  end

  it "rejects a forged While end that hides a control token between method statements" do
    fixture = "spec/frontend/fixtures/parser_source_span_full_file/return_while_forged_end_gap.cr"
    source = File.read(fixture)
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    expect_raises(ArgumentError) do
      method_while_assert_forged_outer_end_gap_rejected!(result.tree.not_nil!)
    end
  end

  it "accepts complete comment and semicolon separators on the Return statement route" do
    source = <<-CRYSTAL
      class ReturnWhileSeparatorProbe
        def run : Int32
          while true
            return 1; 2
          end # loop end
          # method statement separator
          3
        end
      end
    CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count(&.kind.return?).should eq(1)
  end
end
