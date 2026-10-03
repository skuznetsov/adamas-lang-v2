require "../spec_helper"

private class IndependentClassVariableCallBlockBuilder
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId
  getter source : String

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("class-variable-call-block-ownership-#{label}", "mem://class-variable-call-block-ownership", "root"),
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

  def between(first : AdamasV2::SourceSpan, last : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, first.start_byte, last.end_byte)
  end

  def point(byte_offset : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, byte_offset, byte_offset)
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

private class ClassVariableCallBlockCase
  getter source : String
  getter owner_kind : AdamasV2::SyntaxNodeKind
  getter outer_private : Bool
  getter self_receiver : Bool
  getter body_expressions : Bool
  getter method_local : Bool
  getter nested : Bool
  getter inner_local : Bool
  getter block_local : Bool

  def initialize(
    @source : String,
    @owner_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::ClassDef,
    @outer_private : Bool = false,
    @self_receiver : Bool = false,
    @body_expressions : Bool = false,
    @method_local : Bool = false,
    @nested : Bool = false,
    @inner_local : Bool = false,
    @block_local : Bool = false,
  )
  end
end

private def class_variable_call_block_write(builder : IndependentClassVariableCallBlockBuilder) : AdamasV2::NodeRef
  target_span = builder.span("@@counter")
  target = builder.append(AdamasV2::SyntaxNodeKind::ClassVariable, target_span, name: "@@counter")
  value_span = builder.span("1_u64")
  value = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    value_span,
    value: "1",
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1_u64", 1_u64, AdamasV2::IntegerLiteralKind::DecimalUInt64)
  )
  builder.append(
    AdamasV2::SyntaxNodeKind::OpAssign,
    builder.between(target_span, value_span),
    [target, value],
    name: "+",
    name_span: builder.span("+=")
  )
end

private def class_variable_call_block_local(builder : IndependentClassVariableCallBlockBuilder, target_name : String, value : AdamasV2::NodeRef) : AdamasV2::NodeRef
  target_span = builder.span(target_name)
  target = builder.append(AdamasV2::SyntaxNodeKind::Var, target_span, name: target_name)
  builder.append(
    AdamasV2::SyntaxNodeKind::Assign,
    builder.between(target_span, builder.node(value).span),
    [target, value]
  )
end

private def class_variable_call_block_call(
  builder : IndependentClassVariableCallBlockBuilder,
  block : AdamasV2::NodeRef,
  occurrence : Int32 = 0,
) : AdamasV2::NodeRef
  receiver_span = builder.span("@@mutex", occurrence)
  receiver = builder.append(AdamasV2::SyntaxNodeKind::ClassVariable, receiver_span, name: "@@mutex")
  name_span = builder.span("synchronize", occurrence)
  call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    builder.between(receiver_span, name_span),
    [receiver],
    name: "synchronize",
    call_form: AdamasV2::CallForm::Receiver,
    name_span: name_span
  )
  builder.append(
    AdamasV2::SyntaxNodeKind::CallWithBlock,
    builder.between(builder.node(call).span, builder.node(block).span),
    [call, block]
  )
end

private def class_variable_call_block_block(
  builder : IndependentClassVariableCallBlockBuilder,
  statements : Array(AdamasV2::NodeRef),
  occurrence : Int32 = 0,
  end_occurrence : Int32 = 0,
) : AdamasV2::NodeRef
  opening = builder.span("do", occurrence)
  ending = builder.span("end", end_occurrence)
  builder.append(
    AdamasV2::SyntaxNodeKind::Block,
    AdamasV2::SourceSpan.new(builder.revision, opening.start_byte, ending.end_byte),
    statements,
    end_span: ending
  )
end

