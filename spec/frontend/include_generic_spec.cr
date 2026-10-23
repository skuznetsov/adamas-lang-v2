require "../spec_helper"

private def include_generic_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("include-generic-spec", "mem://include-generic/root", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def include_generic_text(source : String, span : AdamasV2::SourceSpan) : String
  String.new(source.to_slice[span.start_byte.to_i...span.end_byte.to_i])
end

private def include_generic_path_name(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  absolute : Bool = false,
) : String
  path = tree.resolve(ref)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.path_is_absolute.should eq(absolute)
  path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }.join("::")
end

describe "generic Include targets" do
  it "preserves an adjacent generic target as one base-first application" do
    source = "class C\n  include Enumerable(T)\nend\n"
    result = include_generic_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    include_node = tree.nodes.find(&.kind.include?).not_nil!
    include_node.children.size.should eq(1)
    target = tree.resolve(include_node.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    target.children.size.should eq(2)

    include_start = source.index("include Enumerable(T)").not_nil!.to_i64
    target_start = source.index("Enumerable(T)").not_nil!.to_i64
    include_node.span.start_byte.should eq(include_start)
    include_node.span.end_byte.should eq(include_start + "include Enumerable(T)".bytesize)
    target.span.start_byte.should eq(target_start)
    target.span.end_byte.should eq(target_start + "Enumerable(T)".bytesize)
    include_generic_text(source, include_node.span).should eq("include Enumerable(T)")
    include_generic_text(source, target.span).should eq("Enumerable(T)")

    target.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    include_generic_path_name(tree, target.children[0]).should eq("Enumerable")
    include_generic_path_name(tree, target.children[1]).should eq("T")
  end

  it "keeps nested generic target arguments ordered with exact nested spans" do
    source = "class C\n  include Enumerable(Array(T))\nend\n"
    result = include_generic_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    include_node = tree.nodes.find(&.kind.include?).not_nil!
    include_node.children.size.should eq(1)
    target = tree.resolve(include_node.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    target.children.size.should eq(2)

    include_start = source.index("include Enumerable(Array(T))").not_nil!.to_i64
    target_start = source.index("Enumerable(Array(T))").not_nil!.to_i64
    nested_start = source.index("Array(T)").not_nil!.to_i64
    include_node.span.start_byte.should eq(include_start)
    include_node.span.end_byte.should eq(include_start + "include Enumerable(Array(T))".bytesize)
    target.span.start_byte.should eq(target_start)
    target.span.end_byte.should eq(target_start + "Enumerable(Array(T))".bytesize)
    include_generic_text(source, include_node.span).should eq("include Enumerable(Array(T))")
    include_generic_text(source, target.span).should eq("Enumerable(Array(T))")

    base = tree.resolve(target.children[0])
    nested = tree.resolve(target.children[1])
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    include_generic_path_name(tree, base.ref).should eq("Enumerable")
    nested.children.size.should eq(2)
    nested.span.start_byte.should eq(nested_start)
    nested.span.end_byte.should eq(nested_start + "Array(T)".bytesize)
    include_generic_text(source, nested.span).should eq("Array(T)")
    nested.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    include_generic_path_name(tree, nested.children[0]).should eq("Array")
    include_generic_path_name(tree, nested.children[1]).should eq("T")
  end

  it "preserves measured relative, absolute, qualified, and trailing-comma roots" do
    {
      {"relative", "class C\n  include Iterable(T)\nend\n", "Iterable(T)", "Iterable", false},
      {"absolute", "class C\n  include ::Enumerable(T)\nend\n", "::Enumerable(T)", "Enumerable", true},
      {"qualified", "class C\n  include Collections::Enumerable(T)\nend\n", "Collections::Enumerable(T)", "Collections::Enumerable", false},
      {"trailing-comma", "class C\n  include Enumerable(T,)\nend\n", "Enumerable(T,)", "Enumerable", false},
    }.each do |label, source, target_text, base_text, absolute|
      result = include_generic_parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      include_node = tree.nodes.find(&.kind.include?).not_nil!
      include_node.children.size.should eq(1)
      target = tree.resolve(include_node.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      target.children.size.should eq(2)

      include_text = "include #{target_text}"
      include_start = source.index(include_text).not_nil!.to_i64
      target_start = source.index(target_text).not_nil!.to_i64
      include_node.span.start_byte.should eq(include_start)
      include_node.span.end_byte.should eq(include_start + include_text.bytesize)
      target.span.start_byte.should eq(target_start)
      target.span.end_byte.should eq(target_start + target_text.bytesize)
      include_generic_text(source, include_node.span).should eq(include_text)
      include_generic_text(source, target.span).should eq(target_text)

      base = tree.resolve(target.children[0])
      argument = tree.resolve(target.children[1])
      include_generic_path_name(tree, base.ref, absolute).should eq(base_text)
      include_generic_path_name(tree, argument.ref).should eq("T")
    end
  end

  it "rejects malformed generic Include targets without a partial tree" do
    {
      {"spaced-opener", "class C\n  include Enumerable (T)\nend\n"},
      {"missing-first-argument", "class C\n  include Enumerable(, T)\nend\n"},
      {"missing-closer", "class C\n  include Enumerable(T\nend\n"},
    }.each do |label, source|
      result = include_generic_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
    end
  end
end
