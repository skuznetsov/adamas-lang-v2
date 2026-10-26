require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def nominal_command_call_parse(source : String) : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new(
    "nominal-command-call-spec",
    "mem://nominal-command-call-spec",
    "root"
  )
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def nominal_command_call_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def nominal_command_call_named(tree : AdamasV2::SyntaxTree, name : String) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.name == name }.not_nil!
end

describe "command calls in nominal bodies" do
  it "admits a bare command call with an instance-variable argument" do
    source = "class Holder\n  def_hash @hash\n  emit_value @value\nend\n"
    result = nominal_command_call_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    body.children.size.should eq(2)
    { {"def_hash", "@hash"}, {"emit_value", "@value"} }.each_with_index do |(name, argument_name), index|
      call = tree.resolve(body.children[index])
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      call.name.should eq(name)
      call.children.size.should eq(1)
      argument = tree.resolve(call.children.first)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
      argument.name.should eq(argument_name)
      nominal_command_call_text(tree, call).should eq("#{name} #{argument_name}")
      nominal_command_call_text(tree, argument).should eq(argument_name)
      name_span = call.name_span.not_nil!
      String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq(name)
    end
  end

  it "replays ordinary and typed local bindings into command-call arguments" do
    source = <<-CR
      class Holder
        local_value = 1
        typed_value : Int32 = 2
        emit_value local_value
        emit_value typed_value
      end
      CR
    result = nominal_command_call_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    body.children.size.should eq(4)
    calls = body.children[2..].map { |ref| tree.resolve(ref) }
    calls.map(&.name).should eq(["emit_value", "emit_value"])
    calls.map(&.call_form).should eq([AdamasV2::CallForm::ImplicitArguments, AdamasV2::CallForm::ImplicitArguments])
    calls.map { |call| tree.resolve(call.children.first) }.each_with_index do |argument, index|
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      argument.name.should eq(index == 0 ? "local_value" : "typed_value")
      nominal_command_call_text(tree, argument).should eq(argument.name)
    end
  end

  it "keeps nested command calls in ordinary command arguments" do
    source = "class Holder\n  local = 1\n  emit_value wrap local, inner @hash\nend\n"
    result = nominal_command_call_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = nominal_command_call_named(tree, "emit_value")
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(1)
    wrap = tree.resolve(call.children.first)
    wrap.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    wrap.name.should eq("wrap")
    wrap.children.size.should eq(2)
    wrap_argument = tree.resolve(wrap.children[0])
    wrap_argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    wrap_argument.name.should eq("local")
    inner = tree.resolve(wrap.children[1])
    inner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    inner.name.should eq("inner")
    inner_argument = tree.resolve(inner.children.first)
    inner_argument.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    inner_argument.name.should eq("@hash")
    nominal_command_call_text(tree, wrap).should eq("wrap local, inner @hash")
  end

  it "keeps parenthesized calls as separate composed command arguments" do
    source = "class Holder\n  local = 1\n  emit_value wrap(local), inner(local), 3\nend\n"
    result = nominal_command_call_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = nominal_command_call_named(tree, "emit_value")
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(3)
    { {0, "wrap"}, {1, "inner"} }.each do |index, name|
      nested = tree.resolve(call.children[index])
      nested.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      nested.name.should eq(name)
      nested.children.size.should eq(1)
      argument = tree.resolve(nested.children.first)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      argument.name.should eq("local")
    end
    value = tree.resolve(call.children[2])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("3")
  end

  it "preserves typed-local argument roles without publishing a fresh binding" do
    source = "class Holder\n  local = 1\n  emit_value local : typeof(local)\nend\n"
    result = nominal_command_call_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    call = nominal_command_call_named(tree, "emit_value")
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(1)
    declaration = tree.resolve(call.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypedLocalDeclaration)
    declaration.children.size.should eq(2)
    nominal_command_call_text(tree, declaration).should eq("local : typeof(local)")
    target = tree.resolve(declaration.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("local")
    typeof_node = tree.resolve(declaration.children[1])
    typeof_node.kind.type_of?.should be_true
    typeof_node.children.size.should eq(1)
    typeof_local = tree.resolve(typeof_node.children.first)
    typeof_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    typeof_local.name.should eq("local")
    nominal_command_call_text(tree, typeof_local).should eq("local")

    fresh_source = "class Holder\n  emit_value fresh : typeof(fresh)\n  consume fresh\nend\n"
    fresh_result = nominal_command_call_parse(fresh_source)
    fresh_result.status.should eq(AdamasV2::ParseStatus::Complete), fresh_result.issue.try(&.message)
    fresh_tree = fresh_result.tree.not_nil!
    consume = nominal_command_call_named(fresh_tree, "consume")
    consume.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    consume.children.size.should eq(1)
    fresh_read = fresh_tree.resolve(consume.children.first)
    fresh_read.kind.call?.should be_true
    fresh_read.call_form.should eq(AdamasV2::CallForm::Implicit)
    fresh_read.name.should eq("fresh")

    bound_fresh = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(fresh_tree, "nominal-command-fresh-argument-read") do |node|
        if node.ref == fresh_read.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Var,
            node.span,
            node.name,
            nil,
            Array(AdamasV2::NodeRef).new
          )
        else
          node
        end
      end
    end
    bound_fresh.message.not_nil!.should contain("unbound local")
  end

  it "keeps trailing-comma command forms outside this slice" do
    trailing_comma = nominal_command_call_parse("class Holder\n  emit_value @hash,\nend\n")
    trailing_comma.status.should eq(AdamasV2::ParseStatus::Unsupported)
    trailing_comma.tree.should be_nil
    trailing_comma.root.should be_nil
  end

  it "replays command arguments against nominal local bindings" do
    source = "class Holder\n  local = 1\n  emit_value local\n  emit_value missing_name\nend\n"
    result = nominal_command_call_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    local_argument = tree.nodes.find do |node|
      node.kind.var? && node.name == "local" && node.span.start_byte > source.index("emit_value local").not_nil!.to_i64
    end.not_nil!
    missing_argument = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "missing_name"
    end.not_nil!

    bound_name_as_call = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "nominal-command-bound-name-call") do |node|
        if node.ref == local_argument.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Call,
            node.span,
            node.name,
            nil,
            Array(AdamasV2::NodeRef).new,
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    bound_name_as_call.message.not_nil!.should contain("bound local")

    unbound_name_as_var = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "nominal-command-unbound-name-var") do |node|
        if node.ref == missing_argument.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Var,
            node.span,
            node.name,
            nil,
            [] of AdamasV2::NodeRef
          )
        else
          node
        end
      end
    end
    unbound_name_as_var.message.not_nil!.should contain("unbound local")
  end
end
