require "../spec_helper"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def symbol_literal_transport_parse(
  source : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("symbol-literal-transport", "mem://symbol-literal/transport", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def symbol_literal_transport_serialize(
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
    "src/adamas_v2/frontend/symbol_literal_transport_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
end

private def symbol_literal_transport_schema_digests : Array(String)
  [
    "1eef1a89e75860ad415aadcd5eb9460df0d6f19826071c4f0b952eb0d1c25cf3",
    "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578",
  ]
end

describe "V5 SymbolLiteral transport boundary" do
  it "rejects a Complete SymbolLiteral parse in both selected V5 maps without a tree" do
    source = "class SymbolTransportProbe\n  def value\n    :checked\n  end\nend\n"
    revision, result = symbol_literal_transport_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.should_not be_nil

    symbol_literal_transport_schema_digests.each do |schema_digest|
      serialized = symbol_literal_transport_serialize(source, revision, result, schema_digest)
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

  it "continues to project the existing simple V5 syntax control in both selected maps" do
    source = "class V5SymbolControl\nend\n"
    revision, result = symbol_literal_transport_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    symbol_literal_transport_schema_digests.each do |schema_digest|
      serialized = symbol_literal_transport_serialize(source, revision, result, schema_digest)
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
