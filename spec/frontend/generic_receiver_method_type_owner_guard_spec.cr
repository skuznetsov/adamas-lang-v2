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

    def self.parameter_root_valid?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes
      parents = parents(nodes)
      method_index = method_ref.index.to_i32
      method = nodes[method_index]
      signature_index = method.children[1].index.to_i32
      signature = nodes[signature_index]
      parameter_ref = signature.children.find { |ref| nodes[ref.index.to_i32].kind.method_parameter? }
      return false unless parameter_ref
      parameter_index = parameter_ref.index.to_i32
      root_index = nodes[parameter_index].children.first.index.to_i32
      ReceiverMethodGenericAnnotationOwnerValidator.new(nodes, SyntaxSourceLayout.new(tree.revision))
        .valid_parameter_root?(root_index, parameter_index, signature_index, method_index, parents)
    end

    def self.result_root_valid?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes
      parents = parents(nodes)
      method_index = method_ref.index.to_i32
      method = nodes[method_index]
      signature_index = method.children[1].index.to_i32
      signature = nodes[signature_index]
      root_index = signature.children.last.index.to_i32
      ReceiverMethodGenericAnnotationOwnerValidator.new(nodes, SyntaxSourceLayout.new(tree.revision))
        .valid_result_root?(root_index, signature_index, method_index, parents)
    end

    def self.result_root_rejects_nonfinal_generic?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes
      parents = parents(nodes)
      method_index = method_ref.index.to_i32
      method = nodes[method_index]
      signature_index = method.children[1].index.to_i32
      signature = nodes[signature_index]
      parameter_ref = signature.children.find { |ref| nodes[ref.index.to_i32].kind.method_parameter? }
      return false unless parameter_ref
      generic_index = nodes[parameter_ref.index.to_i32].children.first.index.to_i32
      # Model the proposed wrong-slot route for the helper call. The signature
      # does not contain this Generic as its final child, which must fail closed.
      parents[generic_index] = signature_index
      !ReceiverMethodGenericAnnotationOwnerValidator.new(nodes, SyntaxSourceLayout.new(tree.revision))
        .valid_result_root?(generic_index, signature_index, method_index, parents)
    end

    def self.value_application_owner_valid?(tree : SyntaxTree, application_ref : NodeRef) : Bool
      nodes = tree.nodes
      GenericApplicationOwnershipValidator.new(nodes)
        .validate_ownership!(parents(nodes))
        .includes?(application_ref.index.to_i32)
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

  it "keeps visibility, defaults, ivar parameters, and composition denied" do
    denied = [
      {"top-level parameter", "def self.take(values : Array(Int32)) : Int32\n  1\nend\n"},
      {"top-level result", "def self.rows : Array(Int32)\n  1\nend\n"},
      {"visibility-parameter", "class Box\n  private def self.take(values : Array(Int32)) : Int32\n    1\n  end\nend\n"},
      {"visibility-result", "class Box\n  private def self.rows : Array(Int32)\n    1\n  end\nend\n"},
      {"default", "class Box\n  def self.take(values : Array(Int32) = 1) : Int32\n    1\n  end\nend\n"},
      {"untyped", "class Box\n  def self.take(values) : Int32\n    1\n  end\nend\n"},
      {"ivar", "class Box\n  def self.take(@values : Array(Int32)) : Int32\n    1\n  end\nend\n"},
      {"self pseudo-type generic argument", "class Box\n  def self.take(values : Array(self)) : Int32\n    1\n  end\nend\n"},
      {"cast target", "class Box\n  def self.take(value : Int32) : Int32\n    value.as?(Array(Int32))\n  end\nend\n"},
      {"union", "class Box\n  def self.take(values : Array(Int32 | String)) : Int32\n    1\n  end\nend\n"},
      {"group", "class Box\n  def self.rows : Array((Int32 | String))\n    1\n  end\nend\n"},
    ]

    denied.each do |label, source|
      result = receiver_generic_owner_guard_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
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
    AdamasV2::ReceiverGenericOwnerGuardProbe.value_application_owner_valid?(tree, value_application.ref).should be_true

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
    AdamasV2::ReceiverGenericOwnerGuardProbe.parameter_root_valid?(parameter_tree, parameter_method.ref).should be_true
    AdamasV2::ReceiverGenericOwnerGuardProbe.result_root_rejects_nonfinal_generic?(parameter_tree, parameter_method.ref).should be_true

    result_source = "class Box\n  def self.rows : Array(Int32)\n    1\n  end\nend\n"
    result = receiver_generic_owner_guard_parse(result_source, "result-owner-probe")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result_tree = result.tree.not_nil!
    result_method = result_tree.nodes.find { |node| node.kind.method_def? && node.name == "rows" }.not_nil!
    AdamasV2::ReceiverGenericOwnerGuardProbe.result_root_valid?(result_tree, result_method.ref).should be_true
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
