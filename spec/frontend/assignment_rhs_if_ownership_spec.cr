require "../spec_helper"

private def assignment_rhs_if_owner_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-rhs-if-owner-#{label}", "mem://assignment-rhs-if-owner/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def assignment_rhs_if_owner_copy(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  name : String? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    name || node.name,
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

private def assignment_rhs_if_owner_copy_end_span(
  node : AdamasV2::SyntaxNode,
  end_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    node.name,
    node.value,
    node.children,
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

private def assignment_rhs_if_owner_assignment(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    next false unless node.kind.assign? && node.children.size == 2

    tree.resolve(node.children[1]).kind.if?
  end.not_nil!
end

private def assignment_rhs_if_owner_rebase_with_source(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  forged_node_index : Int32? = nil,
) : {AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode)}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-rhs-if-owner-forged-#{label}", "mem://assignment-rhs-if-owner-forged/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "assignment-rhs-if-owner-forged-#{label}")
  old_nodes = tree.nodes
  refs = old_nodes.map_with_index { |_, index| AdamasV2::NodeRef.new(arena, index.to_i64) }
  span_for = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  end

  nodes = old_nodes.map_with_index do |node, index|
    ref = refs[index]
    span = span_for.call(node.span)
    children = node.children.map { |child| refs[child.index.to_i32] }
    if forged_node_index == index
      AdamasV2::SyntaxNode.new(ref, AdamasV2::SyntaxNodeKind::Assign, span, nil, nil, children)
    else
      name_span = node.name_span.try { |candidate| span_for.call(candidate) }
      end_span = node.end_span.try { |candidate| span_for.call(candidate) }
      header_span = node.header_span.try { |candidate| span_for.call(candidate) }
      parameters = node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
      end
      AdamasV2::SyntaxNode.new(
        ref,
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
        parameters,
        header_span
      )
    end
  end
  {revision, arena, refs[tree.root.index.to_i32], nodes}
end

private def assignment_rhs_if_owner_replace_operator(source : String, operator_start : Int32) : String
  bytes = source.to_slice.dup
  bytes[operator_start + 1] = ' '.ord.to_u8
  String.new(bytes)
end

private def assignment_rhs_if_owner_forged_postfix_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-rhs-if-postfix-forgery-#{label}", "mem://assignment-rhs-if-postfix-forgery/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "assignment-rhs-if-postfix-forgery-#{label}")
  source_bytes = source.to_slice
  value_start = source.index("value").not_nil!.to_i64
  value_end = value_start + "value".bytesize.to_i64
  then_start = source.index("flag").not_nil!.to_i64
  then_end = then_start + "flag".bytesize.to_i64
  keyword_start = source.index("if flag").not_nil!.to_i64
  condition_start = keyword_start + "if ".bytesize.to_i64
  condition_end = condition_start + "flag".bytesize.to_i64
  condition_end.should eq(source_bytes.size.to_i64)

  span = ->(start_byte : Int64, end_byte : Int64) {
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  }
  refs = Array(AdamasV2::NodeRef).new(6) do |index|
    AdamasV2::NodeRef.new(arena, index.to_i64)
  end
  nodes = [
    AdamasV2::SyntaxNode.new(
      refs[0],
      AdamasV2::SyntaxNodeKind::Var,
      span.call(value_start, value_end),
      "value",
      nil,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      refs[1],
      AdamasV2::SyntaxNodeKind::Var,
      span.call(then_start, then_end),
      "flag",
      nil,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      refs[2],
      AdamasV2::SyntaxNodeKind::Var,
      span.call(condition_start, condition_end),
      "flag",
      nil,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      refs[3],
      AdamasV2::SyntaxNodeKind::Nop,
      span.call(condition_end, condition_end),
      nil,
      nil,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      refs[4],
      AdamasV2::SyntaxNodeKind::If,
      span.call(then_start, condition_end),
      nil,
      nil,
      [refs[2], refs[1], refs[3]]
    ),
    AdamasV2::SyntaxNode.new(
      refs[5],
      AdamasV2::SyntaxNodeKind::Assign,
      span.call(value_start, condition_end),
      nil,
      nil,
      [refs[0], refs[4]]
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, refs[5], nodes)
end

describe "assignment RHS If ownership" do
  it "seals every source-discovered nested value If and leaves an ordinary statement If outside the set" do
    source = <<-CRYSTAL
      class AssignmentIfSealProbe
        def self.run(flag : Bool, nested : Bool) : Int32
          value = if flag
            if nested
              1
            else
              2
            end
          else
            3
          end
          if flag
            value
          else
            4
          end
        end
      end
      CRYSTAL
    parsed = assignment_rhs_if_owner_parse(source, "sealed-members")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = assignment_rhs_if_owner_assignment(tree)
    root = tree.resolve(assignment.children[1])
    nested = tree.resolve(root.children[1])
    ordinary = tree.nodes.find do |node|
      node.kind.if? && node.ref != root.ref && node.ref != nested.ref
    end.not_nil!

    tree.assignment_rhs_if_member?(root.ref).should be_true
    tree.assignment_rhs_if_member?(nested.ref).should be_true
    tree.assignment_rhs_if_member?(ordinary.ref).should be_false
  end

  it "does not require a non-chain source occurrence appended beyond the sealed root span" do
    fixture = File.join(__DIR__, "fixtures", "parser_source_span_assignment_rhs_if", "nested_class.cr")
    source = File.read(fixture)
    parsed = assignment_rhs_if_owner_parse(source, "omitted-source-edge")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = assignment_rhs_if_owner_assignment(tree)
    value_if = tree.resolve(assignment.children.last)

    # Rebase the same nodes and source first. This proves the metadata remap is
    # valid before the test adds an unrepresented source occurrence.
    revision, arena, root, unchanged_nodes = assignment_rhs_if_owner_rebase_with_source(
      tree,
      source,
      "unchanged-source-control"
    )
    unchanged_tree = AdamasV2::SyntaxTree.new(revision, arena, root, unchanged_nodes)
    unchanged_assignment = assignment_rhs_if_owner_assignment(unchanged_tree)
    unchanged_tree.assignment_rhs_if_member?(unchanged_tree.resolve(unchanged_assignment.children.last).ref).should be_true

    # This tree contract seals its reachable revision-owned arena. It does not
    # claim whole-revision source coverage for an unrelated occurrence appended
    # after the root span.
    appended_source = source + "\nghost = if flag\n  6\nelse\n  7\nend\n"
    rebased_revision, rebased_arena, rebased_root, rebased_nodes = assignment_rhs_if_owner_rebase_with_source(
      tree,
      appended_source,
      "appended-source-occurrence"
    )
    appended_tree = AdamasV2::SyntaxTree.new(rebased_revision, rebased_arena, rebased_root, rebased_nodes)
    appended_tree.resolve(appended_tree.root).span.end_byte.should be < appended_source.bytesize.to_i64
    appended_tree.assignment_rhs_if_member?(appended_tree.resolve(
      assignment_rhs_if_owner_assignment(appended_tree).children.last
    ).ref).should be_true
    appended_tree.nodes.any? do |node|
      node.span.start_byte >= tree.resolve(tree.root).span.end_byte
    end.should be_false
    value_if.kind.if?.should be_true
  end

  it "rejects a forged target spelling even when its source span and all edges remain unchanged" do
    fixture = File.join(__DIR__, "fixtures", "parser_source_span_assignment_rhs_if", "nested_class.cr")
    parsed = assignment_rhs_if_owner_parse(File.read(fixture), "target-spelling")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = assignment_rhs_if_owner_assignment(tree)
    target = tree.resolve(assignment.children.first)
    nodes = tree.nodes
    nodes[target.ref.index.to_i32] = assignment_rhs_if_owner_copy(target, target.children, "forged_target")

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
    error.message.should eq("Var nodes require a nonempty source-matching name and no children/value")
  end

  it "rejects a nested value If borrowing its enclosing If end span at shape validation" do
    fixture = File.join(__DIR__, "fixtures", "parser_source_span_assignment_rhs_if", "nested_class.cr")
    parsed = assignment_rhs_if_owner_parse(File.read(fixture), "borrowed-nested-end")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = assignment_rhs_if_owner_assignment(tree)
    outer = tree.resolve(assignment.children[1])
    nested = tree.resolve(outer.children[1])
    outer.kind.if?.should be_true
    nested.kind.if?.should be_true
    outer.end_span.should_not eq(nested.end_span)

    nodes = tree.nodes
    nodes[nested.ref.index.to_i32] = assignment_rhs_if_owner_copy_end_span(nested, outer.end_span)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
    error.message.not_nil!.should start_with("block if requires ordered branches and its exact owned end; got ")
  end

  it "rejects source-authored Assign nodes forged into a value-If condition or ordinary arm" do
    cases = {
      "condition" => <<-CRYSTAL,
        class AssignmentIfConditionOwnerForgeryProbe
          def self.run(flag : Bool, other : Bool) : Bool
            value = if flag == other
              true
            else
              false
            end
          end
        end
        CRYSTAL
      "ordinary-arm" => <<-CRYSTAL,
        class AssignmentIfArmOwnerForgeryProbe
          def self.run(flag : Bool, left : Bool, right : Bool) : Bool
            value = if flag
              left == right
            else
              false
            end
          end
        end
        CRYSTAL
    }

    cases.each do |label, source|
      parsed = assignment_rhs_if_owner_parse(source, "source-assignment-forgery-#{label}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      assignment = assignment_rhs_if_owner_assignment(tree)
      value_if = tree.resolve(assignment.children.last)
      forged_node = if label == "condition"
                      tree.resolve(value_if.children.first)
                    else
                      tree.resolve(value_if.children[1])
                    end
      forged_node.kind.call?.should be_true
      forged_node.name.should eq("==")
      operator_start = source.index("==").not_nil!
      forged_source = assignment_rhs_if_owner_replace_operator(source, operator_start.to_i32)
      forged_source[operator_start, 2].should eq("= ")
      # The same Assign-shaped children cannot authenticate against the
      # original equality operator bytes.
      unchanged_revision, unchanged_arena, unchanged_root, unchanged_nodes = assignment_rhs_if_owner_rebase_with_source(
        tree,
        source,
        "unchanged-operator-#{label}",
        forged_node.ref.index.to_i32
      )
      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(unchanged_revision, unchanged_arena, unchanged_root, unchanged_nodes)
      end
      error.message.should eq("Assign nodes require a source-owned variable target, value, and no payload")

      revision, arena, root, nodes = assignment_rhs_if_owner_rebase_with_source(
        tree,
        forged_source,
        "assignment-operator-#{label}",
        forged_node.ref.index.to_i32
      )
      authenticated_tree = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
      authenticated_assignment = authenticated_tree.resolve(
        authenticated_tree.resolve(assignment_rhs_if_owner_assignment(authenticated_tree).children.last).children[
          label == "condition" ? 0 : 1,
        ]
      )
      authenticated_assignment.kind.assign?.should be_true
      authenticated_assignment.children.size.should eq(2)
      authenticated_tree.assignment_rhs_if_member?(
        authenticated_tree.resolve(assignment_rhs_if_owner_assignment(authenticated_tree).children.last).ref
      ).should be_false
    end
  end

  it "does not let a line-broken statement If masquerade as an existing postfix assignment value" do
    lf_source = "value = flag\nif flag"
    {"lf" => lf_source, "crlf" => lf_source.gsub("\n", "\r\n")}.each do |label, source|
      error = expect_raises(ArgumentError) do
        assignment_rhs_if_owner_forged_postfix_tree(source, label)
      end
      error.message.should eq("if requires a validated postfix or legacy block layout")
    end
  end
end
