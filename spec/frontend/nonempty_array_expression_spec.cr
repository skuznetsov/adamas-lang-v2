require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def nonempty_array_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-array-expression", "mem://nonempty-array-expression/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def nonempty_array_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nonempty_array_method_body_ancestor!(
  tree : AdamasV2::SyntaxTree,
  descendant : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode
  child_ref = descendant.ref
  loop do
    parent = tree.nodes.find { |node| node.children.includes?(child_ref) }.not_nil!
    return parent if parent.kind.to_s == "MethodBody"
    child_ref = parent.ref
  end
end

private def nonempty_array_complete!(
  result : AdamasV2::ParseResult,
  label : String,
) : AdamasV2::SyntaxTree
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.not_nil!
end

private def nonempty_array_wrapper!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  spelling : String,
  kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind == kind && nonempty_array_text(revision, node.span) == spelling
  end
  matches.size.should eq(1), "expected one node spanning #{spelling.inspect}"
  matches.first
end

private def nonempty_array_element_texts!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  wrapper : AdamasV2::SyntaxNode,
  spelling : String,
  elements : Array(String),
) : Nil
  wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
  wrapper.span.validate_for!(revision)
  nonempty_array_text(revision, wrapper.span).should eq(spelling)
  wrapper.children.map do |child_ref|
    nonempty_array_text(revision, tree.resolve(child_ref).span)
  end.should eq(elements)
end

private def nonempty_array_numeric_elements!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  wrapper : AdamasV2::SyntaxNode,
  spelling : String,
  values : Array(String),
) : Nil
  wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
  wrapper.span.validate_for!(revision)
  nonempty_array_text(revision, wrapper.span).should eq(spelling)
  wrapper.children.size.should eq(values.size)
  wrapper.children.each_with_index do |child_ref, index|
    child = tree.resolve(child_ref)
    child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nonempty_array_text(revision, child.span).should eq(values[index])
  end
end

private def nonempty_array_children!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  parent : AdamasV2::SyntaxNode,
  kinds : Array(AdamasV2::SyntaxNodeKind),
  spellings : Array(String),
) : Nil
  parent.children.size.should eq(kinds.size)
  kinds.size.should eq(spellings.size)
  parent.children.each_with_index do |child_ref, index|
    child = tree.resolve(child_ref)
    child.kind.should eq(kinds[index])
    child.span.validate_for!(revision)
    nonempty_array_text(revision, child.span).should eq(spellings[index])
  end
end

private def nonempty_array_typed_element_case!(
  source : String,
  label : String,
  expression : String,
  elements : Array(String),
  element_index : Int32,
  literal_kind : AdamasV2::SyntaxNodeKind,
  literal_spelling : String,
  type_kinds : Array(AdamasV2::SyntaxNodeKind),
  type_spellings : Array(String),
) : Nil
  revision, result = nonempty_array_parse(source, label)
  tree = nonempty_array_complete!(result, label)
  wrapper = nonempty_array_wrapper!(tree, revision, expression)
  nonempty_array_element_texts!(tree, revision, wrapper, expression, elements)

  literal = tree.resolve(wrapper.children[element_index])
  literal.kind.should eq(literal_kind)
  literal.span.validate_for!(revision)
  nonempty_array_text(revision, literal.span).should eq(literal_spelling)
  nonempty_array_children!(tree, revision, literal, type_kinds, type_spellings)
end

private def nonempty_array_expect_unsupported(source : String, label : String) : Nil
  _revision, result = nonempty_array_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: status=#{result.status}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

