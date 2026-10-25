require "../spec_helper"

private def union_type_guard_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("union-type-guard", "mem://union-type-guard/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def union_type_guard_expect_unsupported(
  source : String,
  label : String,
  expected_code : AdamasV2::ParseIssueCode,
  expected_text : String,
) : Nil
  revision, result = union_type_guard_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(expected_code)
  range = issue.range.as(AdamasV2::SourceSpan)
  String.new(revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq(expected_text)
end

private class UnionTypeGuardTreeBuilder
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("union-type-forged-tree", "mem://union-type-guard/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "union-type-guard")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(start_byte : Int64, end_byte : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte, end_byte)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    value : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    is_struct : Bool = false,
    is_abstract : Bool = false,
    visibility : AdamasV2::DeclarationVisibility? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, value, children, call_form, name_span,
      false, is_struct, is_abstract, visibility, end_span
    )
    ref
  end

  def nodes : Array(AdamasV2::SyntaxNode)
    @nodes.dup
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def union_type_guard_explicit_function_root(
  builder : UnionTypeGuardTreeBuilder,
  type_ref : AdamasV2::NodeRef,
  parameter_name : String? = nil,
) : AdamasV2::NodeRef
  source = builder.source
  type = builder.nodes[type_ref.index.to_i32]
  signature_start = source.index('(').not_nil!.to_i64
  signature_children = [] of AdamasV2::NodeRef

  if name = parameter_name
    name_start = source.index("#{name} : ").not_nil!.to_i64
    name_span = builder.span(name_start, name_start + name.bytesize.to_i64)
    parameter = builder.append(
      AdamasV2::SyntaxNodeKind::Parameter,
      builder.span(name_start, type.span.end_byte),
      [type_ref],
      name: name,
      name_span: name_span
    )
    signature_children << parameter
    result_start = source.rindex("String").not_nil!.to_i64
    signature_children << union_type_guard_path(builder, "String", result_start)
  else
    signature_children << type_ref
  end

  signature_end = builder.nodes[signature_children.last.index.to_i32].span.end_byte
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::FunctionSignature,
    builder.span(signature_start, signature_end),
    signature_children
  )

  body_start = source.rindex("value").not_nil!.to_i64
  body_name_span = builder.span(body_start, body_start + "value".bytesize.to_i64)
  body_value = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    body_name_span,
    name: "value"
  )
  body = builder.append(AdamasV2::SyntaxNodeKind::FunctionBody, body_name_span, [body_value])
  function_name_start = source.index("f(").not_nil!.to_i64
  function_name_span = builder.span(function_name_start, function_name_start + 1)
  end_start = source.rindex("end").not_nil!.to_i64
  builder.append(
    AdamasV2::SyntaxNodeKind::FunctionDef,
    builder.span(0_i64, end_start + 3),
    [signature, body],
    name: "f",
    name_span: function_name_span
  )
end

private def union_type_guard_path(
  builder : UnionTypeGuardTreeBuilder,
  spelling : String,
  start_byte : Int64,
) : AdamasV2::NodeRef
  name_span = builder.span(start_byte, start_byte + spelling.bytesize.to_i64)
  segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, name_span, name: spelling)
  builder.append(AdamasV2::SyntaxNodeKind::Path, name_span, [segment])
end

private def union_type_guard_nominal_class_root(
  builder : UnionTypeGuardTreeBuilder,
  member : AdamasV2::NodeRef,
  member_start : Int64,
  member_end : Int64,
) : AdamasV2::NodeRef
  source = builder.source
  class_start = source.index("class").not_nil!.to_i64
  class_name_start = source.index("C").not_nil!.to_i64
  outer_end = source.rindex("end").not_nil!.to_i64
  path = union_type_guard_path(builder, "C", class_name_start)
  body = builder.append(
    AdamasV2::SyntaxNodeKind::NominalBody,
    builder.span(member_start, member_end),
    [member]
  )
  builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    builder.span(class_start, outer_end + 3),
    [path, body],
    end_span: builder.span(outer_end, outer_end + 3)
  )
end

private def union_type_guard_nominal_method_tree(
  source : String,
  label : String,
  route : String = "direct",
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  array_start = source.index("Array").not_nil!.to_i64
  first_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  array_close = source.index(")", second_start).not_nil!.to_i64
  array_end = array_close + 1
  array_path = union_type_guard_path(builder, "Array", array_start)

  first = union_type_guard_path(builder, "Int32", first_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, second_start + "String".bytesize.to_i64),
    [first, second]
  )
  generic = builder.append(
    AdamasV2::SyntaxNodeKind::GenericType,
    builder.span(array_start, array_end),
    [array_path, union]
  )

  parameter_name = "values"
  parameter_start = source.index(parameter_name).not_nil!.to_i64
  parameter_name_span = builder.span(parameter_start, parameter_start + parameter_name.bytesize.to_i64)
  parameter_children = [generic]
  parameter_end = array_end
  if route == "default"
    equals_start = source.index("= nil").not_nil!.to_i64
    nil_start = source.index("nil", equals_start).not_nil!.to_i64
    nil_end = nil_start + "nil".bytesize.to_i64
    nil_value = builder.append(AdamasV2::SyntaxNodeKind::NilLiteral, builder.span(nil_start, nil_end))
    default = builder.append(
      AdamasV2::SyntaxNodeKind::ParameterDefault,
      builder.span(equals_start, nil_end),
      [nil_value]
    )
    parameter_children << default
    parameter_end = nil_end
  end
  parameter = builder.append(
    AdamasV2::SyntaxNodeKind::MethodParameter,
    builder.span(parameter_start, parameter_end),
    parameter_children,
    name: parameter_name,
    name_span: parameter_name_span
  )

  method_name_start = source.index("f(").not_nil!.to_i64
  signature_open = method_name_start + 1
  signature_close = if route == "receiver"
                      source.index(") : Int32\n", signature_open).not_nil!.to_i64
                    else
                      source.index(")\n", signature_open).not_nil!.to_i64
                    end
  signature_children = [parameter]
  signature_end = signature_close + 1
  if route == "receiver"
    result_start = source.index(": Int32", signature_close).not_nil!.to_i64 + 2
    result = union_type_guard_path(builder, "Int32", result_start)
    signature_children << result
    signature_end = result_start + "Int32".bytesize.to_i64
  end
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    builder.span(signature_open, signature_end),
    signature_children
  )
  method_end = source.index("end", signature_close + 1).not_nil!.to_i64
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    builder.span(method_end, method_end)
  )
  definition_start = source.index("def").not_nil!.to_i64
  method_name_span = builder.span(method_name_start, method_name_start + 1)
  method_children = [] of AdamasV2::NodeRef
  if route == "receiver"
    receiver_start = source.index("self").not_nil!.to_i64
    receiver = builder.append(
      AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
      builder.span(receiver_start, receiver_start + "self".bytesize.to_i64),
      value: "self"
    )
    method_children << receiver
  end
  method_children << signature
  method_children << body
  method_end_span = builder.span(method_end, method_end + 3)
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    builder.span(definition_start, method_end + 3),
    method_children,
    name: "f",
    name_span: method_name_span,
    end_span: method_end_span
  )

  member = method
  member_start = definition_start
  if route == "visibility"
    visibility_start = source.index("private").not_nil!.to_i64
    member_start = visibility_start
    member = builder.append(
      AdamasV2::SyntaxNodeKind::VisibilityModifier,
      builder.span(visibility_start, method_end + 3),
      [method],
      visibility: AdamasV2::DeclarationVisibility::Private
    )
  end

  root = union_type_guard_nominal_class_root(builder, member, member_start, method_end + 3)
  {builder, root}
