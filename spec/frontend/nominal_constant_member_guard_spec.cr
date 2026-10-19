require "../spec_helper"

private class NominalConstantGuardBuilder
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nominal-constant-guard-#{label}", "mem://nominal-constant-guard/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "syntax")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(text : String, occurrence : Int32 = 0) : AdamasV2::SourceSpan
    cursor = 0
    occurrence.times do
      cursor = @source.index(text, cursor).not_nil! + text.bytesize
    end
    start_byte = @source.index(text, cursor).not_nil!.to_i64
    AdamasV2::SourceSpan.new(@revision, start_byte, start_byte + text.bytesize.to_i64)
  end

  def range(start_byte : Int64, end_byte : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte, end_byte)
  end

  def between(first : AdamasV2::SourceSpan, last : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    range(first.start_byte, last.end_byte)
  end

  def point(byte_offset : Int64) : AdamasV2::SourceSpan
    range(byte_offset, byte_offset)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    value : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    path_is_absolute : Bool = false,
    is_struct : Bool = false,
    is_abstract : Bool = false,
    visibility : AdamasV2::DeclarationVisibility? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
    integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      node_span,
      name,
      value,
      children,
      call_form,
      name_span,
      path_is_absolute,
      is_struct,
      is_abstract,
      visibility,
      end_span,
      integer_literal
    )
    ref
  end

  def node(ref : AdamasV2::NodeRef) : AdamasV2::SyntaxNode
    @nodes[ref.index.to_i32]
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def nominal_constant_guard_path(
  builder : NominalConstantGuardBuilder,
  name : String,
  occurrence : Int32 = 0,
) : AdamasV2::NodeRef
  name_span = builder.span(name, occurrence)
  segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, name_span, name: name)
  builder.append(AdamasV2::SyntaxNodeKind::Path, name_span, [segment])
end

private def nominal_constant_guard_two_part_path(
  builder : NominalConstantGuardBuilder,
  first_name : String,
  second_name : String,
  first_occurrence : Int32 = 0,
  second_occurrence : Int32 = 0,
) : AdamasV2::NodeRef
  first_span = builder.span(first_name, first_occurrence)
  second_span = builder.span(second_name, second_occurrence)
  first = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, first_span, name: first_name)
  second = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, second_span, name: second_name)
  builder.append(
    AdamasV2::SyntaxNodeKind::Path,
    builder.between(first_span, second_span),
    [first, second]
  )
end

