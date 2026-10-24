require "../spec_helper"

private def radix_literal_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("numeric-radix-spec", "mem://numeric-radix/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def radix_literal_node(source : String, spelling : String) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("numeric-radix-spec", "mem://numeric-radix/spec", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  nodes = tree.nodes.select { |node| node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling }
  nodes.size.should eq(1)
  {revision, tree, nodes.first}
end

private def radix_tree_with_literal_payload(
  tree : AdamasV2::SyntaxTree,
  literal : AdamasV2::SyntaxNode,
  payload : AdamasV2::IntegerLiteralPayload,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    if node.ref == literal.ref
      AdamasV2::SyntaxNode.new(
        node.ref,
        node.kind,
        node.span,
        node.name,
        node.value,
        node.children,
        call_form: node.call_form,
        name_span: node.name_span,
        path_is_absolute: node.path_is_absolute,
        is_struct: node.is_struct,
        is_abstract: node.is_abstract,
        visibility: node.visibility,
        end_span: node.end_span,
        integer_literal: payload,
        block_parameters: node.block_parameters,
        header_span: node.header_span,
        multi_assignment_layout: node.multi_assignment_layout,
        external_parameter_name: node.external_parameter_name
      )
    else
      node
    end
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "base-aware integer literal spellings" do
  it "preserves observed type, normalized text, raw spelling, and source span" do
    {
      {"0x30", "HexInt32", "48", "48"},
      {"0x7fffffff", "HexInt32", "2147483647", "2147483647"},
      {"0x80000000", "HexInt64", "2147483648", "2147483648"},
      {"0x8000000000000000", "HexUInt64", "9223372036854775808", "9223372036854775808"},
      {"0xffffffffffffffff", "HexUInt64", "18446744073709551615", "18446744073709551615"},
      {"-0x8000000000000000", "HexInt64", "-9223372036854775808", "-9223372036854775808"},
      {"0xdead_beef_u32", "HexUInt32", "3735928559", "3735928559"},
      {"0x30_i32", "HexInt32", "48", "48"},
      {"0xffffffff_u32", "HexUInt32", "4294967295", "4294967295"},
      {"0x30_u8", "HexUInt8", "48", "48"},
      {"0_i32", "DecimalInt32", "0", "0"},
      {"-0_i32", "DecimalInt32", "-0", "0"},
      {"+0_i32", "DecimalInt32", "+0", "0"},
      {"+2147483647_i32", "DecimalInt32", "+2147483647", "2147483647"},
      {"-2147483648_i32", "DecimalInt32", "-2147483648", "-2147483648"},
      {"+1_u32", "DecimalUInt32", "+1", "1"},
      {"4294967295_u32", "DecimalUInt32", "4294967295", "4294967295"},
      {"-0x80000000", "HexInt32", "-2147483648", "-2147483648"},
      {"-0x0", "HexInt32", "-0", "0"},
      {"-0x0_i32", "HexInt32", "-0", "0"},
      {"48", "Decimal", "48", "48"},
    }.each do |row|
      spelling, expected_kind, expected_normalized, expected_value = row
      source = "x = #{spelling}\n"
      revision, _tree, node = radix_literal_node(source, spelling)
      payload = node.integer_literal.not_nil!
      payload.kind.to_s.should eq(expected_kind)
      payload.raw_spelling.should eq(spelling)
      node.value.should eq(expected_normalized)
      payload.value.to_s.should eq(expected_value)
      node.span.start_byte.should eq(4_i64)
      node.span.end_byte.should eq(4_i64 + spelling.bytesize.to_i64)
      AdamasV2::RawByteRange.new(revision, node.span.start_byte, node.span.end_byte).raw_bytes(revision).should eq(spelling.to_slice)
    end
  end

  it "accepts the radix and signed-width endpoints with valid separators" do
    {
      "0x7fff_ffff",
      "0x8000_0000",
      "-0x8000_0000_0000_0000",
      "0xffff_ffff_ffff_ffff",
      "2_147_483_647_i32",
      "-2_147_483_648_i32",
      "4_294_967_295_u32",
      "0xffff_ffff_u32",
      "+1_u32",
    }.each do |spelling|
      parsed = radix_literal_parse("x = #{spelling}\n")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{spelling}: #{parsed.issue.try(&.message)}"
      parsed.tree.should_not be_nil
    end
  end

  it "rejects malformed or out-of-range admitted forms and leaves other suffix families unsupported" do
    {
      {"0x10000000000000000", AdamasV2::ParseStatus::Rejected},
      {"-0x8000000000000001", AdamasV2::ParseStatus::Rejected},
      {"0x_30", AdamasV2::ParseStatus::Rejected},
      {"0x3__0", AdamasV2::ParseStatus::Rejected},
      {"0x30_", AdamasV2::ParseStatus::Rejected},
      {"2147483648_i32", AdamasV2::ParseStatus::Rejected},
      {"-2147483649_i32", AdamasV2::ParseStatus::Rejected},
      {"4294967296_u32", AdamasV2::ParseStatus::Rejected},
      {"-1_u32", AdamasV2::ParseStatus::Rejected},
      {"1__0_i32", AdamasV2::ParseStatus::Rejected},
      {"01_i32", AdamasV2::ParseStatus::Rejected},
      {"0xffffffffffffffff_u32", AdamasV2::ParseStatus::Rejected},
      {"0X30", AdamasV2::ParseStatus::Unsupported},
      {"0x30_i64", AdamasV2::ParseStatus::Unsupported},
    }.each do |spelling, expected_status|
      parsed = radix_literal_parse("x = #{spelling}\n")
      parsed.status.should eq(expected_status), "#{spelling}: #{parsed.issue.try(&.message)}"
      parsed.tree.should be_nil
    end
  end

  it "keeps unrecognized hex suffixes outside the base-aware decoder" do
    AdamasV2::BaseAwareIntegerLiteral.inspect("0x30_i64").status.should eq(
      AdamasV2::BaseAwareIntegerLiteralStatus::NotCandidate
    )
  end

  it "requires the numeric payload union arm to match the source-owned integer kind" do
    {
      {"0x30_u32", 48_i64, AdamasV2::IntegerLiteralKind::HexUInt32},
      {"0x30_i32", 48_u64, AdamasV2::IntegerLiteralKind::HexInt32},
    }.each do |spelling, forged_value, kind|
      source = "x = #{spelling}\n"
      _revision, parsed_tree, literal = radix_literal_node(source, spelling)
      original_payload = literal.integer_literal.not_nil!

      # Reconstructing the parsed arena unchanged is a positive control for the
      # source span, parent edge, and overall tree topology used by the forgery.
      positive = radix_tree_with_literal_payload(parsed_tree, literal, original_payload)
      positive.resolve(positive.root).kind.should eq(parsed_tree.resolve(parsed_tree.root).kind)

      forged_payload = AdamasV2::IntegerLiteralPayload.new(spelling, forged_value, kind)
      expect_raises(
        ArgumentError,
        "NumberLiteral nodes require exactly one typed source-matching integer or float payload and no children/name"
      ) do
        radix_tree_with_literal_payload(parsed_tree, literal, forged_payload)
      end
    end
  end

  it "keeps new and existing unsigned literal kinds outside native scalar output" do
    {
      {"0x30_u32", AdamasV2::IntegerLiteralKind::HexUInt32},
      {"0x8000000000000000", AdamasV2::IntegerLiteralKind::HexUInt64},
      {"0x30_u8", AdamasV2::IntegerLiteralKind::HexUInt8},
      {"1_u64", AdamasV2::IntegerLiteralKind::DecimalUInt64},
    }.each do |spelling, expected_kind|
      source = "#{spelling}\n"
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("numeric-radix-native", "mem://numeric-radix/native", "root"),
        source.to_slice
      )
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      literal = tree.nodes.find(&.kind.number_literal?).not_nil!
      literal.integer_literal.not_nil!.kind.should eq(expected_kind)

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [literal.ref], literal.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      diagnostic.range.as(AdamasV2::SourceSpan).should eq(literal.span)
    end
  end

  it "keeps public lexer token coverage exact for admitted lower-case radix forms" do
    {
      "0x7fff_ffff",
      "0x80000000",
      "0x30_i32",
      "0x30_u32",
      "0x30_u8",
      "-0x80000000",
      "+2147483647_i32",
    }.each do |spelling|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("numeric-radix-lexer", "mem://numeric-radix/lexer", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::Complete), spelling
      tokens = lexed.items.select(AdamasV2::LexToken)
      tokens.size.should eq(1), spelling
      token = tokens.first
      token.kind.should eq(AdamasV2::LexTokenKind::IntegerLiteral)
      token.value.should eq(spelling)
      AdamasV2::RawByteRange.new(revision, token.span.start_byte, token.span.end_byte).raw_bytes(revision).should eq(spelling.to_slice)
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end
  end
end
