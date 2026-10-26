require "../spec_helper"

private def statement_membership_span(
  revision : AdamasV2::SourceRevision,
  start_byte : Int64,
  end_byte : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def statement_membership_assignment(
  builder : AdamasV2::SyntaxArenaBuilder,
  revision : AdamasV2::SourceRevision,
  source : String,
) : AdamasV2::NodeRef
  text = "a, b = 1, 2"
  start_byte = source.index(text).not_nil!.to_i64
  second_target_start = start_byte + "a, ".bytesize.to_i64
  equals_start = start_byte + "a, b ".bytesize.to_i64
  first_value_start = start_byte + "a, b = ".bytesize.to_i64
  second_value_start = first_value_start + "1, ".bytesize.to_i64
  end_byte = start_byte + text.bytesize.to_i64

  first_target = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    statement_membership_span(revision, start_byte, start_byte + 1),
    name: "a"
  )
  second_target = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    statement_membership_span(revision, second_target_start, second_target_start + 1),
    name: "b"
  )
  first_value = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    statement_membership_span(revision, first_value_start, first_value_start + 1),
    value: "1"
  )
  second_value = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    statement_membership_span(revision, second_value_start, second_value_start + 1),
    value: "2"
  )

  builder.append(
    AdamasV2::SyntaxNodeKind::MultiAssign,
    statement_membership_span(revision, start_byte, end_byte),
    children: [first_target, second_target, first_value, second_value],
    multi_assignment_layout: AdamasV2::MultiAssignmentLayout.new(
      2,
      statement_membership_span(revision, equals_start, equals_start + 1)
    )
  )
end

private def statement_membership_method_root(
  builder : AdamasV2::SyntaxArenaBuilder,
  revision : AdamasV2::SourceRevision,
  source : String,
  content : AdamasV2::NodeRef,
) : AdamasV2::NodeRef
  name_start = source.index("run").not_nil!.to_i64
  name_end = name_start + "run".bytesize.to_i64
  method_end_start = source.rindex("end\n").not_nil!.to_i64
  method_end_end = method_end_start + "end".bytesize.to_i64
  content_node = builder.node_for(content)

  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    statement_membership_span(revision, name_end, name_end)
  )
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    content_node.span,
    children: [content]
  )
  builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    statement_membership_span(revision, 0_i64, method_end_end),
    name: "run",
    children: [signature, body],
    name_span: statement_membership_span(revision, name_start, name_end),
    end_span: statement_membership_span(revision, method_end_start, method_end_end)
  )
end

private def statement_membership_receiver_method_fixture(
  source : String,
  label : String,
  receiver_text : String,
) : Tuple(AdamasV2::SourceRevision, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef, AdamasV2::NodeRef)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("statement-membership-integrity", "mem://statement-membership/#{label}", "root"),
    source.to_slice
  )
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  assignment = statement_membership_assignment(builder, revision, source)
  receiver_start = source.index(receiver_text).not_nil!.to_i64
  method_start = source.index("def ").not_nil!.to_i64
  name_start = source.index("run").not_nil!.to_i64
  name_end = name_start + "run".bytesize.to_i64
  method_end_start = source.rindex("  end\n").not_nil!.to_i64 + 2
  method_end_end = method_end_start + "end".bytesize.to_i64
  class_name_start = source.index("class ").not_nil!.to_i64 + "class ".bytesize.to_i64
  class_name_end = source.index('\n', class_name_start).not_nil!.to_i64
  class_end_start = source.rindex("end\n").not_nil!.to_i64
  class_end_end = class_end_start + "end".bytesize.to_i64
  body_content = builder.node_for(assignment)

  receiver = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
    statement_membership_span(revision, receiver_start, receiver_start + "self".bytesize.to_i64),
    value: "self"
  )
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    statement_membership_span(revision, name_end, name_end)
  )
  body = builder.append(
    AdamasV2::SyntaxNodeKind::MethodBody,
    body_content.span,
    children: [assignment]
  )
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    statement_membership_span(revision, method_start, method_end_end),
    name: "run",
    children: [receiver, signature, body],
    name_span: statement_membership_span(revision, name_start, name_end),
    end_span: statement_membership_span(revision, method_end_start, method_end_end)
  )
  header = builder.append(
    AdamasV2::SyntaxNodeKind::Path,
    statement_membership_span(revision, class_name_start, class_name_end),
    name: "ReceiverMethodMembershipProbe"
  )
  nominal_body = builder.append(
    AdamasV2::SyntaxNodeKind::NominalBody,
    builder.node_for(method).span,
    children: [method]
  )
  root = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    statement_membership_span(revision, 0_i64, class_end_end),
    name: "ReceiverMethodMembershipProbe",
    children: [header, nominal_body],
    end_span: statement_membership_span(revision, class_end_start, class_end_end)
  )
  {revision, builder.nodes_snapshot, root, assignment}
