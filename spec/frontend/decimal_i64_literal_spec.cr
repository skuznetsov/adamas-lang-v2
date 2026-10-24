require "../spec_helper"

private def decimal_i64_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("decimal-i64-spec", "mem://decimal-i64/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def decimal_i64_method_literal(spelling : String) : {AdamasV2::ParseResult, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  source = "class Probe\n  def value\n    #{spelling}\n  end\nend\n"
  parsed = decimal_i64_parse(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  literal = tree.nodes.find do |node|
    node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
  end.not_nil!
  {parsed, tree, literal}
end

private def decimal_i64_method_expression(expression : String) : AdamasV2::ParseResult
  decimal_i64_parse("class Probe\n  def value\n    #{expression}\n  end\nend\n")
end

private def reject_forged_decimal_i64_node(
  source : String,
  raw_spelling : String,
  normalized_value : String,
  payload_value : Int64 | UInt64,
  kind : AdamasV2::IntegerLiteralKind = AdamasV2::IntegerLiteralKind::Decimal,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-decimal-i64", "mem://decimal-i64/forged", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-decimal-i64-tree")
  span = AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64)
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  node = AdamasV2::SyntaxNode.new(
    ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    span,
    nil,
    normalized_value,
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new(
      raw_spelling,
      payload_value,
      kind
    )
  )

  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, ref, [node])
  end
end

private def forged_decimal_i64_boundary_tree(
  source : String,
  start_byte : Int64,
  spelling : String = "1_i64",
  normalized_value : String = "1",
  payload_value : Int64 = 1_i64,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-decimal-i64-boundary", "mem://decimal-i64/boundary", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-decimal-i64-boundary-tree")
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  span = AdamasV2::SourceSpan.new(revision, start_byte, start_byte + spelling.bytesize.to_i64)
  node = AdamasV2::SyntaxNode.new(
    ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    span,
    nil,
    normalized_value,
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new(
      spelling,
      payload_value,
      AdamasV2::IntegerLiteralKind::Decimal
    )
  )
  AdamasV2::SyntaxTree.new(revision, arena, ref, [node])
end

private def reject_forged_decimal_i64_diagnostic(
  source : String,
  code : AdamasV2::LexDiagnosticCode,
  range_start : Int64,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-decimal-i64-diagnostic", "mem://decimal-i64/diagnostic", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-decimal-i64-lexer")
  span = AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64)
  range = AdamasV2::RawByteRange.new(revision, range_start, source.bytesize.to_i64)
  item = AdamasV2::LexError.new(
    AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0_i64)),
    span,
    AdamasV2::LexDiagnostic.new(code, "forged", range)
  )

  expect_raises(ArgumentError) do
    AdamasV2::LexedRevision.new(
      revision,
      AdamasV2::LexStatus::LexicalError,
      arena,
      [item] of AdamasV2::LexItem,
      [AdamasV2::RawByteRange.new(revision, 0_i64, source.bytesize.to_i64)],
      AdamasV2::SourceSpan.new(revision, source.bytesize.to_i64, source.bytesize.to_i64)
    )
  end
end

