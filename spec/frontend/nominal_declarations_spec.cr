require "../spec_helper"

private def nominal_parser_result(source : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new)
  unit = AdamasV2::SourceUnitKey.new("nominal-parser-spec", "mem://nominal-parser", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision, budget).parse
end

private def nominal_source_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def expect_abstract_class_complete(source : String, expected_visibility : AdamasV2::DeclarationVisibility? = nil)
  result = nominal_parser_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), source
  result.issue.should be_nil

  tree = result.tree.not_nil!
  abstract_class = tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
  abstract_class.name.should be_nil
  abstract_class.span.start_byte.should eq(source.index("abstract").not_nil!.to_i64)
  if expected_visibility
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(expected_visibility)
    tree.resolve(wrapper.children.first).ref.should eq(abstract_class.ref)
    wrapper.span.start_byte.should eq(source.index(expected_visibility.private? ? "private" : "protected").not_nil!.to_i64)
    wrapper.span.end_byte.should eq(abstract_class.span.end_byte)
  else
    tree.nodes.none?(&.kind.visibility_modifier?).should be_true
  end
end

private def nominal_path_names(tree : AdamasV2::SyntaxTree, path_ref : AdamasV2::NodeRef) : Array(String)
  path = tree.resolve(path_ref)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }
end

private def expect_nominal_failure(source : String, status : AdamasV2::ParseStatus, code : AdamasV2::ParseIssueCode, start_byte : Int64, end_byte : Int64)
  result = nominal_parser_result(source)
  result.status.should eq(status), source
  result.tree.should be_nil, source
  issue = result.issue.not_nil!
  issue.code.should eq(code), source
  range = issue.range.as(AdamasV2::SourceSpan)
  range.start_byte.should eq(start_byte), source
  range.end_byte.should eq(end_byte), source
end

private def forged_abstract_class_name_in_comment_tree : AdamasV2::SyntaxTree
  source = "abstract # Wrong\nclass Real\nend"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-abstract-class-name", "mem://forged-abstract-class-name", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  body_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  class_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  wrong_start = source.index("Wrong").not_nil!.to_i64
  wrong_span = AdamasV2::SourceSpan.new(revision, wrong_start, wrong_start + "Wrong".bytesize)
  ending_start = source.index("end").not_nil!.to_i64

  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    wrong_span,
    "Wrong",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    wrong_span,
    nil,
    nil,
    [segment_ref]
  )
  body = AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::NominalBody,
    AdamasV2::SourceSpan.new(revision, ending_start, ending_start),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  owner = AdamasV2::SyntaxNode.new(
    class_ref,
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    nil,
    nil,
    [path_ref, body_ref],
    is_abstract: true,
    end_span: AdamasV2::SourceSpan.new(revision, ending_start, ending_start + "end".bytesize.to_i64)
  )
  AdamasV2::SyntaxTree.new(revision, arena, class_ref, [segment, path, body, owner])
end

private def forged_abstract_class_end_in_comment_tree : AdamasV2::SyntaxTree
  source = "abstract class Real\n# end\nend"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-abstract-class-end", "mem://forged-abstract-class-end", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  body_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  class_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  name_start = source.index("Real").not_nil!.to_i64
  name_span = AdamasV2::SourceSpan.new(revision, name_start, name_start + "Real".bytesize)
  fake_end_start = source.index("end").not_nil!.to_i64
  fake_end_span = AdamasV2::SourceSpan.new(revision, fake_end_start, fake_end_start + "end".bytesize)

  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    name_span,
    "Real",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    name_span,
    nil,
    nil,
    [segment_ref]
  )
  body = AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::NominalBody,
    AdamasV2::SourceSpan.new(revision, fake_end_start, fake_end_start),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  owner = AdamasV2::SyntaxNode.new(
    class_ref,
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(revision, 0_i64, fake_end_span.end_byte),
    nil,
    nil,
    [path_ref, body_ref],
    is_abstract: true,
    end_span: fake_end_span
  )
  AdamasV2::SyntaxTree.new(revision, arena, class_ref, [segment, path, body, owner])
end

private def forged_abstract_keyword_tree(
  source : String,
  owner_start : Int64,
  name_start : Int64,
  end_start : Int64,
  wrapper_visibility : AdamasV2::DeclarationVisibility? = nil,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-abstract-keyword", "mem://forged-abstract-keyword", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  body_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  class_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  name_span = AdamasV2::SourceSpan.new(revision, name_start, name_start + "Real".bytesize)
  end_span = AdamasV2::SourceSpan.new(revision, end_start, end_start + "end".bytesize)

  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    name_span,
    "Real",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    name_span,
    nil,
    nil,
    [segment_ref]
  )
  body = AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::NominalBody,
    AdamasV2::SourceSpan.new(revision, end_start, end_start),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  owner = AdamasV2::SyntaxNode.new(
    class_ref,
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(revision, owner_start, end_span.end_byte),
    nil,
    nil,
    [path_ref, body_ref],
    is_abstract: true,
    end_span: end_span
  )
  nodes = [segment, path, body, owner]
  root_ref = class_ref

  if visibility = wrapper_visibility
    wrapper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref,
      AdamasV2::SyntaxNodeKind::VisibilityModifier,
      AdamasV2::SourceSpan.new(revision, 0_i64, end_span.end_byte),
      nil,
      nil,
      [class_ref],
      visibility: visibility
    )
    nodes << wrapper
    root_ref = wrapper_ref
  end

  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def forged_assignment_tree(source : String, target_kind : AdamasV2::SyntaxNodeKind, target_name : String, root_kind : AdamasV2::SyntaxNodeKind) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-class-variable-#{root_kind}-#{target_kind}", "mem://forged-class-variable", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  number_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  assign_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  target_span = AdamasV2::SourceSpan.new(revision, 0_i64, target_name.bytesize.to_i64)
  number_span = AdamasV2::SourceSpan.new(revision, (source.bytesize - 1).to_i64, source.bytesize.to_i64)
  target = AdamasV2::SyntaxNode.new(
    target_ref,
    target_kind,
    target_span,
    target_name,
    nil,
    [] of AdamasV2::NodeRef
  )
  number = AdamasV2::SyntaxNode.new(
    number_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    number_span,
    nil,
    "1",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  assignment = AdamasV2::SyntaxNode.new(
    assign_ref,
    AdamasV2::SyntaxNodeKind::Assign,
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    nil,
    nil,
    [target_ref, number_ref]
  )
  nodes = [target, number, assignment]
  root = assignment.ref
  unless root_kind.assign?
    wrapper_ref = AdamasV2::NodeRef.new(arena, 3_i64)
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref,
      root_kind,
      assignment.span,
      nil,
      nil,
      [assignment.ref]
    )
    nodes << wrapper
    root = wrapper_ref
  end
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def forged_empty_class_variable_op_assignment_tree : AdamasV2::SyntaxTree
  source = "class A\n  @@x += \nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-empty-class-variable-opassign", "mem://forged-empty-class-variable-opassign", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  nop_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  op_assign_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  segment_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 4_i64)
  body_ref = AdamasV2::NodeRef.new(arena, 5_i64)
  owner_ref = AdamasV2::NodeRef.new(arena, 6_i64)

  target = AdamasV2::SyntaxNode.new(
    target_ref,
    AdamasV2::SyntaxNodeKind::ClassVariable,
    AdamasV2::SourceSpan.new(revision, 10_i64, 13_i64),
    "@@x",
    nil,
    [] of AdamasV2::NodeRef
  )
  empty_value = AdamasV2::SyntaxNode.new(
    nop_ref,
    AdamasV2::SyntaxNodeKind::Nop,
    AdamasV2::SourceSpan.new(revision, 17_i64, 17_i64),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  op_assignment = AdamasV2::SyntaxNode.new(
    op_assign_ref,
    AdamasV2::SyntaxNodeKind::OpAssign,
    AdamasV2::SourceSpan.new(revision, 10_i64, 17_i64),
    "+",
    nil,
    [target_ref, nop_ref],
    name_span: AdamasV2::SourceSpan.new(revision, 14_i64, 16_i64)
  )
  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    AdamasV2::SourceSpan.new(revision, 6_i64, 7_i64),
    "A",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    segment.span,
    nil,
    nil,
    [segment_ref]
  )
  body = AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::NominalBody,
    op_assignment.span,
    nil,
    nil,
    [op_assign_ref]
  )
  owner = AdamasV2::SyntaxNode.new(
    owner_ref,
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(revision, 0_i64, 21_i64),
    nil,
    nil,
    [path_ref, body_ref],
    end_span: AdamasV2::SourceSpan.new(revision, 18_i64, 21_i64)
  )
  AdamasV2::SyntaxTree.new(revision, arena, owner_ref, [target, empty_value, op_assignment, segment, path, body, owner])
