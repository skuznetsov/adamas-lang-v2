require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def block_parameter_projection_identity(candidate_schema_id : String) : CandidateSourceClosureTree::CaptureIdentity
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

private def block_parameter_projection_serialize(
  source : String,
  result : AdamasV2::ParseResult,
  identity : CandidateSourceClosureTree::CaptureIdentity,
) : CandidateSourceClosureTree::SerializedMember
  member_path = "src/adamas_v2/frontend/block_parameter_projection_fixture.cr"
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, result.revision).serialize(result)
end

describe "recursive block-formal frozen wire projections" do
  it "rejects recursive metadata as one tree-free V4/V5 member before leaf serialization" do
    source = "records.each do |(root_id, (relative_path, _))|\n  root_id\n  relative_path\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "block-parameter-projection",
        "mem://block-parameter-projection/recursive",
        "root",
      ),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    block = tree.nodes.find(&.kind.block?).not_nil!
    parameters = block.block_parameters
    parameters.size.should eq(1)
    parameters.first.tuple?.should be_true
    parameters.first.children.last.tuple?.should be_true

    identities = {
      {"v4", block_parameter_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)},
      {"v5", block_parameter_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }
    identities.each do |(version, identity)|
      serialized = block_parameter_projection_serialize(source, parsed, identity)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Rejected"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      document["projection"].as_h["status"].as_s.should eq("Rejected"), version
      issue = document["projection"].as_h["issue"].as_h
      issue["code"].as_s.should eq("InvalidCandidateTree"), version
      issue["message"].as_s.should contain("recursive block parameter metadata"), version
      document["tree"].should eq(JSON::Any.new(nil)), version
    end
  end

  it "keeps a flat block formal Complete in both frozen profiles" do
    source = "records.each do |record|\n  record\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "block-parameter-projection",
        "mem://block-parameter-projection/flat",
        "root",
      ),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    block = parsed.tree.not_nil!.nodes.find(&.kind.block?).not_nil!
    parameters = block.block_parameters
    parameters.size.should eq(1)
    parameters.first.tuple?.should be_false
    parameters.first.name.should eq("record")

    {
      {"v4", block_parameter_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)},
      {"v5", block_parameter_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }.each do |(version, identity)|
      serialized = block_parameter_projection_serialize(source, parsed, identity)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Complete"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      document["projection"].as_h["status"].as_s.should eq("Complete"), version
      document["tree"].should_not eq(JSON::Any.new(nil)), version
    end
  end
end
