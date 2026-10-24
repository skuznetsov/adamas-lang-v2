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

private def expect_typed_local_tree(source : String, key : String) : AdamasV2::SyntaxTree
  result = typed_local_guard_result(source, key)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

private def assert_typed_local_slots(tree : AdamasV2::SyntaxTree, declaration : AdamasV2::SyntaxNode, initialized : Bool) : Nil
  expected_size = initialized ? 3 : 2
  declaration.children.size.should eq(expected_size)
  target = tree.resolve(declaration.children[0])
  target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  target.name.should_not be_nil
  type = tree.resolve(declaration.children[1])
  type.kind.in?({
    AdamasV2::SyntaxNodeKind::Path,
    AdamasV2::SyntaxNodeKind::NilableType,
    AdamasV2::SyntaxNodeKind::GenericType,
    AdamasV2::SyntaxNodeKind::UnionType,
    AdamasV2::SyntaxNodeKind::GroupedType,
  }).should be_true
  if initialized
    value = tree.resolve(declaration.children[2])
    value.span.start_byte.should be >= type.span.end_byte
    declaration.span.end_byte.should eq(value.span.end_byte)
  else
    declaration.span.end_byte.should eq(type.span.end_byte)
  end
  declaration.span.start_byte.should eq(target.span.start_byte)
  declaration.span.validate_for!(tree.revision)
  source = String.new(tree.revision.bytes[declaration.span.start_byte.to_i...declaration.span.end_byte.to_i])
  source.starts_with?(target.name.not_nil!).should be_true
  source.should contain(':')
  type = tree.resolve(declaration.children[1])
  type_start = (type.span.start_byte - declaration.span.start_byte).to_i
  source.index(':').not_nil!.should be < type_start
end

private def type_text(tree : AdamasV2::SyntaxTree, declaration : AdamasV2::SyntaxNode) : String
  type = tree.resolve(declaration.children[1])
  String.new(tree.revision.bytes[type.span.start_byte.to_i...type.span.end_byte.to_i])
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

private def typed_local_guard_omitted_initializer_forgery(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
  raise "omitted-initializer fixture must have two slots" unless declaration.children.size == 2
  type = tree.resolve(declaration.children[1])
  insertion = type.span.end_byte.to_i
  old_source = String.new(tree.revision.bytes)
  raise "omitted-initializer fixture changed" unless old_source[insertion..].empty?

  # The declaration and root spans still stop at the recursive type. Rebuild
  # every source-bound identity after adding an otherwise plausible initializer
  # beyond that endpoint, so this tests constructor authentication rather than
  # stale revisions or foreign arena handles.
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, "#{old_source} = 1".to_slice)
  arena = AdamasV2::ArenaId.create(revision, "typed-local-omitted-initializer-forgery")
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
  # The production type-slot validator is private. These probes exercise its
  # recursive-type check directly; constructor probes separately authenticate
  # the source roles, spans, and parent graph.
  class TypedLocalDeclarationOwnerGuardProbe
    def self.parent_index(nodes : Array(SyntaxNode)) : Array(Int32)
      parents = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end
      parents
    end

    def self.valid?(revision : SourceRevision, nodes : Array(SyntaxNode), parents : Array(Int32)) : Bool
      TypedLocalDeclarationOwnershipValidator.new(nodes).validate_ownership!(parents)
      true
    rescue ArgumentError
      false
    end
  end
end

