require "../spec_helper"

private def receiver_generic_owner_guard_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-generic-owner-guard", "mem://receiver-generic-owner-guard/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_generic_owner_guard_text(source : String, node : AdamasV2::SyntaxNode) : String
  String.new(source.to_slice[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def receiver_generic_owner_guard_clone(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  value : String? = node.value,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal
  )
end

private def receiver_generic_owner_guard_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

module AdamasV2
  # Test-only access to the new private owner modules, following the existing
  # DirectSelfNominalMethodOwnerValidator probe pattern.
  class ReceiverGenericOwnerGuardProbe
    private def self.parents(nodes : Array(SyntaxNode)) : Array(Int32)
      parents = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end
      parents
    end

    def self.fact_valid?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes
      !DirectSelfNominalMethodOwnerFact.authenticate(
        nodes, SyntaxSourceLayout.new(tree.revision), method_ref.index.to_i32, parents(nodes)
      ).nil?
    end

    def self.fact_rejects_nonself_span?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes.dup
      parents = parents(nodes)
      method = nodes[method_ref.index.to_i32]
      receiver_ref = method.children.first
      receiver_index = receiver_ref.index.to_i32
      receiver = nodes[receiver_index]
      # `take` is a same-width authored source occurrence, but not `self`.
      nodes[receiver_index] = SyntaxNode.new(
        receiver.ref, receiver.kind, method.name_span.not_nil!, receiver.name, receiver.value,
        receiver.children, receiver.call_form, receiver.name_span, receiver.path_is_absolute,
        receiver.is_struct, receiver.is_abstract, receiver.visibility, receiver.end_span,
        receiver.integer_literal
      )
      DirectSelfNominalMethodOwnerFact.authenticate(
        nodes, SyntaxSourceLayout.new(tree.revision), method_ref.index.to_i32, parents
      ).nil?
    end

    def self.fact_rejects_wrong_nominal_parent?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes
      parents = parents(nodes)
      method_index = method_ref.index.to_i32
      actual_body = parents[method_index]
      other_body = nodes.find { |node| node.kind.nominal_body? && node.ref.index.to_i32 != actual_body }
      return false unless other_body
      parents[method_index] = other_body.ref.index.to_i32
      DirectSelfNominalMethodOwnerFact.authenticate(
        nodes, SyntaxSourceLayout.new(tree.revision), method_index, parents
      ).nil?
    end
  end
end

describe "direct self Generic owner guards" do
  it "authenticates the direct owner and rejects a wrong receiver source span" do
    source = "class Box\n  def self.take(values : Array(Int32)) : Int32\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(source, "wrong-receiver")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    AdamasV2::ReceiverGenericOwnerGuardProbe.fact_valid?(tree, method.ref).should be_true
    AdamasV2::ReceiverGenericOwnerGuardProbe.fact_rejects_nonself_span?(tree, method.ref).should be_true

    # A payload-only mutation is rejected by the complete-tree shape pass.
    forged_receiver = receiver_generic_owner_guard_clone(receiver, value: "this")
    expect_raises(ArgumentError) do
      receiver_generic_owner_guard_replace(tree, forged_receiver)
    end
  end

  it "rejects a source-authentic method paired with a different nominal body route" do
    source = "class Box\n  def self.take(values : Array(Int32)) : Int32\n    1\n  end\nend\nclass Other\nend\n"
    result = receiver_generic_owner_guard_parse(source, "wrong-nominal-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    AdamasV2::ReceiverGenericOwnerGuardProbe.fact_valid?(tree, method.ref).should be_true
    AdamasV2::ReceiverGenericOwnerGuardProbe.fact_rejects_wrong_nominal_parent?(tree, method.ref).should be_true
  end

  it "rejects a Generic root relocated to a second same-spelled parameter span" do
    source = "class Box\n  def self.take(first : Array(Int32), second : Array(Int32)) : Int32\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(source, "relocated-generic")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    generics = tree.nodes.select(&.kind.generic_type?)
    generics.size.should eq(2)
    first = generics.first
    second = generics.last
    (first.span.end_byte - first.span.start_byte).should eq(second.span.end_byte - second.span.start_byte)

    forged_generic = receiver_generic_owner_guard_clone(first, span: second.span)
    expect_raises(ArgumentError) do
      receiver_generic_owner_guard_replace(tree, forged_generic)
    end
  end

  it "rejects a Generic moved out of the final result corridor" do
    source = "class Box\n  def self.take(values : Array(Int32)) : Int32\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(source, "wrong-result-slot")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)

    # Reordering makes the Generic subtree a non-final signature child. The
    # tree must fail closed; an earlier child-order/receiver-shape guard may
    # reject before the receiver Generic owner validator, so this assertion
    # does not claim which internal check produced the error.
    forged_signature = receiver_generic_owner_guard_clone(signature, children: signature.children.reverse)
    expect_raises(ArgumentError) do
      receiver_generic_owner_guard_replace(tree, forged_signature)
    end
  end

  it "admits receiver defaults and untyped formals through the shared signature projection" do
    cases = [
      {"default", "class Box\n  def self.take(values : Array(Int32) = 1) : Int32\n    1\n  end\nend\n", true},
      {"untyped", "class Box\n  def self.take(values) : Int32\n    1\n  end\nend\n", false},
    ]

    cases.each do |label, source, has_default|
      result = receiver_generic_owner_guard_parse(source, "admitted-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      signature = tree.resolve(method.children[1])
      parameter = tree.resolve(signature.children.first)
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
      parameter.name.should eq("values")
      if has_default
        parameter.children.size.should eq(2)
        tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
      else
        parameter.children.should be_empty
      end
    end
  end

  it "keeps independent receiver-method restrictions while admitting recursive type slots across visibility wrappers" do
    denied = [
      {"top-level parameter", "def self.take(values : Array(Int32)) : Int32\n  1\nend\n"},
      {"top-level result", "def self.rows : Array(Int32)\n  1\nend\n"},
      {"ivar", "class Box\n  def self.take(@values : Array(Int32)) : Int32\n    1\n  end\nend\n"},
      {"cast target", "class Box\n  def self.take(value : Int32) : Int32\n    value.as?(Array(Int32))\n  end\nend\n"},
    ]

    denied.each do |label, source|
      result = receiver_generic_owner_guard_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end

    parameter_source = "class Box\n  def self.take(values : Array(Int32 | String)) : Int32\n    1\n  end\nend\n"
    parameter_result = receiver_generic_owner_guard_parse(parameter_source, "recursive-receiver-parameter")
    parameter_result.status.should eq(AdamasV2::ParseStatus::Complete), parameter_result.issue.try(&.message)
    parameter_tree = parameter_result.tree.not_nil!
    parameter_method = parameter_tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    parameter_tree.resolve(parameter_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    parameter_signature = parameter_tree.resolve(parameter_method.children[1])
    method_parameter = parameter_tree.resolve(parameter_signature.children.first)
    method_parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    generic = parameter_tree.resolve(method_parameter.children.first)
    generic.kind.to_s.should eq("GenericType")
    union = parameter_tree.resolve(generic.children.last)
    union.kind.to_s.should eq("UnionType")
    union.children.map { |ref| receiver_generic_owner_guard_text(parameter_source, parameter_tree.resolve(ref)) }
      .should eq(["Int32", "String"])

    self_parameter_source = "class Box\n  def self.take(values : Array(self)) : Int32\n    1\n  end\nend\n"
    self_parameter_result = receiver_generic_owner_guard_parse(self_parameter_source, "recursive-self-generic-parameter")
    self_parameter_result.status.should eq(AdamasV2::ParseStatus::Complete), self_parameter_result.issue.try(&.message)
    self_parameter_tree = self_parameter_result.tree.not_nil!
    self_method = self_parameter_tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    self_parameter_tree.resolve(self_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    self_signature = self_parameter_tree.resolve(self_method.children[1])
    self_parameter = self_parameter_tree.resolve(self_signature.children.first)
    self_parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    array_type = self_parameter_tree.resolve(self_parameter.children.first)
    array_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    self_type = self_parameter_tree.resolve(array_type.children.last)
    self_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    receiver_generic_owner_guard_text(self_parameter_source, array_type).should eq("Array(self)")
    receiver_generic_owner_guard_text(self_parameter_source, self_type).should eq("self")
    self_type.span.validate_for!(self_parameter_result.revision)

    result_source = "class Box\n  def self.rows : Array((Int32 | String))\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(result_source, "recursive-receiver-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result_tree = result.tree.not_nil!
    result_method = result_tree.nodes.find { |node| node.kind.method_def? && node.name == "rows" }.not_nil!
    result_tree.resolve(result_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    result_signature = result_tree.resolve(result_method.children[1])
    result_type = result_tree.resolve(result_signature.children.last)
    result_type.kind.to_s.should eq("GenericType")
    grouped = result_tree.resolve(result_type.children.last)
    grouped.kind.to_s.should eq("GroupedType")
    result_tree.resolve(grouped.children.first).kind.to_s.should eq("UnionType")

    visibility_cases = [
      {"take", "class Box\n  private def self.take(values : Int32) : Int32\n    1\n  end\nend\n", "parameter", "Path", "Int32"},
      {"take", "class Box\n  private def self.take(values : Array(Int32)) : Int32\n    1\n  end\nend\n", "parameter", "GenericType", "Array(Int32)"},
      {"rows", "class Box\n  private def self.rows : Int32\n    1\n  end\nend\n", "result", "Path", "Int32"},
      {"rows", "class Box\n  private def self.rows : Array(Int32)\n    1\n  end\nend\n", "result", "GenericType", "Array(Int32)"},
    ]
    visibility_cases.each do |name, source, slot, type_kind, type_text|
      visible_result = receiver_generic_owner_guard_parse(source, "visibility-#{slot}-#{type_kind}")
      visible_result.status.should eq(AdamasV2::ParseStatus::Complete), visible_result.issue.try(&.message)
      visible_tree = visible_result.tree.not_nil!
      wrapper = visible_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
      wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
      wrapper.children.size.should eq(1)
      method = visible_tree.resolve(wrapper.children.first)
      method.kind.method_def?.should be_true
      method.name.should eq(name)
      method.children.map { |ref| visible_tree.resolve(ref).kind.to_s }.should eq([
        "MethodSelfReceiver", "MethodSignature", "MethodBody",
      ])
      signature = visible_tree.resolve(method.children[1])
      target_type = if slot == "parameter"
                      parameter = visible_tree.resolve(signature.children.first)
                      parameter.kind.to_s.should eq("MethodParameter")
                      visible_tree.resolve(parameter.children.first)
                    else
                      visible_tree.resolve(signature.children.last)
                    end
      target_type.kind.to_s.should eq(type_kind)
      receiver_generic_owner_guard_text(source, target_type).should eq(type_text)
      if slot == "parameter"
        visible_tree.resolve(signature.children.first).children.should eq([target_type.ref])
      end
      if type_kind == "GenericType"
        target_type.children.map { |ref| visible_tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
      end
    end
  end

  it "admits the former constructor-value case only as a source-owned value application" do
    source = "class Box\n  def self.take(value : Int32) : Int32\n    Set(Int64).new\n  end\n  def self.application : Set(Int64)\n    Set(Int64)\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(source, "value-position-constructor")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    take = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    application_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "application" }.not_nil!
    AdamasV2::ReceiverGenericOwnerGuardProbe.fact_valid?(tree, take.ref).should be_true
    AdamasV2::ReceiverGenericOwnerGuardProbe.fact_valid?(tree, application_method.ref).should be_true

    constructor = tree.nodes.find { |node| node.kind.call? && node.name == "new" }.not_nil!
    constructor.call_form.should eq(AdamasV2::CallForm::Receiver)
    value_application = tree.resolve(constructor.children.first)
    value_application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericApplication)
    value_application.span.start_byte.should eq(source.index("Set(Int64).new").not_nil!.to_i64)
    value_application.children.size.should eq(2)
    tree.resolve(value_application.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    signature = tree.resolve(application_method.children[1])
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    body = tree.resolve(application_method.children.last)
    expression = tree.resolve(body.children.first)
    expression.kind.should eq(AdamasV2::SyntaxNodeKind::GenericApplication)
    value_application.span.should_not eq(expression.span)
  end

  it "treats uppercase Self as a constant-path Generic argument" do
    source = "class Box\n  def self.take(values : Array(Self)) : Int32\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(source, "uppercase-self-constant")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    generic = tree.nodes.find(&.kind.generic_type?).not_nil!
    generic.children.size.should eq(2)
    argument = tree.resolve(generic.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    argument.children.size.should eq(1)
    segment = tree.resolve(argument.children.first)
    segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    segment.name.should eq("Self")
    receiver_generic_owner_guard_text(source, segment).should eq("Self")
  end

  it "uses distinct parameter and final-result Generic slots" do
    parameter_source = "class Box\n  def self.take(values : Array(Int32)) : Int32\n    1\n  end\nend\n"
    parameter_result = receiver_generic_owner_guard_parse(parameter_source, "parameter-owner-probe")
    parameter_result.status.should eq(AdamasV2::ParseStatus::Complete), parameter_result.issue.try(&.message)
    parameter_tree = parameter_result.tree.not_nil!
    parameter_method = parameter_tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    parameter_method.children.size.should be >= 2
    parameter_tree.resolve(parameter_method.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    parameter_signature = parameter_tree.resolve(parameter_method.children[1])
    parameter_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parameter_signature.children.size.should eq(2)
    parameter = parameter_tree.resolve(parameter_signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.children.size.should eq(1)
    parameter_generic = parameter_tree.resolve(parameter.children.first)
    parameter_generic.kind.to_s.should eq("GenericType")
    receiver_generic_owner_guard_text(parameter_source, parameter_generic).should eq("Array(Int32)")
    parameter_result_type = parameter_tree.resolve(parameter_signature.children.last)
    parameter_result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver_generic_owner_guard_text(parameter_source, parameter_result_type).should eq("Int32")

    result_source = "class Box\n  def self.rows : Array(Int32)\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(result_source, "result-owner-probe")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result_tree = result.tree.not_nil!
    result_method = result_tree.nodes.find { |node| node.kind.method_def? && node.name == "rows" }.not_nil!
    result_method.children.size.should be >= 2
    result_tree.resolve(result_method.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    result_signature = result_tree.resolve(result_method.children[1])
    result_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    result_signature.children.size.should eq(1)
    result_generic = result_tree.resolve(result_signature.children.last)
    result_generic.kind.to_s.should eq("GenericType")
    receiver_generic_owner_guard_text(result_source, result_generic).should eq("Array(Int32)")
  end

  it "preserves receiver-free Generic annotations and the Path-only IsA target corridor" do
    legacy_source = "class LegacyBox\n  def take(values : Array(Int32)) : Array(Int32)\n    values\n  end\nend\n"
    legacy = receiver_generic_owner_guard_parse(legacy_source, "legacy-generic-control")
    legacy.status.should eq(AdamasV2::ParseStatus::Complete), legacy.issue.try(&.message)
    legacy_tree = legacy.tree.not_nil!
    legacy_tree.nodes.count(&.kind.generic_type?).should eq(2)

    predicate_source = "class PredicateBox\n  def check(value)\n    value.is_a?(Array(Item))\n  end\nend\n"
    predicate = receiver_generic_owner_guard_parse(predicate_source, "predicate-generic-control")
    predicate.status.should eq(AdamasV2::ParseStatus::Complete), predicate.issue.try(&.message)
    predicate_tree = predicate.tree.not_nil!
    predicate_node = predicate_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    predicate_node.children.size.should eq(2)
    target = predicate_tree.resolve(predicate_node.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    target.children.size.should eq(2)
    target.children.each do |ref|
      predicate_tree.resolve(ref).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end
  end
end
