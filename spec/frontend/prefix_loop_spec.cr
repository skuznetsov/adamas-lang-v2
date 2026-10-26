require "../spec_helper"

private def prefix_loop_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("prefix-loop-spec", "mem://prefix-loop/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def prefix_loop_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def prefix_loop_fixture_sources : Hash(String, String)
  {
    "nominal_while"                 => "class PrefixLoopProbe\n  def while_loop(flag)\n    while flag\n      break\n    end\n  end\nend\n",
    "nominal_until"                 => "class PrefixLoopProbe\n  def until_loop(flag)\n    until flag\n      break\n    end\n  end\nend\n",
    "mixed_nested_transfers"        => "class PrefixLoopProbe\n  def nested(flag_a, flag_b)\n    while flag_a\n      until flag_b\n        break\n      end\n      next\n    end\n  end\nend\n",
    "return_under_until_if"         => "class PrefixLoopProbe\n  def result(stop, choose)\n    until stop\n      if choose\n        return 1\n      else\n        return 2\n      end\n    end\n  end\nend\n",
    "empty_until"                   => "class PrefixLoopProbe\n  def empty(flag)\n    until flag\n    end\n  end\nend\n",
    "semicolon_until"               => "class PrefixLoopProbe\n  def semicolon(flag)\n    until flag; tick; end\n  end\nend\n",
    "until_inside_call_block"       => "class PrefixLoopProbe\n  def inside_block(items, stop)\n    items.each do |item|\n      until stop\n        next\n      end\n    end\n  end\nend\n",
    "missing_end"                   => "class PrefixLoopProbe\n  def missing(flag)\n    until flag\n      tick\n  end\nend\n",
    "until_do_separator"            => "class PrefixLoopProbe\n  def do_separator(flag)\n    until flag do\n      tick\n    end\n  end\nend\n",
    "empty_polarity_pair"           => "class PrefixLoopControlsProbe\n  def empty_pair(flag)\n    while flag\n    end\n    until flag\n    end\n  end\nend\n",
    "both_polarities_in_call_block" => "class PrefixLoopControlsProbe\n  def both_in_block(items, first, second)\n    items.each do |item|\n      while first\n        next\n      end\n      until second\n        next\n      end\n    end\n  end\nend\n",
    "outer_while_inner_until_block" => "class PrefixLoopControlsProbe\n  def outer_while_inner_until(items, outer, inner)\n    while outer\n      items.each do |item|\n        until inner\n          break\n          next\n        end\n      end\n    end\n  end\nend\n",
    "outer_until_inner_while_block" => "class PrefixLoopControlsProbe\n  def outer_until_inner_while(items, outer, inner)\n    until outer\n      items.each do |item|\n        while inner\n          break\n          next\n        end\n      end\n    end\n  end\nend\n",
    "while_variable_do"             => "class PrefixLoopControlsProbe\n  def while_variable_do(flag)\n    while flag do\n      tick\n    end\n  end\nend\n",
    "until_variable_do"             => "class PrefixLoopControlsProbe\n  def until_variable_do(flag)\n    until flag do\n      tick\n    end\n  end\nend\n",
    "while_call_do"                 => "class PrefixLoopControlsProbe\n  def while_call_do(flag)\n    while predicate(flag) do\n      tick\n    end\n  end\nend\n",
    "until_call_do"                 => "class PrefixLoopControlsProbe\n  def until_call_do(flag)\n    until predicate(flag) do\n      tick\n    end\n  end\nend\n",
    "outer_loop_block_no_inner"     => "class PrefixLoopControlsProbe\n  def block_reset(outer, items)\n    while outer\n      items.each do |item|\n        break\n        next\n      end\n    end\n  end\nend\n",
    "outer_loop_proc_no_inner"      => "class PrefixLoopControlsProbe\n  def proc_reset(outer)\n    while outer\n      callback = -> { break; next }\n    end\n  end\nend\n",
  }
end

private def prefix_loop_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "While" || node.kind.to_s == "Until" }.sort_by(&.span.start_byte)
end

private def prefix_loop_contains?(tree : AdamasV2::SyntaxTree, ancestor : AdamasV2::SyntaxNode, target : AdamasV2::SyntaxNode) : Bool
  return true if ancestor.ref == target.ref

  ancestor.children.any? do |child|
    prefix_loop_contains?(tree, tree.resolve(child), target)
  end
end

