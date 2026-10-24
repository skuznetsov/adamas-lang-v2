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
  it "keeps typed-empty arrays and transports typed nonempty nodes without widening old consumers" do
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

      typed_nonempty_result, typed_nonempty_serialized, typed_nonempty_document = nonempty_array_wire_attempt(
        "[1, 2] of Int32\n",
        "#{label.downcase}-typed-nonempty-shape-guard",
        schema_id
      )
      typed_nonempty_result.status.should eq(AdamasV2::ParseStatus::Complete), typed_nonempty_result.issue.try(&.message)
      typed_nonempty_serialized.parse_status.should eq("Complete")
      typed_nonempty_serialized.projection_status.should eq("Complete")
      typed_projection = typed_nonempty_document.as_h["projection"].as_h
      typed_projection["status"].as_s.should eq("Complete")
      typed_projection["issue"].raw.should be_nil
      typed_tree = typed_nonempty_document.as_h["tree"].as_h
      typed_nodes = typed_tree["nodes"].as_a
      typed_array = typed_nodes.find { |node| node.as_h["kind"].as_s == "ArrayLiteral" }.not_nil!
      typed_array_ref = typed_array.as_h["ref"].as_h
      typed_children = typed_array.as_h["children"].as_a
      typed_children.size.should eq(3)
      typed_children.map { |child| child.as_h["arena_ref"].as_s }.uniq.should eq([typed_array_ref["arena_ref"].as_s])
      child_slots = typed_children.map { |child| child.as_h["slot"].as_i }
      child_nodes = child_slots.map do |slot|
        typed_nodes.find { |node| node.as_h["ref"].as_h["slot"].as_i == slot }.not_nil!
      end
      child_nodes.map { |node| node.as_h["kind"].as_s }.should eq(%w(NumberLiteral NumberLiteral Path))
      child_nodes[0, 2].map { |node| node.as_h["value"].as_s }.should eq(["1", "2"])
      type_path = child_nodes.last
      type_path_children = type_path.as_h["children"].as_a
      type_path_children.size.should eq(1)
      type_path_children.first.as_h["arena_ref"].as_s.should eq(typed_array_ref["arena_ref"].as_s)
      type_segment_slot = type_path_children.first.as_h["slot"].as_i
      type_segment = typed_nodes.find { |node| node.as_h["ref"].as_h["slot"].as_i == type_segment_slot }.not_nil!
      type_segment.as_h["kind"].as_s.should eq("PathSegment")
      type_segment.as_h["name"].as_s.should eq("Int32")
    end
  end
end
