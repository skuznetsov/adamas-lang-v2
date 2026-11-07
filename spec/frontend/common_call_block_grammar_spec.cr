# Common call-block grammar public Parser tests.
# The first 13 cases use audited Pin13 source bytes and observed statuses.
# The next 13 cases use the measured family02 packet; later variants remain
# candidate-side characterization only unless explicitly listed there.
require "../spec_helper"

private def common_call_block_public_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-red", "mem://common-call-block-red/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_call_block_public_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = common_call_block_public_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def common_call_block_public_tree_free!(source : String, label : String) : Nil
  result = common_call_block_public_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil
  result.issue.should_not be_nil
end

private def common_call_block_assert_block_argument!(
  source : String,
  label : String,
  call_text : String,
  call_name : String,
  call_form : AdamasV2::CallForm,
  operand_text : String,
  operand_kind : String,
)
  tree = common_call_block_public_complete!(source, label)
  call_start = source.index(call_text).not_nil!.to_i64
  call = tree.nodes.find do |node|
    node.kind.call? && node.name == call_name && node.call_form == call_form && node.span.start_byte == call_start
  end.not_nil!
  call.children.should_not be_empty
  argument = tree.resolve(call.children.last)
  argument.kind.to_s.should eq("BlockArgument"), label
  argument.children.size.should eq(1), label
  marker_start = source.index("&#{operand_text}").not_nil!.to_i64
  operand_start = marker_start + 1
  operand_end = operand_start + operand_text.bytesize.to_i64
  argument.span.start_byte.should eq(marker_start), label
  argument.span.end_byte.should eq(operand_end), label
  operand = tree.resolve(argument.children.first)
  operand.kind.to_s.should eq(operand_kind), label
  operand.span.start_byte.should eq(operand_start), label
  operand.span.end_byte.should eq(operand_end), label
  {tree, call, argument, operand}
end

private def common_call_block_assert_separator_shape!(
  source : String,
  label : String,
  expected_parameters : Array(String),
  expected_body_names : Array(String),
) : Nil
  tree = common_call_block_public_complete!(source, label)
  wrappers = tree.nodes.select(&.kind.call_with_block?)
  wrappers.size.should eq(1), label
  wrappers.first.children.size.should eq(2), label
  block = tree.resolve(wrappers.first.children.last)
  block.kind.block?.should be_true, label
  block.block_parameters.map(&.name).should eq(expected_parameters), label
  body_names = block.children.map { |ref| tree.resolve(ref).name || "" }
  body_names.should eq(expected_body_names), label
end

