require "../spec_helper"

private COMPOSITIONAL_TYPE_SHAPE_ENVELOPE = "Envelope(path: String?, payload: Array((Int32 | Symbol)))?"

private def compositional_type_shape_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "compositional-type-shape",
      "mem://compositional-type-shape/#{label}",
      "root"
    ),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def compositional_type_shape_complete(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree}
  revision, result = compositional_type_shape_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  tree.nodes.each { |node| node.span.validate_for!(revision) }
  {revision, tree}
end

private def compositional_type_shape_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def compositional_type_shape_clone_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
  name : String?,
  name_span : AdamasV2::SourceSpan?,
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

private def compositional_type_shape_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def compositional_type_shape_replace_many(
  tree : AdamasV2::SyntaxTree,
  replacements : Array(AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    replacements.find { |replacement| replacement.ref == node.ref } || node
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def compositional_type_shape_subtree_nodes(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  nodes = [node]
  node.children.each do |child|
    nodes.concat(compositional_type_shape_subtree_nodes(tree, tree.resolve(child)))
  end
  nodes
end

private def compositional_type_shape_clip_subtree(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  finish_byte : Int64,
) : Array(AdamasV2::SyntaxNode)
  compositional_type_shape_subtree_nodes(tree, node).map do |member|
    span_end = member.span.end_byte > finish_byte ? finish_byte : member.span.end_byte
    span = if span_end == member.span.end_byte
             member.span
           else
             AdamasV2::SourceSpan.new(tree.revision, member.span.start_byte, span_end)
           end
    name_span = member.name_span.try do |original|
      name_end = original.end_byte > finish_byte ? finish_byte : original.end_byte
      if name_end == original.end_byte
        original
      else
        AdamasV2::SourceSpan.new(tree.revision, original.start_byte, name_end)
      end
    end
    name = if member.name && member.name_span && name_span != member.name_span
             compositional_type_shape_text(tree.revision, name_span.not_nil!)
           else
             member.name
           end
    compositional_type_shape_clone_node(member, span, member.children, name, name_span)
  end
end

private def compositional_type_shape_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  byte_delta : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(
    revision,
    span.start_byte + byte_delta,
    span.end_byte + byte_delta
  )
end

private def compositional_type_shape_rebase_node(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef,
  children : Array(AdamasV2::NodeRef),
  revision : AdamasV2::SourceRevision,
  byte_delta : Int64,
) : AdamasV2::SyntaxNode
  parameters = node.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(
      parameter.name,
      compositional_type_shape_shift_span(parameter.name_span, revision, byte_delta)
    )
  end
  AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    compositional_type_shape_shift_span(node.span, revision, byte_delta),
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span.try { |span| compositional_type_shape_shift_span(span, revision, byte_delta) },
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span.try { |span| compositional_type_shape_shift_span(span, revision, byte_delta) },
    node.integer_literal,
    parameters,
    node.header_span.try { |span| compositional_type_shape_shift_span(span, revision, byte_delta) }
  )
end

private def compositional_type_shape_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "compositional-type-shape-rebase-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| refs[child.index.to_i32] }
    ref = refs[node.ref.index.to_i32]
    compositional_type_shape_rebase_node(node, ref, children, revision, 0_i64)
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def compositional_type_shape_type_fragment(
  tree : AdamasV2::SyntaxTree,
  type_root : AdamasV2::SyntaxNode,
  label : String,
) : AdamasV2::SyntaxTree
  subtree = compositional_type_shape_subtree_nodes(tree, type_root).sort_by(&.ref.index)
  arena = AdamasV2::ArenaId.create(tree.revision, "compositional-type-shape-fragment-#{label}")
  refs = {} of AdamasV2::NodeRef => AdamasV2::NodeRef
  subtree.each_with_index do |node, index|
    refs[node.ref] = AdamasV2::NodeRef.new(arena, index.to_i64)
  end
  nodes = subtree.map do |node|
    children = node.children.map { |child| refs[child] }
    compositional_type_shape_rebase_node(node, refs[node.ref], children, tree.revision, 0_i64)
  end
  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[type_root.ref], nodes)
end

describe "recursive type public-tree shape" do
  it "authenticates fixed-array element and size roles, brackets, and type ownership" do
    source = "def fixed(value : UInt8[128]) : Int32\n  128\nend\n"
    revision, tree = compositional_type_shape_complete(source, "fixed-array-source-shape")
    array_type = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_shape_text(revision, node.span) == "UInt8[128]"
    end.not_nil!
    array_type.children.size.should eq(2)

    element_type = tree.resolve(array_type.children[0])
    element_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    compositional_type_shape_text(revision, element_type.span).should eq("UInt8")
    size = tree.resolve(array_type.children[1])
    size.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    size.value.should eq("128")
    size.kind.common_type_root?.should be_false
    compositional_type_shape_text(revision, size.span).should eq("128")

    swapped = compositional_type_shape_clone_node(
      array_type,
      array_type.span,
      [array_type.children[1], array_type.children[0]],
      array_type.name,
      array_type.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, swapped) }

    body_literal = tree.nodes.find do |node|
      node.kind.number_literal? && compositional_type_shape_text(revision, node.span) == "128" &&
        node.ref != size.ref
    end.not_nil!
    foreign_size = compositional_type_shape_clone_node(
      array_type,
      array_type.span,
      [array_type.children[0], body_literal.ref],
      array_type.name,
      array_type.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, foreign_size) }

    clipped = compositional_type_shape_clone_node(
      array_type,
      AdamasV2::SourceSpan.new(revision, array_type.span.start_byte, array_type.span.end_byte - 1),
      array_type.children,
      array_type.name,
      array_type.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, clipped) }

    changed_delimiters = source.sub("UInt8[128]", "UInt8(128)")
    changed_delimiters.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      compositional_type_shape_rebase_tree(tree, "fixed-array-foreign-delimiters", changed_delimiters)
    end

    changed_size = source.sub("UInt8[128]", "UInt8[129]")
    changed_size.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      compositional_type_shape_rebase_tree(tree, "fixed-array-forged-size", changed_size)
    end

    expect_raises(ArgumentError) do
      compositional_type_shape_type_fragment(tree, array_type, "fixed-array-detached-root")
    end

    path_size_source = "def fixed(value : UInt8[Count]) : Int32\n  1\nend\n"
    path_size_revision, path_size_tree = compositional_type_shape_complete(
      path_size_source,
      "fixed-array-path-size-source-shape"
    )
    path_sized_type = path_size_tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_shape_text(path_size_revision, node.span) == "UInt8[Count]"
    end.not_nil!
    path_sized_type.children.size.should eq(2)
    path_element = path_size_tree.resolve(path_sized_type.children[0])
    path_size = path_size_tree.resolve(path_sized_type.children[1])
    path_element.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    path_size.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    compositional_type_shape_text(path_size_revision, path_element.span).should eq("UInt8")
    compositional_type_shape_text(path_size_revision, path_size.span).should eq("Count")

    swapped_paths = compositional_type_shape_clone_node(
      path_sized_type,
      path_sized_type.span,
      [path_size.ref, path_element.ref],
      path_sized_type.name,
      path_sized_type.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(path_size_tree, swapped_paths) }
  end

  it "rejects recursive GenericType children in the wrong slot or kind" do
    source = "def compose(value : Array(Int32?)) : Int32\n  1\nend\n"
    _revision, tree = compositional_type_shape_complete(source, "generic-child-controls")
    generic = tree.nodes.find do |node|
      node.kind.to_s == "GenericType" && compositional_type_shape_text(tree.revision, node.span) == "Array(Int32?)"
    end.not_nil!
    generic.children.size.should eq(2)
    tree.resolve(generic.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)

    swapped = compositional_type_shape_clone_node(
      generic,
      generic.span,
      [generic.children.last, generic.children.first],
      generic.name,
      generic.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, swapped) }

    base = tree.resolve(generic.children.first)
    wrong_kind = compositional_type_shape_clone_node(
      generic,
      generic.span,
      [generic.children.first, base.children.first],
      generic.name,
      generic.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, wrong_kind) }
  end

  it "authenticates tuple type delimiters, ordered type children, and recursive ownership" do
    source = "def pair(value : {Int32, String}) : Int32\n  1\nend\n"
    revision, tree = compositional_type_shape_complete(source, "tuple-type-source-shape")
    tuple = tree.nodes.find do |node|
      node.kind.to_s == "TupleType" && compositional_type_shape_text(revision, node.span) == "{Int32, String}"
    end.not_nil!
    tuple.span.validate_for!(revision)
    tuple.children.map do |ref|
      compositional_type_shape_text(revision, tree.resolve(ref).span)
    end.should eq(["Int32", "String"])
    tuple.children.each { |ref| tree.resolve(ref).kind.should eq(AdamasV2::SyntaxNodeKind::Path) }

    unchanged = compositional_type_shape_rebase_tree(tree, "tuple-type-identity-control", source)
    unchanged_tuple = unchanged.nodes.find { |node| node.ref.index == tuple.ref.index }.not_nil!
    compositional_type_shape_text(unchanged.revision, unchanged_tuple.span).should eq("{Int32, String}")

    spaced_source = "def pair(value : {Int32 , String}) : Int32\n  1\nend\n"
    _spaced_revision, spaced_tree = compositional_type_shape_complete(spaced_source, "tuple-space-before-comma-control")
    spaced_tuple = spaced_tree.nodes.find do |node|
      node.kind.to_s == "TupleType" && compositional_type_shape_text(spaced_tree.revision, node.span) == "{Int32 , String}"
    end.not_nil!
    spaced_control = compositional_type_shape_rebase_tree(
      spaced_tree,
      "tuple-space-before-comma-identity-control",
      spaced_source
    )
    spaced_control.nodes.find { |node| node.ref.index == spaced_tuple.ref.index }.not_nil!

    newline_before_comma = spaced_source.sub("Int32 ,", "Int32\n,")
    newline_before_comma.bytesize.should eq(spaced_source.bytesize)
    expect_raises(ArgumentError) do
      compositional_type_shape_rebase_tree(
        spaced_tree,
        "tuple-newline-before-comma-forgery",
        newline_before_comma
      )
    end

    swapped = compositional_type_shape_clone_node(
      tuple,
      tuple.span,
      [tuple.children.last, tuple.children.first],
      tuple.name,
      tuple.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, swapped) }

    literal = tree.nodes.find { |node| node.kind.to_s == "NumberLiteral" }.not_nil!
    wrong_child = compositional_type_shape_clone_node(
      tuple,
      tuple.span,
      [tuple.children.first, literal.ref],
      tuple.name,
      tuple.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, wrong_child) }

    clipped = compositional_type_shape_clone_node(
      tuple,
      AdamasV2::SourceSpan.new(revision, tuple.span.start_byte + 1, tuple.span.end_byte),
      tuple.children,
      tuple.name,
      tuple.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, clipped) }

    changed_delimiters = source.sub("{Int32, String}", "(Int32, String)")
    changed_delimiters.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      compositional_type_shape_rebase_tree(tree, "tuple-type-delimiter-forgery", changed_delimiters)
    end
  end

  it "replays bound TypeOf operands through common and fixed-array types in method and Proc bodies" do
    cases = [
      {
        "nominal-typeof-tuple-binding",
        "class TupleTypeBindingOwner\n  def nominal(seed : Int32) : Int32\n    pair : {typeof(seed), Int32}\n    1\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::TupleType,
        "{typeof(seed), Int32}",
        "seed",
        "Typed local binding: implicit Call for bound local seed must be a Var",
      },
      {
        "proc-typeof-tuple-binding",
        "class TupleTypeBindingOwner\n  def captured(seed : Int32)\n    -> do\n      pair : {typeof(seed), Int32}\n      1\n    end\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::TupleType,
        "{typeof(seed), Int32}",
        "seed",
        "Proc body binding: implicit Call for bound local seed must be a Var",
      },
      {
        "nominal-typeof-static-array-binding",
        "class StaticArrayTypeBindingOwner\n  def nominal(seed : Int32) : Int32\n    buffer : UInt8[typeof(seed)]\n    1\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::StaticArrayType,
        "UInt8[typeof(seed)]",
        "seed",
        "Typed local binding: implicit Call for bound local seed must be a Var",
      },
      {
        "proc-typeof-static-array-binding",
        "class StaticArrayTypeBindingOwner\n  def captured(seed : Int32)\n    -> do\n      buffer : UInt8[typeof(seed)]\n      1\n    end\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::StaticArrayType,
        "UInt8[typeof(seed)]",
        "seed",
        "Proc body binding: implicit Call for bound local seed must be a Var",
      },
      {
        "nominal-typeof-named-splat-binding",
        "class MethodSplatBindingOwner\n  def nominal(*rest : Int32) : Int32\n    buffer : UInt8[typeof(rest)]\n    1\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::StaticArrayType,
        "UInt8[typeof(rest)]",
        "rest",
        "Typed local binding: implicit Call for bound local rest must be a Var",
      },
      {
        "proc-typeof-named-splat-binding",
        "class MethodSplatBindingOwner\n  def captured(*rest : Int32)\n    -> do\n      buffer : UInt8[typeof(rest)]\n      1\n    end\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::StaticArrayType,
        "UInt8[typeof(rest)]",
        "rest",
        "Proc body binding: implicit Call for bound local rest must be a Var",
      },
    ]

    cases.each do |label, source, owner_kind, owner_text, bound_local_name, expected_binding_error|
      revision, tree = compositional_type_shape_complete(source, label)
      owner = tree.nodes.find do |node|
        node.kind == owner_kind && compositional_type_shape_text(revision, node.span) == owner_text
      end.not_nil!
      typeof_node = tree.nodes.find do |node|
        node.kind == AdamasV2::SyntaxNodeKind::TypeOf && owner.children.includes?(node.ref)
      end.not_nil!
      typeof_node.children.size.should eq(1)
      operand = tree.resolve(typeof_node.children.first)
      operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      compositional_type_shape_text(revision, operand.span).should eq(bound_local_name)

      unchanged = compositional_type_shape_rebase_tree(tree, "#{label}-identity-control", source)
      unchanged_typeof = unchanged.nodes.find { |node| node.ref.index == typeof_node.ref.index }.not_nil!
      unchanged.resolve(unchanged_typeof.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)

      implicit_call = AdamasV2::SyntaxNode.new(
        operand.ref,
        AdamasV2::SyntaxNodeKind::Call,
        operand.span,
        bound_local_name,
        nil,
        Array(AdamasV2::NodeRef).new,
        AdamasV2::CallForm::Implicit,
        operand.span
      )
      error = expect_raises(ArgumentError) do
        compositional_type_shape_replace(tree, implicit_call)
      end
      error.message.not_nil!.should eq(expected_binding_error)
    end
  end

  it "authenticates nested generic source after rebasing a declaration tree" do
    source = "def compose(value : Outer(\n  # Array(Int32)\n  Array(Int32))) : Int32\n  1\nend\n"
    _revision, tree = compositional_type_shape_complete(source, "nested-generic-source")
    generic = tree.nodes.find do |node|
      node.kind.to_s == "GenericType" && compositional_type_shape_text(tree.revision, node.span) == "Array(Int32)"
    end.not_nil!

    control = compositional_type_shape_rebase_tree(tree, "nested-generic-control", source)
    control_generic = control.nodes.find { |node| node.ref.index == generic.ref.index }.not_nil!
    compositional_type_shape_text(control.revision, control_generic.span).should eq("Array(Int32)")

    decoy_start = source.index("Array(Int32)").not_nil!
    actual_start = source.rindex("Array(Int32)").not_nil!
    byte_delta = (decoy_start - actual_start).to_i64
    moved_subtree = compositional_type_shape_subtree_nodes(control, control_generic).map do |node|
      compositional_type_shape_rebase_node(
        node,
        node.ref,
        node.children,
        control.revision,
        byte_delta
      )
    end
    outer = control.nodes.find do |node|
      node.kind.to_s == "GenericType" && compositional_type_shape_text(control.revision, node.span).starts_with?("Outer(")
    end.not_nil!
    moved_generic = moved_subtree.find { |node| node.ref == control_generic.ref }.not_nil!
    moved_generic.span.start_byte.should be >= outer.span.start_byte
    moved_generic.span.end_byte.should be <= outer.span.end_byte
    moved_subtree.each do |node|
      node.children.should eq(control.resolve(node.ref).children)
    end

    expect_raises(ArgumentError) do
      compositional_type_shape_replace_many(control, moved_subtree)
    end
  end

  it "rejects rebased hash trees when the authored of or arrow marker changes" do
    source = "class RecursiveHashOwner\n  def values\n    {} of Hash(String, Symbol) => Array(Tuple(Int32, Int32))?\n  end\nend\n"
    _revision, tree = compositional_type_shape_complete(source, "hash-source-markers")

    unchanged = compositional_type_shape_rebase_tree(tree, "hash-source-control", source)
    unchanged.nodes.find { |node| node.kind.to_s == "HashLiteral" }.should_not be_nil

    {
      {" of Hash", " xx Hash", "hash-of-marker"},
      {" => ", " == ", "hash-arrow-marker"},
    }.each do |original, replacement, label|
      mutated_source = source.sub(original, replacement)
      mutated_source.bytesize.should eq(source.bytesize)
      expect_raises(ArgumentError) do
        compositional_type_shape_rebase_tree(tree, label, mutated_source)
      end
    end
  end

  it "authenticates named generic argument names and colon spans against their source" do
    source = "def compose(value : #{COMPOSITIONAL_TYPE_SHAPE_ENVELOPE}) : Int32\n  1\nend\n"
    revision, tree = compositional_type_shape_complete(source, "named-argument-controls")
    named = tree.nodes.find do |node|
      node.kind.to_s == "NamedTypeArgument" && node.name == "path"
    end.not_nil!
    named.name_span.should_not be_nil
    named.children.size.should eq(1)
    compositional_type_shape_text(revision, tree.resolve(named.children.first).span).should eq("String?")

    wrong_name = compositional_type_shape_clone_node(
      named,
      named.span,
      named.children,
      "payload",
      named.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, wrong_name) }

    name_start = source.index("path:").not_nil!
    colon_start = name_start + "path".bytesize
    colon_span = AdamasV2::SourceSpan.new(revision, colon_start.to_i64, (colon_start + 1).to_i64)
    wrong_colon = compositional_type_shape_clone_node(
      named,
      named.span,
      named.children,
      named.name,
      colon_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(tree, wrong_colon) }
  end

  it "checks array and hash marker geometry with recursive type children" do
    array_source = "class RecursiveArrayOwner\n  def values\n    [] of Array(Hash(String, Symbol)?)?\n  end\nend\n"
    array_revision, array_tree = compositional_type_shape_complete(array_source, "recursive-array-geometry")
    array = array_tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
    compositional_type_shape_text(array_revision, array.span).should eq("[] of Array(Hash(String, Symbol)?)?")
    array.children.size.should eq(1)
    array_type = array_tree.resolve(array.children.first)
    array_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    array_tree.resolve(array_type.children.first).kind.to_s.should eq("GenericType")

    shifted_array = compositional_type_shape_clone_node(
      array,
      AdamasV2::SourceSpan.new(array_revision, array.span.start_byte + 1, array.span.end_byte),
      array.children,
      array.name,
      array.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(array_tree, shifted_array) }

    clipped_array = compositional_type_shape_clone_node(
      array,
      AdamasV2::SourceSpan.new(array_revision, array.span.start_byte, array.span.end_byte - 1),
      array.children,
      array.name,
      array.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(array_tree, clipped_array) }

    hash_source = "class RecursiveHashOwner\n  def values\n    {} of Hash(String, Symbol) => Array(Tuple(Int32, Int32))?\n  end\nend\n"
    hash_revision, hash_tree = compositional_type_shape_complete(hash_source, "recursive-hash-geometry")
    hash = hash_tree.nodes.find { |node| node.kind.to_s == "HashLiteral" }.not_nil!
    compositional_type_shape_text(hash_revision, hash.span).should eq("{} of Hash(String, Symbol) => Array(Tuple(Int32, Int32))?")
    hash.children.size.should eq(2)
    hash_tree.resolve(hash.children.first).kind.to_s.should eq("GenericType")
    hash_tree.resolve(hash.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)

    reordered_hash = compositional_type_shape_clone_node(
      hash,
      hash.span,
      [hash.children.last, hash.children.first],
      hash.name,
      hash.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(hash_tree, reordered_hash) }

    shifted_hash = compositional_type_shape_clone_node(
      hash,
      AdamasV2::SourceSpan.new(hash_revision, hash.span.start_byte + 1, hash.span.end_byte),
      hash.children,
      hash.name,
      hash.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(hash_tree, shifted_hash) }

    arrow_start = hash_source.index("=>").not_nil!
    clipped_at_arrow = compositional_type_shape_clone_node(
      hash,
      AdamasV2::SourceSpan.new(hash_revision, hash.span.start_byte, (arrow_start + 2).to_i64),
      hash.children,
      hash.name,
      hash.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(hash_tree, clipped_at_arrow) }

    clipped_hash = compositional_type_shape_clone_node(
      hash,
      AdamasV2::SourceSpan.new(hash_revision, hash.span.start_byte, hash.span.end_byte - 1),
      hash.children,
      hash.name,
      hash.name_span
    )
    expect_raises(ArgumentError) { compositional_type_shape_replace(hash_tree, clipped_hash) }
  end

  it "rejects recursive literal type spans clipped before a path suffix" do
    array_source = "[] of Int32 | StringSuffix\n"
    array_revision, array_tree = compositional_type_shape_complete(array_source, "union-suffix-boundary")
    array_control = compositional_type_shape_rebase_tree(array_tree, "union-suffix-control", array_source)
    array_control.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.should_not be_nil

    array = array_tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
    union = array_tree.resolve(array.children.first)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    suffix_path = array_tree.resolve(union.children.last)
    compositional_type_shape_text(array_revision, suffix_path.span).should eq("StringSuffix")
    clipped_union_end = suffix_path.span.start_byte + "String".bytesize.to_i64
    clipped_path_subtree = compositional_type_shape_clip_subtree(array_tree, suffix_path, clipped_union_end)
    clipped_path = clipped_path_subtree.find { |node| node.ref == suffix_path.ref }.not_nil!
    clipped_union = compositional_type_shape_clone_node(
      union,
      AdamasV2::SourceSpan.new(array_revision, union.span.start_byte, clipped_union_end),
      union.children,
      union.name,
      union.name_span
    )
    clipped_array = compositional_type_shape_clone_node(
      array,
      AdamasV2::SourceSpan.new(array_revision, array.span.start_byte, clipped_union_end),
      array.children,
      array.name,
      array.name_span
    )
    compositional_type_shape_text(array_revision, clipped_path.span).should eq("String")
    clipped_path_subtree.each do |replacement|
      replacement.children.should eq(array_tree.resolve(replacement.ref).children)
    end
    expect_raises(ArgumentError) do
      compositional_type_shape_replace_many(array_tree, clipped_path_subtree + [clipped_union, clipped_array])
    end

    hash_source = "{} of Key => ValueSuffix\n"
    hash_revision, hash_tree = compositional_type_shape_complete(hash_source, "hash-value-suffix-boundary")
    hash_control = compositional_type_shape_rebase_tree(hash_tree, "hash-value-suffix-control", hash_source)
    hash_control.nodes.find { |node| node.kind.to_s == "HashLiteral" }.should_not be_nil

    hash = hash_tree.nodes.find { |node| node.kind.to_s == "HashLiteral" }.not_nil!
    value = hash_tree.resolve(hash.children.last)
    compositional_type_shape_text(hash_revision, value.span).should eq("ValueSuffix")
    clipped_hash_end = value.span.start_byte + "Value".bytesize.to_i64
    clipped_value_subtree = compositional_type_shape_clip_subtree(hash_tree, value, clipped_hash_end)
    clipped_value = clipped_value_subtree.find { |node| node.ref == value.ref }.not_nil!
    clipped_hash = compositional_type_shape_clone_node(
      hash,
      AdamasV2::SourceSpan.new(hash_revision, hash.span.start_byte, clipped_hash_end),
      hash.children,
      hash.name,
      hash.name_span
    )
    compositional_type_shape_text(hash_revision, clipped_value.span).should eq("Value")
    clipped_value_subtree.each do |replacement|
      replacement.children.should eq(hash_tree.resolve(replacement.ref).children)
    end
    expect_raises(ArgumentError) do
      compositional_type_shape_replace_many(hash_tree, clipped_value_subtree + [clipped_hash])
    end
  end

  it "preserves Path fragments but requires owners for recursive type roots" do
    {
      {"path-root", "def compose(value : Int32) : Bool\n  true\nend\n", "Int32", "Path", true},
      {"nilable-path-root", "def compose(value : Int32?) : Bool\n  true\nend\n", "Int32?", "NilableType", true},
      {"generic-root", "class Box\n  def compose(value : Array(Int32))\n    value\n  end\nend\n", "Array(Int32)", "GenericType", false},
      {"grouped-root", "def compose(value : (Int32 | String)) : Bool\n  true\nend\n", "(Int32 | String)", "GroupedType", false},
      {"union-root", "def compose(value : Int32 | String) : Bool\n  true\nend\n", "Int32 | String", "UnionType", false},
      {"nilable-generic-root", "class Box\n  def compose(value : Array(Int32)?)\n    value\n  end\nend\n", "Array(Int32)?", "NilableType", false},
      {"tuple-root", "def compose(value : {Int32, String}) : Bool\n  true\nend\n", "{Int32, String}", "TupleType", false},
    }.each do |label, source, type_text, kind_name, root_admitted|
      revision, donor = compositional_type_shape_complete(source, "fragment-#{label}")
      type_root = donor.nodes.find do |node|
        node.kind.to_s == kind_name && compositional_type_shape_text(revision, node.span) == type_text
      end.not_nil!
      type_root.span.validate_for!(revision)

      if root_admitted
        fragment = compositional_type_shape_type_fragment(donor, type_root, label)
        fragment.revision.id.should eq(revision.id)
        fragment.resolve(fragment.root).kind.to_s.should eq(kind_name)
        compositional_type_shape_text(revision, fragment.resolve(fragment.root).span).should eq(type_text)
      else
        expect_raises(ArgumentError) do
          compositional_type_shape_type_fragment(donor, type_root, label)
        end
      end
    end
  end
end
