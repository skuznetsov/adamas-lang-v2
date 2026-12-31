require "../spec_helper"

private def proc_literal_public_parse(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new("proc-literal-public-spec", "mem://proc-literal/public-spec", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision, budget, language_profile: profile).parse
end

private def proc_literal_public_span_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def proc_literal_public_node_at(
  tree : AdamasV2::SyntaxTree,
  start_byte : Int64,
  end_byte : Int64,
  kind_name : String? = nil,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.span.start_byte == start_byte && node.span.end_byte == end_byte &&
      (kind_name.nil? || node.kind.to_s == kind_name)
  end.not_nil!
end

private def proc_literal_public_at(
  tree : AdamasV2::SyntaxTree,
  source : String,
  text : String,
  kind_name : String = "ProcLiteral",
  search_from : Int32 = 0,
) : AdamasV2::SyntaxNode
  start_byte = source.index(text, search_from).not_nil!.to_i64
  proc_literal_public_node_at(tree, start_byte, start_byte + text.bytesize.to_i64, kind_name)
end

private def proc_literal_public_type_name(
  tree : AdamasV2::SyntaxTree,
  type_node : AdamasV2::SyntaxNode,
) : String
  path = if type_node.kind.nilable_type?
           type_node.children.size.should eq(1)
           tree.resolve(type_node.children.first)
         else
           type_node
         end
  path.kind.path?.should be_true
  path_children = path.children
  path_children.size.should eq(1)
  tree.resolve(path_children.first).name.not_nil!
end

private def proc_literal_public_expect_failure(
  source : String,
  status : AdamasV2::ParseStatus,
  code : AdamasV2::ParseIssueCode,
  expected_range_text : String,
  search_from : Int32 = 0,
) : AdamasV2::ParseResult
  result = proc_literal_public_parse(source)
  result.status.should eq(status), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(code)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  proc_literal_public_span_text(result, span).should eq(expected_range_text)
  expected_start = source.index(expected_range_text, search_from).not_nil!.to_i64
  span.start_byte.should eq(expected_start)
  span.end_byte.should eq(expected_start + expected_range_text.bytesize.to_i64)
  result
end

private def proc_literal_public_expect_unsupported(source : String) : AdamasV2::ParseResult
  result = proc_literal_public_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  span.start_byte.should be >= 0
  span.end_byte.should be <= result.revision.byte_size
  span.end_byte.should be > span.start_byte
  result
end

describe "public Proc-literal parser slice" do
  it "admits one bare parameter in the Adamas profile and preserves method captures" do
    source = <<-CRYSTAL
      def map_one(x: type T, fn: T -> type R) -> R
        fn.call(x)
      end
      def examine(flag : Bool)
        map_one(1, ->(x) { flag })
      end
    CRYSTAL
    result = proc_literal_public_parse(
      source,
      profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    )
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    literal_text = "->(x) { flag }"
    literal = proc_literal_public_at(tree, source, literal_text)
    children = literal.children.map { |ref| tree.resolve(ref) }
    children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
    parameter = children[1]
    parameter.name.should eq("x")
    parameter.children.should be_empty
    proc_literal_public_span_text(result, parameter.span).should eq("x")
    body = children.last
    body.children.size.should eq(1)
    captured = tree.resolve(body.children.first)
    captured.kind.var?.should be_true
    captured.name.should eq("flag")

    x_source = "def examine\n  map_one(1, ->(x) { x })\nend"
    x_result = proc_literal_public_parse(
      x_source,
      profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    )
    x_result.status.should eq(AdamasV2::ParseStatus::Complete), x_result.issue.try(&.message)
    x_tree = x_result.tree.not_nil!
    x_literal = proc_literal_public_at(x_tree, x_source, "->(x) { x }")
    x_parameter, x_body = x_literal.children[1..2].map { |ref| x_tree.resolve(ref) }
    x_parameter.children.should be_empty
    x_value = x_tree.resolve(x_body.children.first)
    x_value.kind.var?.should be_true
    x_value.name.should eq("x")
  end

  it "keeps bare Proc parameters unsupported in the Crystal profile" do
    source = "map_one(1, ->(x) { x })"
    result = proc_literal_public_expect_unsupported(source)
    result.issue.not_nil!.message.should eq("Proc parameters require explicit type restrictions")
  end

  it "rejects multi-parameter inferred Proc signatures in the Adamas profile" do
    [
      "consume(1, ->(x, y) { x })",
      "consume(1, ->(x : Int32, y) { x })",
    ].each do |source|
      result = proc_literal_public_parse(
        source,
        profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
      )
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end
  end

  it "distinguishes Proc result annotations from body forms" do
    [
      {"->(x : Int32) :Int32 { x }", ")"},
      {"-> :Int32 { 1 }", "->"},
      {"->()\n  :\"Re\\nsult\" { 1 }", ")"},
    ].each do |source, formal_end|
      result = proc_literal_public_expect_failure(
        source,
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::UnexpectedToken,
        ":",
        source.index(formal_end).not_nil! + formal_end.size,
      )
      result.issue.not_nil!.message.should eq("a space is mandatory between ':' and return type")
    end

    [
      "-> : Int32 { 1 }",
      "->() :(Int32) { 1 }",
      "->(x : Int32) : Int32 { x }",
    ].each do |source|
      result = proc_literal_public_expect_unsupported(source)
      issue = result.issue.not_nil!
      issue.message.should eq("Proc literal result annotations are outside the supported slice")
      span = issue.range.as(AdamasV2::SourceSpan)
      proc_literal_public_span_text(result, span).should eq(":")
      span.start_byte.should eq(source.rindex(":").not_nil!.to_i64)
    end

    bad_body = "->(x : Int32) 1"
    result = proc_literal_public_expect_unsupported(bad_body)
    issue = result.issue.not_nil!
    issue.message.should eq("Proc literal body form is outside the braced and do/end slice")
    proc_literal_public_span_text(result, issue.range.as(AdamasV2::SourceSpan)).should eq("1")
  end

  it "publishes a simple typed Path Proc as an expression with exact owned spans" do
    source = "->(value:Int32){ value }"
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    literal = proc_literal_public_at(tree, source, source)
    proc_literal_public_span_text(result, literal.span).should eq(source)

    children = literal.children.map { |ref| tree.resolve(ref) }
    children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
    proc_literal_public_span_text(result, children.first.span).should eq("->")

    parameter = children[1]
    parameter.name.should eq("value")
    parameter.children.size.should eq(1)
    type = tree.resolve(parameter.children.first)
    type.kind.path?.should be_true
    proc_literal_public_type_name(tree, type).should eq("Int32")
    proc_literal_public_span_text(result, type.span).should eq("Int32")

    body = children.last
    proc_literal_public_span_text(result, body.span).should eq("{ value }")
    body.children.size.should eq(1)
    value = tree.resolve(body.children.first)
    value.kind.var?.should be_true
    value.name.should eq("value")
    proc_literal_public_span_text(result, value.span).should eq("value")
  end

  it "publishes omitted and explicit empty Proc formals without synthetic parameters" do
    cases = [
      {"omitted horizontal brace", "->{ self }", "{ self }", "self"},
      {"omitted LF brace", "->\n{ self }", "{ self }", "self"},
      {"omitted commented do", "-> # between arrow and do\n      do\n        self\n      end", "do\n        self\n      end", "self"},
      {"explicit empty horizontal brace", "->() { self }", "{ self }", "self"},
      {"explicit empty horizontal do", "->() do self end", "do self end", "self"},
      {"explicit empty CRLF brace", "->()\r\n# before brace\r\n{\r\n  self\r\n}", "{\r\n  self\r\n}", "self"},
      {"empty explicit brace body", "->() {}", "{}", ""},
    ]

    cases.each do |label, literal_text, body_text, value_text|
      source = <<-CRYSTAL
        class ProcZeroFormalShape
          def build
            callback = #{literal_text}
            callback
          end
        end
      CRYSTAL
      result = proc_literal_public_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      literal = proc_literal_public_at(tree, source, literal_text)
      proc_literal_public_span_text(result, literal.span).should eq(literal_text), label
      children = literal.children.map { |ref| tree.resolve(ref) }
      children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralBody"]), label
      arrow = children.first
      proc_literal_public_span_text(result, arrow.span).should eq("->"), label
      arrow.span.start_byte.should eq(literal.span.start_byte), label
      body = children.last
      proc_literal_public_span_text(result, body.span).should eq(body_text), label

      if value_text.empty?
        body.children.should be_empty, label
      else
        body.children.size.should eq(1), label
        value = tree.resolve(body.children.first)
        value.kind.var?.should be_true, label
        value.name.should eq("self"), label
        proc_literal_public_span_text(result, value.span).should eq(value_text), label
      end
    end
  end

  it "accepts shared body-header separators after typed formals" do
    cases = [
      {"LF", "->(item : Int32)\n{ item }"},
      {"CRLF", "->(item : Int32)\r\n{ item }"},
      {"comment and LF", "->(item : Int32) # body follows\n{ item }"},
    ]

    cases.each do |label, source|
      result = proc_literal_public_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      literal = proc_literal_public_at(tree, source, source)
      children = literal.children.map { |ref| tree.resolve(ref) }
      children.map(&.kind.to_s).should eq([
        "ProcLiteralArrow",
        "ProcLiteralParameter",
        "ProcLiteralBody",
      ]), label

      parameter = children[1]
      parameter.name.should eq("item"), label
      parameter.children.size.should eq(1), label
      restriction = tree.resolve(parameter.children.first)
      restriction.kind.path?.should be_true, label
      proc_literal_public_type_name(tree, restriction).should eq("Int32"), label
      proc_literal_public_span_text(result, restriction.span).should eq("Int32"), label

      body = children.last
      proc_literal_public_span_text(result, body.span).should eq("{ item }"), label
      body.children.size.should eq(1), label
      value = tree.resolve(body.children.first)
      value.kind.var?.should be_true, label
      value.name.should eq("item"), label
      proc_literal_public_span_text(result, value.span).should eq("item"), label
    end
  end

  it "parses two typed parameters and a left-to-right arithmetic body" do
    source = "->(x : Int32, y : Int32) { x + y }"
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    literal = proc_literal_public_at(tree, source, source)
    children = literal.children.map { |ref| tree.resolve(ref) }
    children.map(&.kind.to_s).should eq([
      "ProcLiteralArrow",
      "ProcLiteralParameter",
      "ProcLiteralParameter",
      "ProcLiteralBody",
    ])
    parameters = children.select { |node| node.kind.to_s == "ProcLiteralParameter" }
    parameters.map { |parameter| parameter.name.not_nil! }.should eq(["x", "y"])

    body = children.last
    expression = tree.resolve(body.children.first)
    expression.kind.call?.should be_true
    expression.call_form.should eq(AdamasV2::CallForm::Operator)
    expression.name.should eq("+")
    expression.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["x", "y"])
    proc_literal_public_span_text(result, expression.span).should eq("x + y")
  end

  it "admits a Proc as the sole direct MethodBody expression" do
    source = <<-CRYSTAL
      class ProcDirectMethodBody
        def run
          ->(item : Int32) { item }
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    method_body.children.size.should eq(1)
    direct = tree.resolve(method_body.children.first)
    direct.kind.to_s.should eq("ProcLiteral")
    proc_literal_public_span_text(result, direct.span).should eq("->(item : Int32) { item }")
  end

  it "admits the two actual typed callback arguments used by ExpressionParser" do
    source = <<-CRYSTAL
      class ProcProbe
        def callbacks
          NominalArithmeticParser.new(
            @session,
            ->(context : StatementContext, grant : IndexWriteStatementGrant?) { parse_atom_with_postfix(context, grant) },
            ->(receiver : NodeRef, context : StatementContext, grant : IndexWriteStatementGrant?) { parse_receiver_postfix(receiver, context, grant) }
          )
        end
      end
    CRYSTAL
    first_text = "->(context : StatementContext, grant : IndexWriteStatementGrant?) { parse_atom_with_postfix(context, grant) }"
    second_text = "->(receiver : NodeRef, context : StatementContext, grant : IndexWriteStatementGrant?) { parse_receiver_postfix(receiver, context, grant) }"

    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    constructor = tree.nodes.find { |node| node.kind.call? && node.name == "new" }.not_nil!
    constructor.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    constructor.children.size.should eq(4)

    receiver = tree.resolve(constructor.children[0])
    receiver.kind.path?.should be_true
    proc_literal_public_span_text(result, receiver.span).should eq("NominalArithmeticParser")
    session = tree.resolve(constructor.children[1])
    session.kind.instance_variable?.should be_true
    session.name.should eq("@session")

    first = tree.resolve(constructor.children[2])
    second = tree.resolve(constructor.children[3])
    first.kind.to_s.should eq("ProcLiteral")
    second.kind.to_s.should eq("ProcLiteral")
    proc_literal_public_span_text(result, first.span).should eq(first_text)
    proc_literal_public_span_text(result, second.span).should eq(second_text)

    first_children = first.children.map { |ref| tree.resolve(ref) }
    first_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralParameter", "ProcLiteralBody"])
    first_children.first.span.end_byte.should eq(first_children.first.span.start_byte + 2)
    first_parameters = first_children.select { |node| node.kind.to_s == "ProcLiteralParameter" }
    first_parameters.map { |parameter| parameter.name.not_nil! }.should eq(["context", "grant"])
    proc_literal_public_type_name(tree, tree.resolve(first_parameters[0].children.first)).should eq("StatementContext")
    grant_type = tree.resolve(first_parameters[1].children.first)
    grant_type.kind.nilable_type?.should be_true
    proc_literal_public_type_name(tree, grant_type).should eq("IndexWriteStatementGrant")
    proc_literal_public_span_text(result, grant_type.span).should eq("IndexWriteStatementGrant?")

    second_children = second.children.map { |ref| tree.resolve(ref) }
    second_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralParameter", "ProcLiteralParameter", "ProcLiteralBody"])
    second_parameters = second_children.select { |node| node.kind.to_s == "ProcLiteralParameter" }
    second_parameters.map { |parameter| parameter.name.not_nil! }.should eq(["receiver", "context", "grant"])
    proc_literal_public_type_name(tree, tree.resolve(second_parameters[0].children.first)).should eq("NodeRef")
    proc_literal_public_type_name(tree, tree.resolve(second_parameters[1].children.first)).should eq("StatementContext")
    second_grant_type = tree.resolve(second_parameters[2].children.first)
    second_grant_type.kind.nilable_type?.should be_true
    proc_literal_public_type_name(tree, second_grant_type).should eq("IndexWriteStatementGrant")

    first_body = tree.resolve(first_children.last.children.first)
    first_body.kind.call?.should be_true
    first_body.name.should eq("parse_atom_with_postfix")
    first_body.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["context", "grant"])
    first_body.children.each do |ref|
      tree.resolve(ref).kind.var?.should be_true
    end

    second_body = tree.resolve(second_children.last.children.first)
    second_body.kind.call?.should be_true
    second_body.name.should eq("parse_receiver_postfix")
    second_body.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["receiver", "context", "grant"])
    second_body.children.each do |ref|
      tree.resolve(ref).kind.var?.should be_true
    end
  end

  it "admits a Proc as one ordinary receiver-free call argument and preserves operators" do
    source = <<-CRYSTAL
      class ProcArgumentProbe
        def run(value : Int32)
          -value
          value - 1
          value > 1
          consume(->(item : Int32) { item })
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    unary = tree.nodes.find { |node| node.kind.call? && node.name == "-" && node.children.size == 1 }.not_nil!
    proc_literal_public_span_text(result, unary.span).should eq("-value")
    subtraction = tree.nodes.find do |node|
      node.kind.call? && node.name == "-" && proc_literal_public_span_text(result, node.span) == "value - 1"
    end.not_nil!
    comparison = tree.nodes.find do |node|
      node.kind.call? && node.name == ">" && proc_literal_public_span_text(result, node.span) == "value > 1"
    end.not_nil!

    consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.children.size.should eq(1)
    argument = tree.resolve(consume.children.first)
    argument.kind.to_s.should eq("ProcLiteral")
    proc_literal_public_span_text(result, argument.span).should eq("->(item : Int32) { item }")
    subtraction.name.should eq("-")
    comparison.name.should eq(">")
  end

  it "admits positional calls and source-owned brace blocks while retaining nested refusals" do
    admitted_bodies = [
      {"combine(y, x)", ["y", "x"]},
      {"combine(x)", ["x"]},
      {"combine(identity(x), y)", ["identity", "y"]},
      {"receiver.combine(x, y)", ["receiver", "x", "y"]},
    ]

    admitted_bodies.each do |body, expected_names|
      source = <<-CRYSTAL
        class ProcBodyCallAdmission
          def run
            consume(->(x : Int32, y : Int32) { #{body} })
          end
        end
      CRYSTAL
      result = proc_literal_public_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      proc_body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
      proc_body.children.size.should eq(1)
      call = tree.resolve(proc_body.children.first)
      call.kind.call?.should be_true
      proc_literal_public_span_text(result, call.span).should eq(body)
      if body.starts_with?("receiver.")
        call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
        call.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(expected_names)
      else
        call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
        call.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(expected_names)
      end
    end

    source = <<-CRYSTAL
      class ProcBodyCallBlockAdmission
        def run
          consume(->(x : Int32, y : Int32) { combine(x, y) { 1 } })
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_literal_public_span_text(result, wrapper.span).should eq("combine(x, y) { 1 }")
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("combine")
    call.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["x", "y"])
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    proc_literal_public_span_text(result, tree.resolve(block.children.first).span).should eq("1")

    nested_proc_bodies = [
      "combine(x, y) { consume(->(nested : Int32) { nested }) }",
      "consume(->(nested : Int32) { nested })",
    ]

    nested_proc_bodies.each do |body|
      source = <<-CRYSTAL
        class ProcBodyCallGuard
          def run
            consume(->(x : Int32, y : Int32) { #{body} })
          end
        end
      CRYSTAL
      result = proc_literal_public_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      proc_literals = tree.nodes.select(&.kind.proc_literal?)
      proc_literals.size.should eq(2)

      outer_start = source.index("->(x : Int32").not_nil!.to_i64
      outer = proc_literal_public_node_at(tree, outer_start, outer_start + "->(x : Int32, y : Int32) { #{body} }".bytesize.to_i64)
      outer.children.map { |ref| tree.resolve(ref).kind.to_s }
        .should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralParameter", "ProcLiteralBody"])
      outer_body = tree.resolve(outer.children.last)
      outer_body.children.size.should eq(1)

      inner = if body.starts_with?("combine")
                wrapper = tree.resolve(outer_body.children.first)
                wrapper.kind.call_with_block?.should be_true
                block = tree.resolve(wrapper.children.last)
                block.children.size.should eq(1)
                consume = tree.resolve(block.children.first)
                consume.kind.call?.should be_true
                consume.name.should eq("consume")
                consume.children.size.should eq(1)
                tree.resolve(consume.children.first)
              else
                consume = tree.resolve(outer_body.children.first)
                consume.kind.call?.should be_true
                consume.name.should eq("consume")
                consume.children.size.should eq(1)
                tree.resolve(consume.children.first)
              end
      inner.kind.proc_literal?.should be_true
      inner.children.map { |ref| tree.resolve(ref).kind.to_s }
        .should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
      inner_parameter = tree.resolve(inner.children[1])
      inner_parameter.name.should eq("nested")
      proc_literal_public_span_text(result, inner_parameter.span).should eq("nested : Int32")
      inner_body = tree.resolve(inner.children.last)
      inner_body.children.size.should eq(1)
      inner_read = tree.resolve(inner_body.children.first)
      inner_read.kind.var?.should be_true
      inner_read.name.should eq("nested")
      proc_literal_public_span_text(result, inner_read.span).should eq("nested")
    end
  end

  it "admits repeated bound variables in a forwarding call" do
    source = <<-CRYSTAL
      class ProcDuplicateForwarding
        def run
          consume(->(x : Int32, y : Int32) { combine(x, x) })
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["x", "x"])
  end

  it "admits an extra bound variable in a forwarding call" do
    source = <<-CRYSTAL
      class ProcExtraForwarding
        def run
          consume(->(x : Int32, y : Int32) { combine(x, y, x) })
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["x", "y", "x"])
  end

  it "admits a forwarding call nested inside callback arithmetic" do
    source = <<-CRYSTAL
      class ProcNestedForwarding
        def run
          consume(->(x : Int32) { forward(x) + x })
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    body.children.size.should eq(1)
    expression = tree.resolve(body.children.first)
    expression.call_form.should eq(AdamasV2::CallForm::Operator)
    expression.name.should eq("+")
    left = tree.resolve(expression.children.first)
    left.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    left.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["x"])
    right = tree.resolve(expression.children.last)
    right.kind.var?.should be_true
    right.name.should eq("x")
  end

  it "captures a distinct bound outer local from a Proc body" do
    source = <<-CRYSTAL
      class ProcOuterCaptureGuard
        def run
          outer = 1
          consume(->(x : Int32) { outer })
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    body.children.size.should eq(1)
    captured = tree.resolve(body.children.first)
    captured.kind.var?.should be_true
    captured.name.should eq("outer")
  end

  it "admits a Proc argument wrapped by a call block with separate body ownership" do
    source = "consume(->(x:Int32){x}) { 1 }"
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    wrapper = tree.resolve(tree.root)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("consume")
    call.children.size.should eq(1)

    literal = tree.resolve(call.children.first)
    literal.kind.proc_literal?.should be_true
    literal.children.map { |ref| tree.resolve(ref).kind.to_s }
      .should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
    body = tree.resolve(literal.children.last)
    value = tree.resolve(body.children.first)
    value.kind.var?.should be_true
    value.name.should eq("x")
    proc_literal_public_span_text(result, value.span).should eq("x")

    block = tree.resolve(wrapper.children.last)
    block.children.size.should eq(1)
    number = tree.resolve(block.children.first)
    number.kind.number_literal?.should be_true
    proc_literal_public_span_text(result, wrapper.span).should eq(source)
  end

  it "walks array argument elements inside an admitted Proc-body call block" do
    scalar_source = <<-CRYSTAL
      class ProcArrayBodyControl
        def run(seed : Int32)
          consume(->(item : Int32) { self.with_scope do
            consume(item, seed)
          end })
        end
      end
    CRYSTAL
    scalar_result = proc_literal_public_parse(scalar_source)
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)

    array_source = <<-CRYSTAL
      class ProcArrayBodyControl
        def run(seed : Int32)
          consume(->(item : Int32) { self.with_scope do
            consume([item], seed)
          end })
        end
      end
    CRYSTAL
    array_result = proc_literal_public_parse(array_source)
    array_result.status.should eq(AdamasV2::ParseStatus::Complete), array_result.issue.try(&.message)
    tree = array_result.tree.not_nil!
    array = tree.nodes.find(&.kind.nonempty_array_literal?).not_nil!
    proc_literal_public_span_text(array_result, array.span).should eq("[item]")
    array.children.size.should eq(1)
    item = tree.resolve(array.children.first)
    item.kind.var?.should be_true
    item.name.should eq("item")
    proc_literal_public_span_text(array_result, item.span).should eq("item")
  end

  it "charges Proc entry to the existing nesting budget after an ordinary call control" do
    budget = AdamasV2::ParseBudget.new(max_nesting: 1)
    ordinary = proc_literal_public_parse("consume(1)", budget)
    ordinary.status.should eq(AdamasV2::ParseStatus::Complete), ordinary.issue.try(&.message)

    source = "consume(->(x:Int32){x})"
    limited = proc_literal_public_parse(source, budget)
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded), limited.issue.try(&.message)
    limited.tree.should be_nil
    limited.root.should be_nil
    issue = limited.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    issue.message.should eq("Proc literal nesting budget exceeded")
    span = issue.range.as(AdamasV2::SourceSpan)
    proc_literal_public_span_text(limited, span).should eq("->")
  end

  it "does not join a spaced minus and greater-than into a Proc arrow" do
    source = <<-CRYSTAL
      class ProcArrowSpacing
        def run
          - > (item : Int32) { item }
        end
      end
    CRYSTAL
    greater_than = source.index(">").not_nil!
    proc_literal_public_expect_failure(
      source,
      AdamasV2::ParseStatus::Rejected,
      AdamasV2::ParseIssueCode::ExpectedExpression,
      ">",
      greater_than
    )
  end

  it "shadows outer bindings inside the Proc, restores them afterward, and does not leak new names" do
    source = <<-CRYSTAL
      class ProcScope
        def run
          outer = 1
          ->(outer : Int32) { outer }
          ->(fresh : Int32) { fresh }
          outer
          fresh
        end
      end
    CRYSTAL
    result = proc_literal_public_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    inner_outer_start = source.index("{ outer }").not_nil!.to_i64 + 2
    inner_outer = proc_literal_public_node_at(tree, inner_outer_start, inner_outer_start + 5)
    inner_outer.kind.var?.should be_true
    inner_outer.name.should eq("outer")

    inner_fresh_start = source.index("{ fresh }").not_nil!.to_i64 + 2
    inner_fresh = proc_literal_public_node_at(tree, inner_fresh_start, inner_fresh_start + 5)
    inner_fresh.kind.var?.should be_true
    inner_fresh.name.should eq("fresh")

    after_first_proc = source.index("  outer\n", source.index("->(fresh").not_nil!).not_nil!.to_i64 + 2
    restored_outer = proc_literal_public_node_at(tree, after_first_proc, after_first_proc + 5)
    restored_outer.kind.var?.should be_true
    restored_outer.name.should eq("outer")

    after_second_proc = source.index("  fresh\n", source.index("->(fresh").not_nil!).not_nil!.to_i64 + 2
    non_leaked_fresh = proc_literal_public_node_at(tree, after_second_proc, after_second_proc + 5)
    non_leaked_fresh.kind.call?.should be_true
    non_leaked_fresh.call_form.should eq(AdamasV2::CallForm::Implicit)
    non_leaked_fresh.name.should eq("fresh")
  end

  it "rejects duplicate parameters and a missing closer while admitting an empty body" do
    duplicate = "->(item : Int32, item : Int32) { item }"
    second_item = duplicate.index("item", duplicate.index(",").not_nil! + 1).not_nil!
    proc_literal_public_expect_failure(
      duplicate,
      AdamasV2::ParseStatus::Rejected,
      AdamasV2::ParseIssueCode::UnexpectedToken,
      "item",
      second_item
    )

    empty_body = "->(item : Int32) { }"
    empty_result = proc_literal_public_parse(empty_body)
    empty_result.status.should eq(AdamasV2::ParseStatus::Complete), empty_result.issue.try(&.message)
    empty_tree = empty_result.tree.not_nil!
    empty_proc_body = empty_tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    empty_proc_body.children.should be_empty
    proc_literal_public_span_text(empty_result, empty_proc_body.span).should eq("{ }")

    missing_closer = "->(item : Int32) { item"
    result = proc_literal_public_parse(missing_closer)
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedRightParen)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    span.start_byte.should eq(missing_closer.bytesize.to_i64)
    span.end_byte.should eq(missing_closer.bytesize.to_i64)
  end

  it "admits multiline body statements while retaining unsupported header and nested forms" do
    untyped = "->(item) { item }"
    proc_literal_public_expect_unsupported(untyped)

    function_pointer = "->byte_code"
    proc_literal_public_expect_unsupported(function_pointer)

    multiline = "->(item : Int32) {\n  item\n}"
    multiline_result = proc_literal_public_parse(multiline)
    multiline_result.status.should eq(AdamasV2::ParseStatus::Complete), multiline_result.issue.try(&.message)
    multiline_tree = multiline_result.tree.not_nil!
    multiline_body = multiline_tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    multiline_body.children.size.should eq(1)
    multiline_value = multiline_tree.resolve(multiline_body.children.first)
    multiline_value.kind.var?.should be_true
    multiline_value.name.should eq("item")
    proc_literal_public_span_text(multiline_result, multiline_value.span).should eq("item")

    nested_generic = "->(item : Array(Int32)) { item }"
    nested_result = proc_literal_public_parse(nested_generic)
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)
    nested_tree = nested_result.tree.not_nil!
    nested_literal = proc_literal_public_at(nested_tree, nested_generic, nested_generic)
    nested_children = nested_literal.children.map { |ref| nested_tree.resolve(ref) }
    nested_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
    nested_parameter = nested_children[1]
    nested_parameter.name.should eq("item")
    nested_type = nested_tree.resolve(nested_parameter.children.first)
    nested_type.kind.to_s.should eq("GenericType")
    proc_literal_public_span_text(nested_result, nested_type.span).should eq("Array(Int32)")
    nested_type.children.map do |ref|
      child = nested_tree.resolve(ref)
      proc_literal_public_span_text(nested_result, child.span)
    end.should eq(["Array", "Int32"])
    nested_body = nested_children.last
    nested_body.children.size.should eq(1)
    nested_value = nested_tree.resolve(nested_body.children.first)
    nested_value.kind.var?.should be_true
    nested_value.name.should eq("item")
    proc_literal_public_span_text(nested_result, nested_value.span).should eq("item")

    nested_function_pointer = "->(item : Int32) { ->byte_code }"
    proc_literal_public_expect_unsupported(nested_function_pointer)
  end
