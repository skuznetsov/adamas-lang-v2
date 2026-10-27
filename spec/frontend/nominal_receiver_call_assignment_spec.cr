require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def nominal_receiver_call_assignment_parse(
  source : String,
  label : String,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "nominal-receiver-call-assignment",
      "mem://nominal-receiver-call-assignment/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nominal_receiver_call_assignment_text(
  tree : AdamasV2::SyntaxTree,
  span : AdamasV2::SourceSpan,
) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nominal_receiver_call_assignment_node(
  tree : AdamasV2::SyntaxTree,
  target_name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.assign? && node.children.size == 2 &&
      tree.resolve(node.children.first).name == target_name
  end.not_nil!
end

private def nominal_receiver_call_assignment_assert_source_owned_call(
  source : String,
  label : String,
  scope_kind : String,
  target_name : String,
  owner_name : String,
  method_name : String,
  argument_name : String,
  parameter_name : String,
) : Nil
  result = nominal_receiver_call_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  tree = result.tree.not_nil!
  root = tree.resolve(tree.root)
  root.kind.to_s.should eq(scope_kind == "module" ? "ModuleDef" : "ClassDef")
  root.is_struct.should eq(scope_kind == "struct")

  expected_proc = "->(#{parameter_name} : Int32) { #{parameter_name} }"
  expected_call = "#{owner_name}.#{method_name}(#{argument_name}: #{expected_proc})"
  expected_assignment = "#{target_name} = #{expected_call}"
  assignment = nominal_receiver_call_assignment_node(tree, target_name)
  assignment.kind.assign?.should be_true
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children.first)
  target.kind.var?.should be_true
  target.name.should eq(target_name)

  assignment_start = source.index(expected_assignment).not_nil!.to_i64
  assignment.span.start_byte.should eq(assignment_start)
  assignment.span.end_byte.should eq(assignment_start + expected_assignment.bytesize.to_i64)
  nominal_receiver_call_assignment_text(tree, assignment.span).should eq(expected_assignment)

  call = tree.resolve(assignment.children.last)
  call.kind.call?.should be_true
  call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  call.name.should eq(method_name)
  call.children.size.should eq(2)
  call.span.start_byte.should eq(assignment_start + target_name.bytesize.to_i64 + " = ".bytesize.to_i64)
  call.span.end_byte.should eq(call.span.start_byte + expected_call.bytesize.to_i64)
  nominal_receiver_call_assignment_text(tree, call.span).should eq(expected_call)

  receiver = tree.resolve(call.children.first)
  receiver.kind.path?.should be_true
  receiver.path_is_absolute.should be_false
  receiver.children.size.should eq(1)
  receiver.span.start_byte.should eq(call.span.start_byte)
  receiver.span.end_byte.should eq(call.span.start_byte + owner_name.bytesize.to_i64)
  nominal_receiver_call_assignment_text(tree, receiver.span).should eq(owner_name)
  segment = tree.resolve(receiver.children.first)
  segment.kind.to_s.should eq("PathSegment")
  segment.name.should eq(owner_name)
  segment.span.start_byte.should eq(receiver.span.start_byte)
  segment.span.end_byte.should eq(receiver.span.end_byte)
  nominal_receiver_call_assignment_text(tree, segment.span).should eq(owner_name)

  expected_name_start = call.span.start_byte + owner_name.bytesize.to_i64 + 1_i64
  name_span = call.name_span.not_nil!
  name_span.start_byte.should eq(expected_name_start)
  name_span.end_byte.should eq(expected_name_start + method_name.bytesize.to_i64)
  nominal_receiver_call_assignment_text(tree, name_span).should eq(method_name)

  named = tree.resolve(call.children.last)
  named.kind.named_argument?.should be_true
  named.name.should eq(argument_name)
  named.children.size.should eq(1)
  tree.named_call_argument_member?(named.ref).should be_true
  named_start = name_span.end_byte + 1_i64
  named_end = call.span.end_byte - 1_i64
  named.span.start_byte.should eq(named_start)
  named.span.end_byte.should eq(named_end)
  nominal_receiver_call_assignment_text(tree, named.span).should eq("#{argument_name}: #{expected_proc}")
  key_span = named.name_span.not_nil!
  key_span.start_byte.should eq(named_start)
  key_span.end_byte.should eq(named_start + argument_name.bytesize.to_i64)
  nominal_receiver_call_assignment_text(tree, key_span).should eq(argument_name)

  value = tree.resolve(named.children.first)
  value.kind.to_s.should eq("ProcLiteral")
  proc_start = key_span.end_byte + ": ".bytesize.to_i64
  value.span.start_byte.should eq(proc_start)
  value.span.end_byte.should eq(named_end)
  nominal_receiver_call_assignment_text(tree, value.span).should eq(expected_proc)
  proc_children = value.children.map { |ref| tree.resolve(ref) }
  proc_children.map(&.kind.to_s).should eq([
    "ProcLiteralArrow",
    "ProcLiteralParameter",
    "ProcLiteralBody",
  ])
  parameter = proc_children[1]
  parameter.name.should eq(parameter_name)
  parameter.children.size.should eq(1)
  type = tree.resolve(parameter.children.first)
  type.kind.path?.should be_true
  nominal_receiver_call_assignment_text(tree, type.span).should eq("Int32")
  body = proc_children.last
  nominal_receiver_call_assignment_text(tree, body.span).should eq("{ #{parameter_name} }")
  body.children.size.should eq(1)
  body_value = tree.resolve(body.children.first)
  body_value.kind.var?.should be_true
  body_value.name.should eq(parameter_name)
  nominal_receiver_call_assignment_text(tree, body_value.span).should eq(parameter_name)