end

private def union_type_guard_nominal_ivar_method_tree(
  source : String,
  label : String,
  route : String = "direct",
  nominal_owner : Bool = true,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  ivar_start = source.index("@value").not_nil!.to_i64
  type_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", type_start).not_nil!.to_i64
  type_end = second_start + "String".bytesize.to_i64
  first = union_type_guard_path(builder, "Int32", type_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(type_start, type_end),
    [first, second]
  )
  parameter_children = [union]
  parameter_end = type_end
  if route == "default"
    equals_start = source.index("= nil").not_nil!.to_i64
    nil_start = source.index("nil", equals_start).not_nil!.to_i64
    nil_end = nil_start + "nil".bytesize.to_i64
    nil_value = builder.append(AdamasV2::SyntaxNodeKind::NilLiteral, builder.span(nil_start, nil_end))
    default = builder.append(
      AdamasV2::SyntaxNodeKind::ParameterDefault,
      builder.span(equals_start, nil_end),
      [nil_value]
    )
    parameter_children << default
    parameter_end = nil_end
  end
  ivar_name_span = builder.span(ivar_start, ivar_start + "@value".bytesize.to_i64)
  parameter = builder.append(
    AdamasV2::SyntaxNodeKind::InstanceVariableParameter,
    builder.span(ivar_start, parameter_end),
    parameter_children,
    name: "value",
    name_span: ivar_name_span
  )

  method_name_start = source.index("f(").not_nil!.to_i64
  signature_open = method_name_start + 1
  signature_close = if route == "receiver"
                      source.index(") : Int32\n", signature_open).not_nil!.to_i64
                    else
                      source.index(")\n", signature_open).not_nil!.to_i64
                    end
  signature_children = [parameter]
  signature_end = signature_close + 1
  if route == "receiver"
    result_start = source.index(": Int32", signature_close).not_nil!.to_i64 + 2
    result = union_type_guard_path(builder, "Int32", result_start)
    signature_children << result
    signature_end = result_start + "Int32".bytesize.to_i64
  end
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    builder.span(signature_open, signature_end),
    signature_children
  )
  method_end = source.index("end", signature_close + 1).not_nil!.to_i64
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    builder.span(method_end, method_end)
  )

  method_children = [] of AdamasV2::NodeRef
  if route == "receiver"
    receiver_start = source.index("self").not_nil!.to_i64
    method_children << builder.append(
      AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
      builder.span(receiver_start, receiver_start + "self".bytesize.to_i64),
      value: "self"
    )
  end
  method_children << signature
  method_children << body
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    builder.span(source.index("def").not_nil!.to_i64, method_end + 3),
    method_children,
    name: "f",
    name_span: builder.span(method_name_start, method_name_start + 1),
    end_span: builder.span(method_end, method_end + 3)
  )

  member = method
  member_start = source.index("def").not_nil!.to_i64
  if route == "visibility"
    visibility_start = source.index("private").not_nil!.to_i64
    member_start = visibility_start
    member = builder.append(
      AdamasV2::SyntaxNodeKind::VisibilityModifier,
      builder.span(visibility_start, method_end + 3),
      [method],
      visibility: AdamasV2::DeclarationVisibility::Private
    )
  end

  root = if nominal_owner
           union_type_guard_nominal_class_root(builder, member, member_start, method_end + 3)
         else
           member
         end
  {builder, root}
end

private def union_type_guard_nominal_generic_result_tree(
  source : String,
  label : String,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  array_start = source.index("Array").not_nil!.to_i64
  first_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  union_end = second_start + "String".bytesize.to_i64
  generic_end = source.index(")", union_end).not_nil!.to_i64 + 1
  array_path = union_type_guard_path(builder, "Array", array_start)
  first = union_type_guard_path(builder, "Int32", first_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, union_end),
    [first, second]
  )
  generic = builder.append(
    AdamasV2::SyntaxNodeKind::GenericType,
    builder.span(array_start, generic_end),
    [array_path, union]
  )

  signature_start = source.index("f(").not_nil!.to_i64 + 1
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    builder.span(signature_start, generic_end),
    [generic]
  )
  method_end = source.index("end", generic_end).not_nil!.to_i64
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    builder.span(method_end, method_end)
  )
  method_name_start = source.index("f(").not_nil!.to_i64
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    builder.span(source.index("def").not_nil!.to_i64, method_end + 3),
    [signature, body],
    name: "f",
    name_span: builder.span(method_name_start, method_name_start + 1),
    end_span: builder.span(method_end, method_end + 3)
  )
  root = union_type_guard_nominal_class_root(builder, method, source.index("def").not_nil!.to_i64, method_end + 3)
  {builder, root}
end

private def union_type_guard_nominal_result_tree(
  source : String,
  label : String,
  route : String = "direct",
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  union_start = source.index("Int32").not_nil!.to_i64
  second_start = source.index("String", union_start).not_nil!.to_i64
  union_end = second_start + "String".bytesize.to_i64
  first = union_type_guard_path(builder, "Int32", union_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(union_start, union_end),
    [first, second]
  )

  result = union
  if route == "grouped"
    group_start = source.index("(Int32 | String)").not_nil!.to_i64
    result = builder.append(
      AdamasV2::SyntaxNodeKind::GroupedType,
      builder.span(group_start, group_start + "(Int32 | String)".bytesize.to_i64),
      [union]
    )
  end

  method_name_start = source.index("f(").not_nil!.to_i64
  signature_start = method_name_start + 1
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    builder.span(signature_start, builder.nodes[result.index.to_i32].span.end_byte),
    [result]
  )
  method_end = source.index("end", builder.nodes[result.index.to_i32].span.end_byte).not_nil!.to_i64
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    builder.span(method_end, method_end)
  )
  definition_start = source.index("def").not_nil!.to_i64
  method_name_span = builder.span(method_name_start, method_name_start + 1)
  method_children = [] of AdamasV2::NodeRef
  if route == "receiver"
    receiver_start = source.index("self").not_nil!.to_i64
    method_children << builder.append(
      AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
      builder.span(receiver_start, receiver_start + "self".bytesize.to_i64),
      value: "self"
    )
  end
  method_children << signature
  method_children << body
  method_end_span = builder.span(method_end, method_end + 3)
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    builder.span(definition_start, method_end + 3),
    method_children,
    name: "f",
    name_span: method_name_span,
    end_span: method_end_span
  )

  member = method
  member_start = definition_start
  if route.in?("visibility", "private", "protected")
    visibility_keyword = route == "protected" ? "protected" : "private"
    visibility_start = source.index(visibility_keyword).not_nil!.to_i64
    visibility = route == "protected" ? AdamasV2::DeclarationVisibility::Protected : AdamasV2::DeclarationVisibility::Private
    member_start = visibility_start
    member = builder.append(
      AdamasV2::SyntaxNodeKind::VisibilityModifier,
      builder.span(visibility_start, method_end + 3),
      [method],
      visibility: visibility
    )
  end

  {builder, union_type_guard_nominal_class_root(builder, member, member_start, method_end + 3)}
