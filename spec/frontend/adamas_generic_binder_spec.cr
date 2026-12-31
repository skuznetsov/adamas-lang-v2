require "../spec_helper"

private def parse_adamas_generic_header(header : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  source = "def #{header}\n  value\nend\n"
  {source, parse_adamas_generic_source(source, profile)}
end

private def parse_adamas_generic_source(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-generic-binder", "mem://adamas-generic-binder", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def adamas_generic_source(source : String, span : AdamasV2::SourceSpan | AdamasV2::RawByteRange) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

describe "Adamas scalar generic binder syntax" do
  it "owns each authored input restriction and the result in order" do
    source, parsed = parse_adamas_generic_header("select(value: type T, other: T, spare : type U) -> U")
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    definition = tree.resolve(tree.root)
    definition.kind.method_def?.should be_true
    signature = tree.resolve(definition.children.first)
    signature.kind.method_signature?.should be_true
    adamas_generic_source(source, signature.span).should eq("(value: type T, other: T, spare : type U) -> U")
    signature.children.map { |ref| adamas_generic_source(source, tree.resolve(ref).span) }.should eq([
      "value: type T", "other: T", "spare : type U", "U",
    ])
    variables = AdamasV2::CallableTypeFormals.refs(tree, signature).map { |ref| tree.resolve(ref) }
    variables.map(&.name).should eq(["T", "U"])
    variables.map(&.span.start_byte).should eq([source.index("type T").not_nil!.to_i64 + 5, source.index("type U").not_nil!.to_i64 + 5])
    expect_raises(ArgumentError, "explicit type binders require the experimental Adamas source profile") do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end

    nodes = tree.nodes
    binder = tree.resolve(signature.children.first)
    nodes[binder.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      binder.ref, binder.kind, binder.span, name: binder.name, value: nil, children: binder.children, name_span: binder.name_span
    )
    expect_raises(ArgumentError, "method parameters require an exact name") do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes, language_profile: tree.language_profile)
    end
  end

  it "keeps the binder form behind the Adamas profile and retains Crystal forall" do
    _, crystal = parse_adamas_generic_header("identity(value : type T) -> T", AdamasV2::SourceLanguageProfile::Crystal)
    crystal.status.complete?.should be_false
    crystal.tree.should be_nil
    AdamasV2::SourceLanguageProfile.values.each do |profile|
      _, parsed = parse_adamas_generic_header("identity(value : T) : T forall T", profile)
      parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    end
  end

  it "keeps a contextual type command and its named argument outside the signature" do
    source = <<-ADAMAS
      def identity(value: type T, other: T) -> T
        type T, named: 7
        value
      end
      ADAMAS
    parsed = parse_adamas_generic_source(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    command = tree.nodes.find { |node| node.kind.call? && node.name == "type" }.not_nil!
    named = tree.resolve(command.children.last)
    named.kind.named_argument?.should be_true
    tree.named_call_argument_member?(named.ref).should be_true
    adamas_generic_source(source, named.span).should eq("named: 7")
  end

  it "diagnoses invalid type variable declarations and references at the authored token" do
    {
      "pick(value: T, other: type T) -> T"      => {"T", "before its binder"},
      "pick(value: type T, other: type T) -> T" => {"T", "duplicate type binder"},
      "pick(value: type T, other: U) -> T"      => {"U", "type variable bound earlier with 'type X'"},
      "pick(value: type T) -> U"                => {"U", "type variable bound earlier with 'type X'"},
      "pick(value: type T) -> type U"           => {"type", "input restriction"},
      "pick(value: T) -> type U"                => {"type", "input restriction"},
      "pick(value: type T) -> T forall T"       => {"forall", "cannot mix"},
    }.each do |header, (token, message)|
      source, parsed = parse_adamas_generic_header(header)
      parsed.status.rejected?.should be_true, header
      parsed.tree.should be_nil
      issue = parsed.issue.not_nil!
      adamas_generic_source(source, issue.range).should eq(token), header
      issue.message.includes?(message).should be_true, issue.message
    end
  end

  it "refuses a binder sharing a concrete name anywhere in the source unit" do
    method = "def pick(value: type Item) -> Item\n  value\nend\n"
    [
      {"class Item\nend\n" + method, "Item"},
      {method + "alias Item = Int32\n", "Item"},
      {method.gsub("Item", "Int32"), "Int32"},
    ].each do |(source, name)|
      parsed = parse_adamas_generic_source(source)
      parsed.status.rejected?.should be_true, parsed.issue.try(&.message)
      issue = parsed.issue.not_nil!
      issue.range.start_byte.should eq(source.index("type #{name}").not_nil!.to_i64 + 5)
      issue.message.includes?("shadows a concrete type").should be_true
    end
  end

  it "keeps unsupported parameter and declaration owners outside the binder corridor" do
    [
      "def pick(value: Int32) -> Int32\n  value\nend",
      "def pick(value: type T) : T\n  value\nend",
      "def pick(value: type T = 1) -> T\n  value\nend",
      "class Owner\n  def pick(value: type T) -> T\n    value\n  end\nend",
      "private def pick(value: type T) -> T\n  value\nend",
    ].each do |source|
      parsed = parse_adamas_generic_source(source)
      parsed.status.complete?.should be_false, source
      parsed.tree.should be_nil
    end
  end
end

describe "Adamas nested generic binder syntax" do
  it "preserves Array type application shape and the exact binder source" do
    source, parsed = parse_adamas_generic_header("pick(value: Array of Array(type Item), other: Array(Array(Item))) -> Item")
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    outer = signature.children[0...-1].map do |ref|
      tree.resolve(tree.resolve(ref).children.first)
    end
    outer.map(&.kind.generic_type?).should eq([true, true])
    outer.map { |node| adamas_generic_source(source, node.span) }.should eq([
      "Array of Array(type Item)", "Array(Array(Item))",
    ])
    outer.each do |type|
      tree.resolve(type.children.first).kind.path?.should be_true
      tree.resolve(type.children.last).kind.generic_type?.should be_true
    end
    formals = AdamasV2::CallableTypeFormals.refs(tree, signature)
    formals.size.should eq(1)
    binder_name = tree.resolve(formals.first)
    binder_name.name.should eq("Item")
    binder_name.span.start_byte.should eq(source.index("type Item").not_nil!.to_i64 + 5)
    adamas_generic_source(source, binder_name.span).should eq("Item")

    expect_raises(ArgumentError, "experimental Adamas source profile") do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end
    nodes = tree.nodes
    inner = tree.resolve(outer.first.children.last)
    binder = tree.resolve(inner.children.last)
    adamas_generic_source(source, binder.span).should eq("type Item")
    nodes[binder.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      binder.ref, binder.kind, binder.span, name: nil, value: nil, children: binder.children
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes, language_profile: tree.language_profile)
    end
  end

  it "owns a callback result binder inside its input parameter" do
    source, parsed = parse_adamas_generic_header("transform(items: Array of type Item, fn: Item -> type Result, value: Result) -> Result")
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    items, callback, value, result = signature.children.map { |ref| tree.resolve(ref) }
    items.name.should eq("items")
    callback_type = tree.resolve(callback.children.first)
    callback_type.kind.proc_type?.should be_true
    adamas_generic_source(source, callback_type.span).should eq("Item -> type Result")
    adamas_generic_source(source, callback_type.header_span.not_nil!).should eq("->")
    adamas_generic_source(source, result.span).should eq("Result")
    value.name.should eq("value")
    refs = AdamasV2::CallableTypeFormals.refs(tree, signature)
    names = refs.map { |ref| tree.resolve(ref) }
    names.map(&.name).should eq(["Item", "Result"])
    names.map(&.span.start_byte).should eq(["type Item", "type Result"].map { |text| source.index(text).not_nil!.to_i64 + 5 })
  end

  it "keeps contextual of and type commands in the method body" do
    source = <<-ADAMAS
      def identity(items: Array of type Item, value: Item) -> Item
        of Item, named: 7
        type Item, named: 8
        value
      end
      ADAMAS
    parsed = parse_adamas_generic_source(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    args = tree.nodes.select(&.kind.named_argument?)
    args.map { |arg| adamas_generic_source(source, arg.span) }.should eq(["named: 7", "named: 8"])
    args.each { |arg| tree.named_call_argument_member?(arg.ref).should be_true }
  end

  it "binds a callback input before its output" do
    _, parsed = parse_adamas_generic_header("transform(fn: type Item -> type Result, value: Item) -> Result")
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    AdamasV2::CallableTypeFormals.refs(tree, signature).map { |ref| tree.resolve(ref).name }.should eq(["Item", "Result"])
  end

  it "requires each unbound type position to name a type variable bound by an input parameter" do
    expected_message = "type position UInt64 must name a type variable bound earlier with 'type X'"
    [
      {"h(f : UInt64 -> type R) -> R", "UInt64", expected_message},
      {"h(f : UInt64 -> UInt64, x : type T) -> T", "UInt64", expected_message},
    ].each do |header, token, message|
      source, parsed = parse_adamas_generic_header(header)
      parsed.status.rejected?.should be_true, header
      parsed.tree.should be_nil
      issue = parsed.issue.not_nil!
      issue.message.should eq(message), header
      adamas_generic_source(source, issue.range).should eq(token), header
    end

    source, parsed = parse_adamas_generic_header("h(x : type T) -> UInt64")
    parsed.status.rejected?.should be_true
    parsed.tree.should be_nil
    issue = parsed.issue.not_nil!
    issue.message.should eq("result type UInt64 must name a type variable bound earlier with 'type X'")
    adamas_generic_source(source, issue.range).should eq("UInt64")
  end

  it "continues to admit callback type positions using previously bound formals" do
    source, parsed = parse_adamas_generic_header("h(f : type T -> T, x : T) -> T")
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    callback = tree.resolve(signature.children.first)
    callback_type = tree.resolve(callback.children.first)
    adamas_generic_source(source, callback_type.span).should eq("T -> T")
    AdamasV2::CallableTypeFormals.refs(tree, signature).map { |ref| tree.resolve(ref).name }.should eq(["T"])
  end

  it "requires an input type binder when callback or Array of notation selects the generic corridor" do
    callback_message = "callback input notation requires an explicit generic signature. Use bound type variables in place of concrete types, as in 'f : type T -> T'"
    array_message = "'Array of' input notation requires an explicit generic signature. Use bound type variables in place of concrete types, as in 'items : Array of type T'"
    [
      {"h(f : UInt64 -> UInt64) : UInt64", "UInt64 -> UInt64", callback_message},
      {"h(f : UInt64 -> UInt64) -> UInt64", "UInt64 -> UInt64", callback_message},
      {"h(values : Array of UInt64) : UInt64", "Array of UInt64", array_message},
      {"h(values : Array of UInt64) -> UInt64", "Array of UInt64", array_message},
    ].each do |header, notation, expected_message|
      source, parsed = parse_adamas_generic_header(header)
      parsed.status.should eq(AdamasV2::ParseStatus::Rejected), header
      parsed.tree.should be_nil
      issue = parsed.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken), header
      issue.message.should eq(expected_message), header
      adamas_generic_source(source, issue.range).should eq(notation), header
    end
  end

  it "reserves of notation for inputs even in an explicit generic def" do
    source, parsed = parse_adamas_generic_header("h(x : type T) -> Array of T")
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    parsed.tree.should be_nil
    issue = parsed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("'of' type applications are only supported in input restrictions of a root Adamas def")
    adamas_generic_source(source, issue.range).should eq("of")
  end

  it "keeps malformed explicit binders ahead of missing-binder diagnostics" do
    source, parsed = parse_adamas_generic_header("pick(value: type T = 1) -> T")
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    issue = parsed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("explicit type binders require simple typed positional parameters")
    adamas_generic_source(source, issue.range).should eq("value")
  end

  it "diagnoses forward and duplicate type binders across the input parameters" do
    {
      "transform(fn: Item -> type Result, value: Array of type Item) -> Result" => {"Item", "before its binder"},
      "pick(value: Array(Item), other: Array of type Item) -> Item"             => {"Item", "before its binder"},
      "pick(value: Array of type Item, fn: Item -> type Item) -> Item"          => {"Item", "duplicate type binder"},
      "pick(value: Array of type Int32) -> Int32"                               => {"Int32", "shadows a concrete type"},
      "pick(value: Array of type Item, other: Array of Typo) -> Item"           => {"Typo", "type variable bound earlier with 'type X'"},
    }.each do |header, (token, message)|
      source, parsed = parse_adamas_generic_header(header)
      parsed.status.rejected?.should be_true, header
      issue = parsed.issue.not_nil!
      adamas_generic_source(source, issue.range).should eq(token), header
      issue.message.includes?(message).should be_true, issue.message
    end
  end

  it "confines the nested forms to binder signatures without changing Crystal Array types" do
    [
      "pick(value: Array of type Item) -> Item",
      "pick(fn: Item -> type Result, value: type Item) -> Result",
    ].each do |header|
      _, crystal = parse_adamas_generic_header(header, AdamasV2::SourceLanguageProfile::Crystal)
      crystal.status.complete?.should be_false
      crystal.tree.should be_nil
    end
    [
      "pick(value: Stack of Int32.new, other: type Item) -> Item",
      "pick(value: Array of Item.new, other: type Item) -> Item",
      "pick(value: Array of type Item) -> Array of type Result",
      "pick(value: Array of Int32) : Int32",
      "pick(fn: Int32 -> Int32) : Int32",
      "pick(fn: type Item, Item -> type Out) -> Out",
    ].each do |header|
      _, parsed = parse_adamas_generic_header(header)
      parsed.status.complete?.should be_false, header
      parsed.tree.should be_nil
    end
    parsed = parse_adamas_generic_source("def pick(value: Array(Item)) : Item forall Item\n  value\nend",
      AdamasV2::SourceLanguageProfile::Crystal)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
  end
end

describe "Adamas generic result applications" do
  it "keeps Array result leaves tied to the input binder" do
    {"Array(T)", "Array(Array(T))"}.each do |result|
      source, parsed = parse_adamas_generic_header("wrap(value : type T) -> #{result}")
      parsed.status.complete?.should be_true, parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      signature = tree.resolve(tree.resolve(tree.root).children.first)
      AdamasV2::CallableTypeFormals.refs(tree, signature).map { |ref| tree.resolve(ref).name }.should eq(["T"])
      adamas_generic_source(source, tree.resolve(signature.children.last).span).should eq(result)
    end
  end

  it "rejects a new binder, an unknown leaf or a different constructor in the result" do
    {"Array(U)", "Array(type T)", "Box(T)", "Array(T, T)", "Array(::T)"}.each do |result|
      _, parsed = parse_adamas_generic_header("wrap(value : type T) -> #{result}")
      parsed.status.complete?.should be_false, result
      parsed.tree.should be_nil
    end
  end
end
