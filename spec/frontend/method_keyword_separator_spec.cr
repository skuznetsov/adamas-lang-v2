require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def method_keyword_separator_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-keyword-separator", "mem://method-keyword-separator/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_keyword_separator_assert_complete(
  source : String,
  label : String,
  method_name : String,
  parameter_names : Array(String),
  marker_position : Int32,
) : AdamasV2::ParseResult
  result = method_keyword_separator_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  methods = tree.nodes.select(&.kind.method_def?)
  methods.size.should eq(1)
  method = methods.first
  method.name.should eq(method_name)
  signature_ref = method.children.find { |ref| tree.resolve(ref).kind.method_signature? }.not_nil!
  signature = tree.resolve(signature_ref)
  marker_refs = signature.children.select { |ref| tree.resolve(ref).kind.method_keyword_separator? }
  marker_refs.size.should eq(1)
  marker = tree.resolve(marker_refs.first)
  signature.children[marker_position].should eq(marker.ref)

  parameters = signature.children.compact_map do |ref|
    node = tree.resolve(ref)
    node if node.kind.method_parameter? || node.kind.instance_variable_parameter?
  end
  parameters.map(&.name.not_nil!).should eq(parameter_names)

  marker.span.validate_for!(result.revision)
  marker.span.end_byte.should eq(marker.span.start_byte + 1)
  String.new(result.revision.bytes[marker.span.start_byte.to_i...marker.span.end_byte.to_i]).should eq("*")
  marker.name.should be_nil
  marker.value.should be_nil
  marker.children.should be_empty
  marker.integer_literal.should be_nil
  result
end

private def method_keyword_separator_assert_unsupported(source : String, label : String) : AdamasV2::ParseResult
  result = method_keyword_separator_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.tree.should be_nil
  result.root.should be_nil
  result
end

private def method_splat_projection_identity(candidate_schema_id : String) : CandidateSourceClosureTree::CaptureIdentity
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

private def method_splat_projection_serialize(
  source : String,
  result : AdamasV2::ParseResult,
  identity : CandidateSourceClosureTree::CaptureIdentity,
) : CandidateSourceClosureTree::SerializedMember
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/method_splat_projection_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, result.revision).serialize(result)
end

