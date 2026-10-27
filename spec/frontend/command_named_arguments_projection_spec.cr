require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def command_named_projection_identity(candidate_schema_id : String? = nil) : CandidateSourceClosureTree::CaptureIdentity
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

private def command_named_projection_parse(source : String, label : String) : AdamasV2::ParseResult
  member_path = "src/adamas_v2/frontend/command_named_arguments_#{label}.cr"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "adamas-v2-source-closure",
      "source-closure://#{"a" * 64}/#{member_path}",
      "closure:#{"b" * 64}",
    ),
    source.to_slice,
  )
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  parsed.issue.should be_nil
  parsed
end

private def command_named_projection(
  parsed : AdamasV2::ParseResult,
  source : String,
  label : String,
  candidate_schema_id : String? = nil,
) : JSON::Any
  member_path = "src/adamas_v2/frontend/command_named_arguments_#{label}.cr"
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(
    command_named_projection_identity(candidate_schema_id),
    member,
    parsed.revision,
  ).serialize(parsed)
  serialized.parse_status.should eq("Complete")
  JSON.parse(String.new(serialized.bytes))
end

describe "command-call named argument projection" do
  it "rejects direct, receiver, and nested command-form named arguments in held v4 and v5" do
    command_cases = [
      {"direct", "consume enabled: true\n", "ImplicitArguments"},
      {"receiver", "receiver.consume enabled: true\n", "ReceiverCommandArguments"},
      {"nested", "outer(inner enabled: true)\n", "ImplicitArguments"},
    ]

    command_cases.each do |label, source, call_form|
      parsed = command_named_projection_parse(source, label)
      tree = parsed.tree.not_nil!
      tree.nodes.any? do |node|
        node.kind.call? && node.call_form.try(&.to_s) == call_form &&
          node.children.any? { |ref| tree.resolve(ref).kind.named_argument? }
      end.should be_true

      [nil, CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID].each do |schema_id|
        document = command_named_projection(parsed, source, label, schema_id).as_h
        document["parse"].as_h["status"].as_s.should eq("Complete")
        document["projection"].as_h["status"].as_s.should eq("Rejected")
        document["projection"].as_h["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
        document["projection"].as_h["issue"].as_h["message"].as_s.should eq(
          CandidateSourceClosureTree::MemberSerializer::COMMAND_NAMED_ARGUMENT_GUARD_MESSAGE
        )
        document["tree"].should eq(JSON::Any.new(nil))
      end
    end
  end

  it "preserves parenthesized named arguments in v5" do
    source = "decode(enabled: true)\n"
    document = command_named_projection(
      command_named_projection_parse(source, "parenthesized"),
      source,
      "parenthesized",
      CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
    ).as_h
    document["projection"].as_h["status"].as_s.should eq("Complete")
    document["tree"].should_not eq(JSON::Any.new(nil))
  end

  it "ignores command-looking text inside literals and comments" do
    source = "message = \"consume enabled: true\" # decode(enabled: true)\n# consume enabled: true\n"
    document = command_named_projection(
      command_named_projection_parse(source, "lookalike"),
      source,
      "lookalike",
      CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
    ).as_h
    document["projection"].as_h["status"].as_s.should eq("Complete")
    document["tree"].should_not eq(JSON::Any.new(nil))
  end
end
