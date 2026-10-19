require "../spec_helper"

private def postfix_index_read_parse(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("postfix-index-read", "mem://postfix-index-read/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def postfix_index_read_method(body : String) : String
  "class IndexReadSpec\n  def value(items : Array(Int32), indices : Array(Int32), value : Int32) : Int32\n    #{body}\n  end\nend\n"
end

private def postfix_index_read_frontier_probe(expression : String, visibility : String = "private") : String
  module_prefix = case visibility
                  when "private"
                    "private "
                  when "public"
                    ""
                  else
                    raise ArgumentError.new("unsupported visibility label: #{visibility}")
                  end
  "#{module_prefix}module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    #{expression}\n  end\nend\n"
end

private def postfix_index_read_composed_frontier_probe(expression : String = "CharacterLiteralLexeme.new(String.new(bytes[scalar_start...scalar_end]), scalar_end + 1)") : String
  "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : CharacterLiteralLexeme\n    marker = scalar_start\n    #{expression}\n  end\nend\n"
end

private def postfix_index_read_node(tree : AdamasV2::SyntaxTree, form : AdamasV2::CallForm) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.call_form == form }.not_nil!
end

describe "source-owned postfix index reads" do
  it "publishes ordinary reads as a distinct ordered Call form with a point name span" do
    source = postfix_index_read_method("items[0]")
    result = postfix_index_read_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    read = postfix_index_read_node(tree, AdamasV2::CallForm::IndexRead)

    read.name.should eq("[]")
    read.name_span.not_nil!.start_byte.should eq(source.index("[0]").not_nil!.to_i64)
    read.name_span.not_nil!.end_byte.should eq(read.name_span.not_nil!.start_byte)
    read.children.size.should eq(2)
    tree.resolve(read.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    tree.resolve(read.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    source.byte_slice(read.span.start_byte.to_i32, (read.span.end_byte - read.span.start_byte).to_i32).should eq("items[0]")
  end

  it "keeps safe reads separate and permits only an immediate question suffix" do
    source = postfix_index_read_method("items[0]?.to_i32")
    result = postfix_index_read_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    safe_read = postfix_index_read_node(tree, AdamasV2::CallForm::IndexReadSafe)

    safe_read.name.should eq("[]?")
    safe_read.children.size.should eq(2)
    source.byte_slice(safe_read.span.start_byte.to_i32, (safe_read.span.end_byte - safe_read.span.start_byte).to_i32).should eq("items[0]?")
    tree.nodes.any? { |node| node.kind.call? && node.call_form.try(&.receiver?) && node.name == "to_i32" }.should be_true

    spaced = postfix_index_read_parse(postfix_index_read_method("items[0] ?"))
    spaced.status.should_not eq(AdamasV2::ParseStatus::Complete)
    spaced.tree.should be_nil
  end

  it "admits only the exclusive Var range as the sole ordinary index operand in the pinned receiver-method wrapper" do
    {"private", "public"}.each do |visibility|
      source = postfix_index_read_frontier_probe("bytes[scalar_start...scalar_end]", visibility)
      expected_wrapper = visibility == "private" ? "private module SyntaxFrontierProbe\n" : "module SyntaxFrontierProbe\n"
      source.starts_with?(expected_wrapper).should be_true
      result = postfix_index_read_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{visibility}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      method = tree.nodes.find(&.kind.method_def?).not_nil!
      method.name.should eq("read")
      method.children.size.should eq(3)
      receiver = tree.resolve(method.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)

      read = postfix_index_read_node(tree, AdamasV2::CallForm::IndexRead)
      read.name.should eq("[]")
      read.children.size.should eq(2)
      source.byte_slice(read.span.start_byte.to_i32, (read.span.end_byte - read.span.start_byte).to_i32).should eq("bytes[scalar_start...scalar_end]")
      receiver_var = tree.resolve(read.children[0])
      receiver_var.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      receiver_var.name.should eq("bytes")

      range = tree.resolve(read.children[1])
      range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
      range.value.should eq("...")
      range.name.should be_nil
      range.name_span.should be_nil
      range.call_form.should be_nil
      range.integer_literal.should be_nil
      range.path_is_absolute.should be_false
      range.is_struct.should be_false
      range.is_abstract.should be_false
      range.visibility.should be_nil
      range.end_span.should be_nil
      range.header_span.should be_nil
      range.block_parameters.should be_empty
      range.children.size.should eq(2)

      lower, upper = range.children.map { |ref| tree.resolve(ref) }
      lower.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      lower.name.should eq("scalar_start")
      upper.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      upper.name.should eq("scalar_end")
      source.byte_slice(lower.span.start_byte.to_i32, (lower.span.end_byte - lower.span.start_byte).to_i32).should eq(lower.name)
      source.byte_slice(upper.span.start_byte.to_i32, (upper.span.end_byte - upper.span.start_byte).to_i32).should eq(upper.name)
      lower.span.end_byte.should eq(upper.span.start_byte - "...".bytesize)
      source.byte_slice(lower.span.end_byte.to_i32, (upper.span.start_byte - lower.span.end_byte).to_i32).should eq("...")
      range.span.start_byte.should eq(lower.span.start_byte)
      range.span.end_byte.should eq(upper.span.end_byte)
      tree.nodes.count { |node| node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral }.should eq(1)
    end
  end

  it "keeps scalar indexing unchanged in the same private and public receiver-method contexts" do
    {"private", "public"}.each do |visibility|
      source = postfix_index_read_frontier_probe("bytes[scalar_start]", visibility)
      result = postfix_index_read_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{visibility}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      read = postfix_index_read_node(tree, AdamasV2::CallForm::IndexRead)
      tree.resolve(read.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      tree.nodes.none? { |node| node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral }.should be_true
    end
  end

  it "admits a range nested through the existing receiver-call arguments after a prior statement" do
    source = postfix_index_read_composed_frontier_probe
    result = postfix_index_read_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    body.children.size.should eq(1)
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(2)
    tree.resolve(statements.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)

    outer = tree.resolve(statements.children.last)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    outer.name.should eq("new")
    outer.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    inner = tree.resolve(outer.children[1])
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    inner.name.should eq("new")
    inner.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)

    read = postfix_index_read_node(tree, AdamasV2::CallForm::IndexRead)
    inner.children.last.should eq(read.ref)
    range = tree.resolve(read.children[1])
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.value.should eq("...")
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["scalar_start", "scalar_end"])
  end

  it "refuses open, inclusive, multi-index, non-Var, safe-suffix, and off-index ranges without publishing a tree" do
    cases = [
      {"inclusive range", "bytes[scalar_start..scalar_end]"},
      {"beginless range", "bytes[...scalar_end]"},
      {"endless range", "bytes[scalar_start...]"},
      {"multiple index operands", "bytes[scalar_start...scalar_end, scalar_start]"},
      {"non-Var lower endpoint", "bytes[0...scalar_end]"},
      {"non-Var upper endpoint", "bytes[scalar_start...1]"},
      {"wildcard lower endpoint", "bytes[_...scalar_end]"},
      {"wildcard upper endpoint", "bytes[scalar_start..._]"},
      {"range expression endpoint", "bytes[scalar_start...scalar_end + 1]"},
      {"space before delimiter", "bytes[scalar_start ...scalar_end]"},
      {"space after delimiter", "bytes[scalar_start... scalar_end]"},
      {"split delimiter", "bytes[scalar_start. . .scalar_end]"},
      {"comment at delimiter gap", "bytes[scalar_start # gap\n...scalar_end]"},
      {"safe indexed read", "bytes[scalar_start...scalar_end]?"},
      {"range in call argument", "consume(scalar_start...scalar_end)"},
      {"range outside index access", "scalar_start...scalar_end"},
    ]
    cases.each do |label, expression|
      result = postfix_index_read_parse(postfix_index_read_frontier_probe(expression))
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label} unexpectedly parsed"
      result.tree.should be_nil, "#{label} published a partial tree"
      result.root.should be_nil, "#{label} published a root"
    end
  end

  it "supports nested reads and the existing expression grammar inside the index" do
    nested = postfix_index_read_parse(postfix_index_read_method("items[indices[0]]"))
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    nested_tree.nodes.count { |node| node.call_form.try(&.index_read?) == true }.should eq(2)

    expression = postfix_index_read_parse(postfix_index_read_method("items[value.nil?]"))
    expression.status.should eq(AdamasV2::ParseStatus::Complete), expression.issue.try(&.message)
    expression_tree = expression.tree.not_nil!
    outer = postfix_index_read_node(expression_tree, AdamasV2::CallForm::IndexRead)
    expression_tree.resolve(outer.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NilPredicate)

    nested_type_mode = postfix_index_read_parse(postfix_index_read_method("items[value.as?(Int32)]"))
    nested_type_mode.status.should eq(AdamasV2::ParseStatus::Complete), nested_type_mode.issue.try(&.message)
    mode_tree = nested_type_mode.tree.not_nil!
    mode_tree.nodes.any?(&.kind.nilable_cast?).should be_true
    mode_tree.nodes.any? { |node| node.call_form == AdamasV2::CallForm::IndexRead }.should be_true
  end

  it "accepts complete existing trivia between the delimiters and index expression" do
    body = "items[\n      # before the index\n      0 # before the closing bracket\n    ]"
    source = postfix_index_read_method(body)
    result = postfix_index_read_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    read = postfix_index_read_node(tree, AdamasV2::CallForm::IndexRead)
    source.byte_slice(read.span.start_byte.to_i32, (read.span.end_byte - read.span.start_byte).to_i32).should eq(body)
  end

  it "applies the nesting budget to recursive index reads" do
    budget = AdamasV2::ParseBudget.new(max_nesting: 8)
    control = postfix_index_read_parse(postfix_index_read_method("items[0]"), budget)
    control.status.should eq(AdamasV2::ParseStatus::Complete), control.issue.try(&.message)

    nested_body = "items[items[items[items[items[items[items[items[0]]]]]]]]"
    nested = postfix_index_read_parse(postfix_index_read_method(nested_body), budget)
    nested.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    nested.tree.should be_nil
    nested.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
  end

  it "treats newline-separated brackets as a second statement and keeps same-line brackets outside the read slice" do
    same_line = postfix_index_read_parse(postfix_index_read_method("items [0]"))
    same_line.status.should_not eq(AdamasV2::ParseStatus::Complete)
    same_line.tree.should be_nil
    same_line.issue.should_not be_nil

    {"items\n[0]", "items # receiver comment\n[0]"}.each do |body|
      source = postfix_index_read_method(body)
      result = postfix_index_read_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      method_body = tree.nodes.find(&.kind.method_body?).not_nil!
      method_body.children.size.should eq(1)

      statements = tree.resolve(method_body.children.first)
      statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
      statements.children.size.should eq(2)
      variable = tree.resolve(statements.children[0])
      array = tree.resolve(statements.children[1])
      variable.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      variable.name.should eq("items")
      array.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
      array.children.size.should eq(1)
      element = tree.resolve(array.children.first)
      element.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

      source.byte_slice(
        statements.span.start_byte.to_i32,
        (statements.span.end_byte - statements.span.start_byte).to_i32
      ).should eq(body)
      source.byte_slice(
        variable.span.start_byte.to_i32,
        (variable.span.end_byte - variable.span.start_byte).to_i32
      ).should eq("items")
      source.byte_slice(
        array.span.start_byte.to_i32,
        (array.span.end_byte - array.span.start_byte).to_i32
      ).should eq("[0]")
      source.byte_slice(
        element.span.start_byte.to_i32,
        (element.span.end_byte - element.span.start_byte).to_i32
      ).should eq("0")
      variable.span.end_byte.should be < array.span.start_byte
      tree.nodes.none? do |node|
        node.kind.call? && (node.call_form == AdamasV2::CallForm::IndexRead || node.call_form == AdamasV2::CallForm::IndexReadSafe)
      end.should be_true
    end

    out_of_slice = ["items[]", "items[0, 1]", "items[0] += 1"]
    out_of_slice.each_with_index do |body, index|
      result = postfix_index_read_parse(postfix_index_read_method(body))
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "case #{index}: #{body}"
      result.tree.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end

    malformed = postfix_index_read_parse(postfix_index_read_method("items[0"))
    malformed.status.should eq(AdamasV2::ParseStatus::Rejected)
    malformed.tree.should be_nil
    malformed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)

    empty_safe = postfix_index_read_parse(postfix_index_read_method("items[]?"))
    empty_safe.status.should eq(AdamasV2::ParseStatus::Rejected)
    empty_safe.tree.should be_nil
    empty_safe.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)

    type_brackets = postfix_index_read_parse("class IndexReadTypeControl\n  @items : Array[Int32]\nend\n")
    type_brackets.status.should_not eq(AdamasV2::ParseStatus::Complete)
    type_brackets.tree.should be_nil
  end

  it "leaves eager Legacy bracket scanning opaque and byte preserving" do
    source = "items[0]?"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("postfix-index-read-legacy", "mem://postfix-index-read/legacy", "root"),
      source.to_slice
    )
    lexed = AdamasV2::Lexer.new(revision).lex

    lexed.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
    lexed.reconstruct(revision).should eq(source.to_slice)
  end
end
