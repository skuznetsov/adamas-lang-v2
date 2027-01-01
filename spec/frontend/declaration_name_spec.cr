require "../spec_helper"

private def declaration_name_parse(source : String, profile = AdamasV2::SourceLanguageProfile::Crystal) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("declaration-name", "mem://declaration-name.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice), language_profile: profile).parse
end

private DECLARATION_NAME_PROFILES = {
  AdamasV2::SourceLanguageProfile::Crystal,
  AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
}

describe "Names in declarations" do
  it "accepts contextual keywords as internal parameter names behind a splat or an external name" do
    {"of", "type", "then", "do", "annotation", "union", "when"}.each do |name|
      {"*#{name} : Int32", "to #{name} : Int32", "first, to #{name} : Int32",
       "first, *#{name} : Int32", "to #{name} : Int32 = 1"}.each do |parameters|
        DECLARATION_NAME_PROFILES.each do |profile|
          result = declaration_name_parse("class Sample\n  def add(#{parameters})\n    1\n  end\nend\n", profile)
          {parameters, result.status, result.issue.try(&.message)}.should eq(
            {parameters, AdamasV2::ParseStatus::Complete, nil}
          )
        end
      end
    end
  end

  it "keeps a suffix on an external parameter name" do
    result = declaration_name_parse("class Sample\n  def add(ready? flag : Int32)\n    flag\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    parameter = result.tree.not_nil!.nodes.find!(&.kind.method_parameter?)
    parameter.name.should eq("flag")
    parameter.external_parameter_name.not_nil!.name.should eq("ready?")
  end

  it "accepts an uppercase first letter in instance variable names" do
    {
      "class Sample\n  @Name : Int32\nend\n",
      "class Sample\n  @Name = 1\nend\n",
      "class Sample\n  def name\n    @Name\n  end\nend\n",
      "class Sample\n  def name=(value : Int32)\n    @Name = value\n  end\nend\n",
      "class Sample\n  def initialize(@Name : Int32)\n  end\nend\n",
    }.each do |source|
      DECLARATION_NAME_PROFILES.each do |profile|
        result = declaration_name_parse(source, profile)
        {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
      end
    end
  end

  it "refuses suffixed names in C declarations without failing internally" do
    {
      "  fun NAME(value : Int32)"                 => "FFI function names",
      "  fun add = NAME(value : Int32)"           => "FFI external names",
      "  fun add(NAME : Int32)"                   => "FFI parameter names",
      "  struct Pair\n    NAME : Int32\n  end"    => "C field names",
      "  struct Pair\n    a, NAME : Int32\n  end" => "C field names",
      "  union Pair\n    NAME : Int32\n  end"     => "C field names",
    }.each do |member, owner|
      {"ready?", "ready!"}.each do |name|
        result = declaration_name_parse("lib Native\n#{member.sub("NAME", name)}\nend\n")
        {member, result.status, result.issue.try(&.message)}.should eq(
          {member, AdamasV2::ParseStatus::Unsupported, "#{owner} with a '?' or '!' suffix are outside the parser slice"}
        )
      end
    end

    declaration_name_parse("lib Native\n  fun add = \"ready?\"(value : Int32)\nend\n").status.should eq(AdamasV2::ParseStatus::Complete)
  end
end