describe "typed local owner and type escapes" do
  it "admits typed declarations in common statement and expression positions" do
    {
      {"value : Int32\nvalue = 1\nvalue\n", false, "root-without-initializer"},
      {"value : Int32=1\nvalue\n", true, "adjacent-initializer-equals"},
      {"if true\n  value : Int32 = 1\nend\nvalue\n", true, "control-body"},
      {"class Probe\n  def self.run\n    value: Int32 =1\n    value\n  end\nend\n", true, "receiver-method-no-space-before-colon-or-equals"},
      {"def run() : Int32\n  value : \n    Int32 =\n      1\n  value\nend\n", true, "function-body-multiline-gaps"},
      {"case 1\nwhen 1\n  value : Int32 = 1\nend\n", true, "case-arm"},
    }.each do |source, initialized, key|
      tree = expect_typed_local_tree(source, key)
      declarations = tree.nodes.select(&.kind.typed_local_declaration?)
      declarations.size.should eq(1), key
      assert_typed_local_slots(tree, declarations.first, initialized)
      type = tree.resolve(declarations.first.children[1])
      gap = String.new(tree.revision.bytes[tree.resolve(declarations.first.children[0]).span.end_byte.to_i...type.span.start_byte.to_i])
      gap.should contain(':')
      gap.index(':').not_nil!.should eq(gap.rindex(':').not_nil!)
      type.span.start_byte.should be > tree.resolve(declarations.first.children[0]).span.end_byte
    end
  end

  it "binds a typed local for later reads in its own class body" do
    source = "class Probe\n  value : Int32 = 1\n  value\nend\n"
    tree = expect_typed_local_tree(source, "class-body-typed-local")
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("value")

    later_read = tree.nodes.find do |node|
      node.name == "value" && node.span.start_byte > declaration.span.end_byte
    end.not_nil!
    later_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    later_read.span.validate_for!(tree.revision)
  end

  it "admits only postfix typed-local controls in a nominal body" do
    {"if", "unless"}.each do |keyword|
      source = "class Probe\n  value : Int32 = 1 #{keyword} value\n  value\nend\n"
      tree = expect_typed_local_tree(source, "class-body-postfix-#{keyword}")
      control = tree.nodes.find { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless) }.not_nil!
      control.end_span.should be_nil
      control.children.size.should eq(3)
      condition = tree.resolve(control.children[0])
      body = tree.resolve(control.children[1])
      empty_else = tree.resolve(control.children[2])
      body.kind.typed_local_declaration?.should be_true
      condition.kind.var?.should be_true
      empty_else.kind.nop?.should be_true
      empty_else.children.should be_empty
      empty_else.span.start_byte.should eq(condition.span.end_byte)
      empty_else.span.end_byte.should eq(condition.span.end_byte)
      body.span.start_byte.should eq(control.span.start_byte)

      later_read = tree.nodes.find do |node|
        node.kind.var? && node.name == "value" && node.span.start_byte > control.span.end_byte
      end.not_nil!
      later_read.kind.var?.should be_true
    end
  end

  it "keeps typed-local argument roots positional in parenthesized and grouped command calls" do
    direct_source = "class TypedLocalDirectArgumentProbe\n  def read\n    consume(value : Int32)\n    value\n  end\nend\n"
    direct_tree = expect_typed_local_tree(direct_source, "direct-call-typed-local-argument")
    direct_call = direct_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    direct_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    direct_call.children.size.should eq(1)
    direct_declaration = direct_tree.resolve(direct_call.children.first)
    direct_declaration.kind.typed_local_declaration?.should be_true
    assert_typed_local_slots(direct_tree, direct_declaration, initialized: false)
    direct_tree.nodes.any?(&.kind.named_argument?).should be_false
    direct_later_read = direct_tree.nodes.find do |node|
      node.name == "value" && node.span.start_byte > direct_declaration.span.end_byte
    end.not_nil!
    direct_later_read.kind.call?.should be_true

    grouped_source = "class TypedLocalGroupedCommandArgumentProbe\n  def read\n    consume (value : Int32=1)\n    value\n  end\nend\n"
    grouped_tree = expect_typed_local_tree(grouped_source, "grouped-command-typed-local-argument")
    grouped_call = grouped_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    grouped_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    grouped_call.children.size.should eq(1)
    argument_group = grouped_tree.resolve(grouped_call.children.first)
    argument_group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    argument_group.children.size.should eq(1)
    grouped_declaration = grouped_tree.resolve(argument_group.children.first)
    grouped_declaration.kind.typed_local_declaration?.should be_true
    assert_typed_local_slots(grouped_tree, grouped_declaration, initialized: true)
    grouped_tree.nodes.any?(&.kind.named_argument?).should be_false
    grouped_later_read = grouped_tree.nodes.find do |node|
      node.name == "value" && node.span.start_byte > grouped_declaration.span.end_byte
    end.not_nil!
    grouped_later_read.kind.var?.should be_true
  end

  it "admits recursive typed-local types while rejecting invalid targets and separator layouts" do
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
      {"class Probe\n  def run\n    @value : Int32 = 1\n  end\nend\n", "ivar-target"},
      {"class Probe\n  def run\n    value # comment\n      : Int32 = 1\n  end\nend\n", "comment-before-colon"},
      {"class Probe\n  def run\n    value : Int32 # comment\n      = 1\n  end\nend\n", "comment-before-equals"},
      {"class Probe\n  def run\n    value :Int32 = 1\n  end\nend\n", "missing-post-colon-whitespace"},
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

  it "uses authenticated common CallWithBlock routes inside Proc bodies" do
    source = "->(seed : Int32) { work(callback_value : Int32 = 1) { 0 }; callback_value }"
    tree = expect_typed_local_tree(source, "proc-common-call-block-argument")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children[0])
    block = tree.resolve(wrapper.children[1])
    call.kind.call?.should be_true
    block.kind.block?.should be_true
    wrapper.span.start_byte.should eq(call.span.start_byte)
    wrapper.span.end_byte.should eq(block.span.end_byte)

    # Keep the child refs and revision authentic while making the wrapper stop
    # one source byte before its owned Block. The source-shape guard must reject
    # this tree instead of relying on the route mask alone.
    forged_span = AdamasV2::SourceSpan.new(
      tree.revision,
      wrapper.span.start_byte,
      wrapper.span.end_byte - 1
    )
    forged_wrapper = typed_local_guard_clone(wrapper, span: forged_span)
    forged_nodes = tree.nodes.map do |node|
      node.ref == wrapper.ref ? forged_wrapper : node
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
  end

  it "publishes a fresh binding after its initializer and preserves prior bindings" do
    fresh = typed_local_guard_result(
      "class Probe\n  def run\n    value : Int32 = value\n    value\n  end\nend\n",
      "fresh-initializer-call"
    )
    fresh.status.should eq(AdamasV2::ParseStatus::Complete), fresh.issue.try(&.message)
    fresh_tree = fresh.tree.not_nil!
    fresh_declaration = fresh_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    fresh_initializer = fresh_tree.resolve(fresh_declaration.children[2])
    fresh_initializer.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    fresh_initializer.name.should eq("value")
    later_fresh_read = fresh_tree.nodes.find do |node|
      node.kind.var? && node.name == "value" && node.span.start_byte > fresh_declaration.span.end_byte
    end.not_nil!
    later_fresh_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    prior_bound = typed_local_guard_result(
      "class Probe\n  def run\n    value = 1\n    value : Int32 = value\n    value\n  end\nend\n",
      "prior-bound-initializer-var"
    )
    prior_bound.status.should eq(AdamasV2::ParseStatus::Complete), prior_bound.issue.try(&.message)
    prior_tree = prior_bound.tree.not_nil!
    prior_declaration = prior_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    prior_initializer = prior_tree.resolve(prior_declaration.children[2])
    prior_initializer.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    prior_initializer.name.should eq("value")

    repeated = typed_local_guard_result(
      "class Probe\n  def run\n    value : Int32 = 1\n    value : Int32 = 2\n    value\n  end\nend\n",
      "repeated-typed-local-bound-var"
    )
    repeated.status.should eq(AdamasV2::ParseStatus::Complete), repeated.issue.try(&.message)
    repeated_tree = repeated.tree.not_nil!
    repeated_declarations = repeated_tree.nodes.select(&.kind.typed_local_declaration?)
    repeated_declarations.size.should eq(2)
    repeated_declarations.each do |declaration|
      repeated_tree.resolve(declaration.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    end
  end

  it "admits a Proc literal only as the typed-local initializer value" do
    source = "class Probe\n  def run\n    callback : Proc(Int32, Int32) = ->(seed : Int32) { seed }\n    callback\n  end\nend\n"
    tree = expect_typed_local_tree(source, "proc-typed-local-initializer")
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    tree.resolve(declaration.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteral)
    later_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "callback" && node.span.start_byte > declaration.span.end_byte
    end.not_nil!
    later_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "keeps recursive type validation independent from statement placement" do
    source = "class Probe\n  def run\n    value : Int32 = 1\n    value\n  end\n  def self.other : Int32\n    if true\n      2\n    end\n    3\n  end\nend\n"
    result = typed_local_guard_result(source, "owner-route")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes
    declaration = nodes.find(&.kind.typed_local_declaration?).not_nil!
    parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, nodes, parents).should be_true

    # The owner pass no longer grants a narrow MethodBody route; it continues
    # to reject a non-type node in slot 1 for either valid arity.
    initializer = declaration.children.last
    malformed_type = typed_local_guard_clone(
      declaration, children: [declaration.children.first, initializer, initializer]
    )
    malformed_nodes = nodes.map { |node| node.ref == declaration.ref ? malformed_type : node }
    malformed_parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(malformed_nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(tree.revision, malformed_nodes, malformed_parents).should be_false

    uninitialized_source = "value : Int32\n"
    uninitialized_tree = expect_typed_local_tree(uninitialized_source, "owner-validator-two-slots")
    uninitialized_nodes = uninitialized_tree.nodes
    uninitialized_parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(uninitialized_nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(uninitialized_tree.revision, uninitialized_nodes, uninitialized_parents).should be_true
    uninitialized_declaration = uninitialized_nodes.find(&.kind.typed_local_declaration?).not_nil!
    malformed_two_slots = typed_local_guard_clone(
      uninitialized_declaration,
      children: [uninitialized_declaration.children.first, uninitialized_declaration.children.first]
    )
    malformed_two_nodes = uninitialized_nodes.map { |node| node.ref == uninitialized_declaration.ref ? malformed_two_slots : node }
    malformed_two_parents = AdamasV2::TypedLocalDeclarationOwnerGuardProbe.parent_index(malformed_two_nodes)
    AdamasV2::TypedLocalDeclarationOwnerGuardProbe.valid?(uninitialized_tree.revision, malformed_two_nodes, malformed_two_parents).should be_false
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

  it "rejects a two-slot declaration that omits an adjacent source initializer" do
    source = "value : Int32"
    tree = expect_typed_local_tree(source, "omitted-initializer-constructor")
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(2)
    declaration.span.end_byte.should eq(tree.resolve(declaration.children.last).span.end_byte)

    expect_raises(ArgumentError) do
      typed_local_guard_omitted_initializer_forgery(tree)
    end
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

    function = nodes.find(&.kind.function_def?).not_nil!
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
    # checks; typed-local admission does not depend on an owner whitelist.
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, moved_nodes)
    end
  end
end
