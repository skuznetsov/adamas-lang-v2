require "../spec_helper"

private def property_nominal_member_guard_parse(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("property-nominal-member-guard", "mem://property-nominal-guard/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

private def property_nominal_member_guard_property_call(tree : AdamasV2::SyntaxTree, last : Bool = false) : AdamasV2::SyntaxNode
  calls = tree.nodes.select do |node|
    node.kind.call? && node.name == "property" && node.call_form.try(&.nominal_property?) == true
  end
  (last ? calls.last? : calls.first?).not_nil!
end

private def property_nominal_member_guard_target(tree : AdamasV2::SyntaxTree, call : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  argument = tree.resolve(call.children.first)
  target_ref = if argument.kind.assign? || argument.kind.type_declaration?
                 argument.children.first
               else
                 argument.ref
               end
  tree.resolve(target_ref)
end

private def property_nominal_member_guard_rehome_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def property_nominal_member_guard_clone_revision_parts(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  label : String,
) : Tuple(AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  arena = AdamasV2::ArenaId.create(revision, "property-gap-guard-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      property_nominal_member_guard_rehome_span(node.span, revision),
      node.name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
      node.call_form,
      node.name_span.try { |span| property_nominal_member_guard_rehome_span(span, revision) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| property_nominal_member_guard_rehome_span(span, revision) },
      node.integer_literal
    )
  end
  {arena, refs[tree.root.index.to_i32], nodes}
end

private def property_nominal_member_guard_rejects_source_gap_clone(
  base : String,
  mutated : String,
  label : String,
) : Nil
  base_tree = property_nominal_member_guard_parse(base, "#{label}-base")
  property_call = property_nominal_member_guard_property_call(base_tree)
  property_call.children.size.should eq(1)
  argument = base_tree.resolve(property_call.children.first)
  argument.kind.should eq(
    base.includes?(" : ") ? AdamasV2::SyntaxNodeKind::TypeDeclaration : AdamasV2::SyntaxNodeKind::Assign
  )
  mutated.bytesize.should eq(base.bytesize)

  revision = AdamasV2::SourceRevision.capture(base_tree.revision.unit, mutated.to_slice)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should_not eq(AdamasV2::ParseStatus::Complete)
  parsed.tree.should be_nil

  arena, root, nodes = property_nominal_member_guard_clone_revision_parts(base_tree, revision, label)
  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
  end
  error.message.not_nil!.should eq("Property source gaps must contain horizontal whitespace only")
end

private def property_nominal_member_guard_accepts_horizontal_clone(source : String, label : String) : Nil
  tree = property_nominal_member_guard_parse(source, "#{label}-parse")
  call = property_nominal_member_guard_property_call(tree)
  call.children.size.should eq(1)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena, root, nodes = property_nominal_member_guard_clone_revision_parts(tree, revision, label)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def property_nominal_member_guard_copy_subtree(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  revision : AdamasV2::SourceRevision,
  label : String,
) : AdamasV2::SyntaxTree
  original = tree.nodes
  reachable = Array(Bool).new(original.size, false)
  pending = [root.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if reachable[index]

    reachable[index] = true
    original[index].children.each { |child| pending << child.index.to_i32 }
  end

  arena = AdamasV2::ArenaId.create(revision, "property-guard-#{label}")
  nodes = [] of AdamasV2::SyntaxNode
  remapped = Hash(Int32, AdamasV2::NodeRef).new
  original.each_with_index do |node, index|
    next unless reachable[index]

    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    children = node.children.map { |child| remapped[child.index.to_i32] }
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      property_nominal_member_guard_rehome_span(node.span, revision),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| property_nominal_member_guard_rehome_span(span, revision) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| property_nominal_member_guard_rehome_span(span, revision) },
      node.integer_literal
    )
    remapped[index.to_i32] = ref
  end

  AdamasV2::SyntaxTree.new(revision, arena, remapped[root.index.to_i32], nodes)
end

private def property_nominal_member_guard_copy_with_generic_replacement(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  replaced_ref : AdamasV2::NodeRef,
  replacement : String,
  nilable : Bool,
  label : String,
) : AdamasV2::SyntaxTree
  replaced = tree.resolve(replaced_ref)
  old_start = replaced.span.start_byte
  old_end = replaced.span.end_byte
  original = String.new(tree.revision.bytes)
  source = original.byte_slice(0, old_start.to_i) + replacement + original.byte_slice(old_end.to_i, original.bytesize - old_end.to_i)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "property-guard-#{label}")
  nodes = [] of AdamasV2::SyntaxNode
  cloned_root = property_nominal_member_guard_clone_with_generic_replacement(
    tree, root, replaced_ref, replacement, nilable, old_start, old_end, revision, arena, nodes
  )
  AdamasV2::SyntaxTree.new(revision, arena, cloned_root, nodes)
end

private def property_nominal_member_guard_clone_with_generic_replacement(
  tree : AdamasV2::SyntaxTree,
  source_ref : AdamasV2::NodeRef,
  replaced_ref : AdamasV2::NodeRef,
  replacement : String,
  nilable : Bool,
  old_start : Int64,
  old_end : Int64,
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
) : AdamasV2::NodeRef
  if source_ref == replaced_ref
    start = old_start
    generic_end = start + "Array(Int32)".bytesize.to_i64
    replacement_end = start + replacement.bytesize.to_i64
    raise "guard replacement must be Array(Int32) with an optional nilable suffix" unless replacement == "Array(Int32)" || replacement == "Array(Int32)?"
    source_span = ->(first : Int64, last : Int64) { AdamasV2::SourceSpan.new(revision, first, last) }

    array_segment = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      array_segment, AdamasV2::SyntaxNodeKind::PathSegment,
      source_span.call(start, start + "Array".bytesize.to_i64), "Array", nil, [] of AdamasV2::NodeRef
    )
    array_path = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      array_path, AdamasV2::SyntaxNodeKind::Path,
      source_span.call(start, start + "Array".bytesize.to_i64), nil, nil, [array_segment]
    )
    argument_start = start + "Array(".bytesize.to_i64
    argument_segment = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      argument_segment, AdamasV2::SyntaxNodeKind::PathSegment,
      source_span.call(argument_start, argument_start + "Int32".bytesize.to_i64), "Int32", nil, [] of AdamasV2::NodeRef
    )
    argument_path = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      argument_path, AdamasV2::SyntaxNodeKind::Path,
      source_span.call(argument_start, argument_start + "Int32".bytesize.to_i64), nil, nil, [argument_segment]
    )
    generic = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      generic, AdamasV2::SyntaxNodeKind::GenericType,
      source_span.call(start, generic_end), nil, nil, [array_path, argument_path]
    )
    return generic unless nilable

    wrapped = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      wrapped, AdamasV2::SyntaxNodeKind::NilableType,
      source_span.call(start, replacement_end), nil, nil, [generic]
    )
    return wrapped
  end

  source = tree.resolve(source_ref)
  children = source.children.map do |child|
    property_nominal_member_guard_clone_with_generic_replacement(
      tree, child, replaced_ref, replacement, nilable, old_start, old_end, revision, arena, nodes
    )
  end
  delta = replacement.bytesize.to_i64 - (old_end - old_start)
  remap_offset = ->(offset : Int64) { offset >= old_end ? offset + delta : offset }
  remapped_span = AdamasV2::SourceSpan.new(
    revision, remap_offset.call(source.span.start_byte), remap_offset.call(source.span.end_byte)
  )
  ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    source.kind,
    remapped_span,
    source.name,
    source.value,
    children,
    source.call_form,
    source.name_span.try do |span|
      AdamasV2::SourceSpan.new(revision, remap_offset.call(span.start_byte), remap_offset.call(span.end_byte))
    end,
    source.path_is_absolute,
    source.is_struct,
    source.is_abstract,
    source.visibility,
    source.end_span.try do |span|
      AdamasV2::SourceSpan.new(revision, remap_offset.call(span.start_byte), remap_offset.call(span.end_byte))
    end,
    source.integer_literal
  )
  ref
