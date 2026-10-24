require "../spec_helper"

private def generic_ivar_parameter_guard_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-ivar-parameter-guard", "mem://generic-ivar-parameter-guard/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_ivar_parameter_guard_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_ivar_parameter_guard_expect_tree_free_unsupported(source : String) : AdamasV2::ParseIssue
  result = generic_ivar_parameter_guard_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue
end

private def generic_ivar_parameter_guard_forge_grouped_generic(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  original = String.new(tree.revision.bytes)
  type_text = "Array(Int32)"
  type_start = original.index(type_text).not_nil!.to_i64
  type_end = type_start + type_text.bytesize.to_i64
  source = original.sub(type_text, "(#{type_text})")
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-ivar-forged-group", "mem://generic-ivar-parameter-guard/forged-group", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "generic-ivar-forged-group")
  nodes = [] of AdamasV2::SyntaxNode
  remapped = Array(AdamasV2::NodeRef?).new(tree.nodes.size, nil)

  shift_start = ->(offset : Int64) do
    offset + (offset >= type_start ? 1_i64 : 0_i64) + (offset >= type_end ? 1_i64 : 0_i64)
  end
  shift_end = ->(offset : Int64) do
    offset + (offset >= type_start ? 1_i64 : 0_i64) + (offset > type_end ? 1_i64 : 0_i64)
  end
  remap_span = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, shift_start.call(span.start_byte), shift_end.call(span.end_byte))
  end

  tree.nodes.each_with_index do |node, old_index|
    children = [] of AdamasV2::NodeRef
    node.children.each do |child|
      children << remapped[child.index.to_i32].not_nil!
    end

    if node.kind.instance_variable_parameter? && (generic_ref = children.first?)
      generic = nodes[generic_ref.index.to_i32]
      if generic.kind.generic_type?
        grouped_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
        grouped_span = AdamasV2::SourceSpan.new(revision, type_start, type_end + 2)
        nodes << AdamasV2::SyntaxNode.new(
          grouped_ref,
          AdamasV2::SyntaxNodeKind::GroupedType,
          grouped_span,
          nil,
          nil,
          [generic_ref]
        )
        children[0] = grouped_ref
      end
    end

    new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    mapped_span = remap_span.call(node.span)
    if node.kind.instance_variable_parameter? && node.span.end_byte == type_end
      mapped_span = AdamasV2::SourceSpan.new(revision, mapped_span.start_byte, type_end + 2)
    end
    nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      node.kind,
      mapped_span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| remap_span.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| remap_span.call(span) },
      node.integer_literal
    )
    remapped[old_index] = new_ref
  end

  AdamasV2::SyntaxTree.new(revision, arena, remapped[tree.root.index.to_i32].not_nil!, nodes)
end

private def generic_ivar_parameter_guard_retag_defaulted_generic_as_ivar(tree : AdamasV2::SyntaxTree) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  original = String.new(tree.revision.bytes)
  parameter_index = tree.nodes.index do |node|
    node.kind.method_parameter? && node.name == "value" && node.children.size == 2
  end.not_nil!
  parameter = tree.nodes[parameter_index]
  name_span = parameter.name_span.not_nil!
  insertion = name_span.start_byte
  original_name = String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i])
  original_name.should eq("value")
  source = original.sub("value : Array(Int32)? = nil", "@value : Array(Int32)? = nil")
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-ivar-forged-default", "mem://generic-ivar-parameter/forged-default", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "generic-ivar-forged-default")
  nodes = [] of AdamasV2::SyntaxNode
  remapped = Array(AdamasV2::NodeRef?).new(tree.nodes.size, nil)

  shift_start = ->(offset : Int64) { offset + (offset > insertion ? 1_i64 : 0_i64) }
  shift_end = ->(offset : Int64) { offset + (offset > insertion ? 1_i64 : 0_i64) }
  remap_span = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, shift_start.call(span.start_byte), shift_end.call(span.end_byte))
  end

  tree.nodes.each_with_index do |node, old_index|
    children = node.children.map { |child| remapped[child.index.to_i32].not_nil! }
    new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    new_kind = old_index == parameter_index ? AdamasV2::SyntaxNodeKind::InstanceVariableParameter : node.kind
    new_name = node.name
    nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      new_kind,
      remap_span.call(node.span),
      new_name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| remap_span.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| remap_span.call(span) },
      node.integer_literal
    )
    remapped[old_index] = new_ref
  end

  {revision, arena, remapped[tree.root.index.to_i32].not_nil!, nodes}