end

private def union_type_guard_function_generic_parameter_tree(
  source : String,
  label : String,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  array_start = source.index("Array").not_nil!.to_i64
  first_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  union_end = second_start + "String".bytesize.to_i64
  generic_end = source.index(")", union_end).not_nil!.to_i64 + 1
  array_path = union_type_guard_path(builder, "Array", array_start)
  first = union_type_guard_path(builder, "Int32", first_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, union_end),
    [first, second]
  )
  generic = builder.append(
    AdamasV2::SyntaxNodeKind::GenericType,
    builder.span(array_start, generic_end),
    [array_path, union]
  )

  name_start = source.index("values :").not_nil!.to_i64
  name_span = builder.span(name_start, name_start + "values".bytesize.to_i64)
  parameter = builder.append(
    AdamasV2::SyntaxNodeKind::Parameter,
    builder.span(name_start, generic_end),
    [generic],
    name: "values",
    name_span: name_span
  )
  result_start = source.index(": Int32\n", source.index(")").not_nil!.to_i64).not_nil!.to_i64 + 2
  result = union_type_guard_path(builder, "Int32", result_start)
  signature_start = source.index("(").not_nil!.to_i64
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::FunctionSignature,
    builder.span(signature_start, result_start + "Int32".bytesize.to_i64),
    [parameter, result]
  )

  body_start = source.rindex("values").not_nil!.to_i64
  body_value = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    builder.span(body_start, body_start + "values".bytesize.to_i64),
    name: "values"
  )
  body = builder.append(AdamasV2::SyntaxNodeKind::FunctionBody, union_type_guard_body_value_span(builder, body_value), [body_value])
  function_name_start = source.index("f(").not_nil!.to_i64
  end_start = source.rindex("end").not_nil!.to_i64
  root = builder.append(
    AdamasV2::SyntaxNodeKind::FunctionDef,
    builder.span(0_i64, end_start + 3),
    [signature, body],
    name: "f",
    name_span: builder.span(function_name_start, function_name_start + 1)
  )
  {builder, root}
end

private def union_type_guard_body_value_span(
  builder : UnionTypeGuardTreeBuilder,
  value : AdamasV2::NodeRef,
) : AdamasV2::SourceSpan
  builder.nodes[value.index.to_i32].span
end

private def union_type_guard_getter_grouped_generic_tree(
  source : String,
  label : String,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  array_start = source.index("Array").not_nil!.to_i64
  first_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  union_end = second_start + "String".bytesize.to_i64
  array_path = union_type_guard_path(builder, "Array", array_start)
  first = union_type_guard_path(builder, "Int32", first_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, union_end),
    [first, second]
  )
  generic = builder.append(
    AdamasV2::SyntaxNodeKind::GenericType,
    builder.span(array_start, source.index(")", union_end).not_nil!.to_i64 + 1),
    [array_path, union]
  )
  group_start = source.index("(Array").not_nil!.to_i64
  generic_end = source.index(")", union_end).not_nil!.to_i64 + 1
  group_end = source.index(")", generic_end).not_nil!.to_i64 + 1
  grouped = builder.append(
    AdamasV2::SyntaxNodeKind::GroupedType,
    builder.span(group_start, group_end),
    [generic]
  )
  target_start = source.index("value :").not_nil!.to_i64
  target = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    builder.span(target_start, target_start + "value".bytesize.to_i64),
    name: "value"
  )
  declaration = builder.append(
    AdamasV2::SyntaxNodeKind::TypeDeclaration,
    builder.span(target_start, group_end),
    [target, grouped]
  )
  getter_start = source.index("getter").not_nil!.to_i64
  getter_name_span = builder.span(getter_start, getter_start + "getter".bytesize.to_i64)
  getter = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    builder.span(getter_start, group_end),
    [declaration],
    name: "getter",
    call_form: AdamasV2::CallForm::ImplicitArguments,
    name_span: getter_name_span
  )
  {builder, union_type_guard_nominal_class_root(builder, getter, getter_start, group_end)}
end

private def union_type_guard_generic_annotation_tree(
  source : String,
  label : String,
  target_name : String,
  route : String,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  array_start = source.index("Array").not_nil!.to_i64
  first_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  union_end = second_start + "String".bytesize.to_i64
  generic_end = source.index(")", union_end).not_nil!.to_i64 + 1
  first = union_type_guard_path(builder, "Int32", first_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, union_end),
    [first, second]
  )
  type_ref = if route == "flattened_getter"
               union
             else
               array_path = union_type_guard_path(builder, "Array", array_start)
               builder.append(
                 AdamasV2::SyntaxNodeKind::GenericType,
                 builder.span(array_start, generic_end),
                 [array_path, union]
               )
             end
  target_start = source.index(target_name).not_nil!.to_i64
  target_end = target_start + target_name.bytesize.to_i64
  target_kind = route == "field" ? AdamasV2::SyntaxNodeKind::InstanceVariable : AdamasV2::SyntaxNodeKind::Var
  target = builder.append(target_kind, builder.span(target_start, target_end), name: target_name)
  declaration_end = builder.nodes[type_ref.index.to_i32].span.end_byte
  declaration = builder.append(
    AdamasV2::SyntaxNodeKind::TypeDeclaration,
    builder.span(target_start, declaration_end),
    [target, type_ref]
  )

  member = declaration
  member_start = target_start
  if route == "property" || route == "getter" || route == "flattened_getter"
    name = route == "property" ? "property" : "getter"
    call_start = source.index(name).not_nil!.to_i64
    name_span = builder.span(call_start, call_start + name.bytesize.to_i64)
    member = builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      builder.span(call_start, declaration_end),
      [declaration],
      name: name,
      call_form: route == "property" ? AdamasV2::CallForm::NominalProperty : AdamasV2::CallForm::ImplicitArguments,
      name_span: name_span
    )
    member_start = call_start
  end

  {builder, union_type_guard_nominal_class_root(builder, member, member_start, declaration_end)}
