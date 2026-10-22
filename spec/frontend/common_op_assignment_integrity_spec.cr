require "../spec_helper"

private def common_op_assignment_integrity_append(
  nodes : Array(AdamasV2::SyntaxNode),
  arena : AdamasV2::ArenaId,
  revision : AdamasV2::SourceRevision,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  name : String? = nil,
  children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
  call_form : AdamasV2::CallForm? = nil,
  name_span : AdamasV2::SourceSpan? = nil,
  visibility : AdamasV2::DeclarationVisibility? = nil,
  value : String? = nil,
) : AdamasV2::NodeRef
  ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    kind,
    span,
    name,
    value,
    children,
    call_form,
    name_span,
    visibility: visibility
  )
  ref
end

private def common_op_assignment_integrity_tree(
  source : String,
  label : String,
  target_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::Var,
  operator_token : String = "+=",
  operator_stem : String = "+",
  operator_span_width : Int32 = 2,
  index_arguments : Array(String) = [] of String,
  index_form : AdamasV2::CallForm? = nil,
  grouped_target : Bool = false,
  argument_order : Array(Int32)? = nil,
  duplicate_root_target : Bool = false,
  root_visibility : Bool = false,
  value_name : String = "other",
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "common-op-assignment-integrity",
      "mem://common-op-assignment-integrity/#{label}",
      "root"
    ),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  operator_start = source.index(operator_token).not_nil!.to_i64
  target_end = operator_start
  while target_end > 0 && source.to_slice[(target_end - 1).to_i].in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)
    target_end -= 1
  end
  operator_end = operator_start + operator_span_width
  value_start = source.index(value_name, (operator_start + operator_token.bytesize).to_i).not_nil!.to_i64
  value_end = value_start + value_name.bytesize.to_i64
  nodes = [] of AdamasV2::SyntaxNode

  target_ref = if index_form
                 grouped_open = grouped_target ? 1_i64 : 0_i64
                 opening = source.index("[", grouped_open.to_i).not_nil!.to_i64
                 receiver_start = grouped_open
                 receiver_name = String.new(source.to_slice[receiver_start.to_i...opening.to_i])
                 receiver_ref = common_op_assignment_integrity_append(
                   nodes,
                   arena,
                   revision,
                   AdamasV2::SyntaxNodeKind::Var,
                   AdamasV2::SourceSpan.new(revision, receiver_start, opening),
                   receiver_name,
                   [] of AdamasV2::NodeRef
                 )

                 argument_refs = index_arguments.map do |argument_name|
                   argument_start = source.index(argument_name, (opening + 1).to_i).not_nil!.to_i64
                   argument_end = argument_start + argument_name.bytesize.to_i64
                   common_op_assignment_integrity_append(
                     nodes,
                     arena,
                     revision,
                     AdamasV2::SyntaxNodeKind::Var,
                     AdamasV2::SourceSpan.new(revision, argument_start, argument_end),
                     argument_name,
                     [] of AdamasV2::NodeRef
                   )
                 end
                 close = source.index("]", opening.to_i).not_nil!.to_i64
                 call_end = if index_form.index_write?
                              target_end
                            elsif index_form.index_read_safe?
                              close + 2
                            else
                              close + 1
                            end
                 children = [receiver_ref]
                 ordered_arguments = argument_order || (0...argument_refs.size).map(&.to_i32)
                 ordered_arguments.each { |index| children << argument_refs[index] }
                 if index_form.index_write?
                   stored_start = source.index("stored", (close + 1).to_i).not_nil!.to_i64
                   stored_end = stored_start + "stored".bytesize.to_i64
                   stored_ref = common_op_assignment_integrity_append(
                     nodes,
                     arena,
                     revision,
                     AdamasV2::SyntaxNodeKind::Var,
                     AdamasV2::SourceSpan.new(revision, stored_start, stored_end),
                     "stored",
                     [] of AdamasV2::NodeRef
                   )
                   children << stored_ref
                 end
                 call_ref = common_op_assignment_integrity_append(
                   nodes,
                   arena,
                   revision,
                   AdamasV2::SyntaxNodeKind::Call,
                   AdamasV2::SourceSpan.new(revision, receiver_start, call_end),
                   index_form.index_write? ? "[]=" : (index_form.index_read_safe? ? "[]?" : "[]"),
                   children,
                   index_form,
                   AdamasV2::SourceSpan.new(revision, opening, opening)
                 )
                 if grouped_target
                   common_op_assignment_integrity_append(
                     nodes,
                     arena,
                     revision,
                     AdamasV2::SyntaxNodeKind::ExpressionsParen,
                     AdamasV2::SourceSpan.new(revision, 0_i64, target_end),
                     children: [call_ref]
                   )
                 else
                   call_ref
                 end
               else
                 target_name = String.new(source.to_slice[0...target_end.to_i])
                 common_op_assignment_integrity_append(
                   nodes,
                   arena,
                   revision,
                   target_kind,
                   AdamasV2::SourceSpan.new(revision, 0_i64, target_end),
                   target_name,
                   [] of AdamasV2::NodeRef
                 )
               end

  value_ref = common_op_assignment_integrity_append(
    nodes,
    arena,
    revision,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, value_start, value_end),
    value_name,
    [] of AdamasV2::NodeRef
  )
  root_children = duplicate_root_target ? [target_ref, target_ref] : [target_ref, value_ref]
  root_ref = common_op_assignment_integrity_append(
    nodes,
    arena,
    revision,
    AdamasV2::SyntaxNodeKind::OpAssign,
    AdamasV2::SourceSpan.new(revision, 0_i64, value_end),
    operator_stem,
    root_children,
    name_span: AdamasV2::SourceSpan.new(revision, operator_start, operator_end),
    visibility: root_visibility ? AdamasV2::DeclarationVisibility::Private : nil
  )
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def common_op_assignment_integrity_expect_rejected(tree_builder : Proc(AdamasV2::SyntaxTree)) : Nil
  expect_raises(ArgumentError) { tree_builder.call }