describe "explicit decimal Int64 literals" do
  it "decodes signed Int64 limits and grouped spellings without a positive intermediate overflow" do
    {
      {"0_i64", 0_i64, "0"},
      {"+1_i64", 1_i64, "+1"},
      {"-0_i64", 0_i64, "-0"},
      {"9223372036854775807_i64", Int64::MAX, "9223372036854775807"},
      {"-9223372036854775808_i64", Int64::MIN, "-9223372036854775808"},
    }.each do |spelling, expected, normalized|
      result = AdamasV2::DecimalInt64Literal.inspect(spelling)
      result.status.should eq(AdamasV2::DecimalInt64LiteralStatus::Valid)
      result.value.should eq(expected)
      result.normalized_value.should eq(normalized)
      AdamasV2::DecimalInt64Literal.decode(spelling).should eq(expected)
    end

    {
      "9223372036854775808_i64",
      "-9223372036854775809_i64",
    }.each do |spelling|
      AdamasV2::DecimalInt64Literal.inspect(spelling).status.should eq(AdamasV2::DecimalInt64LiteralStatus::OutOfRange)
    end

    {
      {"65_536_i64", 65_536_i64, "65536"},
      {"+65_536_i64", 65_536_i64, "+65536"},
      {"-65_536_i64", -65_536_i64, "-65536"},
      {"9_223_372_036_854_775_807_i64", Int64::MAX, "9223372036854775807"},
      {"-9_223_372_036_854_775_808_i64", Int64::MIN, "-9223372036854775808"},
      {"-9_2_2_3_3_7_2_0_3_6_8_5_4_7_7_5_8_0_8_i64", Int64::MIN, "-9223372036854775808"},
    }.each do |spelling, expected, normalized|
      result = AdamasV2::DecimalInt64Literal.inspect(spelling)
      result.status.should eq(AdamasV2::DecimalInt64LiteralStatus::Valid)
      result.value.should eq(expected)
      result.normalized_value.should eq(normalized)
      AdamasV2::DecimalInt64Literal.decode(spelling).should eq(expected)
    end

    {"01_i64", "+01_i64", "0_1_i64", "+0_1_i64", "-0_1_i64", "0_0_i64"}.each do |spelling|
      AdamasV2::DecimalInt64Literal.inspect(spelling).status.should eq(AdamasV2::DecimalInt64LiteralStatus::LeadingZero)
    end
    {"1__0_i64", "1__i64", "_1_i64", "_i64"}.each do |spelling|
      AdamasV2::DecimalInt64Literal.inspect(spelling).status.should eq(AdamasV2::DecimalInt64LiteralStatus::NotCandidate)
    end
    AdamasV2::DecimalInt64Literal.inspect("1_i64x").status.should eq(AdamasV2::DecimalInt64LiteralStatus::NotCandidate)
  end

  it "publishes one exact source-owned token and reconstructs its bytes" do
    {
      "0_i64",
      "+1_i64",
      "-0_i64",
      "-9223372036854775808_i64",
      "65_536_i64",
      "+65_536_i64",
      "-9_223_372_036_854_775_808_i64",
    }.each do |spelling|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("decimal-i64-lex", "mem://decimal-i64/lex", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::Complete)
      tokens = lexed.items.select(AdamasV2::LexToken)
      tokens.size.should eq(1)
      token = tokens.first
      token.kind.should eq(AdamasV2::LexTokenKind::IntegerLiteral)
      token.value.should eq(spelling)
      token.span.start_byte.should eq(0_i64)
      token.span.end_byte.should eq(spelling.bytesize.to_i64)
      token.raw_bytes(revision).should eq(spelling.to_slice)
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end
  end

  it "preserves leading-zero diagnostics, rejects overflow lexically, and defers malformed grouping" do
    {"01_i64" => 0_i64, "+01_i64" => 1_i64, "-01_i64" => 1_i64}.each do |spelling, first_digit|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("decimal-i64-leading-zero", "mem://decimal-i64/leading-zero", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = lexed.items.first.as(AdamasV2::LexError)
      error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::LeadingZeroInteger)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(spelling.bytesize.to_i64)
      error.diagnostic.offending_range.start_byte.should eq(first_digit)
      error.diagnostic.offending_range.end_byte.should eq(first_digit + 1)
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end

    {
      {"01_i64", 0_i64, 1_i64},
      {"+01_i64", 0_i64, 2_i64},
      {"-01_i64", 0_i64, 2_i64},
    }.each do |spelling, expected_start, expected_end|
      parsed = decimal_i64_parse(spelling)
      parsed.status.should eq(AdamasV2::ParseStatus::Rejected)
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::LeadingZeroInteger)
      parsed.issue.not_nil!.range.start_byte.should eq(expected_start)
      parsed.issue.not_nil!.range.end_byte.should eq(expected_end)
      parsed.tree.should be_nil
    end

    {"0_1_i64", "+0_1_i64", "-0_1_i64"}.each do |spelling|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("decimal-i64-grouped-leading-zero", "mem://decimal-i64/grouped-leading-zero", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = lexed.items.first.as(AdamasV2::LexError)
      error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::LeadingZeroInteger)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(spelling.bytesize.to_i64)
      first_digit = spelling.starts_with?("-") || spelling.starts_with?("+") ? 1_i64 : 0_i64
      error.diagnostic.offending_range.start_byte.should eq(first_digit)
      error.diagnostic.offending_range.end_byte.should eq(first_digit + 1)
      lexed.reconstruct(revision).should eq(spelling.to_slice)

      parsed = decimal_i64_parse(spelling)
      parsed.status.should eq(AdamasV2::ParseStatus::Rejected)
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::LeadingZeroInteger)
      parsed.issue.not_nil!.range.start_byte.should eq(0_i64)
      parsed.issue.not_nil!.range.end_byte.should eq(first_digit + 1)
      parsed.tree.should be_nil
    end

    {
      {"9223372036854775808_i64", AdamasV2::LexDiagnosticCode::DecimalInt64OutOfRange},
      {"-9223372036854775809_i64", AdamasV2::LexDiagnosticCode::DecimalInt64OutOfRange},
      {"9_223_372_036_854_775_808_i64", AdamasV2::LexDiagnosticCode::DecimalInt64OutOfRange},
      {"-9_223_372_036_854_775_809_i64", AdamasV2::LexDiagnosticCode::DecimalInt64OutOfRange},
    }.each do |spelling, expected_code|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("decimal-i64-bad-lex", "mem://decimal-i64/bad-lex", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = lexed.items.first.as(AdamasV2::LexError)
      error.diagnostic.code.should eq(expected_code)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(spelling.bytesize.to_i64)
      error.diagnostic.offending_range.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.end_byte.should eq(spelling.bytesize.to_i64)
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end

    {"1__0_i64", "65__536_i64"}.each do |spelling|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("decimal-i64-deferred", "mem://decimal-i64/deferred", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      lexed.items.any?(&.is_a?(AdamasV2::LexError)).should be_false
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end

    malformed_parse = decimal_i64_parse("1__0_i64")
    malformed_parse.status.should eq(AdamasV2::ParseStatus::Unsupported)
    malformed_parse.tree.should be_nil

    bare_grouped_parse = decimal_i64_parse("65_536")
    bare_grouped_parse.status.should eq(AdamasV2::ParseStatus::Complete)
    bare_grouped_tree = bare_grouped_parse.tree.not_nil!
    bare_grouped = bare_grouped_tree.nodes.find(&.kind.number_literal?).not_nil!
    bare_grouped.value.should eq("65536")
    bare_grouped.span.start_byte.should eq(0_i64)
    bare_grouped.span.end_byte.should eq("65_536".bytesize.to_i64)
    bare_grouped_payload = bare_grouped.integer_literal.not_nil!
    bare_grouped_payload.raw_spelling.should eq("65_536")
    bare_grouped_payload.value.should eq(65_536_i64)
    bare_grouped_payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
  end

  it "rejects forged Int64 diagnostic codes and ranges" do
    reject_forged_decimal_i64_diagnostic("01_i64", AdamasV2::LexDiagnosticCode::LeadingZeroInteger, 1_i64)
    reject_forged_decimal_i64_diagnostic(
      "01_i64",
      AdamasV2::LexDiagnosticCode::DecimalInt64OutOfRange,
      0_i64
    )
  end

  it "parses full-token typed values through both legacy and nominal expression routes" do
    {
      {"0_i64", 0_i64, "0"},
      {"+1_i64", 1_i64, "+1"},
      {"-0_i64", 0_i64, "-0"},
      {"9223372036854775807_i64", Int64::MAX, "9223372036854775807"},
      {"-9223372036854775808_i64", Int64::MIN, "-9223372036854775808"},
      {"65_536_i64", 65_536_i64, "65536"},
      {"+65_536_i64", 65_536_i64, "+65536"},
      {"-65_536_i64", -65_536_i64, "-65536"},
      {"9_223_372_036_854_775_807_i64", Int64::MAX, "9223372036854775807"},
      {"-9_223_372_036_854_775_808_i64", Int64::MIN, "-9223372036854775808"},
      {"-9_2_2_3_3_7_2_0_3_6_8_5_4_7_7_5_8_0_8_i64", Int64::MIN, "-9223372036854775808"},
    }.each do |spelling, expected, normalized|
      {decimal_i64_parse(spelling), decimal_i64_method_literal(spelling)[0]}.each do |parsed|
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
        tree = parsed.tree.not_nil!
        literal = tree.nodes.find do |node|
          node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
        end.not_nil!
        payload = literal.integer_literal.not_nil!
        payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
        payload.value.should be_a(Int64)
        payload.value.should eq(expected)
        payload.raw_spelling.should eq(spelling)
        literal.value.should eq(normalized)
        String.new(parsed.revision.bytes[literal.span.start_byte.to_i...literal.span.end_byte.to_i]).should eq(spelling)
        literal.span.end_byte.should eq(literal.span.start_byte + spelling.bytesize.to_i64)
      end
    end
  end

  it "retains contiguous and grouped payloads and spans in nested named-call values" do
    fixture = File.read("#{__DIR__}/fixtures/parser_source_span_full_file/named_call_arguments_direct.cr")
    {
      {"65536_i64", 65_536_i64, "65536"},
      {"65_536_i64", 65_536_i64, "65536"},
    }.each do |spelling, expected, normalized|
      source = fixture.gsub("\"ok\"", spelling)
      parsed = decimal_i64_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      literals = tree.nodes.select do |node|
        node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
      end
      literals.size.should eq(1)
      literal = literals.first
      literal.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
      literal.integer_literal.not_nil!.value.should eq(expected)
      literal.integer_literal.not_nil!.raw_spelling.should eq(spelling)
      literal.value.should eq(normalized)
      literal.span.start_byte.should eq(source.index(spelling).not_nil!.to_i64)
      literal.span.end_byte.should eq(literal.span.start_byte + spelling.bytesize.to_i64)
      String.new(parsed.revision.bytes[literal.span.start_byte.to_i...literal.span.end_byte.to_i]).should eq(spelling)

      decode = tree.nodes.find { |node| node.kind.call? && node.name == "decode" }.not_nil!
      nested = tree.resolve(decode.children.last)
      nested.kind.to_s.should eq("NamedArgument")
      nested.name.should eq("nested")
      decorate = tree.resolve(nested.children.first)
      decorate.kind.to_s.should eq("Call")
      decorate.name.should eq("decorate")
      quoted = tree.resolve(decorate.children.first)
      quoted.kind.to_s.should eq("NamedArgument")
      quoted.name.should eq("quoted")
      tree.resolve(quoted.children.first).ref.should eq(literal.ref)
    end
  end

  it "preserves nested receiver-call argument order and decimal literal spans" do
    {
      {"65536_i64", 65_536_i64},
      {"65_536_i64", 65_536_i64},
    }.each do |spelling, expected|
      source = "CompileSession.new(budget: CompileSessionBudget.new(max_units: 8, max_file_bytes: #{spelling}, max_aggregate_bytes: #{spelling}, parse_budget: ParseBudget.new(128, 20000, 256)))"
      parsed = decimal_i64_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!

      outer = tree.nodes.find do |node|
        node.kind.call? && node.name == "new" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized &&
          node.children.any? { |ref| tree.resolve(ref).kind.named_argument? && tree.resolve(ref).name == "budget" }
      end.not_nil!
      outer_argument = tree.resolve(outer.children.last)
      outer_argument.kind.named_argument?.should be_true
      outer_argument.name.should eq("budget")
      budget_call = tree.resolve(outer_argument.children.first)
      budget_call.kind.call?.should be_true
      budget_call.name.should eq("new")
      budget_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      budget_receiver = tree.resolve(budget_call.children.first)
      budget_receiver.kind.path?.should be_true
      String.new(parsed.revision.bytes[budget_receiver.span.start_byte.to_i...budget_receiver.span.end_byte.to_i]).should eq("CompileSessionBudget")
      budget_arguments = budget_call.children[1..].map { |ref| tree.resolve(ref) }
      budget_arguments.map(&.name).should eq([
        "max_units", "max_file_bytes", "max_aggregate_bytes", "parse_budget",
      ])
      budget_arguments.each do |argument|
        argument.kind.named_argument?.should be_true
      end
      parse_budget = tree.resolve(budget_arguments.last.children.first)
      parse_budget.kind.call?.should be_true
      parse_budget.name.should eq("new")
      parse_budget.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      parse_budget_receiver = tree.resolve(parse_budget.children.first)
      parse_budget_receiver.kind.path?.should be_true
      String.new(parsed.revision.bytes[parse_budget_receiver.span.start_byte.to_i...parse_budget_receiver.span.end_byte.to_i]).should eq("ParseBudget")
      parse_budget_arguments = parse_budget.children[1..].map { |ref| tree.resolve(ref) }
      parse_budget_arguments.map(&.value).should eq(["128", "20000", "256"])

      literal_nodes = tree.nodes.select do |node|
        node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
      end
      literal_nodes.size.should eq(2)
      literal_nodes.each do |literal|
        payload = literal.integer_literal.not_nil!
        payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
        payload.value.should eq(expected)
        payload.raw_spelling.should eq(spelling)
        literal.value.should eq(expected.to_s)
        source_text = String.new(parsed.revision.bytes[literal.span.start_byte.to_i...literal.span.end_byte.to_i])
        source_text.should eq(spelling)
        literal.span.end_byte.should eq(literal.span.start_byte + spelling.bytesize.to_i64)
      end

      outer_text = String.new(parsed.revision.bytes[outer.span.start_byte.to_i...outer.span.end_byte.to_i])
      outer_text.should eq(source)
    end
  end

  it "splits an adjacent binary sign from an explicit positive right operand" do
    method_prefix = "class Probe\n  def value\n    "
    {"1-0_i64" => "-", "1+0_i64" => "+"}.each do |source, operator|
      parsed = decimal_i64_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      call = tree.nodes.find { |node| node.kind.call? && node.name == operator && node.children.size == 2 }.not_nil!
      right = tree.resolve(call.children.last)
      payload = right.integer_literal.not_nil!
      payload.raw_spelling.should eq("0_i64")
      payload.value.should eq(0_i64)
      right.value.should eq("0")
      right.span.start_byte.should eq(source.index("0_i64").not_nil!.to_i64)
      right.span.end_byte.should eq(source.bytesize.to_i64)

      method_parsed = decimal_i64_method_expression(source)
      method_parsed.status.should eq(AdamasV2::ParseStatus::Complete), method_parsed.issue.try(&.message)
      method_tree = method_parsed.tree.not_nil!
      method_call = method_tree.nodes.find do |node|
        node.kind.call? && node.name == operator && node.children.size == 2
      end.not_nil!
      method_right = method_tree.resolve(method_call.children.last)
      method_payload = method_right.integer_literal.not_nil!
      method_payload.raw_spelling.should eq("0_i64")
      method_payload.value.should eq(0_i64)
      method_right.value.should eq("0")
      method_right.span.end_byte.should eq(method_parsed.revision.byte_size - "\n  end\nend\n".bytesize.to_i64)
    end

    {"1-9223372036854775808_i64", "1+9223372036854775808_i64"}.each do |source|
      parsed = decimal_i64_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Rejected), source
      parsed.tree.should be_nil
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::IntegerOutOfRange)
      expected_start = source.starts_with?("1-") ? 2_i64 : 1_i64
      parsed.issue.not_nil!.range.start_byte.should eq(expected_start)
      parsed.issue.not_nil!.range.end_byte.should eq(source.bytesize.to_i64)

      method_parsed = decimal_i64_method_expression(source)
      method_parsed.status.should eq(AdamasV2::ParseStatus::Rejected), source
      method_parsed.tree.should be_nil
      method_parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::IntegerOutOfRange)
      method_parsed.issue.not_nil!.range.start_byte.should eq(expected_start + method_prefix.bytesize.to_i64)
      method_parsed.issue.not_nil!.range.end_byte.should eq(method_prefix.bytesize.to_i64 + source.bytesize.to_i64)
    end

    decrement = decimal_i64_parse("1--9223372036854775808_i64")
    decrement.status.should_not eq(AdamasV2::ParseStatus::Complete)
    decrement.tree.should be_nil

    spaced_negative = "1 - -9223372036854775808_i64"
    spaced_parse = decimal_i64_parse(spaced_negative)
    spaced_parse.status.should eq(AdamasV2::ParseStatus::Complete), spaced_parse.issue.try(&.message)
    spaced_tree = spaced_parse.tree.not_nil!
    spaced_call = spaced_tree.nodes.find { |node| node.kind.call? && node.name == "-" && node.children.size == 2 }.not_nil!
    spaced_right = spaced_tree.resolve(spaced_call.children.last)
    spaced_right.integer_literal.not_nil!.raw_spelling.should eq("-9223372036854775808_i64")
    spaced_right.integer_literal.not_nil!.value.should eq(Int64::MIN)
    spaced_right.span.start_byte.should eq(spaced_negative.index("-922").not_nil!.to_i64)

    method_spaced_parse = decimal_i64_method_expression(spaced_negative)
    method_spaced_parse.status.should eq(AdamasV2::ParseStatus::Complete), method_spaced_parse.issue.try(&.message)
    method_spaced_tree = method_spaced_parse.tree.not_nil!
    method_spaced_right = method_spaced_tree.resolve(
      method_spaced_tree.nodes.find do |node|
        node.kind.call? && node.name == "-" && node.children.size == 2
      end.not_nil!.children.last
    )
    method_spaced_right.integer_literal.not_nil!.raw_spelling.should eq("-9223372036854775808_i64")
    method_spaced_right.span.start_byte.should eq(method_prefix.bytesize.to_i64 + spaced_negative.index("-922").not_nil!.to_i64)
  end

  it "does not fold a whitespace-separated sign and accepts explicit bare and UInt64 controls" do
    parsed = decimal_i64_parse("- 1_i64")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    unary = tree.nodes.find { |node| node.kind.call? && node.name == "-" && node.children.size == 1 }.not_nil!
    operand = tree.resolve(unary.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    operand.span.start_byte.should eq(2_i64)
    operand.integer_literal.not_nil!.raw_spelling.should eq("1_i64")
    operand.integer_literal.not_nil!.value.should eq(1_i64)

    {"42" => AdamasV2::IntegerLiteralKind::Decimal, "1_u64" => AdamasV2::IntegerLiteralKind::DecimalUInt64}.each do |source, kind|
      control = decimal_i64_parse(source)
      control.status.should eq(AdamasV2::ParseStatus::Complete)
      control.tree.not_nil!.nodes.find(&.kind.number_literal?).not_nil!.integer_literal.not_nil!.kind.should eq(kind)
    end
  end

  it "rejects normalized-value, payload, and spelling forgeries in the syntax tree" do
    reject_forged_decimal_i64_node("1_i64", "1_i64", "+1", 1_i64)
    reject_forged_decimal_i64_node("1_i64", "1_i64", "1", 2_i64)
    reject_forged_decimal_i64_node("1_i64", "2_i64", "2", 2_i64)
    reject_forged_decimal_i64_node("1_i64 ", "1_i64", "1", 1_i64)
    reject_forged_decimal_i64_node("1_i64", "1_i64", "1", 1_u64)
    reject_forged_decimal_i64_node("65_536_i64", "65_536_i64", "65_536", 65_536_i64)
    reject_forged_decimal_i64_node("+65_536_i64", "+65_536_i64", "65536", 65_536_i64)
    reject_forged_decimal_i64_node("65_536_i64", "6_5_536_i64", "65536", 65_536_i64)
    reject_forged_decimal_i64_node("65_536_i64", "65_536_i64", "65536", 65_537_i64)
    reject_forged_decimal_i64_node(
      "1_i64",
      "1_i64",
      "1",
      1_u64,
      AdamasV2::IntegerLiteralKind::DecimalUInt64
    )
  end

  it "requires explicit Int64 spans to have identifier and suffix boundaries" do
    {
      {"x1_i64", 1_i64},
      {"π1_i64", "π".bytesize.to_i64},
      {"1_i64x", 0_i64},
      {"1_i64π", 0_i64},
      {"1_i64_", 0_i64},
      {"1_i64!", 0_i64},
      {"1_i64?", 0_i64},
    }.each do |source, start_byte|
      expect_raises(ArgumentError, "NumberLiteral nodes require exactly one typed source-matching integer or float payload and no children/name") do
        forged_decimal_i64_boundary_tree(source, start_byte)
      end
    end

    {
      {"x65_536_i64", 1_i64},
      {"65_536_i64x", 0_i64},
      {"65_536_i64_", 0_i64},
      {"65_536_i64!", 0_i64},
      {"65_536_i64?", 0_i64},
    }.each do |source, start_byte|
      expect_raises(ArgumentError, "NumberLiteral nodes require exactly one typed source-matching integer or float payload and no children/name") do
        forged_decimal_i64_boundary_tree(source, start_byte, "65_536_i64", "65536", 65_536_i64)
      end
    end
  end

  it "preserves punctuation, operator, whitespace, and comment boundaries around explicit Int64 spans" do
    forged_decimal_i64_boundary_tree("(1_i64)", 1_i64)
    forged_decimal_i64_boundary_tree("1_i64+1_i64", 0_i64)
    forged_decimal_i64_boundary_tree("1_i64+1_i64", 6_i64)
    forged_decimal_i64_boundary_tree("\t1_i64 # trailing comment\n", 1_i64)
    forged_decimal_i64_boundary_tree("# leading comment\n1_i64", "# leading comment\n".bytesize.to_i64)
    forged_decimal_i64_boundary_tree("(65_536_i64)", 1_i64, "65_536_i64", "65536", 65_536_i64)
    forged_decimal_i64_boundary_tree("\t65_536_i64 # trailing comment\n", 1_i64, "65_536_i64", "65536", 65_536_i64)
    forged_decimal_i64_boundary_tree("# leading comment\n65_536_i64", "# leading comment\n".bytesize.to_i64, "65_536_i64", "65536", 65_536_i64)
  end
end