end

private def union_type_guard_self_union_root(
  source : String,
  label : String,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  self_start = source.index("self").not_nil!.to_i64
  path_start = source.index("Int32").not_nil!.to_i64
  self_node = builder.append(
    AdamasV2::SyntaxNodeKind::SelfType,
    builder.span(self_start, self_start + "self".bytesize.to_i64),
    value: "self"
  )
  path = union_type_guard_path(builder, "Int32", path_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(self_start, path_start + "Int32".bytesize.to_i64),
    [self_node, path]
  )
  {builder, union}
end

private def union_type_guard_grouped_self_root(
  source : String,
  label : String,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  self_start = source.index("self").not_nil!.to_i64
  self_node = builder.append(
    AdamasV2::SyntaxNodeKind::SelfType,
    builder.span(self_start, self_start + "self".bytesize.to_i64),
    value: "self"
  )
  open = source.index("(").not_nil!.to_i64
  close = source.index(")", self_start).not_nil!.to_i64 + 1
  group = builder.append(
    AdamasV2::SyntaxNodeKind::GroupedType,
    builder.span(open, close),
    [self_node]
  )
  {builder, group}
end

private def union_type_guard_nominal_type_declaration_tree(
  source : String,
  label : String,
  target_name : String,
  property : Bool = false,
) : {UnionTypeGuardTreeBuilder, AdamasV2::NodeRef}
  builder = UnionTypeGuardTreeBuilder.new(source, label)
  target_start = source.index(target_name).not_nil!.to_i64
  target_end = target_start + target_name.bytesize.to_i64
  target_kind = property ? AdamasV2::SyntaxNodeKind::Var : AdamasV2::SyntaxNodeKind::InstanceVariable
  target = builder.append(
    target_kind,
    builder.span(target_start, target_end),
    name: target_name
  )
  first_start = source.index("Int32 | String").not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  first = union_type_guard_path(builder, "Int32", first_start)
  second = union_type_guard_path(builder, "String", second_start)
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, second_start + "String".bytesize.to_i64),
    [first, second]
  )
  declaration = builder.append(
    AdamasV2::SyntaxNodeKind::TypeDeclaration,
    builder.span(target_start, second_start + "String".bytesize.to_i64),
    [target, union]
  )
  declaration_end = second_start + "String".bytesize.to_i64
  member = declaration
  member_start = target_start
  if property
    property_start = source.index("property").not_nil!.to_i64
    property_name_span = builder.span(property_start, property_start + "property".bytesize.to_i64)
    member = builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      builder.span(property_start, declaration_end),
      [declaration],
      name: "property",
      call_form: AdamasV2::CallForm::NominalProperty,
      name_span: property_name_span
    )
    member_start = property_start
  end
  {builder, union_type_guard_nominal_class_root(builder, member, member_start, declaration_end)}
end

private def union_type_guard_tree_error(
  builder : UnionTypeGuardTreeBuilder,
  root : AdamasV2::NodeRef,
  message : String,
) : Nil
  error = expect_raises(ArgumentError) { builder.finish(root) }
  error.message.not_nil!.should contain(message)
end

private def union_type_guard_wrap_root(
  tree : AdamasV2::SyntaxTree,
  kind : AdamasV2::SyntaxNodeKind,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.dup
  root = AdamasV2::NodeRef.new(tree.arena_id, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(root, kind, span, nil, nil, children)
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, nodes)
end

private def union_type_guard_nested_expressions(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  source_end = tree.resolve(tree.root).span.end_byte
  anchor = AdamasV2::SourceSpan.new(tree.revision, source_end, source_end)
  nodes = tree.nodes.dup
  arena = tree.arena_id

  first_nop = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(first_nop, AdamasV2::SyntaxNodeKind::Nop, anchor, nil, nil, [] of AdamasV2::NodeRef)

  inner_span = tree.resolve(tree.root).span
  inner = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(inner, AdamasV2::SyntaxNodeKind::Expressions, inner_span, nil, nil, [tree.root, first_nop])

  second_nop = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(second_nop, AdamasV2::SyntaxNodeKind::Nop, anchor, nil, nil, [] of AdamasV2::NodeRef)

  root = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(root, AdamasV2::SyntaxNodeKind::Expressions, inner_span, nil, nil, [inner, second_nop])
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def union_type_guard_native_rejection(source : String, label : String, expected_type_text : String) : Nil
  revision, result = union_type_guard_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  type = tree.nodes.find do |node|
    node.kind.to_s.in?("UnionType", "GroupedType") &&
      String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]) == expected_type_text
  end.not_nil!
  tree.nodes.any? { |node| node.kind.call? && node.name == "choose" }.should be_true

  lowered = AdamasV2::ScalarProgramLowerer.new(revision, tree).lower
  lowered.program.should be_nil
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  range = diagnostic.range.as(AdamasV2::SourceSpan)
  range.start_byte.should eq(type.span.start_byte)
  range.end_byte.should eq(type.span.end_byte)
end

