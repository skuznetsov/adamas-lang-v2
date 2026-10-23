require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def interpolation_expression_result(source : String)
  unit = AdamasV2::SourceUnitKey.new("string-interpolation-spec", "mem://string-interpolation", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def interpolation_span_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32])
end

private def interpolation_copy_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, span, node.name, value, children,
    node.call_form, node.name_span, node.path_is_absolute, node.is_struct,
    node.is_abstract, node.visibility, end_span, node.integer_literal,
    node.block_parameters, header_span
  )
end

describe AdamasV2::Parser do
  it "parses one common expression and retains ordered source-authentic string pieces" do
    source = "value = \"caféλ left\\n \#{name} right\""
    result = interpolation_expression_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    string = tree.nodes.find(&.kind.interpolated_string?).not_nil!
    pieces = string.children.map { |child| tree.resolve(child) }

    pieces.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      AdamasV2::SyntaxNodeKind::StringInterpolationExpression,
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
    ])
    pieces[0].value.should eq("caféλ left\n ")
    pieces[2].value.should eq(" right")
    interpolation_span_text(tree.revision, pieces[0].span).should eq("caféλ left\\n ")
    (pieces[0].span.end_byte - pieces[0].span.start_byte).should eq("caféλ left\\n ".bytesize.to_i64)
    interpolation_span_text(tree.revision, pieces[2].span).should eq(" right")

    expression = pieces[1]
    interpolation_span_text(tree.revision, expression.span).should eq("\#{name}")
    interpolation_span_text(tree.revision, expression.header_span.not_nil!).should eq("\#{")
    interpolation_span_text(tree.revision, expression.end_span.not_nil!).should eq("}")
    expression.children.size.should eq(1)
    common_expression = tree.resolve(expression.children.first)
    common_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    common_expression.name.should eq("name")
    common_expression.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "composes nested quoted interpolation and control expressions in the same session" do
    marker = "#" + "{"
    inner_string = "\"inner " + marker + "name" + "}\""
    nested_source = "value = \"outer " + marker + inner_string + "}\""
    nested_result = interpolation_expression_result(nested_source)
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)
    nested_tree = nested_result.tree.not_nil!
    nested_strings = nested_tree.nodes.select(&.kind.interpolated_string?)
    nested_strings.size.should eq(2)

    if_source = "value = \"\#{if flag\n  1\nelsif other\n  2\nelse\n  3\nend}\""
    if_result = interpolation_expression_result(if_source)
    if_result.status.should eq(AdamasV2::ParseStatus::Complete), if_result.issue.try(&.message)
    if_tree = if_result.tree.not_nil!
    if_wrapper = if_tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    if_tree.resolve(if_wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::If)

    unless_source = "value = \"\#{unless flag\n  1\nelse\n  2\nend}\""
    unless_result = interpolation_expression_result(unless_source)
    unless_result.status.should eq(AdamasV2::ParseStatus::Complete), unless_result.issue.try(&.message)
    unless_tree = unless_result.tree.not_nil!
    unless_wrapper = unless_tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    unless_tree.resolve(unless_wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Unless)
  end

  it "admits an interpolation as a common call argument" do
    source = "consume(\"left \#{name} right\")"
    result = interpolation_expression_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    tree.resolve(call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)

    named_source = "consume(label: \"left \#{name} right\")"
    named_result = interpolation_expression_result(named_source)
    named_result.status.should eq(AdamasV2::ParseStatus::Complete), named_result.issue.try(&.message)
    named_tree = named_result.tree.not_nil!
    named_value = named_tree.nodes.find(&.kind.named_argument?).not_nil!
    named_tree.resolve(named_value.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)

    command_source = "consume \"left \#{name} right\""
    command_result = interpolation_expression_result(command_source)
    command_result.status.should eq(AdamasV2::ParseStatus::Complete), command_result.issue.try(&.message)
    command_tree = command_result.tree.not_nil!
    command = command_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    command_tree.resolve(command.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
  end

  it "composes at the root, in return bodies, and in grouped prefix control expressions" do
    marker = "#" + "{"

    root_source = "\"root " + marker + "name" + "}\""
    root_result = interpolation_expression_result(root_source)
    root_result.status.should eq(AdamasV2::ParseStatus::Complete), root_result.issue.try(&.message)
    root_result.tree.not_nil!.nodes.any?(&.kind.interpolated_string?).should be_true

    quote = 0x22_u8.chr.to_s
    method_source = "class InterpolationReturnOwner\n  def render() : String\n    return " + quote + "prefix " + marker + "name}" + quote + "\n  end\nend"
    method_result = interpolation_expression_result(method_source)
    method_result.status.should eq(AdamasV2::ParseStatus::Complete), method_result.issue.try(&.message)
    method_tree = method_result.tree.not_nil!
    method_tree.nodes.any?(&.kind.interpolated_string?).should be_true
    method_return = method_tree.nodes.find(&.kind.return?).not_nil!
    method_return.children.size.should eq(1)
    method_payload = method_tree.resolve(method_return.children.first)
    method_payload.kind.interpolated_string?.should be_true
    method_source[method_return.span.start_byte.to_i...method_return.span.end_byte.to_i].should eq("return " + quote + "prefix " + marker + "name}" + quote)

    {
      {"if", "if flag\\n  1\\nelse\\n  2\\nend", AdamasV2::SyntaxNodeKind::If},
      {"unless", "unless flag\\n  1\\nelse\\n  2\\nend", AdamasV2::SyntaxNodeKind::Unless},
    }.each do |name, body, expected_kind|
      grouped_source = "value = \"" + marker + "(" + body.gsub("\\n", "\n") + ")}" + "\""
      grouped_result = interpolation_expression_result(grouped_source)
      grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{grouped_result.issue.try(&.message)}"
      grouped_tree = grouped_result.tree.not_nil!
      wrapper = grouped_tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
      group = grouped_tree.resolve(wrapper.children.first)
      group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      grouped_tree.resolve(group.children.first).kind.should eq(expected_kind)
    end
  end

  it "admits all three transfer atoms as interpolation expressions" do
    cases = [
      {"return", "return 1", AdamasV2::SyntaxNodeKind::Return},
      {"break", "break 1", AdamasV2::SyntaxNodeKind::Break},
      {"next", "next 1", AdamasV2::SyntaxNodeKind::Next},
    ]

    cases.each do |label, body, expected_kind|
      source = "class Probe\n  def run\n    \"\#{#{body}}\"\n  end\nend\n"
      result = interpolation_expression_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"

      tree = result.tree.not_nil!
      wrappers = tree.nodes.select(&.kind.string_interpolation_expression?)
      wrappers.size.should eq(1)
      wrappers.first.children.size.should eq(1)
      transfer = tree.resolve(wrappers.first.children.first)
      transfer.kind.should eq(expected_kind)
      transfer.children.size.should eq(1)
      payload = tree.resolve(transfer.children.first)
      payload.kind.number_literal?.should be_true
      source[transfer.span.start_byte.to_i...transfer.span.end_byte.to_i].should eq(body)
    end
  end

  it "decodes measured plain-string escapes and keeps escaped interpolation markers literal" do
    escaped_quote_source = "value = \"quote: " + "\\" + "\"" + " and slash " + "\\" + "\\" + "\""
    escaped_quote_result = interpolation_expression_result(escaped_quote_source)
    escaped_quote_result.status.should eq(AdamasV2::ParseStatus::Complete), escaped_quote_result.issue.try(&.message)
    escaped_quote = escaped_quote_result.tree.not_nil!.nodes.find(&.kind.string_literal?).not_nil!
    escaped_quote.value.should eq("quote: " + "\"" + " and slash " + "\\")

    escaped_marker_source = "value = \"literal " + "\\" + "#" + "{name}\""
    escaped_marker_result = interpolation_expression_result(escaped_marker_source)
    escaped_marker_result.status.should eq(AdamasV2::ParseStatus::Complete), escaped_marker_result.issue.try(&.message)
    escaped_marker_tree = escaped_marker_result.tree.not_nil!
    escaped_marker_tree.nodes.any?(&.kind.interpolated_string?).should be_false
    escaped_marker_tree.nodes.find(&.kind.string_literal?).not_nil!.value.should eq("literal " + "#" + "{name}")

    unicode_escape_source = "value = \"\\u{03BB}\""
    unicode_escape_result = interpolation_expression_result(unicode_escape_source)
    unicode_escape_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    unicode_escape_result.tree.should be_nil
  end

  it "rejects empty and multi-expression interpolation bodies" do
    empty = interpolation_expression_result("value = \"\#{}\"")
    empty.status.should eq(AdamasV2::ParseStatus::Rejected)
    empty.tree.should be_nil

    hidden_second = interpolation_expression_result("value = \"\#{1 # hidden second expression\n2}\"")
    hidden_second.status.should eq(AdamasV2::ParseStatus::Unsupported)
    hidden_second.tree.should be_nil
  end

  it "rejects forged expression children positioned inside complete comments" do
    [
      {"leading", "value = \"\#{# 1 hidden\n1}\"", "# 1"},
      {"trailing", "value = \"\#{1 # 2 hidden\n}\"", "# 2"},
    ].each do |label, source, hidden_number_marker|
      result = interpolation_expression_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      hidden_number_start = source.index(hidden_number_marker).not_nil! + 2
      forged_span = AdamasV2::SourceSpan.new(tree.revision, hidden_number_start.to_i64, (hidden_number_start + 1).to_i64)

      expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "interpolation-comment-number-#{label}") do |node|
          if node.kind.number_literal?
            interpolation_copy_node(node, span: forged_span)
          else
            node
          end
        end
      end
    end
  end

  it "rejects a parenthesis span that borrows a closing byte from a complete comment" do
    source = "value = \"\#{(name # )\n)}\""
    result = interpolation_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    group = tree.nodes.find(&.kind.expressions_paren?).not_nil!
    hidden_close = source.index("# )").not_nil! + 2
    forged_group_span = AdamasV2::SourceSpan.new(
      tree.revision, group.span.start_byte, (hidden_close + 1).to_i64
    )

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "interpolation-comment-close") do |node|
        if node.kind.expressions_paren?
          interpolation_copy_node(node, span: forged_group_span)
        else
          node
        end
      end
    end
  end

  it "authenticates decoded text locally and keeps interpolation child references arena-owned" do
    marker = "#" + "{"
    source = "value = \"left " + marker + "name} right\""
    result = interpolation_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.any?(&.kind.string_interpolation_text?).should be_true

    string = tree.nodes.find(&.kind.interpolated_string?).not_nil!
    reordered = [string.children[1], string.children[0], string.children[2]]
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "reordered-interpolation-pieces") do |node|
        if node.kind.interpolated_string?
          interpolation_copy_node(node, children: reordered)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-interpolation-text") do |node|
        if node.kind.string_interpolation_text?
          interpolation_copy_node(node, value: "forged")
        else
          node
        end
      end
    end

    expression = tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    header = expression.header_span.not_nil!
    shifted_header = AdamasV2::SourceSpan.new(
      tree.revision, header.start_byte + 1, header.end_byte
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "shifted-interpolation-header") do |node|
        if node.kind.string_interpolation_expression?
          interpolation_copy_node(node, header_span: shifted_header)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "dropped-interpolation-closer") do |node|
        if node.kind.string_interpolation_expression?
          interpolation_copy_node(node, end_span: nil)
        else
          node
        end
      end
    end

    foreign_arena = AdamasV2::ArenaId.create(tree.revision, "foreign-interpolation-child")
    foreign_child = AdamasV2::NodeRef.new(foreign_arena, expression.children.first.index)
    nodes = tree.nodes.map do |node|
      if node.ref == expression.ref
        interpolation_copy_node(node, children: [foreign_child])
      else
        node
      end
    end

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
  end
end
