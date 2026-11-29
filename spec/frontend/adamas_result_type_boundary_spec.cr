require "../spec_helper"

private def parse_adamas_result_boundary(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-result-boundary", "mem://adamas-result-boundary", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "Adamas definition result type boundary" do
  it "rejects a separated word after a colon result at the authored token" do
    source = "def classify(value : Int32) : Int32 or Bool\n  value\nend\n"
    result = parse_adamas_result_boundary(source)
    result.status.rejected?.should be_true, result.issue.try(&.message)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    start = source.byte_index("or Bool").not_nil!.to_i64
    issue.range.start_byte.should eq(start)
    issue.range.end_byte.should eq(start + 2)
    issue.message.should eq("use '|' for a type union or a statement separator before an 'or' call")
  end

  it "uses the same boundary for a G2 result and nominal colon result" do
    [
      "def identity(value: type T) -> T\tor\r\n  Bool\n  value\nend\n",
      "class Box\n  def classify(value : Int32) : Int32 or Bool\n    value\n  end\nend\n",
    ].each do |source|
      result = parse_adamas_result_boundary(source)
      result.status.rejected?.should be_true, result.issue.try(&.message)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      start = source.byte_index("or").not_nil!.to_i64
      issue.range.start_byte.should eq(start)
      issue.range.end_byte.should eq(start + 2)
    end
  end

  it "keeps the Crystal same-line call and explicit Adamas body calls" do
    crystal_source = "def classify(value : Int32) : Int32 or Bool\n  value\nend\n"
    crystal = parse_adamas_result_boundary(crystal_source, AdamasV2::SourceLanguageProfile::Crystal)
    crystal.status.complete?.should be_true, crystal.issue.try(&.message)
    call = crystal.tree.not_nil!.nodes.find { |node| node.kind.call? && node.name == "or" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)

    {
      "\n  or Bool" => AdamasV2::CallForm::ImplicitArguments,
      "; or Bool"   => AdamasV2::CallForm::ImplicitArguments,
      " or(Bool)"   => AdamasV2::CallForm::ParenthesizedDirect,
    }.each do |body_start, form|
      source = "def classify(value : Int32) : Int32#{body_start}\n  value\nend\n"
      result = parse_adamas_result_boundary(source)
      result.status.complete?.should be_true, result.issue.try(&.message)
      call = result.tree.not_nil!.nodes.find { |node| node.kind.call? && node.name == "or" }.not_nil!
      call.call_form.should eq(form)
    end
  end

  it "admits the symbolic result union and word disjunction in the body" do
    source = "def classify(value : Int32) : Int32 | Bool\n  true or false\n  value\nend\n"
    result = parse_adamas_result_boundary(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    nodes = result.tree.not_nil!.nodes
    nodes.count(&.kind.union_type?).should eq(1)
    nodes.count(&.kind.or?).should eq(1)
  end
end
