require "../spec_helper"

private def command_symbol_argument_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("command-symbol-argument", "mem://command-symbol-argument/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def command_symbol_argument_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = command_symbol_argument_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def command_symbol_argument_source(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def command_symbol_argument_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
  form : AdamasV2::CallForm,
) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.name == name && node.call_form == form }.not_nil!
end

private def command_symbol_argument_assert_ternary_symbol_true_arm(
  source : String,
  label : String,
  expected_form : AdamasV2::CallForm,
  expected_source : String,
) : Nil
  tree = command_symbol_argument_complete(source, label)
  ternary = tree.nodes.find(&.kind.ternary?).not_nil!
  ternary.children.size.should eq(3)
  true_arm = tree.resolve(ternary.children[1])
  true_arm.kind.call?.should be_true
  true_arm.name.should eq("check")
  true_arm.call_form.should eq(expected_form)
  command_symbol_argument_source(tree, true_arm).should eq(expected_source)
  true_arm.children.size.should eq(1)
  symbol = tree.resolve(true_arm.children.first)
  symbol.kind.to_s.should eq("SymbolLiteral")
  symbol.value.should eq("EOF")
  command_symbol_argument_source(tree, symbol).should eq(":EOF")
end

describe "command-form symbol arguments" do
  it "keeps absolute-root function calls valid but outside the current path grammar" do
    ["::raise\n", "::raise \"x\"\n", "::raise(\"x\")\n", "::\nraise \"x\"\n"].each_with_index do |source, index|
      result = command_symbol_argument_parse(source, "absolute-root-call-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end

    path_tree = command_symbol_argument_complete("::Foo\n", "absolute-root-constant")
    path = path_tree.nodes.find(&.kind.path?).not_nil!
    path.path_is_absolute.should be_true
    path.children.size.should eq(1)
    path_tree.resolve(path.children.first).name.should eq("Foo")
    command_symbol_argument_source(path_tree, path).should eq("::Foo")

    ["::\n", "::1\n"].each_with_index do |source, index|
      malformed = command_symbol_argument_parse(source, "malformed-absolute-root-path-#{index}")
      malformed.status.should eq(AdamasV2::ParseStatus::Rejected)
      malformed.tree.should be_nil
      malformed.issue.should_not be_nil
    end
  end

  it "parses a symbol as the first root command argument" do
    source = "check :begin_object\n"
    result = command_symbol_argument_parse(source, "root-symbol")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    call = command_symbol_argument_call(tree, "check", AdamasV2::CallForm::ImplicitArguments)

    call.children.size.should eq(1)
    command_symbol_argument_source(tree, call).should eq("check :begin_object")
    symbol = tree.resolve(call.children.first)
    symbol.kind.to_s.should eq("SymbolLiteral")
    symbol.value.should eq("begin_object")
    symbol.name.should be_nil
    symbol.children.should be_empty
    command_symbol_argument_source(tree, symbol).should eq(":begin_object")
  end

  it "parses suffixed bare symbols in a delegate command" do
    source = "class Escape < IO\n  delegate :flush, :tty?, :pos, :pos=, :seek, to: @io\nend\n"
    result = command_symbol_argument_parse(source, "delegate-symbol-suffixes")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = command_symbol_argument_call(tree, "delegate", AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(6)
    symbols = call.children.select { |ref| tree.resolve(ref).kind.to_s == "SymbolLiteral" }
      .map { |ref| tree.resolve(ref) }
    symbols.map(&.value).should eq(["flush", "tty?", "pos", "pos=", "seek"])
    symbols.each do |symbol|
      command_symbol_argument_source(tree, symbol).should eq(":" + symbol.value.not_nil!)
    end
    target = tree.resolve(call.children.last)
    target.kind.to_s.should eq("NamedArgument")
    target.name.should eq("to")
    target.children.size.should eq(1)
    target_value = tree.resolve(target.children.first)
    target_value.kind.to_s.should eq("InstanceVariable")
    command_symbol_argument_source(tree, target_value).should eq("@io")
  end

  it "keeps a first-position setter symbol separate from the command named suffix" do
    tree = command_symbol_argument_complete("consume :name=, limit: 1\n", "setter-symbol-first-command")
    call = command_symbol_argument_call(tree, "consume", AdamasV2::CallForm::ImplicitArguments)

    call.children.size.should eq(2)
    setter = tree.resolve(call.children.first)
    setter.kind.to_s.should eq("SymbolLiteral")
    setter.value.should eq("name=")
    command_symbol_argument_source(tree, setter).should eq(":name=")
    named = tree.resolve(call.children.last)
    named.kind.to_s.should eq("NamedArgument")
    named.name.should eq("limit")
  end

  it "keeps a suffixed command symbol left of equality before a named suffix" do
    tree = command_symbol_argument_complete("consume :name?==:other, limit: 1\n", "question-symbol-equality-command")
    call = command_symbol_argument_call(tree, "consume", AdamasV2::CallForm::ImplicitArguments)

    call.children.size.should eq(2)
    comparison = tree.resolve(call.children.first)
    comparison.kind.call?.should be_true
    comparison.call_form.should eq(AdamasV2::CallForm::Operator)
    comparison.name.should eq("==")
    comparison.children.size.should eq(2)
    left = tree.resolve(comparison.children.first)
    left.kind.to_s.should eq("SymbolLiteral")
    left.value.should eq("name?")
    command_symbol_argument_source(tree, left).should eq(":name?")
    right = tree.resolve(comparison.children.last)
    right.kind.to_s.should eq("SymbolLiteral")
    right.value.should eq("other")
    command_symbol_argument_source(tree, right).should eq(":other")
    named = tree.resolve(call.children.last)
    named.kind.to_s.should eq("NamedArgument")
    named.name.should eq("limit")
  end

  it "parses a symbol argument after a receiver command head" do
    source = "receiver.check :EOF\n"
    result = command_symbol_argument_parse(source, "receiver-symbol")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    call = command_symbol_argument_call(tree, "check", AdamasV2::CallForm::ReceiverCommandArguments)

    call.children.size.should eq(2)
    command_symbol_argument_source(tree, call).should eq("receiver.check :EOF")
    receiver = tree.resolve(call.children.first)
    receiver.kind.call?.should be_true
    receiver.name.should eq("receiver")
    symbol = tree.resolve(call.children.last)
    symbol.kind.to_s.should eq("SymbolLiteral")
    symbol.value.should eq("EOF")
    command_symbol_argument_source(tree, symbol).should eq(":EOF")
  end

  it "keeps a parenthesized symbol argument on the direct-call path" do
    source = "check(:begin_object)\n"
    result = command_symbol_argument_parse(source, "parenthesized-symbol")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = command_symbol_argument_call(tree, "check", AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)
    tree.resolve(call.children.first).value.should eq("begin_object")
  end

  it "keeps command and parenthesized symbol calls in a ternary true arm" do
    command_symbol_argument_assert_ternary_symbol_true_arm(
      "class TernarySymbolCommandProbe\n  def value(condition : Bool, fallback : String)\n    condition ? check :EOF : fallback\n  end\nend\n",
      "ternary-command-symbol",
      AdamasV2::CallForm::ImplicitArguments,
      "check :EOF"
    )
    command_symbol_argument_assert_ternary_symbol_true_arm(
      "class TernarySymbolDirectProbe\n  def value(condition : Bool, fallback : String)\n    condition ? check(:EOF) : fallback\n  end\nend\n",
      "ternary-parenthesized-symbol",
      AdamasV2::CallForm::ParenthesizedDirect,
      "check(:EOF)"
    )
  end

  it "admits symbol command arguments when the head is bound or initializing" do
    bound_source = "check = 1\ncheck :EOF\n"
    bound_tree = command_symbol_argument_complete(bound_source, "bound-head")
    bound_call = command_symbol_argument_call(bound_tree, "check", AdamasV2::CallForm::ImplicitArguments)
    bound_tree.resolve(bound_call.children.first).value.should eq("EOF")
    command_symbol_argument_source(bound_tree, bound_call).should eq("check :EOF")

    initializing_source = "check = check :EOF\n"
    initializing_tree = command_symbol_argument_complete(initializing_source, "initializing-head")
    initializing_call = command_symbol_argument_call(initializing_tree, "check", AdamasV2::CallForm::ImplicitArguments)
    initializing_tree.resolve(initializing_call.children.first).value.should eq("EOF")
    command_symbol_argument_source(initializing_tree, initializing_call).should eq("check :EOF")

    parameter_source = "def probe(check)\n  check :EOF\nend\n"
    parameter_tree = command_symbol_argument_complete(parameter_source, "method-parameter-head")
    parameter_call = command_symbol_argument_call(parameter_tree, "check", AdamasV2::CallForm::ImplicitArguments)
    parameter_tree.resolve(parameter_call.children.first).value.should eq("EOF")
  end

  it "preserves a nested command call with a symbol argument" do
    tree = command_symbol_argument_complete("consume(check :EOF)\n", "nested-command")
    call = command_symbol_argument_call(tree, "consume", AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)
    nested = tree.resolve(call.children.first)
    nested.name.should eq("check")
    nested.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    nested.children.size.should eq(1)
    tree.resolve(nested.children.first).value.should eq("EOF")
  end

  it "preserves a named suffix on a nested symbol command argument" do
    tree = command_symbol_argument_complete("outer(consume :EOF, limit: 1)\n", "nested-named-command")
    outer = command_symbol_argument_call(tree, "outer", AdamasV2::CallForm::ParenthesizedDirect)
    outer.children.size.should eq(1)
    consume = tree.resolve(outer.children.first)
    consume.name.should eq("consume")
    consume.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    consume.children.size.should eq(2)
    tree.resolve(consume.children.first).value.should eq("EOF")
    tree.resolve(consume.children.last).kind.to_s.should eq("NamedArgument")
  end

  it "keeps nested parenthesized commas owned by their call inside an enclosing command" do
    ordinary = command_symbol_argument_complete(
      "wrapper outer(1, mode: 2), limit: 3\n",
      "enclosing-command-with-inner-call"
    )
    wrapper = command_symbol_argument_call(ordinary, "wrapper", AdamasV2::CallForm::ImplicitArguments)
    wrapper.children.size.should eq(2)
    outer = ordinary.resolve(wrapper.children.first)
    outer.name.should eq("outer")
    outer.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    outer.children.size.should eq(2)
    command_symbol_argument_source(ordinary, outer).should eq("outer(1, mode: 2)")
    mode = ordinary.resolve(outer.children.last)
    mode.kind.to_s.should eq("NamedArgument")
    command_symbol_argument_source(ordinary, mode).should eq("mode: 2")
    limit = ordinary.resolve(wrapper.children.last)
    limit.kind.to_s.should eq("NamedArgument")
    command_symbol_argument_source(ordinary, limit).should eq("limit: 3")

    with_symbol = command_symbol_argument_complete(
      "wrapper outer(:EOF, mode: 2), limit: 3\n",
      "enclosing-command-with-symbol-command"
    )
    outer = command_symbol_argument_call(with_symbol, "outer", AdamasV2::CallForm::ParenthesizedDirect)
    outer.children.size.should eq(2)
    symbol = with_symbol.resolve(outer.children.first)
    symbol.kind.to_s.should eq("SymbolLiteral")
    symbol.value.should eq("EOF")
    command_symbol_argument_source(with_symbol, symbol).should eq(":EOF")
    mode = with_symbol.resolve(outer.children.last)
    mode.kind.to_s.should eq("NamedArgument")
    command_symbol_argument_source(with_symbol, mode).should eq("mode: 2")
    wrapper = command_symbol_argument_call(with_symbol, "wrapper", AdamasV2::CallForm::ImplicitArguments)
    wrapper.children.size.should eq(2)
    limit = with_symbol.resolve(wrapper.children.last)
    limit.kind.to_s.should eq("NamedArgument")
    command_symbol_argument_source(with_symbol, limit).should eq("limit: 3")
  end

  it "preserves a named suffix after a root command symbol argument" do
    tree = command_symbol_argument_complete("check :EOF, limit: 1\n", "root-named-symbol")
    call = command_symbol_argument_call(tree, "check", AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(2)
    tree.resolve(call.children.first).value.should eq("EOF")
    tree.resolve(call.children.last).kind.to_s.should eq("NamedArgument")
  end

  it "preserves a named suffix after a receiver command symbol argument" do
    tree = command_symbol_argument_complete("receiver.check :EOF, limit: 1\n", "receiver-named-symbol")
    call = command_symbol_argument_call(tree, "check", AdamasV2::CallForm::ReceiverCommandArguments)
    call.children.size.should eq(3)
    tree.resolve(call.children[1]).value.should eq("EOF")
    tree.resolve(call.children[2]).kind.to_s.should eq("NamedArgument")
  end

  it "keeps parenthesized named arguments separate from command symbols" do
    parenthesized_named = command_symbol_argument_complete("check(mode: :EOF)\n", "parenthesized-named-control")
    named_call = command_symbol_argument_call(parenthesized_named, "check", AdamasV2::CallForm::ParenthesizedDirect)
    parenthesized_named.resolve(named_call.children.first).kind.to_s.should eq("NamedArgument")

    named_tuple = command_symbol_argument_parse("check({mode: :EOF})\n", "parenthesized-named-tuple-control")
    named_tuple.status.should eq(AdamasV2::ParseStatus::Unsupported)
    named_tuple.tree.should be_nil
    named_tuple.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end

  it "keeps string and regex command arguments distinct from symbol and named forms" do
    source = "check \"text\"\ncheck /pattern/\n"
    tree = command_symbol_argument_complete(source, "string-regex-controls")
    calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "check" && node.call_form == AdamasV2::CallForm::ImplicitArguments
    end
    calls.size.should eq(2)
    tree.resolve(calls[0].children.first).kind.string_literal?.should be_true
    tree.resolve(calls[1].children.first).kind.regex_literal?.should be_true
  end

  it "keeps a newline-separated symbol separate from the preceding call" do
    source = "check\n:EOF\n"
    tree = command_symbol_argument_complete(source, "newline-separation")
    call = command_symbol_argument_call(tree, "check", AdamasV2::CallForm::Implicit)
    symbol = tree.nodes.find { |node| node.kind.to_s == "SymbolLiteral" }.not_nil!
    command_symbol_argument_source(tree, call).should eq("check")
    command_symbol_argument_source(tree, symbol).should eq(":EOF")
  end

  it "does not bridge a command head to an adjacent colon" do
    ["check:EOF\n", "receiver.check:EOF\n"].each_with_index do |source, index|
      result = command_symbol_argument_parse(source, "adjacent-colon-#{index}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end
end