end

describe "compound assignment source integrity" do
  it "accepts local, instance/class variable, and ordinary index-read targets" do
    common_op_assignment_integrity_tree("counter += other", "local").root.should_not be_nil
    common_op_assignment_integrity_tree(
      "@counter += other", "instance-variable", AdamasV2::SyntaxNodeKind::InstanceVariable
    ).root.should_not be_nil
    class_source = "class CompoundAssignmentProfile\n  @@counter += other\nend\n"
    class_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "common-op-assignment-integrity",
        "mem://common-op-assignment-integrity/class-variable",
        "root"
      ),
      class_source.to_slice
    )
    parsed_class = AdamasV2::Parser.new(class_revision).parse
    parsed_class.status.should eq(AdamasV2::ParseStatus::Complete), parsed_class.issue.try(&.message)
    class_tree = parsed_class.tree.not_nil!
    class_tree.nodes.any?(&.kind.class_def?).should be_true
    class_tree.nodes.any?(&.kind.nominal_body?).should be_true
    class_assignment = class_tree.nodes.find(&.kind.op_assign?).not_nil!
    class_tree.resolve(class_assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    common_op_assignment_integrity_tree(
      "bytes[] += other", "index-zero", index_form: AdamasV2::CallForm::IndexRead
    ).root.should_not be_nil
    common_op_assignment_integrity_tree(
      "bytes[cursor] += other", "index-one", index_arguments: ["cursor"], index_form: AdamasV2::CallForm::IndexRead
    ).root.should_not be_nil
    common_op_assignment_integrity_tree(
      "bytes[cursor, width] += other",
      "index-many",
      index_arguments: ["cursor", "width"],
      index_form: AdamasV2::CallForm::IndexRead
    ).root.should_not be_nil
  end

  it "allows syntax trivia after the operator" do
    common_op_assignment_integrity_tree("counter +=\nother", "newline-after-operator").root.should_not be_nil
    common_op_assignment_integrity_tree(
      "counter += # value follows on the next line\nother", "comment-after-operator"
    ).root.should_not be_nil
  end

  it "rejects a class-variable compound tree without a nominal owner" do
    error = expect_raises(ArgumentError) do
      common_op_assignment_integrity_tree(
        "@@counter += other",
        "unowned-class-variable",
        target_kind: AdamasV2::SyntaxNodeKind::ClassVariable
      )
    end
    error.message.not_nil!.should eq(
      "ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor"
    )
  end

  it "rejects a line break before the operator" do
    error = expect_raises(ArgumentError) do
      common_op_assignment_integrity_tree("counter\n+=other", "newline-before-operator")
    end
    error.message.not_nil!.should contain("OpAssign requires")
  end

  it "rejects safe, grouped, and index-write targets" do
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "bytes[cursor]? += other",
        "safe-index",
        index_arguments: ["cursor"],
        index_form: AdamasV2::CallForm::IndexReadSafe
      )
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "(bytes[cursor]) += other",
        "grouped-index",
        index_arguments: ["cursor"],
        index_form: AdamasV2::CallForm::IndexRead,
        grouped_target: true
      )
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "bytes[cursor] = stored += other",
        "index-write",
        index_arguments: ["cursor"],
        index_form: AdamasV2::CallForm::IndexWrite
      )
    })
  end

  it "rejects forged children, metadata, operator anchors, and unordered index slots" do
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree("counter += other", "duplicate-root-child", duplicate_root_target: true)
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree("counter += other", "root-metadata", root_visibility: true)
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "counter -= other", "wrong-operator-stem", operator_token: "-=", operator_stem: "+"
      )
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "counter += other", "short-operator-anchor", operator_span_width: 1
      )
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "bytes[cursor, width] += other",
        "omitted-index-slot",
        index_arguments: ["cursor", "width"],
        index_form: AdamasV2::CallForm::IndexRead,
        argument_order: [0_i32]
      )
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "bytes[cursor, width] += other",
        "reordered-index-slots",
        index_arguments: ["cursor", "width"],
        index_form: AdamasV2::CallForm::IndexRead,
        argument_order: [1_i32, 0_i32]
      )
    })
    common_op_assignment_integrity_expect_rejected(-> {
      common_op_assignment_integrity_tree(
        "bytes[cursor, width] += other",
        "overlapping-index-slots",
        index_arguments: ["cursor", "cursor"],
        index_form: AdamasV2::CallForm::IndexRead
      )
    })
  end
end