private def nominal_constant_guard_number(
  builder : NominalConstantGuardBuilder,
  occurrence : Int32 = 0,
  spelling : String = "1",
) : AdamasV2::NodeRef
  number_span = builder.span(spelling, occurrence)
  builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    number_span,
    value: spelling,
    integer_literal: AdamasV2::IntegerLiteralPayload.new(spelling, spelling.to_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
end

private def nominal_constant_guard_bool(
  builder : NominalConstantGuardBuilder,
  value : String,
  occurrence : Int32 = 0,
) : AdamasV2::NodeRef
  builder.append(AdamasV2::SyntaxNodeKind::BoolLiteral, builder.span(value, occurrence), value: value)
end

private def nominal_constant_guard_assign(
  builder : NominalConstantGuardBuilder,
  target : AdamasV2::NodeRef,
  value : AdamasV2::NodeRef,
  extra_children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
) : AdamasV2::NodeRef
  target_span = builder.node(target).span
  value_span = builder.node(value).span
  children = [target, value] + extra_children
  if extra_children.empty?
    builder.append(AdamasV2::SyntaxNodeKind::Assign, builder.between(target_span, value_span), children)
  else
    last_span = builder.node(extra_children.last).span
    builder.append(AdamasV2::SyntaxNodeKind::Assign, builder.between(target_span, last_span), children)
  end
end

private def nominal_constant_guard_visibility(
  builder : NominalConstantGuardBuilder,
  child : AdamasV2::NodeRef,
  keyword : String,
  visibility : AdamasV2::DeclarationVisibility,
) : AdamasV2::NodeRef
  keyword_span = builder.span(keyword)
  child_span = builder.node(child).span
  builder.append(
    AdamasV2::SyntaxNodeKind::VisibilityModifier,
    builder.range(keyword_span.start_byte, child_span.end_byte),
    [child],
    visibility: visibility
  )
end

private def nominal_constant_guard_owner(
  builder : NominalConstantGuardBuilder,
  member : AdamasV2::NodeRef,
  owner_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::ModuleDef,
  ending_occurrence : Int32 = 0,
) : AdamasV2::NodeRef
  owner_name = nominal_constant_guard_path(builder, "M")
  member_span = builder.node(member).span
  body = builder.append(AdamasV2::SyntaxNodeKind::NominalBody, member_span, [member])
  keyword = owner_kind.module_def? ? "module" : "class"
  owner_start = builder.span(keyword).start_byte
  ending = builder.span("end", ending_occurrence)
  builder.append(
    owner_kind,
    builder.range(owner_start, ending.end_byte),
    [owner_name, body],
    end_span: ending
  )
end

private def nominal_constant_guard_simple_tree(
  source : String,
  label : String,
  owner_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::ModuleDef,
  visibility : AdamasV2::DeclarationVisibility? = nil,
  visibility_keyword : String = "",
  visibility_value : AdamasV2::DeclarationVisibility? = nil,
) : {NominalConstantGuardBuilder, AdamasV2::NodeRef}
  builder = NominalConstantGuardBuilder.new(source, label)
  target = nominal_constant_guard_path(builder, "VALUE")
  value = nominal_constant_guard_number(builder)
  assignment = nominal_constant_guard_assign(builder, target, value)
  member = if visibility_value
             nominal_constant_guard_visibility(builder, assignment, visibility_keyword, visibility_value.not_nil!)
           elsif visibility
             nominal_constant_guard_visibility(builder, assignment, visibility_keyword, visibility.not_nil!)
           else
             assignment
           end
  {builder, nominal_constant_guard_owner(builder, member, owner_kind)}
end

private def nominal_constant_guard_error(
  builder : NominalConstantGuardBuilder,
  root : AdamasV2::NodeRef,
  expected_message : String,
) : Nil
  error = expect_raises(ArgumentError) do
    builder.finish(root)
  end
  error.message.not_nil!.should contain(expected_message)
end

describe "nominal constant tree ownership and native boundary" do
  it "accepts source-matched module, class, and protected constant owners" do
    module_builder, module_root = nominal_constant_guard_simple_tree(
      "module M\n  VALUE = 1\nend\n",
      "module-positive"
    )
    module_builder.finish(module_root).root.should eq(module_root)

    class_builder, class_root = nominal_constant_guard_simple_tree(
      "class M\n  VALUE = 1\nend\n",
      "class-positive",
      AdamasV2::SyntaxNodeKind::ClassDef
    )
    class_builder.finish(class_root).root.should eq(class_root)

    protected_builder, protected_root = nominal_constant_guard_simple_tree(
      "module M\n  protected VALUE = 1\nend\n",
      "protected-positive",
      visibility_keyword: "protected",
      visibility_value: AdamasV2::DeclarationVisibility::Protected
    )
    protected_builder.finish(protected_root).root.should eq(protected_root)
  end

  it "rejects Path assignments outside the direct final nominal body" do
    source = "VALUE = 1\n"
    builder = NominalConstantGuardBuilder.new(source, "root-assignment")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    nominal_constant_guard_error(
      builder,
      assignment,
      "nominal constant Assign requires a direct final ClassDef/ModuleDef NominalBody owner"
    )
  end

  it "rejects Path assignments nested in a method body instead of treating them as constants" do
    source = "module M\n  def f\n    VALUE = 1\n  end\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "method-local-assignment")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    method_body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, builder.node(assignment).span, [assignment])
    name_span = builder.span("f", 1)
    signature = builder.append(AdamasV2::SyntaxNodeKind::MethodSignature, builder.point(name_span.end_byte))
    method_end = builder.span("end", 0)
    method_start = builder.span("def")
    method = builder.append(
      AdamasV2::SyntaxNodeKind::MethodDef,
      builder.range(method_start.start_byte, method_end.end_byte),
      [signature, method_body],
      name: "f",
      name_span: name_span,
      end_span: method_end
    )
    module_root = nominal_constant_guard_owner(builder, method, ending_occurrence: 1)

    nominal_constant_guard_error(
      builder,
      module_root,
      "nominal constant Assign requires a direct final ClassDef/ModuleDef NominalBody owner"
    )
  end

  it "rejects a nested Path Assign at the earlier RHS-slot boundary" do
    source = "module M\n  OTHER = VALUE = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "nested-assignment")
    outer_target = nominal_constant_guard_path(builder, "OTHER")
    inner_target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    inner_assignment = nominal_constant_guard_assign(builder, inner_target, value)
    outer_assignment = nominal_constant_guard_assign(builder, outer_target, inner_assignment)
    root = nominal_constant_guard_owner(builder, outer_assignment)

    nominal_constant_guard_error(
      builder,
      root,
      "nominal constant assignment value is outside the supported expression slice"
    )
  end

  it "rejects Path assignments hidden by a control or expression owner" do
    control_source = "if true\n  VALUE = 1\nend\n"
    control_builder = NominalConstantGuardBuilder.new(control_source, "control-owned-assignment")
    condition = nominal_constant_guard_bool(control_builder, "true")
    target = nominal_constant_guard_path(control_builder, "VALUE")
    value = nominal_constant_guard_number(control_builder)
    assignment = nominal_constant_guard_assign(control_builder, target, value)
    ending = control_builder.span("end")
    implicit_else = control_builder.append(AdamasV2::SyntaxNodeKind::Nop, control_builder.point(ending.start_byte))
    control = control_builder.append(
      AdamasV2::SyntaxNodeKind::If,
      control_builder.range(control_builder.span("if").start_byte, ending.end_byte),
      [condition, assignment, implicit_else],
      end_span: ending
    )
    nominal_constant_guard_error(
      control_builder,
      control,
      "nominal constant Assign requires a direct final ClassDef/ModuleDef NominalBody owner"
    )

    expression_source = "VALUE = 1; 2\n"
    expression_builder = NominalConstantGuardBuilder.new(expression_source, "expression-owned-assignment")
    expression_target = nominal_constant_guard_path(expression_builder, "VALUE")
    expression_value = nominal_constant_guard_number(expression_builder)
    expression_assignment = nominal_constant_guard_assign(expression_builder, expression_target, expression_value)
    following_value = nominal_constant_guard_number(expression_builder, 0, "2")
    expressions = expression_builder.append(
      AdamasV2::SyntaxNodeKind::Expressions,
      expression_builder.between(expression_builder.node(expression_assignment).span, expression_builder.node(following_value).span),
      [expression_assignment, following_value]
    )
    nominal_constant_guard_error(
      expression_builder,
      expressions,
      "nominal constant Assign requires a direct final ClassDef/ModuleDef NominalBody owner"
    )
  end

  it "rejects nominal members whose source order is forged in the body" do
    source = "module M\n  FIRST = 1\n  SECOND = 2\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "reordered-nominal-assignments")
    first_target = nominal_constant_guard_path(builder, "FIRST")
    first_value = nominal_constant_guard_number(builder, 0, "1")
    first_assignment = nominal_constant_guard_assign(builder, first_target, first_value)
    second_target = nominal_constant_guard_path(builder, "SECOND")
    second_value = nominal_constant_guard_number(builder, 0, "2")
    second_assignment = nominal_constant_guard_assign(builder, second_target, second_value)
    body = builder.append(
      AdamasV2::SyntaxNodeKind::NominalBody,
      builder.between(builder.node(first_assignment).span, builder.node(second_assignment).span),
      [second_assignment, first_assignment]
    )
    owner_name = nominal_constant_guard_path(builder, "M")
    ending = builder.span("end")
    root = builder.append(
      AdamasV2::SyntaxNodeKind::ModuleDef,
      builder.range(builder.span("module").start_byte, ending.end_byte),
      [owner_name, body],
      end_span: ending
    )

    nominal_constant_guard_error(builder, root, "syntax child spans must be ordered and non-overlapping")
  end

  it "rejects every visibility-wrapped Assign whose target is a local Var" do
    source = "module M\n  private local = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "visibility-local-assignment")
    target_span = builder.span("local")
    target = builder.append(AdamasV2::SyntaxNodeKind::Var, target_span, name: "local")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    wrapper = nominal_constant_guard_visibility(builder, assignment, "private", AdamasV2::DeclarationVisibility::Private)
    root = nominal_constant_guard_owner(builder, wrapper)

    nominal_constant_guard_error(
      builder,
      root,
      "nominal constant visibility wrapper requires a Path target"
    )
  end

  it "rejects visibility metadata that is neither the declared Private nor Protected value" do
    source = "module M\n  protected VALUE = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "unknown-visibility-metadata")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    unknown_visibility = AdamasV2::DeclarationVisibility.new(2)
    wrapper = nominal_constant_guard_visibility(builder, assignment, "protected", unknown_visibility)
    root = nominal_constant_guard_owner(builder, wrapper)

    error = expect_raises(ArgumentError) do
      builder.finish(root)
    end
    error.message.should eq("VisibilityModifier requires declared private/protected metadata")
  end

  it "rejects a comment/newline gap between a visibility keyword and its constant" do
    source = "module M\n  private # note\n  VALUE = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "visibility-comment-gap")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    wrapper = nominal_constant_guard_visibility(builder, assignment, "private", AdamasV2::DeclarationVisibility::Private)
    root = nominal_constant_guard_owner(builder, wrapper)

    nominal_constant_guard_error(
      builder,
      root,
      "nominal constant visibility wrapper requires a horizontal-only keyword gap"
    )
  end

  it "rejects visibility metadata whose source prefix names a different modifier" do
    source = "module M\n  protected VALUE = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "visibility-wrong-prefix")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    wrapper = nominal_constant_guard_visibility(builder, assignment, "protected", AdamasV2::DeclarationVisibility::Private)
    root = nominal_constant_guard_owner(builder, wrapper)

    nominal_constant_guard_error(
      builder,
      root,
      "nominal constant visibility wrapper requires source-matching private/protected metadata"
    )
  end

  it "rejects a visibility keyword fused to the constant identifier" do
    source = "module M\n  privateVALUE = 1\nend\n"
    builder, root = nominal_constant_guard_simple_tree(
      source,
      "visibility-fused-identifier",
      visibility_keyword: "private",
      visibility_value: AdamasV2::DeclarationVisibility::Private
    )

    nominal_constant_guard_error(
      builder,
      root,
      "nominal constant visibility wrapper requires source-matching private/protected metadata"
    )
  end

  it "rejects invalid Path geometry before nominal-constant ownership checks" do
    source = "module M\n  Other ::VALUE = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "target-path-gap")
    target = nominal_constant_guard_two_part_path(builder, "Other", "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = nominal_constant_guard_assign(builder, target, value)
    root = nominal_constant_guard_owner(builder, assignment)

    nominal_constant_guard_error(builder, root, "Path requires ordered source-owned segments")
  end

  it "rejects invalid RHS Path geometry before nominal-constant ownership checks" do
    source = "module M\n  VALUE = Other ::VALUE\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "rhs-path-gap")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_two_part_path(builder, "Other", "VALUE", 0, 1)
    assignment = nominal_constant_guard_assign(builder, target, value)
    root = nominal_constant_guard_owner(builder, assignment)

    nominal_constant_guard_error(builder, root, "Path requires ordered source-owned segments")
  end

  it "rejects nonallowlisted RHS trees without rejecting a bare implicit Call" do
    and_source = "module M\n  VALUE = true && false\nend\n"
    and_builder = NominalConstantGuardBuilder.new(and_source, "rhs-and")
    and_target = nominal_constant_guard_path(and_builder, "VALUE")
    true_node = nominal_constant_guard_bool(and_builder, "true")
    false_node = nominal_constant_guard_bool(and_builder, "false")
    and_node = and_builder.append(
      AdamasV2::SyntaxNodeKind::And,
      and_builder.between(and_builder.node(true_node).span, and_builder.node(false_node).span),
      [true_node, false_node]
    )
    and_assignment = nominal_constant_guard_assign(and_builder, and_target, and_node)
    and_root = nominal_constant_guard_owner(and_builder, and_assignment)
    nominal_constant_guard_error(
      and_builder,
      and_root,
      "nominal constant assignment value is outside the supported expression slice"
    )

    receiver_source = "module M\n  VALUE = prior.nil?\nend\n"
    receiver_builder = NominalConstantGuardBuilder.new(receiver_source, "rhs-receiver-call")
    receiver_target = nominal_constant_guard_path(receiver_builder, "VALUE")
    receiver_span = receiver_builder.span("prior")
    receiver = receiver_builder.append(AdamasV2::SyntaxNodeKind::Var, receiver_span, name: "prior")
    nil_name_span = receiver_builder.span("nil?")
    receiver_call = receiver_builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      receiver_builder.between(receiver_span, nil_name_span),
      [receiver],
      name: "nil?",
      call_form: AdamasV2::CallForm::Receiver,
      name_span: nil_name_span
    )
    receiver_assignment = nominal_constant_guard_assign(receiver_builder, receiver_target, receiver_call)
    receiver_root = nominal_constant_guard_owner(receiver_builder, receiver_assignment)
    nominal_constant_guard_error(
      receiver_builder,
      receiver_root,
      "nominal constant assignment value is outside the supported expression slice"
    )

    nil_source = "module M\n  VALUE = nil\nend\n"
    nil_builder = NominalConstantGuardBuilder.new(nil_source, "rhs-nil")
    nil_target = nominal_constant_guard_path(nil_builder, "VALUE")
    nil_value = nil_builder.append(AdamasV2::SyntaxNodeKind::NilLiteral, nil_builder.span("nil"))
    nil_assignment = nominal_constant_guard_assign(nil_builder, nil_target, nil_value)
    nil_root = nominal_constant_guard_owner(nil_builder, nil_assignment)
    nominal_constant_guard_error(
      nil_builder,
      nil_root,
      "nominal constant assignment value is outside the supported expression slice"
    )

    paren_source = "module M\n  VALUE = (1)\nend\n"
    paren_builder = NominalConstantGuardBuilder.new(paren_source, "rhs-paren")
    paren_target = nominal_constant_guard_path(paren_builder, "VALUE")
    paren_number = nominal_constant_guard_number(paren_builder)
    paren_value = paren_builder.append(
      AdamasV2::SyntaxNodeKind::ExpressionsParen,
      paren_builder.span("(1)"),
      [paren_number]
    )
    paren_assignment = nominal_constant_guard_assign(paren_builder, paren_target, paren_value)
    paren_root = nominal_constant_guard_owner(paren_builder, paren_assignment)
    nominal_constant_guard_error(
      paren_builder,
      paren_root,
      "nominal constant assignment value is outside the supported expression slice"
    )

    operator_source = "module M\n  VALUE = 1 + 2\nend\n"
    operator_builder = NominalConstantGuardBuilder.new(operator_source, "rhs-operator-call")
    operator_target = nominal_constant_guard_path(operator_builder, "VALUE")
    left = nominal_constant_guard_number(operator_builder)
    right = nominal_constant_guard_number(operator_builder, 0, "2")
    operator_call = operator_builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      operator_builder.between(operator_builder.node(left).span, operator_builder.node(right).span),
      [left, right],
      name: "+",
      call_form: AdamasV2::CallForm::Operator,
      name_span: operator_builder.span("+")
    )
    operator_assignment = nominal_constant_guard_assign(operator_builder, operator_target, operator_call)
    operator_root = nominal_constant_guard_owner(operator_builder, operator_assignment)
    nominal_constant_guard_error(
      operator_builder,
      operator_root,
      "nominal constant assignment value is outside the supported expression slice"
    )

    argument_source = "module M\n  VALUE = prior 1\nend\n"
    argument_builder = NominalConstantGuardBuilder.new(argument_source, "rhs-implicit-arguments")
    argument_target = nominal_constant_guard_path(argument_builder, "VALUE")
    argument_name_span = argument_builder.span("prior")
    argument = nominal_constant_guard_number(argument_builder)
    implicit_arguments = argument_builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      argument_builder.between(argument_name_span, argument_builder.node(argument).span),
      [argument],
      name: "prior",
      call_form: AdamasV2::CallForm::ImplicitArguments,
      name_span: argument_name_span
    )
    argument_assignment = nominal_constant_guard_assign(argument_builder, argument_target, implicit_arguments)
    argument_root = nominal_constant_guard_owner(argument_builder, argument_assignment)
    nominal_constant_guard_error(
      argument_builder,
      argument_root,
      "nominal constant assignment value is outside the supported expression slice"
    )

    call_source = "module M\n  VALUE = prior\nend\n"
    call_builder = NominalConstantGuardBuilder.new(call_source, "rhs-bare-implicit-call")
    call_target = nominal_constant_guard_path(call_builder, "VALUE")
    call_span = call_builder.span("prior")
    bare_call = call_builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      call_span,
      name: "prior",
      call_form: AdamasV2::CallForm::Implicit,
      name_span: call_span
    )
    call_assignment = nominal_constant_guard_assign(call_builder, call_target, bare_call)
    call_root = nominal_constant_guard_owner(call_builder, call_assignment)
    call_builder.finish(call_root).root.should eq(call_root)
  end

  it "rejects assignments with swapped or extra child slots at their local shape boundary" do
    source = "module M\n  VALUE = 1\nend\n"
    builder = NominalConstantGuardBuilder.new(source, "swapped-assignment-children")
    target = nominal_constant_guard_path(builder, "VALUE")
    value = nominal_constant_guard_number(builder)
    assignment = builder.append(
      AdamasV2::SyntaxNodeKind::Assign,
      builder.between(builder.span("VALUE"), builder.span("1")),
      [value, target]
    )
    root = nominal_constant_guard_owner(builder, assignment)
    nominal_constant_guard_error(builder, root, "syntax child spans must be ordered and non-overlapping")

    extra_source = "module M\n  VALUE = 1 2\nend\n"
    extra_builder = NominalConstantGuardBuilder.new(extra_source, "extra-assignment-child")
    extra_target = nominal_constant_guard_path(extra_builder, "VALUE")
    first_value = nominal_constant_guard_number(extra_builder, 0)
    second_value = nominal_constant_guard_number(extra_builder, 0, "2")
    extra_assignment = nominal_constant_guard_assign(extra_builder, extra_target, first_value, [second_value])
    extra_root = nominal_constant_guard_owner(extra_builder, extra_assignment)
    nominal_constant_guard_error(extra_builder, extra_root, "Assign nodes require a source-owned variable target")
  end

  it "keeps parser-produced constant assignments outside scalar lowering" do
    source = "module M\n  VALUE = 1\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nominal-constant-guard-native", "mem://nominal-constant-guard/native", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && tree.resolve(node.children.first).kind.path?
    end.not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("nonlocal assignment targets are outside the scalar lowering slice")
  end
end
