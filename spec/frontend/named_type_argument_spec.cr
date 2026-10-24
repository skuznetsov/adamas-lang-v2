require "../spec_helper"

private def named_type_argument_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-type-argument", "mem://named-type-argument/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def named_type_argument_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def named_type_argument_node_text(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : String
  named_type_argument_text(tree.revision, node.span)
end

private def named_type_argument_expect_nonplain_string_unsupported(source : String) : Nil
  result = named_type_argument_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue.message.should eq("non-plain string generic arguments are outside the supported type grammar")
  quote_start = source.index('"').not_nil!.to_i64
  issue.range.start_byte.should eq(quote_start)
  issue.range.end_byte.should eq(quote_start + 1)
  result.tree.should be_nil
end

private def named_type_argument_clone(
  node : AdamasV2::SyntaxNode,
  name : String?,
  name_span : AdamasV2::SourceSpan?,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    name,
    node.value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def named_type_argument_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def named_type_argument_copy_to_source(
  tree : AdamasV2::SyntaxTree,
  source : String,
  key_start : Int64,
  replacement_name : String,
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(tree.revision.byte_size.to_i)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "named-type-source-forgery")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  span = ->(original : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, original.start_byte, original.end_byte)
  }
  nodes = tree.nodes.map do |node|
    name = if node.kind.named_type_argument? && node.name_span.try(&.start_byte) == key_start
             replacement_name
           else
             node.name
           end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      span.call(node.span),
      name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
      node.call_form,
      node.name_span.try { |item| span.call(item) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |item| span.call(item) },
      node.integer_literal,
      node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(parameter.name, span.call(parameter.name_span))
      end,
      node.header_span.try { |item| span.call(item) }
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def named_type_argument_parent_index(tree : AdamasV2::SyntaxTree) : Array(Int32)
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each do |parent|
    parent.children.each do |child|
      parents[child.index.to_i32] = parent.ref.index.to_i32
    end
  end
  parents
end

module AdamasV2
  def self.validate_named_type_argument_call_owner_for_test!(
    tree : SyntaxTree,
    parent_index : Array(Int32),
  ) : Set(NodeRef)
    source_index = NamedCallArgumentsSourceIndex.new(tree.revision)
    NamedCallArgumentsOwnerValidator.new(tree.revision, tree.nodes, tree.root, source_index)
      .validate_ownership!(parent_index)
  end
end

private def named_type_argument_orphan_tree : AdamasV2::SyntaxTree
  source = "path: String"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-type-orphan", "mem://named-type-argument/orphan", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "named-type-orphan")
  span = ->(first : Int64, last : Int64) { AdamasV2::SourceSpan.new(revision, first, last) }

  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  segment = AdamasV2::SyntaxNode.new(
    segment_ref, AdamasV2::SyntaxNodeKind::PathSegment, span.call(6_i64, 12_i64), "String", nil,
    [] of AdamasV2::NodeRef
  )
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  path = AdamasV2::SyntaxNode.new(
    path_ref, AdamasV2::SyntaxNodeKind::Path, span.call(6_i64, 12_i64), nil, nil, [segment_ref]
  )
  wrapper_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  wrapper = AdamasV2::SyntaxNode.new(
    wrapper_ref,
    AdamasV2::SyntaxNodeKind::NamedTypeArgument,
    span.call(0_i64, 12_i64),
    "path",
    nil,
    [path_ref],
    name_span: span.call(0_i64, 4_i64)
  )
  AdamasV2::SyntaxTree.new(revision, arena, wrapper_ref, [segment, path, wrapper])
end