private def class_variable_call_block_case(role : Symbol) : ClassVariableCallBlockCase
  case role
  when :ordinary_class_method
    ClassVariableCallBlockCase.new(
      "class Owner\n  def work\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n"
    )
  when :class_receiver_method
    ClassVariableCallBlockCase.new(
      "class Owner\n  def self.work : Int32\n    result = @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n",
      self_receiver: true,
      method_local: true
    )
  when :module_receiver_method
    ClassVariableCallBlockCase.new(
      "module Owner\n  def self.work : Int32\n    result = @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n",
      owner_kind: AdamasV2::SyntaxNodeKind::ModuleDef,
      self_receiver: true,
      method_local: true
    )
  when :outer_private_class
    ClassVariableCallBlockCase.new(
      "private class Owner\n  def work\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n",
      outer_private: true
    )
  when :method_body_expressions
    ClassVariableCallBlockCase.new(
      "class Owner\n  def work\n    2\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n",
      body_expressions: true
    )
  when :block_local_op_assignment
    ClassVariableCallBlockCase.new(
      "class Owner\n  def work\n    @@mutex.synchronize do\n      value = @@counter += 1_u64\n    end\n  end\nend\n",
      block_local: true
    )
  when :nested_bare_blocks
    ClassVariableCallBlockCase.new(
      "class Owner\n  def work\n    @@mutex.synchronize do\n      @@mutex.synchronize do\n        @@counter += 1_u64\n      end\n    end\n  end\nend\n",
      nested: true
    )
  when :nested_local_blocks
    ClassVariableCallBlockCase.new(
      "class Owner\n  def work\n    result = @@mutex.synchronize do\n      inner = @@mutex.synchronize do\n        @@counter += 1_u64\n      end\n    end\n  end\nend\n",
      method_local: true,
      nested: true,
      inner_local: true
    )
  else
    raise "unknown ownership case #{role}"
  end
end

private def class_variable_call_block_owner_tree(role : Symbol) : {IndependentClassVariableCallBlockBuilder, AdamasV2::NodeRef}
  example = class_variable_call_block_case(role)
  builder = IndependentClassVariableCallBlockBuilder.new(example.source, role.to_s)
  write = class_variable_call_block_write(builder)

  call_block = if example.nested
                 inner_block = class_variable_call_block_block(builder, [write], 1, 0)
                 inner_call_block = class_variable_call_block_call(builder, inner_block, 1)
                 inner_statement = if example.inner_local
                                     class_variable_call_block_local(builder, "inner", inner_call_block)
                                   else
                                     inner_call_block
                                   end
                 outer_block = class_variable_call_block_block(builder, [inner_statement], 0, 1)
                 class_variable_call_block_call(builder, outer_block, 0)
               else
                 statement = if example.block_local
                               class_variable_call_block_local(builder, "value", write)
                             else
                               write
                             end
                 block = class_variable_call_block_block(builder, [statement])
                 class_variable_call_block_call(builder, block)
               end

  method_statement = if example.method_local
                       class_variable_call_block_local(builder, "result", call_block)
                     else
                       call_block
                     end
  if example.body_expressions
    number_span = builder.span("2")
    number = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      number_span,
      value: "2",
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    expression = builder.append(
      AdamasV2::SyntaxNodeKind::Expressions,
      builder.between(number_span, builder.node(method_statement).span),
      [number, method_statement]
    )
    method_statement = expression
  end

  method_body_span = builder.node(method_statement).span
  method_body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, method_body_span, [method_statement])
  method_name = builder.span("work")
  signature = if example.self_receiver
                result_segment_span = builder.span("Int32")
                result_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, result_segment_span, name: "Int32")
                result_path = builder.append(AdamasV2::SyntaxNodeKind::Path, result_segment_span, [result_segment])
                colon = builder.span(":")
                builder.append(
                  AdamasV2::SyntaxNodeKind::MethodSignature,
                  AdamasV2::SourceSpan.new(builder.revision, colon.start_byte, result_segment_span.end_byte),
                  [result_path]
                )
              else
                builder.append(AdamasV2::SyntaxNodeKind::MethodSignature, builder.point(method_name.end_byte))
              end
  method_children = [] of AdamasV2::NodeRef
  if example.self_receiver
    receiver_span = builder.span("self")
    method_children << builder.append(AdamasV2::SyntaxNodeKind::MethodSelfReceiver, receiver_span, value: "self")
  end
  method_children << signature
  method_children << method_body
  method_end = builder.span("end", example.nested ? 2 : 1)
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("def").start_byte, method_end.end_byte),
    method_children,
    name: "work",
    name_span: method_name,
    end_span: method_end
  )
  nominal_member = builder.append(
    AdamasV2::SyntaxNodeKind::NominalBody,
    builder.node(method).span,
    [method]
  )
  owner_name_span = builder.span("Owner")
  owner_name = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, owner_name_span, name: "Owner")
  owner_path = builder.append(AdamasV2::SyntaxNodeKind::Path, owner_name_span, [owner_name])
  owner_end = builder.span("end", example.nested ? 3 : 2)
  owner_keyword = if example.owner_kind.module_def?
                    builder.span("module")
                  else
                    builder.span("class")
                  end
  owner = builder.append(
    example.owner_kind,
    AdamasV2::SourceSpan.new(builder.revision, owner_keyword.start_byte, owner_end.end_byte),
    [owner_path, nominal_member],
    end_span: owner_end
  )
  root = if example.outer_private
           builder.append(
             AdamasV2::SyntaxNodeKind::VisibilityModifier,
             AdamasV2::SourceSpan.new(builder.revision, builder.span("private").start_byte, owner_end.end_byte),
             [owner],
             visibility: AdamasV2::DeclarationVisibility::Private
           )
         else
           owner
         end
  {builder, root}