end

private class ForgedMethodOpAssignmentBuilder
  getter revision : AdamasV2::SourceRevision

  @revision : AdamasV2::SourceRevision
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-method-opassign-#{label}", "mem://forged-method-opassign", "root"),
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
    end_span : AdamasV2::SourceSpan? = nil,
    visibility : AdamasV2::DeclarationVisibility? = nil,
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
      visibility: visibility,
      end_span: end_span,
      integer_literal: integer_literal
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

private def forged_method_class_variable_op_assignment_tree(role : Symbol) : AdamasV2::SyntaxTree
  statement = case role
              when :call_argument         then "invoke(@@x += 1)"
              when :call_receiver         then "@@x += 1.invoke"
              when :binary_operand        then "@@x += 1 + 2"
              when :return_value          then "return @@x += 1"
              when :control_body          then "if true\n      @@x += 1\n    end"
              when :extra_expressions     then "@@x += 1\n    2\n    3"
              when :nested_assign         then "outer = inner = @@x += 1"
              when :assign_target         then "@@x += 1 = 2"
              when :missing_edge          then "@@x += "
              when :reordered_edges       then "1 += @@x"
              when :wrong_operator_anchor then "@@x += 1"
              else                             raise "unknown forged role #{role}"
              end
  source = "class A\n  def f\n    #{statement}\n  end\nend\n"
  builder = ForgedMethodOpAssignmentBuilder.new(source, role.to_s)
  target_span = builder.span("@@x")
  target = builder.append(AdamasV2::SyntaxNodeKind::ClassVariable, target_span, name: "@@x")
  value_span = role == :missing_edge ? target_span : builder.span("1")
  value = if role == :missing_edge
            nil
          else
            builder.append(
              AdamasV2::SyntaxNodeKind::NumberLiteral,
              value_span,
              value: "1",
              integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
            )
          end
  compound = case role
             when :missing_edge
               builder.append(
                 AdamasV2::SyntaxNodeKind::OpAssign,
                 AdamasV2::SourceSpan.new(builder.revision, target_span.start_byte, builder.span("+=").end_byte),
                 [target],
                 name: "+",
                 name_span: builder.span("+=")
               )
             when :reordered_edges
               builder.append(
                 AdamasV2::SyntaxNodeKind::OpAssign,
                 AdamasV2::SourceSpan.new(builder.revision, value_span.start_byte, target_span.end_byte),
                 [value.not_nil!, target],
                 name: "+",
                 name_span: builder.span("+=")
               )
             else
               operator_span = role == :wrong_operator_anchor ? target_span : builder.span("+=")
               builder.append(
                 AdamasV2::SyntaxNodeKind::OpAssign,
                 AdamasV2::SourceSpan.new(builder.revision, target_span.start_byte, value_span.end_byte),
                 [target, value.not_nil!],
                 name: "+",
                 name_span: operator_span
               )
             end

  statement_root = case role
                   when :call_argument
                     name_span = builder.span("invoke")
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Call,
                       builder.span("invoke(@@x += 1)"),
                       [compound],
                       name: "invoke",
                       call_form: AdamasV2::CallForm::ParenthesizedDirect,
                       name_span: name_span
                     )
                   when :call_receiver
                     name_span = builder.span("invoke")
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Call,
                       AdamasV2::SourceSpan.new(builder.revision, builder.node(compound).span.start_byte, name_span.end_byte),
                       [compound],
                       name: "invoke",
                       call_form: AdamasV2::CallForm::Receiver,
                       name_span: name_span
                     )
                   when :binary_operand
                     right_span = builder.span("2")
                     right = builder.append(
                       AdamasV2::SyntaxNodeKind::NumberLiteral,
                       right_span,
                       value: "2",
                       integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
                     )
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Call,
                       AdamasV2::SourceSpan.new(builder.revision, builder.node(compound).span.start_byte, right_span.end_byte),
                       [compound, right],
                       name: "+",
                       call_form: AdamasV2::CallForm::Operator,
                       name_span: builder.span("+", 1)
                     )
                   when :return_value
                     return_span = builder.span("return @@x += 1")
                     builder.append(AdamasV2::SyntaxNodeKind::Return, return_span, [compound])
                   when :control_body
                     condition_span = builder.span("true")
                     condition = builder.append(
                       AdamasV2::SyntaxNodeKind::BoolLiteral,
                       condition_span,
                       value: "true"
                     )
                     ending = builder.span("end")
                     absent_else = builder.append(AdamasV2::SyntaxNodeKind::Nop, builder.point(ending.start_byte))
                     builder.append(
                       AdamasV2::SyntaxNodeKind::If,
                       AdamasV2::SourceSpan.new(builder.revision, builder.span("if").start_byte, ending.end_byte),
                       [condition, compound, absent_else],
                       end_span: ending
                     )
                   when :extra_expressions
                     second_span = builder.span("2")
                     second = builder.append(
                       AdamasV2::SyntaxNodeKind::NumberLiteral,
                       second_span,
                       value: "2",
                       integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
                     )
                     inner_span = AdamasV2::SourceSpan.new(builder.revision, builder.node(compound).span.start_byte, second_span.end_byte)
                     inner = builder.append(AdamasV2::SyntaxNodeKind::Expressions, inner_span, [compound, second])
                     third_span = builder.span("3")
                     third = builder.append(
                       AdamasV2::SyntaxNodeKind::NumberLiteral,
                       third_span,
                       value: "3",
                       integer_literal: AdamasV2::IntegerLiteralPayload.new("3", 3_i64, AdamasV2::IntegerLiteralKind::Decimal)
                     )
                     outer_span = AdamasV2::SourceSpan.new(builder.revision, inner_span.start_byte, third_span.end_byte)
                     builder.append(AdamasV2::SyntaxNodeKind::Expressions, outer_span, [inner, third])
                   when :nested_assign
                     inner_target_span = builder.span("inner")
                     inner_target = builder.append(AdamasV2::SyntaxNodeKind::Var, inner_target_span, name: "inner")
                     inner_assignment = builder.append(
                       AdamasV2::SyntaxNodeKind::Assign,
                       AdamasV2::SourceSpan.new(builder.revision, inner_target_span.start_byte, builder.node(compound).span.end_byte),
                       [inner_target, compound]
                     )
                     outer_target_span = builder.span("outer")
                     outer_target = builder.append(AdamasV2::SyntaxNodeKind::Var, outer_target_span, name: "outer")
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Assign,
                       AdamasV2::SourceSpan.new(builder.revision, outer_target_span.start_byte, builder.node(inner_assignment).span.end_byte),
                       [outer_target, inner_assignment]
                     )
                   when :assign_target
                     right_span = builder.span("2")
                     right = builder.append(
                       AdamasV2::SyntaxNodeKind::NumberLiteral,
                       right_span,
                       value: "2",
                       integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
                     )
                     builder.append(
                       AdamasV2::SyntaxNodeKind::Assign,
                       AdamasV2::SourceSpan.new(builder.revision, builder.node(compound).span.start_byte, right_span.end_byte),
                       [compound, right]
                     )
                   when :missing_edge, :reordered_edges, :wrong_operator_anchor
                     compound
                   else
                     raise "unhandled forged role #{role}"
                   end

  root_statement = statement_root
  root_span = builder.node(root_statement).span
  method_name = builder.span("f", 1)
  signature = builder.append(AdamasV2::SyntaxNodeKind::MethodSignature, builder.point(method_name.end_byte))
  method_body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, root_span, [root_statement])
  method_end = builder.span("end", role == :control_body ? 1 : 0)
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("def f").start_byte, method_end.end_byte),
    [signature, method_body],
    name: "f",
    name_span: method_name,
    end_span: method_end
  )
  class_name = builder.span("A")
  segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, class_name, name: "A")
  path = builder.append(AdamasV2::SyntaxNodeKind::Path, class_name, [segment])
  nominal_body = builder.append(AdamasV2::SyntaxNodeKind::NominalBody, builder.node(method).span, [method])
  class_end = builder.span("end", role == :control_body ? 2 : 1)
  owner = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(builder.revision, 0_i64, class_end.end_byte),
    [path, nominal_body],
    end_span: class_end
  )
  builder.finish(owner)