describe "named type arguments" do
  it "preserves decoded keys, ordered wrappers, and exact source spans" do
    source = "class Host\n  def value : Box(path: String, Path: Array(Int32?), \"quoted\": Hash(String, Int32))\n    1\n  end\nend\n"
    result = named_type_argument_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete),
      "status=#{result.status}, issue=#{result.issue.try(&.message)}, range=#{result.issue.try(&.range)}"
    tree = result.tree.not_nil!
    generic = tree.nodes.find do |node|
      node.kind.generic_type? && named_type_argument_node_text(tree, node).starts_with?("Box(")
    end.not_nil!
    generic.children.size.should eq(4)
    named_type_argument_node_text(tree, tree.resolve(generic.children.first)).should eq("Box")

    arguments = generic.children[1..].map { |ref| tree.resolve(ref) }
    arguments.map(&.kind.to_s).should eq(["NamedTypeArgument", "NamedTypeArgument", "NamedTypeArgument"])
    arguments.map(&.name).should eq(["path", "Path", "quoted"])
    arguments.map { |node| named_type_argument_node_text(tree, node) }.should eq([
      "path: String", "Path: Array(Int32?)", "\"quoted\": Hash(String, Int32)",
    ])

    first, second, third = arguments
    named_type_argument_text(tree.revision, first.name_span.not_nil!).should eq("path")
    named_type_argument_text(tree.revision, second.name_span.not_nil!).should eq("Path")
    named_type_argument_text(tree.revision, third.name_span.not_nil!).should eq("\"quoted\"")
    first.child_count.should eq(1)
    named_type_argument_node_text(tree, tree.resolve(first.children.first)).should eq("String")
    named_type_argument_node_text(tree, tree.resolve(second.children.first)).should eq("Array(Int32?)")
    named_type_argument_node_text(tree, tree.resolve(third.children.first)).should eq("Hash(String, Int32)")
    tree.resolve(second.children.first).kind.generic_type?.should be_true
  end

  it "retains recursive trivia, nested named types, and trailing-comma parsing" do
    source = "class Host\n  def value : Box(\n    path: # value comment\n      Array(\n        String?,\n      ),\n    metadata: Hash(String, Int32),\n  )\n    1\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    generic = tree.nodes.find do |node|
      node.kind.generic_type? && named_type_argument_node_text(tree, node).starts_with?("Box(")
    end.not_nil!
    generic.children.size.should eq(3)
    first = tree.resolve(generic.children[1])
    second = tree.resolve(generic.children[2])
    named_type_argument_node_text(tree, first).should eq("path: # value comment\n      Array(\n        String?,\n      )")
    named_type_argument_node_text(tree, second).should eq("metadata: Hash(String, Int32)")
    first_value = tree.resolve(first.children.first)
    first_value.kind.generic_type?.should be_true
    nested_value = tree.resolve(first_value.children.last)
    nested_value.kind.nilable_type?.should be_true
  end

  it "allows a named GenericType nested beneath a positional value application" do
    source = "class Host\n  def value\n    Array(NamedTuple(path: String?)).new\n    consume(settings: 1)\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    outer_call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    outer_argument = tree.resolve(outer_call.children.first)
    outer_argument.kind.named_argument?.should be_true
    outer_argument.name.should eq("settings")
    outer_argument.children.size.should eq(1)
    application = tree.nodes.find do |node|
      node.kind.generic_application? && named_type_argument_node_text(tree, node) == "Array(NamedTuple(path: String?))"
    end.not_nil!
    application.children.size.should eq(2)
    nested = tree.resolve(application.children.last)
    nested.kind.generic_type?.should be_true
    named_type_argument_node_text(tree, nested).should eq("NamedTuple(path: String?)")
    wrapper = tree.resolve(nested.children.last)
    wrapper.kind.named_type_argument?.should be_true
    wrapper.name.should eq("path")
    tree.resolve(wrapper.children.first).kind.nilable_type?.should be_true
  end

  it "does not let a call-owner map reclassify a nested type key as an expression key" do
    source = "class Host\n  def value\n    Array(NamedTuple(path: String?)).new\n    consume(settings: 1)\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.named_type_argument?).not_nil!
    outer_call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    parents = named_type_argument_parent_index(tree)

    AdamasV2.validate_named_type_argument_call_owner_for_test!(tree, parents).size.should eq(1)
    parents[wrapper.ref.index.to_i32] = outer_call.ref.index.to_i32
    error = expect_raises(ArgumentError) do
      AdamasV2.validate_named_type_argument_call_owner_for_test!(tree, parents)
    end
    error.message.not_nil!.should contain("NamedArgument must match one source-authenticated")
  end

  it "reconciles call-shaped constant, quoted, and qualified nested type keys" do
    source = "class Host\n  def value\n    Array(NamedTuple(path: String?)).new\n    Array(NamedTuple(Path: String?)).new\n    Array(NamedTuple(\"wire-key\": String?)).new\n    Array(Wire::NamedTuple(\"wire-key\": String?)).new\n    consume(lower: 1, constant: 2, quoted: 3, qualified: 4)\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete),
      "status=#{result.status}, issue=#{result.issue.try(&.message)}, range=#{result.issue.try(&.range)}"

    tree = result.tree.not_nil!
    named_calls = tree.nodes.select { |node| node.kind.call? && node.name == "consume" }
    named_calls.size.should eq(1)
    outer_call = named_calls.first
    outer_call.children.size.should eq(4)
    outer_call.children.map { |ref| tree.resolve(ref).name }.should eq(["lower", "constant", "quoted", "qualified"])

    applications = tree.nodes.select(&.kind.generic_application?)
    applications.size.should eq(4)
    expected = [
      {"lower", "path", "NamedTuple(path: String?)"},
      {"constant", "Path", "NamedTuple(Path: String?)"},
      {"quoted", "wire-key", "NamedTuple(\"wire-key\": String?)"},
      {"qualified", "wire-key", "Wire::NamedTuple(\"wire-key\": String?)"},
    ]
    expected.each_with_index do |entry, index|
      outer_key = entry[0]
      key = entry[1]
      generic_text = entry[2]
      nested = tree.nodes.find do |node|
        node.kind.generic_type? && named_type_argument_node_text(tree, node) == generic_text
      end.not_nil!
      wrapper = tree.resolve(nested.children.last)
      wrapper.kind.named_type_argument?.should be_true
      wrapper.name.should eq(key)
      named_type_argument_node_text(tree, wrapper).ends_with?(": String?").should be_true

      application = applications.find { |node| node.children.includes?(nested.ref) }.not_nil!
      application.children.size.should eq(2)
      outer_call.children.map { |ref| tree.resolve(ref).name }[index].should eq(outer_key)
    end
  end

  it "preserves already-admitted union and grouped values in method parameter types" do
    source = "class Host\n  def accept(value : Box(path: A | B, grouped: (C | D))) : Int32\n    1\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete),
      "status=#{result.status}, issue=#{result.issue.try(&.message)}, range=#{result.issue.try(&.range)}"

    tree = result.tree.not_nil!
    wrappers = tree.nodes.select(&.kind.named_type_argument?)
    wrappers.size.should eq(2)
    values = wrappers.map { |wrapper| tree.resolve(wrapper.children.first) }
    values.map(&.kind.to_s).should eq(["UnionType", "GroupedType"])
  end

  it "preserves named generic argument ownership in IsAPredicate targets" do
    source = "class Host\n  def check(value : Int32)\n    value.is_a?(Box(path: String))\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete),
      "status=#{result.status}, issue=#{result.issue.try(&.message)}"

    parsed_tree = result.tree.not_nil!
    tree = AdamasV2::SyntaxTree.new(
      parsed_tree.revision, parsed_tree.arena_id, parsed_tree.root, parsed_tree.nodes
    )
    tree.node_count.should eq(parsed_tree.node_count)
    tree.nodes.each do |node|
      node.span.validate_for!(tree.revision)
      node.name_span.try(&.validate_for!(tree.revision))
      node.end_span.try(&.validate_for!(tree.revision))
    end

    predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    predicate.children.size.should eq(2)
    named_type_argument_node_text(tree, predicate).should eq("value.is_a?(Box(path: String))")
    receiver = tree.resolve(predicate.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("value")

    generic = tree.resolve(predicate.children.last)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    named_type_argument_node_text(tree, generic).should eq("Box(path: String)")
    generic.children.size.should eq(2)
    base = tree.resolve(generic.children.first)
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    named_type_argument_node_text(tree, base).should eq("Box")

    argument = tree.resolve(generic.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedTypeArgument)
    argument.name.should eq("path")
    named_type_argument_text(tree.revision, argument.name_span.not_nil!).should eq("path")
    named_type_argument_node_text(tree, argument).should eq("path: String")
    argument.children.size.should eq(1)

    value = tree.resolve(argument.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    named_type_argument_node_text(tree, value).should eq("String")
    value.children.size.should eq(1)
    segment = tree.resolve(value.children.first)
    segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    segment.name.should eq("String")
    named_type_argument_node_text(tree, segment).should eq("String")
  end

  it "preserves recursive generic-union ownership through nested named getter arguments" do
    positional_source = "class Host\n  getter field : Box(Box(A | B))\nend\n"
    positional = named_type_argument_parse(positional_source)
    positional.status.should eq(AdamasV2::ParseStatus::Complete), positional.issue.try(&.message)

    named_source = "class Host\n  getter field : Box(inner: Box(value: A | B))\nend\n"
    named = named_type_argument_parse(named_source)
    named.status.should eq(AdamasV2::ParseStatus::Complete),
      "status=#{named.status}, issue=#{named.issue.try(&.message)}, range=#{named.issue.try(&.range)}"
  end

  it "leaves positional GenericType children unchanged" do
    source = "class Host\n  def value : Hash(String, Array(Int32?))\n    1\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    generic = tree.nodes.find do |node|
      node.kind.generic_type? && named_type_argument_node_text(tree, node).starts_with?("Hash(")
    end.not_nil!
    generic.children.size.should eq(3)
    generic.children[1..].each do |ref|
      tree.resolve(ref).kind.named_type_argument?.should be_false
    end
    tree.nodes.count(&.kind.named_type_argument?).should eq(0)
  end

  it "rejects mixed positional and named argument lists in either order" do
    sources = [
      "class Host\n  def value : Box(String, path: Int32)\n    1\n  end\nend\n",
      "class Host\n  def value : Box(path: String, Int32)\n    1\n  end\nend\n",
    ]
    sources.each do |source|
      result = named_type_argument_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      result.tree.should be_nil
    end
  end

  it "rejects duplicate decoded keys, including quoted aliases, and whitespace before colon" do
    sources = [
      "class Host\n  def value : Box(path: String, path: Int32)\n    1\n  end\nend\n",
      "class Host\n  def value : Box(path: String, \"path\": Int32)\n    1\n  end\nend\n",
      "class Host\n  def value : Box(Path: String, \"Path\": Int32)\n    1\n  end\nend\n",
      "class Host\n  def value : Box(path : String)\n    1\n  end\nend\n",
    ]
    sources.each do |source|
      result = named_type_argument_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      result.tree.should be_nil
    end
  end

  it "marks an escaped first generic string key unsupported at its opening quote" do
    escaped = "class Host\n  def value : Box(\"pa\\\\th\": String)\n    1\n  end\nend\n"
    named_type_argument_expect_nonplain_string_unsupported(escaped)
  end

  it "marks an escaped later generic string key unsupported at its opening quote" do
    escaped = "class Host\n  def value : Box(path: String, \"pa\\\\th\": Int32)\n    1\n  end\nend\n"
    named_type_argument_expect_nonplain_string_unsupported(escaped)
  end

  it "marks an interpolated first generic string key unsupported at its opening quote" do
    interpolation_open = "#" + "{"
    interpolated = "class Host\n  def value : Box(\"" + interpolation_open + "path}\": String)\n    1\n  end\nend\n"
    named_type_argument_expect_nonplain_string_unsupported(interpolated)
  end

  it "marks an interpolated later generic string key unsupported at its opening quote" do
    interpolation_open = "#" + "{"
    interpolated = "class Host\n  def value : Box(path: String, \"" + interpolation_open + "path}\": Int32)\n    1\n  end\nend\n"
    named_type_argument_expect_nonplain_string_unsupported(interpolated)
  end

  it "preserves unterminated-string lexical errors before generic type rejection" do
    source = "class Host\n  def value : Box(\"unterminated"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
    issue.message.should eq("Unterminated string literal")
    quote_start = source.index('"').not_nil!.to_i64
    issue.range.start_byte.should eq(quote_start)
    issue.range.end_byte.should eq(quote_start + 1)
    result.tree.should be_nil
  end

  it "keeps direct named GenericApplication syntax outside this consumer slice" do
    source = "class Host\n  def value\n    Box(path: String).new\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.issue.not_nil!.message.should eq("named GenericApplication arguments are outside this parser slice")
    result.tree.should be_nil
  end

  it "rejects forged key names and source spans" do
    source = "class Host\n  def value : Box(path: String)\n    1\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.named_type_argument?).not_nil!
    key_span = wrapper.name_span.not_nil!

    changed_name = named_type_argument_clone(wrapper, "renamed", key_span, wrapper.children, wrapper.span)
    error = expect_raises(ArgumentError) { named_type_argument_replace(tree, changed_name) }
    error.message.not_nil!.should contain("NamedTypeArgument requires")

    clipped_key = AdamasV2::SourceSpan.new(tree.revision, key_span.start_byte, key_span.end_byte - 1)
    changed_span = named_type_argument_clone(wrapper, wrapper.name, clipped_key, wrapper.children, wrapper.span)
    error = expect_raises(ArgumentError) { named_type_argument_replace(tree, changed_span) }
    error.message.not_nil!.should contain("NamedTypeArgument requires")
  end

  it "rejects source-backed keyword and underscore tokens while allowing quoted spellings" do
    quoted = named_type_argument_parse("class Host\n  def value : Box(\"if\": String, \"_\": Int32)\n    1\n  end\nend\n")
    quoted.status.should eq(AdamasV2::ParseStatus::Complete), quoted.issue.try(&.message)
    quoted_tree = quoted.tree.not_nil!
    quoted_wrappers = quoted_tree.nodes.select(&.kind.named_type_argument?)
    quoted_wrappers.map(&.name).should eq(["if", "_"])

    [{"aa", "if"}].each do |original_name, replacement_name|
      source = "class Host\n  def value : Box(#{original_name}: String)\n    1\n  end\nend\n"
      parsed = named_type_argument_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      wrapper = tree.nodes.find(&.kind.named_type_argument?).not_nil!
      changed_source = source.sub("#{original_name}:", "#{replacement_name}:")
      error = expect_raises(ArgumentError) do
        named_type_argument_copy_to_source(tree, changed_source, wrapper.name_span.not_nil!.start_byte, replacement_name)
      end
      error.message.not_nil!.should contain("NamedTypeArgument requires")
    end

    source = "class Host\n  def value : Box(x: String)\n    1\n  end\nend\n"
    parsed = named_type_argument_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.named_type_argument?).not_nil!
    changed_source = source.sub("x:", "_:")
    error = expect_raises(ArgumentError) do
      named_type_argument_copy_to_source(tree, changed_source, wrapper.name_span.not_nil!.start_byte, "_")
    end
    error.message.not_nil!.should contain("NamedTypeArgument requires")
  end

  it "rejects a named type wrapper whose value child is swapped to another type slot" do
    source = "class Host\n  def value : Box(path: String, mode: Int32)\n    1\n  end\nend\n"
    result = named_type_argument_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrappers = tree.nodes.select(&.kind.named_type_argument?)
    path, mode = wrappers
    swapped = named_type_argument_clone(mode, mode.name, mode.name_span, path.children, mode.span)
    error = expect_raises(ArgumentError) { named_type_argument_replace(tree, swapped) }
    error.message.not_nil!.should eq("syntax child span must be contained in its parent")
  end

  it "rejects a wrapper that has no GenericType argument owner" do
    error = expect_raises(ArgumentError) { named_type_argument_orphan_tree }
    error.message.not_nil!.should contain("NamedTypeArgument requires a direct non-base GenericType argument owner")
  end
end