end

private def statement_membership_if(
  builder : AdamasV2::SyntaxArenaBuilder,
  revision : AdamasV2::SourceRevision,
  source : String,
  condition : AdamasV2::NodeRef,
  then_body : AdamasV2::NodeRef,
) : AdamasV2::NodeRef
  start_byte = source.index("if ").not_nil!.to_i64
  end_start = source.index("end", start_byte + 2).not_nil!.to_i64
  end_end = end_start + "end".bytesize.to_i64
  else_body = builder.append(
    AdamasV2::SyntaxNodeKind::Nop,
    statement_membership_span(revision, end_start, end_start)
  )
  builder.append(
    AdamasV2::SyntaxNodeKind::If,
    statement_membership_span(revision, start_byte, end_end),
    children: [condition, then_body, else_body],
    end_span: statement_membership_span(revision, end_start, end_end)
  )
end

private def statement_membership_if_elsif_chain(
  builder : AdamasV2::SyntaxArenaBuilder,
  revision : AdamasV2::SourceRevision,
  source : String,
  first_condition : AdamasV2::NodeRef,
  first_body : AdamasV2::NodeRef,
  elsif_condition : AdamasV2::NodeRef,
  elsif_body : AdamasV2::NodeRef,
  else_body : AdamasV2::NodeRef,
) : AdamasV2::NodeRef
  if_start = source.index("if ").not_nil!.to_i64
  elsif_start = source.index("elsif ").not_nil!.to_i64
  end_start = source.index("end)", elsif_start).not_nil!.to_i64
  end_end = end_start + "end".bytesize.to_i64
  ending = statement_membership_span(revision, end_start, end_end)

  elsif_node = builder.append(
    AdamasV2::SyntaxNodeKind::If,
    statement_membership_span(revision, elsif_start, end_end),
    children: [elsif_condition, elsif_body, else_body],
    end_span: ending
  )
  builder.append(
    AdamasV2::SyntaxNodeKind::If,
    statement_membership_span(revision, if_start, end_end),
    children: [first_condition, first_body, elsif_node],
    end_span: ending
  )
end

