require "../spec_helper"

describe "raw character literal parser admission" do
  it "parses the receiver-free byte_code source" do
    source = "class CharacterProbe\n  def byte_code : UInt8\n    '!'.ord.to_u8\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "character-literal-parser-red",
        "mem://character-literal-parser-red/byte-code",
        "root"
      ),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse

    unless result.status.complete?
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      span = issue.range.as?(AdamasV2::SourceSpan)
      span.should_not be_nil
      opening_quote = source.index("'!").not_nil!.to_i64
      span.not_nil!.start_byte.should eq(opening_quote)
    end

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end
end
