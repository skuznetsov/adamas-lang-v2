require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def regex_literal_projection_identity(candidate_schema_id : String) : CandidateSourceClosureTree::CaptureIdentity
  schema_sha256 = if candidate_schema_id == CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
                    "f" * 64
                  else
                    Digest::SHA256.hexdigest(File.read("tools/candidate/source_closure_candidate_schema_v4.json"))
                  end
  CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    schema_sha256,
    candidate_schema_id,
  )
end

private def regex_literal_projection_serialize(
  source : String,
  result : AdamasV2::ParseResult,
  identity : CandidateSourceClosureTree::CaptureIdentity,
) : CandidateSourceClosureTree::SerializedMember
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/regex_literal_projection_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, result.revision).serialize(result)
end

describe "regex literal frozen V4/V5 projections" do
  it "rejects the complete RegexLiteral member tree in both frozen profiles" do
    source = "pattern = /a/i\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "regex-literal-projection",
        "mem://regex-literal-projection/regex",
        "root",
      ),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail

    tree = parsed.tree.not_nil!
    regex = tree.nodes.find { |node| node.kind.to_s == "RegexLiteral" }.not_nil!
    regex.span.start_byte.should eq(source.index('/').not_nil!.to_i64)
    regex.span.end_byte.should eq(source.index('\n').not_nil!.to_i64)
    source.byte_slice(regex.span.start_byte.to_i, (regex.span.end_byte - regex.span.start_byte).to_i).should eq("/a/i")
    regex.regex_options.should eq("i")

    {
      {"v4", regex_literal_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)},
      {"v5", regex_literal_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }.each do |(version, identity)|
      serialized = regex_literal_projection_serialize(source, parsed, identity)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Rejected"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      document["projection"].as_h["status"].as_s.should eq("Rejected"), version
      issue = document["projection"].as_h["issue"].as_h
      issue["code"].as_s.should eq("InvalidCandidateTree"), version
      issue["message"].as_s.should contain("outside the selected candidate schema domain"), version
      document["tree"].should eq(JSON::Any.new(nil)), version
    end
  end

  it "keeps a supported ordinary expression Complete in both profiles" do
    source = "value = \"plain\"\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "regex-literal-projection",
        "mem://regex-literal-projection/control",
        "root",
      ),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail

    {
      {"v4", regex_literal_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)},
      {"v5", regex_literal_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }.each do |(version, identity)|
      serialized = regex_literal_projection_serialize(source, parsed, identity)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Complete"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      document["projection"].as_h["status"].as_s.should eq("Complete"), version
      document["tree"].should_not eq(JSON::Any.new(nil)), version
    end
  end
end
