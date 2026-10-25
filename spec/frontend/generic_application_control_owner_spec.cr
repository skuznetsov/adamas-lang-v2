require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def generic_control_owner_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-control-owner", "mem://generic-control-owner/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_control_owner_copy(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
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
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal,
  )
end

private def generic_control_owner_nested_source : String
  <<-CR
    class Probe
      def build(flag : Bool)
        while flag
          if flag
            local = Atomic(UInt32).new(UNLOCKED)
            local
          elsif flag
            local = Atomic(UInt32).new(UNLOCKED)
            local
          else
            local = Atomic(UInt32).new(UNLOCKED)
            local
          end
        end
      end
    end
    CR
end

private def generic_control_owner_matrix_source : String
  <<-CR
    class Probe
      def build(flag : Bool)
        if Array(Int32)
          Array(Int32)
        else
          Array(Int32)
        end
        unless Array(Int32)
          Array(Int32)
        else
          Array(Int32)
        end
        while Array(Int32)
          Array(Int32)
        end
        until Array(Int32)
          Array(Int32)
        end
        grouped = (Array(Int32))
      end
    end
    CR
end

describe "GenericApplication control-expression ownership" do
  it "admits a nested While to If/elsif to Expressions to Assign receiver route" do
    source = generic_control_owner_nested_source
    result = generic_control_owner_parse(source, "nested-while-if-elsif")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    applications = tree.nodes.select(&.kind.generic_application?).sort_by(&.span.start_byte)
    applications.size.should eq(3)

    parents = Array(Int32).new(tree.node_count, -1)
    tree.nodes.each_with_index do |node, parent|
      node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
    end

    # The middle source occurrence is in the elsif branch. Check the full
    # source-owned ancestor chain without relying on a private owner probe.
    application = applications[1]
    call = tree.nodes[parents[application.ref.index.to_i32]]
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)

    assignment = tree.nodes[parents[call.ref.index.to_i32]]
    assignment.kind.assign?.should be_true
    assignment.children.last.should eq(call.ref)

    branch = tree.nodes[parents[assignment.ref.index.to_i32]]
    branch.kind.expressions?.should be_true
    branch_control = tree.nodes[parents[branch.ref.index.to_i32]]
    branch_control.kind.if?.should be_true

    outer_if = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == source.index("if flag").not_nil!.to_i64
    end.not_nil!
    elsif_if = tree.resolve(outer_if.children[2])
    elsif_if.ref.should eq(branch_control.ref)
    elsif_if.span.start_byte.should eq(branch_control.span.start_byte)

    while_node = tree.nodes.find(&.kind.while?).not_nil!
    while_node.children[1].should eq(outer_if.ref)
    tree.nodes[parents[outer_if.ref.index.to_i32]].kind.expressions?.should be_false
  end

  it "admits generic values in If/Unless branches and conditions, loop condition/body, and grouping" do
    source = generic_control_owner_matrix_source
    result = generic_control_owner_parse(source, "control-slot-matrix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.generic_application?).should eq(11)
    tree.nodes.count(&.kind.if?).should eq(1)
    tree.nodes.count(&.kind.unless?).should eq(1)
    tree.nodes.count(&.kind.while?).should eq(1)
    tree.nodes.count(&.kind.until?).should eq(1)
    tree.nodes.count(&.kind.expressions_paren?).should eq(1)
  end

  it "rejects a public tree whose If condition and branch slots are swapped" do
    result = generic_control_owner_parse(generic_control_owner_nested_source, "swapped-if-slots")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root_if = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == generic_control_owner_nested_source.index("if flag").not_nil!.to_i64
    end.not_nil!

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "generic-control-swapped-if") do |node|
        if node.ref == root_if.ref
          children = node.children
          generic_control_owner_copy(node, children: [children[1], children[0], children[2]])
        else
          node
        end
      end
    end
  end

  it "rejects a public tree whose loop condition and body slots are swapped or whose end is shortened" do
    result = generic_control_owner_parse(generic_control_owner_nested_source, "swapped-loop-slots")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "generic-control-swapped-loop") do |node|
        if node.ref == loop_node.ref
          generic_control_owner_copy(node, children: [node.children[1], node.children[0]])
        else
          node
        end
      end
    end

    shortened = AdamasV2::SourceSpan.new(
      tree.revision,
      loop_node.span.start_byte,
      loop_node.span.end_byte - 1
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "generic-control-short-loop-end") do |node|
        node.ref == loop_node.ref ? generic_control_owner_copy(node, span: shortened) : node
      end
    end
  end

  it "rejects malformed grouping and an unbacked shared-end If child edge" do
    matrix_result = generic_control_owner_parse(generic_control_owner_matrix_source, "bad-group-endpoint")
    matrix_result.status.should eq(AdamasV2::ParseStatus::Complete), matrix_result.issue.try(&.message)
    matrix_tree = matrix_result.tree.not_nil!
    grouped = matrix_tree.nodes.find(&.kind.expressions_paren?).not_nil!
    shortened_group = AdamasV2::SourceSpan.new(
      matrix_tree.revision,
      grouped.span.start_byte + 1,
      grouped.span.end_byte
    )

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(matrix_tree, "generic-control-short-group") do |node|
        node.ref == grouped.ref ? generic_control_owner_copy(node, span: shortened_group) : node
      end
    end

    source = <<-CR
      class Probe
        def build(flag : Bool)
          if flag
            local = Atomic(UInt32).new(UNLOCKED)
          elsif flag
            local = Atomic(UInt32).new(UNLOCKED)
          else
            if flag
              local = Atomic(UInt32).new(UNLOCKED)
            end
          end
        end
      end
      CR
    result = generic_control_owner_parse(source, "unbacked-if-edge")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer_if = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == source.index("if flag").not_nil!.to_i64
    end.not_nil!
    nested_if = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte > source.index("else").not_nil!.to_i64
    end.not_nil!
    shared_end = outer_if.end_span.not_nil!
    nested_else = tree.resolve(nested_if.children[2])
    shared_anchor = AdamasV2::SourceSpan.new(tree.revision, shared_end.start_byte, shared_end.start_byte)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "generic-control-unbacked-if-edge") do |node|
        if node.ref == outer_if.ref
          children = node.children
          generic_control_owner_copy(node, children: [children[0], children[1], nested_if.ref])
        elsif node.ref == nested_if.ref
          shared_span = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, shared_end.end_byte)
          generic_control_owner_copy(node, span: shared_span, end_span: shared_end)
        elsif node.ref == nested_else.ref
          generic_control_owner_copy(node, span: shared_anchor)
        else
          node
        end
      end
    end
  end
end
