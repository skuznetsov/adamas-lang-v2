require "../spec_helper"

private def multiline_call_argument_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multiline-call-argument", "mem://multiline-call-argument/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multiline_call_argument_method(body : String) : String
  "class MultilineCallArgumentSpec\n  def evaluate : Int32\n    #{body}\n  end\nend\n"
end

private def multiline_call_argument_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def multiline_call_argument_call(tree : AdamasV2::SyntaxTree, name : String = "target") : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::ParenthesizedDirect && node.name == name
  end.not_nil!
end

private def multiline_call_argument_expect_unsupported(source : String, label : String) : Nil
  result = multiline_call_argument_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  result.tree.should be_nil
  result.root.should be_nil
end

private def multiline_call_argument_expect_rejected_at(
  source : String,
  label : String,
  expected_code : AdamasV2::ParseIssueCode,
  expected_text : String,
) : Nil
  result = multiline_call_argument_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), label
  issue = result.issue.not_nil!
  issue.code.should eq(expected_code), label
  issue_range = issue.range.as(AdamasV2::SourceSpan)
  observed = multiline_call_argument_text(result.revision, issue_range)
  observed.should eq(expected_text), label
  result.tree.should be_nil
  result.root.should be_nil
end

private def multiline_call_argument_clone_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan?
  span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
end

private def multiline_call_argument_clone_tree(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, node.ref.index),
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      children,
      node.call_form,
      multiline_call_argument_clone_span(node.name_span, revision),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      multiline_call_argument_clone_span(node.end_span, revision),
      node.integer_literal,
      parameters,
      multiline_call_argument_clone_span(node.header_span, revision)
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, AdamasV2::NodeRef.new(arena, tree.root.index), nodes)
end