private def statement_membership_fixture(
  source : String,
  label : String,
  role : String,
) : Tuple(AdamasV2::SourceRevision, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef, AdamasV2::NodeRef)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("statement-membership-integrity", "mem://statement-membership/#{label}", "root"),
    source.to_slice
  )
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)

  content = case role
            when "call-argument"
              assignment = statement_membership_assignment(builder, revision, source)
              call_start = source.index("consume").not_nil!.to_i64
              call_end = source.index(")\n").not_nil!.to_i64 + 1
              builder.append(
                AdamasV2::SyntaxNodeKind::Call,
                statement_membership_span(revision, call_start, call_end),
                name: "consume",
                children: [assignment],
                call_form: AdamasV2::CallForm::ParenthesizedDirect,
                name_span: statement_membership_span(revision, call_start, call_start + "consume".bytesize.to_i64)
              )
            when "if-condition"
              condition = statement_membership_assignment(builder, revision, source)
              body_start = source.index("0\n").not_nil!.to_i64
              body = builder.append(
                AdamasV2::SyntaxNodeKind::NumberLiteral,
                statement_membership_span(revision, body_start, body_start + 1),
                value: "0"
              )
              statement_membership_if(builder, revision, source, condition, body)
            when "typed-initializer"
              value_name_start = source.index("value").not_nil!.to_i64
              type_start = source.index("Int32").not_nil!.to_i64
              assignment = statement_membership_assignment(builder, revision, source)
              name = builder.append(
                AdamasV2::SyntaxNodeKind::Var,
                statement_membership_span(revision, value_name_start, value_name_start + "value".bytesize.to_i64),
                name: "value"
              )
              type = builder.append(
                AdamasV2::SyntaxNodeKind::Path,
                statement_membership_span(revision, type_start, type_start + "Int32".bytesize.to_i64)
              )
              statement_start = source.index("value").not_nil!.to_i64
              statement_end = source.index("\n", statement_start).not_nil!.to_i64
              builder.append(
                AdamasV2::SyntaxNodeKind::TypedLocalDeclaration,
                statement_membership_span(revision, statement_start, statement_end),
                children: [name, type, assignment]
              )
            when "tuple-element"
              assignment = statement_membership_assignment(builder, revision, source)
              tuple_start = source.index('{').not_nil!.to_i64
              tuple_end = source.index("}\n", tuple_start).not_nil!.to_i64 + 1
              builder.append(
                AdamasV2::SyntaxNodeKind::TupleLiteral,
                statement_membership_span(revision, tuple_start, tuple_end),
                children: [assignment]
              )
            when "proc-fence"
              condition_start = source.index("true").not_nil!.to_i64
              condition = builder.append(
                AdamasV2::SyntaxNodeKind::BoolLiteral,
                statement_membership_span(revision, condition_start, condition_start + "true".bytesize.to_i64),
                value: "true"
              )
              assignment = statement_membership_assignment(builder, revision, source)
              control = statement_membership_if(builder, revision, source, condition, assignment)
              proc_body = builder.append(
                AdamasV2::SyntaxNodeKind::ProcLiteralBody,
                builder.node_for(control).span,
                children: [control]
              )
              proc_start = source.index("proc").not_nil!.to_i64
              proc_end = source.index("}\n").not_nil!.to_i64 + 1
              builder.append(
                AdamasV2::SyntaxNodeKind::ProcLiteral,
                statement_membership_span(revision, proc_start, proc_end),
                children: [proc_body]
              )
            when "call-if-body"
              condition_start = source.index("true").not_nil!.to_i64
              condition = builder.append(
                AdamasV2::SyntaxNodeKind::BoolLiteral,
                statement_membership_span(revision, condition_start, condition_start + "true".bytesize.to_i64),
                value: "true"
              )
              assignment = statement_membership_assignment(builder, revision, source)
              elsif_condition_start = source.index("false").not_nil!.to_i64
              elsif_condition = builder.append(
                AdamasV2::SyntaxNodeKind::BoolLiteral,
                statement_membership_span(revision, elsif_condition_start, elsif_condition_start + "false".bytesize.to_i64),
                value: "false"
              )
              elsif_body_start = source.index("0\n", elsif_condition_start).not_nil!.to_i64
              elsif_body = builder.append(
                AdamasV2::SyntaxNodeKind::NumberLiteral,
                statement_membership_span(revision, elsif_body_start, elsif_body_start + 1),
                value: "0"
              )
              else_body_start = source.index("3\n", elsif_body_start).not_nil!.to_i64
              else_body = builder.append(
                AdamasV2::SyntaxNodeKind::NumberLiteral,
                statement_membership_span(revision, else_body_start, else_body_start + 1),
                value: "3"
              )
              control = statement_membership_if_elsif_chain(
                builder,
                revision,
                source,
                condition,
                assignment,
                elsif_condition,
                elsif_body,
                else_body
              )
              call_start = source.index("consume").not_nil!.to_i64
              call_end = source.index(")\n", call_start).not_nil!.to_i64 + 1
              builder.append(
                AdamasV2::SyntaxNodeKind::Call,
                statement_membership_span(revision, call_start, call_end),
                name: "consume",
                children: [control],
                call_form: AdamasV2::CallForm::ParenthesizedDirect,
                name_span: statement_membership_span(revision, call_start, call_start + "consume".bytesize.to_i64)
              )
            when "call-plain-if-body"
              condition_start = source.index("true").not_nil!.to_i64
              condition = builder.append(
                AdamasV2::SyntaxNodeKind::BoolLiteral,
                statement_membership_span(revision, condition_start, condition_start + "true".bytesize.to_i64),
                value: "true"
              )
              assignment = statement_membership_assignment(builder, revision, source)
              control = statement_membership_if(builder, revision, source, condition, assignment)
              call_start = source.index("consume").not_nil!.to_i64
              call_end = source.index(")\n", call_start).not_nil!.to_i64 + 1
              builder.append(
                AdamasV2::SyntaxNodeKind::Call,
                statement_membership_span(revision, call_start, call_end),
                name: "consume",
                children: [control],
                call_form: AdamasV2::CallForm::ParenthesizedDirect,
                name_span: statement_membership_span(revision, call_start, call_start + "consume".bytesize.to_i64)
              )
            else
              raise "unknown statement-membership fixture role: #{role}"
            end

  root = statement_membership_method_root(builder, revision, source, content)
  nodes = builder.nodes_snapshot
  multi_assignment = nodes.find(&.kind.multi_assign?).not_nil!.ref
  {revision, nodes, root, multi_assignment}
