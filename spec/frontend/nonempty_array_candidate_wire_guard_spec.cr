require "../spec_helper"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def nonempty_array_wire_attempt(
  source : String,
  label : String,
  candidate_schema_id : String?,
  schema_sha256 : String = "f" * 64,
) : {AdamasV2::ParseResult, CandidateSourceClosureTree::SerializedMember, JSON::Any}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-array-wire", "mem://nonempty-array-wire/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64, "b" * 64, "c" * 40, "1.21.1", "d" * 40, "e" * 40, schema_sha256,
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

  it "rejects type-headed collection wrappers as whole V4 and V5 projections" do
    schemas = [] of Tuple(String, String?)
    schemas << {"V4", nil.as(String?)}
    schemas << {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)}

    forms = [
      {"hash", "Hash{1 => 2}\n"},
    ]

    schemas.each do |schema_label, schema_id|
      forms.each do |form_label, source|
        result, serialized, document = nonempty_array_wire_attempt(
          source,
          "#{schema_label.downcase}-custom-collection-#{form_label}",
          schema_id
        )
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        serialized.parse_status.should eq("Complete")
        serialized.projection_status.should eq("Rejected")
        document.as_h["projection"].as_h["status"].as_s.should eq("Rejected")
        document.as_h["tree"].raw.should be_nil
      end
    end

    tuple_source = "Set{1, 2}\n"
    tuple_schemas = [
      {"V4", nil.as(String?)},
      {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)},
    ]
    tuple_schemas.each do |schema_label, schema_id|
      error = expect_raises(CandidateSourceClosureTree::ProjectionRejected) do
        nonempty_array_wire_attempt(
          tuple_source,
          "#{schema_label.downcase}-custom-collection-tuple-no-successor-map",
          schema_id
        )
      end
      error.message.should eq(CandidateSourceClosureTree::MemberSerializer::TUPLE_LITERAL_GUARD_MESSAGE)
    end

    tuple_result, tuple_serialized, tuple_document = nonempty_array_wire_attempt(
      tuple_source,
      "v5-custom-collection-tuple-successor-map",
      CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
      CandidateSourceClosureTree::MemberSerializer::TUPLE_LITERAL_SUCCESSOR_SCHEMA_SHA256.not_nil!
    )
    tuple_result.status.should eq(AdamasV2::ParseStatus::Complete), tuple_result.issue.try(&.message)
    tuple_serialized.parse_status.should eq("Complete")
    tuple_serialized.projection_status.should eq("Rejected")
    tuple_projection = tuple_document.as_h["projection"].as_h
    tuple_projection["status"].as_s.should eq("Rejected")
    tuple_issue = tuple_projection["issue"].as_h
    tuple_issue["code"].as_s.should eq("InvalidCandidateTree")
    tuple_issue["message"].as_s.should eq("syntax tree contains a SyntaxNodeKind outside the selected candidate schema domain")
    tuple_document.as_h["tree"].raw.should be_nil

    tuple_tree = tuple_result.tree.not_nil!
    custom_collection = tuple_tree.nodes.find(&.kind.custom_collection_literal?).not_nil!
    custom_collection.children.size.should eq(2)
    tuple_tree.resolve(custom_collection.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tuple_tree.resolve(custom_collection.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
  end

  it "keeps numeric GenericType arguments out of frozen V4/V5 while preserving type-only generics" do
    schemas = [
      {"V4", nil.as(String?)},
      {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)},
    ]
    type_only_source = <<-CR
      class GenericWireProbe
        def value(item : Array(Int32))
          item
        end
      end
      CR
    numeric_source = <<-CR
      class NumericGenericWireProbe
        def value(item : Array(StaticArray(UInt8, 128)))
          item
        end
      end
      CR

    schemas.each do |schema_label, schema_id|
      control_result, control_serialized, control_document = nonempty_array_wire_attempt(
        type_only_source,
        "#{schema_label.downcase}-type-only-generic-control",
        schema_id
      )
      control_result.status.should eq(AdamasV2::ParseStatus::Complete), control_result.issue.try(&.message)
      control_serialized.parse_status.should eq("Complete")
      control_serialized.projection_status.should eq("Complete")
      control_document.as_h["tree"].raw.should_not be_nil

      numeric_result, numeric_serialized, numeric_document = nonempty_array_wire_attempt(
        numeric_source,
        "#{schema_label.downcase}-nested-numeric-generic-refusal",
        schema_id
      )
      numeric_result.status.should eq(AdamasV2::ParseStatus::Complete), numeric_result.issue.try(&.message)
      numeric_serialized.parse_status.should eq("Complete")

      tree = numeric_result.tree.not_nil!
      generics = tree.nodes.select(&.kind.generic_type?)
      generics.size.should eq(2)
      numeric_generic = generics.find do |node|
        node.children.any? { |child| tree.resolve(child).kind.number_literal? }
      end.not_nil!
      String.new(tree.revision.bytes[numeric_generic.span.start_byte.to_i...numeric_generic.span.end_byte.to_i])
        .should eq("StaticArray(UInt8, 128)")

      numeric_serialized.projection_status.should eq("Rejected")
      projection = numeric_document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected")
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
      projection["issue"].as_h["message"].as_s.should contain("numeric GenericType arguments")
      numeric_document.as_h["tree"].raw.should be_nil
    end
  end

  it "keeps StaticArrayType outside frozen V4 and V5 projections" do
    schemas = [
      {"V4", nil.as(String?)},
      {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)},
    ]
    path_source = "class StaticArrayWireProbe\n  def value(item : UInt8)\n    item\n  end\nend\n"
    static_array_source = "class StaticArrayWireProbe\n  def value(item : UInt8[128])\n    item\n  end\nend\n"

    schemas.each do |schema_label, schema_id|
      path_result, path_serialized, path_document = nonempty_array_wire_attempt(
        path_source,
        "#{schema_label.downcase}-static-array-path-control",
        schema_id
      )
      path_result.status.should eq(AdamasV2::ParseStatus::Complete), path_result.issue.try(&.message)
      path_serialized.projection_status.should eq("Complete"), schema_label
      path_document.as_h["tree"].raw.should_not be_nil, schema_label

      array_result, array_serialized, array_document = nonempty_array_wire_attempt(
        static_array_source,
        "#{schema_label.downcase}-static-array-refusal",
        schema_id
      )
      array_result.status.should eq(AdamasV2::ParseStatus::Complete), array_result.issue.try(&.message)
      array_result.tree.not_nil!.nodes.count do |node|
        node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType
      end.should eq(1), schema_label
      array_serialized.parse_status.should eq("Complete"), schema_label
      array_serialized.projection_status.should eq("Rejected"), schema_label
      projection = array_document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected"), schema_label
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), schema_label
      projection["issue"].as_h["message"].as_s
        .should eq("syntax tree contains a SyntaxNodeKind outside the selected candidate schema domain"), schema_label
      array_document.as_h["tree"].raw.should be_nil, schema_label
    end
  end
end
