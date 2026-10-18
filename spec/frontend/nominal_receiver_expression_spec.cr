require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def nominal_receiver_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "nominal-receiver-expression",
      "mem://nominal-receiver-expression/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nominal_receiver_expression_source(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def nominal_receiver_expression_expect_unsupported(source : String, label : String) : AdamasV2::ParseResult
  result = nominal_receiver_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.root.should be_nil, label
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  result
end

describe "ordinary nominal-body receiver expressions" do
  it "admits the CLI-shaped nested bound receiver call with authentic Path arguments" do
    source = <<-CRYSTAL
      module NominalCliReceiverExpression
        command = Factory.new()
        exit(command.run(ARGV, STDOUT, STDERR))
      end
      CRYSTAL
    result = nominal_receiver_expression_parse(source, "cli-shaped-bound-receiver")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.module_def?.should be_true

    run_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "run" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    nominal_receiver_expression_source(tree, run_call).should eq("command.run(ARGV, STDOUT, STDERR)")
    run_call.children.size.should eq(4)

    receiver = tree.resolve(run_call.children.first)
    receiver.kind.var?.should be_true
    receiver.name.should eq("command")
    nominal_receiver_expression_source(tree, receiver).should eq("command")
    receiver.span.start_byte.should eq(source.index("command.run").not_nil!.to_i64)

    ["ARGV", "STDOUT", "STDERR"].each_with_index do |name, index|
      path = tree.resolve(run_call.children[index + 1])
      path.kind.path?.should be_true
      path.path_is_absolute.should be_false
      nominal_receiver_expression_source(tree, path).should eq(name)
      path.children.size.should eq(1)
      segment = tree.resolve(path.children.first)
      segment.kind.path_segment?.should be_true
      segment.name.should eq(name)
      nominal_receiver_expression_source(tree, segment).should eq(name)
    end
  end

  it "recurses through parenthesized and implicit receiver calls" do
    source = <<-CRYSTAL
      module NestedReceiverCallForms
        first = factory().run(ARGV)
        second = factory.run(ARGV)
      end
      CRYSTAL
    result = nominal_receiver_expression_parse(source, "nested-call-receivers")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    run_calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "run" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end
    run_calls.size.should eq(2)
    run_calls.each do |call|
      receiver = tree.resolve(call.children.first)
      receiver.kind.call?.should be_true
      receiver.call_form.try do |form|
        form.in?(AdamasV2::CallForm::ParenthesizedDirect, AdamasV2::CallForm::Implicit)
      end.should eq(true)
    end
  end

  it "keeps bound reassignment and fresh self-initialization classification" do
    reassignment = nominal_receiver_expression_parse(
      "module ReceiverReassignment\n  command = Factory.new()\n  command = command.run(ARGV)\nend\n",
      "bound-receiver-reassignment"
    )
    reassignment.status.should eq(AdamasV2::ParseStatus::Complete), reassignment.issue.try(&.message)

    fresh = nominal_receiver_expression_parse(
      "module ReceiverSelfInitialization\n  command = command.run(ARGV)\nend\n",
      "receiver-self-initialization"
    )
    fresh.status.should eq(AdamasV2::ParseStatus::Rejected)
    fresh.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    fresh.tree.should be_nil
    fresh.root.should be_nil
  end

  it "keeps absolute Paths, named Procs, and attached blocks outside recursive ordinary walking" do
    nominal_receiver_expression_expect_unsupported(
      "module AbsoluteReceiverPathGuard\n  exit(::ARGV)\nend\n",
      "absolute-path-argument-on-recursive-walk"
    )

    nominal_receiver_expression_expect_unsupported(
      "module NestedNamedProcGuard\n  exit(Factory.build(callback: ->(item : Int32) { item }))\nend\n",
      "nested-named-proc-owner"
    )

    cases = [
      {
        "variable-receiver-named-proc-owner",
        "module VariableReceiverNamedProcGuard\n  receiver = obtain_receiver()\n  result = receiver.build(callback: ->(item : Int32) { item })\nend\n",
      },
      {
        "variable-receiver-attached-block",
        "module VariableReceiverAttachedBlockGuard\n  receiver = obtain_receiver()\n  result = receiver.build() { 1 }\nend\n",
      },
    ]
    cases.each do |label, source|
      nominal_receiver_expression_expect_unsupported(source, label)
    end
  end

  it "rejects a same-span implicit Call forged from a bound receiver Var" do
    source = <<-CRYSTAL
      module BoundReceiverMutation
        command = Factory.new()
        exit(command.run(ARGV))
      end
      CRYSTAL
    result = nominal_receiver_expression_parse(source, "bound-receiver-mutation-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    receiver_start = source.index("command.run").not_nil!.to_i64

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "bound-receiver-var-to-call") do |node|
        if node.kind.var? && node.name == "command" && node.span.start_byte == receiver_start
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Call,
            node.span,
            node.name,
            nil,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("implicit Call for bound local command must be a Var")
  end

  it "rejects an absolute-path marker forged onto a relative Path" do
    source = <<-CRYSTAL
      module RelativePathMutation
        command = Factory.new()
        exit(command.run(ARGV))
      end
      CRYSTAL
    result = nominal_receiver_expression_parse(source, "relative-path-mutation-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    identity = SyntaxTreeMutationHelpers.rebase_reachable(tree, "identity-rebased-relative-path") { |node| node }
    identity.resolve(identity.root).kind.module_def?.should be_true

    argv_start = source.index("ARGV").not_nil!.to_i64
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-absolute-relative-path") do |node|
        if node.kind.path? && node.span.start_byte == argv_start
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            node.name,
            node.value,
            node.children,
            node.call_form,
            node.name_span,
            true,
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
    error.message.not_nil!.should eq("Path requires ordered source-owned segments and valid absolute-path metadata")
  end
end