end

private def nominal_receiver_call_assignment_expect_unsupported(
  source : String,
  label : String,
) : AdamasV2::ParseResult
  result = nominal_receiver_call_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  result
end

private def nominal_receiver_call_assignment_expect_invalid(
  source : String,
  label : String,
  code : AdamasV2::ParseIssueCode,
  message : String,
) : AdamasV2::ParseResult
  result = nominal_receiver_call_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  issue = result.issue.not_nil!
  issue.code.should eq(code), label
  issue.message.should eq(message), label
  result
end

private def nominal_receiver_call_assignment_assert_named_proc_shape(
  source : String,
  label : String,
  owner_name : String?,
  call_name : String,
  expected_call : String,
  parent_kind : AdamasV2::SyntaxNodeKind?,
) : Nil
  result = nominal_receiver_call_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  tree.nodes.each { |node| node.span.validate_for!(result.revision) }

  call = tree.nodes.find do |node|
    node.kind.call? && node.name == call_name &&
      nominal_receiver_call_assignment_text(tree, node.span) == expected_call
  end.not_nil!
  call.call_form.should eq(owner_name ? AdamasV2::CallForm::ReceiverParenthesized : AdamasV2::CallForm::ParenthesizedDirect)
  call.span.validate_for!(result.revision)
  nominal_receiver_call_assignment_text(tree, call.span).should eq(expected_call)
  call.name_span.should_not be_nil
  nominal_receiver_call_assignment_text(tree, call.name_span.not_nil!).should eq(call_name)

  parent = tree.nodes.find { |node| node.children.includes?(call.ref) }
  if parent_kind
    parent.not_nil!.kind.should eq(parent_kind)
  else
    parent.should be_nil
    call.ref.should eq(tree.root)
  end
  if owner_name
    call.children.size.should eq(2)
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    receiver.path_is_absolute.should be_false
    receiver.children.size.should eq(1)
    nominal_receiver_call_assignment_text(tree, receiver.span).should eq(owner_name)
  else
    call.children.size.should eq(1)
  end

  named = tree.resolve(call.children.last)
  named.kind.named_argument?.should be_true
  named.name.should eq("callback")
  tree.named_call_argument_member?(named.ref).should be_true
  named.name_span.should_not be_nil
  key_span = named.name_span.not_nil!
  nominal_receiver_call_assignment_text(tree, key_span).should eq("callback")
  named.span.validate_for!(result.revision)
  nominal_receiver_call_assignment_text(tree, named.span).should eq(
    "callback: ->(item : Int32) { item }"
  )

  proc = tree.resolve(named.children.first)
  proc.kind.to_s.should eq("ProcLiteral")
  proc.span.validate_for!(result.revision)
  nominal_receiver_call_assignment_text(tree, proc.span).should eq("->(item : Int32) { item }")
  proc_children = proc.children.map { |ref| tree.resolve(ref) }
  proc_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
  parameter = proc_children[1]
  parameter.name.should eq("item")
  parameter.children.size.should eq(1)
  type = tree.resolve(parameter.children.first)
  type.kind.path?.should be_true
  nominal_receiver_call_assignment_text(tree, type.span).should eq("Int32")
  body = proc_children.last
  body.children.size.should eq(1)
  body_value = tree.resolve(body.children.first)
  body_value.kind.var?.should be_true
  body_value.name.should eq("item")
  nominal_receiver_call_assignment_text(tree, body_value.span).should eq("item")
end