private def prefix_loop_extended_control_sources : Hash(String, String)
  {
    "top_level_until"                      => "until true\n1\nend\n",
    "function_body_until"                  => "def prefix_loop_function(flag : Bool) : Bool\n  until flag\n    flag\n  end\nend\n",
    "condition_assignment_both_polarities" => "class PrefixLoopConditionAssignmentProbe\n  def while_condition : Bool\n    while selected = false\n      selected\n    end\n    selected\n  end\n  def until_condition : Bool\n    until selected = false\n      selected\n    end\n    selected\n  end\nend\n",
  }
end

private def prefix_loop_copy_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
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
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def prefix_loop_tree_with_nodes(
  tree : AdamasV2::SyntaxTree,
  nodes : Array(AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "common prefix-loop source forms" do
  it "admits the twelve measured whole-source AST forms with ordered condition and body children" do
    sources = prefix_loop_fixture_sources
    sources.keys.sort.should eq([
      "both_polarities_in_call_block",
      "empty_polarity_pair",
      "empty_until",
      "missing_end",
      "mixed_nested_transfers",
      "nominal_until",
      "nominal_while",
      "outer_loop_block_no_inner",
      "outer_loop_proc_no_inner",
      "outer_until_inner_while_block",
      "outer_while_inner_until_block",
      "return_under_until_if",
      "semicolon_until",
      "until_call_do",
      "until_do_separator",
      "until_inside_call_block",
      "until_variable_do",
      "while_call_do",
      "while_variable_do",
    ])

    expected_kinds = {
      "nominal_while"                 => ["While"],
      "nominal_until"                 => ["Until"],
      "mixed_nested_transfers"        => ["While", "Until"],
      "return_under_until_if"         => ["Until"],
      "empty_until"                   => ["Until"],
      "semicolon_until"               => ["Until"],
      "until_inside_call_block"       => ["Until"],
      "empty_polarity_pair"           => ["While", "Until"],
      "both_polarities_in_call_block" => ["While", "Until"],
      "outer_while_inner_until_block" => ["While", "Until"],
      "outer_until_inner_while_block" => ["Until", "While"],
      "outer_loop_block_no_inner"     => ["While"],
      "outer_loop_proc_no_inner"      => ["While"],
    }
    empty_body_cases = ["empty_until", "empty_polarity_pair"]
    failures = [] of String

    expected_kinds.each do |id, kinds|
      source = sources[id]
      result = prefix_loop_parse(source, id)
      if !result.status.complete? || result.tree.nil?
        failures << "#{id}: expected Complete, got #{result.status} (#{result.issue.try(&.message)})"
        next
      end
      tree = result.tree.not_nil!

      loops = prefix_loop_nodes(tree)
      actual_kinds = loops.map(&.kind.to_s)
      unless actual_kinds == kinds
        failures << "#{id}: expected loop order #{kinds}, got #{actual_kinds}"
        next
      end

      loops.each do |loop_node|
        keyword = loop_node.kind.to_s.downcase
        loop_text = prefix_loop_source_text(result, loop_node.span)
        unless loop_text.starts_with?(keyword) && loop_text.ends_with?("end")
          failures << "#{id}: #{keyword} span must include its matching opener and end"
          next
        end
        unless loop_node.children.size == 2
          failures << "#{id}: #{keyword} must expose condition then body"
          next
        end

        condition = tree.resolve(loop_node.children[0])
        body = tree.resolve(loop_node.children[1])
        if condition.span.end_byte > body.span.start_byte
          failures << "#{id}: #{keyword} body precedes or overlaps its condition"
        end
        if body.span.start_byte < loop_node.span.start_byte || body.span.end_byte > loop_node.span.end_byte - 3
          failures << "#{id}: #{keyword} body escapes its source-owned loop span"
        end
        if body.kind.nop? != empty_body_cases.includes?(id)
          failures << "#{id}: empty-body Nop representation disagrees with the fixture"
        end
        if body.kind.nop? && body.span.start_byte != body.span.end_byte
          failures << "#{id}: empty-body Nop must have a zero-width source anchor"
        end
      end
    end

    failures.should be_empty, failures.join("\n")
  end

  it "keeps Proc-body transfer atoms source-owned without assigning loop targets" do
    source = prefix_loop_fixture_sources["outer_loop_proc_no_inner"]
    result = prefix_loop_parse(source, "outer-loop-proc-no-inner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    loop_node = prefix_loop_nodes(tree).first
    loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    prefix_loop_source_text(result, loop_node.span).should contain("while outer")
    assignment = tree.nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2

      target = tree.resolve(node.children.first)
      target.kind.var? && target.name == "callback"
    end.not_nil!
    prefix_loop_contains?(tree, tree.resolve(loop_node.children.last), assignment).should be_true

    literal = tree.resolve(assignment.children.last)
    literal.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteral)
    literal.children.map { |child| tree.resolve(child).kind.to_s }.should eq([
      "ProcLiteralArrow",
      "ProcLiteralBody",
    ])
    prefix_loop_source_text(result, literal.span).should eq("-> { break; next }")
    body = tree.resolve(literal.children.last)
    prefix_loop_source_text(result, body.span).should eq("{ break; next }")
    body.children.map { |child| tree.resolve(child).kind.to_s }.should eq(["Break", "Next"])
    body.children.each_with_index do |child, index|
      transfer = tree.resolve(child)
      prefix_loop_source_text(result, transfer.span).should eq(index == 0 ? "break" : "next")
      (transfer.span.start_byte >= body.span.start_byte).should be_true
      (transfer.span.end_byte <= body.span.end_byte).should be_true
    end
    (literal.span.start_byte >= loop_node.span.start_byte).should be_true
    (literal.span.end_byte <= loop_node.span.end_byte).should be_true
  end

  it "does not publish a tree for the six measured malformed or unadmitted do forms" do
    sources = prefix_loop_fixture_sources
    [
      "missing_end",
      "until_do_separator",
      "while_variable_do",
      "until_variable_do",
      "while_call_do",
      "until_call_do",
    ].each do |id|
      result = prefix_loop_parse(sources[id], id)
      result.status.complete?.should be_false, "#{id} unexpectedly produced a complete tree"
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "retains the ordinary function-host While route" do
    source = "def prefix_loop_function(flag : Bool) : Bool\n  while flag\n    flag\n  end\nend\n"
    result = prefix_loop_parse(source, "function-host-while")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loops = prefix_loop_nodes(tree)
    loops.map(&.kind.to_s).should eq(["While"])
    source_text = prefix_loop_source_text(result, loops.first.span)
    source_text.should eq("while flag\n    flag\n  end")
  end

  it "admits top-level and FunctionBody Until while keeping native lowering fail-closed" do
    sources = prefix_loop_extended_control_sources
    top_level = prefix_loop_parse(sources["top_level_until"], "top-level-until")
    top_level.status.should eq(AdamasV2::ParseStatus::Complete), top_level.issue.try(&.message)
    top_level_tree = top_level.tree.not_nil!
    top_level_loops = prefix_loop_nodes(top_level_tree)
    top_level_loops.map(&.kind.to_s).should eq(["Until"])

    lowering = AdamasV2::ScalarLowerer.new(top_level.revision).lower(top_level_tree)
    lowering.success?.should be_false
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    function_body = prefix_loop_parse(sources["function_body_until"], "function-body-until")
    function_body.status.should eq(AdamasV2::ParseStatus::Complete), function_body.issue.try(&.message)
    function_body_loops = prefix_loop_nodes(function_body.tree.not_nil!)
    function_body_loops.map(&.kind.to_s).should eq(["Until"])
  end

  it "preserves condition-assignment bindings across both loop polarities" do
    source = prefix_loop_extended_control_sources["condition_assignment_both_polarities"]
    result = prefix_loop_parse(source, "condition-assignment-both-polarities")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    {"While", "Until"}.each do |kind|
      loop_node = prefix_loop_nodes(tree).find! { |node| node.kind.to_s == kind }
      method_node = tree.nodes.find! do |node|
        node.kind.to_s == "MethodDef" &&
          node.span.start_byte <= loop_node.span.start_byte &&
          node.span.end_byte >= loop_node.span.end_byte
      end
      condition, body = loop_node.children.map { |ref| tree.resolve(ref) }
      condition.kind.assign?.should be_true
      target, value = condition.children.map { |ref| tree.resolve(ref) }
      target.kind.var?.should be_true
      target.name.should eq("selected")
      value.kind.bool_literal?.should be_true
      value.value.should eq("false")
      body.kind.var?.should be_true
      body.name.should eq("selected")

      reads_after_condition = tree.nodes.select do |node|
        node.kind.var? && node.name == "selected" && node.ref != target.ref &&
          node.span.start_byte >= method_node.span.start_byte && node.span.end_byte <= method_node.span.end_byte &&
          node.span.start_byte > condition.span.end_byte
      end.sort_by(&.span.start_byte)
      reads_after_condition.size.should eq(2)
      reads_after_condition.first.span.start_byte.should be > loop_node.span.start_byte
      reads_after_condition.last.span.start_byte.should be > loop_node.span.end_byte
    end
  end

  it "rejects forged loop polarity, child order, matching end, and empty-body anchor" do
    complete_while = prefix_loop_parse("while true\n  1\nend\n", "forged-loop-shape")
    complete_while.status.should eq(AdamasV2::ParseStatus::Complete), complete_while.issue.try(&.message)
    while_tree = complete_while.tree.not_nil!
    while_node = prefix_loop_nodes(while_tree).first
    nodes = while_tree.nodes

    wrong_polarity = nodes.dup
    wrong_polarity[while_node.ref.index.to_i32] = prefix_loop_copy_node(
      while_node,
      AdamasV2::SyntaxNodeKind::Until,
      while_node.children,
      while_node.span
    )
    expect_raises(ArgumentError) { prefix_loop_tree_with_nodes(while_tree, wrong_polarity) }

    reversed_children = nodes.dup
    reversed_children[while_node.ref.index.to_i32] = prefix_loop_copy_node(
      while_node,
      while_node.kind,
      while_node.children.reverse,
      while_node.span
    )
    expect_raises(ArgumentError) { prefix_loop_tree_with_nodes(while_tree, reversed_children) }

    empty_while = prefix_loop_parse("while true\nend\n", "forged-empty-loop-anchor")
    empty_while.status.should eq(AdamasV2::ParseStatus::Complete), empty_while.issue.try(&.message)
    empty_tree = empty_while.tree.not_nil!
    empty_loop = prefix_loop_nodes(empty_tree).first
    empty_body = empty_tree.resolve(empty_loop.children[1])
    empty_body.kind.nop?.should be_true
    moved_anchor = empty_body.span.start_byte + 1
    moved_body_span = AdamasV2::SourceSpan.new(empty_tree.revision, moved_anchor, moved_anchor)
    moved_anchor_nodes = empty_tree.nodes
    moved_anchor_nodes[empty_body.ref.index.to_i32] = prefix_loop_copy_node(
      empty_body,
      empty_body.kind,
      empty_body.children,
      moved_body_span
    )
    expect_raises(ArgumentError) { prefix_loop_tree_with_nodes(empty_tree, moved_anchor_nodes) }

    source_with_opaque_end = "while true\n  1\n  # end\nend\n"
    opaque_end = prefix_loop_parse(source_with_opaque_end, "forged-opaque-loop-end")
    opaque_end.status.should eq(AdamasV2::ParseStatus::Complete), opaque_end.issue.try(&.message)
    opaque_tree = opaque_end.tree.not_nil!
    opaque_loop = prefix_loop_nodes(opaque_tree).first
    comment_start = source_with_opaque_end.index("# end").not_nil!.to_i64
    forged_end = comment_start + "# end".bytesize
    shortened_span = AdamasV2::SourceSpan.new(opaque_tree.revision, opaque_loop.span.start_byte, forged_end)
    opaque_nodes = opaque_tree.nodes
    opaque_nodes[opaque_loop.ref.index.to_i32] = prefix_loop_copy_node(
      opaque_loop,
      opaque_loop.kind,
      opaque_loop.children,
      shortened_span
    )
    root_node = opaque_nodes[opaque_tree.root.index.to_i32]
    if root_node.kind.expressions? && root_node.children == [opaque_loop.ref]
      opaque_nodes[opaque_tree.root.index.to_i32] = prefix_loop_copy_node(
        root_node,
        root_node.kind,
        root_node.children,
        shortened_span
      )
    end
    expect_raises(ArgumentError) { prefix_loop_tree_with_nodes(opaque_tree, opaque_nodes) }

    nested_source = "while true\n  until false\n    1\n  end\nend\n"
    nested = prefix_loop_parse(nested_source, "forged-borrowed-real-loop-end")
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    outer_loop, inner_loop = prefix_loop_nodes(nested_tree)
    outer_loop.kind.to_s.should eq("While")
    inner_loop.kind.to_s.should eq("Until")
    borrowed_end_span = AdamasV2::SourceSpan.new(
      nested_tree.revision,
      outer_loop.span.start_byte,
      inner_loop.span.end_byte
    )
    borrowed_end_nodes = nested_tree.nodes
    borrowed_end_nodes[outer_loop.ref.index.to_i32] = prefix_loop_copy_node(
      outer_loop,
      outer_loop.kind,
      outer_loop.children,
      borrowed_end_span
    )
    expect_raises(ArgumentError) { prefix_loop_tree_with_nodes(nested_tree, borrowed_end_nodes) }
  end
end
