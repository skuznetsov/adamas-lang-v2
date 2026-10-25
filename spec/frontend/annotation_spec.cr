require "../spec_helper"

private def annotation_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("annotation-parser", "mem://annotation-parser/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def annotation_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = annotation_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def annotation_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  node.span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

describe "annotation expression parser" do
  it "parses nested annotations and ordinary named calls as postfixable atoms" do
    source = "@[Outer(@[Inner(1 2)], value: helper(flag: true))].foo\n"
    tree = annotation_complete!(source, "nested-applications")
    annotations = tree.nodes.select(&.kind.annotation?).sort_by(&.span.start_byte)
    annotations.size.should eq(2)

    outer = annotations.first
    inner = annotations.last
    annotation_text(tree, outer).should eq("@[Outer(@[Inner(1 2)], value: helper(flag: true))]")
    outer_children = outer.children.map { |ref| tree.resolve(ref) }
    outer_children.size.should eq(3)
    outer_children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    annotation_text(tree, outer_children[0]).should eq("Outer")
    outer_children[1].ref.should eq(inner.ref)
    outer_children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Annotation)
    outer_children[2].kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    outer_children[2].name.should eq("value")

    inner_children = inner.children.map { |ref| tree.resolve(ref) }
    inner_children.size.should eq(3)
    inner_children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    inner_children[1..].each { |argument| argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral) }

    helper = tree.resolve(outer_children[2].children.first)
    helper.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    helper.name.should eq("helper")
    helper_arguments = helper.children.map { |ref| tree.resolve(ref) }
    helper_arguments.size.should eq(1)
    helper_arguments.first.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    helper_arguments.first.name.should eq("flag")
    tree.resolve(helper_arguments.first.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)

    postfix = tree.nodes.find { |node| node.kind.call? && node.name == "foo" }.not_nil!
    postfix.children.should contain(outer.ref)
  end

  it "allows annotation-only whitespace separators without changing ordinary call parsing" do
    source = "@[Meta(1 enabled: true)]\n@[Meta(1 + 2 true, enabled: foo(3))]\n"
    tree = annotation_complete!(source, "annotation-argument-separators")
    annotations = tree.nodes.select(&.kind.annotation?).sort_by(&.span.start_byte)
    annotations.size.should eq(2)

    first = annotations.first.children.map { |ref| tree.resolve(ref) }
    first.size.should eq(3)
    first[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    annotation_text(tree, first[1]).should eq("1")
    first[2].kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    first[2].name.should eq("enabled")

    second = annotations.last.children.map { |ref| tree.resolve(ref) }
    second.size.should eq(4)
    second[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    annotation_text(tree, second[1]).should eq("1 + 2")
    annotation_text(tree, second[2]).should eq("true")
    second[3].kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    second[3].name.should eq("enabled")
    named_value = tree.resolve(second[3].children.first)
    named_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    named_value.name.should eq("foo")

    ordinary_call = annotation_parse("helper(1 2)\n", "ordinary-call-separators")
    ordinary_call.status.should_not eq(AdamasV2::ParseStatus::Complete)
    ordinary_call.tree.should be_nil
  end

  it "parses path-only, global, multiline, and macro-output applications" do
    [
      {"@[::Meta::Tag()]\n", "global-empty-parens", "::Meta::Tag", 1},
      {"@[Tag]\n", "path-only", "Tag", 1},
      {"@[Meta(\n  1,\n  enabled: true,\n)]\n", "multiline-trailing-comma", "Meta", 3},
      {"macro generated\n  {{ @[Tag()] }}\nend\n", "macro-output-application", "Tag", 1},
    ].each do |source, label, expected_path, expected_children|
      tree = annotation_complete!(source, label)
      annotation_node = tree.nodes.find(&.kind.annotation?).not_nil!
      children = annotation_node.children.map { |ref| tree.resolve(ref) }
      children.size.should eq(expected_children)
      children.first.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      annotation_text(tree, children.first).should eq(expected_path)
    end
  end

  it "parses annotation declarations in macro defaults and template expressions" do
    source = <<-CR
      macro generated(value = annotation DefaultTag; end)
        {{value}}
        {% annotation TemplateTag; end %}
      end
    CR
    tree = annotation_complete!(source, "macro-context-definitions")
    definitions = tree.nodes.select(&.kind.annotation_def?).sort_by(&.span.start_byte)
    definitions.size.should eq(2)
    paths = definitions.map do |definition|
      definition.children.size.should eq(1)
      annotation_text(tree, tree.resolve(definition.children.first))
    end
    paths.should eq(["DefaultTag", "TemplateTag"])
  end

  it "keeps annotation declarations outside method and function bodies" do
    [
      {"def f\n  annotation LocalTag\n  end\nend\n", "method-body"},
      {"fun f : Int32\n  annotation LocalTag\n  end\nend\n", "function-body"},
      {"def f\n  {{ annotation LocalTag; end }}\nend\n", "method-macro-expression"},
      {"def f(value = annotation LocalTag; end)\n  value\nend\n", "method-default"},
    ].each do |source, label|
      result = annotation_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil, label
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
    end
  end
end
