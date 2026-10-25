require "../spec_helper"

private def typed_instance_initializer_result(source : String, key : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-instance-initializer", "mem://typed-instance-initializer/#{key}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def typed_instance_initializer_tree(source : String, key : String) : AdamasV2::SyntaxTree
  result = typed_instance_initializer_result(source, key)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

private def typed_instance_initializer_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def typed_instance_initializer_clone(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  is_struct : Bool = node.is_struct,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    node.external_parameter_name,
    node.float_literal
  )
end

private def typed_instance_initializer_rebuild(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def typed_instance_initializer_rebase_source(
  tree : AdamasV2::SyntaxTree,
  source_bytes : Slice(UInt8),
  key : String,
  target_ref : AdamasV2::NodeRef? = nil,
  target_kind : AdamasV2::SyntaxNodeKind? = nil,
  target_name : String? = nil,
) : AdamasV2::SyntaxTree
  if target_ref && (target_kind.nil? || target_name.nil?)
    raise "target override requires a node kind and name"
  end

  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source_bytes)
  arena = AdamasV2::ArenaId.create(revision, key)
  remap_span = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  end
  nodes = tree.nodes.map do |node|
    is_target = target_ref.try { |ref| node.ref == ref } == true
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, remap_span.call(parameter.name_span))
    end
    external_name = node.external_parameter_name.try do |metadata|
      AdamasV2::ExternalParameterNameMetadata.new(metadata.name, remap_span.call(metadata.span))
    end
    AdamasV2::SyntaxNode.new(
      ref,
      is_target ? target_kind.not_nil! : node.kind,
      remap_span.call(node.span),
      is_target ? target_name.not_nil! : node.name,
      node.value,
      children,
      node.call_form,
      is_target ? nil : node.name_span.try { |span| remap_span.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| remap_span.call(span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| remap_span.call(span) },
      node.multi_assignment_layout,
      external_name,
      node.float_literal
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def typed_instance_initializer_property_ivar_forgery(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  property = tree.nodes.find do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::NominalProperty
  end.not_nil!
  declaration = tree.resolve(property.children.first)
  target = tree.resolve(declaration.children.first)
  raise "property target fixture changed" unless target.kind.var? && target.name == "count"
  raise "property target fixture width changed" unless target.span.end_byte - target.span.start_byte == 5

  # Keep offsets fixed while giving the property argument an authentic IVar
  # spelling. This tests a source-owned TypeDeclaration under the wrong owner.
  source_bytes = tree.revision.bytes
  "@x___".to_slice.each_with_index do |byte, index|
    source_bytes[target.span.start_byte.to_i + index] = byte
  end
  typed_instance_initializer_rebase_source(
    tree,
    source_bytes,
    "typed-instance-property-owner-forgery",
    target.ref,
    AdamasV2::SyntaxNodeKind::InstanceVariable,
    "@x___"
  )
end

private def typed_instance_initializer_declaration(tree : AdamasV2::SyntaxTree, name : String) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.type_declaration? && node.children.size == 3 &&
      tree.resolve(node.children.first).kind.instance_variable? &&
      tree.resolve(node.children.first).name == name
  end.not_nil!
end

describe "typed direct instance-variable initializers" do
  it "keeps recursive type and ordinary initializer value in distinct ordered slots" do
    source = <<-CR
      struct Probe(T)
        @head : Pointer(T) = Pointer(T).null
        @nested : Array(Pointer(T)) = Array(Pointer(T)).new(1, Pointer(T).null)
        @factory : Class = Array(Int32)
        @plain : T
      end
      CR
    tree = typed_instance_initializer_tree(source, "recursive-pointer")

    head = typed_instance_initializer_declaration(tree, "@head")
    head.children.size.should eq(3)
    target = tree.resolve(head.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@head")
    type = tree.resolve(head.children[1])
    type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    typed_instance_initializer_text(tree, type).should eq("Pointer(T)")
    value = tree.resolve(head.children[2])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    value.name.should eq("null")
    typed_instance_initializer_text(tree, value).should eq("Pointer(T).null")
    value_receiver = tree.resolve(value.children.first)
    value_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::GenericApplication)
    typed_instance_initializer_text(tree, value_receiver).should eq("Pointer(T)")
    typed_instance_initializer_text(tree, head).should eq("@head : Pointer(T) = Pointer(T).null")
    head.span.start_byte.should eq(target.span.start_byte)
    head.span.end_byte.should eq(value.span.end_byte)
    type.span.end_byte.should be < value.span.start_byte

    nested = typed_instance_initializer_declaration(tree, "@nested")
    nested.children.size.should eq(3)
    nested_type = tree.resolve(nested.children[1])
    nested_value = tree.resolve(nested.children[2])
    nested_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nested_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    nested_value.name.should eq("new")
    tree.resolve(nested_value.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericApplication)
    typed_instance_initializer_text(tree, nested).should eq("@nested : Array(Pointer(T)) = Array(Pointer(T)).new(1, Pointer(T).null)")

    factory = typed_instance_initializer_declaration(tree, "@factory")
    factory_value = tree.resolve(factory.children[2])
    factory_value.kind.should eq(AdamasV2::SyntaxNodeKind::GenericApplication)
    typed_instance_initializer_text(tree, factory_value).should eq("Array(Int32)")

    plain = tree.nodes.find do |node|
      node.kind.type_declaration? && node.children.size == 2 &&
        tree.resolve(node.children.first).kind.instance_variable? &&
        tree.resolve(node.children.first).name == "@plain"
    end.not_nil!
    plain.children.size.should eq(2)
    typed_instance_initializer_text(tree, plain).should eq("@plain : T")
    tree.nodes.any? { |node| node.kind.var? && node.name == "head" }.should be_false
    tree.nodes.any? { |node| node.kind.typed_local_declaration? && node.name == "head" }.should be_false
  end

  it "keeps a property default separate from a direct instance-variable initializer" do
    source = <<-CR
      class PropertyProbe
        @value : Int32 = 1
        property count : Int32 = 2
      end
      CR
    tree = typed_instance_initializer_tree(source, "property-is-independent")
    direct = typed_instance_initializer_declaration(tree, "@value")
    direct.children.size.should eq(3)
    property = tree.nodes.find(&.kind.call?).not_nil!
    property.call_form.should eq(AdamasV2::CallForm::NominalProperty)
    property.name.should eq("property")
    property.children.size.should eq(1)
    property_declaration = tree.resolve(property.children.first)
    property_declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    property_declaration.children.size.should eq(3)
    tree.resolve(property_declaration.children.first).name.should eq("count")
    tree.nodes.count { |node| node.kind.type_declaration? && node.children.size == 3 }.should eq(2)
  end

  it "keeps class and module initializer owners source-distinct" do
    {
      {"class", "ClassProbe", AdamasV2::SyntaxNodeKind::ClassDef},
      {"module", "ModuleProbe", AdamasV2::SyntaxNodeKind::ModuleDef},
    }.each_with_index do |(keyword, name, owner_kind), index|
      source = "#{keyword} #{name}\n  @head : Int32 = 7\nend\n"
      tree = typed_instance_initializer_tree(source, "owner-#{index}")
      owner = tree.nodes.find { |node| node.kind == owner_kind }.not_nil!
      body = tree.resolve(owner.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      declaration = typed_instance_initializer_declaration(tree, "@head")
      body.children.should contain(declaration.ref)
      tree.resolve(declaration.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
      typed_instance_initializer_text(tree, declaration).should eq("@head : Int32 = 7")
    end
  end

  it "keeps a following untyped assignment separate from a two-slot declaration" do
    source = "class Probe\n  @head : Int32\n  @head = 7\nend\n"
    tree = typed_instance_initializer_tree(source, "typed-then-untyped")
    declaration = tree.nodes.find do |node|
      node.kind.type_declaration? && node.children.size == 2 &&
        tree.resolve(node.children.first).name == "@head"
    end.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    tree.resolve(declaration.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    assignment.span.start_byte.should be > declaration.span.end_byte
    tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    tree.nodes.any? { |node| node.kind.var? && node.name == "head" }.should be_false
  end

  it "uses an ambient local as the initializer without making the field target a local" do
    source = <<-CR
      class Probe
        seed = 1
        @head : Int32 = seed
      end
      CR
    tree = typed_instance_initializer_tree(source, "ambient-initializer-local")
    declaration = typed_instance_initializer_declaration(tree, "@head")
    initializer = tree.resolve(declaration.children[2])
    initializer.kind.var?.should be_true
    initializer.name.should eq("seed")
    tree.nodes.any? { |node| node.kind.var? && node.name == "head" }.should be_false
  end

  it "retains the local binding made by an assignment-valued initializer" do
    source = <<-CR
      class Probe
        @head : Int32 = fresh = 1
        fresh
      end
      CR
    tree = typed_instance_initializer_tree(source, "assignment-initializer-local")
    declaration = typed_instance_initializer_declaration(tree, "@head")
    initializer = tree.resolve(declaration.children[2])
    initializer.kind.assign?.should be_true
    initializer.children.size.should eq(2)
    target = tree.resolve(initializer.children.first)
    target.kind.var?.should be_true
    target.name.should eq("fresh")
    later_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "fresh" && node.span.start_byte > declaration.span.end_byte
    end.not_nil!
    typed_instance_initializer_text(tree, later_read).should eq("fresh")
    tree.nodes.any? { |node| node.kind.var? && node.name == "head" }.should be_false
  end

  it "keeps the parsed initializer outside scalar lowering" do
    source = "class NativeGuardProbe\n  @value : Int32 = 1\nend\n"
    tree = typed_instance_initializer_tree(source, "scalar-refusal")
    declaration = typed_instance_initializer_declaration(tree, "@value")
    lowering = AdamasV2::ScalarLowerer.new(tree.revision).lower_roots(tree, [declaration.ref], declaration.span)

    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "accepts value-leading trivia after equals but rejects trivia that moves equals past the type" do
    after_equals = "class Probe\n  @head : Int32 = # initializer follows\n    7\nend\n"
    tree = typed_instance_initializer_tree(after_equals, "trivia-after-equals")
    declaration = typed_instance_initializer_declaration(tree, "@head")
    typed_instance_initializer_text(tree, declaration).should eq("@head : Int32 = # initializer follows\n    7")

    before_equals = "class Probe\n  @head : Int32\n    = 7\nend\n"
    result = typed_instance_initializer_result(before_equals, "trivia-before-equals")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.issue.should_not be_nil

    comment_before_equals = "class Probe\n  @head : Int32 # declaration ends here\n    = 7\nend\n"
    comment_result = typed_instance_initializer_result(comment_before_equals, "comment-before-equals")
    comment_result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    comment_result.tree.should be_nil
    comment_result.issue.should_not be_nil
  end

  it "rejects missing, malformed, and reversed type/value forms" do
    {
      "class Probe\n  @head : = Pointer(Int32).null\nend\n",
      "class Probe\n  @head : Pointer( = Pointer(Int32).null\nend\n",
      "class Probe\n  @head : Pointer(Int32) =\nend\n",
      "class Probe\n  @head = Pointer(Int32).null : Pointer(Int32)\nend\n",
    }.each_with_index do |source, index|
      result = typed_instance_initializer_result(source, "invalid-#{index}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil, source
      result.issue.should_not be_nil
    end
  end

  it "rejects forged type, value, owner, and initializer-span relationships" do
    source = "class Probe\n  @head : Pointer(Int32) = Pointer(Int32).null\nend\n"
    tree = typed_instance_initializer_tree(source, "forged-relationships")
    declaration = typed_instance_initializer_declaration(tree, "@head")
    _, type_ref, _ = declaration.children

    type = tree.resolve(type_ref)
    forged_type_kind = typed_instance_initializer_clone(type, kind: AdamasV2::SyntaxNodeKind::GenericApplication)
    expect_raises(ArgumentError) { typed_instance_initializer_rebuild(tree, forged_type_kind) }

    source_with_direct_generic_value = "class Probe\n  @factory : Class = Array(Int32)\nend\n"
    generic_tree = typed_instance_initializer_tree(source_with_direct_generic_value, "forged-value-role")
    generic_decl = typed_instance_initializer_declaration(generic_tree, "@factory")
    generic_value = generic_tree.resolve(generic_decl.children[2])
    forged_value_kind = typed_instance_initializer_clone(generic_value, kind: AdamasV2::SyntaxNodeKind::GenericType)
    expect_raises(ArgumentError) { typed_instance_initializer_rebuild(generic_tree, forged_value_kind) }

    type = tree.resolve(type_ref)
    truncated = AdamasV2::SourceSpan.new(tree.revision, declaration.span.start_byte, type.span.end_byte)
    missing_initializer_span = typed_instance_initializer_clone(declaration, span: truncated)
    expect_raises(ArgumentError) { typed_instance_initializer_rebuild(tree, missing_initializer_span) }

    property_source = "class Probe\n  property count : Int32 = 1\nend\n"
    property_tree = typed_instance_initializer_tree(property_source, "forged-property-owner")
    owner_error = expect_raises(ArgumentError) do
      typed_instance_initializer_property_ivar_forgery(property_tree)
    end
    owner_error.message.not_nil!.should eq("Property TypeDeclaration requires Var, type, and an optional initializer")
  end

  it "rejects a source-backed initializer node hidden by a comment" do
    source = "class Probe\n  @head : Int32 =  7\nend\n"
    tree = typed_instance_initializer_tree(source, "initializer-comment-source")
    commented_bytes = tree.revision.bytes
    equals = String.new(commented_bytes).index('=').not_nil!
    commented_bytes[equals + 1] = '#'.ord.to_u8
    error = expect_raises(ArgumentError) do
      typed_instance_initializer_rebase_source(
        tree,
        commented_bytes,
        "initializer-hidden-by-comment"
      )
    end
    error.message.not_nil!.should eq("TypeDeclaration requires a variable target, recursive type slot, and exact optional initializer layout")
  end
end
