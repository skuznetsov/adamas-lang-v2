require "../spec_helper"

private def accessor_parse(source : String) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("accessor", "mem://accessor.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice)).parse
end

private def accessor_tree(source : String) : AdamasV2::SyntaxTree
  result = accessor_parse(source)
  {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
  result.tree.not_nil!
end

private def accessor_status(sources : Array(String), status : AdamasV2::ParseStatus) : Nil
  sources.each do |source|
    {source, accessor_parse(source).status}.should eq({source, status})
  end
end

private def accessor_shape(source : String)
  accessor_tree(source).nodes.map do |node|
    {node.kind, node.name, node.call_form, node.span.start_byte, node.span.end_byte, node.children.size}
  end
end

# The accessor call of a class with one member, and its argument kinds.
private def accessor_arguments(member : String, name : String = "getter")
  tree = accessor_tree("class Cell\n  #{member}\nend\n")
  call = tree.nodes.find { |node| node.kind.call? && node.name == name }.not_nil!
  {call.call_form.to_s, call.children.map { |child| tree.resolve(child).kind.to_s }}
end

describe "Accessor commands" do
  it "reads a getter with a default value as an ordinary command" do
    {
      "getter x = 1"                            => ["Assign"],
      "getter x = [] of Int32"                  => ["Assign"],
      "getter x = {1, 2}"                       => ["Assign"],
      "getter x = Hash(Int32, Int32).new"       => ["Assign"],
      "getter x = begin\n    1\n  end"          => ["Assign"],
      "getter x = foo { 1 }"                    => ["Assign"],
      "getter x : Int32 = 1"                    => ["TypedLocalDeclaration"],
      "getter x : Int32? = nil"                 => ["TypedLocalDeclaration"],
      "getter x : Array(Int32) = [1]"           => ["TypedLocalDeclaration"],
      "getter x : {Int32, Int32} = {1, 2}"      => ["TypedLocalDeclaration"],
      "getter x : Int32 |\n    String = 1"      => ["TypedLocalDeclaration"],
      "getter x, y = 1, z : Int32"              => ["Call", "Assign", "TypedLocalDeclaration"],
      "getter x : Int32, y : Array(Int32)?"     => ["TypedLocalDeclaration", "TypedLocalDeclaration"],
      "getter x : Int32 = 1, y : Int32 = 2"     => ["TypedLocalDeclaration", "TypedLocalDeclaration"],
      "private getter x = 1"                    => ["Assign"],
      "protected getter x : Int32 = 1"          => ["TypedLocalDeclaration"],
      "private getter x : Int32, y : Int32 = 2" => ["TypedLocalDeclaration", "TypedLocalDeclaration"],
      "getter x: 1"                             => ["NamedArgument"],
      "getter x: Int32"                         => ["NamedArgument"],
      "getter x: 1, y: 2"                       => ["NamedArgument", "NamedArgument"],
    }.each do |member, kinds|
      {member, accessor_arguments(member)}.should eq({member, {"ImplicitArguments", kinds}})
    end
  end

  it "keeps the shape of one typed getter" do
    [
      "getter x : Int32", "getter x :Int32", "getter x : Int32 # note", "getter x : Int32; getter y = 1",
      "getter x : Hash(Int32,\n    Int32)", "getter x : Int32 |\n    String", "getter x : {Int32, Int32}",
      "getter x : ::Foo::Bar(Int32, String)?", "private getter x : Int32",
    ].each do |member|
      {member, accessor_arguments(member)}.should eq({member, {"ImplicitArguments", ["TypeDeclaration"]}})
    end
  end

  it "tells a label from a declared property" do
    accessor_arguments("property x : Int32", "property")[0].should eq("NominalProperty")
    accessor_arguments("property x: 1", "property").should eq({"ImplicitArguments", ["NamedArgument"]})
    accessor_arguments("property x: Int32", "property").should eq({"ImplicitArguments", ["NamedArgument"]})
  end

  it "reads a name spelled like a contextual keyword as any other name" do
    [
      "class C\n  getter type : T\nend", "class C\n  getter type = 1\nend", "class C\n  getter type : T = 1\nend",
      "class C\n  getter type : T, x : T\nend", "class C\n  getter x : T, type : T\nend", "class C\n  getter type: 1\nend",
      "class C\n  private getter type : T\nend", "class C\n  protected getter type = 1\nend",
      "class C\n  property type : T\nend", "class C\n  property type = 1\nend", "class C\n  property type : T = 1, x : T\nend",
      "class C\n  property type: 1\nend", "class C\n  setter type : T\n  property? type : T = true\nend",
      "foo type", "foo type, 1", "foo 1, type", "foo type: 1", "foo type = 1", "foo type : T", "foo type.bar", "foo type[1]",
      "foo type &.bar", "foo type if type", "foo type do\nend", "x.foo type", "x.foo type : T", "raise type unless type",
      "x = 1 ? foo type : 2", "{% foo type %}", "\"\#{foo type}\"",
    ].each do |source|
      renamed = accessor_shape(source).map { |node| {node[0], node[1].try(&.sub("type", "kind")), *node[2..]} }
      {source, renamed}.should eq({source, accessor_shape(source.gsub("type", "kind"))})
    end
    ["for", "of", "uninitialized", "union", "verbatim"].each do |name|
      accessor_arguments("getter #{name} : Int32").should eq({"ImplicitArguments", ["TypeDeclaration"]})
      accessor_tree("foo #{name}, 1")
    end
  end

  it "says what it does not read yet" do
    accessor_status([
      "class C\n  getter x { 1 }\nend", "class C\n  getter x : Int32 { 1 }\nend", "class C\n  getter x : Int32 -> Int32\nend",
      "class C\n  getter next : Int32\nend", "class C\n  getter @x : Int32\nend", "class C\n  getter x = 1 if true\nend",
      "foo !type",
    ], AdamasV2::ParseStatus::Unsupported)
  end

  it "never accepts a wrong accessor" do
    [
      "class C\n  getter x =\nend", "class C\n  getter x : Int32 =\nend", "class C\n  getter x : Int32,\nend",
      "class C\n  getter x = 1,\nend", "class C\n  getter x : 1\nend", "class C\n  getter x : Int32 = 1 2\nend",
      "class C\n  getter type :\nend", "class C\n  getter type = \nend",
    ].each { |source| {source, accessor_parse(source).tree}.should eq({source, nil}) }
  end
end

describe "Operator names after a dot" do
  it "reads an operator call with and without parentheses" do
    %w(+ - * // & | ^ << >> < <= > >= == != === &+ &- &*).each do |operator|
      {"x.#{operator}(y)" => "ReceiverParenthesized", "x.#{operator} y" => "ReceiverCommandArguments",
       "x.#{operator}" => "Receiver"}.each do |source, form|
        tree = accessor_tree(source)
        call = tree.resolve(tree.root)
        {source, call.name, call.call_form.to_s}.should eq({source, operator, form})
      end
    end
  end

  it "gives a command call its whole argument" do
    tree = accessor_tree("x.- y - 2")
    call = tree.resolve(tree.root)
    call.call_form.to_s.should eq("ReceiverCommandArguments")
    argument = tree.resolve(call.children.last)
    {argument.name, argument.call_form.to_s}.should eq({"-", "Operator"})

    tree = accessor_tree("x.-(y) - 2")
    tree.resolve(tree.root).call_form.to_s.should eq("Operator")
  end

  it "continues after the call" do
    ["x.+(1).bar", "x.+(1)[0]", "x.bar.+(1)", "a = x.+(1)", "x.<(1) ? 1 : 2", "1 if x.==(y)", "x.+(1) + 2", "foo x.+(1), 2",
     "a.map(&.+(1))", "x\n  .+(1)", "x.+(1, 2)", "x.+()", "x.//(2)"].each { |source| accessor_tree(source) }
  end

  it "says what it does not read yet" do
    accessor_status([
      "x.+(a: 1)", "x.+ a: 1", "x.\n  foo", "x. # note\n  foo(1)", "x.\n  + 1", "x.[](1)",
    ], AdamasV2::ParseStatus::Unsupported)
  end

  it "rejects a wrong operator call" do
    accessor_status(["x.+ = 1", "x.+ += 1", "x.&+ = 1", "x.+(1", "x.\n", "x.\n)"], AdamasV2::ParseStatus::Rejected)
  end
end