end

describe "Property nominal ownership guards" do
  describe "Property source gaps remain horizontal in constructor validation" do
    it "rejects a line feed between a typed name and colon" do
      base = "class Box\n  property retries : Int32 = 0\nend\n"
      mutated = base.sub("retries : Int32", "retries\n: Int32")
      property_nominal_member_guard_rejects_source_gap_clone(base, mutated, "typed-before-colon")
    end

    it "rejects a line feed between a typed colon and type" do
      base = "class Box\n  property retries : Int32 = 0\nend\n"
      mutated = base.sub(": Int32", ":\nInt32")
      property_nominal_member_guard_rejects_source_gap_clone(base, mutated, "typed-after-colon")
    end

    it "rejects a comment and line feed before a typed initializer equals" do
      base = "class Box\n  property retries : Int32    = 0\nend\n"
      mutated = base.sub("Int32    = 0", "Int32 #\n = 0")
      property_nominal_member_guard_rejects_source_gap_clone(base, mutated, "typed-comment-before-equals")
    end

    it "rejects a line feed after a typed initializer equals" do
      base = "class Box\n  property retries : Int32 = 0\nend\n"
      mutated = base.sub("= 0", "=\n0")
      property_nominal_member_guard_rejects_source_gap_clone(base, mutated, "typed-after-equals")
    end

    it "rejects a line feed between an untyped name and equals" do
      base = "class Box\n  property retries = 0\nend\n"
      mutated = base.sub("retries = 0", "retries\n= 0")
      property_nominal_member_guard_rejects_source_gap_clone(base, mutated, "untyped-before-equals")
    end

    it "rejects a line feed after an untyped initializer equals" do
      base = "class Box\n  property retries = 0\nend\n"
      mutated = base.sub("= 0", "=\n0")
      property_nominal_member_guard_rejects_source_gap_clone(base, mutated, "untyped-after-equals")
    end

    it "accepts horizontal tabs and spaces around typed delimiters" do
      property_nominal_member_guard_accepts_horizontal_clone(
        "class Box\n  property retries\t:\tInt32\t=\t0\nend\n",
        "typed-horizontal"
      )
    end

    it "accepts horizontal tab gaps around an untyped initializer" do
      property_nominal_member_guard_accepts_horizontal_clone(
        "class Box\n  property retries\t=\t0\nend\n",
        "untyped-horizontal"
      )
    end
  end

  it "rejects Property Vars whose name no longer matches their exact source span" do
    sources = {
      {"class Box\n  property local = false\nend\n", "assigned"},
      {"class Box\n  property local : Bool\nend\n", "typed"},
      {"class Box\n  property local = false\n  property local\nend\n", "bare"},
    }

    sources.each do |source, label|
      tree = property_nominal_member_guard_parse(source, label)
      call = property_nominal_member_guard_property_call(tree, last: label == "bare")
      target = property_nominal_member_guard_target(tree, call)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)

      renamed = AdamasV2::SyntaxNode.new(
        target.ref,
        target.kind,
        target.span,
        "renamed",
        target.value,
        target.children,
        target.call_form,
        target.name_span,
        target.path_is_absolute,
        target.is_struct,
        target.is_abstract,
        target.visibility,
        target.end_span,
        target.integer_literal
      )
      forged_nodes = tree.nodes.map { |node| node.ref == target.ref ? renamed : node }
      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
      end
      error.message.not_nil!.should eq("Var nodes require a nonempty source-matching name and no children/value")
    end
  end

  it "rejects a source-valid Property Call without a final nominal owner" do
    tree = property_nominal_member_guard_parse("class Box\n  property retries = 3\nend\n", "unowned-call")
    call = property_nominal_member_guard_property_call(tree)
    error = expect_raises(ArgumentError) do
      property_nominal_member_guard_copy_subtree(tree, call.ref, tree.revision, "unowned-call")
    end
    error.message.not_nil!.should eq("NominalProperty Call must be a direct nominal member or its exact visibility wrapper")
  end

  it "requires even a non-generic three-child TypeDeclaration to retain its Property owner" do
    tree = property_nominal_member_guard_parse(
      "class Box\n  property retries : Int32 = 3\nend\n", "unowned-default"
    )
    call = property_nominal_member_guard_property_call(tree)
    declaration = tree.resolve(call.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    declaration.children.size.should eq(3)

    error = expect_raises(ArgumentError) do
      property_nominal_member_guard_copy_subtree(tree, declaration.ref, tree.revision, "unowned-default")
    end
    error.message.not_nil!.should eq("three-child TypeDeclaration must be a direct NominalProperty argument")
  end

  it "requires a private or protected Property wrapper to remain a direct nominal member" do
    tree = property_nominal_member_guard_parse(
      "class Box\n  private property cache\nend\n", "unowned-wrapper"
    )
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    error = expect_raises(ArgumentError) do
      property_nominal_member_guard_copy_subtree(tree, wrapper.ref, tree.revision, "unowned-wrapper")
    end
    error.message.not_nil!.should eq("visible NominalProperty wrapper must be a direct NominalBody member")
  end

  it "keeps method-body command Calls ordinary and rejects retagging a visible Property" do
    root_visible_tree = property_nominal_member_guard_parse(
      "private property cache\n", "root-visible-command"
    )
    root_wrapper = root_visible_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    root_call = root_visible_tree.resolve(root_wrapper.children.first)
    root_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root_call.name.should eq("property")
    root_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    root_call.children.size.should eq(1)
    root_operand = root_visible_tree.resolve(root_call.children.first)
    String.new(root_visible_tree.revision.bytes[root_operand.span.start_byte.to_i...root_operand.span.end_byte.to_i]).should eq("cache")

    nominal_parenthesized_tree = property_nominal_member_guard_parse(
      "class Box\n  private property(cache)\nend\n", "nominal-visible-parenthesized-command"
    )
    nominal_parenthesized_wrapper = nominal_parenthesized_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    nominal_parenthesized_call = nominal_parenthesized_tree.resolve(nominal_parenthesized_wrapper.children.first)
    nominal_parenthesized_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    nominal_parenthesized_call.name.should eq("property")
    nominal_parenthesized_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    nominal_parenthesized_call.children.size.should eq(1)
    nominal_parenthesized_operand = nominal_parenthesized_tree.resolve(nominal_parenthesized_call.children.first)
    String.new(nominal_parenthesized_tree.revision.bytes[nominal_parenthesized_operand.span.start_byte.to_i...nominal_parenthesized_operand.span.end_byte.to_i]).should eq("cache")

    nominal_literal_tree = property_nominal_member_guard_parse(
      "class Box\n  private property 1\nend\n", "nominal-visible-literal-command"
    )
    nominal_literal_wrapper = nominal_literal_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    nominal_literal_call = nominal_literal_tree.resolve(nominal_literal_wrapper.children.first)
    nominal_literal_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    nominal_literal_call.name.should eq("property")
    nominal_literal_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    nominal_literal_call.children.size.should eq(1)
    nominal_literal_operand = nominal_literal_tree.resolve(nominal_literal_call.children.first)
    nominal_literal_operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    String.new(nominal_literal_tree.revision.bytes[nominal_literal_operand.span.start_byte.to_i...nominal_literal_operand.span.end_byte.to_i]).should eq("1")

    method_tree = property_nominal_member_guard_parse(
      "class Box\n  def read : Nil\n    property cache\n  end\nend\n", "ordinary-command"
    )
    ordinary = method_tree.nodes.find { |node| node.kind.call? && node.name == "property" }.not_nil!
    ordinary.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    ordinary.children.size.should eq(1)

    method_visible_tree = property_nominal_member_guard_parse(
      "def read : Nil\n  private property cache\nend\n", "method-visible-command"
    )
    method_visible_wrapper = method_visible_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    method_visible_call = method_visible_tree.resolve(method_visible_wrapper.children.first)
    method_visible_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    method_visible_call.name.should eq("property")
    method_visible_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    method_visible_call.children.size.should eq(1)
    method_visible_operand = method_visible_tree.resolve(method_visible_call.children.first)
    String.new(method_visible_tree.revision.bytes[method_visible_operand.span.start_byte.to_i...method_visible_operand.span.end_byte.to_i]).should eq("cache")

    method_nodes = method_tree.nodes.map do |node|
      if node.ref == ordinary.ref
        AdamasV2::SyntaxNode.new(
          node.ref, node.kind, node.span, node.name, node.value, node.children,
          AdamasV2::CallForm::NominalProperty, node.name_span, node.path_is_absolute,
          node.is_struct, node.is_abstract, node.visibility, node.end_span, node.integer_literal
        )
      else
        node
      end
    end
    method_error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(method_tree.revision, method_tree.arena_id, method_tree.root, method_nodes)
    end
    method_error.message.not_nil!.should eq("NominalProperty Call must be a direct nominal member or its exact visibility wrapper")

    visible_tree = property_nominal_member_guard_parse(
      "class Box\n  private property cache\nend\n", "ordinary-retag"
    )
    property_call = property_nominal_member_guard_property_call(visible_tree)
    retagged = AdamasV2::SyntaxNode.new(
      property_call.ref,
      property_call.kind,
      property_call.span,
      property_call.name,
      property_call.value,
      property_call.children,
      AdamasV2::CallForm::ImplicitArguments,
      property_call.name_span,
      property_call.path_is_absolute,
      property_call.is_struct,
      property_call.is_abstract,
      property_call.visibility,
      property_call.end_span,
      property_call.integer_literal
    )
    forged_nodes = visible_tree.nodes.map { |node| node.ref == property_call.ref ? retagged : node }
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(visible_tree.revision, visible_tree.arena_id, visible_tree.root, forged_nodes)
    end
    error.message.not_nil!.should eq("visible nominal Property command must retain the NominalProperty Call form")
  end

  it "rejects a TypeDeclaration whose value and type child slots are exchanged" do
    tree = property_nominal_member_guard_parse(
      "class Box\n  property retries : Int32 = 3\nend\n", "swapped-type-value"
    )
    call = property_nominal_member_guard_property_call(tree)
    declaration = tree.resolve(call.children.first)
    children = declaration.children
    swapped = AdamasV2::SyntaxNode.new(
      declaration.ref,
      declaration.kind,
      declaration.span,
      declaration.name,
      declaration.value,
      [children[0], children[2], children[1]],
      declaration.call_form,
      declaration.name_span,
      declaration.path_is_absolute,
      declaration.is_struct,
      declaration.is_abstract,
      declaration.visibility,
      declaration.end_span,
      declaration.integer_literal
    )
    forged_nodes = tree.nodes.map { |node| node.ref == declaration.ref ? swapped : node }
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
    error.message.not_nil!.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "rejects direct GenericType child-2 smuggling in a typed Property default" do
    source = "class Box\n  property value : Int32 = foo(1)\nend\n"
    tree = property_nominal_member_guard_parse(source, "generic-initializer-root")
    call = property_nominal_member_guard_property_call(tree)
    declaration = tree.resolve(call.children.first)
    initializer = tree.resolve(declaration.children[2])
    initializer.kind.call?.should be_true
    initializer.name.should eq("foo")
    error = expect_raises(ArgumentError) do
      property_nominal_member_guard_copy_with_generic_replacement(
        tree, tree.root, initializer.ref, "Array(Int32)", false, "generic-initializer-root"
      )
    end
    error.message.not_nil!.should eq("TypeDeclaration requires a variable target, recursive type slot, and exact optional initializer layout")
  end

  it "rejects GenericType hidden in a Call initializer under both direct and Nilable ancestry" do
    {
      {"class Box\n  property value : Int32 = foo(bar)\nend\n", false},
      {"class Box\n  property value : Int32 = foo(bar)\nend\n", true},
    }.each_with_index do |(source, nilable), index|
      tree = property_nominal_member_guard_parse(source, "nested-generic-#{index}")
      nested_call = tree.nodes.find { |node| node.kind.call? && node.name == "bar" }.not_nil!
      error = expect_raises(ArgumentError) do
        property_nominal_member_guard_copy_with_generic_replacement(
          tree, tree.root, nested_call.ref, nilable ? "Array(Int32)?" : "Array(Int32)", nilable, "nested-generic-#{index}"
        )
      end
      error.message.not_nil!.should eq("recursive type constructors must occupy a type child slot")
    end
  end

  it "rejects a Property argument list whose source comma was changed without changing its AST" do
    source = "class Box\n  property first, second\nend\n"
    tree = property_nominal_member_guard_parse(source, "comma-gap")
    call = property_nominal_member_guard_property_call(tree)
    forged_source = source.sub(", second", "; second")
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("property-nominal-member-guard", "mem://property-nominal-guard/comma-gap-mutated", "root"),
      forged_source.to_slice
    )
    error = expect_raises(ArgumentError) do
      property_nominal_member_guard_copy_subtree(tree, call.ref, revision, "comma-gap")
    end
    error.message.not_nil!.should eq("Call form or arity does not match the bounded grammar")
  end
end
