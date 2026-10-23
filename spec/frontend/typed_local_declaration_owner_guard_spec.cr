require "../spec_helper"

private def typed_local_guard_result(source : String, key : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-local-owner-guards", "mem://typed-local/guards/#{key}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def expect_typed_local_denied(source : String, key : String) : Nil
  result = typed_local_guard_result(source, key)
  result.status.complete?.should be_false, key
  result.tree.should be_nil
  result.issue.should_not be_nil
end

private def typed_local_guard_clone(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    name,
    node.value,
    children,
    node.call_form,
    node.name_span,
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

private def typed_local_guard_suffix_forgery(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
  target_ref = declaration.children.first
  target = tree.resolve(target_ref)
  source_bytes = tree.revision.bytes
  target_spelling = String.new(source_bytes[target.span.start_byte.to_i...target.span.end_byte.to_i])
  raise "suffix forgery fixture target changed: #{target_spelling}" unless target_spelling == "value_"

  # Keep every byte offset stable while replacing a valid six-byte identifier
  # with a source-authentic suffixed spelling of the same width.
  source_bytes[target.span.end_byte.to_i - 1] = '?'.ord.to_u8
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source_bytes)
  arena = AdamasV2::ArenaId.create(revision, "typed-local-suffix-forgery")
  remap_span = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  end
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, remap_span.call(parameter.name_span))
    end
    name = node.ref == target_ref ? "value?" : node.name
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      remap_span.call(node.span),
      name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| remap_span.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| remap_span.call(span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| remap_span.call(span) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def typed_local_guard_no_postcolon_space_forgery(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
  target = tree.resolve(declaration.children.first)
  type = tree.resolve(declaration.children[1])
  source_bytes = tree.revision.bytes
  gap = String.new(source_bytes[target.span.end_byte.to_i...type.span.start_byte.to_i])
  raise "colon-spacing fixture changed: #{gap.inspect}" unless gap == " : "

  # Move the single post-colon space before the colon without changing any
  # source offsets. The old node spans still authenticate every child, while
  # the declaration no longer has Pin's required whitespace after ':'.
  colon = target.span.end_byte.to_i + 1
  raise "colon-spacing fixture changed" unless source_bytes[colon] == ':'.ord.to_u8 && source_bytes[colon + 1] == ' '.ord.to_u8
  source_bytes[colon] = ' '.ord.to_u8
  source_bytes[colon + 1] = ':'.ord.to_u8

  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source_bytes)
  arena = AdamasV2::ArenaId.create(revision, "typed-local-colon-spacing-forgery")
  remap_span = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  end
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, remap_span.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      remap_span.call(node.span),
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
      node.integer_literal,
      parameters,
      node.header_span.try { |span| remap_span.call(span) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

module AdamasV2
  # The production owner validator is private and consumes only a parent map
  # built by SyntaxTreeValidator. These probes exercise its slot/owner branch
  # directly; constructor probes below separately test authenticated trees.
  class TypedLocalDeclarationOwnerGuardProbe
    def self.parent_index(nodes : Array(SyntaxNode)) : Array(Int32)
      parents = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end
      parents
    end

    def self.valid?(revision : SourceRevision, nodes : Array(SyntaxNode), parents : Array(Int32)) : Bool
      TypedLocalDeclarationOwnershipValidator.new(nodes, SyntaxSourceLayout.new(revision)).validate_ownership!(parents)
      true
    rescue ArgumentError
      false
    end

    def self.with_children(node : SyntaxNode, children : Array(NodeRef)) : SyntaxNode
      SyntaxNode.new(
        node.ref, node.kind, node.span, node.name, node.value, children, node.call_form,
        node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
        node.visibility, node.end_span, node.integer_literal, node.block_parameters, node.header_span
      )
    end
  end
end

describe "typed local owner and type escapes" do
  it "rejects the same declaration at top level" do
    expect_typed_local_denied("value : Int32 = 1\n", "top-level")
  end

  it "rejects a nested control-body declaration" do
    expect_typed_local_denied("class Probe\n  def run\n    if true\n      value : Int32 = 1\n    end\n  end\nend\n", "control-body")
  end

  it "rejects a receiver-qualified method body declaration" do
    expect_typed_local_denied("class Probe\n  def self.run\n    value : Int32 = 1\n  end\nend\n", "receiver-method")
  end

  it "rejects a top-level function body declaration" do
    expect_typed_local_denied("def run() : Int32\n  value : Int32 = 1\n  value\nend\n", "function-body")
  end

  it "rejects a case-arm declaration" do
    expect_typed_local_denied("class Probe\n  def run\n    case 1\n    when 1\n      value : Int32 = 1\n    end\n  end\nend\n", "case-arm")
  end

  it "admits recursive typed-local types while rejecting unrelated owner and layout escapes" do
    {
      {"Array(Int32)", "GenericType"},
      {"Int32 | String", "UnionType"},
      {"(Int32)", "GroupedType"},
      {"Int32??", "NilableType"},
    }.each_with_index do |row, index|
      type_text, expected_kind = row
      source = "class Probe\n  def run\n    value : #{type_text} = 1\n  end\nend\n"
      result = typed_local_guard_result(source, "recursive-type-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
      declaration.children.size.should eq(3)
      type = tree.resolve(declaration.children[1])
      type.kind.to_s.should eq(expected_kind)
      type.span.validate_for!(tree.revision)
      String.new(tree.revision.bytes[type.span.start_byte.to_i...type.span.end_byte.to_i]).should eq(type_text)
      initializer = tree.resolve(declaration.children[2])
      initializer.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      tree.resolve(declaration.children.first).name.should eq("value")
      if expected_kind == "GenericType"
        type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
      elsif expected_kind == "UnionType"
        type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
      elsif expected_kind == "GroupedType"
        tree.resolve(type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      else
        inner = tree.resolve(type.children.first)
        inner.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
        tree.resolve(inner.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      end
    end

    [
      {"class Probe\n  def run\n    receiver.call do\n      value : Int32 = 1\n    end\n  end\nend\n", "call-block"},
      {"class Probe\n  def run\n    @value : Int32 = 1\n  end\nend\n", "ivar-target"},
      {"class Probe\n  def run\n    value : Int32\n  end\nend\n", "missing-initializer"},
      {"class Probe\n  def run\n    value : Int32 =\n      1\n  end\nend\n", "multiline-initializer"},
      {"class Probe\n  def run\n    value # comment\n      : Int32 = 1\n  end\nend\n", "comment-before-colon"},
      {"class Probe\n  def run\n    value : Int32 # comment\n      = 1\n  end\nend\n", "comment-before-equals"},
    ].each do |source, key|
      expect_typed_local_denied(source, key)
    end
  end

  it "admits ordinary self as a typed-local initializer value" do
    source = "class Probe\n  def run\n    value : Self = self\n  end\nend\n"
    result = typed_local_guard_result(source, "self-value-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    target = tree.resolve(declaration.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("value")
    type = tree.resolve(declaration.children[1])
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(tree.revision.bytes[type.span.start_byte.to_i...type.span.end_byte.to_i]).should eq("Self")
    initializer = tree.resolve(declaration.children[2])
    initializer.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    initializer.name.should eq("self")
    String.new(tree.revision.bytes[initializer.span.start_byte.to_i...initializer.span.end_byte.to_i]).should eq("self")
  end

  it "admits call blocks as ordinary typed-local initializer values" do
    brace_rhs = "current_marker(\"}\") { |token| token.kind.right_brace? }"
    assignment_source = "class Probe\n  def run\n    @receiver.work() do\n      closing = #{brace_rhs}\n    end\n  end\nend\n"
    assignment = typed_local_guard_result(assignment_source, "brace-grant-assignment-control")
    assignment.status.should eq(AdamasV2::ParseStatus::Complete), assignment.issue.try(&.message)
    assignment_tree = assignment.tree.not_nil!
    assignment_node = assignment_tree.nodes.find(&.kind.assign?).not_nil!
    brace_wrapper = assignment_tree.nodes.find(&.kind.call_with_block?).not_nil!
    assignment_node.children.last.should eq(brace_wrapper.ref)

    typed_source = "class Probe\n  def run\n    closing : Bool = #{brace_rhs}\n  end\nend\n"
    typed = typed_local_guard_result(typed_source, "brace-grant-typed-initializer")
    typed.status.should eq(AdamasV2::ParseStatus::Complete), typed.issue.try(&.message)
    typed_tree = typed.tree.not_nil!
    declaration = typed_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    target = typed_tree.resolve(declaration.children[0])
    target.kind.var?.should be_true
    target.name.should eq("closing")
    type = typed_tree.resolve(declaration.children[1])
    type.kind.path?.should be_true
    value = typed_tree.resolve(declaration.children[2])
    value.kind.call_with_block?.should be_true
    value.children.size.should eq(2)
    call = typed_tree.resolve(value.children[0])
    call.kind.call?.should be_true
    call.name.should eq("current_marker")
    block = typed_tree.resolve(value.children[1])
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["token"])
    String.new(typed.revision.bytes[declaration.span.start_byte.to_i...declaration.span.end_byte.to_i]).should contain("closing : Bool = #{brace_rhs}")
  end

  it "preserves fresh-binding and self-initialization behavior" do
    self_init = typed_local_guard_result(
      "class Probe\n  def run\n    value : Int32 = value\n  end\nend\n",
      "self-initialization"
    )
    self_init.status.should eq(AdamasV2::ParseStatus::Rejected)
    self_init.tree.should be_nil
    self_init.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)

    redeclaration = typed_local_guard_result(
      "class Probe\n  def run\n    value : Int32 = 1\n    value : Int32 = 2\n  end\nend\n",
      "typed-redeclaration"
    )
    redeclaration.status.complete?.should be_false
    redeclaration.tree.should be_nil
    redeclaration.issue.should_not be_nil
  end

  it "accepts only the direct method route in the owner validator" do
    source = "class Probe\n  def run\n    value : Int32 = 1\n    value\n  end\n  def self.other : Int32\n    if true\n      2\n    end\n    3\n  end\nend\n"
    result = typed_local_guard_result(source, "owner-route")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes
    declaration = nodes.find(&.kind.typed_local_declaration?).not_nil!
    parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, nodes, parents).should be_true
    original_parent = nodes[parents[declaration.ref.index.to_i32]]

    # Reparenting the source-authentic declaration under the existing If node
    # must fail the declaration's direct MethodBody slot check.
    control = nodes.find(&.kind.if?).not_nil!
    control_parents = parents.dup
    control_parents[declaration.ref.index.to_i32] = control.ref.index.to_i32
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, nodes, control_parents).should be_false

    # Route the declaration through the receiver method's existing one-child
    # Expressions wrapper. This reaches and must fail the receiver-free owner
    # check, rather than relying on a parser-level denial.
    receiver_method = nodes.find { |node| node.kind.method_def? && node.children.size == 3 }.not_nil!
    receiver_body = nodes[receiver_method.children.last.index.to_i32]
    receiver_expressions = nodes[receiver_body.children.first.index.to_i32]
    receiver_expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    forged_nodes = nodes.map do |node|
      if node.ref == original_parent.ref
        AdamasV2::TypedLocalDeclarationOwnerGuardProbe.with_children(
          node, node.children.reject { |ref| ref == declaration.ref }
        )
      elsif node.ref == receiver_expressions.ref
        AdamasV2::TypedLocalDeclarationOwnerGuardProbe.with_children(node, [declaration.ref])
      else
        node
      end
    end
    receiver_parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(forged_nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, forged_nodes, receiver_parents).should be_false

    # Even with the direct owner route intact, a non-Path type root cannot use
    # the internal owner validator as a grant.
    initializer = declaration.children.last
    malformed_type = typed_local_guard_clone(
      declaration, children: [declaration.children.first, initializer, initializer]
    )
    malformed_nodes = nodes.map { |node| node.ref == declaration.ref ? malformed_type : node }
    malformed_parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(malformed_nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, malformed_nodes, malformed_parents).should be_false
  end

  it "refuses malformed child slots and source relocation through SyntaxTree construction" do
    source = "class Probe\n  def first\n    value : Int32 = 1\n    value\n  end\n  def second\n    value : Int32 = 1\n    value\n  end\nend\n"
    result = typed_local_guard_result(source, "constructor-source-relocation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes
    declarations = nodes.select(&.kind.typed_local_declaration?)
    declarations.size.should eq(2)
    first, second = declarations

    # A second same-width source occurrence still cannot authenticate a node
    # whose target/type/initializer remain bound to the other occurrence.
    relocated = typed_local_guard_clone(second, span: first.span)
    moved_nodes = nodes.map { |node| node.ref == second.ref ? relocated : node }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, moved_nodes)
    end

    # The new node type slot must not be replaceable with its Var target.
    malformed = typed_local_guard_clone(second, children: [second.children.first, second.children.first, second.children.last])
    malformed_nodes = nodes.map { |node| node.ref == second.ref ? malformed : node }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, malformed_nodes)
    end

    # The Var ref remains in the right child slot, but its spelling can no
    # longer be authenticated against the exact source bytes.
    target_ref = second.children.first
    target = nodes[target_ref.index.to_i32]
    forged_target = typed_local_guard_clone(target, name: "other")
    bad_source_nodes = nodes.map { |node| node.ref == target_ref ? forged_target : node }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, bad_source_nodes)
    end

    # The node remains inside its original Expressions range, but its span
    # now covers the following line break and no longer ends at the initializer.
    malformed_layout_span = AdamasV2::SourceSpan.new(
      tree.revision, second.span.start_byte, second.span.end_byte + 1
    )
    malformed_layout = typed_local_guard_clone(second, span: malformed_layout_span)
    malformed_layout_nodes = nodes.map { |node| node.ref == second.ref ? malformed_layout : node }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, malformed_layout_nodes)
    end
  end

  it "rejects a source-authentic suffixed target through SyntaxTree construction" do
    source = "class Probe\n  def run\n    value_ : Int32 = 1\n    value_\n  end\nend\n"
    result = typed_local_guard_result(source, "suffix-target-constructor")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    error = expect_raises(ArgumentError) do
      typed_local_guard_suffix_forgery(tree)
    end
    error.message.not_nil!.should contain("TypedLocalDeclaration requires")
  end

  it "rejects a source-authentic declaration with no post-colon space through SyntaxTree construction" do
    source = "class Probe\n  def run\n    value : Int32 = 1\n    value\n  end\nend\n"
    result = typed_local_guard_result(source, "post-colon-spacing-constructor")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    error = expect_raises(ArgumentError) do
      typed_local_guard_no_postcolon_space_forgery(tree)
    end
    error.message.not_nil!.should contain("TypedLocalDeclaration requires")
  end

  it "refuses source-authentic declarations moved below controls or receiver methods" do
    source = "class Probe\n  def run\n    value : Int32 = 1\n    if true\n      2\n    end\n    value\n  end\n  def self.other : Int32\n    3\n    4\n  end\nend\ndef standalone() : Int32\n  4\n  5\nend\n"
    result = typed_local_guard_result(source, "forged-owner-routes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes
    declaration = nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration_text = String.new(tree.revision.bytes[declaration.span.start_byte.to_i...declaration.span.end_byte.to_i])
    declaration_text.should eq("value : Int32 = 1")
    parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(nodes)
    original_parent = nodes[parents[declaration.ref.index.to_i32]]
    original_parent.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)

    move_to = ->(target : AdamasV2::SyntaxNode) do
      forged = nodes.map do |node|
        if node.ref == original_parent.ref
          typed_local_guard_clone(node, children: node.children.reject { |ref| ref == declaration.ref })
        elsif node.ref == target.ref
          typed_local_guard_clone(node, children: node.children + [declaration.ref])
        else
          node
        end
      end
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged)
      end
    end

    control = nodes.find(&.kind.if?).not_nil!
    move_to.call(control)

    receiver_method = nodes.find { |node| node.kind.method_def? && node.children.size == 3 }.not_nil!
    receiver_body = nodes[receiver_method.children.last.index.to_i32]
    receiver_expressions = nodes[receiver_body.children.first.index.to_i32]
    receiver_expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    move_to.call(receiver_expressions)

    # A direct MethodBody whose parent is forged as a root FunctionDef is not
    # a receiver-free nominal MethodDef owner, even when its local route stays
    # otherwise direct.
    function = nodes.find(&.kind.function_def?).not_nil!
    method_body_index = parents[parents[declaration.ref.index.to_i32]].to_i32
    root_function_parents = parents.dup
    root_function_parents[method_body_index] = function.ref.index.to_i32
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, nodes, root_function_parents).should be_false

    function_body = nodes[function.children.last.index.to_i32]
    function_expressions = nodes[function_body.children.first.index.to_i32]
    function_expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    move_to.call(function_expressions)
  end

  it "rejects a declaration moved into another nominal method body" do
    source = "class First\n  def run\n    value : Int32 = 1\n  end\nend\nclass Second\n  def other\n    2\n  end\nend\n"
    result = typed_local_guard_result(source, "wrong-nominal-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes
    declaration = nodes.find(&.kind.typed_local_declaration?).not_nil!
    bodies = nodes.select(&.kind.method_body?)
    bodies.size.should eq(2)
    original_body = bodies.find { |body| body.children.includes?(declaration.ref) }.not_nil!
    other_body = bodies.find { |body| body.ref != original_body.ref }.not_nil!

    removed = typed_local_guard_clone(original_body, children: [] of AdamasV2::NodeRef)
    inserted = typed_local_guard_clone(other_body, children: [declaration.ref])
    moved_nodes = nodes.map do |node|
      if node.ref == original_body.ref
        removed
      elsif node.ref == other_body.ref
        inserted
      else
        node
      end
    end
    # This constructor refusal is credited to the global source-span/parent
    # checks if they fire first; the direct owner probe above separately checks
    # the typed-local route.
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, moved_nodes)
    end
  end
end
