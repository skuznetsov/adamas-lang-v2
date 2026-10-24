require "../spec_helper"

private def abstract_method_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("abstract-method-spec", "mem://abstract-method/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new).parse
end

private def abstract_method_copy(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  is_abstract : Bool,
  end_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    node.external_parameter_name
  )
end

private def abstract_method_rebuild(
  tree : AdamasV2::SyntaxTree,
  target : AdamasV2::NodeRef,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == target ? yield(node) : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "AbstractMethodDef" do
  it "parses a root abstract method through the shared method header grammar" do
    source = "abstract def wait(value : Int32) : Nil"
    result = abstract_method_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select { |node| node.kind.to_s == "AbstractMethodDef" }
    methods.size.should eq(1)
  end

  it "preserves the self receiver and uppercase Self path nodes in shared abstract signatures" do
    source = <<-CR
      abstract def self.pending(value : Int32) : Nil
      abstract class Base
        abstract def merge(other : Self) : Self
      end
      CR
    result = abstract_method_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select(&.kind.abstract_method_def?).sort_by(&.span.start_byte)
    methods.size.should eq(2)

    pending = methods[0]
    pending.name.should eq("pending")
    pending.children.size.should eq(2)
    receiver = tree.resolve(pending.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver.value.should eq("self")
    signature = tree.resolve(pending.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children[0])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    tree.resolve(parameter.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(signature.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    merge = methods[1]
    merge.name.should eq("merge")
    merge.children.size.should eq(1)
    merge_signature = tree.resolve(merge.children[0])
    merge_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    merge_signature.children.size.should eq(2)
    merge_parameter = tree.resolve(merge_signature.children[0])
    merge_parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    merge_parameter.name.should eq("other")
    parameter_type = tree.resolve(merge_parameter.children[0])
    result_type = tree.resolve(merge_signature.children[1])
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    [parameter_type, result_type].each do |node|
      String.new(result.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]).should eq("Self")
    end
  end

  it "parses lowercase self parameter and result types as SelfType" do
    source = <<-CR
      abstract class LowercaseSelfBase
        abstract def clone(other : self) : self
      end
      CR
    result = abstract_method_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select(&.kind.abstract_method_def?)
    methods.size.should eq(1)

    method = methods[0]
    method.name.should eq("clone")
    method.children.size.should eq(1)
    signature = tree.resolve(method.children[0])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children[0])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("other")
    [tree.resolve(parameter.children[0]), tree.resolve(signature.children[1])].each do |node|
      node.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
      node.value.should eq("self")
      node.children.should be_empty
      String.new(result.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]).should eq("self")
    end
  end

  it "parses an abstract nominal method as a bodyless declaration" do
    source = "abstract class Base\n  abstract def wait(value : Int32) : Nil\nend"
    result = abstract_method_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select { |node| node.kind.to_s == "AbstractMethodDef" }
    methods.size.should eq(1)
  end

  it "keeps authored visibility around an abstract method" do
    source = "abstract class Base\n  protected abstract def wait : Nil\nend"
    result = abstract_method_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select { |node| node.kind.to_s == "AbstractMethodDef" }
    methods.size.should eq(1)
    tree.nodes.count(&.kind.visibility_modifier?).should eq(1)
  end

  it "keeps adjacent abstract headers and the following concrete body on exact source spans" do
    source = <<-CR
      abstract class Base
        abstract def first(value : Int32) : Nil
        abstract def second : Nil
        def concrete : Nil
          nil
        end
      end
      CR
    result = abstract_method_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    abstract_methods = tree.nodes.select(&.kind.abstract_method_def?).sort_by(&.span.start_byte)
    abstract_methods.size.should eq(2)
    ["abstract def first(value : Int32) : Nil", "abstract def second : Nil"].each_with_index do |expected, index|
      method = abstract_methods[index]
      method_text = String.new(result.revision.bytes[method.span.start_byte.to_i...method.span.end_byte.to_i])
      method_text.should eq(expected)
      method.end_span.should be_nil
      method.is_abstract.should be_true
    end

    concrete = tree.nodes.find { |node| node.kind.method_def? && node.name == "concrete" }.not_nil!
    concrete_text = String.new(result.revision.bytes[concrete.span.start_byte.to_i...concrete.end_span.not_nil!.end_byte.to_i])
    concrete_text.should eq("def concrete : Nil\n    nil\n  end")
    class_node = tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
    concrete.end_span.not_nil!.end_byte.should be < class_node.end_span.not_nil!.start_byte
  end

  it "rejects abstract kind and flag disagreement, body children, and borrowed enclosing ends" do
    result = abstract_method_result("abstract class Base\n  abstract def wait : Nil\n  def concrete : Nil\n    nil\n  end\nend")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    abstract_method = tree.nodes.find(&.kind.abstract_method_def?).not_nil!
    concrete_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "concrete" }.not_nil!
    concrete_body = tree.resolve(concrete_method.children.last)
    class_node = tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!

    expect_raises(ArgumentError) do
      abstract_method_rebuild(tree, abstract_method.ref) do |node|
        abstract_method_copy(node, node.children, false, node.end_span)
      end
    end
    expect_raises(ArgumentError) do
      abstract_method_rebuild(tree, concrete_method.ref) do |node|
        abstract_method_copy(node, node.children, true, node.end_span)
      end
    end
    expect_raises(ArgumentError) do
      abstract_method_rebuild(tree, abstract_method.ref) do |node|
        abstract_method_copy(node, node.children + [concrete_body.ref], true, node.end_span)
      end
    end
    expect_raises(ArgumentError) do
      abstract_method_rebuild(tree, abstract_method.ref) do |node|
        abstract_method_copy(node, node.children, true, class_node.end_span)
      end
    end
  end
end
