require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private RECEIVER_SHORTHAND_PROJECTION_V4_ID = CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID
private RECEIVER_SHORTHAND_PROJECTION_V5_ID = CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID

private def receiver_shorthand_projection_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "adamas-v2-source-closure",
      "source-closure://#{"a" * 64}/src/adamas_v2/frontend/receiver_shorthand_projection_fixture.cr",
      "closure:#{"b" * 64}",
    ),
    source.to_slice,
  )
end

private def receiver_shorthand_projection_serialize(
  result : AdamasV2::ParseResult,
  schema_id : String,
) : CandidateSourceClosureTree::SerializedMember
  schema_path = if schema_id == RECEIVER_SHORTHAND_PROJECTION_V5_ID
                  "tools/candidate/source_closure_candidate_schema_v5.json"
                else
                  "tools/candidate/source_closure_candidate_schema_v4.json"
                end
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    Digest::SHA256.hexdigest(File.read(schema_path)),
    schema_id,
  )
  source = String.new(result.revision.bytes)
  member_path = "src/adamas_v2/frontend/receiver_shorthand_projection_fixture.cr"
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, result.revision).serialize(result)
end

private def receiver_shorthand_projection_assert_source_shape!(
  source : String,
  expression : String,
  expected_form : AdamasV2::CallForm,
  expected_name : String,
  expected_child_kinds : Array(String),
  label : String,
) : AdamasV2::ParseResult
  revision = receiver_shorthand_projection_revision(source)
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  tree = result.tree.not_nil!

  calls = tree.nodes.select { |node| node.kind.call? && node.call_form == expected_form }
  calls.size.should eq(1), label
  call = calls.first
  call.name.should eq(expected_name), label
  call.span.validate_for!(revision)
  call_start = source.index(expression).not_nil!.to_i64
  call.span.start_byte.should eq(call_start), label
  call.span.end_byte.should eq(call_start + expression.bytesize.to_i64), label
  call.name_span.should_not be_nil, label
  name_span = call.name_span.not_nil!
  String.new(revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq(expected_name), label

  children = call.children.map { |ref| tree.resolve(ref) }
  children.map(&.kind.to_s).should eq(expected_child_kinds), label
  children.each do |child|
    child.span.validate_for!(revision)
  end
  block = children.last
  marker_start = source.index("&.", call_start.to_i32).not_nil!.to_i64
  block.span.validate_for!(revision)
  block.span.start_byte.should eq(marker_start), label
  block.span.end_byte.should eq(marker_start + "&.positive?".bytesize.to_i64), label
  String.new(revision.bytes[block.span.start_byte.to_i...block.span.end_byte.to_i]).should eq("&.positive?"), label

  result
end

private def receiver_shorthand_projection_expect_rejected!(result : AdamasV2::ParseResult, label : String) : Nil
  [RECEIVER_SHORTHAND_PROJECTION_V4_ID, RECEIVER_SHORTHAND_PROJECTION_V5_ID].each do |schema_id|
    serialized = receiver_shorthand_projection_serialize(result, schema_id)
    serialized.parse_status.should eq("Complete"), "#{label}: #{schema_id} parse status"
    serialized.projection_status.should eq("Rejected"), "#{label}: #{schema_id} expected Rejected, got #{serialized.projection_status}"
    document = JSON.parse(String.new(serialized.bytes)).as_h
    projection = document["projection"].as_h
    projection["status"].as_s.should eq("Rejected"), "#{label}: #{schema_id}"
    projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), "#{label}: #{schema_id}"
    document["tree"].raw.should be_nil, "#{label}: #{schema_id} must not publish the new tree"
  end
end

describe "receiver shorthand frozen projection boundary" do
  it "refuses method-owned direct shorthand calls in V4 and V5" do
    direct_source = <<-CRYSTAL
      class ReceiverShorthandProjectionProbe
        def direct(value : Int32)
          choose(value, &.positive?)
        end
      end
      CRYSTAL
    direct = receiver_shorthand_projection_assert_source_shape!(
      direct_source,
      "choose(value, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand,
      "choose",
      ["Var", "ShorthandBlock"],
      "direct",
    )
    receiver_shorthand_projection_expect_rejected!(direct, "direct")
  end

  it "refuses method-owned receiver-prefixed shorthand calls in V4 and V5" do
    receiver_source = <<-CRYSTAL
      class ReceiverShorthandProjectionProbe
        def receiver(values : Array(Int32))
          values.map(1, &.positive?)
        end
      end
      CRYSTAL
    receiver = receiver_shorthand_projection_assert_source_shape!(
      receiver_source,
      "values.map(1, &.positive?)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments,
      "map",
      ["Var", "NumberLiteral", "ShorthandBlock"],
      "receiver-prefix",
    )
    receiver_shorthand_projection_expect_rejected!(receiver, "receiver-prefix")
  end

  it "preserves the legacy receiver-only shorthand form in both frozen profiles" do
    source = <<-CRYSTAL
      class ReceiverShorthandProjectionLegacyProbe
        def receiver(values : Array(Int32))
          values.map(&.positive?)
        end
      end
      CRYSTAL
    revision = receiver_shorthand_projection_revision(source)
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    calls = tree.nodes.select do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand
    end
    calls.size.should eq(1)
    calls.first.children.size.should eq(2)
    tree.resolve(calls.first.children.last).kind.shorthand_block?.should be_true

    [RECEIVER_SHORTHAND_PROJECTION_V4_ID, RECEIVER_SHORTHAND_PROJECTION_V5_ID].each do |schema_id|
      serialized = receiver_shorthand_projection_serialize(result, schema_id)
      serialized.parse_status.should eq("Complete"), schema_id
      serialized.projection_status.should eq("Complete"), schema_id
      JSON.parse(String.new(serialized.bytes)).as_h["tree"].raw.should_not be_nil, schema_id
    end
  end
end