end

private def class_variable_call_block_attach_method(
  builder : IndependentClassVariableCallBlockBuilder,
  method_body_child : AdamasV2::NodeRef,
  method_end_occurrence : Int32,
  wrap_method_visibility : Bool = false,
) : AdamasV2::NodeRef
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    builder.node(method_body_child).span,
    [method_body_child]
  )
  method_name = builder.span("work")
  signature = builder.append(AdamasV2::SyntaxNodeKind::MethodSignature, builder.point(method_name.end_byte))
  ending = builder.span("end", method_end_occurrence)
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("def").start_byte, ending.end_byte),
    [signature, body],
    name: "work",
    name_span: method_name,
    end_span: ending
  )
  member = if wrap_method_visibility
             builder.append(
               AdamasV2::SyntaxNodeKind::VisibilityModifier,
               AdamasV2::SourceSpan.new(builder.revision, builder.span("private").start_byte, ending.end_byte),
               [method],
               visibility: AdamasV2::DeclarationVisibility::Private
             )
           else
             method
           end
  nominal_body = builder.append(
    AdamasV2::SyntaxNodeKind::NominalBody,
    builder.node(member).span,
    [member]
  )
  path_segment_span = builder.span("Owner")
  path_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, path_segment_span, name: "Owner")
  path = builder.append(AdamasV2::SyntaxNodeKind::Path, path_segment_span, [path_segment])
  owner_end = builder.span("end", method_end_occurrence + 1)
  owner = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("class").start_byte, owner_end.end_byte),
    [path, nominal_body],
    end_span: owner_end
  )
  owner
end

private def class_variable_call_block_owner_negative_tree(role : Symbol) : {IndependentClassVariableCallBlockBuilder, AdamasV2::NodeRef}
  source = case role
           when :root_call_with_block
             "@@mutex.synchronize do\n  @@counter += 1_u64\nend\n"
           when :function_body
             "@@mutex.synchronize do\n  @@counter += 1_u64\nend\n"
           when :visibility_method
             "class Owner\n  private def work\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n"
           when :postfix_if_body
             "class Owner\n  def work\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end if true\n  end\nend\n"
           when :postfix_unless_body
             "class Owner\n  def work\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end unless false\n  end\nend\n"
           when :expressions_inside_block
             "class Owner\n  def work\n    @@mutex.synchronize do\n      @@counter += 1_u64\n      2\n    end\n  end\nend\n"
           when :return_value_wrapper
             "class Owner\n  def work\n    @@mutex.synchronize do\n      return @@counter += 1_u64\n    end\n  end\nend\n"
           when :second_assign_layer
             "class Owner\n  def work\n    @@mutex.synchronize do\n      outer = inner = @@counter += 1_u64\n    end\n  end\nend\n"
           else
             raise "unknown rejected ownership case #{role}"
           end
  builder = IndependentClassVariableCallBlockBuilder.new(source, "negative-#{role}")
  write = class_variable_call_block_write(builder)

  body_statement = case role
                   when :expressions_inside_block
                     number_span = builder.span("2")
                     number = builder.append(
                       AdamasV2::SyntaxNodeKind::NumberLiteral,
                       number_span,
                       value: "2",
                       integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
                     )
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Expressions,
                       builder.between(builder.node(write).span, number_span),
                       [write, number]
                     )
                   when :return_value_wrapper
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Return,
                       AdamasV2::SourceSpan.new(builder.revision, builder.span("return").start_byte, builder.node(write).span.end_byte),
                       [write]
                     )
                   when :second_assign_layer
                     inner = class_variable_call_block_local(builder, "inner", write)
                     class_variable_call_block_local(builder, "outer", inner)
                   else
                     write
                   end

  block = class_variable_call_block_block(builder, [body_statement])
  call_block = class_variable_call_block_call(builder, block)
  case role
  when :root_call_with_block
    {builder, call_block}
  when :function_body
    body = builder.append(AdamasV2::SyntaxNodeKind::FunctionBody, builder.node(call_block).span, [call_block])
    {builder, body}
  when :postfix_if_body, :postfix_unless_body
    condition_text = role == :postfix_if_body ? "true" : "false"
    keyword = role == :postfix_if_body ? "if" : "unless"
    condition_span = builder.span(condition_text)
    condition = builder.append(AdamasV2::SyntaxNodeKind::BoolLiteral, condition_span, value: condition_text)
    empty_else = builder.append(AdamasV2::SyntaxNodeKind::Nop, builder.point(condition_span.end_byte))
    control = builder.append(
      role == :postfix_if_body ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless,
      AdamasV2::SourceSpan.new(builder.revision, builder.node(call_block).span.start_byte, condition_span.end_byte),
      [condition, call_block, empty_else]
    )
    raise "control marker missing" unless builder.span(keyword).start_byte > builder.node(call_block).span.end_byte
    root = class_variable_call_block_attach_method(builder, control, 1)
    {builder, root}
  else
    root = class_variable_call_block_attach_method(builder, call_block, 1, role == :visibility_method)
    {builder, root}
  end
