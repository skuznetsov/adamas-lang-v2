require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def named_call_block_assert_profile(filename : String, expected_method : String) : Nil
  fixture_root = "spec/frontend/fixtures/named_call_arguments_attached_block/profile_matrix"
  member_path = "#{fixture_root}/#{filename}"
  source = File.read(member_path)
  source_sha256 = Digest::SHA256.hexdigest(source)
  manifest_sha256 = "a" * 64
  closure_sha256 = "b" * 64
  head = "c" * 40
  pin_commit = "d" * 40
  pin_tree = "e" * 40
  pin_version = "1.21.1"
  schema_path = "tools/candidate/source_closure_candidate_schema_v5.json"
  schema_sha256 = Digest::SHA256.hexdigest(File.read(schema_path))
  source_uri = "source-closure://#{manifest_sha256}/#{member_path}"

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "adamas-v2-source-closure",
      source_uri,
      "closure:#{closure_sha256}",
    ),
    source.to_slice,
  )
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{filename}: #{result.issue.try(&.message)}"
  tree = result.tree.not_nil!

  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method.name.should eq(expected_method)
  if name_span = method.name_span
    String.new(result.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq(expected_method)
  else
    fail "#{filename}: enclosing method has no source name span"
  end

  wrappers = tree.nodes.select(&.kind.call_with_block?)
  wrappers.size.should eq(1), "#{filename}: expected one do/end callback"
  block = tree.resolve(wrappers.first.children[1])
  block.kind.block?.should be_true
  block.children.size.should eq(1)
  target = tree.resolve(block.children.first)
  target.kind.call?.should be_true
  target.name.should eq("info?")
  target.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  target.name_span.should_not be_nil
  named_argument = target.children.map { |ref| tree.resolve(ref) }
    .find(&.kind.named_argument?).not_nil!
  named_argument.name.should eq("follow_symlinks")
  tree.named_call_argument_member?(named_argument.ref).should be_true

  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    manifest_sha256,
    closure_sha256,
    head,
    pin_version,
    pin_commit,
    pin_tree,
    schema_sha256,
    CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    source_sha256,
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  serialized.parse_status.should eq("Complete"), "#{filename}: parse status changed during serialization"
  serialized.projection_status.should eq("Complete"), "#{filename}: V5 projection was refused"

  document = JSON.parse(String.new(serialized.bytes)).as_h
  document["member"].as_h["path"].as_s.should eq(member_path)
  document["member"].as_h["sha256"].as_s.should eq(source_sha256)
  document["tree"].as_h["nodes"].as_a.any? do |node|
    node.as_h["kind"].as_s == "Call" && node.as_h["name"].as_s? == "info?"
  end.should be_true
end

private def named_call_block_assert_combined_profiles : Nil
  fixture_root = "spec/frontend/fixtures/named_call_arguments_attached_block/profile_matrix"
  filename = "12-combined-profiles.cr"
  member_path = "#{fixture_root}/#{filename}"
  source = File.read(member_path)
  source_sha256 = Digest::SHA256.hexdigest(source)
  manifest_sha256 = "a" * 64
  closure_sha256 = "b" * 64
  head = "c" * 40
  pin_commit = "d" * 40
  pin_tree = "e" * 40
  pin_version = "1.21.1"
  schema_path = "tools/candidate/source_closure_candidate_schema_v5.json"
  schema_sha256 = Digest::SHA256.hexdigest(File.read(schema_path))
  source_uri = "source-closure://#{manifest_sha256}/#{member_path}"

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "adamas-v2-source-closure",
      source_uri,
      "closure:#{closure_sha256}",
    ),
    source.to_slice,
  )
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!

  method_names = tree.nodes.select(&.kind.method_def?).map(&.name).compact.sort
  method_names.should eq(["==", "inspect", "inspect", "inspect", "inspect", "inspect", "名"].sort)
  wrappers = tree.nodes.select(&.kind.call_with_block?)
  wrappers.size.should eq(7)
  unicode_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "名" }.not_nil!
  unicode_assignments = 0
  named_target_calls = [] of AdamasV2::SyntaxNode
  wrappers.each do |wrapper|
    wrapper.children.size.should eq(2)
    block = tree.resolve(wrapper.children[1])
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    statement = tree.resolve(block.children.first)
    target = if wrapper.span.start_byte >= unicode_method.span.start_byte &&
                wrapper.span.end_byte <= unicode_method.span.end_byte
               statement.kind.assign?.should be_true
               statement.children.size.should eq(2)
               lhs = tree.resolve(statement.children[0])
               lhs.kind.var?.should be_true
               lhs.name.should eq("résultat")
               String.new(result.revision.bytes[lhs.span.start_byte.to_i...lhs.span.end_byte.to_i]).should eq("résultat")
               unicode_assignments += 1
               tree.resolve(statement.children[1])
             else
               statement
             end
    target.kind.call?.should be_true
    target.name.should eq("info?")
    target.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    named_argument = target.children.map { |ref| tree.resolve(ref) }
      .find(&.kind.named_argument?).not_nil!
    named_argument.name.should eq("follow_symlinks")
    tree.named_call_argument_member?(named_argument.ref).should be_true
    named_target_calls << target
  end
  unicode_assignments.should eq(1)
  named_target_calls.size.should eq(7)

  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    manifest_sha256,
    closure_sha256,
    head,
    pin_version,
    pin_commit,
    pin_tree,
    schema_sha256,
    CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    source_sha256,
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  serialized.parse_status.should eq("Complete")
  serialized.projection_status.should eq("Complete")

  document = JSON.parse(String.new(serialized.bytes)).as_h
  document["member"].as_h["path"].as_s.should eq(member_path)
  document["member"].as_h["sha256"].as_s.should eq(source_sha256)
  calls = document["tree"].as_h["nodes"].as_a.count do |node|
    node.as_h["kind"].as_s == "Call" && node.as_h["name"].as_s? == "info?"
  end
  calls.should eq(7)
