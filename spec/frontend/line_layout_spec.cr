require "../spec_helper"

private def line_layout_parse(source : String, profile = AdamasV2::SourceLanguageProfile::Crystal) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("line-layout-spec", "mem://line-layout", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def line_layout_check(status : AdamasV2::ParseStatus, message : String?, sources : Array(String)) : Nil
  sources.each do |source|
    result = line_layout_parse(source)
    result.status.should eq(status), "#{source.inspect}: #{result.issue.try(&.message)}"
    result.tree.nil?.should eq(!status.complete?), source
    result.issue.try(&.message).should eq(message), source
  end
end

# Every row was compared with the parser of the pinned Crystal compiler.
# Rejected: Crystal refuses the source too. Unsupported: Crystal reads it.
describe "line breaks, continued lines and spacing around types" do
  it "reads a continued line between generic type arguments as a space" do
    line_layout_check(AdamasV2::ParseStatus::Complete, nil, [
      "x : A(B, \\\n  C)\n",
      "x : A(B \\\n, C)\n",
      "x : A(\\\r\nB)\n",
      "x : A(B\\\n)\n",
      "x : A(\nB,\n# c\nC,\n)\n",
    ])
  end

  it "keeps a comma on the line of the generic type argument before it" do
    line_layout_check(AdamasV2::ParseStatus::Rejected, "',' must stay on the line of the generic type argument before it", [
      "x : A(B\n, C)\n",
      "x : A(B # c\n, C)\n",
      "x : A(B, C\n,)\n",
      "x : A(k: B\n, l: C)\n",
      "x = A(B\n, C).new\n",
      "def f(a : A(B\n, C))\nend\n",
    ])
  end

  it "rejects a space before the next segment of a path" do
    line_layout_check(AdamasV2::ParseStatus::Rejected, "'::' must directly follow the path segment before it", [
      "A ::B\n",
      "A::B ::C\n",
      "x : A ::B\n",
      "f(A ::B)\n",
      "begin\nrescue A ::B\nend\n",
    ])
    line_layout_check(AdamasV2::ParseStatus::Complete, nil, ["A # c\n::B\n", "x : A\n::B\n"])
  end

  it "refuses a path that starts on the next line without calling it wrong" do
    line_layout_check(AdamasV2::ParseStatus::Unsupported, "a line break before a path is outside the parser slice", [
      "A::\nB\n",
      "class \nA\nend\n",
      "class A < # c\nB\nend\n",
    ])
  end

  it "refuses a condition on the next line without calling it wrong" do
    line_layout_check(AdamasV2::ParseStatus::Unsupported, "a line break between a keyword and its condition is outside the parser slice", [
      "if\nx\n  1\nend\n",
      "if x\n  1\nelsif # c\ny\n  2\nend\n",
      "unless \nx\n  1\nend\n",
      "while\nx\n  1\nend\n",
      "until\n\nx\n  1\nend\n",
      "y = 1 if\nx\n",
      "case\nx\nwhen 1\n  2\nend\n",
    ])
    line_layout_parse("while\nend\n").status.rejected?.should be_true
  end

  it "never calls a continued line wrong by itself" do
    {
      "x.\\\na\n"                                         => "a method name on the line after its dot is outside the parser slice",
      "def f(a \\\n: A)\nend\n"                           => "line continuations inside a parameter are outside the parser slice",
      "lib A\n  struct B\n    x,\\\n y : C\n  end\nend\n" => "line continuations inside a C aggregate field are outside the parser slice",
    }.each do |source, message|
      result = line_layout_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{source.inspect}: #{result.issue.try(&.message)}"
      result.issue.try(&.message).should eq(message), source
    end
  end

  it "requires a space between a colon and its type" do
    {
      "def f(a :A)\nend\n"                        => "a parameter type",
      "def f(*a :A)\nend\n"                       => "a parameter type",
      "->(a:A) { 1 }\n"                           => "a parameter type",
      "class A\n  @x :B\nend\n"                   => "an instance variable type",
      "enum A :B\n  C\nend\n"                     => "an enum base type",
      "lib A\n  fun a :B\nend\n"                  => "an FFI result type",
      "lib A\n  fun a(x :B)\nend\n"               => "an FFI parameter type",
      "lib A\n  struct B\n    x :C\n  end\nend\n" => "a C field type",
      "begin\nrescue a :A\nend\n"                 => "a rescue type",
      "def f :A\nend\n"                           => "return type",
    }.each do |source, subject|
      line_layout_check(AdamasV2::ParseStatus::Rejected, "a space is mandatory between ':' and #{subject}", [source])
      spaced = source.sub(/ ?:([A-Z])/) { " : #{$1}" }
      spaced.should_not eq(source)
      line_layout_check(AdamasV2::ParseStatus::Complete, nil, [spaced])
    end
    line_layout_check(AdamasV2::ParseStatus::Complete, nil, ["def f(a :(A))\nend\n"])
  end

  it "requires a space before the colon of a method parameter in Crystal sources only" do
    sources = ["def f(a: A)\nend\n", "def f(a : A, b: B = 1)\nend\n", "abstract def f(a: A)\n"]
    line_layout_check(AdamasV2::ParseStatus::Rejected, "a space is mandatory between a parameter name and ':'", sources)
    adamas = line_layout_parse("def f(a: Int32) : Int32\n  a\nend\n", AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    adamas.status.complete?.should be_true, adamas.issue.try(&.message)
  end

  it "requires a type on the line of an uninitialized assignment" do
    line_layout_check(AdamasV2::ParseStatus::Rejected, "expected a type after 'uninitialized'", [
      "x = uninitialized\n",
      "x = uninitialized\nA\n",
      "x = uninitialized # c\nA\n",
      "@x = uninitialized; 1\n",
      "x = uninitialized + 1\n",
      "x = uninitialized if y\n",
      "uninitialized = 1\nx = uninitialized\n",
    ])
    line_layout_check(AdamasV2::ParseStatus::Complete, nil, [
      "x = uninitialized A\n",
      "x = [uninitialized]\n",
      "a.b = uninitialized\n",
      "a[0] = uninitialized\n",
    ])
  end

  it "does not read a nilable type as the condition of a ternary expression" do
    line_layout_check(AdamasV2::ParseStatus::Unsupported, "a nilable type as an expression is outside the parser slice", [
      "A?\n", "x : A\n::B?\n", "f(A(B)?)\n",
    ])
    line_layout_check(AdamasV2::ParseStatus::Complete, nil, ["A ? 1 : 2\n"])
  end

  it "skips line breaks and comments around an interpolated value" do
    {"/%/\n", "\"%\"\n", "`%`\n"}.each do |quoted|
      line_layout_check(AdamasV2::ParseStatus::Complete, nil,
        ["\#{\na}", "\#{ # c\na}", "\#{ \n a}", "\#{a # }\n}", "\#{/b/}", "\#{ # c\n/b/}"].map { |value| quoted.sub("%") { value } })
    end
    line_layout_check(AdamasV2::ParseStatus::Rejected, "expected an expression inside regex interpolation", ["/\#{ # c\n}/\n"])
  end

  it "keeps the closing mark on the line of the 'end' of a macro loop" do
    line_layout_check(AdamasV2::ParseStatus::Rejected, "expected '%}' on the line of 'end'", [
      "{% for a in b %}1{% end\n%}\n",
      "{% for a in b %}1{% end # c\n%}\n",
    ])
  end
end