end

private def forged_unowned_class_variable_op_assignment_tree(root_kind : AdamasV2::SyntaxNodeKind) : AdamasV2::SyntaxTree
  source = "@@x += 1"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-unowned-class-variable-opassign-#{root_kind}", "mem://forged-unowned-class-variable-opassign", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  number_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  op_assign_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  target = AdamasV2::SyntaxNode.new(
    target_ref,
    AdamasV2::SyntaxNodeKind::ClassVariable,
    AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64),
    "@@x",
    nil,
    [] of AdamasV2::NodeRef
  )
  number = AdamasV2::SyntaxNode.new(
    number_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    AdamasV2::SourceSpan.new(revision, 7_i64, 8_i64),
    nil,
    "1",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  op_assignment = AdamasV2::SyntaxNode.new(
    op_assign_ref,
    AdamasV2::SyntaxNodeKind::OpAssign,
    AdamasV2::SourceSpan.new(revision, 0_i64, 8_i64),
    "+",
    nil,
    [target_ref, number_ref],
    name_span: AdamasV2::SourceSpan.new(revision, 4_i64, 6_i64)
  )
  nodes = [target, number, op_assignment]
  root_ref = op_assign_ref
  unless root_kind.op_assign?
    wrapper_ref = AdamasV2::NodeRef.new(arena, 3_i64)
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref,
      root_kind,
      op_assignment.span,
      nil,
      nil,
      [op_assign_ref]
    )
    nodes << wrapper
    root_ref = wrapper_ref
  end
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def nominal_parameter_tree_with_metadata(field : Symbol) : AdamasV2::SyntaxTree
  source = "x : Int32"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-parameter-#{field}", "mem://forged-parameter", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  type_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  parameter_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  type_span = AdamasV2::SourceSpan.new(revision, 4_i64, 9_i64)
  parameter_span = AdamasV2::SourceSpan.new(revision, 0_i64, 9_i64)
  parameter = AdamasV2::SyntaxNode.new(
    parameter_ref,
    AdamasV2::SyntaxNodeKind::Parameter,
    parameter_span,
    "x",
    nil,
    [type_ref],
    name_span: AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
    path_is_absolute: field == :path_is_absolute,
    is_struct: field == :is_struct,
    is_abstract: field == :is_abstract,
    visibility: field == :visibility ? AdamasV2::DeclarationVisibility::Private : nil,
    end_span: field == :end_span ? parameter_span : nil
  )
  type = AdamasV2::SyntaxNode.new(
    type_ref,
    AdamasV2::SyntaxNodeKind::TypeName,
    type_span,
    nil,
    "Int32",
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, parameter_ref, [type, parameter])
end

private class ForgedSelfParameterBuilder
  getter revision : AdamasV2::SourceRevision

  @source : String
  @revision : AdamasV2::SourceRevision
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-self-parameter-#{label}", "mem://forged-self-parameter", "root"),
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

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    value : String? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    visibility : AdamasV2::DeclarationVisibility? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      node_span,
      name,
      value,
      children,
      name_span: name_span,
      visibility: visibility,
      end_span: end_span
    )
    ref
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def forged_self_parameter_tree(owner_role : Symbol) : AdamasV2::SyntaxTree
  visibility = owner_role == :visibility
  clipped_comment = owner_role == :clipped_comment
  restriction = clipped_comment ? "#self" : "self"
  source = "class A\n  #{visibility ? "private " : ""}def f(other :#{restriction})\n    other\n  end\nend\n"
  builder = ForgedSelfParameterBuilder.new(source, owner_role.to_s)

  restriction = builder.append(
    AdamasV2::SyntaxNodeKind::SelfType,
    builder.span("self"),
    value: "self"
  )
  parameter_name = builder.span("other")
  parameter = builder.append(
    AdamasV2::SyntaxNodeKind::MethodParameter,
    AdamasV2::SourceSpan.new(builder.revision, parameter_name.start_byte, builder.span("self").end_byte),
    [restriction],
    name: "other",
    name_span: parameter_name
  )

  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("(").start_byte, builder.span(")").end_byte),
    [parameter]
  )

  body_name = builder.span("other", 1)
  body_expression = builder.append(AdamasV2::SyntaxNodeKind::Var, body_name, name: "other")
  method_body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, body_name, [body_expression])
  method_end = builder.span("end")
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("def").start_byte, method_end.end_byte),
    [signature, method_body],
    name: "f",
    name_span: builder.span("f", 1),
    end_span: method_end
  )

  nominal_member = method
  if visibility
    nominal_member = builder.append(
      AdamasV2::SyntaxNodeKind::VisibilityModifier,
      AdamasV2::SourceSpan.new(builder.revision, builder.span("private").start_byte, method_end.end_byte),
      [method],
      visibility: AdamasV2::DeclarationVisibility::Private
    )
  end
  nominal_body = builder.append(
    AdamasV2::SyntaxNodeKind::NominalBody,
    AdamasV2::SourceSpan.new(builder.revision, (visibility ? builder.span("private").start_byte : builder.span("def").start_byte), method_end.end_byte),
    [nominal_member]
  )
  class_name = builder.span("A")
  class_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, class_name, name: "A")
  class_path = builder.append(AdamasV2::SyntaxNodeKind::Path, class_name, [class_segment])
  class_end = builder.span("end", 1)
  owner = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(builder.revision, 0_i64, class_end.end_byte),
    [class_path, nominal_body],
    end_span: class_end
  )
  builder.finish(owner)
end

