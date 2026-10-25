require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def generic_application_composition_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-application-composition", "mem://generic-application-composition/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_application_composition_source(expression : String) : String
  <<-CR
    class Probe
      def value(flag : Bool, items)
        #{expression}
      end
    end
    CR
end

private def generic_application_composition_copy_kind(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    node.children,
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
    float_literal: node.float_literal,
  )
end

private def generic_application_composition_subtree_count(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
) : Int32
  node = tree.resolve(ref)
  (node.kind.generic_application? ? 1 : 0) + node.children.sum do |child|
    generic_application_composition_subtree_count(tree, child)
  end
end

private def generic_application_composition_tree!(source : String, label : String) : AdamasV2::SyntaxTree
  result = generic_application_composition_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.tree.not_nil!
end

describe "GenericApplication expression composition" do
  it "composes through return, binary, and short-circuit expression owners" do
    {
      {"return", "return Set(Int32).new", 1},
      {"binary", "Set(Int32).new.size + Set(Int64).new.size", 2},
      {"and", "Set(Int32).new.empty? && Set(Int64).new.empty?", 2},
      {"or", "Set(Int32).new.empty? || Set(Int64).new.empty?", 2},
    }.each do |label, expression, expected_count|
      tree = generic_application_composition_tree!(generic_application_composition_source(expression), label)
      tree.nodes.count(&.kind.generic_application?).should eq(expected_count), label
    end

    binary_tree = generic_application_composition_tree!(
      generic_application_composition_source("Set(Int32).new.size + Set(Int64).new.size"), "binary-roles"
    )
    binary = binary_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+"
    end.not_nil!
    binary.children.size.should eq(2)
    binary.children.each do |child|
      generic_application_composition_subtree_count(binary_tree, child).should eq(1)
    end

    {"and" => AdamasV2::SyntaxNodeKind::And, "or" => AdamasV2::SyntaxNodeKind::Or}.each do |label, kind|
      tree = generic_application_composition_tree!(
        generic_application_composition_source("Set(Int32).new.empty? #{label == "and" ? "&&" : "||"} Set(Int64).new.empty?"),
        "#{label}-roles"
      )
      logical = tree.nodes.find { |node| node.kind == kind }.not_nil!
      logical.children.size.should eq(2)
      logical.children.each do |child|
        generic_application_composition_subtree_count(tree, child).should eq(1)
      end
    end
  end

  it "composes through ternary, tuple, grouping, and index-expression slots" do
    {
      {"ternary", "flag ? Set(Int32).new : Set(Int64).new", 2},
      {"tuple", "{Set(Int32).new, Set(Int64).new}", 2},
      {"grouped", "(Set(Int32)).new", 1},
      {"index", "items[Set(Int32).new.size]", 1},
    }.each do |label, expression, expected_count|
      tree = generic_application_composition_tree!(generic_application_composition_source(expression), label)
      tree.nodes.count(&.kind.generic_application?).should eq(expected_count), label
    end

    index_tree = generic_application_composition_tree!(
      generic_application_composition_source("items[Set(Int32).new.size]"), "index-roles"
    )
    index = index_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead
    end.not_nil!
    index_roles = index.receiver_argument_children.not_nil!
    generic_application_composition_subtree_count(index_tree, index_roles[0].not_nil!).should eq(0)
    index_roles[1].size.should eq(1)
    generic_application_composition_subtree_count(index_tree, index_roles[1].first).should eq(1)
  end

  it "composes at both sides of property writes without widening lowering claims" do
    {
      {"receiver", "Box(Int32).value = 1", 1, 0},
      {"rhs", "items.value = Set(Int32).new", 0, 1},
    }.each do |label, expression, receiver_count, rhs_count|
      tree = generic_application_composition_tree!(generic_application_composition_source(expression), "property-#{label}")
      tree.nodes.count(&.kind.generic_application?).should eq(1), label
      setter = tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite
      end
      setter.should_not be_nil, label
      property_write = setter.not_nil!
      property_write.children.size.should eq(2), label
      generic_application_composition_subtree_count(tree, property_write.children[0]).should eq(receiver_count), label
      generic_application_composition_subtree_count(tree, property_write.children[1]).should eq(rhs_count), label
    end
  end

  it "retains generic applications inside parser-supported macro expression syntax" do
    source = "{{ Array(Int32) }}\n"
    tree = generic_application_composition_tree!(source, "macro-output")
    tree.nodes.count(&.kind.generic_application?).should eq(1)
    output = tree.nodes.find(&.kind.macro_output_expression?).not_nil!
    output.children.size.should eq(1)
    application = tree.resolve(output.children.first)
    application.kind.generic_application?.should be_true
    String.new(tree.revision.bytes[application.span.start_byte.to_i...application.span.end_byte.to_i])
      .should eq("Array(Int32)")
  end

  it "rejects a source-matching GenericApplication forged into a nested type argument before owner admission" do
    source = "class Probe\n  def value : Array(Foo(Int32))\n    1\n  end\nend\n"
    result = generic_application_composition_parse(source, "nested-type-slot")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    nested_type = tree.nodes.find do |node|
      node.kind.generic_type? && node.span.start_byte == source.index("Foo(Int32)").not_nil!.to_i64
    end.not_nil!

    failure = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "generic-application-in-type-slot") do |node|
        node.ref == nested_type.ref ? generic_application_composition_copy_kind(node, AdamasV2::SyntaxNodeKind::GenericApplication) : node
      end
    end
    failure.message.not_nil!.should contain("GenericType requires")
  end
end