describe "multiline parenthesized call arguments" do
  it "admits Pin-layout newlines and comments only at argument-list boundaries" do
    bodies = {
      {"lf-after-open", "target(\n  1\n)"},
      {"crlf-after-open", "target(\r\n  1\r\n)"},
      {"comment-after-open", "target(\n  # argument follows\n  1\n)"},
      {"lf-after-comma", "target(1,\n  2\n)"},
      {"crlf-after-comma", "target(1,\r\n  2\r\n)"},
      {"comment-after-comma", "target(1, # next argument\n  2\n)"},
      {"lf-before-close", "target(1\n)"},
      {"comment-before-close", "target(1 # closing delimiter follows\n)"},
      {"empty-multiline", "target(\n)"},
      {"nested", "target(inner(\n  1\n),\n  2\n)"},
    }

    bodies.each do |label, body|
      result = multiline_call_argument_parse(multiline_call_argument_method(body), label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should_not be_nil
    end
  end

  it "preserves ordered argument spans, the closing delimiter, and the following statement" do
    body = "target(\n  1,\n  2\n)\n7"
    source = multiline_call_argument_method(body)
    result = multiline_call_argument_parse(source, "ordered-spans")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = multiline_call_argument_call(tree)

    call.children.size.should eq(2)
    call_text = multiline_call_argument_text(result.revision, call.span)
    call_text.should eq("target(\n  1,\n  2\n)")
    call_text.should end_with(")")
    call.span.end_byte.should eq(call.span.start_byte + call_text.bytesize.to_i64)
    args = call.children.map { |child| tree.resolve(child) }
    args.map(&.value).should eq(["1", "2"])
    args.map { |argument| multiline_call_argument_text(result.revision, argument.span) }.should eq(["1", "2"])

    following = tree.nodes.find do |node|
      node.kind.expressions? && node.children.size == 2 && node.children.first == call.ref
    end.not_nil!
    next_statement = tree.resolve(following.children.last)
    next_statement.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    next_statement.value.should eq("7")
    next_statement.span.start_byte.should be > call.span.end_byte
  end

  it "keeps newline-before-comma and malformed lists tree-free" do
    multiline_call_argument_expect_rejected_at(
      multiline_call_argument_method("target(1\n, 2)"),
      "newline-before-comma",
      AdamasV2::ParseIssueCode::ExpectedRightParen,
      ","
    )
    multiline_call_argument_expect_rejected_at(
      multiline_call_argument_method("target(1 # comma cannot follow this newline\n, 2)"),
      "comment-newline-before-comma",
      AdamasV2::ParseIssueCode::ExpectedRightParen,
      ","
    )

    trailing_after_newline = multiline_call_argument_parse(
      multiline_call_argument_method("target(1,\n)"),
      "trailing-comma-after-newline"
    )
    trailing_after_newline.status.should eq(AdamasV2::ParseStatus::Complete), trailing_after_newline.issue.try(&.message)
    trailing_call = multiline_call_argument_call(trailing_after_newline.tree.not_nil!)
    trailing_call.children.size.should eq(1)
    multiline_call_argument_text(trailing_after_newline.revision, trailing_call.span).should eq("target(1,\n)")

    missing_comma_source = multiline_call_argument_method("target(\n  1\n  2\n)")
    multiline_call_argument_expect_rejected_at(
      missing_comma_source,
      "missing-comma",
      AdamasV2::ParseIssueCode::ExpectedRightParen,
      "2"
    )

    empty_middle_source = multiline_call_argument_method("target(1,\n, 2)")
    multiline_call_argument_expect_rejected_at(
      empty_middle_source,
      "empty-middle-argument",
      AdamasV2::ParseIssueCode::ExpectedExpression,
      ","
    )

    missing_close_source = multiline_call_argument_method("target(\n  1")
    multiline_call_argument_expect_rejected_at(
      missing_close_source,
      "missing-close-before-method-end",
      AdamasV2::ParseIssueCode::ExpectedRightParen,
      "end"
    )
  end

  it "preserves empty, trailing-comma, shorthand, header, and separate call paths" do
    empty = multiline_call_argument_parse(multiline_call_argument_method("target()"), "empty")
    empty.status.should eq(AdamasV2::ParseStatus::Complete), empty.issue.try(&.message)
    multiline_call_argument_call(empty.tree.not_nil!).children.should be_empty

    trailing = multiline_call_argument_parse(multiline_call_argument_method("target(1,)"), "expression-trailing-comma")
    trailing.status.should eq(AdamasV2::ParseStatus::Complete), trailing.issue.try(&.message)
    trailing_call = multiline_call_argument_call(trailing.tree.not_nil!)
    trailing_call.children.size.should eq(1)
    multiline_call_argument_text(trailing.revision, trailing_call.span).should eq("target(1,)")

    shorthand = multiline_call_argument_parse(
      "class MultilineCallShorthand\n  def evaluate(values : Array(Int32)) : Array(Bool)\n    values.map(&.positive?)\n  end\nend\n",
      "shorthand"
    )
    shorthand.status.should eq(AdamasV2::ParseStatus::Complete), shorthand.issue.try(&.message)

    shorthand_layout_sources = {
      {"shorthand-newline-before-marker", "values.map(\n&.positive?)"},
      {"shorthand-newline-before-close", "values.map(&.positive?\n)"},
    }
    shorthand_layout_sources.each do |label, body|
      result = multiline_call_argument_parse(multiline_call_argument_method(body), label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      call = result.tree.not_nil!.nodes.find do |node|
        node.kind.call? && node.name == "map" && node.call_form.try(&.receiver_parenthesized_shorthand?) == true
      end.not_nil!
      call.call_form.try(&.receiver_parenthesized_shorthand?).should eq(true)
      call.children.size.should eq(2)
    end

    multiline_call_argument_expect_unsupported(
      multiline_call_argument_method("values.map(& .positive?)"),
      "shorthand-separated-marker"
    )
    multiline_call_argument_expect_unsupported(
      multiline_call_argument_method("values.map(&\n.positive?)"),
      "shorthand-newline-separated-marker"
    )
    multiline_call_argument_expect_unsupported(
      multiline_call_argument_method("values.map(&.positive?\n, 2)"),
      "shorthand-remains-sole-argument"
    )

    header = multiline_call_argument_parse(
      "module MultilineCallHeader\n  protected def self.lookup(\n    key : String\n  ) : String\n    key.slice(\n      0,\n      1\n    )\n  end\nend\n",
      "multiline-method-header"
    )
    header.status.should eq(AdamasV2::ParseStatus::Complete), header.issue.try(&.message)
    header_tree = header.tree.not_nil!
    receiver_call = header_tree.nodes.find do |node|
      node.kind.call? && node.name == "slice"
    end.not_nil!
    receiver_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    receiver_call.children.size.should eq(3)
    header_tree.resolve(receiver_call.children.first).name.should eq("key")
    header_tree.resolve(receiver_call.children[1]).value.should eq("0")
    header_tree.resolve(receiver_call.children[2]).value.should eq("1")

    direct_same_line = multiline_call_argument_parse("target(1,)\n", "parser-run-trailing-comma")
    direct_same_line.status.should eq(AdamasV2::ParseStatus::Complete), direct_same_line.issue.try(&.message)
    direct_open_newline = multiline_call_argument_parse("target(\n1)\n", "parser-run-newline")
    direct_open_newline.status.should eq(AdamasV2::ParseStatus::Complete), direct_open_newline.issue.try(&.message)
    direct_open_call = multiline_call_argument_call(direct_open_newline.tree.not_nil!)
    direct_open_call.children.size.should eq(1)
    multiline_call_argument_text(direct_open_newline.revision, direct_open_call.span).should eq("target(\n1)")

    path_call = multiline_call_argument_parse("Box.lookup(1)\n", "top-level-path-call")
    path_call.status.should eq(AdamasV2::ParseStatus::Complete), path_call.issue.try(&.message)
    path_call_newline = multiline_call_argument_parse("Box.lookup(\n1)\n", "top-level-path-call-newline")
    path_call_newline.status.should eq(AdamasV2::ParseStatus::Complete), path_call_newline.issue.try(&.message)
    path_call_tree = path_call_newline.tree.not_nil!
    path_call_node = path_call_tree.nodes.find do |node|
      node.kind.call? && node.name == "lookup"
    end.not_nil!
    path_call_node.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    path_call_node.children.size.should eq(2)
    path_call_tree.resolve(path_call_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    path_call_tree.resolve(path_call_node.children.last).value.should eq("1")
    multiline_call_argument_text(path_call_newline.revision, path_call_node.span).should eq("Box.lookup(\n1)")

    grouped = multiline_call_argument_parse(multiline_call_argument_method("target((1\n))"), "grouping")
    grouped.status.should eq(AdamasV2::ParseStatus::Complete), grouped.issue.try(&.message)
    grouped_tree = grouped.tree.not_nil!
    grouped_call = multiline_call_argument_call(grouped_tree)
    grouped_call.children.size.should eq(1)
    group = grouped_tree.resolve(grouped_call.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    group.children.size.should eq(1)
    multiline_call_argument_text(grouped.revision, group.span).should eq("(1\n)")
    grouped_child = grouped_tree.resolve(group.children.first)
    grouped_child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    multiline_call_argument_text(grouped.revision, grouped_child.span).should eq("1")
  end

  it "rejects a forged direct-call tree whose comma follows a newline" do
    original_source = multiline_call_argument_method("target(1, 2)")
    original = multiline_call_argument_parse(original_source, "forged-layout-control")
    original.status.should eq(AdamasV2::ParseStatus::Complete), original.issue.try(&.message)
    original_tree = original.tree.not_nil!

    control_revision = AdamasV2::SourceRevision.capture(original.revision.unit, original_source.to_slice)
    control_arena = AdamasV2::ArenaId.create(control_revision, "identical-source-control")
    control_tree = multiline_call_argument_clone_tree(original_tree, control_revision, control_arena)
    control_tree.nodes.size.should eq(original_tree.nodes.size)

    forged_source = original_source.sub("target(1, 2)", "target(1\n,2)")
    forged_source.bytesize.should eq(original_source.bytesize)
    revision = AdamasV2::SourceRevision.capture(original.revision.unit, forged_source.to_slice)
    arena = AdamasV2::ArenaId.create(revision, "forged-newline-before-comma")

    expect_raises(ArgumentError) do
      multiline_call_argument_clone_tree(original_tree, revision, arena)
    end
  end

  it "accepts newline-after-comma and rejects newline-before-comma in source and copied trees" do
    original_source = "target(1, )\n"
    original = multiline_call_argument_parse(original_source, "forged-trailing-comma-control")
    original.status.should eq(AdamasV2::ParseStatus::Complete), original.issue.try(&.message)
    original_tree = original.tree.not_nil!

    control_revision = AdamasV2::SourceRevision.capture(original.revision.unit, original_source.to_slice)
    control_arena = AdamasV2::ArenaId.create(control_revision, "trailing-comma-identical-source-control")
    control_tree = multiline_call_argument_clone_tree(original_tree, control_revision, control_arena)
    control_tree.nodes.size.should eq(original_tree.nodes.size)

    forged_source = original_source.sub("target(1, )", "target(1\n,)")
    forged_source.bytesize.should eq(original_source.bytesize)
    revision = AdamasV2::SourceRevision.capture(original.revision.unit, forged_source.to_slice)
    arena = AdamasV2::ArenaId.create(revision, "forged-newline-before-trailing-comma")

    expect_raises(ArgumentError) do
      multiline_call_argument_clone_tree(original_tree, revision, arena)
    end

    newline_after_comma_source = original_source.sub("target(1, )", "target(1,\n)")
    newline_after_comma_source.bytesize.should eq(original_source.bytesize)
    newline_after_comma_revision = AdamasV2::SourceRevision.capture(
      original.revision.unit,
      newline_after_comma_source.to_slice
    )
    newline_after_comma_arena = AdamasV2::ArenaId.create(
      newline_after_comma_revision,
      "forged-newline-after-trailing-comma"
    )

    accepted_copy = multiline_call_argument_clone_tree(original_tree, newline_after_comma_revision, newline_after_comma_arena)
    accepted_copy.nodes.size.should eq(original_tree.nodes.size)

    parsed = multiline_call_argument_parse(newline_after_comma_source, "source-newline-after-trailing-comma")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed_call = multiline_call_argument_call(parsed.tree.not_nil!)
    multiline_call_argument_text(parsed.revision, parsed_call.span).should eq("target(1,\n)")
  end
end
