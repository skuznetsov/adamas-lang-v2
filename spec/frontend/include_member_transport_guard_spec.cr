require "../spec_helper"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

# Exercise both explicitly selected V5 maps: the frozen baseline and the
# current tuple-successor map. Include and Extend remain outside both wire
# domains, so this checks the existing rejection boundary without changing
# candidate transport.
private def include_member_transport_serialize(
  source : String,
  revision : AdamasV2::SourceRevision,
  result : AdamasV2::ParseResult,
  schema_digest : String,
) : CandidateSourceClosureTree::SerializedMember
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    schema_digest,
    CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/include_member_transport_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
end

private def include_member_transport_parse(
  source : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("include-member-transport", "mem://include-member/transport", "root"),
    source.to_slice,
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

describe "V5 mixin declaration transport boundary" do
  it "rejects Complete Include and Extend parses without publishing a V5 tree" do
    {
      {"include", "Include", "module Sync\n  class Mutex\n    include Lockable\n  end\nend\n"},
      {"extend", "Extend", "module Sync\n  class Mutex\n    extend Lockable\n  end\nend\n"},
    }.each do |label, kind, source|
      revision, result = include_member_transport_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.nodes.count { |node| node.kind.to_s == kind }.should eq(1), label

      {
        "1eef1a89e75860ad415aadcd5eb9460df0d6f19826071c4f0b952eb0d1c25cf3",
        "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578",
      }.each do |schema_digest|
        serialized = include_member_transport_serialize(source, revision, result, schema_digest)
        serialized.parse_status.should eq("Complete")
        serialized.projection_status.should eq("Rejected")

        document = JSON.parse(String.new(serialized.bytes)).as_h
        document["parse"].as_h["status"].as_s.should eq("Complete")
        projection = document["projection"].as_h
        projection["status"].as_s.should eq("Rejected")
        projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
        projection["issue"].as_h["message"].as_s.should eq(
          "syntax tree contains a SyntaxNodeKind outside the selected candidate schema domain"
        )
        document["tree"].should eq(JSON::Any.new(nil))
      end
    end
  end

  it "continues to publish an existing simple V5 syntax tree" do
    source = "class V5Control\nend\n"
    revision, result = include_member_transport_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    {
      "1eef1a89e75860ad415aadcd5eb9460df0d6f19826071c4f0b952eb0d1c25cf3",
      "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578",
    }.each do |schema_digest|
      serialized = include_member_transport_serialize(source, revision, result, schema_digest)
      serialized.parse_status.should eq("Complete")
      serialized.projection_status.should eq("Complete")

      document = JSON.parse(String.new(serialized.bytes)).as_h
      document["parse"].as_h["status"].as_s.should eq("Complete")
      document["projection"].as_h["status"].as_s.should eq("Complete")
      document["tree"].as_h["nodes"].as_a.any? do |node|
        node.as_h["kind"].as_s == "ClassDef"
      end.should be_true
    end
  end
end