end

private def class_variable_call_block_expect_owner_error(
  builder : IndependentClassVariableCallBlockBuilder,
  root : AdamasV2::NodeRef,
) : Nil
  error = expect_raises(ArgumentError) { builder.finish(root) }
  error.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
end

describe "independently constructed class-variable call-block ownership" do
  it "admits a direct block statement in an ordinary class method" do
    builder, root = class_variable_call_block_owner_tree(:ordinary_class_method)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "admits a method-local call-block in a class self receiver method" do
    builder, root = class_variable_call_block_owner_tree(:class_receiver_method)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "admits a method-local call-block in a module self receiver method" do
    builder, root = class_variable_call_block_owner_tree(:module_receiver_method)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "admits the direct method beneath an outer-private class wrapper" do
    builder, root = class_variable_call_block_owner_tree(:outer_private_class)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "admits the optional MethodBody Expressions wrapper" do
    builder, root = class_variable_call_block_owner_tree(:method_body_expressions)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "admits exactly one local RHS around an OpAssign in the block body" do
    builder, root = class_variable_call_block_owner_tree(:block_local_op_assignment)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "admits repeated bare receiver-call block slots" do
    builder, root = class_variable_call_block_owner_tree(:nested_bare_blocks)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.call_with_block?).should eq(2)
  end

  it "admits repeated receiver-call block slots with local initializers" do
    builder, root = class_variable_call_block_owner_tree(:nested_local_blocks)
    error = nil.as(ArgumentError?)
    tree = nil.as(AdamasV2::SyntaxTree?)
    begin
      tree = builder.finish(root)
    rescue caught : ArgumentError
      error = caught
    end
    if caught = error
      caught.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    end
    tree.should_not be_nil
    tree.not_nil!.nodes.count(&.kind.call_with_block?).should eq(2)
    tree.not_nil!.nodes.count(&.kind.assign?).should eq(2)
  end

  it "rejects locally valid OpAssign nodes rooted at CallWithBlock or FunctionBody" do
    {:root_call_with_block, :function_body}.each do |role|
      builder, root = class_variable_call_block_owner_negative_tree(role)
      class_variable_call_block_expect_owner_error(builder, root)
    end
  end

  it "rejects a locally valid OpAssign hidden beneath a visibility-wrapped MethodDef" do
    builder, root = class_variable_call_block_owner_negative_tree(:visibility_method)
    class_variable_call_block_expect_owner_error(builder, root)
  end

  it "rejects locally valid call-block writes in postfix if and unless bodies" do
    {:postfix_if_body, :postfix_unless_body}.each do |role|
      builder, root = class_variable_call_block_owner_negative_tree(role)
      class_variable_call_block_expect_owner_error(builder, root)
    end
  end

  it "rejects a write wrapped by Expressions inside a Block" do
    builder, root = class_variable_call_block_owner_negative_tree(:expressions_inside_block)
    class_variable_call_block_expect_owner_error(builder, root)
  end

  it "rejects a write wrapped as a Return value inside a Block" do
    builder, root = class_variable_call_block_owner_negative_tree(:return_value_wrapper)
    class_variable_call_block_expect_owner_error(builder, root)
  end

  it "rejects an OpAssign behind a second local Assign layer" do
    builder, root = class_variable_call_block_owner_negative_tree(:second_assign_layer)
    class_variable_call_block_expect_owner_error(builder, root)
  end

  it "reports malformed CallWithBlock children before attempting ownership" do
    source = "mutex.synchronize do\n  @@counter += 1_u64\nend\n"
    builder = IndependentClassVariableCallBlockBuilder.new(source, "missing-cwb-call")
    write = class_variable_call_block_write(builder)
    block = class_variable_call_block_block(builder, [write])
    root = builder.append(AdamasV2::SyntaxNodeKind::CallWithBlock, builder.node(block).span, [block])
    error = expect_raises(ArgumentError) { builder.finish(root) }
    error.message.should eq("CallWithBlock requires a receiver Call followed by one source-owned Block and no metadata")
  end

  it "reports missing and swapped receiver-call or Block slots as early shape errors" do
    source = "@@mutex.synchronize do\n  @@counter += 1_u64\nend\n"
    builder = IndependentClassVariableCallBlockBuilder.new(source, "missing-call-block")
    write = class_variable_call_block_write(builder)
    block = class_variable_call_block_block(builder, [write])
    receiver_span = builder.span("@@mutex")
    receiver = builder.append(AdamasV2::SyntaxNodeKind::ClassVariable, receiver_span, name: "@@mutex")
    name_span = builder.span("synchronize")
    call = builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      builder.between(receiver_span, name_span),
      [receiver],
      name: "synchronize",
      call_form: AdamasV2::CallForm::Receiver,
      name_span: name_span
    )

    missing_block = builder.append(AdamasV2::SyntaxNodeKind::CallWithBlock, builder.node(call).span, [call])
    missing_block_error = expect_raises(ArgumentError) { builder.finish(missing_block) }
    missing_block_error.message.should eq("CallWithBlock requires a receiver Call followed by one source-owned Block and no metadata")

    swapped_source = "do\n  @@counter += 1_u64\nend @@mutex.synchronize\n"
    swapped_builder = IndependentClassVariableCallBlockBuilder.new(swapped_source, "swapped-call-block")
    swapped_write = class_variable_call_block_write(swapped_builder)
    swapped_block = class_variable_call_block_block(swapped_builder, [swapped_write])
    swapped_receiver_span = swapped_builder.span("@@mutex")
    swapped_receiver = swapped_builder.append(AdamasV2::SyntaxNodeKind::ClassVariable, swapped_receiver_span, name: "@@mutex")
    swapped_name_span = swapped_builder.span("synchronize")
    swapped_call = swapped_builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      swapped_builder.between(swapped_receiver_span, swapped_name_span),
      [swapped_receiver],
      name: "synchronize",
      call_form: AdamasV2::CallForm::Receiver,
      name_span: swapped_name_span
    )
    swapped_root = swapped_builder.append(
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      swapped_builder.between(swapped_builder.node(swapped_block).span, swapped_builder.node(swapped_call).span),
      [swapped_block, swapped_call]
    )
    swapped_error = expect_raises(ArgumentError) { swapped_builder.finish(swapped_root) }
    swapped_error.message.should eq("CallWithBlock requires a receiver Call followed by one source-owned Block and no metadata")

    no_receiver_builder = IndependentClassVariableCallBlockBuilder.new(source, "missing-receiver")
    no_receiver_write = class_variable_call_block_write(no_receiver_builder)
    no_receiver_block = class_variable_call_block_block(no_receiver_builder, [no_receiver_write])
    no_receiver_name = no_receiver_builder.span("synchronize")
    no_receiver_call = no_receiver_builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(no_receiver_builder.revision, no_receiver_builder.span("@@mutex").start_byte, no_receiver_name.end_byte),
      [] of AdamasV2::NodeRef,
      name: "synchronize",
      call_form: AdamasV2::CallForm::Receiver,
      name_span: no_receiver_name
    )
    no_receiver_root = no_receiver_builder.append(
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      no_receiver_builder.between(no_receiver_builder.node(no_receiver_call).span, no_receiver_builder.node(no_receiver_block).span),
      [no_receiver_call, no_receiver_block]
    )
    no_receiver_error = expect_raises(ArgumentError) { no_receiver_builder.finish(no_receiver_root) }
    no_receiver_error.message.should eq("Call form or arity does not match the bounded grammar")
  end

  it "reports a local assignment with a non-variable target as a shape error, not an owner proof" do
    source = "class Owner\n  def work\n    1 = 2\n  end\nend\n"
    builder = IndependentClassVariableCallBlockBuilder.new(source, "wrong-local-target")
    target_span = builder.span("1")
    target = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      target_span,
      value: "1",
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    value_span = builder.span("2")
    value = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      value_span,
      value: "2",
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    assignment = builder.append(AdamasV2::SyntaxNodeKind::Assign, builder.between(target_span, value_span), [target, value])
    error = expect_raises(ArgumentError) { builder.finish(assignment) }
    error.message.should eq("Assign nodes require a source-owned variable target, value, and no payload")
  end

  it "reports reversed assignment child references before local assignment shape" do
    source = "class Owner\n  def work\n    value = 2\n  end\nend\n"
    builder = IndependentClassVariableCallBlockBuilder.new(source, "reversed-local-slots")
    target_span = builder.span("value")
    target = builder.append(AdamasV2::SyntaxNodeKind::Var, target_span, name: "value")
    value_span = builder.span("2")
    value = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      value_span,
      value: "2",
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    assignment = builder.append(
      AdamasV2::SyntaxNodeKind::Assign,
      builder.between(target_span, value_span),
      [value, target]
    )
    error = expect_raises(ArgumentError) { builder.finish(assignment) }
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "reports a missing local assignment value slot as an early shape error" do
    source = "class Owner\n  def work\n    value = 2\n  end\nend\n"
    builder = IndependentClassVariableCallBlockBuilder.new(source, "missing-local-value")
    target_span = builder.span("value")
    target = builder.append(AdamasV2::SyntaxNodeKind::Var, target_span, name: "value")
    assignment = builder.append(AdamasV2::SyntaxNodeKind::Assign, target_span, [target])
    error = expect_raises(ArgumentError) { builder.finish(assignment) }
    error.message.should eq("Assign nodes require a source-owned variable target, value, and no payload")
  end

  it "rejects foreign and detached references before shape or owner validation" do
    source = "nil\n"
    foreign_builder = IndependentClassVariableCallBlockBuilder.new(source, "foreign-reference")
    foreign_arena = AdamasV2::ArenaId.create(foreign_builder.revision, "foreign")
    foreign_ref = AdamasV2::NodeRef.new(foreign_arena, 0_i64)

    builder = IndependentClassVariableCallBlockBuilder.new(source, "foreign-reference-target")
    root = builder.append(AdamasV2::SyntaxNodeKind::Nop, builder.point(0_i64), [foreign_ref])
    foreign_error = expect_raises(AdamasV2::NodeRef::OwnerMismatchError) { builder.finish(root) }
    foreign_error.message.should eq("node reference belongs to a different arena")

    detached_builder = IndependentClassVariableCallBlockBuilder.new(source, "detached-reference")
    detached = AdamasV2::NodeRef.new(detached_builder.arena, 9_i64)
    detached_root = detached_builder.append(AdamasV2::SyntaxNodeKind::Nop, detached_builder.point(0_i64), [detached])
    detached_error = expect_raises(AdamasV2::NodeRef::InvalidIndexError) { detached_builder.finish(detached_root) }
    detached_error.message.should eq("node reference index is out of range")
  end

  it "reports a foreign source span before owner validation" do
    revision_builder = IndependentClassVariableCallBlockBuilder.new("nil\n", "foreign-span-source")
    source_builder = IndependentClassVariableCallBlockBuilder.new("nil\n", "foreign-span-target")
    foreign_span = revision_builder.span("nil")
    root = source_builder.append(AdamasV2::SyntaxNodeKind::NilLiteral, foreign_span)
    error = expect_raises(ArgumentError) { source_builder.finish(root) }
    error.message.should eq("source span belongs to a different source revision")
  end
end
