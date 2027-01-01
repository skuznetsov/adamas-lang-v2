require "../spec_helper"

private def command_form_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("command-argument-forms-spec", "mem://command-argument-forms", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def command_form_tree(source : String) : AdamasV2::SyntaxTree
  result = command_form_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
  result.tree.not_nil!
end

# The argument nodes of the only command call named `name`.
private def command_form_arguments(source : String, name = "g") : Array(AdamasV2::SyntaxNode)
  tree = command_form_tree(source)
  calls = tree.nodes.select do |node|
    node.kind.call? && node.name == name &&
      node.call_form.in?(AdamasV2::CallForm::ImplicitArguments, AdamasV2::CallForm::ReceiverCommandArguments)
  end
  calls.size.should eq(1), source
  call = calls.first
  children = call.call_form == AdamasV2::CallForm::ReceiverCommandArguments ? call.children[1..] : call.children
  children.map { |ref| tree.resolve(ref) }
end

private def command_form_refuse(status : AdamasV2::ParseStatus, message : String, sources : Array(String)) : Nil
  sources.each do |source|
    result = command_form_parse(source)
    {source, result.status, result.issue.try(&.message)}.should eq({source, status, message})
    result.tree.should be_nil
  end
end

# Every row was compared with the parser of the pinned Crystal compiler.
# Rejected: Crystal refuses the source too. Unsupported: Crystal reads it,
# except for the sources marked otherwise.
describe "the arguments of a command call" do
  it "starts with every value that the parser reads" do
    {
      "nil"             => "NilLiteral",
      "true"            => "BoolLiteral",
      "self"            => "Var",
      "'a'"             => "CharLiteral",
      "@@a"             => "ClassVariable",
      "!a"              => "Not",
      "~a"              => "Call",
      "[1, 2]"          => "NonemptyArrayLiteral",
      "[] of A"         => "ArrayLiteral",
      "::A"             => "Path",
      "::A.b"           => "Call",
      "->{ 1 }"         => "ProcLiteral",
      "->(x : A) { x }" => "ProcLiteral",
      "-> do\n1\nend"   => "ProcLiteral",
      "typeof(1)"       => "TypeOf",
      "super"           => "Call",
      "yield"           => "Yield",
    }.each do |argument, kind|
      ["g #{argument}", "a.g #{argument}"].each do |command|
        arguments = command_form_arguments("def q\n  #{command}\nend\n")
        {command, arguments.map(&.kind.to_s)}.should eq({command, [kind]})

        arguments = command_form_arguments("def q\n  #{command}, 2, k: 3 if z\nend\n")
        {command, arguments.map(&.kind.to_s)}.should eq({command, [kind, "NumberLiteral", "NamedArgument"]})
      end
    end
  end

  it "does not take an operator for the start of an argument" do
    ["a[1]\n", "a != b\n", "a - 1\n", "a !~ b\n", "a = 1\na [1]\n"].each do |source|
      tree = command_form_parse(source).tree
      tree.try(&.nodes.any?(&.call_form.==(AdamasV2::CallForm::ImplicitArguments))).should_not be_true, source
    end
  end

  it "gives a Proc literal its own body and the block to the call" do
    command_form_arguments("def q\n  g ->(x : A) { x }, b: 2 do\n    3\n  end\nend\n").map(&.kind.to_s).should eq(["ProcLiteral", "NamedArgument"])
    command_form_arguments("def q\n  g -> do\n    1\n  end, b: 2\nend\n").map(&.kind.to_s).should eq(["ProcLiteral", "NamedArgument"])
    command_form_arguments("def q\n  f(g ->(x : A) { x }, b: 2)\nend\n").map(&.kind.to_s).should eq(["ProcLiteral", "NamedArgument"])
    command_form_arguments("def q\n  g 1, ->{ x }.w(2, k: 3)\nend\n").map(&.name).should eq([nil, "w"])
  end

  it "reads an arrow after a name of a macro expression as an error" do
    # In a macro expression Crystal takes every name for a variable.
    command_form_refuse(AdamasV2::ParseStatus::Rejected, "macro expression must contain exactly one expression before its closing marker", [
      "{{ g ->{ 1 } }}\n", "{{ g ->(x : A) { x } }}\n",
    ])
    ["{{ a.g ->{ 1 } }}\n", "{{ g(->{ 1 }) }}\n"].each { |source| command_form_tree(source).nodes.count(&.kind.proc_literal?).should eq(1) }
    command_form_tree("{{ [g -1] }}\n").nodes.count { |node| node.kind.call? && node.name == "-" }.should eq(1)
  end

  it "gives a label to the command that it follows" do
    command_form_arguments("{% g 1, k: 1 %}\n").map(&.kind.to_s).should eq(["NumberLiteral", "NamedArgument"])
    command_form_arguments("{% x = a.g k: 1 %}\n").map(&.kind.to_s).should eq(["NamedArgument"])
    command_form_arguments("@[B(g k: 1)]\ndef q\nend\n").map(&.kind.to_s).should eq(["NamedArgument"])
    # Crystal reads `j:` as the next argument of `g`, not of the annotation.
    command_form_arguments("@[B(1, k: g 1, j: 2)]\ndef q\nend\n").map(&.kind.to_s).should eq(["NumberLiteral", "NamedArgument"])
    command_form_tree("@[B(a ? b : c, k: a ? b : c, j: 2)]\ndef q\nend\n").nodes.count(&.kind.named_argument?).should eq(2)
  end

  it "gives a label to the annotation after a value that is no command" do
    # An annotation may leave out the commas between its values.
    ["1", "A", ":a", "a[0]?", "a ? 1 : :b", "[] of A", "g 1", "g [] of A", "f(j: 1)"].each do |value|
      tree = command_form_tree("@[B(#{value} k: 2)]\ndef q\nend\n")
      meta = tree.nodes.find!(&.kind.annotation?)
      {value, tree.resolve(meta.children.last).name, meta.children.size}.should eq({value, "k", 3})
    end
    command_form_refuse(AdamasV2::ParseStatus::Rejected, "expected ',' between named annotation arguments", [
      "@[B(k: 2 j: 3)]\ndef q\nend\n", "@[B(k: 2 1)]\ndef q\nend\n",
    ])
  end

  it "goes on with the last argument on a line that starts with a dot" do
    command_form_arguments("def q\n  g 1, k: z\n    .w\n    .v(2)\nend\n").map(&.kind.to_s).should eq(["NumberLiteral", "NamedArgument"])
    command_form_arguments("def q\n  x = g k: z # c\n    # d\n    .w { 1 }\nend\n").map(&.kind.to_s).should eq(["NamedArgument"])
    # Two dots start a range without a beginning.
    command_form_tree("def q\n  g 1, k: z\n  ..2\nend\n").nodes.count(&.kind.range_literal?).should eq(1)
  end

  it "reads super in a type body" do
    ["g super", "g(super)", "@x = super", "@x = super(1)", "B = super"].each do |statement|
      command_form_tree("class A\n  #{statement}\nend\n").nodes.count { |node| node.kind.call? && node.name == "super" }.should eq(1)
    end
  end

  it "says what it does not read yet" do
    sources = ["g sizeof(A)\n", "g is_a?(A)\n", "g %w(a b)\n", "g case a\nwhen 1\n  2\nend\n", "g ->{ 1 } { 3 }\n"]
    sources.each { |source| {source, command_form_parse(source).status}.should eq({source, AdamasV2::ParseStatus::Unsupported}) }
  end
end

describe "the body of a case arm" do
  it "goes on after a first statement on the line of then or else" do
    source = <<-'CRYSTAL'
      case a
      when 1 then b
        c
      when 2 then d
      else f
        g
        h
      end
      CRYSTAL
    tree = command_form_tree(source)
    tree.nodes.select(&.kind.when_body?).map(&.children.size).should eq([2, 1])
    tree.nodes.find!(&.kind.else_arm?).children.size.should eq(3)
  end

  it "takes no suffix condition after its subject" do
    command_form_refuse(AdamasV2::ParseStatus::Rejected, "a case subject takes no suffix condition", [
      "def q\n  case a if z\n  when 1\n    2\n  end\nend\n", "def q\n  case a unless z\n  when 1\n    2\n  end\nend\n",
      "def q\n  case x = a if z\n  when 1\n    2\n  end\nend\n",
    ])
    [
      "case (a if z)\nwhen 1\n  2\nend\n", "case x = (a if z)\nwhen 1\n  2\nend\n",
      "case if a\n  b\nend\nwhen 1\n  2\nend\n",
    ].each { |source| command_form_tree(source) }
  end
end
