require "../spec_helper"

private def typed_integer_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-integer-spec", "mem://typed-integer/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def typed_integer_numbers(source : String) : Array(AdamasV2::SyntaxNode)
  parsed = typed_integer_parse(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{parsed.issue.try(&.message)}"
  parsed.tree.not_nil!.nodes.select(&.kind.number_literal?).to_a
end

describe AdamasV2::TypedIntegerLiteral do
  it "decodes the type, the value and the normalized text" do
    {
      {"1i8", "TypedInt8", 1, "1"},
      {"-128_i8", "TypedInt8", -128, "-128"},
      {"255u8", "TypedUInt8", 255_u64, "255"},
      {"+255_u8", "TypedUInt8", 255_u64, "+255"},
      {"0xf_f_u8", "TypedUInt8", 255_u64, "255"},
      {"-32_768i16", "TypedInt16", -32_768, "-32768"},
      {"20_u16", "TypedUInt16", 20_u64, "20"},
      {"0u16", "TypedUInt16", 0_u64, "0"},
      {"0_u16", "TypedUInt16", 0_u64, "0"},
      {"2147483647i32", "TypedInt32", 2_147_483_647, "2147483647"},
      {"0b1010", "TypedInt32", 10, "10"},
      {"0o777", "TypedInt32", 511, "511"},
      {"-0o20000000000", "TypedInt32", Int32::MIN, "-2147483648"},
      {"+0x10", "TypedInt32", 16, "+16"},
      {"4096u32", "TypedUInt32", 4096_u64, "4096"},
      {"0b1111_0000_u32", "TypedUInt32", 240_u64, "240"},
      {"0o20000000000", "TypedInt64", 2_147_483_648_i64, "2147483648"},
      {"-9223372036854775808i64", "TypedInt64", Int64::MIN, "-9223372036854775808"},
      {"0x7fff_ffff_ffff_ffffi64", "TypedInt64", Int64::MAX, "9223372036854775807"},
      {"8u64", "TypedUInt64", 8_u64, "8"},
      {"+1_u64", "TypedUInt64", 1_u64, "+1"},
      {"0xffff_ffff_ffff_ffffu64", "TypedUInt64", UInt64::MAX, "18446744073709551615"},
      {"9223372036854775808", "TypedUInt64", 9_223_372_036_854_775_808_u64, "9223372036854775808"},
      {"1i128", "TypedInt128", 1, "1"},
      {"0x1_u128", "TypedUInt128", 1_u64, "1"},
    }.each do |spelling, kind, value, normalized|
      result = AdamasV2::TypedIntegerLiteral.inspect(spelling).not_nil!
      {result.kind.to_s, result.value, result.normalized_value}.should eq({kind, value, normalized}), spelling
      result.value.class.should eq(kind.includes?("UInt") ? UInt64 : Int64), spelling

      source = "value = #{spelling}\n"
      number = typed_integer_numbers(source).first
      payload = number.integer_literal.not_nil!
      {payload.raw_spelling, payload.kind.to_s, payload.value, number.value}.should eq({spelling, kind, value, normalized})
      {number.span.start_byte, number.span.end_byte}.should eq({8, 8 + spelling.bytesize})
    end
  end

  it "leaves the spellings of the older decoders to them" do
    %w(
      0 1 +1 -1 2147483648 1_i32 -1_i32 1_u32 +1_u32 1_i64 -1_i64 1_u64 1_u8
      0x10 -0x10 0x10_i32 0x10_u32 -0x80000000 0xff_u8 0xffffffffffffffff
    ).each do |spelling|
      AdamasV2::TypedIntegerLiteral.inspect(spelling).should be_nil, spelling
      typed_integer_numbers("value = #{spelling}\n").size.should eq(1)
    end
  end

  it "does not admit a malformed or overflowing spelling" do
    %w(
      128i8 -129i8 256u8 -1u8 0x100_u8 32768i16 65536u16 2147483648i32 -2147483649i32 4294967296u32 -1_u32
      9223372036854775808i64 -9223372036854775809i64 18446744073709551616u64 18446744073709551616 -1u64
      -9223372036854775809 0b 0o 0b2 0o8 0b_1 0o1_ 0b1__1 1__u8 1_u8_ 01u8 0_1u8 0B1 0O7 0X10 0X10_u8 0b1f32 1u9 1i7
      1u 1i 1u8x 1u8? 1u8!
    ).each do |spelling|
      AdamasV2::TypedIntegerLiteral.inspect(spelling).should be_nil, spelling
      parsed = typed_integer_parse("value = #{spelling}\n")
      parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), spelling
    end
  end

  it "refuses a valid 128-bit value beyond 64 bits" do
    %w(18446744073709551616_u128 9223372036854775808_i128 -9223372036854775809i128).each do |spelling|
      parsed = typed_integer_parse("value = #{spelling}\n")
      parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), spelling
    end
  end

  it "reads the spellings wherever a number may stand" do
    {
      "f 1u8, 0b11\n",
      "f(1u8, k: 0b11)\n",
      "a = [1u8, 0b11]\n",
      "a = {1u8 => 0b11}\n",
      "a = 1u8..0b11\n",
      "a = 1u8 + 0b11\n",
      "a = 1u8+0b11\n",
      "case a\nwhen 1u8 then 0b11\nend\n",
      "def f(a = 1u8)\n  0b11\nend\n",
      "module M\n  A = 1u8\n  B = 0b11\nend\n",
      "enum E : UInt8\n  A = 1u8\n  B = 0b11\nend\n",
      "a = uninitialized StaticArray(Int32, 0b11)\nb = 1u8\n",
      "a = \"\#{1u8} \#{0b11}\"\n",
    }.each do |source|
      numbers = typed_integer_numbers(source)
      numbers.map(&.integer_literal.not_nil!.raw_spelling).sort!.should eq(%w(0b11 1u8)), source
    end
    typed_integer_numbers("a = 1u8.to_i\n").size.should eq(1)
    typed_integer_numbers("a = 9223372036854775808.5\n").first.float_literal.should_not be_nil
  end

  it "reads the digits again after a sign that is an operator" do
    {
      {"a = b\na -0x10_i16\n", "0x10_i16", "TypedInt16"},
      {"a = b\na-4096u32\n", "4096u32", ""},
      {"a = b\na +0b11\n", "0b11", "TypedInt32"},
      {"a = b\na +255u8\n", "255u8", "TypedUInt8"},
      {"a = b\na -0o1000000000000000000000\n", "0o1000000000000000000000", "TypedUInt64"},
    }.each do |source, digits, kind|
      if kind.empty?
        # Pin rejects the signed spelling before it splits the sign off.
        typed_integer_parse(source).status.should_not eq(AdamasV2::ParseStatus::Complete), source
      else
        number = typed_integer_numbers(source).first
        number.integer_literal.not_nil!.raw_spelling.should eq(digits)
        number.integer_literal.not_nil!.kind.to_s.should eq(kind), source
        number.span.start_byte.should eq(source.rindex(digits).not_nil!)
      end
    end

    {"-0x80_i8", "-128i8", "-32768i16", "-2147483648i32", "-9223372036854775808i64"}.each do |spelling|
      source = "a = b\na #{spelling}\n"
      parsed = typed_integer_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Rejected), source
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::IntegerOutOfRange)
      parsed.issue.not_nil!.range.start_byte.should eq(source.rindex(spelling).not_nil! + 1)
    end
  end

  it "has no Int32 value for a typed kind" do
    {"1i32", "1u8", "0b1"}.each do |spelling|
      typed_integer_numbers("value = #{spelling}\n").first.integer_literal.not_nil!.int32_value.should be_nil
    end
  end

  it "refuses a tree whose payload does not match the spelling" do
    source = "value = 0b11\n"
    tree = typed_integer_parse(source).tree.not_nil!
    {
      {"0b11", 3_i64, AdamasV2::IntegerLiteralKind::TypedInt32, true},
      {"0b11", 3_i64, AdamasV2::IntegerLiteralKind::TypedInt64, false},
      {"0b11", 3_i64, AdamasV2::IntegerLiteralKind::HexInt32, false},
      {"0b11", 3_u64, AdamasV2::IntegerLiteralKind::TypedInt32, false},
      {"0b11", 2_i64, AdamasV2::IntegerLiteralKind::TypedInt32, false},
      {"0b10", 2_i64, AdamasV2::IntegerLiteralKind::TypedInt32, false},
    }.each do |spelling, value, kind, valid|
      nodes = tree.nodes.map do |node|
        next node unless node.kind.number_literal?
        payload = AdamasV2::IntegerLiteralPayload.new(spelling, value, kind)
        AdamasV2::SyntaxNode.new(node.ref, node.kind, node.span, node.name, node.value, node.children, integer_literal: payload)
      end
      if valid
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes).nodes.size.should eq(tree.nodes.size)
      else
        expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes) }
      end
    end
  end
end

describe "float suffixes without an underscore" do
  it "reads the type and keeps the spelling" do
    {
      {"1f32", AdamasV2::FloatLiteralKind::Float32},
      {"1.5f32", AdamasV2::FloatLiteralKind::Float32},
      {"-1e3f64", AdamasV2::FloatLiteralKind::Float64},
      {"0f64", AdamasV2::FloatLiteralKind::Float64},
      {"1_000.0_f64", AdamasV2::FloatLiteralKind::Float64},
    }.each do |spelling, kind|
      payload = typed_integer_numbers("value = #{spelling}\n").first.float_literal.not_nil!
      {payload.raw_spelling, payload.kind}.should eq({spelling, kind})
    end

    {"1f16", "1f", "1__f32", "1.5_f", "1f32x", "1.5u8", "01f32"}.each do |spelling|
      typed_integer_parse("value = #{spelling}\n").status.should_not eq(AdamasV2::ParseStatus::Complete), spelling
    end
  end
end
