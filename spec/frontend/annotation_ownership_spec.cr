require "spec"
require "set"
require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def annotation_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("annotation-ownership", "mem://annotation-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def annotation_ownership_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = annotation_ownership_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.tree.not_nil!
end

private def annotation_ownership_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  value : String? = node.value,
  integer_literal : AdamasV2::IntegerLiteralPayload? = node.integer_literal,
  float_literal : AdamasV2::FloatLiteralPayload? = node.float_literal,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    node.name,
    value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    integer_literal,
    node.block_parameters,
    header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: float_literal
  )
end

private def annotation_ownership_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte + delta, span.end_byte + delta)
end

private def annotation_ownership_shifted_node(
  node : AdamasV2::SyntaxNode,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SyntaxNode
  annotation_ownership_copy(
    node,
    span: annotation_ownership_shift_span(node.span, revision, delta),
    name_span: node.name_span.try { |value| annotation_ownership_shift_span(value, revision, delta) },
    end_span: node.end_span.try { |value| annotation_ownership_shift_span(value, revision, delta) },
    header_span: node.header_span.try { |value| annotation_ownership_shift_span(value, revision, delta) }
  )
end

private def annotation_ownership_subtree_refs(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
) : Set(AdamasV2::NodeRef)
  refs = Set(AdamasV2::NodeRef).new
  pending = [root]
  until pending.empty?
    ref = pending.pop
    next unless refs.add?(ref)
    tree.resolve(ref).children.each { |child| pending << child }
  end
  refs
end

private def annotation_ownership_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(AdamasV2::RawByteRange.new(revision, span.start_byte, span.end_byte).raw_bytes(revision))
end

describe "annotation source ownership" do
  it "keeps path, positional calls, annotation named arguments, and nested call owners distinct" do
    source = "@[Meta::Tag(positional_call(owner: 1), options: named_value_call(owner: 2), flags: true)]\n"
    tree = annotation_ownership_complete!(source, "argument-owners")
    annotations = tree.nodes.select(&.kind.annotation?)
    annotations.size.should eq(1)
    annotation_node = annotations.first
    annotation_ownership_text(annotation_node.span, tree.revision).should eq(source.strip)

    children = annotation_node.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(4)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    annotation_ownership_text(children[0].span, tree.revision).should eq("Meta::Tag")
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    children[1].name.should eq("positional_call")
    children[2].kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    children[2].name.should eq("options")
    children[3].kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    children[3].name.should eq("flags")

    annotation_named_value = tree.resolve(children[2].children.first)
    annotation_named_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    annotation_named_value.name.should eq("named_value_call")
    nested_named_arguments = [children[1], annotation_named_value].map do |call|
      call.children.map { |ref| tree.resolve(ref) }.select(&.kind.named_argument?)
    end
    nested_named_arguments.each do |items|
      items.size.should eq(1)
      items.first.name.should eq("owner")
    end
    annotation_node.children.should contain(children[2].ref)
    children[1].children.should contain(nested_named_arguments[0].first.ref)
    annotation_named_value.children.should contain(nested_named_arguments[1].first.ref)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "annotation-path-slot") do |node|
        if node.ref == annotation_node.ref
          annotation_ownership_copy(node, children: [annotation_node.children[1], annotation_node.children[0], annotation_node.children[2], annotation_node.children[3]])
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "annotation-named-order") do |node|
        if node.ref == annotation_node.ref
          annotation_ownership_copy(node, children: [annotation_node.children[0], annotation_node.children[1], annotation_node.children[3], annotation_node.children[2]])
        else
          node
        end
      end
    end
  end

  it "rejects a source-matching non-expression leaf in a positional argument slot" do
    source = "@[Meta(1)]\n"
    tree = annotation_ownership_complete!(source, "annotation-argument-role")
    annotation_node = tree.nodes.find(&.kind.annotation?).not_nil!
    argument = tree.resolve(annotation_node.children[1])
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    annotation_ownership_text(argument.span, tree.revision).should eq("1")

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "annotation-argument-non-expression") do |node|
        if node.ref == argument.ref
          annotation_ownership_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::TypeName,
            value: "1",
            integer_literal: nil,
            float_literal: nil
          )
        else
          node
        end
      end
    end
  end

  it "keeps ternary arm colons inside annotation argument expressions" do
    source = "@[Meta(true ? foo: 2, enabled: true ? bar : 3)]\n"
    tree = annotation_ownership_complete!(source, "annotation-ternary-colons")
    annotation_node = tree.nodes.find(&.kind.annotation?).not_nil!
    children = annotation_node.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(3)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
    children[2].kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    children[2].name.should eq("enabled")
    named_value = tree.resolve(children[2].children.first)
    named_value.kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
  end

  it "requires commas between consecutive annotation named arguments" do
    cases = [
      {"same-line", "@[Meta(a: 1 b: 2)]\n"},
      {"newline", "@[Meta(a: 1\n  b: 2)]\n"},
    ]
    cases.each do |label, source|
      result = annotation_ownership_parse(source, "annotation-named-separator-#{label}")
      detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
      result.status.should eq(AdamasV2::ParseStatus::Rejected), detail
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "rejects an annotation subtree transplanted onto identical marker bytes in comments and strings" do
    source = <<-CR
      @[Meta]
      # @[Meta]
      "@[Meta]"
      def later; end
    CR
    tree = annotation_ownership_complete!(source, "annotation-decoys")
    annotation_node = tree.nodes.find(&.kind.annotation?).not_nil!
    refs = annotation_ownership_subtree_refs(tree, annotation_node.ref)
    targets = [
      source.index("# @[").not_nil!.to_i64 + 2_i64,
      source.index("\"@[").not_nil!.to_i64 + 1_i64,
    ]

    targets.each_with_index do |target, index|
      delta = target - annotation_node.span.start_byte
      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, annotation_node.ref, "annotation-decoy-#{index}") do |node|
          refs.includes?(node.ref) ? annotation_ownership_shifted_node(node, tree.revision, delta) : node
        end
      end
      error.message.to_s.should contain("exact source-owned @[...] frame")
    end
  end

  it "rejects borrowing a later annotation's closing bracket" do
    source = "@[First]\n@[Second]\n"
    tree = annotation_ownership_complete!(source, "borrowed-bracket")
    annotations = tree.nodes.select(&.kind.annotation?).sort_by(&.span.start_byte)
    annotations.size.should eq(2)
    first = annotations.first
    second = annotations.last
    borrowed = AdamasV2::SourceSpan.new(tree.revision, first.span.start_byte, second.span.end_byte)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, first.ref, "annotation-borrowed-bracket") do |node|
        node.ref == first.ref ? annotation_ownership_copy(node, span: borrowed) : node
      end
    end
    error.message.to_s.should contain("exact source-owned @[...] frame")
  end

  it "keeps AnnotationDef empty and pairs its exact end across parser contexts" do
    source = <<-CR
      annotation RootMark
      end

      if true
        annotation BranchMark
        end
      end

      marker = annotation ValueMark
      end

      module Probe
        annotation MemberMark
        end
      end
    CR
    tree = annotation_ownership_complete!(source, "annotation-def-contexts")
    definitions = tree.nodes.select(&.kind.annotation_def?).sort_by(&.span.start_byte)
    definitions.size.should eq(4)
    names = definitions.map do |definition|
      definition.children.size.should eq(1)
      path = tree.resolve(definition.children.first)
      path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      annotation_ownership_text(path.span, tree.revision)
    end
    names.should eq(["RootMark", "BranchMark", "ValueMark", "MemberMark"])
    definitions.each do |definition|
      ending = definition.end_span.not_nil!
      annotation_ownership_text(ending, tree.revision).should eq("end")
      definition.span.end_byte.should eq(ending.end_byte)
      annotation_ownership_text(definition.span, tree.revision).should contain("annotation ")
      annotation_ownership_text(definition.span, tree.revision).should end_with("end")
    end
  end

  it "rejects an AnnotationDef that borrows a later method end" do
    source = "annotation Marker\nend\n\ndef later\nend\n"
    tree = annotation_ownership_complete!(source, "borrowed-definition-end")
    annotation_def = tree.nodes.find(&.kind.annotation_def?).not_nil!
    later = tree.nodes.find do |node|
      node.name == "later" && node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef)
    end.not_nil!
    later_end = later.end_span.not_nil!
    borrowed = AdamasV2::SourceSpan.new(tree.revision, annotation_def.span.start_byte, later_end.end_byte)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, annotation_def.ref, "annotation-borrowed-end") do |node|
        if node.ref == annotation_def.ref
          annotation_ownership_copy(node, span: borrowed, end_span: later_end)
        else
          node
        end
      end
    end
    error.message.to_s.should contain("exact source-owned annotation/end pair")
  end

  it "replays assignment bindings from annotation arguments at root and nominal scope" do
    source = <<-CR
      @[Meta(value = 1)]
      value

      module Probe
        @[Meta(value = 2)]
        value
      end
    CR
    tree = annotation_ownership_complete!(source, "annotation-binding-replay")
    root_use_start = source.index("value\n").not_nil!.to_i64
    root_value = tree.nodes.find do |node|
      node.kind.var? && node.span.start_byte == root_use_start && annotation_ownership_text(node.span, tree.revision) == "value"
    end
    root_value.should_not be_nil

    nominal = tree.nodes.find(&.kind.module_def?).not_nil!
    nominal_body = tree.resolve(nominal.children.last)
    nominal_use_start = source.rindex("value\n").not_nil!.to_i64
    nominal_value = nominal_body.children.map { |ref| tree.resolve(ref) }
      .find do |node|
        node.kind.var? && node.span.start_byte == nominal_use_start && annotation_ownership_text(node.span, tree.revision) == "value"
      end
    nominal_value.should_not be_nil
  end

  it "keeps annotated formal parameters explicitly unsupported until their attachment has a tree slot" do
    result = annotation_ownership_parse("def f(@[Tag] value : Int32)\nend\n", "annotated-formal")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end
end
