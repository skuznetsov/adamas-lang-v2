require "../spec_helper"

private def lib_nested_callback_parse(
  source : String,
  label : String,
  profile : AdamasV2::SourceLanguageProfile,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("lib-nested-callback", "mem://lib-nested-callback/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def lib_nested_callback_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "nested callback diagnostics in lib types" do
  it "explains nested callback refusals at their arrow in ABI type positions" do
    cases = [
      {"pointer-parameter", "lib L\n  fun f(value : Pointer(Int32 -> Int32))\nend\n"},
      {"static-array-parameter", "lib L\n  fun f(value : StaticArray(Int32 -> Int32, 2))\nend\n"},
      {"struct-field", "lib L\n  struct S\n    value : Pointer(Int32 -> Int32)\n  end\nend\n"},
    ]

    cases.each do |label, source|
      result = lib_nested_callback_parse(source, label, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("callback type notation is outside the C binding ABI slice in this type position")
      span = issue.range.as(AdamasV2::SourceSpan)
      lib_nested_callback_text(result, span).should eq("->")
      span.start_byte.should eq(source.byte_index("->").not_nil!.to_i64)
    end
  end

  it "continues to admit a direct bare FFI callback type" do
    [
      "lib L\n  fun f(callback : Int32 -> Int32)\nend\n",
      "lib L\n  fun f : (Int32 -> Int32)?\nend\n",
    ].each_with_index do |source, index|
      result = lib_nested_callback_parse(source, "direct-callback-#{index}", AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.should_not be_nil
    end
  end
end