describe "bare method keyword-only separator" do
  it "preserves one source-owned marker between typed ordinary parameters" do
    source = "class KeywordProbe\n  def check(value : Int32, *, required : Bool) : Bool\n    required\n  end\nend\n"
    method_keyword_separator_assert_complete(source, "ordinary", "check", ["value", "required"], 1)
  end

  it "preserves an empty named-argument corridor and admits horizontal space before the comma" do
    source = "class KeywordProbe\n  def check(value : Int32, * \t, required : Bool) : Bool\n    required\n  end\nend\n"
    method_keyword_separator_assert_complete(source, "horizontal-gap", "check", ["value", "required"], 1)
  end

  it "admits a marker before the first typed named parameter" do
    source = "class KeywordProbe\n  def check(*, required : Bool) : Bool\n    required\n  end\nend\n"
    method_keyword_separator_assert_complete(source, "named-only", "check", ["required"], 0)
  end

  it "composes with the existing multiline typed instance-variable header route" do
    source = "class KeywordProbe\n  def initialize(*,\n    @value : Int32\n  )\n  end\nend\n"
    method_keyword_separator_assert_complete(source, "typed-ivar", "initialize", ["value"], 0)
  end

  it "preserves the existing receiver-free visibility wrapper route" do
    source = "class KeywordProbe\n  private def check(value : Int32, *, required : Bool) : Bool\n    required\n  end\nend\n"
    method_keyword_separator_assert_complete(source, "private", "check", ["value", "required"], 1)
  end

  it "relaxes required-after-default ordering only in the marked suffix" do
    source = "class KeywordProbe\n  def check(before : Int32 = 1, *, optional : Int32 = 2, required : Int32) : Int32\n    required\n  end\nend\n"
    method_keyword_separator_assert_complete(source, "suffix-default-order", "check", ["before", "optional", "required"], 1)
  end

  it "admits untyped parameters on either side of the marker" do
    method_keyword_separator_assert_complete(
      "class KeywordProbe\n  def check(value, *, required : Int32)\n  end\nend\n",
      "untyped-prefix", "check", ["value", "required"], 1
    )
    method_keyword_separator_assert_complete(
      "class KeywordProbe\n  def check(value : Int32, *, required)\n  end\nend\n",
      "untyped-suffix", "check", ["value", "required"], 1
    )
  end

  it "admits receiver-qualified methods and rejects duplicate markers and a trailing marker" do
    method_keyword_separator_assert_complete(
      "class KeywordProbe\n  def self.check(value : Int32, *, required : Int32) : Int32\n    required\n  end\nend\n",
      "receiver", "check", ["value", "required"], 1
    )
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def check(first : Int32, *, second : Int32, *, third : Int32)\n  end\nend\n",
      "duplicate"
    )
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def check(*)\n  end\nend\n",
      "trailing"
    )
  end

  it "requires the marker comma to remain on the same uncommented line" do
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def check(value : Int32, *\n    , required : Int32)\n  end\nend\n",
      "newline-before-comma"
    )
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def check(value : Int32, * # separated\n    , required : Int32)\n  end\nend\n",
      "comment-before-comma"
    )
  end

  it "keeps the ordinary required-after-default rejection without a marker" do
    source = "class KeywordProbe\n  def check(optional : Int32 = 1, required : Int32)\n  end\nend\n"
    result = method_keyword_separator_parse(source, "unmarked-default-order")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps a typed named splat distinct in the JSON-shaped signature" do
    source = "module JSON\n  struct Any\n    def dig?(index_or_key : Int | String, *subkeys : Int | String) : Any?\n      nil\n    end\n  end\nend\n"
    result = method_keyword_separator_parse(source, "json-named-splat")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "dig?" }.not_nil!
    signature = method.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_signature?).not_nil!
    parameters = signature.children.map { |ref| tree.resolve(ref) }
    splat = parameters.find { |node| node.kind.to_s == "MethodSplatParameter" }.not_nil!
    splat.children.size.should eq(1)
    inner = tree.resolve(splat.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    inner.name.should eq("subkeys")
    inner.children.size.should eq(1)
    splat.span.start_byte.should eq(inner.span.start_byte - 1)
    String.new(result.revision.bytes[splat.span.start_byte.to_i...splat.span.end_byte.to_i]).should eq("*subkeys : Int | String")
  end

  it "admits typed nominal and untyped root named splats as separate signature children" do
    typed_source = "class NamedSplatProbe\n  def collect(first : Int32, *rest : String) : String\n    rest\n  end\nend\n"
    typed_result = method_keyword_separator_parse(typed_source, "typed-named-splat")
    typed_result.status.should eq(AdamasV2::ParseStatus::Complete), typed_result.issue.try(&.message)
    typed_tree = typed_result.tree.not_nil!
    typed_signature = typed_tree.nodes.find(&.kind.method_signature?).not_nil!
    typed_children = typed_signature.children.map { |ref| typed_tree.resolve(ref) }
    typed_children.map(&.kind.to_s).should eq(["MethodParameter", "MethodSplatParameter", "Path"])
    typed_children[1].name.should be_nil
    typed_tree.resolve(typed_children[1].children.first).name.should eq("rest")

    root_source = "def collect(*rest)\n  rest\nend\n"
    root_result = method_keyword_separator_parse(root_source, "untyped-root-named-splat")
    root_result.status.should eq(AdamasV2::ParseStatus::Complete), root_result.issue.try(&.message)
    root_tree = root_result.tree.not_nil!
    root_method = root_tree.nodes.find(&.kind.method_def?).not_nil!
    root_signature = root_method.children.map { |ref| root_tree.resolve(ref) }.find(&.kind.method_signature?).not_nil!
    root_splat = root_signature.children.map { |ref| root_tree.resolve(ref) }.find { |node| node.kind.to_s == "MethodSplatParameter" }.not_nil!
    root_inner = root_tree.resolve(root_splat.children.first)
    root_inner.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    root_inner.name.should eq("rest")
    root_inner.children.should be_empty
  end

  it "resets required-after-default ordering after a named splat" do
    source = "def collect(*rest : Int32, optional : Int32 = 1, required : Int32) : Int32\n  required\nend\n"
    result = method_keyword_separator_parse(source, "named-splat-default-suffix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    signature = result.tree.not_nil!.nodes.find(&.kind.method_signature?).not_nil!
    signature.children.map { |ref| result.tree.not_nil!.resolve(ref) }.map(&.kind.to_s)
      .should eq(["MethodSplatParameter", "MethodParameter", "MethodParameter", "Path"])
  end

  it "refuses named splat trees atomically in the frozen V4 and V5 wire profiles" do
    source = "def collect(*rest : Int32) : Int32\n  1\nend\n"
    result = method_keyword_separator_parse(source, "named-splat-frozen-wire")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    {
      {"v4", method_splat_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)},
      {"v5", method_splat_projection_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }.each do |(version, identity)|
      serialized = method_splat_projection_serialize(source, result, identity)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Rejected"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      document["projection"].as_h["status"].as_s.should eq("Rejected"), version
      document["projection"].as_h["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), version
      document["tree"].should eq(JSON::Any.new(nil)), version
    end
  end
end