end

private def statement_membership_parsed_tree(
  source : String,
  label : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::SyntaxTree)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("statement-membership-integrity", "mem://statement-membership/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  raise ArgumentError.new("statement-membership source did not parse completely") unless result.status == AdamasV2::ParseStatus::Complete
  {revision, result.tree.not_nil!}
end

private def statement_membership_rebuild_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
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
    node.is_struct,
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

module AdamasV2
  class StatementMembershipIntegrityProbe
    def self.direct_statement?(
      revision : SourceRevision,
      nodes : Array(SyntaxNode),
      root : NodeRef,
      target : NodeRef,
    ) : Bool
      # Keep this independent of generic SyntaxTree shape rejection: first
      # authenticate each MultiAssign's own target/RHS punctuation and source.
      MultiAssignmentSourceValidator.new(revision, nodes).validate!

      parent_index = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |parent, parent_index_value|
        parent.children.each do |child|
          child_index = child.index.to_i32
          raise ArgumentError.new("fixture is not a complete postorder arena") unless child.owner == root.owner && child_index < parent_index_value
          raise ArgumentError.new("fixture gives one node multiple parents") unless parent_index[child_index] == -1
          parent_index[child_index] = parent_index_value.to_i32
        end
      end
      raise ArgumentError.new("fixture root must close the complete arena") unless root.index == nodes.size - 1
      (0...nodes.size - 1).each do |index|
        raise ArgumentError.new("fixture contains a clipped or unreachable arena node") unless parent_index[index] >= 0
      end

      source_index = IfChainSourceIndex.new(revision)
      sealed_if_members = IfChainOwnershipValidator.new(revision, nodes, source_index).validate_ownership!
      prefix_loop_validator = PrefixLoopSourceShapeValidator.new(
        revision,
        SyntaxSourceLayout.new(revision),
        nodes,
        source_index
      )
      exception_handler_owner = ExceptionHandlerOwnershipValidator.new(
        revision,
        nodes,
        root,
        ExceptionHandlerSourceIndex.new(revision)
      )
      exception_handler_owner.validate_ownership!(parent_index)
      StatementMembershipIndex.new(
        revision,
        nodes,
        root,
        parent_index,
        sealed_if_members,
        prefix_loop_validator,
        exception_handler_owner
      ).direct_statement?(target)
    end
  end
end

describe "multi-assignment direct statement membership" do
  it "does not promote a source-authentic Call argument to a statement" do
    source = "def run\n  consume(a, b = 1, 2)\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "call-argument", "call-argument")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false
  end

  it "does not promote an If condition to a statement" do
    source = "def run\n  if a, b = 1, 2\n    0\n  end\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "if-condition", "if-condition")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false
  end

  it "does not promote a typed initializer value to a statement" do
    source = "def run\n  value : Int32 = a, b = 1, 2\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "typed-initializer", "typed-initializer")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false
  end

  it "does not promote a TupleLiteral element to a statement" do
    source = "def run\n  {a, b = 1, 2}\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "tuple-element", "tuple-element")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false
  end

  it "keeps a complete Proc body behind its lexical ownership fence" do
    source = "def run\n  proc { if true\n    a, b = 1, 2\n  end }\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "proc-fence", "proc-fence")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false
  end

  it "admits the branch statement of an authenticated If in a Call argument" do
    source = "def run\n  consume(if true\n    a, b = 1, 2\n  elsif false\n    0\n  else\n    3\n  end)\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "call-if-body", "call-if-body")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_true
  end

  it "admits the branch statement of a plain prefix If in a Call argument" do
    source = "def run\n  consume(if true\n    a, b = 1, 2\n  end)\nend\n"
    revision, nodes, root, assignment = statement_membership_fixture(source, "call-plain-if-body", "call-plain-if-body")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_true
  end

  it "admits source-owned MethodSelfReceiver bodies without admitting forged receiver corridors" do
    source = "class ReceiverMethodMembershipProbe\n  def self.run\n    a, b = 1, 2\n  end\nend\n"
    revision, nodes, root, assignment = statement_membership_receiver_method_fixture(source, "receiver-method", "self")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_true

    wrong_receiver = "class ReceiverMethodMembershipProbe\n  def nope.run\n    a, b = 1, 2\n  end\nend\n"
    revision, nodes, root, assignment = statement_membership_receiver_method_fixture(wrong_receiver, "receiver-spelling-graft", "nope")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false

    wrong_separator = "class ReceiverMethodMembershipProbe\n  def self:run\n    a, b = 1, 2\n  end\nend\n"
    revision, nodes, root, assignment = statement_membership_receiver_method_fixture(wrong_separator, "receiver-separator-graft", "self")
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, nodes, root, assignment).should be_false
  end

  it "admits direct and nested statements through a private self-method declaration route" do
    source = "class ReceiverMethodMembershipProbe\n  private def self.run(flag : Bool)\n    left, right = 1, 2\n    if flag\n      nested_left, nested_right = 3, 4\n    end\n    0\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("statement-membership-integrity", "mem://statement-membership/private-receiver-method", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    tree.nodes.any? do |node|
      node.kind.visibility_modifier? && node.children == [method.ref] && node.visibility.try(&.private?) == true
    end.should be_true

    assignments = tree.nodes.select(&.kind.multi_assign?)
    assignments.size.should eq(2)
    assignments.each do |assignment|
      AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(
        revision,
        tree.nodes,
        tree.root,
        assignment.ref
      ).should be_true
    end
  end

  it "admits direct Case arm statements without promoting value-position wrappers or expressions" do
    direct_source = "def run(flag : Bool)\n  case flag\n  when true\n    left, right = 1, 2\n  else\n    third, fourth = 3, 4\n  end\nend\n"
    revision, tree = statement_membership_parsed_tree(direct_source, "direct-case-membership")
    direct_case = tree.nodes.find(&.kind.case?).not_nil!
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, tree.nodes, tree.root, direct_case.ref).should be_true

    assignments = tree.nodes.select(&.kind.multi_assign?)
    assignments.size.should eq(2)
    assignments.each do |assignment|
      AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, tree.nodes, tree.root, assignment.ref).should be_true
    end

    tree.nodes.select do |node|
      node.kind.when_arm? || node.kind.when_header? || node.kind.when_body? || node.kind.else_arm?
    end.each do |wrapper|
      AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, tree.nodes, tree.root, wrapper.ref).should be_false
    end
    subject = tree.resolve(direct_case.children.first)
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, tree.nodes, tree.root, subject.ref).should be_false

    value_source = "def run(flag : Bool)\n  value = case flag\n  when true\n    left, right = 1, 2\n  else\n    third, fourth = 3, 4\n  end\nend\n"
    value_revision, value_tree = statement_membership_parsed_tree(value_source, "value-case-membership")
    value_case = value_tree.nodes.find(&.kind.case?).not_nil!
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(value_revision, value_tree.nodes, value_tree.root, value_case.ref).should be_false
    value_assignments = value_tree.nodes.select(&.kind.multi_assign?)
    value_assignments.size.should eq(2)
    value_assignments.each do |assignment|
      AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(value_revision, value_tree.nodes, value_tree.root, assignment.ref).should be_true
    end
  end

  it "admits a nested control body in a WhenHeader without promoting its expression" do
    source = <<-SOURCE
      class HeaderControlProbe
        def self.run(flag : Bool)
          case flag
          when if flag
            header_left, header_right = header_left, header_right
            true
          else
            false
          end
            arm_left, arm_right = arm_left, arm_right
          else
            0
          end
        end
      end
      SOURCE
    revision, tree = statement_membership_parsed_tree(source, "case-header-control-membership")
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    when_arm = tree.resolve(case_node.children[1])
    header = tree.resolve(when_arm.children.first)
    header_control = tree.resolve(header.children.first)
    header_control.kind.if?.should be_true
    AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, tree.nodes, tree.root, header_control.ref).should be_false

    assignments = tree.nodes.select(&.kind.multi_assign?).sort_by(&.span.start_byte)
    assignments.size.should eq(2)
    assignments.each do |assignment|
      AdamasV2::StatementMembershipIntegrityProbe.direct_statement?(revision, tree.nodes, tree.root, assignment.ref).should be_true
    end
  end

  it "rejects malformed Case arm wrappers and source ownership through SyntaxTree construction" do
    source = "def run(flag : Bool)\n  case flag\n  when true\n    left, right = 1, 2\n  else\n    third, fourth = 3, 4\n  end\nend\n"
    revision, tree = statement_membership_parsed_tree(source, "forged-case-ownership")
    when_body = tree.nodes.find(&.kind.when_body?).not_nil!

    malformed_wrapper_nodes = tree.nodes
    malformed_wrapper_nodes[when_body.ref.index.to_i32] = statement_membership_rebuild_node(
      when_body,
      AdamasV2::SyntaxNodeKind::Expressions,
      when_body.span,
      when_body.children
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, malformed_wrapper_nodes)
    end

    malformed_source_nodes = tree.nodes
    mismatched_span = AdamasV2::SourceSpan.new(revision, when_body.span.start_byte, when_body.span.end_byte - 1)
    malformed_source_nodes[when_body.ref.index.to_i32] = statement_membership_rebuild_node(
      when_body,
      when_body.kind,
      mismatched_span,
      when_body.children
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, malformed_source_nodes)
    end

    else_arm = tree.nodes.find(&.kind.else_arm?).not_nil!
    first_assignment = tree.nodes.find(&.kind.multi_assign?).not_nil!
    multiply_owned_nodes = tree.nodes
    multiply_owned_nodes[else_arm.ref.index.to_i32] = statement_membership_rebuild_node(
      else_arm,
      else_arm.kind,
      else_arm.span,
      [first_assignment.ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, multiply_owned_nodes)
    end
  end
end
