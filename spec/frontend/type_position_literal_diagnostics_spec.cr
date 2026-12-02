require "../spec_helper"

private def type_position_literal_parse(
  source : String,
  label : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("type-position-literal", "mem://type-position-literal/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "type-position literal opener diagnostics" do
  crystal = AdamasV2::SourceLanguageProfile::Crystal
  adamas = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
  cases = [
    {"method-parameter", "def h(x : %(y))\n  x\nend\n", "%(", crystal},
    {"method-parameter-word", "def h(x : %w(y))\n  x\nend\n", "%w(", crystal},
    {"method-parameter-quoted", "def h(x : %q(y))\n  x\nend\n", "%q(", crystal},
    {"adamas-percent-input", "def h(x : %(y)) -> Int32\n  x\nend\n", "%(", adamas},
    {"adamas-arrow-result", "def h(x : type T) -> %(x)\n  x\nend\n", "%(", adamas},
    {"adamas-arrow-result-word", "def h(x : type T) -> %w(x)\n  x\nend\n", "%w(", adamas},
    {"ffi-result", "lib L\n  fun f : %(x)\nend\n", "%(", crystal},
    {"ffi-parameter", "lib L\n  fun f(x : %q(y))\nend\n", "%q(", adamas},
    {"ffi-anonymous-parameter", "lib L\n  fun f(%(y))\nend\n", "%(", crystal},
    {"ffi-anonymous-after-parameter", "lib L\n  fun f(a : Int32, /y/)\nend\n", "/", adamas},
    {"ffi-field", "lib L\n  struct S\n    x : /y/\n  end\nend\n", "/", adamas},
    {"lib-type", "lib L\n  type A =\n    %(y)\nend\n", "%(", crystal},
    {"type-alias", "alias A = %(x)\n", "%(", crystal},
    {"newline-union-arm", "alias A = Int32 |\n  %(x)\n", "%(", crystal},
    {"instance-variable", "class C\n  @x : %(y)\nend\n", "%(", crystal},
    {"typed-local", "def h\n  x : %(y) = 1\n  x\nend\n", "%(", crystal},
    {"nested-generic-result", "def h : Array(%(x))\n  1\nend\n", "%(", crystal},
    {"named-generic-type", "alias A = Tuple(name: %w(x))\n", "%w(", crystal},
    {"static-array-size", "alias A = UInt8[%(y)]\n", "%(", crystal},
    {"static-array-size-union-arm", "alias A = UInt8[Int32 | %w(y)]\n", "%w(", crystal},
    {"regex-result", "def h : /x/\n  1\nend\n", "/", crystal},
    {"bare-percent-result", "def h : %\n  1\nend\n", "%", crystal},
    {"proc-literal-parameter", "->(x : %(y)) { x }\n", "%(", crystal},
    {"parenthesized-cast-target", "def h(x)\n  x.as(/x/)\nend\n", "/", crystal},
    {"is-a-target", "def h(x)\n  x.is_a?(/x/)\nend\n", "/", crystal},
  ]

  cases.each do |label, body, marker, profile|
    it "points #{label} refusal at its opener" do
      source = "# café\n#{body}"
      result = type_position_literal_parse(source, label, profile)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken), label
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(marker), label
      span.start_byte.should eq(source.byte_index(marker).not_nil!.to_i64), label
    end
  end

  [
    {"double slash in a result", "def h : //\n  1\nend\n", crystal},
    {"floor division in a parameter type", "def h(x : Int32 // Int32)\n  x\nend\n", adamas},
  ].each do |label, body, profile|
    it "limits the unsupported #{label} to the token" do
      source = "# café\n#{body}"
      result = type_position_literal_parse(source, label, profile)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      span.start_byte.should eq(source.byte_index("//").not_nil!.to_i64)
      span.end_byte.should eq(span.start_byte + 2)
    end
  end

  it "preserves expression scanning inside typeof operands" do
    [
      "def h(value : typeof(7 % 3))\n  value\nend\n",
      "def h(value : UInt8[typeof(7 % 3)])\n  value\nend\n",
      "def h(value : typeof(%r(x)))\n  value\nend\n",
    ].each_with_index do |source, index|
      result = type_position_literal_parse(source, "typeof-modulo-control-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.should_not be_nil
    end
  end
end
