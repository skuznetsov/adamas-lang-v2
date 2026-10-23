require "../spec_helper"

private def multi_assignment_postfix_integrity_span(
  revision : AdamasV2::SourceRevision,
  start_byte : Int64,
  end_byte : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def multi_assignment_postfix_integrity_tree(
  source : String,
  label : String,
  placement : Symbol = :root,
  mutation : Symbol = :none,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "multi-assignment-postfix-integrity",
      "mem://multi-assignment/postfix-integrity/#{label}",
      "root"
    ),
    source.to_slice
  )
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  assignment_text = "left, right = 1, 2"
  assignment_start = source.index(assignment_text).not_nil!.to_i64
  right_start = assignment_start + "left, ".bytesize.to_i64
  first_value_start = assignment_start + "left, right = ".bytesize.to_i64
  second_value_start = first_value_start + "1, ".bytesize.to_i64
  assignment_end = assignment_start + assignment_text.bytesize.to_i64

  left = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    multi_assignment_postfix_integrity_span(revision, assignment_start, assignment_start + "left".bytesize.to_i64),
    name: "left"
  )
  right = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    multi_assignment_postfix_integrity_span(revision, right_start, right_start + "right".bytesize.to_i64),
    name: "right"
  )
  first_value = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    multi_assignment_postfix_integrity_span(revision, first_value_start, first_value_start + 1),
    value: "1",
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  second_value = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    multi_assignment_postfix_integrity_span(revision, second_value_start, second_value_start + 1),
    value: "2",
    integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  equals_start = assignment_start + "left, right ".bytesize.to_i64
  assignment = builder.append(
    AdamasV2::SyntaxNodeKind::MultiAssign,
    multi_assignment_postfix_integrity_span(revision, assignment_start, assignment_end),
    children: [left, right, first_value, second_value],
    multi_assignment_layout: AdamasV2::MultiAssignmentLayout.new(
      2,
      multi_assignment_postfix_integrity_span(revision, equals_start, equals_start + 1)
    )
  )

  condition_start = source.index("ready").not_nil!.to_i64
  condition_end = condition_start + "ready".bytesize.to_i64
  condition_span = multi_assignment_postfix_integrity_span(revision, condition_start, condition_end)
  condition = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    condition_span,
    name: "ready",
    call_form: AdamasV2::CallForm::Implicit,
    name_span: condition_span
  )
  nop_anchor = mutation == :nop_borrow ? condition_end - 1 : condition_end
  empty_else = builder.append(
    AdamasV2::SyntaxNodeKind::Nop,
    multi_assignment_postfix_integrity_span(revision, nop_anchor, nop_anchor)
  )
  control_kind = if source.includes?(" unless ")
                   AdamasV2::SyntaxNodeKind::Unless
                 else
                   AdamasV2::SyntaxNodeKind::If
                 end
  control_span = multi_assignment_postfix_integrity_span(revision, assignment_start, condition_end)
  control_children = case mutation
                     when :condition_slot
                       [assignment, condition, empty_else]
                     when :else_slot
                       [condition, empty_else, assignment]
                     else
                       [condition, assignment, empty_else]
                     end
  control = builder.append(control_kind, control_span, children: control_children)

  root = case placement
         when :call_argument
           call_start = source.index("consume").not_nil!.to_i64
           call_end = source.index(")").not_nil!.to_i64 + 1
           builder.append(
             AdamasV2::SyntaxNodeKind::Call,
             multi_assignment_postfix_integrity_span(revision, call_start, call_end),
             name: "consume",
             children: [control],
             call_form: AdamasV2::CallForm::ParenthesizedDirect,
             name_span: multi_assignment_postfix_integrity_span(revision, call_start, call_start + "consume".bytesize.to_i64)
           )
         else
           control
         end

  AdamasV2::SyntaxTree.new(revision, builder.arena_id, root, builder.nodes_snapshot)
end

describe "postfix control ownership for multi-assignment" do
  it "admits a source-authentic MultiAssign in a direct root postfix If body" do
    source = "left, right = 1, 2 if ready\n"
    tree = multi_assignment_postfix_integrity_tree(source, "root-if")

    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    body = tree.resolve(root.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MultiAssign)
    tree.resolve(body.children[0]).name.should eq("left")
    tree.resolve(body.children[1]).name.should eq("right")
  end

  it "rejects a source-authentic postfix wrapper in a Call argument at membership" do
    source = "consume(left, right = 1, 2 if ready)\n"
    error = expect_raises(ArgumentError) do
      multi_assignment_postfix_integrity_tree(source, "call-argument", :call_argument)
    end

    (error.message || "").should start_with("MultiAssign owner:")
  end

  it "does not admit a MultiAssign moved into the postfix condition slot" do
    source = "left, right = 1, 2 if ready\n"
    error = expect_raises(ArgumentError) do
      multi_assignment_postfix_integrity_tree(source, "condition-slot", mutation: :condition_slot)
    end

    (error.message || "").should start_with("if requires a validated postfix or legacy block layout")
  end

  it "does not admit a MultiAssign moved into the postfix else slot" do
    source = "left, right = 1, 2 if ready\n"
    error = expect_raises(ArgumentError) do
      multi_assignment_postfix_integrity_tree(source, "else-slot", mutation: :else_slot)
    end

    (error.message || "").should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "does not borrow a neighboring byte for the postfix zero-width Nop" do
    source = "left, right = 1, 2 if ready\n"
    error = expect_raises(ArgumentError) do
      multi_assignment_postfix_integrity_tree(source, "nop-borrow", mutation: :nop_borrow)
    end

    (error.message || "").should start_with("if requires a validated postfix or legacy block layout")
  end
end
