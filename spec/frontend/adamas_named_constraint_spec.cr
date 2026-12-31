require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def adamas_named_constraint_parse(
  source : String,
  profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-named-constraint", "mem://adamas-named-constraint", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def adamas_named_constraint_source(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def adamas_named_constraint_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan = node.span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end

private def adamas_named_constraint_rebase(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  nodes = tree.nodes.map do |original|
    changed = yield original
    children = changed.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, original.ref.index),
      changed.kind,
      changed.span,
      changed.name,
      changed.value,
      children,
      changed.call_form,
      changed.name_span,
      changed.path_is_absolute,
      changed.is_struct,
      changed.is_abstract,
      changed.visibility,
      changed.end_span,
      changed.integer_literal,
      changed.block_parameters,
      changed.header_span,
      changed.multi_assignment_layout,
      external_parameter_name: changed.external_parameter_name,
      float_literal: changed.float_literal
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes, language_profile: tree.language_profile)
end

describe "Adamas explicit generic named constraints" do
  it "owns the result before a same-line named constraint" do
    source = "def max(a: type T, b: T) -> T where T is Comparable\n  a\nend\n"
    parsed = adamas_named_constraint_parse(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    definition = tree.resolve(tree.root)
    signature = tree.resolve(definition.children.first)
    constraint = tree.resolve(signature.children.last)

    constraint.kind.named_constraint?.should be_true
    adamas_named_constraint_source(source, constraint.span).should eq("where T is Comparable")
    constraint.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    constraint.children.map { |ref| AdamasV2::CallableTypeFormals.bare_name(tree, tree.resolve(ref)) }.should eq(["T", "Comparable"])
    signature.children[-2].should_not eq(constraint.ref)
    tree.resolve(signature.children[-2]).kind.path?.should be_true
    adamas_named_constraint_source(source, tree.resolve(signature.children[-2]).span).should eq("T")
  end

  it "accepts the documented next-line form and preserves ordinary contextual where calls" do
    generic = "def max(a: type T, b: T) -> T\n  where T is Comparable\n  a\nend\n"
    parsed = adamas_named_constraint_parse(generic)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    constraint = tree.nodes.find(&.kind.named_constraint?).not_nil!
    adamas_named_constraint_source(generic, constraint.span).should eq("where T is Comparable")

    ordinary = "def ordinary(value : Int32) : Int32\n  where(value)\nend\n"
    AdamasV2::SourceLanguageProfile.values.each do |profile|
      result = adamas_named_constraint_parse(ordinary, profile)
      result.status.complete?.should be_true, result.issue.try(&.message)
      result.tree.not_nil!.nodes.any?(&.kind.named_constraint?).should be_false
    end

    generic_call = "def identity(value: type T) -> T\n  where(value)\n  value\nend\n"
    generic_result = adamas_named_constraint_parse(generic_call)
    generic_result.status.complete?.should be_true, generic_result.issue.try(&.message)
    generic_result.tree.not_nil!.nodes.any?(&.kind.named_constraint?).should be_false
  end

  it "shares one physical line-break rule between parsing and tree validation" do
    prefix = "def choose(a : type T) -> T \t"
    suffix = "  where T is Selectable\r\n  a\r\nend\r\n"
    {"\n", "\r\n"}.each do |separator|
      parsed = adamas_named_constraint_parse(prefix + separator + suffix)
      parsed.status.complete?.should be_true, parsed.issue.try(&.message)
      parsed.tree.not_nil!.nodes.count(&.kind.named_constraint?).should eq(1)
    end
    {"\r", "\n\n", "\n# comment\n"}.each do |separator|
      parsed = adamas_named_constraint_parse(prefix + separator + suffix)
      parsed.status.complete?.should be_false, separator.inspect
      parsed.tree.should be_nil
    end
  end

  it "rejects unknown, duplicate, self-naming, qualified, and incomplete constraints" do
    {
      "unknown-formal"  => "def max(a: type T, b: T) -> T where U is Comparable\n  a\nend\n",
      "duplicate"       => "def max(a: type T, b: T) -> T where T is Comparable where T is Ordered\n  a\nend\n",
      "self-name"       => "def max(a: type T, b: T) -> T where T is T\n  a\nend\n",
      "qualified-upper" => "def max(a: type T, b: T) -> T where T is Math::Comparable\n  a\nend\n",
      "missing-upper"   => "def max(a: type T, b: T) -> T where T is\n  a\nend\n",
    }.each do |label, source|
      result = adamas_named_constraint_parse(source)
      result.status.complete?.should be_false, label
      result.tree.should be_nil
    end
  end

  it "rejects forged clause bytes and a signature that places the constraint over its result" do
    source = "def max(a: type T, b: T) -> T where T is Comparable\n  a\nend\n"
    parsed = adamas_named_constraint_parse(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    constraint = tree.resolve(signature.children.last)

    expect_raises(ArgumentError) do
      adamas_named_constraint_rebase(tree, "forged-named-constraint-bytes") do |node|
        if node.kind.named_constraint?
          shortened = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte + 1, node.span.end_byte)
          adamas_named_constraint_copy_node(node, node.children, shortened)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      adamas_named_constraint_rebase(tree, "misplaced-named-constraint") do |node|
        if node.ref == signature.ref
          children = node.children
          children[-1], children[-2] = children[-2], children[-1]
          adamas_named_constraint_copy_node(node, children)
        else
          node
        end
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        tree.revision,
        tree.arena_id,
        tree.root,
        tree.nodes,
        language_profile: AdamasV2::SourceLanguageProfile::Crystal,
      )
    end
    constraint.kind.named_constraint?.should be_true
  end
end