describe "ordinary nonempty array literal elements" do
  it "publishes exact ordered elements at root, free-function, and nominal-method positions" do
    root_source = "[1, 2]\n"
    root_revision, root_result = nonempty_array_parse(root_source, "root-array")
    root_tree = nonempty_array_complete!(root_result, "root array")
    root_array = nonempty_array_wrapper!(root_tree, root_revision, "[1, 2]")
    root_array.ref.should eq(root_tree.root)
    nonempty_array_numeric_elements!(root_tree, root_revision, root_array, "[1, 2]", ["1", "2"] of String)

    free_source = "def free_values() : Array(Int32)\n  [3, 4]\nend\n"
    free_revision, free_result = nonempty_array_parse(free_source, "free-function-array")
    free_tree = nonempty_array_complete!(free_result, "free-function array")
    free_array = nonempty_array_wrapper!(free_tree, free_revision, "[3, 4]")
    nonempty_array_numeric_elements!(free_tree, free_revision, free_array, "[3, 4]", ["3", "4"] of String)

    method_source = "class NonemptyArrayMethodProbe\n  def values : Array(Int32)\n    [5, 6]\n  end\nend\n"
    method_revision, method_result = nonempty_array_parse(method_source, "nominal-method-array")
    method_tree = nonempty_array_complete!(method_result, "nominal-method array")
    method_array = nonempty_array_wrapper!(method_tree, method_revision, "[5, 6]")
    nonempty_array_numeric_elements!(method_tree, method_revision, method_array, "[5, 6]", ["5", "6"] of String)
  end

  it "uses the same binary and parenthesized element grammar at root, free, and nominal owners" do
    expression = "[1 + 2, (3),]"
    sources = {
      {"root", "#{expression}\n"},
      {"free-function", "def expression_values() : Array(Int32)\n  #{expression}\nend\n"},
      {"nominal-method", "class NonemptyArrayExpressionOwnerProbe\n  def values : Array(Int32)\n    #{expression}\n  end\nend\n"},
    }

    sources.each do |label, source|
      revision, result = nonempty_array_parse(source, "ordinary-elements-#{label}")
      tree = nonempty_array_complete!(result, "ordinary elements in #{label}")
      array = nonempty_array_wrapper!(tree, revision, expression)
      nonempty_array_element_texts!(tree, revision, array, expression, ["1 + 2", "(3)"] of String)

      binary = tree.resolve(array.children[0])
      binary.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      binary.name.should eq("+")
      binary.call_form.should eq(AdamasV2::CallForm::Operator)
      nonempty_array_text(revision, binary.name_span.not_nil!).should eq("+")

      grouped = tree.resolve(array.children[1])
      grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      grouped.children.size.should eq(1)
      nonempty_array_text(revision, tree.resolve(grouped.children.first).span).should eq("3")
    end
  end

  it "composes in an assignment value and a nested positional call argument" do
    source = "class NonemptyArrayCompositionProbe\n  def run\n    values = [7, 8]\n    collect(wrap([9, 10]))\n  end\nend\n"
    revision, result = nonempty_array_parse(source, "assignment-and-nested-argument")
    tree = nonempty_array_complete!(result, "assignment and nested argument")

    assigned_array = nonempty_array_wrapper!(tree, revision, "[7, 8]")
    nonempty_array_numeric_elements!(tree, revision, assigned_array, "[7, 8]", ["7", "8"] of String)
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("values")
    assignment.children[1].should eq(assigned_array.ref)

    argument_array = nonempty_array_wrapper!(tree, revision, "[9, 10]")
    nonempty_array_numeric_elements!(tree, revision, argument_array, "[9, 10]", ["9", "10"] of String)
    wrap = tree.nodes.find do |node|
      node.kind.call? && node.name == "wrap" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    wrap.children.should eq([argument_array.ref])
    collect = tree.nodes.find do |node|
      node.kind.call? && node.name == "collect" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    collect.children.should eq([wrap.ref])
  end

  it "publishes arrays in brace-block bodies and after a brace-call statement" do
    block_call_text = "items.map { |item| [item] }"
    block_array_source = "class NonemptyArrayBlockBodyProbe\n  def values(items : Array(Int32))\n    #{block_call_text}\n  end\nend\n"
    block_revision, block_result = nonempty_array_parse(block_array_source, "array-in-brace-block-body")
    block_tree = nonempty_array_complete!(block_result, "array in brace block body")
    call_block = block_tree.nodes.find do |node|
      node.kind.call_with_block? && nonempty_array_text(block_revision, node.span) == block_call_text
    end.not_nil!
    call_block.children.size.should eq(2)
    call_block.span.validate_for!(block_revision)
    nonempty_array_text(block_revision, call_block.span).should eq(block_call_text)
    call = block_tree.resolve(call_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("map")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    nonempty_array_text(block_revision, call.span).should eq("items.map")
    receiver = block_tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("items")
    block = block_tree.resolve(call_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    nonempty_array_text(block_revision, block.header_span.not_nil!).should eq("|item|")
    nonempty_array_text(block_revision, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    body_array = block_tree.resolve(block.children.first)
    body_array.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
    body_array.span.validate_for!(block_revision)
    nonempty_array_text(block_revision, body_array.span).should eq("[item]")
    body_array.children.size.should eq(1)
    body_value = block_tree.resolve(body_array.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("item")
    nonempty_array_text(block_revision, body_value.span).should eq("item")
    block_owner = nonempty_array_method_body_ancestor!(block_tree, call_block)
    block_owner.span.validate_for!(block_revision)
    nonempty_array_text(block_revision, block_owner.span).should contain(block_call_text)

    later_call_text = "items.each { |item| item }"
    later_array_text = "[81, 82]"
    later_source = "class NonemptyArrayAfterBraceCallProbe\n  def values(items : Array(Int32))\n    #{later_call_text}\n    #{later_array_text}\n  end\nend\n"
    later_revision, later_result = nonempty_array_parse(later_source, "array-after-brace-call-statement")
    later_tree = nonempty_array_complete!(later_result, "array after brace call statement")
    later_call_block = later_tree.nodes.find do |node|
      node.kind.call_with_block? && nonempty_array_text(later_revision, node.span) == later_call_text
    end.not_nil!
    later_call_block.children.size.should eq(2)
    later_block = later_tree.resolve(later_call_block.children.last)
    later_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    later_block.block_parameters.map(&.name).should eq(["item"])
    nonempty_array_text(later_revision, later_block.header_span.not_nil!).should eq("|item|")
    later_value = later_tree.resolve(later_block.children.first)
    later_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    later_value.name.should eq("item")
    nonempty_array_text(later_revision, later_value.span).should eq("item")

    later_array = nonempty_array_wrapper!(later_tree, later_revision, later_array_text)
    nonempty_array_numeric_elements!(later_tree, later_revision, later_array, later_array_text, ["81", "82"] of String)
    (later_call_block.span.end_byte < later_array.span.start_byte).should be_true
    call_owner = nonempty_array_method_body_ancestor!(later_tree, later_call_block)
    array_owner = nonempty_array_method_body_ancestor!(later_tree, later_array)
    call_owner.ref.should eq(array_owner.ref)
    call_owner.span.validate_for!(later_revision)
    body_text = nonempty_array_text(later_revision, call_owner.span)
    body_text.should contain(later_call_text)
    body_text.should contain(later_array_text)
    call_offset = body_text.index(later_call_text).not_nil!
    array_offset = body_text.index(later_array_text).not_nil!
    (call_offset < array_offset).should be_true
  end

  it "preserves nested element order and a receiver suffix" do
    source = "class NonemptyArraySuffixProbe\n  def size\n    [[11], 12].size\n  end\nend\n"
    revision, result = nonempty_array_parse(source, "nested-array-receiver-suffix")
    tree = nonempty_array_complete!(result, "nested array and receiver suffix")

    outer = nonempty_array_wrapper!(tree, revision, "[[11], 12]")
    inner = nonempty_array_wrapper!(tree, revision, "[11]")
    outer.children.size.should eq(2)
    outer.children[0].should eq(inner.ref)
    nonempty_array_numeric_elements!(tree, revision, inner, "[11]", ["11"] of String)
    final_value = tree.resolve(outer.children[1])
    final_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nonempty_array_text(revision, final_value.span).should eq("12")

    suffix = tree.nodes.find do |node|
      node.kind.call? && node.name == "size" && node.call_form == AdamasV2::CallForm::Receiver
    end.not_nil!
    suffix.children.should eq([outer.ref])
    nonempty_array_text(revision, suffix.span).should eq("[[11], 12].size")
  end

  it "keeps trailing commas and multiline nested lists with comment trivia" do
    literal = "[\n  # leading list trivia\n  21,\n  # trivia before nested element\n  [22, 23],\n  24,\n]"
    source = "#{literal}\n"
    revision, result = nonempty_array_parse(source, "multiline-nested-trivia-list")
    tree = nonempty_array_complete!(result, "multiline nested list")
    outer = nonempty_array_wrapper!(tree, revision, literal)
    nonempty_array_element_texts!(tree, revision, outer, literal, ["21", "[22, 23]", "24"] of String)

    nested = tree.resolve(outer.children[1])
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
    nonempty_array_numeric_elements!(tree, revision, nested, "[22, 23]", ["22", "23"] of String)

    cross_family_source = "class NonemptyArrayCrossFamilyProbe\n  def values\n    [{1, 2}, [] of Int32, {} of Int32 => Int32]\n  end\nend\n"
    cross_family_revision, cross_family_result = nonempty_array_parse(cross_family_source, "tuple-and-typed-literal-elements")
    cross_family_tree = nonempty_array_complete!(cross_family_result, "tuple and typed literal elements")
    cross_family_array = nonempty_array_wrapper!(cross_family_tree, cross_family_revision, "[{1, 2}, [] of Int32, {} of Int32 => Int32]")
    nonempty_array_element_texts!(
      cross_family_tree,
      cross_family_revision,
      cross_family_array,
      "[{1, 2}, [] of Int32, {} of Int32 => Int32]",
      ["{1, 2}", "[] of Int32", "{} of Int32 => Int32"] of String
    )
    tuple = cross_family_tree.resolve(cross_family_array.children[0])
    tuple.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    tuple.children.map do |child_ref|
      nonempty_array_text(cross_family_revision, cross_family_tree.resolve(child_ref).span)
    end.should eq(["1", "2"] of String)

    typed_array = cross_family_tree.resolve(cross_family_array.children[1])
    typed_array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    typed_array.children.size.should eq(1)
    typed_array_type = cross_family_tree.resolve(typed_array.children.first)
    typed_array_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nonempty_array_text(cross_family_revision, typed_array_type.span).should eq("Int32")

    typed_hash = cross_family_tree.resolve(cross_family_array.children[2])
    typed_hash.kind.should eq(AdamasV2::SyntaxNodeKind::HashLiteral)
    typed_hash.children.size.should eq(2)
    typed_hash.children.each do |child_ref|
      type = cross_family_tree.resolve(child_ref)
      type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      nonempty_array_text(cross_family_revision, type.span).should eq("Int32")
    end

    named_source = "class NonemptyArrayNamedCallProbe\n  def values\n    collect(items: [31, 32,])\n  end\nend\n"
    named_revision, named_result = nonempty_array_parse(named_source, "named-call-trailing-list")
    named_tree = nonempty_array_complete!(named_result, "named-call list value")
    named_array = nonempty_array_wrapper!(named_tree, named_revision, "[31, 32,]")
    nonempty_array_numeric_elements!(named_tree, named_revision, named_array, "[31, 32,]", ["31", "32"] of String)
    named = named_tree.nodes.find do |node|
      node.kind.to_s == "NamedArgument" && node.name == "items"
    end.not_nil!
    named.children.should eq([named_array.ref])
    collect = named_tree.nodes.find do |node|
      node.kind.call? && node.name == "collect" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    collect.children.should eq([named.ref])
  end

  it "composes typed-empty arrays and hashes before and after ordinary siblings" do
    nonempty_array_typed_element_case!(
      "[[] of Int32, 41]\n",
      "typed-array-before-sibling",
      "[[] of Int32, 41]",
      ["[] of Int32", "41"] of String,
      0,
      AdamasV2::SyntaxNodeKind::ArrayLiteral,
      "[] of Int32",
      [AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Int32"] of String
    )
    nonempty_array_typed_element_case!(
      "[42, [] of String]\n",
      "typed-array-final-sibling",
      "[42, [] of String]",
      ["42", "[] of String"] of String,
      1,
      AdamasV2::SyntaxNodeKind::ArrayLiteral,
      "[] of String",
      [AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["String"] of String
    )
    nonempty_array_typed_element_case!(
      "[{} of Int32 => Int32, 43]\n",
      "typed-hash-before-sibling",
      "[{} of Int32 => Int32, 43]",
      ["{} of Int32 => Int32", "43"] of String,
      0,
      AdamasV2::SyntaxNodeKind::HashLiteral,
      "{} of Int32 => Int32",
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Int32", "Int32"] of String
    )
    nonempty_array_typed_element_case!(
      "[44, {} of String => Int32]\n",
      "typed-hash-final-sibling",
      "[44, {} of String => Int32]",
      ["44", "{} of String => Int32"] of String,
      1,
      AdamasV2::SyntaxNodeKind::HashLiteral,
      "{} of String => Int32",
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["String", "Int32"] of String
    )
  end

  it "composes recursive typed-literal children with generic, path, union, and nullable types" do
    array_source = "[[] of Array(Int32)?, 51]\n"
    array_revision, array_result = nonempty_array_parse(array_source, "generic-nullable-array-element")
    array_tree = nonempty_array_complete!(array_result, "generic nullable array element")
    array_outer = nonempty_array_wrapper!(array_tree, array_revision, "[[] of Array(Int32)?, 51]")
    nonempty_array_element_texts!(
      array_tree,
      array_revision,
      array_outer,
      "[[] of Array(Int32)?, 51]",
      ["[] of Array(Int32)?", "51"] of String
    )
    typed_array = array_tree.resolve(array_outer.children[0])
    typed_array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    nonempty_array_text(array_revision, typed_array.span).should eq("[] of Array(Int32)?")
    array_type = array_tree.resolve(typed_array.children.first)
    array_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    nonempty_array_text(array_revision, array_type.span).should eq("Array(Int32)?")
    generic_array = array_tree.resolve(array_type.children.first)
    generic_array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nonempty_array_text(array_revision, generic_array.span).should eq("Array(Int32)")
    nonempty_array_children!(
      array_tree,
      array_revision,
      generic_array,
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Array", "Int32"] of String
    )

    grouped_array_source = "[52, [] of (Int32 | String)]\n"
    grouped_revision, grouped_result = nonempty_array_parse(grouped_array_source, "grouped-union-array-element")
    grouped_tree = nonempty_array_complete!(grouped_result, "grouped union array element")
    grouped_outer = nonempty_array_wrapper!(grouped_tree, grouped_revision, "[52, [] of (Int32 | String)]")
    nonempty_array_element_texts!(
      grouped_tree,
      grouped_revision,
      grouped_outer,
      "[52, [] of (Int32 | String)]",
      ["52", "[] of (Int32 | String)"] of String
    )
    grouped_typed_array = grouped_tree.resolve(grouped_outer.children[1])
    grouped_typed_array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    grouped_type = grouped_tree.resolve(grouped_typed_array.children.first)
    grouped_type.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    nonempty_array_text(grouped_revision, grouped_type.span).should eq("(Int32 | String)")
    union = grouped_tree.resolve(grouped_type.children.first)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    nonempty_array_text(grouped_revision, union.span).should eq("Int32 | String")
    nonempty_array_children!(
      grouped_tree,
      grouped_revision,
      union,
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Int32", "String"] of String
    )

    recursive_hash_source = "[{} of Hash(String, Symbol) => Array(Int32)?, 53]\n"
    hash_revision, hash_result = nonempty_array_parse(recursive_hash_source, "generic-nullable-hash-element")
    hash_tree = nonempty_array_complete!(hash_result, "generic nullable hash element")
    hash_outer = nonempty_array_wrapper!(hash_tree, hash_revision, "[{} of Hash(String, Symbol) => Array(Int32)?, 53]")
    nonempty_array_element_texts!(
      hash_tree,
      hash_revision,
      hash_outer,
      "[{} of Hash(String, Symbol) => Array(Int32)?, 53]",
      ["{} of Hash(String, Symbol) => Array(Int32)?", "53"] of String
    )
    hash = hash_tree.resolve(hash_outer.children.first)
    hash.kind.should eq(AdamasV2::SyntaxNodeKind::HashLiteral)
    nonempty_array_text(hash_revision, hash.span).should eq("{} of Hash(String, Symbol) => Array(Int32)?")
    hash_key = hash_tree.resolve(hash.children[0])
    hash_key.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nonempty_array_text(hash_revision, hash_key.span).should eq("Hash(String, Symbol)")
    nonempty_array_children!(
      hash_tree,
      hash_revision,
      hash_key,
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Hash", "String", "Symbol"] of String
    )
    hash_value = hash_tree.resolve(hash.children[1])
    hash_value.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    nonempty_array_text(hash_revision, hash_value.span).should eq("Array(Int32)?")
    hash_array = hash_tree.resolve(hash_value.children.first)
    hash_array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nonempty_array_text(hash_revision, hash_array.span).should eq("Array(Int32)")
    nonempty_array_children!(
      hash_tree,
      hash_revision,
      hash_array,
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Array", "Int32"] of String
    )

    path_union_source = "[54, {} of Key => (Int32 | String)]\n"
    path_revision, path_result = nonempty_array_parse(path_union_source, "path-and-union-hash-element")
    path_tree = nonempty_array_complete!(path_result, "path and union hash element")
    path_outer = nonempty_array_wrapper!(path_tree, path_revision, "[54, {} of Key => (Int32 | String)]")
    nonempty_array_element_texts!(
      path_tree,
      path_revision,
      path_outer,
      "[54, {} of Key => (Int32 | String)]",
      ["54", "{} of Key => (Int32 | String)"] of String
    )
    path_hash = path_tree.resolve(path_outer.children[1])
    path_hash.kind.should eq(AdamasV2::SyntaxNodeKind::HashLiteral)
    nonempty_array_text(path_revision, path_hash.span).should eq("{} of Key => (Int32 | String)")
    nonempty_array_children!(
      path_tree,
      path_revision,
      path_hash,
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::GroupedType] of AdamasV2::SyntaxNodeKind,
      ["Key", "(Int32 | String)"] of String
    )
    path_group = path_tree.resolve(path_hash.children[1])
    path_union = path_tree.resolve(path_group.children.first)
    path_union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    nonempty_array_text(path_revision, path_union.span).should eq("Int32 | String")
    nonempty_array_children!(
      path_tree,
      path_revision,
      path_union,
      [AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path] of AdamasV2::SyntaxNodeKind,
      ["Int32", "String"] of String
    )
  end

  it "expires typed-literal scanning before a nested ordinary sibling expression" do
    call_text = "consume(items[0] ? 1 : 2)"
    call_argument_text = "items[0] ? 1 : 2"
    cases = [
      {
        "typed-array",
        "[[] of Array(Tuple(Int32, Int32)), #{call_text}]",
        AdamasV2::SyntaxNodeKind::ArrayLiteral,
        "[] of Array(Tuple(Int32, Int32))",
        "Array(Tuple(Int32, Int32))",
      },
      {
        "typed-hash",
        "[{} of Key => Array(Tuple(Int32, Int32)), #{call_text}]",
        AdamasV2::SyntaxNodeKind::HashLiteral,
        "{} of Key => Array(Tuple(Int32, Int32))",
        "Array(Tuple(Int32, Int32))",
      },
    ]

    parsed_cases = cases.map do |label, expression, literal_kind, literal_spelling, value_type_spelling|
      source = "class NonemptyArrayTypeCorridorExpiryProbe\n  def values(items : Array(Int32))\n    #{expression}\n  end\nend\n"
      revision, result = nonempty_array_parse(source, "type-corridor-expiry-#{label}")
      {label, expression, literal_kind, literal_spelling, value_type_spelling, revision, result}
    end
    parsed_cases.map { |entry| entry[6].status }.should eq([
      AdamasV2::ParseStatus::Complete,
      AdamasV2::ParseStatus::Complete,
    ])

    parsed_cases.each do |label, expression, literal_kind, literal_spelling, value_type_spelling, revision, result|
      tree = nonempty_array_complete!(result, "typed literal corridor expiry #{label}")
      outer = nonempty_array_wrapper!(tree, revision, expression)
      nonempty_array_element_texts!(
        tree,
        revision,
        outer,
        expression,
        [literal_spelling, call_text] of String
      )

      literal = tree.resolve(outer.children[0])
      literal.kind.should eq(literal_kind)
      literal.span.validate_for!(revision)
      nonempty_array_text(revision, literal.span).should eq(literal_spelling)

      if literal_kind == AdamasV2::SyntaxNodeKind::ArrayLiteral
        literal.children.size.should eq(1)
        type = tree.resolve(literal.children.first)
        type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
        type.span.validate_for!(revision)
        nonempty_array_text(revision, type.span).should eq(value_type_spelling)
        type.children.size.should eq(2)
        tuple = tree.resolve(type.children.last)
        tuple.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
        nonempty_array_text(revision, tuple.span).should eq("Tuple(Int32, Int32)")
        tuple.children.map do |child_ref|
          nonempty_array_text(revision, tree.resolve(child_ref).span)
        end.should eq(["Tuple", "Int32", "Int32"] of String)
      else
        literal.children.size.should eq(2)
        key = tree.resolve(literal.children[0])
        key.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        nonempty_array_text(revision, key.span).should eq("Key")
        type = tree.resolve(literal.children[1])
        type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
        type.span.validate_for!(revision)
        nonempty_array_text(revision, type.span).should eq(value_type_spelling)
        type.children.size.should eq(2)
        tuple = tree.resolve(type.children.last)
        tuple.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
        nonempty_array_text(revision, tuple.span).should eq("Tuple(Int32, Int32)")
        tuple.children.map do |child_ref|
          nonempty_array_text(revision, tree.resolve(child_ref).span)
        end.should eq(["Tuple", "Int32", "Int32"] of String)
      end

      call = tree.resolve(outer.children[1])
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("consume")
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.span.validate_for!(revision)
      nonempty_array_text(revision, call.span).should eq(call_text)
      call.children.size.should eq(1)

      ternary = tree.resolve(call.children.first)
      ternary.kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
      ternary.span.validate_for!(revision)
      nonempty_array_text(revision, ternary.span).should eq(call_argument_text)
      ternary.children.map do |child_ref|
        nonempty_array_text(revision, tree.resolve(child_ref).span)
      end.should eq(["items[0]", "1", "2"] of String)

      index = tree.resolve(ternary.children.first)
      index.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      index.name.should eq("[]")
      index.call_form.should eq(AdamasV2::CallForm::IndexRead)
      index.span.validate_for!(revision)
      nonempty_array_text(revision, index.span).should eq("items[0]")
      index.children.map do |child_ref|
        nonempty_array_text(revision, tree.resolve(child_ref).span)
      end.should eq(["items", "0"] of String)
    end
  end

  it "indexes ordinary arrays after earlier union signatures and aliases" do
    cases = {
      {
        "union-parameter-before-array",
        "class PriorUnionParameterArrayProbe\n  def values(items : Int32 | String)\n    [61, 62]\n  end\nend\n",
        "[61, 62]",
        ["61", "62"] of String,
      },
      {
        "union-result-before-array",
        "class PriorUnionResultArrayProbe\n  def values() : Int32 | String\n    [63, 64]\n  end\nend\n",
        "[63, 64]",
        ["63", "64"] of String,
      },
      {
        "union-alias-before-array",
        "module PriorUnionArrayAliasProbe\n  alias Choice = Int32 | String\nend\nclass PriorUnionArrayAliasUse\n  def values\n    [65, 66]\n  end\nend\n",
        "[65, 66]",
        ["65", "66"] of String,
      },
    }

    cases.each do |label, source, expression, values|
      revision, result = nonempty_array_parse(source, label)
      tree = nonempty_array_complete!(result, label)
      array = nonempty_array_wrapper!(tree, revision, expression)
      nonempty_array_numeric_elements!(tree, revision, array, expression, values)
    end
  end

  it "does not accept stray or crossed closing delimiters as type terminators" do
    {
      {"Int32]\n", "stray-root-type-closer"},
      {"[[] of Int32)\n", "crossed-array-closer"},
      {"[{} of Key => Value)\n", "crossed-hash-closer"},
    }.each do |source, label|
      _revision, result = nonempty_array_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "retains typed-empty and index-read controls and ignores opaque array-shaped text" do
    control_source = "class NonemptyArrayControlProbe\n  def first(items : Array(Int32)) : Int32\n    empty = [] of Int32\n    items[0]\n  end\nend\n"
    control_revision, control_result = nonempty_array_parse(control_source, "empty-typed-and-index-controls")
    control_tree = nonempty_array_complete!(control_result, "existing array controls")
    empty = nonempty_array_wrapper!(
      control_tree,
      control_revision,
      "[] of Int32",
      AdamasV2::SyntaxNodeKind::ArrayLiteral
    )
    empty.children.size.should eq(1)
    empty_type = control_tree.resolve(empty.children.first)
    empty_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nonempty_array_text(control_revision, empty_type.span).should eq("Int32")
    index = control_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead
    end.not_nil!
    index.name.should eq("[]")
    nonempty_array_text(control_revision, index.span).should eq("items[0]")
    index.children.size.should eq(2)
    control_tree.resolve(index.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    opaque_source = <<-CRYSTAL
      class NonemptyArrayOpaqueProbe
        def values
          # [13, 14]
          text = "[15, 16]"
          [17, 18]
        end
      end
      CRYSTAL
    opaque_revision, opaque_result = nonempty_array_parse(opaque_source, "opaque-decoys")
    opaque_tree = nonempty_array_complete!(opaque_result, "opaque decoys before array")
    actual = nonempty_array_wrapper!(opaque_tree, opaque_revision, "[17, 18]")
    nonempty_array_numeric_elements!(opaque_tree, opaque_revision, actual, "[17, 18]", ["17", "18"] of String)
    opaque_tree.nodes.count { |node| nonempty_array_text(opaque_revision, node.span) == "[13, 14]" }.should eq(0)
    opaque_tree.nodes.count { |node| nonempty_array_text(opaque_revision, node.span) == "[15, 16]" }.should eq(0)
  end

  it "preserves Char and floor-division prefixes and refuses colon-adjacent decoys" do
    char_source = "class NonemptyArrayCharPrefixProbe\n  def values\n    '{'\n    [35, 36]\n  end\nend\n"
    char_revision, char_result = nonempty_array_parse(char_source, "char-prefix")
    char_tree = nonempty_array_complete!(char_result, "Char before nonempty array")
    char = char_tree.nodes.find(&.kind.char_literal?).not_nil!
    nonempty_array_text(char_revision, char.span).should eq("'{'")
    char_array = nonempty_array_wrapper!(char_tree, char_revision, "[35, 36]")
    nonempty_array_numeric_elements!(char_tree, char_revision, char_array, "[35, 36]", ["35", "36"] of String)

    division_source = "4 // 2\n[37, 38]\n"
    division_revision, division_result = nonempty_array_parse(division_source, "floor-division-prefix")
    division_tree = nonempty_array_complete!(division_result, "floor division before nonempty array")
    division = division_tree.nodes.find do |node|
      node.kind.call? && node.name == "//" && node.call_form == AdamasV2::CallForm::Operator
    end.not_nil!
    nonempty_array_text(division_revision, division.span).should eq("4 // 2")
    division_array = nonempty_array_wrapper!(division_tree, division_revision, "[37, 38]")
    nonempty_array_numeric_elements!(division_tree, division_revision, division_array, "[37, 38]", ["37", "38"] of String)

    {
      {"true ? 1:[] of Item\n", "ternary-colon-adjacency"},
      {"class BadNamedColonProbe\n  def value\n    collect(items :[] of Item)\n  end\nend\n", "named-colon-space"},
      {":[] of Item\n", "operator-symbol-colon"},
    }.each do |source, label|
      _revision, result = nonempty_array_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "publishes typed nonempty arrays and keeps splat forms tree-free" do
    typed_source = "class NonemptyArrayTypedProbe\n  def value\n    [19, 20] of Int32\n  end\nend\n"
    typed_revision, typed_result = nonempty_array_parse(typed_source, "typed-nonempty")
    typed_tree = nonempty_array_complete!(typed_result, "typed nonempty array")
    typed_array = typed_tree.nodes.find(&.kind.array_literal?).not_nil!
    typed_array.children.size.should eq(3)
    typed_array.children[0, 2].map { |ref| typed_tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    type = typed_tree.resolve(typed_array.children.last)
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nonempty_array_text(typed_revision, type.span).should eq("Int32")

    splat_source = "class NonemptyArrayUnsupportedProbe\n  def value(items : Array)\n    [*items]\n  end\nend\n"
    nonempty_array_expect_unsupported(splat_source, "splat-elements")
  end
end

describe "type-headed collection literals" do
  it "keeps a Set head and brace tuple body in one source-owned literal" do
    source = "Set{1, 2}\n"
    revision, result = nonempty_array_parse(source, "type-headed-set-red")
    tree = nonempty_array_complete!(result, "type-headed Set literal")
    literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!

    literal.children.size.should eq(2)
    head = tree.resolve(literal.children[0])
    body = tree.resolve(literal.children[1])
    head.kind.to_s.should eq("Path")
    nonempty_array_text(revision, head.span).should eq("Set")
    body.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    nonempty_array_text(revision, literal.span).should eq("Set{1, 2}")
    nonempty_array_text(revision, body.span).should eq("{1, 2}")
    body.children.map { |ref| nonempty_array_text(revision, tree.resolve(ref).span) }.should eq(["1", "2"] of String)
  end

  it "composes qualified and generic heads with nested brace tuple values" do
    source = "::Set(Int32){1, 2,}\nCrystal::Set(Array(Int32)){factory(1), 2 + 3}\nSet {4, 5}\n"
    revision, result = nonempty_array_parse(source, "type-headed-array-composition")
    tree = nonempty_array_complete!(result, "type-headed array composition")

    cases = [
      {"::Set(Int32){1, 2,}", "::Set(Int32)", ["1", "2"] of String},
      {"Crystal::Set(Array(Int32)){factory(1), 2 + 3}", "Crystal::Set(Array(Int32))", ["factory(1)", "2 + 3"] of String},
      {"Set {4, 5}", "Set", ["4", "5"] of String},
    ]
    cases.each do |literal_source, head_source, element_sources|
      literal = tree.nodes.find do |node|
        node.kind.to_s == "CustomCollectionLiteral" && nonempty_array_text(revision, node.span) == literal_source
      end.not_nil!
      literal.children.size.should eq(2)
      literal.span.validate_for!(revision)
      nonempty_array_text(revision, literal.span).should eq(literal_source)

      head = tree.resolve(literal.children[0])
      head.kind.to_s.should eq(head_source == "Set" ? "Path" : "GenericType")
      nonempty_array_text(revision, head.span).should eq(head_source)
      unless head_source == "Set"
        head_base = tree.resolve(head.children.first)
        head_base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        head_base.path_is_absolute.should eq(head_source.starts_with?("::"))
      end
      body = tree.resolve(literal.children[1])
      body.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
      nonempty_array_text(revision, body.span).should eq(literal_source[literal_source.index('{').not_nil!..])
      body.children.map { |ref| nonempty_array_text(revision, tree.resolve(ref).span) }.should eq(element_sources)
    end

    nested = tree.nodes.find do |node|
      node.kind.to_s == "CustomCollectionLiteral" &&
        nonempty_array_text(revision, node.span) == "Crystal::Set(Array(Int32)){factory(1), 2 + 3}"
    end.not_nil!
    body = tree.resolve(nested.children[1])
    tree.resolve(body.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    tree.resolve(body.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  end

  it "keeps ordinary calls and tuples outside the type-headed literal wrapper" do
    source = "build {1}\n{2, 3}\nSet\n{4, 5}\nSet # comment before a separate tuple\n{6, 7}\n"
    revision, result = nonempty_array_parse(source, "type-headed-array-controls")
    tree = nonempty_array_complete!(result, "type-headed array controls")

    tree.nodes.count { |node| node.kind.to_s == "CustomCollectionLiteral" }.should eq(0)
    call_block = tree.nodes.find do |node|
      node.kind.call_with_block? && nonempty_array_text(revision, node.span) == "build {1}"
    end.not_nil!
    tuple = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::TupleLiteral && nonempty_array_text(revision, node.span) == "{2, 3}"
    end.not_nil!
    call_block.children.size.should be >= 2
    tuple.children.size.should eq(2)
    separated_tuple = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::TupleLiteral && nonempty_array_text(revision, node.span) == "{4, 5}"
    end.not_nil!
    separated_tuple.children.size.should eq(2)
    commented_tuple = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::TupleLiteral && nonempty_array_text(revision, node.span) == "{6, 7}"
    end.not_nil!
    commented_tuple.children.size.should eq(2)

    nonempty_array_expect_unsupported("::Set(Int32)\n", "absolute standalone generic value")
  end

  it "rejects empty, named-tuple, and typed-of custom array forms without a tree" do
    {
      {"empty", "Set{}\n"},
      {"named-tuple", "Foo{key: value}\n"},
      {"typed-of", "Set{1, 2} of Int32\n"},
      {"missing-close", "Set{1, 2\n"},
    }.each do |label, source|
      _revision, result = nonempty_array_parse(source, "type-headed-array-rejected-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "authenticates custom literal child order and exact outer span" do
    source = "Set{1, 2}\n"
    revision, result = nonempty_array_parse(source, "type-headed-array-layout")
    tree = nonempty_array_complete!(result, "type-headed array layout")
    literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!
    head = tree.resolve(literal.children[0])
    body = tree.resolve(literal.children[1])

    SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-array-identity") { |node| node }
    wrong_order = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-array-order") do |node|
        node.ref == literal.ref ? nonempty_array_copy(node, children: [body.ref, head.ref]) : node
      end
    end
    wrong_order.message.not_nil!.should_not be_empty

    invalid_layout = AdamasV2::MultiAssignmentLayout.new(2, head.span)
    metadata = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-array-metadata") do |node|
        node.ref == literal.ref ? nonempty_array_copy(node, multi_assignment_layout: invalid_layout) : node
      end
    end
    metadata.message.not_nil!.should contain("MultiAssign layout: only MultiAssign may carry assignment layout metadata")

    clipped = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-array-span") do |node|
        if node.ref == literal.ref
          nonempty_array_copy(node, span: head.span)
        else
          node
        end
      end
    end
    clipped.message.not_nil!.should_not be_empty
  end

  it "preserves method and Proc local bindings through a custom type head" do
    cases = [
      {"method", "class CustomArrayTypeOfProbe\n  def value(seed : Int32)\n    Set(typeof(seed)){seed}\n  end\nend\n"},
      {"proc", "class CustomArrayProcTypeOfProbe\n  def value(seed : Int32)\n    -> { Set(typeof(seed)){seed} }\n  end\nend\n"},
      {"proc-hash", "class CustomHashProcTypeOfProbe\n  def value(seed : Int32)\n    -> { Hash(typeof(seed), Int32){seed => seed} }\n  end\nend\n"},
      {"free-function-call-argument", "def custom_collection_value(seed : Int32) : Set(Int32)\n  consume(value: Set(typeof(seed)){seed})\nend\n"},
    ]
    cases.each do |label, source|
      revision, result = nonempty_array_parse(source, "custom-array-typeof-#{label}")
      tree = nonempty_array_complete!(result, "custom array TypeOf #{label}")
      literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!
      head = tree.resolve(literal.children[0])
      head.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      typeof_node = tree.nodes.find do |node|
        node.kind == AdamasV2::SyntaxNodeKind::TypeOf && head.children.includes?(node.ref)
      end.not_nil!
      operand = tree.resolve(typeof_node.children.last)
      operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      operand.name.should eq("seed"), label
      body = tree.resolve(literal.children[1])
      value = tree.resolve(body.children.first)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      value.name.should eq("seed"), label

      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-array-typeof-identity-#{label}") { |node| node }
      forged = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-array-typeof-forgery-#{label}") do |node|
          if node.ref == operand.ref
            nonempty_array_copy(
              node,
              kind: AdamasV2::SyntaxNodeKind::Call,
              call_form: AdamasV2::CallForm::Implicit,
              name_span: node.span
            )
          else
            node
          end
        end
      end
      forged.message.not_nil!.should contain("bound local seed")
    end
  end
end

private def nonempty_array_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  multi_assignment_layout : AdamasV2::MultiAssignmentLayout? = node.multi_assignment_layout,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    node.name,
    node.value,
    children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end