describe "common call-block public Parser matrix" do
  cases = [
    {"brace_pair_multistatement", "class B\n  def run\n    @values.each { |first, second|\n      first\n      second\n    }\n  end\nend\n", true, 1, 1},
    {"brace_parameterless_multiline", "class B\n  def run\n    @values.each {\n      prepare\n      finish\n    }\n  end\nend\n", true, 1, 1},
    {"brace_empty_nop", "class B\n  def run\n    @values.each { }\n  end\nend\n", true, 1, 1},
    {"do_empty_nop", "class B\n  def run\n    @values.each do\n    end\n  end\nend\n", true, 1, 1},
    {"do_multiline_header", "class B\n  def run\n    @values.each do |first,\n                      second|\n      first\n      second\n    end\n  end\nend\n", true, 1, 1},
    {"nested_terminators", "class B\n  def run\n    if ready\n      @values.each do |outer|\n        if outer\n          @values.each do |inner|\n            inner\n          end\n        end\n        outer\n      end\n    else\n      0\n    end\n  end\nend\n", true, 2, 2},
    {"brace_postfix_suffix", "class B\n  def run\n    @values.each { |item| item }.size\n  end\nend\n", true, 1, 1},
    {"implicit_do_owner", "class B\n  def run\n    visit do |item|\n      item\n    end\n  end\nend\n", true, 1, 1},
    {"implicit_brace_owner", "class B\n  def run\n    visit { |item| item }\n  end\nend\n", true, 1, 1},
    {"command_do_owner", "class B\n  def run\n    foo x(y) do\n      y\n    end\n  end\nend\n", true, 1, 1},
    {"malformed_brace_unclosed", "class B\n  def run\n    @values.each { |item| item\n  end\nend\n", false, 0, 0},
    {"malformed_do_brace_mismatch", "class B\n  def run\n    @values.each do |item|\n      item\n    }\n  end\nend\n", false, 0, 0},
    {"malformed_parameters_double_comma", "class B\n  def run\n    @values.each { |item,, other| item }\n  end\nend\n", false, 0, 0},
  ] of Tuple(String, String, Bool, Int32, Int32)

  cases.each do |id, source, should_complete, block_count, wrapper_count|
    it "#{id}: matches the audited Pin status and wrapper count" do
      result = common_call_block_public_parse(source, id)
      if should_complete
        detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
        result.status.should eq(AdamasV2::ParseStatus::Complete), "#{id}: #{detail}"
        result.issue.should be_nil
        tree = result.tree.not_nil!
        tree.nodes.count(&.kind.block?).should eq(block_count), id
        wrappers = tree.nodes.select(&.kind.call_with_block?)
        wrappers.size.should eq(wrapper_count), id
        wrappers.each do |wrapper|
          wrapper.children.size.should eq(2), id
          tree.resolve(wrapper.children.first).kind.call?.should be_true, id
          tree.resolve(wrapper.children.last).kind.block?.should be_true, id
        end
        if id == "command_do_owner"
          owner = tree.resolve(wrappers.first.children.first)
          owner.name.should eq("foo")
          owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
          owner.children.size.should eq(1)
          argument = tree.resolve(owner.children.first)
          argument.kind.call?.should be_true
          argument.name.should eq("x")
          argument.kind.call_with_block?.should be_false
        end
      else
        result.status.should_not eq(AdamasV2::ParseStatus::Complete), id
        result.tree.should be_nil
        result.issue.should_not be_nil
      end
    end
  end

  family02_cases = [
    {"brace_three_names_tabs", "class H\n def run\n  @items.each { |alpha,\tbeta, gamma| alpha; beta; gamma }\n end\nend\n", true, ["alpha", "beta", "gamma"], 3},
    {"do_three_names_tabs", "class H\n def run\n  @items.each do |alpha,\tbeta, gamma|\n   alpha\n   beta\n   gamma\n  end\n end\nend\n", true, ["alpha", "beta", "gamma"], 3},
    {"do_header_newline_boundaries", "class H\n def run\n  @items.each do |\n    alpha\n   ,\tbeta,\n       gamma,\n  |\n   alpha\n  end\n end\nend\n", true, ["alpha", "beta", "gamma"], 1},
    {"do_header_trailing_comma", "class H\n def run\n  @items.each do |item,|\n   item\n  end\n end\nend\n", true, ["item"], 1},
    {"command_different_name_scalar_arg", "class H\n def run\n  perform 1 do |item|\n   item\n  end\n end\nend\n", true, ["item"], 1},
    {"command_two_arguments", "class H\n def run\n  execute left, right do |item|\n   item\n  end\n end\nend\n", true, ["item"], 1},
    {"brace_multiline_header_trailing_comma", "class H\n def run\n  @items.each {|first,\n                   second,|\n   first\n   second\n  }\n end\nend\n", true, ["first", "second"], 2},
    {"command_distinct_two_ordinary_arguments", "class H\n def run\n  combine left, right do |item|\n   item\n  end\n end\nend\n", true, ["item"], 1},
    {"do_comment_newline_body_separator", "class H\n def run\n  @items.each do |item|\n   item\n   # comment between statements\n   next_item\n  end\n end\nend\n", true, ["item"], 2},
    {"do_semicolon_body_separator", "class H\n def run\n  @items.each do |item|\n   item; next_item\n  end\n end\nend\n", true, ["item"], 2},
    {"do_newline_before_header_unknown", "class H\n def run\n  @items.each do\n   |item|\n   item\n  end\n end\nend\n", false, [] of String, 0},
    {"do_header_comment_after_comma", "class H\n def run\n  @items.each do |alpha, # note\n   beta|\n   alpha\n   beta\n  end\n end\nend\n", true, ["alpha", "beta"], 2},
    {"command_two_arguments_alternate_name", "class H\n def run\n  perform left, right do |item|\n   item\n  end\n end\nend\n", true, ["item"], 1},
  ] of Tuple(String, String, Bool, Array(String), Int32)

  family02_cases.each do |id, source, should_complete, expected_parameters, expected_body_statements|
    it "#{id}: matches the audited family02 Pin status and structure" do
      if should_complete
        tree = common_call_block_public_complete!(source, "family02-#{id}")
        tree.nodes.count(&.kind.block?).should eq(1), id
        wrapper_ref = tree.nodes.find(&.kind.call_with_block?)
        wrapper_ref.should_not be_nil, id
        wrapper = wrapper_ref.not_nil!
        wrapper.children.size.should eq(2), id
        tree.resolve(wrapper.children.first).kind.call?.should be_true, id
        block = tree.resolve(wrapper.children.last)
        block.kind.block?.should be_true, id
        block.block_parameters.map(&.name).should eq(expected_parameters), id
        block.children.size.should eq(expected_body_statements), id
        if id.starts_with?("command_")
          owner = tree.resolve(wrapper.children.first)
          owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments), id
          expected_argument_count = source.includes?(",") ? 2 : 1
          owner.children.size.should eq(expected_argument_count), id
          argument_names = owner.children.map { |argument_ref| tree.resolve(argument_ref).name }
          expected_argument_names = if expected_argument_count == 2
                                      ["left", "right"] of String?
                                    else
                                      [nil] of String?
                                    end
          argument_names.should eq(expected_argument_names), id
          owner.children.each do |argument_ref|
            tree.resolve(argument_ref).kind.call_with_block?.should be_false, id
          end
        end
      else
        common_call_block_public_tree_free!(source, "family02-#{id}")
      end
    end
  end

  it "accepts the measured semicolon separator in a brace body" do
    source = "class H\n def run\n  @items.each { |item| item; next_item }\n end\nend\n"
    common_call_block_assert_separator_shape!(source, "brace-semicolon-body", ["item"], ["item", "next_item"])
  end

  it "accepts the measured comment and newline between brace-body statements" do
    source = "class H\n def run\n  @items.each { |item|\n   item\n   # comment between statements\n   next_item\n  }\n end\nend\n"
    common_call_block_assert_separator_shape!(source, "brace-comment-newline-body", ["item"], ["item", "next_item"])
  end

  it "accepts repeated comment and newline trivia after a brace-header comma" do
    source = "class H\n def run\n  @items.each { |alpha, # first header comment\n   # second header comment\n   beta|\n   alpha\n   beta\n  }\n end\nend\n"
    common_call_block_assert_separator_shape!(source, "brace-header-repeated-comments", ["alpha", "beta"], ["alpha", "beta"])
  end

  it "accepts repeated comment and newline trivia after a do-header comma" do
    source = "class H\n def run\n  @items.each do |alpha, # first header comment\n   # second header comment\n   beta|\n   alpha\n   beta\n  end\n end\nend\n"
    common_call_block_assert_separator_shape!(source, "do-header-repeated-comments", ["alpha", "beta"], ["alpha", "beta"])
  end

  it "preserves CRLF whitespace and repeated header comments" do
    source = "class H\r\n def run\r\n  @items.each do |alpha,\r\n   # first header comment\r\n   # second header comment\r\n   beta|\r\n   alpha\r\n   beta\r\n  end\r\n end\r\nend\r\n"
    common_call_block_assert_separator_shape!(source, "do-header-crlf-comments", ["alpha", "beta"], ["alpha", "beta"])
  end

  it "rejects lone and truncated carriage returns in header trivia" do
    malformed = [
      {"lone-cr", "class H\n def run\n  @items.each do |alpha,\r beta|\n   alpha\n  end\n end\nend\n"},
      {"truncated-crlf", "class H\n def run\n  @items.each do |alpha, # comment\r"},
    ]
    malformed.each do |label, source|
      common_call_block_public_tree_free!(source, "header-#{label}")
    end
  end

  it "characterizes nested command-argument ownership on an unmeasured source variant" do
    source = "class Owner\n def run\n  foo x(y) do\n   y\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "unmeasured-command-owner-variant")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.name.should eq("foo")
    owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    owner.children.size.should eq(1)
    argument = tree.resolve(owner.children.first)
    argument.kind.call?.should be_true
    argument.name.should eq("x")
    argument.children.size.should eq(1)
  end

  it "uses the ordinary ImplicitArguments route rather than fixture names or nested-call shape" do
    source = "class Owner\n def run\n  perform 1 do |item|\n   item\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "implicit-arguments-simple-argument")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.name.should eq("perform")
    owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    owner.children.size.should eq(1)
    tree.resolve(wrapper.children.last).block_parameters.map(&.name).should eq(["item"])
  end

  it "keeps command-call do ownership on the exact outer call with ordered positional arguments" do
    source = "class Owner\n def run\n  execute left, right do |item|\n   item\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "command-two-argument-owner")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.name.should eq("execute")
    owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    owner.children.map { |argument_ref| tree.resolve(argument_ref).name }.should eq(["left", "right"])
    owner.children.each do |argument_ref|
      tree.resolve(argument_ref).kind.call_with_block?.should be_false
    end
  end

  it "does not attach a brace block to an ImplicitArguments owner" do
    source = "class Owner\n def run\n  execute left, right { value }\n end\nend\n"
    tree = common_call_block_public_complete!(source, "brace-command-argument-precedence")
    owner = tree.nodes.find do |node|
      node.kind.call? && node.name == "execute" && node.call_form.try(&.implicit_arguments?)
    end.not_nil!
    owner.children.size.should eq(2)
    right_argument = tree.resolve(owner.children.last)
    right_argument.kind.call_with_block?.should be_true
    right_wrapper = right_argument
    right_call = tree.resolve(right_wrapper.children.first)
    right_call.name.should eq("right")
    right_call.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "attaches a do block to the source-owned command call with a named argument" do
    source = "class Owner\n def run\n  execute value: 1 do |item|\n   item\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "command-named-argument-do-owner")
    call_text = "execute value: 1"
    call_start = source.index(call_text).not_nil!.to_i64
    wrapper = tree.nodes.find do |node|
      node.kind.call_with_block? && node.span.start_byte == call_start
    end.not_nil!
    wrapper.children.size.should eq(2)

    call = tree.resolve(wrapper.children.first)
    call.name.should eq("execute")
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.span.start_byte.should eq(call_start)
    call.span.end_byte.should eq(call_start + call_text.bytesize.to_i64)
    call.children.size.should eq(1)

    named = tree.resolve(call.children.first)
    named.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named.name.should eq("value")
    named_text = "value: 1"
    named_start = source.index(named_text).not_nil!.to_i64
    named.span.start_byte.should eq(named_start)
    named.span.end_byte.should eq(named_start + named_text.bytesize.to_i64)
    value = tree.resolve(named.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    String.new(source.to_slice[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")

    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block_text = String.new(source.to_slice[block.span.start_byte.to_i...block.span.end_byte.to_i])
    block_text.should eq("do |item|\n   item\n  end")
  end

  it "preserves a command splat under its call-block owner and keeps explicit block arguments refused" do
    source = "class Owner\n def run\n  execute left, *values do\n   1\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "command-splat-do-owner")
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("execute")
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(2)
    left = tree.resolve(call.children.first)
    left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    left.name.should eq("left")
    left.call_form.should eq(AdamasV2::CallForm::Implicit)
    splat = tree.resolve(call.children.last)
    splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
    splat.children.size.should eq(1)
    splat_start = source.index("*values").not_nil!.to_i64
    splat.span.start_byte.should eq(splat_start)
    splat.span.end_byte.should eq(splat_start + "*values".bytesize)
    operand = tree.resolve(splat.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    operand.name.should eq("values")
    operand.call_form.should eq(AdamasV2::CallForm::Implicit)
    String.new(source.to_slice[splat.span.start_byte.to_i...splat.span.end_byte.to_i]).should eq("*values")
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)

    explicit_block = "class Owner\n def run\n  execute left, &callback do\n   1\n  end\n end\nend\n"
    common_call_block_public_tree_free!(explicit_block, "command-explicit-block-do-owner")
  end

  it "parses an adjacent captured block argument as part of a call" do
    block_argument_cases = [
      {"direct-parenthesized-bound", "class B\n def run(value, handler)\n  consume(value, &handler)\n end\nend\n", "consume(value, &handler)", "consume", AdamasV2::CallForm::ParenthesizedDirect, "handler", "Var"},
      {"direct-command-no-prefix", "class B\n def run(handler)\n  consume &handler\n end\nend\n", "consume &handler", "consume", AdamasV2::CallForm::ImplicitArguments, "handler", "Var"},
      {"direct-command-unbound", "class B\n def run(value)\n  consume value, &missing_handler\n end\nend\n", "consume value, &missing_handler", "consume", AdamasV2::CallForm::ImplicitArguments, "missing_handler", "Call"},
      {"receiver-parenthesized-ivar", "class B\n def run(receiver, value)\n  receiver.consume(value, &@handler)\n end\nend\n", "receiver.consume(value, &@handler)", "consume", AdamasV2::CallForm::ReceiverParenthesized, "@handler", "InstanceVariable"},
      {"receiver-parenthesized-named-prefix", "class B\n def run(receiver, handler)\n  receiver.consume(value: 1, &handler)\n end\nend\n", "receiver.consume(value: 1, &handler)", "consume", AdamasV2::CallForm::ReceiverParenthesized, "handler", "Var"},
      {"receiver-command-no-prefix", "class B\n def run(receiver, handler)\n  receiver.consume &handler\n end\nend\n", "receiver.consume &handler", "consume", AdamasV2::CallForm::ReceiverCommandArguments, "handler", "Var"},
      {"receiver-command-call", "class B\n def run(receiver, value)\n  receiver.consume value, &factory()\n end\nend\n", "receiver.consume value, &factory()", "consume", AdamasV2::CallForm::ReceiverCommandArguments, "factory()", "Call"},
      {"direct-named-prefix", "class B\n def run(handler)\n  consume(value: 1, &handler)\n end\nend\n", "consume(value: 1, &handler)", "consume", AdamasV2::CallForm::ParenthesizedDirect, "handler", "Var"},
      {"direct-path", "class B\n def run\n  consume(&Handlers::DEFAULT)\n end\nend\n", "consume(&Handlers::DEFAULT)", "consume", AdamasV2::CallForm::ParenthesizedDirect, "Handlers::DEFAULT", "Path"},
      {"direct-grouped-binary", "class B\n def run(mask, flag)\n  consume(&(mask & flag))\n end\nend\n", "consume(&(mask & flag))", "consume", AdamasV2::CallForm::ParenthesizedDirect, "(mask & flag)", "ExpressionsParen"},
      {"direct-grouped-conditional", "class B\n def run(enabled, left, right)\n  consume(&(if enabled\n    left\n  else\n    right\n  end))\n end\nend\n", "consume(&(if enabled\n    left\n  else\n    right\n  end))", "consume", AdamasV2::CallForm::ParenthesizedDirect, "(if enabled\n    left\n  else\n    right\n  end)", "ExpressionsParen"},
      {"direct-proc", "class B\n def run\n  consume(&->(value : Int32) { value })\n end\nend\n", "consume(&->(value : Int32) { value })", "consume", AdamasV2::CallForm::ParenthesizedDirect, "->(value : Int32) { value }", "ProcLiteral"},
    ] of Tuple(String, String, String, String, AdamasV2::CallForm, String, String)

    block_argument_cases.each do |row|
      label = row[0]
      source = row[1]
      call_text = row[2]
      call_name = row[3]
      form = row[4]
      operand_text = row[5]
      operand_kind = row[6]
      _, call, argument, operand = common_call_block_assert_block_argument!(source, label, call_text, call_name, form, operand_text, operand_kind)
      argument.ref.owner.should eq(call.ref.owner), label
      if label == "direct-command-unbound"
        operand.call_form.should eq(AdamasV2::CallForm::Implicit)
        operand.children.should be_empty
      end
    end
  end

  it "keeps a captured block argument in an admitted typed Proc body" do
    positional_source = "class B\n def run(handler)\n  consume(->(value : Int32) { consume(value, handler) })\n end\nend\n"
    positional_tree = common_call_block_public_complete!(positional_source, "typed-proc-positional-control")
    positional_start = positional_source.index("consume(value, handler)").not_nil!.to_i64
    positional_call = positional_tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" &&
        node.call_form == AdamasV2::CallForm::ParenthesizedDirect && node.span.start_byte == positional_start
    end.not_nil!
    positional_call.children.size.should eq(2)
    positional_call.children.each do |argument_ref|
      positional_tree.resolve(argument_ref).kind.var?.should be_true
    end
    positional_proc = positional_tree.nodes.find { |node| node.kind.to_s == "ProcLiteral" }.not_nil!
    positional_proc.span.start_byte.should be < positional_call.span.start_byte
    positional_proc.span.end_byte.should be >= positional_call.span.end_byte

    block_argument_source = "class B\n def run(handler)\n  consume(->(value : Int32) { consume(value, &handler) })\n end\nend\n"
    block_tree, block_call, block_argument, operand = common_call_block_assert_block_argument!(
      block_argument_source, "typed-proc-block-argument", "consume(value, &handler)", "consume",
      AdamasV2::CallForm::ParenthesizedDirect, "handler", "Var"
    )
    block_call.children.size.should eq(2)
    block_tree.resolve(block_call.children.first).name.should eq("value")
    block_call.children.last.should eq(block_argument.ref)
    operand.name.should eq("handler")
    operand.kind.var?.should be_true
    proc_literal = block_tree.nodes.find { |node| node.kind.to_s == "ProcLiteral" }.not_nil!
    proc_literal.span.start_byte.should be < block_call.span.start_byte
    proc_literal.span.end_byte.should be >= block_call.span.end_byte
  end

  it "keeps block-argument assignment in the surrounding local scope" do
    source = "class B\n def run(handler)\n  consume(&(picked = handler))\n  picked\n end\nend\n"
    tree, call, argument, operand = common_call_block_assert_block_argument!(
      source, "block-argument-assignment-scope", "consume(&(picked = handler))", "consume",
      AdamasV2::CallForm::ParenthesizedDirect, "(picked = handler)", "ExpressionsParen"
    )
    assignment = tree.resolve(operand.children.first)
    assignment.kind.assign?.should be_true
    tree.resolve(assignment.children.first).kind.var?.should be_true
    tree.resolve(assignment.children.first).name.should eq("picked")
    tree.resolve(assignment.children.last).kind.var?.should be_true
    tree.resolve(assignment.children.last).name.should eq("handler")
    after_start = source.rindex("picked").not_nil!.to_i64
    after = tree.nodes.find { |node| node.kind.var? && node.name == "picked" && node.span.start_byte == after_start }.not_nil!
    after.kind.var?.should be_true
    call.children.last.should eq(argument.ref)
  end

  it "keeps a captured block argument separate from shorthand blocks and bitwise ampersand" do
    explicit = "class B\n def run(value, handler)\n  consume(value, &handler)\n end\nend\n"
    explicit_tree, explicit_call, _, _ = common_call_block_assert_block_argument!(
      explicit, "captured-block-argument-not-positional", "consume(value, &handler)", "consume",
      AdamasV2::CallForm::ParenthesizedDirect, "handler", "Var"
    )
    explicit_call.children.size.should eq(2)
    explicit_tree.nodes.count { |node| node.kind.to_s == "BlockArgument" }.should eq(1)

    shorthand_source = "class B\n def run\n  values.map(&.to_s)\n end\nend\n"
    shorthand = common_call_block_public_complete!(shorthand_source, "shorthand-remains-distinct")
    shorthand.nodes.count { |node| node.kind.to_s == "BlockArgument" }.should eq(0)
    shorthand.nodes.count(&.kind.shorthand_block?).should eq(1)

    binary_source = "class B\n def run(mask, flag)\n  consume(mask & flag)\n end\nend\n"
    binary = common_call_block_public_complete!(binary_source, "ordinary-bitwise-ampersand")
    binary.nodes.count { |node| node.kind.to_s == "BlockArgument" }.should eq(0)
    binary_call = binary.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    operation = binary.resolve(binary_call.children.first)
    operation.call_form.should eq(AdamasV2::CallForm::Operator)
    operation.name.should eq("&")

    spaced_source = "class B\n def run\n  consume & handler\n end\nend\n"
    spaced = common_call_block_public_complete!(spaced_source, "spaced-ampersand-is-operator")
    spaced.nodes.count { |node| node.kind.to_s == "BlockArgument" }.should eq(0)
    spaced.nodes.any? { |node| node.kind.call? && node.call_form.try(&.operator?) && node.name == "&" }.should be_true
  end

  it "admits super as an ordinary call slot with a block argument" do
    source = "class B < Parent\n def run(value, handler)\n  super(value, &handler)\n end\nend\n"
    tree = common_call_block_public_complete!(source, "super-block-argument")
    call = tree.nodes.find { |node| node.kind.call? && node.name == "super" }.not_nil!
    tree.resolve(call.children.last).kind.to_s.should eq("BlockArgument")
    tree.resolve(call.children.last).children.size.should eq(1)
  end

  it "keeps malformed block-argument ordering and explicit block attachment tree-free" do
    malformed = [
      {"bare", "class B\n def run\n  consume(&)\n end\nend\n"},
      {"duplicate", "class B\n def run(first, second)\n  consume(&first, &second)\n end\nend\n"},
      {"positional-after", "class B\n def run(handler)\n  consume(&handler, 1)\n end\nend\n"},
      {"trailing-comma", "class B\n def run(handler)\n  consume(&handler,)\n end\nend\n"},
      {"command-positional-after", "class B\n def run(handler)\n  consume 1, &handler, 2\n end\nend\n"},
      {"receiver-explicit-do", "class B\n def run(receiver, handler)\n  receiver.consume(&handler) do\n   1\n  end\n end\nend\n"},
    ] of Tuple(String, String)
    malformed.each do |label, source|
      common_call_block_public_tree_free!(source, "block-argument-#{label}")
    end
  end

  it "rechecks three-name tab-separated parameters in the measured brace family" do
    source = "class H\n def run\n  @items.each { |alpha,\tbeta, gamma| alpha; beta; gamma }\n end\nend\n"
    tree = common_call_block_public_complete!(source, "brace-three-names-tabs")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.block_parameters.map(&.name).should eq(["alpha", "beta", "gamma"])
  end

  it "rechecks three-name tab-separated parameters in the measured do family" do
    source = "class H\n def run\n  @items.each do |alpha,\tbeta, gamma|\n   alpha\n   beta\n   gamma\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "do-three-names-tabs")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.block_parameters.map(&.name).should eq(["alpha", "beta", "gamma"])
  end

  it "accepts the measured Pin line breaks at simple-name header boundaries" do
    source = "class H\n def run\n  @items.each do |\n    alpha\n   ,\tbeta,\n       gamma,\n  |\n   alpha\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(source, "header-boundary-newlines")
    tree.nodes.find(&.kind.block?).not_nil!.block_parameters.map(&.name).should eq(["alpha", "beta", "gamma"])
  end

  it "keeps the measured trailing-comma form distinct from malformed empty slots" do
    trailing = "class H\n def run\n  @items.each do |item,|\n   item\n  end\n end\nend\n"
    tree = common_call_block_public_complete!(trailing, "header-trailing-comma-source-edge")
    tree.nodes.find(&.kind.block?).not_nil!.block_parameters.map(&.name).should eq(["item"])

    malformed = [
      {"empty-header", "class H\n def run\n  @items.each do ||\n   1\n  end\n end\nend\n"},
      {"duplicate-name", "class H\n def run\n  @items.each do |item, item|\n   item\n  end\n end\nend\n"},
      {"double-comma", "class H\n def run\n  @items.each do |item,, other|\n   item\n  end\n end\nend\n"},
    ]
    malformed.each do |label, source|
      common_call_block_public_tree_free!(source, label)
    end
  end
end
