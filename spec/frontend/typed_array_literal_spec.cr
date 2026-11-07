require "../spec_helper"

private def typed_array_literal_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-array-literal", "mem://typed-array-literal/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def typed_array_literal_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def typed_array_literal_rehome_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
  offset : Int64,
) : AdamasV2::SourceSpan?
  span.try { |old| AdamasV2::SourceSpan.new(revision, old.start_byte + offset, old.end_byte + offset) }
end

private def typed_array_literal_rebuild(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  offset : Int64 = 0_i64,
  reverse_array_children : Bool = false,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "typed-array-literal-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  target = tree.nodes.find(&.kind.array_literal?)
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| refs[child.index.to_i32] }
    children = children.reverse if reverse_array_children && target.try(&.ref) == node.ref
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(
          revision,
          parameter.name_span.start_byte + offset,
          parameter.name_span.end_byte + offset
        )
      )
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte + offset, node.span.end_byte + offset),
      node.name,
      node.value,
      children,
      node.call_form,
      typed_array_literal_rehome_span(node.name_span, revision, offset),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      typed_array_literal_rehome_span(node.end_span, revision, offset),
      node.integer_literal,
      parameters,
      typed_array_literal_rehome_span(node.header_span, revision, offset)
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

describe "nonempty typed array literal grammar" do
  it "publishes ordered elements followed by the source-owned type" do
    source = "[1, 2] of Int32\n"
    revision, result = typed_array_literal_parse(source, "basic")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"

    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    result.issue.should be_nil
    tree = result.tree.not_nil!
    array = tree.resolve(tree.root)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    array.children.size.should eq(3)
    array.children[0, 2].each_with_index do |child_ref, index|
      child = tree.resolve(child_ref)
      child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      typed_array_literal_text(revision, child.span).should eq((index + 1).to_s)
    end
    element_type = tree.resolve(array.children.last)
    element_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    typed_array_literal_text(revision, element_type.span).should eq("Int32")
    typed_array_literal_text(revision, array.span).should eq("[1, 2] of Int32")
  end

  it "parses the captured queue element and recursive tuple type shape" do
    source = "pending = [{0_i64, 1_i64, true, nil, nil, nil}] of Tuple(Int64, Int64, Bool, Int32?, Int64?, String?)\n"
    revision, result = typed_array_literal_parse(source, "captured-queue-shape")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"

    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    arrays = tree.nodes.select(&.kind.array_literal?)
    arrays.size.should eq(1)
    array = arrays.first
    array.children.size.should eq(2)
    tree.resolve(array.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    type = tree.resolve(array.children.last)
    type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    typed_array_literal_text(revision, type.span).should eq("Tuple(Int64, Int64, Bool, Int32?, Int64?, String?)")
  end

  it "keeps typed-array delimiters source-owned inside a closed interpolation" do
    source = "value = \"prefix \#{[1, 2] of Int32} suffix\"\n"
    revision, result = typed_array_literal_parse(source, "closed-interpolation")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    typed_array = tree.resolve(wrapper.children.first)
    typed_array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    typed_array.children.size.should eq(3)
    tree.resolve(typed_array.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    typed_array_literal_text(revision, typed_array.span).should eq("[1, 2] of Int32")
  end

  it "parses typed arrays as nested call arguments without changing ordinary arrays" do
    source = "consume([1, 2] of Array(Int32), [3, 4])\n"
    _revision, result = typed_array_literal_parse(source, "nested-call-argument")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    typed = tree.nodes.find(&.kind.array_literal?).not_nil!
    ordinary = tree.nodes.find(&.kind.nonempty_array_literal?).not_nil!
    typed.children.size.should eq(3)
    ordinary.children.size.should eq(2)
    tree.resolve(typed.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "authenticates typed-array delimiters after a source-owned multiplicative operator" do
    sources = {
      {"value = 1 / 2\n[] of Int32\n", "division-before-typed-empty-array"},
      {"value = 10 % 3\n[] of Int32\n", "modulo-before-typed-empty-array"},
    }
    sources.each do |source, label|
      _revision, result = typed_array_literal_parse(source, label)
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"

      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: status=#{result.status}, issue=#{issue}"
      result.tree.not_nil!.nodes.count(&.kind.array_literal?).should eq(1)
    end
  end

  it "preserves the measured typed Property initializer shape" do
    source = "class TypedArrayPropertyProbe\n  property values : Array(Int32) = [1, 2] of Int32\nend\n"
    revision, result = typed_array_literal_parse(source, "typed-property-initializer")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"

    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    property = tree.nodes.find do |node|
      node.kind.call? && node.name == "property" && node.call_form.try(&.nominal_property?) == true
    end.not_nil!
    property.children.size.should eq(1)
    declaration = tree.resolve(property.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    declaration.children.size.should eq(3)
    typed_array = tree.resolve(declaration.children.last)
    typed_array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    typed_array.children.size.should eq(3)
    typed_array_literal_text(revision, typed_array.span).should eq("[1, 2] of Int32")
    tree.resolve(typed_array.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "preserves measured list and suffix boundaries while refusing unsupported syntax" do
    accepted = {
      {"[1,] of Int32", "typed-trailing-comma"},
      {"[1,\n  2]of Int32", "multiline-elements-adjacent-of"},
      {"[1, 2] of Array(Int32)", "recursive-generic-type"},
      {"[1, 2] of Int32[0]", "static-array-type-operand"},
    }
    accepted.each do |expression, label|
      revision, result = typed_array_literal_parse(expression + "\n", label)
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: status=#{result.status}, issue=#{issue}"
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.array_literal?).should eq(1)
      if label == "static-array-type-operand"
        array = tree.resolve(tree.root)
        array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
        array.children.size.should eq(3)
        array.children.first(2).each_with_index do |child_ref, index|
          child = tree.resolve(child_ref)
          child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
          typed_array_literal_text(revision, child.span).should eq((index + 1).to_s)
        end
        type_node = tree.resolve(array.children.last)
        type_node.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
        typed_array_literal_text(revision, array.span).should eq("[1, 2] of Int32[0]")
        typed_array_literal_text(revision, type_node.span).should eq("Int32[0]")
        type_node.children.size.should eq(2)
        element = tree.resolve(type_node.children.first)
        element.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        typed_array_literal_text(revision, element.span).should eq("Int32")
        size = tree.resolve(type_node.children.last)
        size.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        typed_array_literal_text(revision, size.span).should eq("0")
      end
    end

    refused = {
      {"[1, 2] of\nInt32", "newline-after-of compatibility gap"},
      {"[1,, 2] of Int32", "double-comma"},
      {"[1, 2 of Int32", "missing-close"},
      {"[1, 2] of", "missing-type"},
      {"[*items] of Int32", "splat-element"},
    }
    refused.each do |expression, label|
      _revision, result = typed_array_literal_parse(expression + "\n", label)
      result.status.complete?.should be_false, "#{label}: unexpectedly complete"
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "keeps newline-leading of calls separate from preceding ordinary arrays" do
    sources = {
      {"[1, 2]\nof Int32\n", "separate-of-call"},
      {"[1, 2] # marker decoy\nof Int32\n", "comment-separated-of-call"},
    }
    sources.each do |source, label|
      _revision, result = typed_array_literal_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.nonempty_array_literal?).should eq(1)
      tree.nodes.count(&.kind.array_literal?).should eq(0)
      tree.nodes.count { |node| node.kind.call? && node.name == "of" }.should eq(1)
    end
  end

  it "keeps untyped Property and class-variable initializers outside the nominal plain-assignment RHS slice" do
    sources = {
      {"class TypedArrayPropertyProbe\n  property values = [1, 2] of Int32\nend\n", "property-initializer"},
      {"class TypedArrayClassVariableProbe\n  @@values = [1, 2] of Int32\nend\n", "class-variable-initializer"},
    }
    sources.each do |source, label|
      _revision, result = typed_array_literal_parse(source, label)
      result.status.complete?.should be_false, "#{label}: unexpectedly complete"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "rejects reordered child roles and bracket bytes borrowed from strings or unclosed interpolation" do
    source = "[1, 2] of Int32"
    _revision, result = typed_array_literal_parse(source, "shape-attack-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    expect_raises(ArgumentError) do
      typed_array_literal_rebuild(tree, source, "reordered-roles", reverse_array_children: true)
    end

    string_decoy = "\"" + source + "\""
    expect_raises(ArgumentError) do
      typed_array_literal_rebuild(tree, string_decoy, "string-delimiter-decoy", offset: 1_i64)
    end

    unclosed_interpolation = "\"" + "#" + "{" + source
    expect_raises(ArgumentError) do
      typed_array_literal_rebuild(tree, unclosed_interpolation, "unclosed-interpolation-decoy", offset: 3_i64)
    end
  end
end