end

private def named_call_block_serialize_inline_source(source : String, label : String)
  source_uri = "source-closure://#{"a" * 64}/inline/#{label}.cr"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-v2-source-closure", source_uri, "closure:#{"b" * 64}"),
    source.to_slice,
  )
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"

  schema_path = "tools/candidate/source_closure_candidate_schema_v5.json"
  schema_sha256 = Digest::SHA256.hexdigest(File.read(schema_path))
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    schema_sha256,
    CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
  )
  member_path = "inline/#{label}.cr"
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  {result, serialized}
end

private def named_call_block_assert_frozen_projection_guard(source : String, label : String,
                                                            expected_wrappers : Int32) : Nil
  result, serialized = named_call_block_serialize_inline_source(source, label)
  tree = result.tree.not_nil!
  wrappers = tree.nodes.select(&.kind.call_with_block?)
  wrappers.size.should eq(expected_wrappers), label
  wrappers.each do |wrapper|
    wrapper.children.size.should eq(2), label
    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true, label
    named_arguments = call.children.map { |ref| tree.resolve(ref) }.select(&.kind.named_argument?)
    named_arguments.should_not be_empty, label
    named_arguments.each do |named_argument|
      tree.named_call_argument_member?(named_argument.ref).should be_true, label
    end
  end

  serialized.parse_status.should eq("Complete"), label
  serialized.projection_status.should eq("Rejected"), label
  document = JSON.parse(String.new(serialized.bytes))
  document["projection"].as_h["status"].as_s.should eq("Rejected"), label
  document["projection"].as_h["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), label
  document["projection"].as_h["issue"].as_h["message"].as_s.should eq(
    "attached-block named-call transport is guard-only in the frozen V4/V5 wire profiles",
  ), label
  document["tree"].as_nil.should be_nil, label
end

describe "attached-block named-call admitted parser profiles" do
  it("keeps the ASCII enclosing-method control source-backed") { named_call_block_assert_profile("01-ascii-control.cr", "inspect") }
  it("keeps Unicode method names source-backed") { named_call_block_assert_profile("02-unicode-method.cr", "名") }
  it("keeps Unicode receiver locals source-backed") { named_call_block_assert_profile("03-unicode-receiver.cr", "inspect") }
  it("keeps typed return annotations with parameters source-backed") { named_call_block_assert_profile("04-return-annotation.cr", "inspect") }
  it("keeps typed return annotations without parameters source-backed") { named_call_block_assert_profile("05-no-parameter-return-annotation.cr", "inspect") }
  it("keeps inherited nominal owners source-backed") { named_call_block_assert_profile("06-inherited-class.cr", "inspect") }
  it("keeps abstract nominal owners source-backed") { named_call_block_assert_profile("07-abstract-class.cr", "inspect") }
  it("keeps struct method owners source-backed") { named_call_block_assert_profile("08-struct.cr", "inspect") }
  it("keeps generic nominal owners source-backed") { named_call_block_assert_profile("09-generic-class.cr", "inspect") }
  it("keeps comparison-named enclosing methods source-backed") { named_call_block_assert_profile("10-comparison-method.cr", "==") }
  it("keeps Unicode block parameters source-backed") { named_call_block_assert_profile("11-unicode-block-parameter.cr", "inspect") }
  it("preserves the measured profile composition in one source-backed member") { named_call_block_assert_combined_profiles }

  it("keeps ordinary named calls in the frozen profile") do
    _result, serialized = named_call_block_serialize_inline_source(
      "def run\n  consume(flag: true)\nend\n",
      "ordinary-named-call",
    )
    serialized.projection_status.should eq("Complete")
  end

  it("keeps named calls inside an attached block body in the frozen profile") do
    source = "def run\n  consume do |item|\n    inspect(value: item)\n  end\nend\n"
    _result, serialized = named_call_block_serialize_inline_source(source, "block-body-named-call")
    serialized.projection_status.should eq("Complete")
  end

  it("guards direct and receiver attached named calls from the frozen profile") do
    named_call_block_assert_frozen_projection_guard(
      "def run\n  consume(flag: true) do |item|\n    item\n  end\nend\n",
      "direct-do",
      1,
    )
    named_call_block_assert_frozen_projection_guard(
      "def run(receiver : Receiver)\n  receiver.consume(flag: true) do |item|\n    item\n  end\nend\n",
      "receiver-do",
      1,
    )
    named_call_block_assert_frozen_projection_guard(
      "def run\n  consume(flag: true) { |item| item }\nend\n",
      "direct-brace",
      1,
    )
    named_call_block_assert_frozen_projection_guard(
      "def run(receiver : Receiver)\n  receiver.consume(flag: true) { |item| item }\nend\n",
      "receiver-brace",
      1,
    )
  end

  it("guards both independently owned named-call block levels") do
    named_call_block_assert_frozen_projection_guard(
      "def run\n  outer(callback: inner(flag: true) do |x|\n    x\n  end) do |y|\n    y\n  end\nend\n",
      "nested-do-do",
      2,
    )
    named_call_block_assert_frozen_projection_guard(
      "def run\n  outer(callback: inner(flag: true) { |x| x }) do |y|\n    y\n  end\nend\n",
      "nested-brace-do",
      2,
    )
  end
end
