require "../spec_helper"

private def expression_end_parse(source : String, profile = AdamasV2::SourceLanguageProfile::Crystal) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("expression-end-spec", "mem://expression-end", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def expression_end_check(status : AdamasV2::ParseStatus, message : String?, sources : Array(String)) : Nil
  sources.each do |source|
    result = expression_end_parse(source)
    result.status.should eq(status), "#{source.inspect}: #{result.issue.try(&.message)}"
    result.tree.nil?.should eq(!status.complete?), source
    result.issue.try(&.message).should eq(message), source
  end
end

private def expression_end_operator_calls(source : String, name : String) : Int32
  expression_end_parse(source).tree.not_nil!.nodes.count { |node| node.kind.call? && node.name == name }
end

# Every row was compared with the parser of the pinned Crystal compiler.
# Rejected: Crystal refuses the source too. Unsupported: Crystal reads it,
# except for the sources marked otherwise.
describe "where an expression ends" do
  it "reads a sign after a value as an operator and a sign before a number as its own" do
    subtractions = [
      "type = 1\ntype -1\n", "a.nil? -1\n", "a[0] -1\n", "a[0]? -1\n",
      "/a/ -1\n", "@a -1\n", "(a) -1\n", "'a' -1\n", "\"a\" -1\n", "[:a -1]\n", "[:a= -1]\n", "1 -1\n",
    ]
    numbers = ["f -1\n", "a? -1\n", "b! -1\n", "x.a -1\n", "x.end -1\n", "x.class -1\n", "super -1\n", "return -1\n", "!-1\n", "a ? -1 : 2\n", "a ?-1 : 2\n", "[-1]\n"]
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, subtractions + numbers)
    subtractions.each { |source| expression_end_operator_calls(source, "-").should eq(1), source }
    numbers.each { |source| expression_end_operator_calls(source, "-").should eq(0), source }
  end

  it "closes a control body on its own line without a separator" do
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, [
      "if a; 1 end\n",
      "if a; 1 else 2 end\n",
      "if a; 1 elsif b; 2 end\n",
      "unless a; 1 end\n",
      "while a; 1 end\n",
      "until a; 1 end\n",
      "if a; b.nil? end\n",
      "x = if a; 1 else 2 end\n",
      "def f\n  if a; 1 end\nend\n",
    ])
  end

  it "reads a suffix condition after a value that ends with a type" do
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, [
      "y.is_a? A* if z\n",
      "y.is_a? A*if z\n",
      "y.is_a? A?if z\n",
      "x = [] of A* if z\n",
      "x = [] of A*if z\n",
      "x = [1] of A* unless z\n",
      "x = {} of A => B* if z\n",
      "x = {1 => 2} of A => B* if z\n",
      "x = {1 => 2} of A => B*if z\n",
      "x = 1 if y.is_a?(A)\n",
      "f(1)if z\n",
      "a ? [] of A* : 2\n",
    ])
    # Crystal reads the word as a suffix of the number and refuses it.
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "source suffix is outside the parser slice", ["1if z\n", "1.5if z\n"])
  end

  it "ends the arguments of a command at the arrow of its hash" do
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, [
      "{g a: 1 => 1}\n",
      "{g 1, a: b => 1, 2 => 3}\n",
      "{g a: {} of A => B => 1}\n",
      "{g a: {1 => 2} => 1}\n",
      "{1 => g a: 1}\n",
    ])
  end

  it "reads an equals sign that touches a symbol as a part of its name" do
    ["{:b=>1}\n", "f(:b=>1)\n", "{g a: :b=>1}\n", "\"\#{:b=>1}\"\n", "a ? :b=>1 : 2\n"].each do |source|
      expression_end_check(AdamasV2::ParseStatus::Complete, nil, [source])
      expression_end_operator_calls(source, ">").should eq(1), source
    end
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, ["{:b => 1}\n", "{:b?=>1}\n", "{b=>1}\n", "[:b=, 1]\n", "[:b == 1]\n"])
  end

  it "refuses a nilable type as an expression without calling it wrong" do
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "a nilable type as an expression is outside the parser slice", [
      "A?\n", "A(B)?\n", "a | A?\n", "a == A?\n", "f A?\n", "x = A::B?\n",
    ])
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, ["A ? 1 : 2\n", "a | A ? 1 : 2\n"])
  end

  it "refuses a value named '_' as a wrong source only in Adamas" do
    sources = ["_\n", "a = _\n", "f(_)\n", "_ + 1\n", "a { |_| _ }\n"]
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "'_' as a value is outside the parser slice", sources)
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "compound assignment to '_' is outside the parser slice", ["_ += 1\n", "_ ||= 1\n"])
    expression_end_check(AdamasV2::ParseStatus::Rejected, "expected a method name after '.'", ["a._\n", "a._?\n", "a._!\n"])
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, ["_ = 1\n", "a { |_| 1 }\n", "a._b?\n"])

    adamas = expression_end_parse("def f(a : Int32) : Int32\n  _\nend\n", AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    adamas.status.should eq(AdamasV2::ParseStatus::Rejected)
    adamas.issue.not_nil!.message.should eq("discard target is not readable as an expression")
  end

  it "admits only '.class' after a type without parentheses" do
    expression_end_check(AdamasV2::ParseStatus::Rejected, "only '.class' may follow an unparenthesized is_a? type", ["y.is_a? A.b\n", "y.is_a? A .b\n"])
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "metaclass types are outside the parser slice", ["y.is_a? A.class\n", "y.as(A.class)\n"])
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "casts without a parenthesized type are outside the parser slice", ["y.as A\n"])
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "a cast to '_' is outside the parser slice", ["y.as(_)\n"])
  end

  it "names a proc literal parameter like a local variable" do
    expression_end_check(AdamasV2::ParseStatus::Complete, nil, ["->(type : A) { type }\n", "->(of : A, out : B) { of }\n"])
    expression_end_check(AdamasV2::ParseStatus::Unsupported, "Proc parameter form is outside the typed Path parameter slice", ["->(end : A) { 1 }\n"])
  end
end
