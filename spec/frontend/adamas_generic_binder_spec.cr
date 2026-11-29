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
      "pick(value: type T, other: U) -> T"      => {"U", "unknown type binder"},
      "pick(value: type T) -> U"                => {"U", "unknown type binder"},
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

  it "keeps non-scalar forms outside the explicit binder corridor" do
    [
      "def pick(value: Int32) -> Int32\n  value\nend",
      "def pick(value: type T) : T\n  value\nend",
      "def pick(value: type T, other: Array(T)) -> T\n  value\nend",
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
