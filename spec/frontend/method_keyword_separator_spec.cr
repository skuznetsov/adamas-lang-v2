require "../spec_helper"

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

  it "rejects untyped parameters on either side of the marker" do
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def check(value, *, required : Int32)\n  end\nend\n",
      "untyped-prefix"
    )
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def check(value : Int32, *, required)\n  end\nend\n",
      "untyped-suffix"
    )
  end

  it "rejects receiver-qualified methods, duplicate markers, and a trailing marker" do
    method_keyword_separator_assert_unsupported(
      "class KeywordProbe\n  def self.check(value : Int32, *, required : Int32) : Int32\n    required\n  end\nend\n",
      "receiver"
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
end