end

private def generic_ivar_parameter_guard_forge_visibility_wrapper(
  tree : AdamasV2::SyntaxTree,
  visibility_gap : String = " ",
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  original = String.new(tree.revision.bytes)
  method_index = tree.nodes.index { |node| node.kind.method_def? && node.name == "build" }.not_nil!
  method = tree.nodes[method_index]
  insertion = method.span.start_byte
  visibility_prefix = "private#{visibility_gap}"
  source = original.sub("def build", "#{visibility_prefix}def build")
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-ivar-forged-visibility", "mem://generic-ivar-parameter/forged-visibility", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "generic-ivar-forged-visibility")
  nodes = [] of AdamasV2::SyntaxNode
  remapped = Array(AdamasV2::NodeRef?).new(tree.nodes.size, nil)
  wrapper_refs = Array(AdamasV2::NodeRef?).new(tree.nodes.size, nil)
  prefix_bytes = visibility_prefix.bytesize.to_i64

  shift_start = ->(offset : Int64, node : AdamasV2::SyntaxNode) do
    offset + ((offset > insertion || (offset == insertion && node.ref.index == method.ref.index)) ? prefix_bytes : 0_i64)
  end
  shift_end = ->(offset : Int64) { offset + (offset > insertion ? prefix_bytes : 0_i64) }
  remap_span = ->(span : AdamasV2::SourceSpan, node : AdamasV2::SyntaxNode) do
    AdamasV2::SourceSpan.new(revision, shift_start.call(span.start_byte, node), shift_end.call(span.end_byte))
  end

  tree.nodes.each_with_index do |node, old_index|
    children = node.children.map do |child|
      child_index = child.index.to_i32
      if node.kind.nominal_body? && child_index == method_index
        wrapper_refs[child_index].not_nil!
      else
        remapped[child_index].not_nil!
      end
    end
    new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    mapped_span = remap_span.call(node.span, node)
    nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      node.kind,
      mapped_span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| remap_span.call(span, node) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| remap_span.call(span, node) },
      node.integer_literal
    )
    remapped[old_index] = new_ref

    if old_index == method_index
      wrapper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      wrapper_span = AdamasV2::SourceSpan.new(revision, insertion, mapped_span.end_byte)
      nodes << AdamasV2::SyntaxNode.new(
        wrapper_ref,
        AdamasV2::SyntaxNodeKind::VisibilityModifier,
        wrapper_span,
        nil,
        nil,
        [new_ref],
        nil,
        nil,
        false,
        false,
        false,
        AdamasV2::DeclarationVisibility::Private
      )
      wrapper_refs[old_index] = wrapper_ref
    end
  end

  {revision, arena, remapped[tree.root.index.to_i32].not_nil!, nodes}
end

