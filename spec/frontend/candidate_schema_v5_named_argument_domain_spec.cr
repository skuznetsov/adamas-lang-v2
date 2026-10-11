require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def named_argument_domain_map_kinds(schema_path : String) : Array(String)
  JSON.parse(File.read(schema_path)).as_h["enum_domains"].as_h["SyntaxNodeKind"].as_a.map(&.as_s)
end

private def named_argument_domain_identity(candidate_schema_id : String? = nil) : CandidateSourceClosureTree::CaptureIdentity
  schema_path = if candidate_schema_id == CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
                  "tools/candidate/source_closure_candidate_schema_v5.json"
                else
                  "tools/candidate/source_closure_candidate_schema_v4.json"
                end
  CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    Digest::SHA256.hexdigest(File.read(schema_path)),
    candidate_schema_id,
  )
end

describe "candidate schema v4/v5 append-only producer domains" do
  it "keeps each serializer domain equal to its selected closed schema map" do
    named_argument_domain_map_kinds("tools/candidate/source_closure_candidate_schema_v4.json").should eq(
      CandidateSourceClosureTree::MemberSerializer::V4_SYNTAX_NODE_KINDS
    )
    named_argument_domain_map_kinds("tools/candidate/source_closure_candidate_schema_v5.json").should eq(
      CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS
    )
    CandidateSourceClosureTree::MemberSerializer::V4_SYNTAX_NODE_KINDS.should_not contain("NamedArgument")
    CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS.should contain("NamedArgument")
    CandidateSourceClosureTree::MemberSerializer::V4_SYNTAX_NODE_KINDS.should_not contain("TypeAlias")
    CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS.should contain("TypeAlias")
  end

  it "refuses a genuine named parse under held v4 while admitting it only under explicit v5" do
    source = "class NamedArgumentDomainProbe\n  def invoke\n    decode(enabled: true)\n  end\nend\n"
    member_path = "src/adamas_v2/frontend/named_argument_domain_fixture.cr"
    member = CandidateSourceClosureTree::Member.new(
      0,
      member_path,
      source.bytesize.to_i32,
      Digest::SHA256.hexdigest(source),
    )
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "adamas-v2-source-closure",
        "source-closure://#{"a" * 64}/#{member_path}",
        "closure:#{"b" * 64}",
      ),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "NamedArgument" }.should be_true

    v4 = CandidateSourceClosureTree::MemberSerializer.new(named_argument_domain_identity, member, revision).serialize(parsed)
    v4.parse_status.should eq("Complete")
    v4.projection_status.should eq("Rejected")
    v4_document = JSON.parse(String.new(v4.bytes)).as_h
    v4_document["parse"].as_h["status"].as_s.should eq("Complete")
    v4_document["projection"].as_h["status"].as_s.should eq("Rejected")
    v4_document["projection"].as_h["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
    v4_document["projection"].as_h["issue"].as_h["message"].as_s.should contain(
      "outside the selected candidate schema domain"
    )
    v4_document["tree"].should eq(JSON::Any.new(nil))

    v5_identity = named_argument_domain_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
    v5 = CandidateSourceClosureTree::MemberSerializer.new(v5_identity, member, revision).serialize(parsed)
    v5.parse_status.should eq("Complete")
    v5.projection_status.should eq("Complete")
    v5_document = JSON.parse(String.new(v5.bytes)).as_h
    v5_document["capture"].as_h["candidate_schema_id"].as_s.should eq(
      CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
    )
    v5_document["capture"].as_h["candidate_schema_version"].as_i64.should eq(5_i64)
    v5_document["tree"].should_not eq(JSON::Any.new(nil))
    v5_document["tree"].as_h["nodes"].as_a.any? { |node| node.as_h["kind"].as_s == "NamedArgument" }.should be_true
  end
end