describe "Path receiver calls on nominal local-assignment RHS" do
  it "admits source-owned named typed callbacks across class, struct, and module scopes" do
    cases = [
      {
        "module",
        "module NominalFactoryAssignmentProbe\n  result = Factory.build(callback: ->(item : Int32) { item })\nend\n",
        "result",
        "Factory",
        "build",
        "callback",
        "item",
      },
      {
        "class",
        "class NominalBuilderAssignmentProbe\n  configured = Builder.create(handler: ->(value : Int32) { value })\nend\n",
        "configured",
        "Builder",
        "create",
        "handler",
        "value",
      },
      {
        "struct",
        "struct NominalCacheAssignmentProbe\n  configured = Cache.fetch(on_miss: ->(key : Int32) { key })\nend\n",
        "configured",
        "Cache",
        "fetch",
        "on_miss",
        "key",
      },
    ]

    cases.each_with_index do |entry, index|
      nominal_receiver_call_assignment_assert_source_owned_call(
        entry[1],
        "scope-#{index}",
        entry[0],
        entry[2],
        entry[3],
        entry[4],
        entry[5],
        entry[6]
      )
    end
  end

  it "preserves existing implicit and ParenthesizedDirect assignment RHS calls" do
    source = <<-CRYSTAL
      module ExistingNominalCallAssignmentControls
        direct_result = make(1)
        implicit_result = fetch_value
      end
      CRYSTAL
    result = nominal_receiver_call_assignment_parse(source, "existing-call-forms")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    direct = tree.resolve(nominal_receiver_call_assignment_node(tree, "direct_result").children.last)
    direct.kind.call?.should be_true
    direct.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    direct.name.should eq("make")

    implicit = tree.resolve(nominal_receiver_call_assignment_node(tree, "implicit_result").children.last)
    implicit.kind.call?.should be_true
    implicit.call_form.should eq(AdamasV2::CallForm::Implicit)
    implicit.name.should eq("fetch_value")
  end

  it "admits a direct positional ProcLiteral on the Path receiver assignment RHS" do
    source = <<-CRYSTAL
      module PositionalProcReceiverAssignmentProbe
        result = Factory.build(->(item : Int32) { item })
      end
      CRYSTAL
    result = nominal_receiver_call_assignment_parse(source, "positional-proc-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = nominal_receiver_call_assignment_node(tree, "result")
    value = tree.resolve(assignment.children.last)
    value.kind.call?.should be_true
    value.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    value.children.size.should eq(2)
    receiver = tree.resolve(value.children.first)
    receiver.kind.path?.should be_true
    proc = tree.resolve(value.children.last)
    proc.kind.to_s.should eq("ProcLiteral")
    nominal_receiver_call_assignment_text(tree, assignment.span).should eq(
      "result = Factory.build(->(item : Int32) { item })"
    )
  end

  it "preserves the existing method-body direct positional ProcLiteral owner" do
    source = <<-CRYSTAL
      class ExistingPositionalProcOwnerProbe
        def run
          Factory.build(->(item : Int32) { item })
        end
      end
      CRYSTAL
    result = nominal_receiver_call_assignment_parse(source, "existing-method-body-positional-proc")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "build" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    call.children.size.should eq(2)
    tree.resolve(call.children.first).kind.path?.should be_true
    tree.resolve(call.children.last).kind.to_s.should eq("ProcLiteral")
  end

  it "preserves named ProcLiteral source ownership in root, method, assignment, and nested-call parents" do
    receiver_method = "Factory.build(callback: ->(item : Int32) { item })"
    nominal_receiver_call_assignment_assert_named_proc_shape(
      "class NamedProcReceiverMethodBodyProbe\n  def run\n    #{receiver_method}\n  end\nend\n",
      "method-body receiver call", "Factory", "build", receiver_method,
      AdamasV2::SyntaxNodeKind::MethodBody
    )

    direct_method = "build(callback: ->(item : Int32) { item })"
    nominal_receiver_call_assignment_assert_named_proc_shape(
      "class NamedProcDirectMethodBodyProbe\n  def run\n    #{direct_method}\n  end\nend\n",
      "method-body direct call", nil, "build", direct_method,
      AdamasV2::SyntaxNodeKind::MethodBody
    )

    assigned_call = "Factory.build(callback: ->(item : Int32) { item })"
    nominal_receiver_call_assignment_assert_named_proc_shape(
      "class MethodLocalNamedProcReceiverGuard\n  def run\n    result = #{assigned_call}\n  end\nend\n",
      "method-local assignment", "Factory", "build", assigned_call,
      AdamasV2::SyntaxNodeKind::Assign
    )

    nested_call = "Builder.build(callback: ->(item : Int32) { item })"
    source = "module NestedNamedProcReceiverGuard\n  result = Factory.wrap(config: #{nested_call})\nend\n"
    nominal_receiver_call_assignment_assert_named_proc_shape(
      source, "nested named call", "Builder", "build", nested_call,
      AdamasV2::SyntaxNodeKind::NamedArgument
    )
    result = nominal_receiver_call_assignment_parse(source, "nested-named-call-shell")
    tree = result.tree.not_nil!
    assignment = nominal_receiver_call_assignment_node(tree, "result")
    outer_call = tree.resolve(assignment.children.last)
    outer_call.kind.call?.should be_true
    outer_call.name.should eq("wrap")
    outer_call.children.size.should eq(2)
    outer_named = tree.resolve(outer_call.children.last)
    outer_named.kind.named_argument?.should be_true
    outer_named.name.should eq("config")
    outer_named.children.size.should eq(1)
    tree.resolve(outer_named.children.first).name.should eq("build")
  end

  it "admits a source-owned named ProcLiteral argument in a top-level receiver call" do
    receiver_call = "Factory.build(callback: ->(item : Int32) { item })"
    nominal_receiver_call_assignment_assert_named_proc_shape(
      "#{receiver_call}\n",
      "top-level-named-receiver-argument", "Factory", "build", receiver_call,
      nil
    )
  end

  it "admits an initialized variable receiver in a nominal assignment" do
    source = "module VariableReceiverAssignmentProbe\n  receiver = obtain_receiver()\n  result = receiver.build()\nend\n"
    result = nominal_receiver_call_assignment_parse(source, "variable-receiver-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.module_def?.should be_true

    assignment = nominal_receiver_call_assignment_node(tree, "result")
    assignment.kind.assign?.should be_true
    call = tree.resolve(assignment.children.last)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("build")
    receiver = tree.resolve(call.children.first)
    receiver.kind.var?.should be_true
    receiver.name.should eq("receiver")
    nominal_receiver_call_assignment_text(tree, receiver.span).should eq("receiver")
  end

  it "admits an attached block beside a named ProcLiteral receiver argument" do
    source = "module ReceiverCallAttachedBlockProbe\n  result = Factory.build(callback: ->(item : Int32) { item }) { 1 }\nend\n"
    result = nominal_receiver_call_assignment_parse(source, "receiver-call-named-proc-with-block")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    assignment = nominal_receiver_call_assignment_node(tree, "result")
    assignment.kind.assign?.should be_true
    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.call_with_block?.should be_true
    call_with_block.children.size.should eq(2)
    nominal_receiver_call_assignment_text(tree, call_with_block.span).should eq(
      "Factory.build(callback: ->(item : Int32) { item }) { 1 }"
    )

    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("build")
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    nominal_receiver_call_assignment_text(tree, receiver.span).should eq("Factory")

    named = tree.resolve(call.children.last)
    named.kind.named_argument?.should be_true
    named.name.should eq("callback")
    tree.named_call_argument_member?(named.ref).should be_true
    nominal_receiver_call_assignment_text(tree, named.span).should eq(
      "callback: ->(item : Int32) { item }"
    )

    proc_literal = tree.resolve(named.children.first)
    proc_literal.kind.to_s.should eq("ProcLiteral")
    proc_children = proc_literal.children.map { |ref| tree.resolve(ref) }
    proc_children.map(&.kind.to_s).should eq([
      "ProcLiteralArrow",
      "ProcLiteralParameter",
      "ProcLiteralBody",
    ])
    proc_body = proc_children.last
    nominal_receiver_call_assignment_text(tree, proc_body.span).should eq("{ item }")
    proc_body_value = tree.resolve(proc_body.children.first)
    proc_body_value.kind.var?.should be_true
    proc_body_value.name.should eq("item")

    attached_block = tree.resolve(call_with_block.children.last)
    attached_block.kind.block?.should be_true
    attached_block.ref.should_not eq(proc_body.ref)
    nominal_receiver_call_assignment_text(tree, attached_block.span).should eq("{ 1 }")
    attached_value = tree.resolve(attached_block.children.first)
    attached_value.kind.number_literal?.should be_true
    attached_value.value.should eq("1")
  end

  it "keeps a Proc body outside the ordinary receiver corridor when unsupported" do
    source = "module ReceiverCallUnsupportedProcBodyProbe\n  result = Factory.build(callback: ->(item : Int32) { ->byte_code })\nend\n"
    nominal_receiver_call_assignment_expect_unsupported(source, "unsupported-proc-body")
  end

  it "keeps a Path receiver expression statement on its existing invalid-assignment route" do
    nominal_receiver_call_assignment_expect_invalid(
      "module ReceiverCallExpressionStatementProbe\n  Factory.build()\nend\n",
      "receiver expression statement",
      AdamasV2::ParseIssueCode::InvalidAssignmentTarget,
      "nominal constant assignment requires '='"
    )
  end

  it "rejects a receiver span borrowed from a same-spelling argument path inside the call" do
    source = <<-CRYSTAL
      class BorrowedReceiverSpanProbe
        def run
          Factory.build(->(item : Factory) { item })
        end
      end
      CRYSTAL
    result = nominal_receiver_call_assignment_parse(source, "borrowed-receiver-span-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "build" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    segment = tree.resolve(receiver.children.first)
    segment.kind.to_s.should eq("PathSegment")

    identity_tree = SyntaxTreeMutationHelpers.rebase_reachable(tree, "identity-rebased-receiver-span") { |node| node }
    identity_call = identity_tree.nodes.find do |node|
      node.kind.call? && node.name == "build" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    identity_call.span.start_byte.should eq(call.span.start_byte)
    identity_call.span.end_byte.should eq(call.span.end_byte)
    identity_call.name_span.should eq(call.name_span)
    nominal_receiver_call_assignment_text(identity_tree, identity_call.span).should eq("Factory.build(->(item : Factory) { item })")
    identity_receiver = identity_tree.resolve(identity_call.children.first)
    identity_receiver.kind.path?.should be_true
    identity_receiver.span.start_byte.should eq(call.span.start_byte)
    identity_receiver.span.end_byte.should eq(call.span.start_byte + "Factory".bytesize.to_i64)

    receiver_start = receiver.span.start_byte
    borrowed_start = source.index("Factory", receiver_start.to_i + "Factory".bytesize).not_nil!.to_i64
    borrowed_end = borrowed_start + "Factory".bytesize.to_i64
    borrowed_start.should be >= call.span.start_byte
    borrowed_end.should be <= call.span.end_byte
    borrowed_start.should_not eq(receiver.span.start_byte)
    nominal_receiver_call_assignment_text(tree, receiver.span).should eq("Factory")
    nominal_receiver_call_assignment_text(tree, AdamasV2::SourceSpan.new(tree.revision, borrowed_start, borrowed_end)).should eq("Factory")
    borrowed_span = AdamasV2::SourceSpan.new(tree.revision, borrowed_start, borrowed_end)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "borrowed-receiver-span") do |node|
        if node.ref == receiver.ref || node.ref == segment.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            borrowed_span,
            node.name,
            node.value,
            node.children,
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
        else
          node
        end
      end
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "rejects a call name span borrowed from a same-spelling proc parameter" do
    source = <<-CRYSTAL
      class BorrowedCallNameSpanProbe
        def run
          Factory.build(->(build : Int32) { build })
        end
      end
      CRYSTAL
    result = nominal_receiver_call_assignment_parse(source, "borrowed-call-name-span-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "build" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    authored_name_span = call.name_span.not_nil!

    identity_tree = SyntaxTreeMutationHelpers.rebase_reachable(tree, "identity-rebased-call-name-span") { |node| node }
    identity_call = identity_tree.nodes.find do |node|
      node.kind.call? && node.name == "build" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    identity_call.span.should eq(call.span)
    identity_call.name_span.should eq(authored_name_span)
    nominal_receiver_call_assignment_text(identity_tree, identity_call.span).should eq("Factory.build(->(build : Int32) { build })")

    parameter = tree.nodes.find do |node|
      node.kind.to_s == "ProcLiteralParameter" && node.name == "build"
    end.not_nil!
    parameter_name_span = parameter.name_span.not_nil!
    borrowed_start = parameter_name_span.start_byte
    borrowed_end = parameter_name_span.end_byte
    borrowed_start.should be >= call.span.start_byte
    borrowed_end.should be <= call.span.end_byte
    borrowed_start.should_not eq(authored_name_span.start_byte)
    nominal_receiver_call_assignment_text(tree, authored_name_span).should eq("build")
    nominal_receiver_call_assignment_text(tree, parameter_name_span).should eq("build")
    borrowed_span = AdamasV2::SourceSpan.new(tree.revision, borrowed_start, borrowed_end)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "borrowed-call-name-span") do |node|
        if node.ref == call.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            node.name,
            node.value,
            node.children,
            node.call_form,
            borrowed_span,
            node.path_is_absolute,
            node.is_struct,
            node.is_abstract,
            node.visibility,
            node.end_span,
            node.integer_literal,
            node.block_parameters,
            node.header_span
          )
        else
          node
        end
      end
    end
    error.message.should eq("Call form or arity does not match the bounded grammar")
  end
end