describe "Generic instance-variable parameter boundary guards" do
  it "admits a Nilable(Generic) instance-variable parameter default with exact source shape" do
    source = "class Box\n  def build(@items : Array(Int32)? = nil)\n  end\nend\n"
    result = generic_ivar_parameter_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "build" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariableParameter)
    parameter.name.should eq("items")
    parameter.children.size.should eq(2)
    name_span = parameter.name_span.not_nil!
    String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("@items")
    nullable = tree.resolve(parameter.children.first)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic = tree.resolve(nullable.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_ivar_parameter_guard_text(tree, generic).should eq("Array(Int32)")
    tree.resolve(generic.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    generic_ivar_parameter_guard_text(tree, parameter).should eq("@items : Array(Int32)? = nil")
  end

  it "preserves an ordinary MethodParameter Nilable(Generic) default" do
    source = "class Box\n  def take(value : Array(Int32)? = nil)\n  end\nend\n"
    result = generic_ivar_parameter_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    parameter.children.size.should eq(2)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(restriction.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end

  it "preserves GenericType in existing stored-field and getter TypeDeclaration owners" do
    source = "class Box\n  @items : Array(Int32)\n  getter values : Hash(String, Int32)\nend\n"
    result = generic_ivar_parameter_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    field = tree.nodes.find do |node|
      node.kind.type_declaration? && tree.resolve(node.children.first).kind.instance_variable?
    end.not_nil!
    field.children.size.should eq(2)
    tree.resolve(field.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    declaration = tree.resolve(getter.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    generic_ivar_parameter_guard_text(tree, declaration).should eq("values : Hash(String, Int32)")
    tree.resolve(declaration.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "preserves captured Path and Nilable defaults on direct instance-variable parameters" do
    source = "class Box\n  def initialize(@budget : ParseBudget = ParseBudget.new, @value : UInt64? = nil)\n  end\nend\n"
    result = generic_ivar_parameter_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "initialize" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.children.size.should eq(2)
    signature.children.each do |ref|
      parameter = tree.resolve(ref)
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariableParameter)
      parameter.children.size.should eq(2)
      tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    end
  end

  it "admits recursive Generic arguments in an IVar parameter type slot" do
    union_source = "class Box\n  def build(@items : Array(Int32 | String))\n  end\nend\n"
    grouped_source = "class Box\n  def build(@items : Array((Int32)))\n  end\nend\n"

    union_result = generic_ivar_parameter_guard_parse(union_source)
    union_result.status.should eq(AdamasV2::ParseStatus::Complete), union_result.issue.try(&.message)
    union_tree = union_result.tree.not_nil!
    union_parameter = union_tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    union_parameter.children.size.should eq(1)
    union_generic = union_tree.resolve(union_parameter.children.first)
    union_generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    union_tree.resolve(union_generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    generic_ivar_parameter_guard_text(union_tree, union_generic).should eq("Array(Int32 | String)")

    grouped_result = generic_ivar_parameter_guard_parse(grouped_source)
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    grouped_parameter = grouped_tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    grouped_generic = grouped_tree.resolve(grouped_parameter.children.first)
    grouped_generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    grouped = grouped_tree.resolve(grouped_generic.children.last)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    generic_ivar_parameter_guard_text(grouped_tree, grouped).should eq("(Int32)")
    grouped_tree.resolve(grouped.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "accepts a source-authentic Grouped Generic IVar mutation with exact source spans" do
    donor_source = "class Box\n  def build(@items : Array(Int32))\n  end\nend\n"
    donor = generic_ivar_parameter_guard_parse(donor_source)
    donor.status.should eq(AdamasV2::ParseStatus::Complete), donor.issue.try(&.message)
    donor_tree = donor.tree.not_nil!
    donor_tree.nodes.any? { |node| node.kind.instance_variable_parameter? }.should be_true
    donor_tree.nodes.any? { |node| node.kind.generic_type? }.should be_true

    forged_tree = generic_ivar_parameter_guard_forge_grouped_generic(donor_tree)
    forged_parameter = forged_tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    generic_ivar_parameter_guard_text(forged_tree, forged_parameter).should eq("@items : (Array(Int32))")
    grouped = forged_tree.resolve(forged_parameter.children.first)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    generic = forged_tree.resolve(grouped.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_ivar_parameter_guard_text(forged_tree, grouped).should eq("(Array(Int32))")
    forged_tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "accepts a source-authentic defaulted Nilable(Generic) IVar parameter tree" do
    source = "class Box\n  def take(value : Array(Int32)? = nil)\n  end\nend\n"
    donor = generic_ivar_parameter_guard_parse(source)
    donor.status.should eq(AdamasV2::ParseStatus::Complete), donor.issue.try(&.message)
    donor_tree = donor.tree.not_nil!
    donor_tree.nodes.any? { |node| node.kind.method_parameter? && node.name == "value" }.should be_true
    donor_tree.nodes.any? { |node| node.kind.parameter_default? }.should be_true

    revision, arena, root, nodes = generic_ivar_parameter_guard_retag_defaulted_generic_as_ivar(donor_tree)
    parameter = nodes.find { |node| node.kind.instance_variable_parameter? }.not_nil!
    parameter.name.should eq("value")
    parameter.children.size.should eq(2)
    String.new(revision.bytes[parameter.name_span.not_nil!.start_byte.to_i...parameter.name_span.not_nil!.end_byte.to_i]).should eq("@value")
    nodes.any? { |node| node.kind.parameter_default? }.should be_true

    tree = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.name.should eq("value")
    generic_ivar_parameter_guard_text(tree, parameter).should eq("@value : Array(Int32)? = nil")
    nullable = tree.resolve(parameter.children.first)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic = tree.resolve(nullable.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_ivar_parameter_guard_text(tree, generic).should eq("Array(Int32)")
    tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end

  it "admits a source-authentic visibility wrapper around a Generic IVar MethodDef" do
    source = "class Box\n  def build(@items : Array(Int32))\n  end\nend\n"
    donor = generic_ivar_parameter_guard_parse(source)
    donor.status.should eq(AdamasV2::ParseStatus::Complete), donor.issue.try(&.message)
    donor_tree = donor.tree.not_nil!
    donor_method = donor_tree.nodes.find { |node| node.kind.method_def? && node.name == "build" }.not_nil!
    donor_tree.nodes.find(&.kind.nominal_body?).not_nil!.children.should contain(donor_method.ref)

    revision, arena, root, nodes = generic_ivar_parameter_guard_forge_visibility_wrapper(donor_tree)
    wrapper = nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    String.new(revision.bytes[wrapper.span.start_byte.to_i...wrapper.span.end_byte.to_i]).should start_with("private def build(@items : Array(Int32))")
    wrapped_method = nodes[wrapper.children.first.index.to_i32]
    wrapped_method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)

    tree = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    tree.nodes.any? { |node| node.kind.generic_type? }.should be_true
    tree.nodes.any? { |node| node.kind.instance_variable_parameter? }.should be_true
    tree.nodes.find(&.kind.visibility_modifier?).not_nil!.children.should eq([wrapped_method.ref])
  end

  it "rejects forged visibility wrappers whose keyword gap crosses a newline" do
    donor = generic_ivar_parameter_guard_parse("class Box\n  def build(@items : Array(Int32))\n  end\nend\n")
    donor.status.should eq(AdamasV2::ParseStatus::Complete), donor.issue.try(&.message)
    donor_tree = donor.tree.not_nil!

    {" ", "\t", " \t"}.each do |gap|
      horizontal = generic_ivar_parameter_guard_forge_visibility_wrapper(donor_tree, gap)
      horizontal_tree = AdamasV2::SyntaxTree.new(horizontal[0], horizontal[1], horizontal[2], horizontal[3])
      horizontal_tree.nodes.any? { |node| node.kind.visibility_modifier? }.should be_true
    end

    {"\n  ", " # comment\n  "}.each do |gap|
      forged = generic_ivar_parameter_guard_forge_visibility_wrapper(donor_tree, gap)
      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(forged[0], forged[1], forged[2], forged[3])
      end
      error.message.should eq("receiver-free MethodDef must be a root definition or a nominal body member")
    end
  end

  it "keeps receiver-qualified IVar parameters on their existing earlier rejection path" do
    source = "class Box\n  def self.take(@items : Array(Int32))\n  end\nend\n"
    issue = generic_ivar_parameter_guard_expect_tree_free_unsupported(source)
    issue.message.should eq("receiver-qualified methods require ordinary parameters with supported restrictions")
    range = issue.range.as(AdamasV2::SourceSpan)
    target_start = source.index("@items").not_nil!.to_i64
    range.start_byte.should eq(target_start)
    range.end_byte.should eq(target_start + "@items".bytesize)
  end

  it "admits typed Generic IVar parameters through private and protected wrappers" do
    private_source = "class Box\n  private def build(@items : Array(Int32))\n  end\nend\n"
    protected_source = "class Box\n  protected def build(@items : Array(Int32))\n  end\nend\n"

    {private_source, protected_source}.each_with_index do |source, index|
      result = generic_ivar_parameter_guard_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "build" }.not_nil!
      method.children.size.should eq(2)
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
      tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      tree.nodes.find { |node| node.kind.visibility_modifier? && node.children == [method.ref] }.not_nil!.visibility.should eq(
        index == 0 ? AdamasV2::DeclarationVisibility::Private : AdamasV2::DeclarationVisibility::Protected
      )
    end
  end

  it "does not transfer the nominal MethodDef permission to a function parameter" do
    source = "def build(@items : Array(Int32))\nend\n"
    generic_ivar_parameter_guard_expect_tree_free_unsupported(source)
  end
end