describe AdamasV2::Parser do
  it "admits source-owned Self parameters through direct and visibility method members" do
    direct = forged_self_parameter_tree(:direct)
    direct.resolve(direct.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    direct.nodes.any?(&.kind.self_type?).should be_true

    visibility = forged_self_parameter_tree(:visibility)
    visibility.resolve(visibility.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    visibility.nodes.any?(&.kind.visibility_modifier?).should be_true
    visibility.nodes.any?(&.kind.self_type?).should be_true

    error = expect_raises(ArgumentError) do
      forged_self_parameter_tree(:clipped_comment)
    end
    error.message.not_nil!.should contain(
      "method parameters require an exact name, restriction, optional source-owned default, and source layout"
    )
  end

  it "admits ClassVariable reads and direct nominal-body initializers for module, class, and struct" do
    source = "module A\n  @@lock = Sync::Mutex.new\n  def value\n    @@lock\n  end\nend\n"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    module_node = tree.resolve(tree.root)
    module_node.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(module_node.children.last)
    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@lock")
    nominal_source_text(target.span, result.revision).should eq("@@lock")
    target.children.should be_empty
    target.integer_literal.should be_nil

    method = tree.resolve(body.children.last)
    method_body = tree.resolve(method.children.last)
    read = tree.resolve(method_body.children.first)
    read.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    read.name.should eq("@@lock")

    ["class", "struct"].each do |owner|
      owned = nominal_parser_result("#{owner} A\n  @@value = 1\nend\n")
      owned.status.should eq(AdamasV2::ParseStatus::Complete)
      owner_node = owned.tree.not_nil!.resolve(owned.tree.not_nil!.root)
      owner_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      body_node = owned.tree.not_nil!.resolve(owner_node.children.last)
      owned.tree.not_nil!.resolve(body_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    end

    standalone = nominal_parser_result("@@standalone\n")
    standalone.status.should eq(AdamasV2::ParseStatus::Complete)
    standalone_node = standalone.tree.not_nil!.resolve(standalone.tree.not_nil!.root)
    standalone_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    nominal_source_text(standalone_node.span, standalone.revision).should eq("@@standalone")
  end

  it "continues class-variable initializer expressions across newline trivia after equals" do
    sources = [
      "class A\n  @@x =\n    1\nend\n",
      "class A\n  @@x =\n\n    1\nend\n",
      "class A\n  @@x =\n  # between\n    1\nend\n",
    ]

    sources.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), source
      tree = result.tree.not_nil!
      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      body = tree.resolve(owner.children.last)
      assignment = tree.resolve(body.children.first)
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
      target.name.should eq("@@x")
      nominal_source_text(target.span, result.revision).should eq("@@x")
      value = tree.resolve(assignment.children.last)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      nominal_source_text(value.span, result.revision).should eq("1")
    end

    # A body terminator after continuation trivia is still a missing RHS.
    missing = nominal_parser_result("class A\n  @@value =\nend\n")
    missing.status.should eq(AdamasV2::ParseStatus::Rejected)
    missing.tree.should be_nil
    missing_issue = missing.issue.not_nil!
    missing_issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    missing_range = missing_issue.range.as(AdamasV2::SourceSpan)
    missing_range.start_byte.should eq(18_i64)
    missing_range.end_byte.should eq(19_i64)

    exhausted = nominal_parser_result("class A\n  @@value =\n")
    exhausted.status.should eq(AdamasV2::ParseStatus::Rejected)
    exhausted.tree.should be_nil
    exhausted_issue = exhausted.issue.not_nil!
    exhausted_issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    exhausted_range = exhausted_issue.range.as(AdamasV2::SourceSpan)
    exhausted_range.start_byte.should eq(20_i64)
    exhausted_range.end_byte.should eq(20_i64)
  end

  it "admits plain class-variable assignment in a method expression body" do
    source = "class A\n  def value\n    @@lock = 1\n  end\nend\n"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    nominal_source_text(assignment.span, result.revision).should eq("@@lock = 1")
    assignment.children.size.should eq(2)

    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@lock")
    nominal_source_text(target.span, result.revision).should eq("@@lock")

    value = tree.resolve(assignment.children[1])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_source_text(value.span, result.revision).should eq("1")
  end

  it "rejects malformed class variables and unsupported typed declarations" do
    {
      "class A\n  @@\nend\n"             => AdamasV2::ParseStatus::Rejected,
      "class A\n  @@9bad = 1\nend\n"     => AdamasV2::ParseStatus::Rejected,
      "class A\n  @@value =\nend\n"      => AdamasV2::ParseStatus::Rejected,
      "class A\n  @@lock : Int32\nend\n" => AdamasV2::ParseStatus::Unsupported,
    }.each do |source, status|
      result = nominal_parser_result(source)
      result.status.should eq(status), source
      result.tree.should be_nil
    end

    suffix = nominal_parser_result("@@name? = 1\n")
    suffix.status.should_not eq(AdamasV2::ParseStatus::Complete)
    suffix.tree.should be_nil

    {
      {"class A\n  @@\nend\n", 10_i64, 12_i64},
      {"class A\n  @@9bad = 1\nend\n", 12_i64, 13_i64},
    }.each do |source, start_byte, end_byte|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
      range = issue.range.as(AdamasV2::RawByteRange)
      range.start_byte.should eq(start_byte)
      range.end_byte.should eq(end_byte)
    end

    {
      {"class A\n  @@lock : Int32\nend\n", 17_i64, 18_i64},
    }.each do |source, start_byte, end_byte|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      case range = issue.range
      when AdamasV2::SourceSpan
        range.start_byte.should eq(start_byte)
        range.end_byte.should eq(end_byte)
      when AdamasV2::RawByteRange
        range.start_byte.should eq(start_byte)
        range.end_byte.should eq(end_byte)
      end
    end

    separated_operator = "class A\n  @@lock\n  += 1\nend\n"
    separated = nominal_parser_result(separated_operator)
    separated.status.should eq(AdamasV2::ParseStatus::Rejected)
    separated.tree.should be_nil
    separated_issue = separated.issue.not_nil!
    separated_issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    separated_range = separated_issue.range.as(AdamasV2::SourceSpan)
    separated_operator_start = separated_operator.index("+=").not_nil!.to_i64
    separated_range.start_byte.should eq(separated_operator_start)
    separated_range.end_byte.should eq(separated_operator_start + "+=".bytesize)
  end

  it "admits nominal ClassVariable compound assignments with exact target, operator, and value children" do
    source = "class A\n  @@lock += 1_u64\n  @@lock\nend\n"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    body = tree.resolve(owner.children.last)
    body.children.size.should eq(2)

    compound = tree.resolve(body.children.first)
    compound.kind.should eq(AdamasV2::SyntaxNodeKind::OpAssign)
    compound.name.should eq("+")
    operator_span = compound.name_span.not_nil!
    nominal_source_text(operator_span, result.revision).should eq("+=")
    target = tree.resolve(compound.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@lock")
    value = tree.resolve(compound.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_source_text(value.span, result.revision).should eq("1_u64")
    nominal_source_text(compound.span, result.revision).should eq("@@lock += 1_u64")

    read = tree.resolve(body.children.last)
    read.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    read.name.should eq("@@lock")
  end

  it "rejects empty ClassVariable OpAssign values even when the forged nominal topology is otherwise valid" do
    error = expect_raises(ArgumentError) do
      forged_empty_class_variable_op_assignment_tree
    end
    error.message.should eq("OpAssign requires a ClassVariable target, nonempty value, exact operator anchor, and no unrelated metadata")
  end

  it "rejects locally valid OpAssign nodes at roots, under FunctionBody, and in detached NominalBody" do
    topology_error = "ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor"
    [
      AdamasV2::SyntaxNodeKind::OpAssign,
      AdamasV2::SyntaxNodeKind::FunctionBody,
      AdamasV2::SyntaxNodeKind::NominalBody,
    ].each do |root_kind|
      error = expect_raises(ArgumentError) do
        forged_unowned_class_variable_op_assignment_tree(root_kind)
      end
      error.message.should eq(topology_error)
    end
  end

  it "rejects empty compound operands and keeps unimplemented keyword operands unsupported" do
    [
      "class A\n  def f\n    @@x +=",
      "class A\n  def f\n    @@x +=\n",
    ].each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    end

    empty_group = nominal_parser_result("class A\n  def f\n    @@x += ()\n  end\nend\n")
    empty_group.status.should eq(AdamasV2::ParseStatus::Rejected)
    empty_group.tree.should be_nil

    keyword_operand = nominal_parser_result("class A\n  def f\n    @@x += end\n  end\nend\n")
    keyword_operand.status.should eq(AdamasV2::ParseStatus::Unsupported)
    keyword_operand.tree.should be_nil
    keyword_operand.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)

    continued = nominal_parser_result("class A\n  def f\n    @@x +=\n      1_u64\n  end\nend\n")
    continued.status.should eq(AdamasV2::ParseStatus::Complete), continued.issue.try(&.message)
    continued.issue.should be_nil
    continued_write = continued.tree.not_nil!.nodes.find(&.kind.op_assign?).not_nil!
    continued_tree = continued.tree.not_nil!
    continued_tree.resolve(continued_write.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    continued_value = continued_tree.resolve(continued_write.children.last)
    continued_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_source_text(continued_value.span, continued.revision).should eq("1_u64")
  end

  it "keeps method OpAssign permission at the statement entry and out of expression recursion" do
    unsupported_sources = [
      "class A\n  def f\n    return @@x += 1_u64\n  end\nend\n",
      "class A\n  def f\n    f(@@x += 1_u64)\n  end\nend\n",
      "class A\n  def f\n    1_u64 if @@x += 1_u64\n  end\nend\n",
      "class A\n  def f\n    if true\n      @@x += 1_u64\n    end\n  end\nend\n",
      "class A\n  def f\n    if true\n      ordinal = @@x += 1_u64\n    end\n  end\nend\n",
    ]
    unsupported_sources.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end

    visibility_wrapped = nominal_parser_result("class A\n  private def f\n    @@x += 1_u64\n  end\nend\n")
    visibility_wrapped.status.should eq(AdamasV2::ParseStatus::Unsupported)
    visibility_wrapped.tree.should be_nil
    visibility_wrapped.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)

    ordinary_visibility = nominal_parser_result("class A\n  private def f\n    1\n  end\nend\n")
    ordinary_visibility.status.should eq(AdamasV2::ParseStatus::Complete)
    ordinary_tree = ordinary_visibility.tree.not_nil!
    nominal_body = ordinary_tree.resolve(ordinary_tree.resolve(ordinary_tree.root).children.last)
    wrapper = ordinary_tree.resolve(nominal_body.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    wrapped_method = ordinary_tree.resolve(wrapper.children.first)
    ordinary_tree.resolve(wrapped_method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  end

  it "rejects locally valid ClassVariable OpAssign nodes outside each admitted method statement corridor" do
    topology_error = "ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor"
    {
      :call_argument,
      :call_receiver,
      :binary_operand,
      :return_value,
      :control_body,
      :extra_expressions,
      :nested_assign,
    }.each do |role|
      error = expect_raises(ArgumentError) do
        forged_method_class_variable_op_assignment_tree(role)
      end
      error.message.should eq(topology_error), "#{role}: #{error.message}"
    end
  end

  it "rejects malformed OpAssign child roles at the earliest local shape guard" do
    {
      {:assign_target, "Assign nodes require a source-owned variable target, value, and no payload"},
      {:missing_edge, "OpAssign requires a ClassVariable target, nonempty value, exact operator anchor, and no unrelated metadata"},
      {:reordered_edges, "OpAssign requires a source-owned local, instance/class variable, ordinary index-read, or bare receiver-read target, nonempty value, exact operator anchor, and no unrelated metadata"},
      {:wrong_operator_anchor, "OpAssign requires a ClassVariable target, nonempty value, exact operator anchor, and no unrelated metadata"},
    }.each do |role, expected_message|
      error = expect_raises(ArgumentError) do
        forged_method_class_variable_op_assignment_tree(role)
      end
      error.message.should eq(expected_message), role.to_s
    end
  end

  it "validates ClassVariable assignment shape without a nominal-owner permission" do
    source = "@@value = 1"
    [AdamasV2::SyntaxNodeKind::Assign, AdamasV2::SyntaxNodeKind::MethodBody, AdamasV2::SyntaxNodeKind::NominalBody].each do |root_kind|
      tree = forged_assignment_tree(source, AdamasV2::SyntaxNodeKind::ClassVariable, "@@value", root_kind)
      root = tree.resolve(tree.root)
      if root_kind == AdamasV2::SyntaxNodeKind::Assign
        root.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
        assignment = root
      else
        root.kind.should eq(root_kind)
        root.children.size.should eq(1)
        assignment = tree.resolve(root.children.first)
        assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      end

      nominal_source_text(assignment.span, tree.revision).should eq(source)
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
      target.name.should eq("@@value")
      nominal_source_text(target.span, tree.revision).should eq("@@value")
      value = tree.resolve(assignment.children.last)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      nominal_source_text(value.span, tree.revision).should eq("1")
    end
  end

  it "admits only source-shaped InstanceVariable Assign members in a nominal body" do
    source = "@value = 1"
    tree = forged_assignment_tree(source, AdamasV2::SyntaxNodeKind::InstanceVariable, "@value", AdamasV2::SyntaxNodeKind::NominalBody)
    body = tree.resolve(tree.root)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@value")
    nominal_source_text(target.span, tree.revision).should eq("@value")

    {
      {"@value = 1", "@other"},
      {"@value == 1", "@value"},
      {"@value 1", "@value"},
      {"@value = 1\n", "@value"},
    }.each do |forged_source, forged_target_name|
      expect_raises(ArgumentError) do
        forged_assignment_tree(forged_source, AdamasV2::SyntaxNodeKind::InstanceVariable, forged_target_name, AdamasV2::SyntaxNodeKind::NominalBody)
      end
    end
  end

  it "validates the ClassVariable integer payload on its expression leaf" do
    source = "@@value"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-class-variable-payload", "mem://forged-class-variable-payload", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    ref = AdamasV2::NodeRef.new(arena, 0_i64)
    leaf = AdamasV2::SyntaxNode.new(
      ref,
      AdamasV2::SyntaxNodeKind::ClassVariable,
      AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
      source,
      nil,
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, ref, [leaf])
    end
    error.message.should eq("ClassVariable requires one exact source-owned @@name spelling, no children, and no integer spelling metadata")
  end

  it "retains ordered nominal declarations, structured paths, and owned end spans" do
    source = "module Outer\n  class ::Types::Box(T) < Base::Root\n    private module Inner\n    end\n    enum State : UInt8\n      Ready\n    end\n  end\nend\nmodule Outer\nend"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    outer = tree.resolve(root.children[0])
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    outer.end_span.should_not be_nil
    nominal_source_text(outer.end_span.not_nil!, result.revision).should eq("end")
    outer_body = tree.resolve(outer.children.last)
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    outer_body.children.size.should eq(1)

    box = tree.resolve(outer_body.children.first)
    box.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    box.is_struct.should be_false
    box.is_abstract.should be_false
    nominal_source_text(box.span, result.revision).should start_with("class ::Types::Box(T)")
    nominal_source_text(box.end_span.not_nil!, result.revision).should eq("end")

    name = tree.resolve(box.children[0])
    name.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    name.path_is_absolute.should be_true
    name.children.map { |segment| tree.resolve(segment).name }.should eq(["Types", "Box"])
    parameters = tree.resolve(box.children[1])
    parameters.kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameterList)
    parameters.children.map { |parameter| tree.resolve(parameter).name }.should eq(["T"])
    superclass = tree.resolve(box.children[2])
    superclass.path_is_absolute.should be_false
    superclass.children.map { |segment| tree.resolve(segment).name }.should eq(["Base", "Root"])

    body = tree.resolve(box.children.last)
    body.children.size.should eq(2)
    visibility = tree.resolve(body.children.first)
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    tree.resolve(visibility.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)

    enum_node = tree.resolve(body.children.last)
    enum_node.kind.should eq(AdamasV2::SyntaxNodeKind::EnumDef)
    enum_node.children.size.should eq(3)
    enum_base = tree.resolve(enum_node.children[1])
    enum_base.children.map { |segment| tree.resolve(segment).name }.should eq(["UInt8"])
    members = tree.resolve(enum_node.children.last)
    members.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    members.children.map { |member| tree.resolve(member).name }.should eq(["Ready"])

    reopening = tree.resolve(root.children[1])
    reopening.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "keeps empty nominal bodies at their real close and preserves class metadata" do
    source = "abstract class Empty(T)\nend\nstruct Value\nend"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    abstract_class = tree.resolve(root.children[0])
    abstract_class.is_abstract.should be_true
    abstract_class.is_struct.should be_false
    abstract_body = tree.resolve(abstract_class.children.last)
    abstract_body.children.should be_empty
    abstract_body.span.start_byte.should eq(abstract_class.end_span.not_nil!.start_byte)
    abstract_body.span.end_byte.should eq(abstract_body.span.start_byte)

    struct_node = tree.resolve(root.children[1])
    struct_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    struct_node.is_struct.should be_true
    struct_node.is_abstract.should be_false
  end

  it "parses private abstract classes at top level" do
    expect_abstract_class_complete("private abstract class Hidden\nend", AdamasV2::DeclarationVisibility::Private)
  end

  it "parses protected abstract classes at top level" do
    expect_abstract_class_complete("protected abstract class Hidden\nend", AdamasV2::DeclarationVisibility::Protected)
  end

  it "parses private abstract classes nested in classes" do
    expect_abstract_class_complete("class Outer\n  private abstract class Hidden\n  end\nend", AdamasV2::DeclarationVisibility::Private)
  end

  it "parses protected abstract classes nested in modules" do
    expect_abstract_class_complete("module Outer\n  protected abstract class Hidden\n  end\nend", AdamasV2::DeclarationVisibility::Protected)
  end

  it "allows a newline between abstract and class after a visibility modifier" do
    expect_abstract_class_complete("private abstract\nclass Hidden\nend", AdamasV2::DeclarationVisibility::Private)
  end

  it "allows complete comment trivia between abstract and class after a visibility modifier" do
    expect_abstract_class_complete("private abstract # boundary comment\nclass Hidden\nend", AdamasV2::DeclarationVisibility::Private)
  end

  it "allows a newline between direct abstract and class" do
    expect_abstract_class_complete("abstract\nclass Direct\nend")
  end

  it "allows complete comment trivia between direct abstract and class" do
    expect_abstract_class_complete("abstract # boundary comment\nclass Direct\nend")
  end

  it "preserves measured CRLF gaps in direct and visibility-wrapped abstract classes" do
    direct = "abstract\r\nclass Hidden\r\nend\r\n"
    expect_abstract_class_complete(direct)
    direct_tree = nominal_parser_result(direct).tree.not_nil!
    direct_class = direct_tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
    direct_class.span.start_byte.should eq(0_i64)
    nominal_path_names(direct_tree, direct_class.children.first).should eq(["Hidden"])

    wrapped = "private abstract\r\nclass Hidden\r\nend\r\n"
    expect_abstract_class_complete(wrapped, AdamasV2::DeclarationVisibility::Private)
    wrapped_tree = nominal_parser_result(wrapped).tree.not_nil!
    wrapper = wrapped_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.children.size.should eq(1)
    inner = wrapped_tree.resolve(wrapper.children.first)
    inner.span.start_byte.should eq("private ".bytesize.to_i64)
    nominal_path_names(wrapped_tree, inner.children.first).should eq(["Hidden"])
  end

  it "composes direct and private abstract classes inside a struct body" do
    direct = "struct Outer\n  abstract class Hidden\n  end\nend\n"
    expect_abstract_class_complete(direct)
    direct_tree = nominal_parser_result(direct).tree.not_nil!
    outer = direct_tree.nodes.find { |node| node.kind.class_def? && node.is_struct }.not_nil!
    nominal_path_names(direct_tree, outer.children.first).should eq(["Outer"])
    outer_body = direct_tree.resolve(outer.children.last)
    outer_body.children.size.should eq(1)
    nested = direct_tree.resolve(outer_body.children.first)
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    nested.is_abstract.should be_true
    nested.is_struct.should be_false
    nominal_path_names(direct_tree, nested.children.first).should eq(["Hidden"])

    wrapped = "struct Outer\n  private abstract class Hidden\n  end\nend\n"
    expect_abstract_class_complete(wrapped, AdamasV2::DeclarationVisibility::Private)
    wrapped_tree = nominal_parser_result(wrapped).tree.not_nil!
    outer = wrapped_tree.nodes.find { |node| node.kind.class_def? && node.is_struct }.not_nil!
    outer_body = wrapped_tree.resolve(outer.children.last)
    outer_body.children.size.should eq(1)
    wrapper = wrapped_tree.resolve(outer_body.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    inner = wrapped_tree.resolve(wrapper.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    inner.is_abstract.should be_true
    nominal_path_names(wrapped_tree, inner.children.first).should eq(["Hidden"])
  end

  it "keeps generic abstract class parameters in the measured child position" do
    direct = "abstract class Box(T)\nend\n"
    expect_abstract_class_complete(direct)
    direct_tree = nominal_parser_result(direct).tree.not_nil!
    direct_class = direct_tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
    direct_class.children.size.should eq(3)
    nominal_path_names(direct_tree, direct_class.children[0]).should eq(["Box"])
    params = direct_tree.resolve(direct_class.children[1])
    params.kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameterList)
    params.children.map { |ref| direct_tree.resolve(ref).name }.should eq(["T"])
    direct_tree.resolve(direct_class.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)

    wrapped = "private abstract class Box(T)\nend\n"
    expect_abstract_class_complete(wrapped, AdamasV2::DeclarationVisibility::Private)
    wrapped_tree = nominal_parser_result(wrapped).tree.not_nil!
    wrapper = wrapped_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    inner = wrapped_tree.resolve(wrapper.children.first)
    inner.children.size.should eq(3)
    nominal_path_names(wrapped_tree, inner.children[0]).should eq(["Box"])
    params = wrapped_tree.resolve(inner.children[1])
    params.kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameterList)
    params.children.map { |ref| wrapped_tree.resolve(ref).name }.should eq(["T"])
    wrapped_tree.resolve(inner.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  end

  it "keeps superclass paths between name and body for abstract subclasses" do
    direct = "abstract class Child < Parent\nend\n"
    expect_abstract_class_complete(direct)
    direct_tree = nominal_parser_result(direct).tree.not_nil!
    direct_class = direct_tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
    direct_class.children.size.should eq(3)
    nominal_path_names(direct_tree, direct_class.children[0]).should eq(["Child"])
    nominal_path_names(direct_tree, direct_class.children[1]).should eq(["Parent"])
    direct_tree.resolve(direct_class.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)

    wrapped = "private abstract class Child < Parent\nend\n"
    expect_abstract_class_complete(wrapped, AdamasV2::DeclarationVisibility::Private)
    wrapped_tree = nominal_parser_result(wrapped).tree.not_nil!
    wrapper = wrapped_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    inner = wrapped_tree.resolve(wrapper.children.first)
    inner.children.size.should eq(3)
    nominal_path_names(wrapped_tree, inner.children[0]).should eq(["Child"])
    nominal_path_names(wrapped_tree, inner.children[1]).should eq(["Parent"])
    wrapped_tree.resolve(inner.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  end

  it "projects protected abstract method visibility onto the exact source owner" do
    root_source = "protected abstract def value : Int32"
    root_result = nominal_parser_result(root_source)
    root_result.status.should eq(AdamasV2::ParseStatus::Complete), root_result.issue.try(&.message)
    root_result.issue.should be_nil

    root_tree = root_result.tree.not_nil!
    root = root_tree.resolve(root_tree.root)
    root.kind.visibility_modifier?.should be_true
    root.ref.should eq(root_tree.root)
    root_wrapper = root
    root_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    nominal_source_text(root_wrapper.span, root_result.revision).should eq(root_source)

    root_method = root_tree.resolve(root_wrapper.children.first)
    root_method.kind.should eq(AdamasV2::SyntaxNodeKind::AbstractMethodDef)
    root_method.name.should eq("value")
    root_method.is_abstract.should be_true
    root_method.end_span.should be_nil
    nominal_source_text(root_method.span, root_result.revision).should eq("abstract def value : Int32")

    nested_source = "abstract class Base\n  protected abstract def value : Int32\nend\n"
    nested_result = nominal_parser_result(nested_source)
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)
    nested_result.issue.should be_nil

    nested_tree = nested_result.tree.not_nil!
    nested_root = nested_tree.resolve(nested_tree.root)
    nested_root.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    nested_root.ref.should eq(nested_tree.root)
    nested_root.is_abstract.should be_true
    nominal_body = nested_tree.resolve(nested_root.children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.size.should eq(1)
    nested_wrapper = nested_tree.resolve(nominal_body.children.first)
    nested_wrapper.kind.visibility_modifier?.should be_true
    nested_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    nominal_source_text(nested_wrapper.span, nested_result.revision).should eq("protected abstract def value : Int32")

    nested_method = nested_tree.resolve(nested_wrapper.children.first)
    nested_method.kind.should eq(AdamasV2::SyntaxNodeKind::AbstractMethodDef)
    nested_method.name.should eq("value")
    nested_method.is_abstract.should be_true
    nested_method.end_span.should be_nil
    nominal_source_text(nested_method.span, nested_result.revision).should eq("abstract def value : Int32")
  end

  it "keeps abstract visibility on structs unsupported and tree-free" do
    unsupported_ranges = [
      {"private abstract struct Record\nend", 8_i64, 16_i64},
      {"protected abstract struct Record\nend", 10_i64, 18_i64},
    ]
    unsupported_ranges.each do |source, start_byte, end_byte|
      expect_nominal_failure(source, AdamasV2::ParseStatus::Unsupported, AdamasV2::ParseIssueCode::UnsupportedSyntax, start_byte, end_byte)
    end
  end

  it "keeps Pin-rejected abstract declaration forms tree-free with their captured diagnostics" do
    unsupported_ranges = [
      {"private abstract module Hidden\nend", 8_i64, 16_i64},
      {"protected abstract module Hidden\nend", 10_i64, 18_i64},
      {"private abstract enum Hidden\nend", 8_i64, 16_i64},
      {"protected abstract enum Hidden\nend", 10_i64, 18_i64},
      {"abstract private class Reversed\nend", 0_i64, 8_i64},
    ]
    unsupported_ranges.each do |source, start_byte, end_byte|
      expect_nominal_failure(source, AdamasV2::ParseStatus::Unsupported, AdamasV2::ParseIssueCode::UnsupportedSyntax, start_byte, end_byte)
    end

    expect_nominal_failure("private\nabstract class Hidden\nend", AdamasV2::ParseStatus::Rejected, AdamasV2::ParseIssueCode::UnexpectedToken, 0_i64, 7_i64)
  end

  it "rejects a class name sourced from an abstract-prefix comment" do
    error = expect_raises(ArgumentError) do
      forged_abstract_class_name_in_comment_tree
    end
    error.message.not_nil!.should contain("ClassDef")
  end

  it "rejects an end token sourced from an abstract-class body comment" do
    error = expect_raises(ArgumentError) do
      forged_abstract_class_end_in_comment_tree
    end
    error.message.not_nil!.should contain("ClassDef")
  end

  it "requires complete source-owned tokens for abstract, visibility, and end keywords" do
    abstract_source = "abstracted class Real\nend"
    abstract_error = expect_raises(ArgumentError) do
      forged_abstract_keyword_tree(
        abstract_source,
        0_i64,
        abstract_source.index("Real").not_nil!.to_i64,
        abstract_source.rindex("end").not_nil!.to_i64
      )
    end
    abstract_error.message.not_nil!.should contain("ClassDef")

    end_source = "abstract class Real\nendless\nend"
    end_error = expect_raises(ArgumentError) do
      forged_abstract_keyword_tree(
        end_source,
        0_i64,
        end_source.index("Real").not_nil!.to_i64,
        end_source.index("endless").not_nil!.to_i64
      )
    end
    end_error.message.not_nil!.should contain("ClassDef")

    visibility_source = "privatex abstract class Real\nend"
    visibility_error = expect_raises(ArgumentError) do
      forged_abstract_keyword_tree(
        visibility_source,
        visibility_source.index("abstract").not_nil!.to_i64,
        visibility_source.index("Real").not_nil!.to_i64,
        visibility_source.rindex("end").not_nil!.to_i64,
        AdamasV2::DeclarationVisibility::Private
      )
    end
    visibility_error.message.not_nil!.should contain("VisibilityModifier")
  end

  it "matches pinned generic declaration-header boundaries without publishing partial trees" do
    rejected_headers = [
      "enum E(T)\nend",
      "enum E : Base(T)\nend",
      "class A(t)\nend",
      "class A(T, T)\nend",
    ]
    rejected_headers.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil
      result.issue.should_not be_nil
    end

    trailing_comma = nominal_parser_result("class Box(T,)\nend")
    trailing_comma.status.should eq(AdamasV2::ParseStatus::Complete)
    trailing_tree = trailing_comma.tree.not_nil!
    trailing_class = trailing_tree.resolve(trailing_tree.root)
    trailing_parameters = trailing_tree.resolve(trailing_class.children[1])
    trailing_parameters.children.size.should eq(1)

    [
      "class Box(\n  T\n)\nend",
      "class Box(T, # comment\n U)\nend",
    ].each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
    end
  end

  it "accepts a module declaration in an if body with source-owned branch and end spans" do
    source = "if true\n  module A\n  end\nelse\n  1\nend"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    control = tree.resolve(tree.root)
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    control.children.size.should eq(3)
    control.span.start_byte.should eq(0_i64)
    nominal_source_text(control.span, result.revision).should eq(source)
    control_end = control.end_span.not_nil!
    nominal_source_text(control_end, result.revision).should eq("end")
    control.span.end_byte.should eq(control_end.end_byte)

    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    nominal_source_text(condition.span, result.revision).should eq("true")

    module_node = tree.resolve(control.children[1])
    module_node.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    nominal_source_text(module_node.span, result.revision).should eq("module A\n  end")
    module_node.children.size.should eq(2)
    nominal_path_names(tree, module_node.children[0]).should eq(["A"])
    nominal_source_text(tree.resolve(module_node.children[0]).span, result.revision).should eq("A")
    module_end = module_node.end_span.not_nil!
    nominal_source_text(module_end, result.revision).should eq("end")
    module_node.span.end_byte.should eq(module_end.end_byte)
    body = tree.resolve(module_node.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.should be_empty

    fallback = tree.resolve(control.children[2])
    fallback.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_source_text(fallback.span, result.revision).should eq("1")
  end

  it "returns no tree for nominal syntax outside the slice and preserves valid function-type guards" do
    unsupported_sources = [
      "module A :: B\nend",
    ]
    unsupported_sources.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
    end

    admitted_function_types = [
      {"generic-parameter", "def generic(x : Array(Int32)) : Int32\n  1\nend", "GenericType", "Array(Int32)", ["Array", "Int32"]},
      {"union-keyword-method-and-parameter", "def union(x : Int32 | String) : Int32\n  1\nend", "UnionType", "Int32 | String", ["Int32", "String"]},
    ]
    admitted_function_types.each do |label, source, expected_kind, expected_type, expected_children|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      function = tree.resolve(tree.root)
      function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      if label == "union-keyword-method-and-parameter"
        function.name.should eq("union")
      end
      signature = tree.resolve(function.children.first)
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
      parameter = tree.resolve(signature.children.first)
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::Parameter)
      parameter_type = tree.resolve(parameter.children.first)
      parameter_type.kind.to_s.should eq(expected_kind)
      parameter_type.span.validate_for!(result.revision)
      String.new(result.revision.bytes[parameter_type.span.start_byte.to_i...parameter_type.span.end_byte.to_i])
        .should eq(expected_type)
      parameter_type.children.size.should eq(2)
      parameter_type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
      parameter_type.children.map do |ref|
        path = tree.resolve(ref)
        path.children.size.should eq(1)
        tree.resolve(path.children.first).name
      end.should eq(expected_children)
      result_type = tree.resolve(signature.children.last)
      result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      result_type.children.size.should eq(1)
      tree.resolve(result_type.children.first).name.should eq("Int32")
    end

    qualified_value = nominal_parser_result("Foo::Bar")
    qualified_value.status.should eq(AdamasV2::ParseStatus::Complete), qualified_value.issue.try(&.message)
    qualified_value_tree = qualified_value.tree.not_nil!
    qualified_value_path = qualified_value_tree.resolve(qualified_value_tree.root)
    qualified_value_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    qualified_value_path.path_is_absolute.should be_false
    qualified_value_path.children.map { |ref| qualified_value_tree.resolve(ref).name }.should eq(["Foo", "Bar"] of String?)
    qualified_value_path.span.start_byte.should eq(0)
    qualified_value_path.span.end_byte.should eq("Foo::Bar".bytesize)
    String.new(qualified_value.revision.bytes[qualified_value_path.span.start_byte.to_i...qualified_value_path.span.end_byte.to_i]).should eq("Foo::Bar")

    qualified_type = nominal_parser_result("def qualified(x : Foo::Bar) : Int32\n  1\nend")
    qualified_type.status.should eq(AdamasV2::ParseStatus::Complete)
    qualified_tree = qualified_type.tree.not_nil!
    qualified_def = qualified_tree.resolve(qualified_tree.root)
    qualified_signature = qualified_tree.resolve(qualified_def.children.first)
    qualified_parameter = qualified_tree.resolve(qualified_signature.children.first)
    qualified_path = qualified_tree.resolve(qualified_parameter.children.first)
    qualified_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    qualified_path.path_is_absolute.should be_false
    qualified_path.children.map { |ref| qualified_tree.resolve(ref).name }.should eq(["Foo", "Bar"] of String?)

    method_source = "module A\n  def run(x : Int32) : Int32\n    x\n  end\nend"
    method_result = nominal_parser_result(method_source)
    method_result.status.should eq(AdamasV2::ParseStatus::Complete)
    method_tree = method_result.tree.not_nil!
    module_node = method_tree.nodes.find(&.kind.module_def?).not_nil!
    nominal_body = method_tree.resolve(module_node.children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.size.should eq(1)
    method = method_tree.resolve(nominal_body.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("run")
    signature = method_tree.resolve(method.children.first)
    parameter = method_tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    method_tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_body = method_tree.resolve(method.children.last)
    method_tree.resolve(method_body.children.first).name.should eq("x")

    function_class = nominal_parser_result("def f(x : Int32) : Int32\n  if true\n    class Nested\n    end\n  end\n  x\nend")
    function_class.status.should eq(AdamasV2::ParseStatus::Rejected)
    function_class.tree.should be_nil
  end

  it "defers pin-valid newline and comment trivia after path separators without hiding malformed segments" do
    unsupported_cases = {
      {"module A::\n B\nend\n", 10_i64},
      {"module ::\n A\nend\n", 9_i64},
      {"module A:: # comment\n B\nend\n", 11_i64},
      {"module :: # comment\n A\nend\n", 10_i64},
    }
    unsupported_cases.each do |source, expected_start|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
      result.issue.not_nil!.range.start_byte.should eq(expected_start)
    end

    rejected_cases = {
      {"module A::\nend\n", 11_i64},
      {"module ::\nend\n", 10_i64},
      {"module A::\n", 11_i64},
    }
    rejected_cases.each do |source, expected_start|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil
      result.issue.not_nil!.range.start_byte.should eq(expected_start)
    end
  end

  it "rejects forged declaration-name leaves whose bytes are not an admitted token spelling" do
    {
      AdamasV2::SyntaxNodeKind::PathSegment,
      AdamasV2::SyntaxNodeKind::TypeParameter,
      AdamasV2::SyntaxNodeKind::EnumMember,
    }.each_with_index do |kind, index|
      source = "A+"
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("forged-nominal-#{index}", "mem://forged-nominal", "root"),
        source.to_slice
      )
      arena = AdamasV2::ArenaId.create(revision, "syntax")
      ref = AdamasV2::NodeRef.new(arena, 0_i64)
      leaf = AdamasV2::SyntaxNode.new(
        ref,
        kind,
        AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
        "A+",
        nil,
        [] of AdamasV2::NodeRef
      )
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(revision, arena, ref, [leaf])
      end
    end
  end

  it "validates default declaration metadata on legacy nodes and keeps existing budgets" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("legacy-metadata", "mem://legacy-metadata", "root"),
      "1".to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    ref = AdamasV2::NodeRef.new(arena, 0_i64)
    malformed_legacy_node = AdamasV2::SyntaxNode.new(
      ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      path_is_absolute: true,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, ref, [malformed_legacy_node])
    end

    node_limit = nominal_parser_result("module A\nend", AdamasV2::ParseBudget.new(max_nodes: 2))
    node_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    node_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    node_limit.tree.should be_nil

    nesting_limit = nominal_parser_result("module A\n  class B\n  end\nend", AdamasV2::ParseBudget.new(max_nesting: 1))
    nesting_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    nesting_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    nesting_limit.tree.should be_nil

    ast_depth_limit = nominal_parser_result("module A\nend", AdamasV2::ParseBudget.new(max_ast_depth: 2))
    ast_depth_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    ast_depth_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    ast_depth_limit.tree.should be_nil
  end

  it "rejects every new declaration metadata field on an otherwise-valid Parameter" do
    [
      :path_is_absolute,
      :is_struct,
      :is_abstract,
      :visibility,
      :end_span,
    ].each do |field|
      expect_raises(ArgumentError) do
        nominal_parameter_tree_with_metadata(field)
      end
    end
  end

  it "shares one node budget across nominal and following top-level expressions" do
    result = nominal_parser_result("module A\nend\n1", AdamasV2::ParseBudget.new(max_nodes: 5))
    result.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "bounds recursive right-associative assignment nesting" do
    short = nominal_parser_result("value = 1\n", AdamasV2::ParseBudget.new(max_nesting: 1))
    short.status.should eq(AdamasV2::ParseStatus::Complete)
    short.tree.should_not be_nil

    chain = nominal_parser_result("outer = inner = 1\n", AdamasV2::ParseBudget.new(max_nesting: 1))
    chain.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    chain.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    chain.tree.should be_nil
  end
end
