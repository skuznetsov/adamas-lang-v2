require "../spec_helper"

private def proc_body_named_call_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-body-named-call", "mem://proc-body-named-call/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_body_named_call_text(
  tree : AdamasV2::SyntaxTree,
  span : AdamasV2::SourceSpan,
) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def proc_body_named_call_clone(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  path_is_absolute : Bool = node.path_is_absolute,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    name_span,
    path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

module AdamasV2
  def self.proc_body_named_call_validate_owner(
    tree : SyntaxTree,
    nodes : Array(SyntaxNode),
  ) : Nil
    parent_index = Array(Int32).new(nodes.size, -1)
    nodes.each_with_index do |parent, parent_slot|
      parent.children.each do |child|
        parent_index[child.index.to_i32] = parent_slot.to_i32
      end
    end
    NamedCallArgumentsOwnerValidator.new(
      tree.revision,
      nodes,
      tree.root,
      NamedCallArgumentsSourceIndex.new(tree.revision, nodes)
    ).validate_ownership!(parent_index)
  end
end

private def proc_body_named_call_expect_unsupported(source : String) : AdamasV2::ParseResult
  result = proc_body_named_call_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result
end

describe "source-owned named calls in typed Proc bodies" do
  it "preserves the admitted module callback with a plain bound-parameter body" do
    source = <<-CR
      module ProcBodyNamedCallPlainProbe
        result = Factory.build(callback: ->(option : Int32) { option })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.module_def?.should be_true
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)
    value = tree.resolve(body.children.first)
    value.kind.var?.should be_true
    value.name.should eq("option")
    proc_body_named_call_text(tree, value.span).should eq("option")
  end

  it "admits a source-owned receiver named call and nested named-call value" do
    source = <<-CR
      module ProcBodyNamedCallNestedValueProbe
        result = Factory.build(callback: ->(option : Int32) {
          Configure.run(config: Options.new(limit: option), label: "checked")
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    proc_body_named_call_text(tree, call.span).should eq(
      "Configure.run(config: Options.new(limit: option), label: \"checked\")"
    )
    proc_body_named_call_text(tree, call.name_span.not_nil!).should eq("run")
    call.children.size.should eq(3)
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    proc_body_named_call_text(tree, receiver.span).should eq("Configure")

    outer_arguments = call.children.skip(1).map { |ref| tree.resolve(ref) }
    outer_arguments.map(&.kind.to_s).should eq(["NamedArgument", "NamedArgument"])
    outer_arguments.map(&.name).should eq(["config", "label"])
    outer_arguments.each do |argument|
      argument.children.size.should eq(1)
      tree.named_call_argument_member?(argument.ref).should be_true
      key_span = argument.name_span.not_nil!
      proc_body_named_call_text(tree, key_span).should eq(argument.name)
      argument.span.start_byte.should eq(key_span.start_byte)
      argument.span.end_byte.should eq(tree.resolve(argument.children.first).span.end_byte)
    end

    nested_call = tree.resolve(outer_arguments.first.children.first)
    nested_call.kind.call?.should be_true
    nested_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    proc_body_named_call_text(tree, nested_call.span).should eq("Options.new(limit: option)")
    nested_call.children.size.should eq(2)
    nested_argument = tree.resolve(nested_call.children.last)
    nested_argument.kind.named_argument?.should be_true
    nested_argument.name.should eq("limit")
    tree.named_call_argument_member?(nested_argument.ref).should be_true
    nested_value = tree.resolve(nested_argument.children.first)
    nested_value.kind.var?.should be_true
    nested_value.name.should eq("option")
    proc_body_named_call_text(tree, nested_value.span).should eq("option")
  end

  it "admits a named constructor call in the receiver slot of a named call" do
    source = <<-CR
      module ProcBodyNamedCallReceiverProbe
        result = Factory.build(callback: ->(option : Int32) {
          Options.new(limit: option).run(value: option)
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    proc_body_named_call_text(tree, call.span).should eq("Options.new(limit: option).run(value: option)")

    receiver = tree.resolve(call.children.first)
    receiver.kind.call?.should be_true
    receiver.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    proc_body_named_call_text(tree, receiver.span).should eq("Options.new(limit: option)")
    argument = tree.resolve(receiver.children.last)
    argument.kind.named_argument?.should be_true
    argument.name.should eq("limit")
    tree.named_call_argument_member?(argument.ref).should be_true
  end

  it "rejects forged absolute Path metadata and source-owned absolute Proc calls" do
    relative_source = <<-CR
      module ProcBodyNamedCallAbsolutePathProbe
        result = Factory.build(callback: ->(option : Int32) {
          Configure.run(value: option)
        })
      end
    CR
    result = proc_body_named_call_parse(relative_source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "run" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    receiver.path_is_absolute.should be_false

    # Source spelling remains relative; only the AST metadata is forged.
    forged_receiver = proc_body_named_call_clone(receiver, path_is_absolute: true)
    forged_nodes = tree.nodes.map { |node| node.ref == receiver.ref ? forged_receiver : node }
    expect_raises(
      ArgumentError,
      "Path requires ordered source-owned segments and valid absolute-path metadata"
    ) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end

    absolute_source = relative_source.sub("Configure.run", "::Configure.run")
    proc_body_named_call_expect_unsupported(absolute_source)
  end

  it "replays a Proc-local binding when a later named-call value reads it" do
    source = <<-CR
      module ProcBodyNamedCallLocalProbe
        result = Factory.build(callback: ->(seed : Int32) {
          local = seed
          configure(value: local)
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(2)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    assignment_target = tree.resolve(assignment.children.first)
    assignment_target.kind.var?.should be_true
    assignment_target.name.should eq("local")
    call = tree.resolve(body.children.last)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    argument = tree.resolve(call.children.last)
    argument.kind.named_argument?.should be_true
    argument.name.should eq("value")
    value = tree.resolve(argument.children.first)
    value.kind.var?.should be_true
    value.name.should eq("local")
    proc_body_named_call_text(tree, value.span).should eq("local")
  end

  it "retains self-initialization rejection in the admitted module callback route" do
    source = <<-CR
      module ProcBodyNamedCallSelfInitializationProbe
        result = Factory.build(callback: ->(seed : Int32) { fresh = fresh })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "rejects a named-call value that reads its assignment target during initialization" do
    source = <<-CR
      module ProcBodyNamedCallNamedSelfInitializationProbe
        result = Factory.build(callback: ->(seed : Int32) {
          fresh = configure(value: fresh)
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "keeps Proc-body call and named-argument source ownership independent of tree ancestry" do
    source = <<-CR
      module ProcBodyNamedCallMutationProbe
        result = Factory.build(callback: ->(option : Int32) {
          Configure.run(config: 1, label: 2)
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "run" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    arguments = call.children.skip(1).map { |ref| tree.resolve(ref) }
    arguments.map(&.name).should eq(["config", "label"])

    # Moving a real key below the receiver Path preserves one parent for the
    # NamedArgument but removes its direct Call slot. Exercise the source owner
    # directly so generic tree-shape rejection cannot be the signal.
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    moved_argument = arguments.first
    moved_receiver = proc_body_named_call_clone(receiver, [moved_argument.ref])
    remaining_call = proc_body_named_call_clone(call, [call.children.first, arguments.last.ref])
    moved_nodes = tree.nodes.map do |node|
      if node.ref == receiver.ref
        moved_receiver
      elsif node.ref == call.ref
        remaining_call
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2.proc_body_named_call_validate_owner(tree, moved_nodes)
    end

    # Reordering direct named children leaves the parent map intact, but must
    # fail the byte scanner's source-order reconciliation.
    reordered_call = proc_body_named_call_clone(call, [call.children.first, arguments.last.ref, arguments.first.ref])
    reordered_nodes = tree.nodes.map { |node| node.ref == call.ref ? reordered_call : node }
    expect_raises(ArgumentError) do
      AdamasV2.proc_body_named_call_validate_owner(tree, reordered_nodes)
    end

    # A span borrowed from a sibling key is not source ownership for this key,
    # even though both names are present in the same admitted Proc body.
    wrong_key = proc_body_named_call_clone(arguments.first, name_span: arguments.last.name_span)
    wrong_key_nodes = tree.nodes.map { |node| node.ref == arguments.first.ref ? wrong_key : node }
    expect_raises(ArgumentError) do
      AdamasV2.proc_body_named_call_validate_owner(tree, wrong_key_nodes)
    end
  end

  it "admits a nested Proc as the value of a body named argument" do
    source = <<-CR
      module ProcBodyNamedCallNestedProcProbe
        result = Factory.build(callback: ->(option : Int32) {
          Configure.run(handler: ->(inner : Int32) { inner })
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.module_def?.should be_true
    outer_call = tree.nodes.find { |node| node.kind.call? && node.name == "build" }.not_nil!
    outer_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    outer_call.children.size.should eq(2)
    outer_call_text = proc_body_named_call_text(tree, outer_call.span)
    outer_call_text.starts_with?("Factory.build(callback: ->(option : Int32) {").should be_true
    outer_call_text.ends_with?("})").should be_true

    factory = tree.resolve(outer_call.children.first)
    factory.kind.path?.should be_true
    proc_body_named_call_text(tree, factory.span).should eq("Factory")
    callback_argument = tree.resolve(outer_call.children.last)
    callback_argument.kind.named_argument?.should be_true
    callback_argument.name.should eq("callback")
    tree.named_call_argument_member?(callback_argument.ref).should be_true
    proc_body_named_call_text(tree, callback_argument.name_span.not_nil!).should eq("callback")
    outer_proc = tree.resolve(callback_argument.children.first)
    outer_proc.kind.proc_literal?.should be_true
    outer_parameter = tree.resolve(outer_proc.children[1])
    outer_parameter.name.should eq("option")
    outer_body = tree.resolve(outer_proc.children.last)
    inner_call = tree.resolve(outer_body.children.first)
    inner_call.kind.call?.should be_true
    inner_call.name.should eq("run")
    inner_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    inner_call.children.size.should eq(2)
    proc_body_named_call_text(tree, inner_call.span).should eq("Configure.run(handler: ->(inner : Int32) { inner })")

    configure = tree.resolve(inner_call.children.first)
    configure.kind.path?.should be_true
    proc_body_named_call_text(tree, configure.span).should eq("Configure")
    handler_argument = tree.resolve(inner_call.children.last)
    handler_argument.kind.named_argument?.should be_true
    handler_argument.name.should eq("handler")
    tree.named_call_argument_member?(handler_argument.ref).should be_true
    proc_body_named_call_text(tree, handler_argument.name_span.not_nil!).should eq("handler")
    inner_proc = tree.resolve(handler_argument.children.first)
    inner_proc.kind.proc_literal?.should be_true
    proc_body_named_call_text(tree, inner_proc.span).should eq("->(inner : Int32) { inner }")
    inner_parameter = tree.resolve(inner_proc.children[1])
    inner_parameter.kind.proc_literal_parameter?.should be_true
    inner_parameter.name.should eq("inner")
    inner_body = tree.resolve(inner_proc.children.last)
    inner_value = tree.resolve(inner_body.children.first)
    inner_value.kind.var?.should be_true
    inner_value.name.should eq("inner")
    proc_body_named_call_text(tree, inner_value.span).should eq("inner")
  end

  it "composes named calls through prefix If and Unless Proc-body branches" do
    baseline_source = <<-CR
      module ProcBodyNamedCallConditionalBaseline
        result = Factory.build(callback: ->(flag : Bool, option : Int32) {
          consume(value: option)
        })
      end
    CR
    baseline = proc_body_named_call_parse(baseline_source)
    baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)

    source = <<-CR
      module ProcBodyNamedCallConditionalProbe
        result = Factory.build(callback: ->(flag : Bool, option : Int32) {
          if flag
            consume(value: option, mode: 1)
          else
            fallback(value: option)
          end
          unless flag
            report(value: option)
          end
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(2)
    body.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::If,
      AdamasV2::SyntaxNodeKind::Unless,
    ])

    {"consume" => ["value", "mode"], "fallback" => ["value"], "report" => ["value"]}.each do |name, expected_keys|
      call = tree.nodes.find { |node| node.kind.call? && node.name == name }.not_nil!
      proc_body_named_call_text(tree, call.span).starts_with?(name).should be_true
      arguments = call.children.map { |ref| tree.resolve(ref) }
      arguments.map(&.name).should eq(expected_keys)
      arguments.each do |argument|
        argument.kind.named_argument?.should be_true
        tree.named_call_argument_member?(argument.ref).should be_true
        key = argument.name_span.not_nil!
        proc_body_named_call_text(tree, key).should eq(argument.name)
      end
    end
  end

  it "composes named-call RHS values in assignments inside Proc control branches" do
    baseline_source = <<-CR
      module ProcBodyNamedCallAssignedBaseline
        result = Factory.build(callback: ->(flag : Bool, option : Int32) {
          local = configure(value: option)
        })
      end
    CR
    baseline = proc_body_named_call_parse(baseline_source)
    baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)

    source = <<-CR
      module ProcBodyNamedCallAssignedProbe
        result = Factory.build(callback: ->(flag : Bool, option : Int32) {
          if flag
            local = configure(value: option, mode: 1)
          else
            local = fallback(value: option)
          end
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(1)
    conditional = tree.resolve(body.children.first)
    conditional.kind.if?.should be_true
    conditional.end_span.should_not be_nil

    assignments = tree.nodes.select(&.kind.assign?)
    branch_assignments = assignments.select do |assignment|
      target = tree.resolve(assignment.children.first)
      target.kind.var? && target.name == "local"
    end
    branch_assignments.size.should eq(2)
    branch_assignments.each do |assignment|
      target = tree.resolve(assignment.children.first)
      value = tree.resolve(assignment.children.last)
      target.children.should be_empty
      proc_body_named_call_text(tree, target.span).should eq("local")
      value.kind.call?.should be_true
      argument = tree.resolve(value.children.first)
      argument.kind.named_argument?.should be_true
      argument.name.should eq("value")
      tree.named_call_argument_member?(argument.ref).should be_true
      read = tree.resolve(argument.children.first)
      read.kind.var?.should be_true
      read.name.should eq("option")
      proc_body_named_call_text(tree, read.span).should eq("option")
    end
  end

  it "composes a named call inside an array element in a Proc body" do
    source = <<-CR
      module ProcBodyNamedCallArrayProbe
        result = Factory.build(callback: ->(option : Int32) {
          [configure(value: option)]
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(1)
    array = tree.resolve(body.children.first)
    array.kind.nonempty_array_literal?.should be_true
    proc_body_named_call_text(tree, array.span).should eq("[configure(value: option)]")
    array.children.size.should eq(1)
    call = tree.resolve(array.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("configure")
    proc_body_named_call_text(tree, call.span).should eq("configure(value: option)")
    call.children.size.should eq(1)
    argument = tree.resolve(call.children.first)
    argument.kind.named_argument?.should be_true
    argument.name.should eq("value")
    tree.named_call_argument_member?(argument.ref).should be_true
    proc_body_named_call_text(tree, argument.name_span.not_nil!).should eq("value")
    value = tree.resolve(argument.children.first)
    value.kind.var?.should be_true
    value.name.should eq("option")
    proc_body_named_call_text(tree, value.span).should eq("option")
  end

  it "composes named calls through do/end callback bodies in a Proc" do
    source = <<-CR
      module ProcBodyNamedCallDoBlockProbe
        result = Factory.build(callback: ->(option : Int32, values : Array(Int32)) {
          Configure.run(value: option) do |outer_item|
            consume(value: outer_item)
          end
          values.each do |inner_item|
            consume(value: inner_item)
          end
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(2)
    wrappers = body.children.map { |ref| tree.resolve(ref) }
    wrappers.each do |wrapper|
      wrapper.kind.call_with_block?.should be_true
      call = tree.resolve(wrapper.children[0])
      block = tree.resolve(wrapper.children[1])
      call.kind.call?.should be_true
      block.kind.block?.should be_true
      proc_body_named_call_text(tree, wrapper.span).should end_with("end")
      block.block_parameters.size.should eq(1)
      parameter = block.block_parameters.first
      proc_body_named_call_text(tree, parameter.name_span.not_nil!).should eq(parameter.name)

      block.children.size.should eq(1)
      nested_call = tree.resolve(block.children.first)
      nested_call.kind.call?.should be_true
      nested_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      nested_call.name.should eq("consume")
      argument = tree.resolve(nested_call.children.first)
      argument.kind.named_argument?.should be_true
      argument.name.should eq("value")
      tree.named_call_argument_member?(argument.ref).should be_true
      value = tree.resolve(argument.children.first)
      value.kind.var?.should be_true
      value.name.should eq(parameter.name)
      proc_body_named_call_text(tree, value.span).should eq(parameter.name)
    end

    direct_wrapper = wrappers.first
    direct_call = tree.resolve(direct_wrapper.children.first)
    direct_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    proc_body_named_call_text(tree, direct_call.span).should eq("Configure.run(value: option)")
    direct_argument = tree.resolve(direct_call.children.last)
    direct_argument.kind.named_argument?.should be_true
    direct_argument.name.should eq("value")
    tree.named_call_argument_member?(direct_argument.ref).should be_true
    direct_value = tree.resolve(direct_argument.children.first)
    direct_value.kind.var?.should be_true
    direct_value.name.should eq("option")
    proc_body_named_call_text(tree, direct_value.span).should eq("option")

    positional_wrapper = wrappers.last
    positional_call = tree.resolve(positional_wrapper.children.first)
    positional_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    proc_body_named_call_text(tree, positional_call.span).should eq("values.each")
    positional_receiver = tree.resolve(positional_call.children.first)
    positional_receiver.kind.var?.should be_true
    positional_receiver.name.should eq("values")
    proc_body_named_call_text(tree, positional_receiver.span).should eq("values")
  end

  it "admits a named call with a brace block inside a Proc body" do
    source = <<-CR
      module ProcBodyNamedCallAttachedBlockGuard
        result = Factory.build(callback: ->(option : Int32) {
          Configure.run(value: option) { option }
        })
      end
    CR
    result = proc_body_named_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)

    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    proc_body_named_call_text(tree, wrapper.span).should eq("Configure.run(value: option) { option }")

    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("run")
    proc_body_named_call_text(tree, call.span).should eq("Configure.run(value: option)")
    call.children.size.should eq(2)

    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    proc_body_named_call_text(tree, receiver.span).should eq("Configure")
    named = tree.resolve(call.children.last)
    named.kind.named_argument?.should be_true
    named.name.should eq("value")
    tree.named_call_argument_member?(named.ref).should be_true
    proc_body_named_call_text(tree, named.name_span.not_nil!).should eq("value")
    value = tree.resolve(named.children.first)
    value.kind.var?.should be_true
    value.name.should eq("option")
    proc_body_named_call_text(tree, value.span).should eq("option")

    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    body_read = tree.resolve(block.children.first)
    body_read.kind.var?.should be_true
    body_read.name.should eq("option")
    proc_body_named_call_text(tree, body_read.span).should eq("option")
  end
end
