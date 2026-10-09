require "../spec_helper"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

describe "typed local candidate syntax wire" do
  it "preserves the node kind, exact source span, and ordered child refs" do
    source = "class WireProbe\n  def value\n    item : Int32? = nil\n    item\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("typed-local-wire", "mem://typed-local/wire", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!

    identity = CandidateSourceClosureTree::CaptureIdentity.new(
      "a" * 64, "b" * 64, "c" * 40, "1.21.1", "d" * 40, "e" * 40, "f" * 64
    )
    member = CandidateSourceClosureTree::Member.new(
      0, "src/adamas_v2/frontend/typed_local_wire_fixture.cr", source.bytesize.to_i32,
      Digest::SHA256.hexdigest(source)
    )
    serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
    serialized.parse_status.should eq("Complete")
    serialized.projection_status.should eq("Complete")

    document = JSON.parse(String.new(serialized.bytes)).as_h
    document["parse"].as_h["status"].as_s.should eq("Complete")
    document["projection"].as_h["status"].as_s.should eq("Complete")
    wire_tree = document["tree"].as_h
    wire_node = wire_tree["nodes"].as_a.find { |node| node.as_h["kind"].as_s == "TypedLocalDeclaration" }.not_nil!.as_h
    wire_node["span"].as_h["start_byte"].as_i64.should eq(declaration.span.start_byte)
    wire_node["span"].as_h["end_byte"].as_i64.should eq(declaration.span.end_byte)
    wire_node["children"].as_a.map { |ref| ref.as_h["slot"].as_i64 }.should eq(
      declaration.children.map(&.index)
    )
    wire_tree["allocated_node_count"].as_i64.should eq(tree.node_count)
  end
end
