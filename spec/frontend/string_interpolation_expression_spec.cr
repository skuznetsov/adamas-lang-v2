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
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, kind, span, node.name, value, children,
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

  it "admits a bare command literal at the common expression boundary" do
    source = "`echo hi`"
    result = interpolation_expression_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    command = tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    command.span.start_byte.should eq(0_i64)
    command.span.end_byte.should eq(source.bytesize.to_i64)
    interpolation_span_text(tree.revision, command.span).should eq(source)
    command.name.should be_nil
    command.name_span.should be_nil
    command.value.should be_nil
    command.header_span.should be_nil
    command.end_span.should be_nil
    command.children.size.should eq(1)
    text = tree.resolve(command.children.first)
    text.kind.should eq(AdamasV2::SyntaxNodeKind::StringInterpolationText)
    text.value.should eq("echo hi")
    interpolation_span_text(tree.revision, text.span).should eq("echo hi")

    empty_result = interpolation_expression_result("``")
    empty_result.status.should eq(AdamasV2::ParseStatus::Complete), empty_result.issue.try(&.message)
    empty_tree = empty_result.tree.not_nil!
    empty_command = empty_tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    empty_command.children.should be_empty
    interpolation_span_text(empty_tree.revision, empty_command.span).should eq("``")

    multiline_source = "`echo\nhi`"
    multiline_result = interpolation_expression_result(multiline_source)
    multiline_result.status.should eq(AdamasV2::ParseStatus::Complete), multiline_result.issue.try(&.message)
    multiline_tree = multiline_result.tree.not_nil!
    multiline_command = multiline_tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    multiline_command.children.size.should eq(1)
    multiline_text = multiline_tree.resolve(multiline_command.children.first)
    multiline_text.value.should eq("echo\nhi")
    interpolation_span_text(multiline_tree.revision, multiline_text.span).should eq("echo\nhi")
  end

  it "keeps command text and interpolation pieces ordered with exact delimiter spans" do
    source = "`echo \#{nested_call()} tail`"
    result = interpolation_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    command = tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    command.span.start_byte.should eq(0_i64)
    command.span.end_byte.should eq(source.bytesize.to_i64)
    pieces = command.children.map { |child| tree.resolve(child) }
    pieces.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      AdamasV2::SyntaxNodeKind::StringInterpolationExpression,
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
    ])
    pieces[0].value.should eq("echo ")
    pieces[2].value.should eq(" tail")
    interpolation_span_text(tree.revision, pieces[0].span).should eq("echo ")
    interpolation_span_text(tree.revision, pieces[1].span).should eq("\#{nested_call()}")
    interpolation_span_text(tree.revision, pieces[1].header_span.not_nil!).should eq("\#{")
    interpolation_span_text(tree.revision, pieces[1].end_span.not_nil!).should eq("}")
    interpolation_span_text(tree.revision, pieces[2].span).should eq(" tail")
    pieces[1].children.size.should eq(1)
    call = tree.resolve(pieces[1].children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("nested_call")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    interpolation_only = interpolation_expression_result("`\#{nested_call()}`")
    interpolation_only.status.should eq(AdamasV2::ParseStatus::Complete), interpolation_only.issue.try(&.message)
    interpolation_only_command = interpolation_only.tree.not_nil!.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    interpolation_only_command.children.size.should eq(1)
    interpolation_only.tree.not_nil!.resolve(interpolation_only_command.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::StringInterpolationExpression)
  end

  it "keeps unsupported command escapes out of published command trees" do
    [
      "\\q",
      "\\x41",
      "\\u{03BB}",
    ].each do |raw_escape|
      source = "value = `" + raw_escape + "`"
      result = interpolation_expression_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{raw_escape}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
    end

    escaped_grave_source = "value = `left \\` right`"
    escaped_grave_result = interpolation_expression_result(escaped_grave_source)
    escaped_grave_result.status.should eq(AdamasV2::ParseStatus::Complete), escaped_grave_result.issue.try(&.message)
    escaped_grave_tree = escaped_grave_result.tree.not_nil!
    escaped_grave = escaped_grave_tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    escaped_grave_text = escaped_grave_tree.resolve(escaped_grave.children.first)
    escaped_grave_text.value.should eq("left ` right")
    escaped_grave.span.end_byte.should eq(escaped_grave_source.bytesize.to_i64)

    marker = "#" + "{" + "ghost}"
    escaped_marker_source = "value = `literal \\" + marker + "`"
    escaped_marker_result = interpolation_expression_result(escaped_marker_source)
    escaped_marker_result.status.should eq(AdamasV2::ParseStatus::Complete), escaped_marker_result.issue.try(&.message)
    escaped_marker_tree = escaped_marker_result.tree.not_nil!
    escaped_marker = escaped_marker_tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    escaped_marker.children.size.should eq(1)
    escaped_marker_text = escaped_marker_tree.resolve(escaped_marker.children.first)
    escaped_marker_text.kind.should eq(AdamasV2::SyntaxNodeKind::StringInterpolationText)
    escaped_marker_tree.nodes.any?(&.kind.string_interpolation_expression?).should be_false
    escaped_marker_text.value.should eq("literal " + marker)

    ordinary_string = interpolation_expression_result("value = \"\\q\"")
    ordinary_string.status.should eq(AdamasV2::ParseStatus::Unsupported)
    ordinary_string.tree.should be_nil
  end

  it "composes command literals in ordinary expressions and inside command interpolation" do
    [
      {"`root command`", "CommandLiteral"},
      {"consume(`argument`)", "CommandLiteral"},
      {"value = (`grouped`)", "CommandLiteral"},
      {"value = {{ `macro command` }}", "CommandLiteral"},
      {"value = `command` && true", "CommandLiteral"},
      {"value = `command`.size", "CommandLiteral"},
    ].each do |source, kind_name|
      result = interpolation_expression_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.nodes.any? { |node| node.kind.to_s == kind_name }.should be_true
    end

    marker = "#" + "{"
    source = "value = `echo " + marker + "\"quoted " + marker + "nested_call()}\"}" + "`"
    result = interpolation_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    command = tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
    command.span.end_byte.should eq(source.bytesize.to_i64)
    command.children.size.should eq(2)
    tree.resolve(command.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::StringInterpolationText)
    outer_piece = tree.resolve(command.children[1])
    outer_piece.kind.should eq(AdamasV2::SyntaxNodeKind::StringInterpolationExpression)
    nested_string = tree.resolve(outer_piece.children.first)
    nested_string.kind.interpolated_string?.should be_true
    tree.nodes.count(&.kind.string_interpolation_expression?).should eq(2)
    nested_call = tree.nodes.find { |node| node.kind.call? && node.name == "nested_call" }.not_nil!
    interpolation_span_text(tree.revision, nested_call.span).should eq("nested_call()")

    marker = "#" + "{"
    nested_command_source = "value = `outer " + marker + "`inner`}" + "`"
    nested_command_result = interpolation_expression_result(nested_command_source)
    nested_command_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_command_result.issue.try(&.message)
    nested_command_tree = nested_command_result.tree.not_nil!
    commands = nested_command_tree.nodes.select { |node| node.kind.to_s == "CommandLiteral" }.sort_by(&.span.start_byte)
    commands.size.should eq(2)
    outer_command, inner_command = commands
    interpolation_span_text(nested_command_tree.revision, outer_command.span).should eq("`outer " + marker + "`inner`}`")
    outer_pieces = outer_command.children.map { |child| nested_command_tree.resolve(child) }
    outer_pieces.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      AdamasV2::SyntaxNodeKind::StringInterpolationExpression,
    ])
    outer_pieces.first.value.should eq("outer ")
    interpolation_span_text(nested_command_tree.revision, inner_command.span).should eq("`inner`")
    inner_command.children.size.should eq(1)
    nested_command_tree.resolve(inner_command.children.first).value.should eq("inner")
    nested_command_tree.resolve(outer_pieces.last.children.first).ref.should eq(inner_command.ref)
  end

  it "refuses malformed and unterminated command delimiters without a tree" do
    [
      "value = `unterminated",
      "value = `dangling\\",
      "value = `\\u{}`",
      "value = `" + "#" + "{" + "missing`",
    ].each do |source|
      result = interpolation_expression_result(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
    end
  end

  it "authenticates command closes, decoded pieces, and the backtick delimiter" do
    source = "first = `one`\nsecond = `two`"
    result = interpolation_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    commands = tree.nodes.select { |node| node.kind.to_s == "CommandLiteral" }.sort_by(&.span.start_byte)
    commands.size.should eq(2)
    first, second = commands

    borrowed_close = AdamasV2::SourceSpan.new(tree.revision, first.span.start_byte, second.span.end_byte)
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "borrowed-command-close") do |node|
        if node.ref == first.ref
          interpolation_copy_node(node, span: borrowed_close)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-command-text") do |node|
        if node.kind.string_interpolation_text? && node.value == "one"
          interpolation_copy_node(node, value: "won")
        else
          node
        end
      end
    end

    ordinary = interpolation_expression_result("\"echo\"")
    ordinary.status.should eq(AdamasV2::ParseStatus::Complete), ordinary.issue.try(&.message)
    ordinary_tree = ordinary.tree.not_nil!
    ordinary_root = ordinary_tree.resolve(ordinary_tree.root)
    command_kind = first.kind
    forged = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(ordinary_tree, "ordinary-string-as-command") do |node|
        if node.ref == ordinary_root.ref
          interpolation_copy_node(node, kind: command_kind, value: nil)
        else
          node
        end
      end
    end
    forged.message.not_nil!.should contain("CommandLiteral")
  end

  it "does not treat backticks inside comments, quoted text, or macro text as command delimiters" do
    sources = [
      {"comment", "# ignored `real`\nvalue = `real`"},
      {"quoted string", "literal = \"ignored `real`\"\nvalue = `real`"},
    ]

    sources.each do |label, source|
      result = interpolation_expression_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      commands = tree.nodes.select { |node| node.kind.to_s == "CommandLiteral" }
      commands.size.should eq(1), label
      command = commands.first
      command_start = source.byte_index("`real`").not_nil!
      forged_command_span = AdamasV2::SourceSpan.new(
        tree.revision, command_start.to_i64, (command_start + "`real`".bytesize).to_i64
      )
      forged_text_span = AdamasV2::SourceSpan.new(
        tree.revision, (command_start + 1).to_i64, (command_start + 5).to_i64
      )

      forged_message = nil.as(String?)
      begin
        SyntaxTreeMutationHelpers.rebase_reachable(tree, command.ref, "hidden-command-delimiter-#{label}") do |node|
          if node.ref == command.ref
            interpolation_copy_node(node, span: forged_command_span)
          elsif node.kind.string_interpolation_text?
            interpolation_copy_node(node, span: forged_text_span)
          else
            node
          end
        end
      rescue error : ArgumentError
        forged_message = error.message
      end
      forged_message.should_not be_nil, label
      forged_message.not_nil!.should contain("CommandLiteral")
    end

    macro_source = "macro ignored\n  raw = `real`\nend\nvalue = `real`"
    macro_result = interpolation_expression_result(macro_source)
    macro_result.status.should eq(AdamasV2::ParseStatus::Complete), macro_result.issue.try(&.message)
    macro_tree = macro_result.tree.not_nil!
    macro_commands = macro_tree.nodes.select { |node| node.kind.to_s == "CommandLiteral" }
    macro_commands.size.should eq(1)
    actual_command_start = macro_source.byte_index("value = `real`").not_nil! + "value = ".bytesize
    macro_commands.first.span.start_byte.should eq(actual_command_start.to_i64)
    interpolation_span_text(macro_tree.revision, macro_commands.first.span).should eq("`real`")
  end
end
