require "../spec_helper"

private def parameter_form_parse(source : String) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("parameter-form", "mem://parameter-form.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice)).parse
end

private def parameter_form_member(header : String, type = "class") : String
  "#{type} Cell\n#{"  A\n" if type == "enum"}  #{header}\n  end\nend\n"
end

# Name, kind and child kinds of every parameter, in source order.
private def parameter_forms(source : String)
  result = parameter_form_parse(source)
  {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
  tree = result.tree.not_nil!
  kinds = %w(MethodParameter InstanceVariableParameter MethodKeywordSeparator MethodBlockParameter)
  tree.nodes.select { |node| kinds.includes?(node.kind.to_s) }.sort_by(&.span.start_byte).map do |node|
    initials = node.kind.to_s.gsub(/[a-z]/, "")
    [initials, node.name, node.children.map { |child| tree.resolve(child).kind }.join(",")].compact.reject(&.empty?).join(" ")
  end
end

private def parameter_form_status(sources : Array(String), status : AdamasV2::ParseStatus) : Nil
  sources.each do |source|
    {source, parameter_form_parse(source).status}.should eq({source, status})
  end
end

describe "Method parameter forms" do
  it "reads instance variable parameters without a type" do
    {
      "def initialize(@a, @b)"                                    => ["IVP a", "IVP b"],
      "def initialize(@a : Int32, @b = 1)"                        => ["IVP a Path", "IVP b ParameterDefault"],
      "def initialize(@a, @b = {} of Int32 => Int32, c = 2)"      => ["IVP a", "IVP b ParameterDefault", "MP c ParameterDefault"],
      "def initialize(@a : Int32, *, @b = nil, @c = [] of Int32)" => ["IVP a Path", "MKS", "IVP b ParameterDefault", "IVP c ParameterDefault"],
      "protected def initialize(@a, @b)"                          => ["IVP a", "IVP b"],
      "def initialize(\n    @a,\n    @b = 1,\n    c = 2\n  )"     => ["IVP a", "IVP b ParameterDefault", "MP c ParameterDefault"],
      "def f(@a : T, @b) : T forall T"                            => ["IVP a Path", "IVP b"],
      "def []=(@a, @b)"                                           => ["IVP a", "IVP b"],
      "def a=(@a)"                                                => ["IVP a"],
      "def +(@a)"                                                 => ["IVP a"],
    }.each do |header, forms|
      {header, parameter_forms(parameter_form_member(header))}.should eq({header, forms})
    end
  end

  it "reads keyword-only parameters in every concrete method" do
    {
      "def self.f(a : Int32, *, b : Int32) : Nil"                => ["MP a Path", "MKS", "MP b Path"],
      "def self.f(*, b : Int32 = 1) : Nil"                       => ["MKS", "MP b Path,ParameterDefault"],
      "private def self.f(a : Int32, *, b : Int32) : Nil"        => ["MP a Path", "MKS", "MP b Path"],
      "def self.f(\n    a : Int32,\n    *,\n    b : Int32,\n  )" => ["MP a Path", "MKS", "MP b Path"],
      "def f(a, *, b)"                                           => ["MP a", "MKS", "MP b"],
      "def f(a = 1, *, b)"                                       => ["MP a ParameterDefault", "MKS", "MP b"],
      "def f(*, a, &)"                                           => ["MKS", "MP a", "MBP"],
      "def f(a : Int32, *, b : Int32, & : Int32 -> Nil) : Nil"   => ["MP a Path", "MKS", "MP b Path", "MBP ProcType"],
      "def f(a : Int32, *, b : Int32, &block : -> Int32) : Nil"  => ["MP a Path", "MKS", "MP b Path", "MBP block ProcType"],
    }.each do |header, forms|
      {header, parameter_forms(parameter_form_member(header))}.should eq({header, forms})
    end
    parameter_forms(parameter_form_member("def f(@a, *, b)", "enum")).should eq(["IVP a", "MKS", "MP b"])
  end

  it "reads untyped block parameters in every concrete method" do
    {
      "def f(&)"                             => ["MBP"],
      "def f(&block)"                        => ["MBP block"],
      "def f(a, b = 1, &block) : Nil"        => ["MP a", "MP b ParameterDefault", "MBP block"],
      "def f(@a, *, c, &block)"              => ["IVP a", "MKS", "MP c", "MBP block"],
      "def f(\n    a,\n    &block\n  )"      => ["MP a", "MBP block"],
      "def f(\n    a,\n    &\n  )"           => ["MP a", "MBP"],
      "def self.f(&)"                        => ["MBP"],
      "def self.f(a : Int32, &block)"        => ["MP a Path", "MBP block"],
      "def self.f(a : Int32, *, b = 1, &)"   => ["MP a Path", "MKS", "MP b ParameterDefault", "MBP"],
      "private def self.f(a, &block : -> _)" => ["MP a", "MBP block ProcType"],
      "def self.[](a, &block)"               => ["MP a", "MBP block"],
      "def +(a, &block)"                     => ["MP a", "MBP block"],
    }.each do |header, forms|
      {header, parameter_forms(parameter_form_member(header))}.should eq({header, forms})
    end
    ["def self.f(a : Int32, *, b : Int32) : Nil", "def self.f(a, &block)", "def f(a, &block)"].each do |header|
      parameter_forms(parameter_form_member(header, "enum")).size.should eq(header.includes?('*') ? 3 : 2)
    end
  end

  it "rejects a setter that takes more than its value" do
    parameter_form_status([
      "def a=(a, b)", "def a=(a, *, b)", "def self.a=(a, b : Int32)", "def a=(a, &)", "def a=(a, & : -> Nil)",
      "def a=(a : Int32, &block : -> Nil)",
    ].map { |header| parameter_form_member(header) }, AdamasV2::ParseStatus::Rejected)
    parameter_form_parse(parameter_form_member("def a=(a, & : -> Nil)")).issue.not_nil!.message
      .should eq("setter method 'a=' cannot have a block")
    parameter_form_parse(parameter_form_member("def a=(a, b)")).issue.not_nil!.message
      .should eq("setter method 'a=' cannot have more than one parameter")
  end

  it "reads a typed block behind an index method name" do
    ["def []=(a, b, & : -> Nil)", "def [](a, & : -> Nil)", "def []?(a, & : -> Nil)", "def self.[]=(a, & : -> Nil)"].each do |header|
      parameter_forms(parameter_form_member(header)).last.should eq("MBP ProcType")
    end
  end

  it "reads a multiple assignment in an enum method" do
    ["enum", "private enum"].each do |type|
      ["def f(a, b)", "def f(@a : Int32, b : Int32)"].each do |header|
        source = "#{type} Cell\n  A\n\n  #{header}\n    x, b = b, 1\n  end\nend\n"
        result = parameter_form_parse(source)
        {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
      end
    end
  end

  it "does not read wrong parameter lists" do
    [
      "def f(@a, a)", "def f(@a, @a)", "def f(@a : Int32, a)", "def f(@a = 1, b)", "def f(*, a, *, b)", "def f(*, a, *b)",
      "def f(*a, *, b)", "def f(*, a, &b, c)", "def f(*, a : Int32, &a : -> Nil)", "def f(a, *)",
      "def f(&block, a)", "def f(&block, &other)", "def f(&, a)", "def f(a, &a)", "def self.f(&block, a)", "def self.f(a, &a)", "def f(&block,)",
      "def f(& : Int32 ->,)", "def f(&block : Int32 -> Int32,)", "def self.f(a, &block : ->,\n  )",
    ].each do |header|
      result = parameter_form_parse(parameter_form_member(header))
      {header, result.status.complete?, result.tree}.should eq({header, false, nil})
    end
  end

  it "keeps other parameter forms refused without a tree" do
    parameter_form_status([
      parameter_form_member("def f(a, b @c)"), parameter_form_member("def self.f(@a)"), parameter_form_member("def f(@@a)"),
      parameter_form_member("def f(@a # first\n    )"), parameter_form_member("def f(*, a, **b)"), "def f(@a)\nend\n",
      "def f(a, *, b)\nend\n", parameter_form_member("def self.f(@a, &)", "enum"),
      parameter_form_member("def f(&block = nil)"), parameter_form_member("def f(& block)"), parameter_form_member("def f(&@block)"),
      parameter_form_member("def f(&\\\n  )"), parameter_form_member("def self.f(a, &block \\\n  )"),
      "class Cell\n  abstract def f(a : Int32, *, b : Int32)\nend\n",
    ], AdamasV2::ParseStatus::Unsupported)
  end
end
