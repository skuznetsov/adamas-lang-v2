require "../spec_helper"

private def common_index_arguments_parse(body : String) : Tuple(String, AdamasV2::ParseResult)
  source = "private module CommonIndexArgumentsSpec\n  def self.read(bytes : Bytes, cursor : Int32, width : Int32, indices : Array(Int32)) : Int32\n    #{body}\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-index-arguments", "mem://common-index-arguments/spec", "root"),
    source.to_slice
  )
  {source, AdamasV2::Parser.new(revision).parse}
end

private def common_index_arguments_call(
  tree : AdamasV2::SyntaxTree,
  form : AdamasV2::CallForm,
  source : String,
  expression : String,
) : AdamasV2::SyntaxNode
  start_byte = source.index(expression).not_nil!.to_i64
  end_byte = start_byte + expression.bytesize
  tree.nodes.find do |node|
    node.kind.call? && node.call_form == form &&
      node.span.start_byte == start_byte && node.span.end_byte == end_byte
  end.not_nil!
end

private def common_index_arguments_text(source : String, node : AdamasV2::SyntaxNode) : String
  source.byte_slice(node.span.start_byte.to_i32, (node.span.end_byte - node.span.start_byte).to_i32)
end

private def common_index_arguments_children(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  call.children.map { |ref| tree.resolve(ref) }
end

private def common_index_arguments_assert_read(
  expression : String,
  form : AdamasV2::CallForm,
  name : String,
  argument_names : Array(String),
) : Nil
  source, result = common_index_arguments_parse(expression)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  call = common_index_arguments_call(tree, form, source, expression)
  call.name.should eq(name)
  children = common_index_arguments_children(tree, call)
  children.size.should eq(argument_names.size + 1)
  children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  children[0].name.should eq("bytes")
  argument_names.each_with_index do |argument_name, index|
    argument = children[index + 1]
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq(argument_name)
    common_index_arguments_text(source, argument).should eq(argument_name)
  end
  common_index_arguments_text(source, call).should eq(expression)
  name_span = call.name_span.not_nil!
  name_span.start_byte.should eq(source.index("[").not_nil!.to_i64)
  name_span.end_byte.should eq(name_span.start_byte)
end

describe "common ordered bracket read arguments" do
  it "publishes a zero-argument normal read with only its receiver child" do
    common_index_arguments_assert_read(
      "bytes[]", AdamasV2::CallForm::IndexRead, "[]", [] of String
    )
  end

  it "publishes a zero-argument safe read with only its receiver child" do
    common_index_arguments_assert_read(
      "bytes[ ]?", AdamasV2::CallForm::IndexReadSafe, "[]?", [] of String
    )
  end

  it "rejects the compact empty-safe-index token without publishing a tree" do
    _, result = common_index_arguments_parse("bytes[]?")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end

  it "keeps plural normal-read arguments ordered with exact child spans" do
    common_index_arguments_assert_read(
      "bytes[cursor, width]", AdamasV2::CallForm::IndexRead, "[]", ["cursor", "width"]
    )
  end

  it "keeps plural safe-read arguments ordered with exact child spans" do
    common_index_arguments_assert_read(
      "bytes[cursor, width]?", AdamasV2::CallForm::IndexReadSafe, "[]?", ["cursor", "width"]
    )
  end

  it "keeps nested reads, grouping, and a range as separate ordered arguments" do
    expression = "bytes[indices[cursor], (cursor + width), cursor...width]"
    source, result = common_index_arguments_parse(expression)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = common_index_arguments_call(tree, AdamasV2::CallForm::IndexRead, source, expression)
    children = common_index_arguments_children(tree, outer)
    children.size.should eq(4)
    children[0].name.should eq("bytes")

    nested = children[1]
    nested.kind.call?.should be_true
    nested.call_form.should eq(AdamasV2::CallForm::IndexRead)
    nested.name.should eq("[]")
    common_index_arguments_text(source, nested).should eq("indices[cursor]")
    nested_children = common_index_arguments_children(tree, nested)
    nested_children.map(&.name).should eq(["indices", "cursor"])
    nested_children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    common_index_arguments_text(source, nested_children[1]).should eq("cursor")

    grouped = children[2]
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_index_arguments_text(source, grouped).should eq("(cursor + width)")
    grouped_inner = tree.resolve(grouped.children.first)
    grouped_inner.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    grouped_inner.name.should eq("+")

    range = children[3]
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    common_index_arguments_text(source, range).should eq("cursor...width")
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["cursor", "width"])
    common_index_arguments_text(source, outer).should eq(expression)
  end

  it "does not consume a parenthesized nested call comma as a bracket argument separator" do
    expression = "bytes[pair(cursor, width)]"
    source, result = common_index_arguments_parse(expression)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = common_index_arguments_call(tree, AdamasV2::CallForm::IndexRead, source, expression)
    children = common_index_arguments_children(tree, outer)
    children.size.should eq(2)
    common_index_arguments_text(source, outer).should eq(expression)

    nested = children[1]
    nested.kind.call?.should be_true
    nested.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    nested.name.should eq("pair")
    common_index_arguments_text(source, nested).should eq("pair(cursor, width)")
    nested_children = common_index_arguments_children(tree, nested)
    nested_children.map(&.name).should eq(["cursor", "width"])
    common_index_arguments_text(source, nested_children[0]).should eq("cursor")
    common_index_arguments_text(source, nested_children[1]).should eq("width")
  end

  it "preserves newline and comment trivia plus a trailing comma between ordered arguments" do
    body = "bytes[\n      cursor, # next argument\n      width,\n    ]"
    source, result = common_index_arguments_parse(body)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = common_index_arguments_call(tree, AdamasV2::CallForm::IndexRead, source, body)
    children = common_index_arguments_children(tree, call)
    children.size.should eq(3)
    children[1].name.should eq("cursor")
    children[2].name.should eq("width")
    common_index_arguments_text(source, children[1]).should eq("cursor")
    common_index_arguments_text(source, children[2]).should eq("width")
    common_index_arguments_text(source, call).should eq(body)
  end

  it "rejects commas on a new line after an argument, including a trailing comma" do
    {"bytes[cursor\n, width]", "bytes[cursor\n,]"}.each do |body|
      source, result = common_index_arguments_parse(body)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), body
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      issue.message.should eq("expected ']' after multiline index argument")
      comma_start = source.index("\n,").not_nil!.to_i64 + 1
      issue.range.start_byte.should eq(comma_start)
      issue.range.end_byte.should eq(comma_start + 1)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "rejects an empty argument slot without publishing a partial tree" do
    source, result = common_index_arguments_parse("bytes[cursor,, width]")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    issue.message.should eq("expected an index argument after ','")
    issue.range.start_byte.should eq(source.index(",,").not_nil!.to_i64 + 1)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "refuses zero-index and multi-index writes instead of adapting read arguments to IndexWrite" do
    {"bytes[] = width", "bytes[cursor, width] = width"}.each do |body|
      source, result = common_index_arguments_parse(body)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{body} unexpectedly became an indexed write"
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("indexed write requires exactly one index argument")
      issue.range.start_byte.should eq(source.index("=").not_nil!.to_i64)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end
end
