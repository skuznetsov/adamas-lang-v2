require "../spec_helper"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def nonempty_array_wire_attempt(
  source : String,
  label : String,
  candidate_schema_id : String?,
) : {AdamasV2::ParseResult, CandidateSourceClosureTree::SerializedMember, JSON::Any}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-array-wire", "mem://nonempty-array-wire/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64, "b" * 64, "c" * 40, "1.21.1", "d" * 40, "e" * 40, "f" * 64,
    candidate_schema_id
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/nonempty_array_wire_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source)
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  {result, serialized, JSON.parse(String.new(serialized.bytes))}
end

describe "nonempty array candidate wire boundary" do
  it "keeps typed-empty arrays in V4/V5 while refusing the appended nonempty kind" do
    schemas = [] of Tuple(String, String?)
    v4_schema_id = nil.as(String?)
    v5_schema_id = CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)
    schemas << {"V4", v4_schema_id}
    schemas << {"V5", v5_schema_id}

    schemas.each do |label, schema_id|
      empty_result, empty_serialized, empty_document = nonempty_array_wire_attempt(
        "[] of Int32\n",
        "#{label.downcase}-typed-empty-control",
        schema_id
      )
      empty_result.status.should eq(AdamasV2::ParseStatus::Complete), empty_result.issue.try(&.message)
      empty_serialized.parse_status.should eq("Complete")
      empty_serialized.projection_status.should eq("Complete")
      empty_document.as_h["projection"].as_h["status"].as_s.should eq("Complete")
      empty_document.as_h["tree"].raw.should_not be_nil

      nonempty_result, nonempty_serialized, nonempty_document = nonempty_array_wire_attempt(
        "[1, 2]\n",
        "#{label.downcase}-nonempty-kind-guard",
        schema_id
      )
      nonempty_result.status.should eq(AdamasV2::ParseStatus::Complete), nonempty_result.issue.try(&.message)
      nonempty_serialized.parse_status.should eq("Complete")
      nonempty_serialized.projection_status.should eq("Rejected")
      projection = nonempty_document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected")
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
      nonempty_document.as_h["tree"].raw.should be_nil
    end
  end
end