end

module AdamasV2
  describe "Proc literal parser binding scope" do
    it "restores Bound, Initializing, absent names, and call-block depth after an exception" do
      source = "proc body"
      revision = SourceRevision.capture(
        SourceUnitKey.new("proc-literal-binding-scope", "mem://proc-literal-binding-scope", "root"),
        source.to_slice
      )
      session = ParseSession.new(revision, ParseBudget.new)
      session.bind("already_bound")
      session.begin_binding("initializing")
      session.binding_state("new_name").should be_nil
      session.in_call_block_scope?.should be_false

      session.with_call_block_binding_scope do
        session.in_call_block_scope?.should be_true
        failure = expect_raises(ParserAbort) do
          session.with_proc_literal_binding_scope(["already_bound", "initializing", "new_name"]) do
            session.binding_state("already_bound").should eq(ParseBindingState::Bound)
            session.binding_state("initializing").should eq(ParseBindingState::Bound)
            session.binding_state("new_name").should eq(ParseBindingState::Bound)
            session.in_call_block_scope?.should be_true
            session.unsupported(SourceSpan.new(revision, 0_i64, 4_i64), "forced Proc callback failure")
          end
        end
        failure.status.should eq(ParseStatus::Unsupported)
        session.binding_state("already_bound").should eq(ParseBindingState::Bound)
        session.binding_state("initializing").should eq(ParseBindingState::Initializing)
        session.binding_state("new_name").should be_nil
        session.in_call_block_scope?.should be_true
      end

      session.binding_state("already_bound").should eq(ParseBindingState::Bound)
      session.binding_state("initializing").should eq(ParseBindingState::Initializing)
      session.binding_state("new_name").should be_nil
      session.in_call_block_scope?.should be_false
    end
  end
end
