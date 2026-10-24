require "../spec_helper"

private def common_logical_result(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-logical-#{label}", "mem://common-logical/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_logical_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_logical_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  common_logical_node(node, kind, span, children, node.name_span)
end

private def common_logical_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
  name_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, kind, span, node.name, node.value, children, node.call_form,
    name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, node.end_span, node.integer_literal, node.block_parameters,
    node.header_span, node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name
  )
end

# Rebuild a mutated reachable tree in children-first order. Tests that rewire
# a parser tree must not fail first on stale arena indexes or a non-final root.
private def common_logical_rebuild(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  replacements = Hash(Int64, AdamasV2::SyntaxNode).new
  visited = Hash(Int64, Bool).new
  postorder = [] of Int64
  pending = [{tree.root.index, false}]

  until pending.empty?
    index, expanded = pending.pop
    if expanded
      postorder << index
      next
    end
    next if visited[index]?
    raise ArgumentError.new("test tree mutation encountered an out-of-range node") if index < 0 || index >= tree.nodes.size

    visited[index] = true
    original = tree.nodes[index.to_i32]
    replacement = yield original
    raise ArgumentError.new("test mutation must preserve refs until rebase") unless replacement.ref == original.ref
    replacements[index] = replacement
    pending << {index, true}
    replacement.children.reverse_each do |child|
      unless child.owner == tree.arena_id && child.index >= 0 && child.index < tree.nodes.size
        raise ArgumentError.new("test tree mutation encountered a foreign child ref")
      end
      pending << {child.index, false} unless visited[child.index]?
    end
  end

  arena = AdamasV2::ArenaId.create(tree.revision, label)
  remapped = Hash(Int64, AdamasV2::NodeRef).new
  postorder.each_with_index do |old_index, new_index|
    remapped[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end
  nodes = postorder.map do |old_index|
    original = replacements.fetch(old_index) { raise ArgumentError.new("test mutation lost a replacement node") }
    children = original.children.map do |child|
      remapped.fetch(child.index) { raise ArgumentError.new("test mutation lost a reachable child") }
    end
    AdamasV2::SyntaxNode.new(
      remapped.fetch(old_index) { raise ArgumentError.new("test mutation lost a node mapping") },
      original.kind, original.span, original.name,
      original.value, children, original.call_form, original.name_span,
      original.path_is_absolute, original.is_struct, original.is_abstract,
      original.visibility, original.end_span, original.integer_literal,
      original.block_parameters, original.header_span, original.multi_assignment_layout,
      external_parameter_name: original.external_parameter_name
    )
  end
  root = remapped.fetch(tree.root.index) { raise ArgumentError.new("test mutation lost the root mapping") }
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def common_logical_body_expression(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  body = tree.nodes.find { |node| node.kind.method_body? || node.kind.function_body? }.not_nil!
  tree.resolve(body.children.first)
end

describe "shared logical-expression and IsA ownership grammar" do
  it "admits measured IsA positions in root expressions, root callables, and nominal methods" do
    measured = {
      {"isa_left_and", "def check(value, ready)\n  value.is_a?(Int32) && ready\nend\n", "And", 0},
      {"isa_right_and", "def check(value, ready)\n  ready && value.is_a?(Int32)\nend\n", "And", 1},
      {"isa_left_or", "def check(value, ready)\n  value.is_a?(Int32) || ready\nend\n", "Or", 0},
      {"isa_right_or", "def check(value, ready)\n  ready || value.is_a?(Int32)\nend\n", "Or", 1},
      {"isa_standalone_method", "def check(value)\n  value.is_a?(Int32)\nend\n", "", -1},
      {"isa_root_bound_local", "value = 1\nready = true\nvalue.is_a?(Int32) && ready\n", "And", 0},
      {"isa_nominal_method", "class Probe\n  def check(value, ready)\n    ready && value.is_a?(Int32)\n  end\nend\n", "And", 1},
    }

    measured.each do |label, source, logical_kind, logical_slot|
      result = common_logical_result(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      predicates = tree.nodes.select(&.kind.is_a_predicate?)
      predicates.size.should eq(1), label
      predicate = predicates.first
      common_logical_text(tree, predicate.span).should eq("value.is_a?(Int32)"), label

      unless logical_kind.empty?
        logical = tree.nodes.find { |node| node.kind.to_s == logical_kind }.not_nil!
        tree.resolve(logical.children[logical_slot]).kind.is_a_predicate?.should be_true, label
        common_logical_text(tree, logical.span).should contain("is_a?(Int32)"), label
      end
    end
  end

  it "authenticates root FunctionBody and visibility-wrapped MethodBody routes" do
    function_source = "def check(value : Int32) : Bool\n  value.is_a?(Int32)\nend\n"
    function_result = common_logical_result(function_source, "root-function-body")
    function_result.status.should eq(AdamasV2::ParseStatus::Complete), function_result.issue.try(&.message)
    function_tree = function_result.tree.not_nil!
    function_tree.nodes.any?(&.kind.function_def?).should be_true
    function_tree.nodes.any?(&.kind.function_body?).should be_true
    function_tree.nodes.count(&.kind.is_a_predicate?).should eq(1)

    visibility_source = "private def check(value)\n  value.is_a?(Int32)\nend\n"
    visibility_result = common_logical_result(visibility_source, "root-visibility-method-body")
    visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), visibility_result.issue.try(&.message)
    visibility_tree = visibility_result.tree.not_nil!
    wrapper = visibility_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    predicate = visibility_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(visibility_tree, "forged-root-visibility-owner") do |node|
        if node.ref == wrapper.ref
          common_logical_node(node, node.kind, node.span, [predicate.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("VisibilityModifier")
  end

  it "rejects an IsA node transplanted from a different source revision" do
    source = "def check(value : Int32) : Bool\n  value.is_a?(Int32)\nend\n"
    result = common_logical_result(source, "is-a-transplant-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("foreign-is-a", "mem://common-logical/foreign-is-a", "root"),
      source.to_slice
    )
    foreign_span = AdamasV2::SourceSpan.new(foreign_revision, predicate.span.start_byte, predicate.span.end_byte)
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(tree, "foreign-is-a-transplant") do |node|
        node.ref == predicate.ref ? common_logical_node(node, node.kind, foreign_span, node.children) : node
      end
    end
    error.message.not_nil!.should contain("revision")
  end

  it "admits Case, PointerOf, and interpolation on a logical RHS without breaking value slots" do
    cases = {
      {"case", "def check(value, ready)\n  ready && case value\n  when 1\n    true\n  else\n    false\n  end\nend\n", "Case"},
      {"pointerof", "def check(value, ready)\n  ready && pointerof(value)\nend\n", "PointerOf"},
      {"interpolation", "def check(value, ready)\n  ready && \"v=\#{value}\"\nend\n", "InterpolatedString"},
    }

    cases.each do |label, source, expected_kind|
      result = common_logical_result(source, "rhs-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      logical = tree.nodes.find(&.kind.and?).not_nil!
      right = tree.resolve(logical.children.last)
      right.kind.to_s.should eq(expected_kind), label
      common_logical_text(tree, right.span).should_not be_empty
    end
  end

  it "preserves precedence, association, grouped ranges, and direct control-transfer positions" do
    forms = {
      {"or-and", "a || b && c", "Or", "And", "a || b && c"},
      {"and-or", "a && b || c", "Or", "And", "a && b || c"},
      {"repeat-and", "a && b && c", "And", "And", "a && b && c"},
      {"repeat-or", "a || b || c", "Or", "Or", "a || b || c"},
      {"grouped-range", "a && (b..c)", "And", "ExpressionsParen", "a && (b..c)"},
      {"range-rhs", "a && b..c", "RangeLiteral", "And", "a && b..c"},
      {"range-left", "a..b && c", "RangeLiteral", "And", "a..b && c"},
    }

    forms.each do |label, expression, root_kind, nested_kind, expected_text|
      source = "def check(a, b, c)\n  #{expression}\nend\n"
      result = common_logical_result(source, "precedence-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      root_expression = common_logical_body_expression(tree)
      root_expression.kind.to_s.should eq(root_kind), label
      common_logical_text(tree, root_expression.span).should eq(expected_text), label
      case label
      when "or-and"
        tree.resolve(root_expression.children.last).kind.to_s.should eq(nested_kind), label
      when "repeat-and", "repeat-or"
        tree.resolve(root_expression.children.first).kind.to_s.should eq(nested_kind), label
      when "and-or", "range-rhs"
        tree.resolve(root_expression.children.first).kind.to_s.should eq(nested_kind), label
      when "grouped-range", "range-left"
        tree.resolve(root_expression.children.last).kind.to_s.should eq(nested_kind), label
      end
    end

    malformed_left = {
      {"return", "def check(ready)\n  return && ready\nend\n"},
      {"break", "while ready\n  break && ready\nend\n"},
      {"next", "while ready\n  next && ready\nend\n"},
    }
    malformed_left.each do |label, source|
      result = common_logical_result(source, "transfer-left-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.root.should be_nil
    end

    valid_right = {
      {"return", "def check(ready)\n  ready && return\nend\n", "Return"},
      {"break", "while ready\n  ready && break\nend\n", "Break"},
      {"next", "while ready\n  ready && next\nend\n", "Next"},
    }
    valid_right.each do |label, source, transfer_kind|
      result = common_logical_result(source, "transfer-right-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      logical = tree.nodes.find(&.kind.and?).not_nil!
      tree.resolve(logical.children.last).kind.to_s.should eq(transfer_kind), label
    end

    valued_return = common_logical_result("def check(ready)\n  return ready && ready\nend\n", "return-valued-and")
    valued_return.status.should eq(AdamasV2::ParseStatus::Complete), valued_return.issue.try(&.message)
    valued_tree = valued_return.tree.not_nil!
    returned = common_logical_body_expression(valued_tree)
    returned.kind.return?.should be_true
    valued_tree.resolve(returned.children.first).kind.and?.should be_true
  end

  it "rejects source-shaped forgeries that cross the four logical tier boundaries" do
    and_right_result = common_logical_result("def check(a, b, c)\n  a && b || c\nend\n", "forge-and-right-or")
    and_right_result.status.should eq(AdamasV2::ParseStatus::Complete)
    and_right_tree = and_right_result.tree.not_nil!
    and_right = and_right_tree.nodes.find(&.kind.and?).not_nil!
    and_outer = and_right_tree.nodes.find(&.kind.or?).not_nil!
    vars = and_right_tree.nodes.select(&.kind.var?)
    a = vars.find { |node| node.name == "a" }.not_nil!
    b = vars.find { |node| node.name == "b" }.not_nil!
    c = vars.find { |node| node.name == "c" }.not_nil!
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(and_right_tree, "forged-and-right-or") do |node|
        if node.ref == and_outer.ref
          common_logical_node(node, AdamasV2::SyntaxNodeKind::And, node.span, [a.ref, and_right.ref])
        elsif node.ref == and_right.ref
          span = AdamasV2::SourceSpan.new(and_right_tree.revision, b.span.start_byte, c.span.end_byte)
          common_logical_node(node, AdamasV2::SyntaxNodeKind::Or, span, [b.ref, c.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")

    and_right_assoc_result = common_logical_result("def check(a, b, c)\n  a && b && c\nend\n", "forge-and-right-association")
    and_right_assoc_result.status.should eq(AdamasV2::ParseStatus::Complete)
    and_right_assoc_tree = and_right_assoc_result.tree.not_nil!
    and_nodes = and_right_assoc_tree.nodes.select(&.kind.and?).sort_by(&.span.end_byte)
    inner_and, outer_and = and_nodes
    vars = and_right_assoc_tree.nodes.select(&.kind.var?)
    a = vars.find { |node| node.name == "a" }.not_nil!
    b = vars.find { |node| node.name == "b" }.not_nil!
    c = vars.find { |node| node.name == "c" }.not_nil!
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(and_right_assoc_tree, "forged-and-right-association") do |node|
        if node.ref == outer_and.ref
          common_logical_node(node, node.kind, node.span, [a.ref, inner_and.ref])
        elsif node.ref == inner_and.ref
          span = AdamasV2::SourceSpan.new(and_right_assoc_tree.revision, b.span.start_byte, c.span.end_byte)
          common_logical_node(node, node.kind, span, [b.ref, c.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")

    ungrouped_range_result = common_logical_result("def check(a, b, c)\n  a && b..c\nend\n", "forge-and-range-right")
    ungrouped_range_result.status.should eq(AdamasV2::ParseStatus::Complete)
    ungrouped_range_tree = ungrouped_range_result.tree.not_nil!
    and_node = ungrouped_range_tree.nodes.find(&.kind.and?).not_nil!
    range_node = ungrouped_range_tree.nodes.find(&.kind.range_literal?).not_nil!
    vars = ungrouped_range_tree.nodes.select(&.kind.var?)
    a = vars.find { |node| node.name == "a" }.not_nil!
    b = vars.find { |node| node.name == "b" }.not_nil!
    c = vars.find { |node| node.name == "c" }.not_nil!
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(ungrouped_range_tree, "forged-and-range-right") do |node|
        if node.kind.method_body?
          common_logical_node(node, node.kind, node.span, [and_node.ref])
        elsif node.ref == and_node.ref
          common_logical_node(node, node.kind, range_node.span, [a.ref, range_node.ref])
        elsif node.ref == range_node.ref
          range_span = AdamasV2::SourceSpan.new(ungrouped_range_tree.revision, b.span.start_byte, c.span.end_byte)
          common_logical_node(node, node.kind, range_span, [b.ref, c.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")

    and_left_result = common_logical_result("def check(a, b, c)\n  a || b && c\nend\n", "forge-and-left-or")
    and_left_result.status.should eq(AdamasV2::ParseStatus::Complete)
    and_left_tree = and_left_result.tree.not_nil!
    and_left = and_left_tree.nodes.find(&.kind.and?).not_nil!
    and_left_outer = and_left_tree.nodes.find(&.kind.or?).not_nil!
    vars = and_left_tree.nodes.select(&.kind.var?)
    a = vars.find { |node| node.name == "a" }.not_nil!
    b = vars.find { |node| node.name == "b" }.not_nil!
    c = vars.find { |node| node.name == "c" }.not_nil!
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(and_left_tree, "forged-and-left-or") do |node|
        if node.ref == and_left_outer.ref
          common_logical_node(node, AdamasV2::SyntaxNodeKind::And, node.span, [and_left.ref, c.ref])
        elsif node.ref == and_left.ref
          span = AdamasV2::SourceSpan.new(and_left_tree.revision, a.span.start_byte, b.span.end_byte)
          common_logical_node(node, AdamasV2::SyntaxNodeKind::Or, span, [a.ref, b.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")

    or_right_result = common_logical_result("def check(a, b, c)\n  a || b || c\nend\n", "forge-or-right-or")
    or_right_result.status.should eq(AdamasV2::ParseStatus::Complete)
    or_right_tree = or_right_result.tree.not_nil!
    ors = or_right_tree.nodes.select(&.kind.or?).sort_by(&.span.end_byte)
    inner_or, outer_or = ors
    vars = or_right_tree.nodes.select(&.kind.var?)
    a = vars.find { |node| node.name == "a" }.not_nil!
    b = vars.find { |node| node.name == "b" }.not_nil!
    c = vars.find { |node| node.name == "c" }.not_nil!
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(or_right_tree, "forged-or-right-or") do |node|
        if node.ref == outer_or.ref
          common_logical_node(node, AdamasV2::SyntaxNodeKind::Or, node.span, [a.ref, inner_or.ref])
        elsif node.ref == inner_or.ref
          span = AdamasV2::SourceSpan.new(or_right_tree.revision, b.span.start_byte, c.span.end_byte)
          common_logical_node(node, AdamasV2::SyntaxNodeKind::Or, span, [b.ref, c.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("Or requires two source-ordered operands and an exact || operator")

    or_left_result = common_logical_result("def check(ready, flag)\n  return ready || flag\nend\n", "forge-or-left-return")
    or_left_result.status.should eq(AdamasV2::ParseStatus::Complete)
    or_left_tree = or_left_result.tree.not_nil!
    returned = or_left_tree.nodes.find(&.kind.return?).not_nil!
    logical = or_left_tree.nodes.find(&.kind.or?).not_nil!
    vars = or_left_tree.nodes.select(&.kind.var?)
    ready = vars.find { |node| node.name == "ready" }.not_nil!
    flag = vars.find { |node| node.name == "flag" }.not_nil!
    short_return_span = AdamasV2::SourceSpan.new(or_left_tree.revision, returned.span.start_byte, ready.span.end_byte)
    error = expect_raises(ArgumentError) do
      common_logical_rebuild(or_left_tree, "forged-or-left-return") do |node|
        if node.kind.method_body?
          common_logical_node(node, node.kind, node.span, [logical.ref])
        elsif node.ref == logical.ref
          common_logical_node(node, node.kind, returned.span, [returned.ref, flag.ref])
        elsif node.ref == returned.ref
          common_logical_node(node, node.kind, short_return_span, [ready.ref])
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("Or requires two source-ordered operands and an exact || operator")
  end
end
