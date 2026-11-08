require "../spec_helper"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def nonempty_hash_wire_attempt(
  source : String,
  label : String,
  candidate_schema_id : String?,
) : {AdamasV2::ParseResult, CandidateSourceClosureTree::SerializedMember, JSON::Any}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-hash-wire", "mem://nonempty-hash-wire/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64, "b" * 64, "c" * 40, "1.21.1", "d" * 40, "e" * 40, "f" * 64,
    candidate_schema_id
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/nonempty_hash_wire_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source)
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  {result, serialized, JSON.parse(String.new(serialized.bytes))}
end

describe "nonempty hash candidate wire boundary" do
  it "keeps typed-empty hashes supported and refuses the appended ordinary kind in V4 and V5" do
    schemas = [] of Tuple(String, String?)
    schemas << {"V4", nil.as(String?)}
    schemas << {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)}

    schemas.each do |label, schema_id|
      typed_result, typed_serialized, typed_document = nonempty_hash_wire_attempt(
        "{} of Int32 => String\n",
        "#{label.downcase}-typed-empty-control",
        schema_id
      )
      typed_result.status.should eq(AdamasV2::ParseStatus::Complete), typed_result.issue.try(&.message)
      typed_serialized.parse_status.should eq("Complete")
      typed_serialized.projection_status.should eq("Complete")
      typed_document.as_h["projection"].as_h["status"].as_s.should eq("Complete")
      typed_document.as_h["tree"].raw.should_not be_nil

      hash_result, hash_serialized, hash_document = nonempty_hash_wire_attempt(
        "{1 => 2}\n",
        "#{label.downcase}-nonempty-hash-refusal",
        schema_id
      )
      hash_result.status.should eq(AdamasV2::ParseStatus::Complete), hash_result.issue.try(&.message)
      hash_serialized.parse_status.should eq("Complete")
      hash_serialized.projection_status.should eq("Rejected")
      projection = hash_document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected")
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
      hash_document.as_h["tree"].raw.should be_nil

      typed_result, typed_serialized, typed_document = nonempty_hash_wire_attempt(
        "{1 => 2} of Int32 => String\n",
        "#{label.downcase}-nonempty-typed-hash-refusal",
        schema_id
      )
      typed_result.status.should eq(AdamasV2::ParseStatus::Complete), typed_result.issue.try(&.message)
      typed_serialized.parse_status.should eq("Complete")
      typed_serialized.projection_status.should eq("Rejected")
      typed_projection = typed_document.as_h["projection"].as_h
      typed_projection["status"].as_s.should eq("Rejected")
      typed_projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
      typed_document.as_h["tree"].raw.should be_nil
    end
  end
end