describe "UnionType/GroupedType ownership guards" do
  it "admits an independently assembled direct nominal MethodSignature result Union" do
    source = "class C\n  def f() : Int32 | String\n  end\nend\n"
    builder, root = union_type_guard_nominal_result_tree(source, "nominal-result-union-donor")
    tree = builder.finish(root)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    result = tree.resolve(signature.children.last)
    result.kind.to_s.should eq("UnionType")
    result.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
    signature.children.last.should eq(result.ref)
  end

  it "admits independently assembled private and protected nominal result owners" do
    {
      {"private", "class C\n  private def f() : Int32 | String\n  end\nend\n", AdamasV2::DeclarationVisibility::Private},
      {"protected", "class C\n  protected def f() : Int32 | String\n  end\nend\n", AdamasV2::DeclarationVisibility::Protected},
    }.each do |route, source, expected_visibility|
      builder, root = union_type_guard_nominal_result_tree(source, "nominal-result-#{route}-owner", route)
      tree = builder.finish(root)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
      wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? }.not_nil!
      wrapper.visibility.should eq(expected_visibility)
      wrapper.children.should eq([method.ref])
      signature = tree.resolve(method.children.first)
      tree.resolve(signature.children.last).kind.to_s.should eq("UnionType")
    end
  end

  it "admits a source-owned Union in an explicit free-function result slot" do
    source = "def f() : Int32 | String\n  value\nend\n"
    builder = UnionTypeGuardTreeBuilder.new(source, "top-level-result-union-forgery")
    union_start = source.index("Int32 | String").not_nil!.to_i64
    string_start = source.index("String", union_start).not_nil!.to_i64
    union = builder.append(
      AdamasV2::SyntaxNodeKind::UnionType,
      builder.span(union_start, string_start + "String".bytesize.to_i64),
      [
        union_type_guard_path(builder, "Int32", union_start),
        union_type_guard_path(builder, "String", string_start),
      ]
    )
    root = union_type_guard_explicit_function_root(builder, union)
    tree = builder.finish(root)
    function = tree.resolve(tree.root)
    function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    signature = tree.resolve(function.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits a source-owned Union result beneath a receiver-qualified MethodDef" do
    source = "class C\n  def self.f() : Int32 | String\n  end\nend\n"
    builder, root = union_type_guard_nominal_result_tree(source, "receiver-method-result-union-donor", "receiver")
    tree = builder.finish(root)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "rejects a result Union separator newline before the pipe" do
    donor = "class C\n  def f() : Int32 | String\n  end\nend\n"
    source = donor.sub(" |", "\n|")
    source.bytesize.should eq(donor.bytesize)
    _revision, parsed = union_type_guard_parse(source, "nominal-result-union-newline-before-pipe-parser")
    parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.issue.should_not be_nil
    parsed.tree.should be_nil

    builder, root = union_type_guard_nominal_result_tree(source, "nominal-result-union-newline-before-pipe-forgery")
    union_type_guard_tree_error(
      builder,
      root,
      "common type Union separators must not cross a line terminator before the pipe"
    )
  end

  it "accepts complete trivia after a source-owned result Union pipe" do
    donor = "class C\n  def f() : Int32 | String\n  end\nend\n"
    source = donor.sub("| ", "|\n")
    source.bytesize.should eq(donor.bytesize)
    _revision, parsed = union_type_guard_parse(source, "nominal-result-union-newline-after-pipe-parser")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.should_not be_nil

    builder, root = union_type_guard_nominal_result_tree(source, "nominal-result-union-newline-after-pipe-forgery")
    tree = builder.finish(root)
    union = tree.nodes.find(&.kind.union_type?).not_nil!
    tree.resolve(union.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(union.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    union.span.start_byte.should eq(source.index("Int32").not_nil!.to_i64)
    union.span.end_byte.should eq(source.index("String").not_nil!.to_i64 + "String".bytesize.to_i64)
  end

  it "rejects a semicolon rather than treating it as Union separator trivia" do
    donor = "class C\n  def f() : Int32 | String\n  end\nend\n"
    source = donor.sub("| ", "|; ")
    _revision, parsed = union_type_guard_parse(source, "nominal-result-union-semicolon-parser")
    parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.issue.should_not be_nil
    parsed.tree.should be_nil

    builder, root = union_type_guard_nominal_result_tree(source, "nominal-result-union-semicolon-forgery")
    union_type_guard_tree_error(
      builder,
      root,
      "UnionType requires ordered non-Union arms and one exact single-pipe gap between each arm"
    )
  end

  it "keeps multiline Generic arm contents outside common Union separator gaps" do
    source = "def f() : Array(\nInt32\n) | String\n  value\nend\n"
    builder = UnionTypeGuardTreeBuilder.new(source, "generic-arm-internal-newlines")
    array_start = source.index("Array(").not_nil!.to_i64
    array_name = union_type_guard_path(builder, "Array", array_start)
    int32_start = source.index("Int32").not_nil!.to_i64
    int32 = union_type_guard_path(builder, "Int32", int32_start)
    generic_end = source.index(") | String").not_nil!.to_i64 + 1
    generic = builder.append(
      AdamasV2::SyntaxNodeKind::GenericType,
      builder.span(array_start, generic_end),
      [array_name, int32]
    )
    string_start = source.index("String").not_nil!.to_i64
    string = union_type_guard_path(builder, "String", string_start)
    union = builder.append(
      AdamasV2::SyntaxNodeKind::UnionType,
      builder.span(array_start, string_start + "String".bytesize.to_i64),
      [generic, string]
    )
    root = union_type_guard_explicit_function_root(builder, union)

    tree = builder.finish(root)
    published_union = tree.nodes.find(&.kind.union_type?).not_nil!
    tree.resolve(published_union.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "preserves parenthesized IsA Path unions with newlines around the separator" do
    source = "class C\n  def check(value)\n    value.is_a?(\n      Item\n      |\n      Other\n    )\n  end\nend\n"
    _revision, result = union_type_guard_parse(source, "parenthesized-is-a-union-newline-gaps")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicate = tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!
    union = tree.resolve(predicate.children[1])
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    tree.resolve(union.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(union.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits a Generic first arm in a nominal method Union with its recursive shape" do
    source = "class C\n  def f(values : Array(Array(Int32) | String))\n  end\nend\n"
    _revision, result = union_type_guard_parse(source, "generic-first-union-arm")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "values" }.not_nil!
    outer = tree.resolve(parameter.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    union = tree.resolve(outer.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    first = tree.resolve(union.children.first)
    first.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(first.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(first.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(union.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits a Generic later arm in a nominal method Union with its recursive shape" do
    source = "class C\n  def f(values : Array(String | Array(Int32)))\n  end\nend\n"
    _revision, result = union_type_guard_parse(source, "generic-later-union-arm")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "values" }.not_nil!
    generic = tree.resolve(parameter.children.first)
    union = tree.resolve(generic.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    tree.resolve(union.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    later = tree.resolve(union.children.last)
    later.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(later.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(later.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits composition nested below a Nilable Generic argument" do
    source = "class C\n  getter value : Array(Array(Int32 | String)?)\nend\n"
    _revision, result = union_type_guard_parse(source, "nilable-generic-composition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    declaration = tree.resolve(getter.children.first)
    outer = tree.resolve(declaration.children.last)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nullable = tree.resolve(outer.children.last)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    inner = tree.resolve(nullable.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(inner.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "preserves an existing Nilable Generic getter without composition" do
    source = "class C\n  getter value : Array(Int32)?\nend\n"
    revision, result = union_type_guard_parse(source, "legacy-nilable-generic-getter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    declaration = tree.resolve(getter.children.first)
    type = tree.resolve(declaration.children.last)
    type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.revision.id.should eq(revision.id)
  end

  it "preserves a Nilable Generic nested inside a getter Generic without composition" do
    source = "class C\n  getter value : Array(Array(Int32)?)\nend\n"
    _revision, result = union_type_guard_parse(source, "inner-nilable-generic-getter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    declaration = tree.resolve(getter.children.first)
    outer_generic = tree.resolve(declaration.children.last)
    outer_generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    inner_nilable = tree.resolve(outer_generic.children.last)
    inner_nilable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(inner_nilable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "preserves a flat getter Path Union beneath an outer Nilable Generic" do
    source = "class C\n  getter value : Array(Int32 | String)?\nend\n"
    _revision, result = union_type_guard_parse(source, "outer-nilable-generic-union")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    declaration = tree.resolve(getter.children.first)
    nullable = tree.resolve(declaration.children.last)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic = tree.resolve(nullable.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(generic.children.last).kind.to_s.should eq("UnionType")
  end

  it "preserves a single grouped nullable function parameter" do
    source = "def f(value : (Int32?)?) : String\n  value\nend"
    _revision, result = union_type_guard_parse(source, "grouped-nullable-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find { |node| node.kind.to_s == "Parameter" && node.name == "value" }.not_nil!
    outer = tree.resolve(parameter.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    group = tree.resolve(outer.children.first)
    group.kind.to_s.should eq("GroupedType")
    tree.resolve(group.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
  end

  it "admits nested singleton Groups separated by NilableType" do
    source = "def f(value : ((Int32)?)?) : String\n  value\nend"
    builder = UnionTypeGuardTreeBuilder.new(source, "nilable-separated-groups")
    type_start = source.index("((Int32)?)?").not_nil!.to_i64
    path = union_type_guard_path(builder, "Int32", type_start + 2)
    inner_group = builder.append(AdamasV2::SyntaxNodeKind::GroupedType, builder.span(type_start + 1, type_start + 8), [path])
    inner_nullable = builder.append(AdamasV2::SyntaxNodeKind::NilableType, builder.span(type_start + 1, type_start + 9), [inner_group])
    outer_group = builder.append(AdamasV2::SyntaxNodeKind::GroupedType, builder.span(type_start, type_start + 10), [inner_nullable])
    outer_nullable = builder.append(AdamasV2::SyntaxNodeKind::NilableType, builder.span(type_start, type_start + 11), [outer_group])
    root = union_type_guard_explicit_function_root(builder, outer_nullable, "value")

    tree = builder.finish(root)
    function = tree.resolve(tree.root)
    signature = tree.resolve(function.children.first)
    parameter = tree.resolve(signature.children.first)
    outer = tree.resolve(parameter.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    group = tree.resolve(outer.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    nullable = tree.resolve(group.children.first)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(nullable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
  end

  it "admits a source-valid Union in a FunctionSignature result slot" do
    source = "def f() : Int32 | String\n  value\nend"
    builder = UnionTypeGuardTreeBuilder.new(source, "function-result-union")
    first_start = source.index("Int32").not_nil!.to_i64
    second_start = source.index("String").not_nil!.to_i64
    first = union_type_guard_path(builder, "Int32", first_start)
    second = union_type_guard_path(builder, "String", second_start)
    union = builder.append(AdamasV2::SyntaxNodeKind::UnionType, builder.span(first_start, second_start + 6), [first, second])
    root = union_type_guard_explicit_function_root(builder, union)

    tree = builder.finish(root)
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "accepts a source-valid direct nominal Generic-union donor tree" do
    source = "class C\n  def f(values : Array(Int32 | String))\n  end\nend\n"
    builder, root = union_type_guard_nominal_method_tree(source, "nominal-union-valid-donor")
    tree = builder.finish(root)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_true
  end

  it "accepts a source-valid direct nominal no-Generic ivar Union donor tree" do
    source = "class C\n  def f(@value : Int32 | String)\n  end\nend\n"
    _revision, parsed = union_type_guard_parse(source, "ivar-union-donor-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    builder, root = union_type_guard_nominal_ivar_method_tree(source, "ivar-union-valid-donor")
    tree = builder.finish(root)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    tree.nodes.any? { |node| node.kind.to_s == "InstanceVariableParameter" }.should be_true
    tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_true
  end

  it "admits recursive Generic parameters on receiver-qualified nominal methods" do
    source = "class C\n  def self.f(values : Array(Int32 | String)) : Int32\n  end\nend\n"
    builder, root = union_type_guard_nominal_method_tree(source, "nominal-union-receiver-route", "receiver")
    tree = builder.finish(root)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    parameter = tree.resolve(signature.children.first)
    generic = tree.resolve(parameter.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits source-valid Generic-union parameters under a visibility wrapper" do
    source = "class C\n  private def f(values : Array(Int32 | String))\n  end\nend\n"
    builder, root = union_type_guard_nominal_method_tree(source, "nominal-union-visibility-route", "visibility")
    tree = builder.finish(root)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    tree.nodes.any? { |node| node.kind.generic_type? }.should be_true
    tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_true
    tree.nodes.any? { |node| node.kind.visibility_modifier? }.should be_true
  end

  it "preserves the receiver-owner restriction on ivar parameters after an explicit result" do
    source = "class C\n  def self.f(@value : Int32 | String) : Int32\n  end\nend\n"
    builder, root = union_type_guard_nominal_ivar_method_tree(source, "ivar-union-receiver-route", "receiver")
    union_type_guard_tree_error(
      builder,
      root,
      "receiver-bearing MethodDef parameters must use ordinary MethodParameter nodes"
    )
  end

  it "admits a source-owned no-Generic ivar Union beneath a visibility wrapper" do
    source = "class C\n  private def f(@value : Int32 | String)\n  end\nend\n"
    builder, root = union_type_guard_nominal_ivar_method_tree(source, "ivar-union-visibility-route", "visibility")
    tree = builder.finish(root)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    tree.nodes.any? { |node| node.kind.instance_variable_parameter? }.should be_true
    tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_true
    tree.nodes.any? { |node| node.kind.visibility_modifier? }.should be_true
  end

  it "admits an IVar Union restriction with its source-owned default slot" do
    source = "class C\n  def f(@value : Int32 | String = nil)\n  end\nend\n"
    builder, root = union_type_guard_nominal_ivar_method_tree(source, "ivar-union-default-preemption", "default")
    tree = builder.finish(root)
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end

  it "admits recursive types in a defaulted ordinary nominal parameter" do
    source = "class C\n  def f(values : Array(Int32 | String) = nil)\n  end\nend\n"
    builder, root = union_type_guard_nominal_method_tree(source, "nominal-union-default-route", "default")
    tree = builder.finish(root)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end

  it "admits a source-owned flat Path Union in a stored-field declaration" do
    source = "class C\n  @value : Int32 | String\nend\n"
    builder, root = union_type_guard_nominal_type_declaration_tree(
      source, "nominal-union-stored-field-route", "@value"
    )
    tree = builder.finish(root)
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    declaration = tree.resolve(body.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    declaration.children.size.should eq(2)
    tree.resolve(declaration.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    union = tree.resolve(declaration.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
  end

  it "admits a recursive Union in a Property TypeDeclaration owner" do
    accepted_source = "class C\n  property value : Int32\nend\n"
    _revision, accepted = union_type_guard_parse(accepted_source, "property-type-donor-control")
    accepted.status.should eq(AdamasV2::ParseStatus::Complete), accepted.issue.try(&.message)

    source = "class C\n  property value : Int32 | String\nend\n"
    builder, root = union_type_guard_nominal_type_declaration_tree(
      source, "nominal-union-property-route", "value", true
    )
    tree = builder.finish(root)
    property = tree.nodes.find { |node| node.kind.call? && node.name == "property" }.not_nil!
    declaration = tree.resolve(property.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    tree.resolve(declaration.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits recursive Generic types in ordinary function parameters" do
    source = "def f(values : Array(Int32 | String)) : Int32\n  values\nend\n"
    revision, result = union_type_guard_parse(source, "function-generic-union-parameter-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.revision.id.should eq(revision.id)
    function = tree.resolve(tree.root)
    function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    signature = tree.resolve(function.children.first)
    parameter = tree.resolve(signature.children.first)
    generic = tree.resolve(parameter.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    union = tree.resolve(generic.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])

    builder, root = union_type_guard_function_generic_parameter_tree(source, "function-generic-union-parameter-donor")
    forged_tree = builder.finish(root)
    forged_parameter = forged_tree.nodes.find { |node| node.kind.to_s == "Parameter" && node.name == "values" }.not_nil!
    forged_generic = forged_tree.resolve(forged_parameter.children.first)
    forged_tree.resolve(forged_generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits a nested Union in a nominal MethodSignature Generic result" do
    baseline = "class C\n  def f() : Array(Int32)\n  end\nend\n"
    _baseline_revision, baseline_result = union_type_guard_parse(baseline, "method-generic-result-donor-control")
    baseline_result.status.should eq(AdamasV2::ParseStatus::Complete), baseline_result.issue.try(&.message)

    source = "class C\n  def f() : Array(Int32 | String)\n  end\nend\n"
    builder, root = union_type_guard_nominal_generic_result_tree(source, "method-generic-result-union-donor")
    tree = builder.finish(root)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    generic = tree.resolve(signature.children.last)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits a nested Union in a stored-field Generic type" do
    baseline = "class C\n  @value : Array(Int32)\nend\n"
    _baseline_revision, baseline_result = union_type_guard_parse(baseline, "field-generic-donor-control")
    baseline_result.status.should eq(AdamasV2::ParseStatus::Complete), baseline_result.issue.try(&.message)

    source = "class C\n  @value : Array(Int32 | String)\nend\n"
    builder, root = union_type_guard_generic_annotation_tree(source, "field-generic-union-donor", "@value", "field")
    tree = builder.finish(root)
    declaration = tree.nodes.find(&.kind.type_declaration?).not_nil!
    generic = tree.resolve(declaration.children.last)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits a nested Union in a Property Generic type" do
    baseline = "class C\n  property value : Array(Int32)\nend\n"
    _baseline_revision, baseline_result = union_type_guard_parse(baseline, "property-generic-donor-control")
    baseline_result.status.should eq(AdamasV2::ParseStatus::Complete), baseline_result.issue.try(&.message)

    source = "class C\n  property value : Array(Int32 | String)\nend\n"
    builder, root = union_type_guard_generic_annotation_tree(source, "property-generic-union-donor", "value", "property")
    tree = builder.finish(root)
    property = tree.nodes.find { |node| node.kind.call? && node.name == "property" }.not_nil!
    declaration = tree.resolve(property.children.first)
    generic = tree.resolve(declaration.children.last)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "admits Generic composition beneath a GroupedType in a getter" do
    source = "class C\n  getter value : (Array(Int32 | String))\nend\n"
    builder, root = union_type_guard_getter_grouped_generic_tree(source, "getter-grouped-generic-union-donor")
    tree = builder.finish(root)
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    declaration = tree.resolve(getter.children.first)
    group = tree.resolve(declaration.children.last)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    generic = tree.resolve(group.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "rejects an ivar Union transplanted from a nominal owner to a bare MethodDef root" do
    source = "class C\n  def f(@value : Int32 | String)\n  end\nend\n"
    _revision, source_result = union_type_guard_parse(source, "ivar-nonnominal-transplant-donor")
    source_result.status.should eq(AdamasV2::ParseStatus::Complete), source_result.issue.try(&.message)

    builder, root = union_type_guard_nominal_ivar_method_tree(
      source,
      "ivar-nonnominal-method-root",
      nominal_owner: false
    )
    union_type_guard_tree_error(
      builder,
      root,
      "recursive type constructors must occupy a type child slot"
    )
  end

  it "rejects Self hidden directly under a Union or GroupedType" do
    union_source = "self | Int32"
    union_builder, union = union_type_guard_self_union_root(union_source, "self-union-arm")
    union_type_guard_tree_error(
      union_builder,
      union,
      "UnionType requires ordered non-Union arms and one exact single-pipe gap between each arm"
    )

    group_source = "(self)"
    group_builder, group = union_type_guard_grouped_self_root(group_source, "self-group-child")
    union_type_guard_tree_error(
      group_builder,
      group,
      "GroupedType requires one type child and exact source-owned parentheses"
    )
  end

  it "keeps getter Generic-union source geometry when a forged tree erases the Generic wrapper" do
    source = "class C\n  getter value : Array(Int32 | String)\nend\n"
    _revision, parsed = union_type_guard_parse(source, "getter-generic-union-layout-donor")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    builder, root = union_type_guard_generic_annotation_tree(source, "getter-erased-generic-wrapper", "value", "flattened_getter")
    union_type_guard_tree_error(
      builder,
      root,
      "TypeDeclaration requires a variable target, recursive type slot, and exact optional initializer layout"
    )
  end

  it "keeps NilableCast restricted to a Path or NilableType target while preserving its Path form" do
    path_source = "class CastProbe\n  def f(value : Int32)\n    value.as?(Int32)\n  end\nend\n"
    _revision, path_result = union_type_guard_parse(path_source, "cast-path-target-control")
    path_result.status.should eq(AdamasV2::ParseStatus::Complete), path_result.issue.try(&.message)
    path_tree = path_result.tree.not_nil!
    cast = path_tree.nodes.find { |node| node.kind.to_s == "NilableCast" }.not_nil!
    path_tree.resolve(cast.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    source = "value.as?(Int32 | String)"
    builder = UnionTypeGuardTreeBuilder.new(source, "cast-union-target-mutation")
    receiver = builder.append(
      AdamasV2::SyntaxNodeKind::Var,
      builder.span(0_i64, "value".bytesize.to_i64),
      name: "value"
    )
    first_start = source.index("Int32").not_nil!.to_i64
    second_start = source.index("String").not_nil!.to_i64
    first = union_type_guard_path(builder, "Int32", first_start)
    second = union_type_guard_path(builder, "String", second_start)
    union = builder.append(
      AdamasV2::SyntaxNodeKind::UnionType,
      builder.span(first_start, second_start + "String".bytesize.to_i64),
      [first, second]
    )
    cast = builder.append(
      AdamasV2::SyntaxNodeKind::NilableCast,
      builder.span(0_i64, source.bytesize.to_i64),
      [receiver, union]
    )
    union_type_guard_tree_error(
      builder,
      cast,
      "NilableCast requires one expression receiver, one Path/NilableType target, exact source delimiters, and no metadata"
    )
  end

  it "does not publish UnionType for legacy expression pipe spellings" do
    {"left | right", "left ||| right"}.each_with_index do |body, index|
      source = "class C\n  def f\n    #{body}\n  end\nend\n"
      _revision, result = union_type_guard_parse(source, "legacy-expression-pipe-#{index}")
      if tree = result.tree
        tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_false
      else
        result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      end
    end
  end

  it "does not publish a UnionType for triple pipe in a type position" do
    source = "def f(value : Int32 ||| String) : Int32\n  1\nend\n"
    _revision, result = union_type_guard_parse(source, "triple-pipe-type-position")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
  end

  it "rejects a Path arm forged inside a line comment" do
    source = "Int32 | # String"
    builder = UnionTypeGuardTreeBuilder.new(source, "comment-arm")
    left = union_type_guard_path(builder, "Int32", 0_i64)
    right_start = source.index("String").not_nil!.to_i64
    right = union_type_guard_path(builder, "String", right_start)
    union = builder.append(AdamasV2::SyntaxNodeKind::UnionType, builder.span(0_i64, source.bytesize.to_i64), [left, right])

    union_type_guard_tree_error(
      builder,
      union,
      "UnionType requires ordered non-Union arms and one exact single-pipe gap between each arm"
    )
  end

  it "accepts a source-valid single-pipe separator before the comment-arm mutation" do
    source = "def f(value : Int32 | String) : Int32\n  1\nend\n"
    _revision, result = union_type_guard_parse(source, "valid-union-separator-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end

  it "rejects a nested Union arm instead of reassociating the flat source chain" do
    source = "Int32 | String | Bool"
    builder = UnionTypeGuardTreeBuilder.new(source, "nested-union-arm")
    first_start = source.index("Int32").not_nil!.to_i64
    second_start = source.index("String").not_nil!.to_i64
    third_start = source.index("Bool").not_nil!.to_i64
    first = union_type_guard_path(builder, "Int32", first_start)
    second = union_type_guard_path(builder, "String", second_start)
    third = union_type_guard_path(builder, "Bool", third_start)
    nested = builder.append(AdamasV2::SyntaxNodeKind::UnionType, builder.span(first_start, second_start + 6), [first, second])
    outer = builder.append(AdamasV2::SyntaxNodeKind::UnionType, builder.span(first_start, third_start + 4), [nested, third])

    union_type_guard_tree_error(builder, outer, "UnionType requires ordered non-Union arms")
  end

  it "rejects a Nilable wrapper over a bare Union node" do
    source = "Int32 | String?"
    builder = UnionTypeGuardTreeBuilder.new(source, "nilable-bare-union")
    first_start = source.index("Int32").not_nil!.to_i64
    second_start = source.index("String").not_nil!.to_i64
    first = union_type_guard_path(builder, "Int32", first_start)
    second = union_type_guard_path(builder, "String", second_start)
    union_end = second_start + "String".bytesize.to_i64
    union = builder.append(AdamasV2::SyntaxNodeKind::UnionType, builder.span(first_start, union_end), [first, second])
    nullable = builder.append(AdamasV2::SyntaxNodeKind::NilableType, builder.span(first_start, source.bytesize.to_i64), [union])

    union_type_guard_tree_error(builder, nullable, "NilableType requires one type child")
  end

  it "rejects a double-pipe source gap in a forged UnionType" do
    source = "Int32 || String"
    builder = UnionTypeGuardTreeBuilder.new(source, "double-pipe-gap")
    first = union_type_guard_path(builder, "Int32", 0_i64)
    second_start = source.index("String").not_nil!.to_i64
    second = union_type_guard_path(builder, "String", second_start)
    union = builder.append(AdamasV2::SyntaxNodeKind::UnionType, builder.span(0_i64, source.bytesize.to_i64), [first, second])

    union_type_guard_tree_error(builder, union, "UnionType requires ordered non-Union arms")
  end

  it "rejects a GroupedType whose source-owned closing delimiter is missing" do
    source = "(Int32"
    builder = UnionTypeGuardTreeBuilder.new(source, "missing-group-close")
    path = union_type_guard_path(builder, "Int32", 1_i64)
    group = builder.append(AdamasV2::SyntaxNodeKind::GroupedType, builder.span(0_i64, source.bytesize.to_i64), [path])

    union_type_guard_tree_error(builder, group, "GroupedType requires one type child and exact source-owned parentheses")
  end

  it "charges nested measured groups to the existing parser nesting budget" do
    source = "def f(value : (((Int32 | String)))) : Int32\n  1\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("union-type-guard", "mem://union-type-guard/nesting-budget", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new(max_nesting: 1)).parse
    result.status.should eq(AdamasV2::ParseStatus::BudgetExceeded), result.issue.try(&.message)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    issue.message.should eq("grouped type nesting budget exceeded")
  end

  it "rejects a FunctionDef whose composed parameter was transplanted under MethodBody" do
    source = "def f(value : Int32 | String) : Int32\n  1\nend"
    _revision, result = union_type_guard_parse(source, "function-transplant-method-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.resolve(tree.root)
    error = expect_raises(ArgumentError) do
      union_type_guard_wrap_root(tree, AdamasV2::SyntaxNodeKind::MethodBody, [definition.ref], definition.span)
    end
    error.message.not_nil!.should contain("FunctionDef must be a source-authenticated root callable")
  end

  it "rejects a FunctionDef under a nested Expressions owner" do
    source = "def f(value : Int32 | String) : Int32\n  1\nend"
    _revision, result = union_type_guard_parse(source, "function-transplant-nested-expressions")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    error = expect_raises(ArgumentError) do
      union_type_guard_nested_expressions(result.tree.not_nil!)
    end
    error.message.not_nil!.should contain("Expressions nodes require multiple source-separated children and no payload")
  end

  it "fails closed on a reachable FunctionDef call with a Union parameter" do
    source = "def choose(value : Int32 | String) : Int32\n  1\nend\nchoose(1)\n"
    union_type_guard_native_rejection(source, "native-union-parameter", "Int32 | String")
  end

  it "fails closed on a reachable FunctionDef call with a Grouped Union parameter" do
    source = "def choose(value : (Int32 | String)) : Int32\n  1\nend\nchoose(1)\n"
    union_type_guard_native_rejection(source, "native-grouped-union-parameter", "(Int32 | String)")
  end
end
