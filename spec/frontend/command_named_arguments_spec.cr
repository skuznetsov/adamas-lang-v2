require "../spec_helper"

private def command_named_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("command-named-arguments-spec", "mem://command-named-arguments/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def command_named_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def command_named_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
  form : AdamasV2::CallForm,
) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.name == name && node.call_form == form }.not_nil!
end

private def command_named_child(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  name : String,
) : AdamasV2::SyntaxNode
  call.children.map { |ref| tree.resolve(ref) }
    .find { |node| node.kind.to_s == "NamedArgument" && node.name == name }.not_nil!
end

private def command_named_assert_owner(
  tree : AdamasV2::SyntaxTree,
  named : AdamasV2::SyntaxNode,
  call : AdamasV2::SyntaxNode,
) : Nil
  call.children.should contain(named.ref)
  tree.named_call_argument_member?(named.ref).should be_true
  tree.nodes.count { |node| node.kind.call? && node.children.includes?(named.ref) }.should eq(1)
end

private def command_named_shape(source : String, label : String) : String
  result = command_named_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
  command_named_shape(result.tree.not_nil!, result.root.not_nil!)
end

private def command_named_shape(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : String
  node = tree.resolve(ref)
  label = node.name || node.value || node.kind.to_s
  return label if node.children.empty?
  "#{label}(#{node.children.map { |child| command_named_shape(tree, child) }.join(" ")})"
end

private def command_named_tree(revision : AdamasV2::SourceRevision, rows) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(revision, "command-named-forged")
  nodes = rows.map_with_index do |(node, span, children), index|
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, index.to_i64), node.kind, span, node.name, node.value,
      children.map { |child| AdamasV2::NodeRef.new(arena, child.to_i64) }, node.call_form, node.name_span,
      false, false, false, nil, node.end_span, nil, node.block_parameters, node.header_span
    )
  end.to_a
  AdamasV2::SyntaxTree.new(revision, arena, nodes.last.ref, nodes)
end

describe "command-call named arguments" do
  it "preserves direct and receiver command argument order and named source spans" do
    source = <<-CRYSTAL
      class CommandNamedArgumentsProbe
        def direct(data : Int32)
          encode data, # the next entry remains on this call
            pad: true
        end

        def receiver(encoder, data : Int32)
          encoder.encode data, mode: true
        end

        def named_only
          encode pad: true
        end
      end
      CRYSTAL
    result = command_named_parse(source, "ordered-command-suffix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    direct = command_named_call(tree, "encode", AdamasV2::CallForm::ImplicitArguments)
    direct.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "NamedArgument"])
    direct_named = command_named_child(tree, direct, "pad")
    command_named_assert_owner(tree, direct_named, direct)
    command_named_text(result, direct_named.span).should eq("pad: true")
    command_named_text(result, direct_named.name_span.not_nil!).should eq("pad")

    receiver = command_named_call(tree, "encode", AdamasV2::CallForm::ReceiverCommandArguments)
    receiver.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "Var", "NamedArgument"])
    receiver_named = command_named_child(tree, receiver, "mode")
    command_named_assert_owner(tree, receiver_named, receiver)
    tree.resolve(receiver.children.first).kind.var?.should be_true

    named_only = tree.nodes.find do |node|
      node.kind.call? && node.name == "encode" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.children.size == 1 && tree.resolve(node.children.first).kind.to_s == "NamedArgument"
    end.not_nil!
    command_named_text(result, named_only.span).should eq("encode pad: true")
    command_named_child(tree, named_only, "pad").name.should eq("pad")
  end

  it "keeps a binary positional expression and its named suffix on one command call" do
    source = <<-CRYSTAL
      class CommandNamedCompoundProbe
        def binary(data)
          encode data + 1, pad: true
        end
      end
      CRYSTAL
    result = command_named_parse(source, "binary-command-prefix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    binary_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "encode" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        command_named_text(result, node.span).starts_with?("encode data + 1")
    end.not_nil!
    binary_call.children.size.should eq(2)
    command_named_text(result, tree.resolve(binary_call.children.first).span).should eq("data + 1")
    binary_named = command_named_child(tree, binary_call, "pad")
    command_named_assert_owner(tree, binary_named, binary_call)
    command_named_text(result, binary_named.span).should eq("pad: true")
  end

  it "keeps a type-declaration positional argument and its named suffix on one call" do
    source = <<-CRYSTAL
      class CommandNamedTypeDeclarationProbe
        def typed(data)
          encode data : Int32, pad: true
        end
      end
      CRYSTAL
    result = command_named_parse(source, "typed-command-prefix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    typed_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "encode" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        command_named_text(result, node.span).starts_with?("encode data : Int32")
    end.not_nil!
    typed_call.children.size.should eq(2)
    command_named_text(result, tree.resolve(typed_call.children.first).span).should eq("data : Int32")
    typed_named = command_named_child(tree, typed_call, "pad")
    command_named_assert_owner(tree, typed_named, typed_call)
    command_named_text(result, typed_named.span).should eq("pad: true")
  end

  it "keeps final block arguments and attached blocks in their measured slots" do
    source = <<-CRYSTAL
      class CommandNamedBlockProbe
        def direct(data)
          encode data, pad: true do |byte|
            byte
          end
        end

        def explicit(data, handler)
          encode data, pad: true, &handler
        end

        def shorthand(data)
          encode data, pad: true, &.to_s
        end

        def receiver_do(encoder, data)
          encoder.encode data, pad: true do |byte|
            byte
          end
        end

        def receiver_brace(encoder, data)
          encoder.encode data, pad: true { |byte| byte }
        end

        def parenthesized_value_brace
          outer pad: (true) { |item| item }
        end

        def parenthesized_value_empty_brace
          outer pad: (true) {}
        end
      end
      CRYSTAL
    result = command_named_parse(source, "command-block-slots")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    block_call = command_named_call(tree, "encode", AdamasV2::CallForm::ImplicitArguments)
    block_wrappers = tree.nodes.select do |node|
      node.kind.to_s == "CallWithBlock" && node.children.size == 2 && node.children.first == block_call.ref
    end
    block_wrapper = block_wrappers.first
    block_wrapper.children.size.should eq(2)
    block = tree.resolve(block_wrapper.children[1])
    block.kind.block?.should be_true
    command_named_assert_owner(tree, command_named_child(tree, block_call, "pad"), block_call)

    explicit = tree.nodes.find do |node|
      node.kind.call? && node.name == "encode" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.children.any? { |ref| tree.resolve(ref).kind.block_argument? }
    end.not_nil!
    explicit.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "NamedArgument", "BlockArgument"])

    shorthand = tree.nodes.find do |node|
      node.kind.call? && node.name == "encode" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.children.any? { |ref| tree.resolve(ref).kind.shorthand_block? }
    end.not_nil!
    shorthand.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "NamedArgument", "ShorthandBlock"])

    receiver_do = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" && node.children.size == 2 &&
        command_named_text(result, tree.resolve(node.children[1]).span).starts_with?("do") &&
        tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == "encode" &&
        tree.resolve(node.children.first).call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    receiver_do_call = tree.resolve(receiver_do.children.first)
    receiver_do_call.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "Var", "NamedArgument"])
    tree.resolve(receiver_do.children[1]).kind.block?.should be_true
    command_named_assert_owner(tree, command_named_child(tree, receiver_do_call, "pad"), receiver_do_call)

    receiver_brace = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" &&
        node.children.size == 2 &&
        command_named_text(result, node.span).includes?("{ |byte|") &&
        tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == "encode" &&
        tree.resolve(node.children.first).call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    receiver_brace_call = tree.resolve(receiver_brace.children.first)
    receiver_brace_call.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "Var", "NamedArgument"])
    command_named_assert_owner(tree, command_named_child(tree, receiver_brace_call, "pad"), receiver_brace_call)

    parenthesized_value_brace = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" && node.children.size == 2 &&
        command_named_text(result, node.span).includes?("outer pad: (true) {")
    end.not_nil!
    parenthesized_value_call = tree.resolve(parenthesized_value_brace.children.first)
    parenthesized_value_call.name.should eq("outer")
    parenthesized_value_named = command_named_child(tree, parenthesized_value_call, "pad")
    command_named_assert_owner(tree, parenthesized_value_named, parenthesized_value_call)
    tree.resolve(parenthesized_value_named.children.first).kind.to_s.should eq("ExpressionsParen")
    tree.resolve(parenthesized_value_brace.children[1]).kind.block?.should be_true

    parenthesized_empty_wrapper = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" && node.children.size == 2 &&
        command_named_text(result, node.span).ends_with?("outer pad: (true) {}")
    end.not_nil!
    parenthesized_empty_call = tree.resolve(parenthesized_empty_wrapper.children.first)
    parenthesized_empty_call.name.should eq("outer")
    parenthesized_empty_block = tree.resolve(parenthesized_empty_wrapper.children[1])
    parenthesized_empty_block.kind.block?.should be_true
    parenthesized_empty_block.children.should be_empty
  end

  it "assigns nested command commas and blocks to the call selected by Pin" do
    source = <<-CRYSTAL
      class CommandNamedNestingProbe
        def comma(data)
          outer prefix: inner data, pad: true
        end

        def comma_inner_do(data)
          outer prefix: inner data, pad: true do |item|
            item
          end
        end

        def named_value_do
          outer pad: inner do |item|
            item
          end
        end

        def named_value_brace
          outer pad: inner { |item| item }
        end

        def receiver_named_value_do(target)
          target.outer pad: inner do |item|
            item
          end
        end

        def receiver_named_value_brace(target)
          target.outer pad: inner { |item| item }
        end
      end
      CRYSTAL
    result = command_named_parse(source, "nested-command-ownership")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    inner = command_named_call(tree, "inner", AdamasV2::CallForm::ImplicitArguments)
    comma_named = command_named_child(tree, inner, "pad")
    command_named_assert_owner(tree, comma_named, inner)
    outer = command_named_call(tree, "outer", AdamasV2::CallForm::ImplicitArguments)
    command_named_child(tree, outer, "prefix").children.first.should eq(inner.ref)

    comma_inner_wrapper = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" && node.children.size == 2 &&
        command_named_text(result, tree.resolve(node.children[1]).span).starts_with?("do") &&
        tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == "inner"
    end.not_nil!
    comma_inner = tree.resolve(comma_inner_wrapper.children.first)
    comma_inner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    comma_inner.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "NamedArgument"])
    command_named_assert_owner(tree, command_named_child(tree, comma_inner, "pad"), comma_inner)
    comma_outer = tree.nodes.find do |node|
      node.kind.call? && node.name == "outer" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        command_named_text(result, node.span).includes?("outer prefix: inner data, pad: true do")
    end.not_nil!
    command_named_child(tree, comma_outer, "prefix").children.first.should eq(comma_inner_wrapper.ref)

    do_outer = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" &&
        node.children.size == 2 &&
        tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == "outer" &&
        command_named_text(result, tree.resolve(node.children[1]).span).starts_with?("do")
    end.not_nil!
    do_outer_block = tree.resolve(do_outer.children[1])
    do_outer_block.kind.block?.should be_true
    do_outer_call = tree.resolve(do_outer.children.first)
    do_named = command_named_child(tree, do_outer_call, "pad")
    command_named_assert_owner(tree, do_named, do_outer_call)
    command_named_text(result, do_outer_block.span).starts_with?("do").should be_true

    brace_inner_wrapper = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" &&
        tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == "inner" &&
        command_named_text(result, node.span).includes?("{")
    end.not_nil!
    brace_inner = tree.resolve(brace_inner_wrapper.children.first)
    brace_outer = tree.nodes.find do |node|
      node.kind.call? && node.name == "outer" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        command_named_text(result, node.span).includes?("inner {")
    end.not_nil!
    brace_named_value = command_named_child(tree, brace_outer, "pad")
    brace_named_value.children.first.should eq(brace_inner_wrapper.ref)
    brace_inner.name.should eq("inner")

    receiver_do_wrapper = tree.nodes.find do |node|
      node.kind.to_s == "CallWithBlock" && node.children.size == 2 &&
        command_named_text(result, tree.resolve(node.children[1]).span).starts_with?("do") &&
        tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == "outer" &&
        tree.resolve(node.children.first).call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    receiver_do_call = tree.resolve(receiver_do_wrapper.children.first)
    receiver_do_call.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "NamedArgument"])
    tree.resolve(receiver_do_wrapper.children[1]).kind.block?.should be_true
    receiver_do_named = command_named_child(tree, receiver_do_call, "pad")
    tree.resolve(receiver_do_named.children.first).name.should eq("inner")

    receiver_brace_outer = tree.nodes.find do |node|
      node.kind.call? && node.name == "outer" && node.call_form == AdamasV2::CallForm::ReceiverCommandArguments &&
        command_named_text(result, node.span).includes?("inner {")
    end.not_nil!
    receiver_brace_named = command_named_child(tree, receiver_brace_outer, "pad")
    receiver_brace_value = tree.resolve(receiver_brace_named.children.first)
    receiver_brace_value.kind.to_s.should eq("CallWithBlock")
    tree.resolve(receiver_brace_value.children.first).name.should eq("inner")
  end

  it "attaches a brace block to the call right before it in an argument" do
    {
      {"foo a: b { 1 }", "foo(a(CallWithBlock(b Block(1))))"},
      {"foo a: b + c { 1 }", "foo(a(+(b CallWithBlock(c Block(1)))))"},
      {"foo a: 1 + c { 1 }, d: 2", "foo(a(+(1 CallWithBlock(c Block(1)))) d(2))"},
      {"foo a: b { 1 } + 2", "foo(a(+(CallWithBlock(b Block(1)) 2)))"},
      {"foo a: b.c { 1 }", "foo(a(CallWithBlock(c(b) Block(1))))"},
      {"foo a: b(1) { 2 }", "foo(a(CallWithBlock(b(1) Block(2))))"},
      {"foo c { 1 }, d: 2", "foo(CallWithBlock(c Block(1)) d(2))"},
      {"foo a: 1 { 2 }", "CallWithBlock(foo(a(1)) Block(2))"},
      {"foo a: b + c { 1 } do\n  2\nend", "CallWithBlock(foo(a(+(b CallWithBlock(c Block(1))))) Block(2))"},
    }.each_with_index do |(source, expected), index|
      command_named_shape(source, "brace-owner-#{index}").should eq(expected), source
    end
  end

  it "reads braces after a local variable name as a call with a block" do
    {
      {"b = 1\nfoo a: b { 1 }", "Expressions(Assign(b 1) foo(a(CallWithBlock(b Block(1)))))"},
      {"c = 1\nfoo a: b + c { 1 }", "Expressions(Assign(c 1) foo(a(+(b CallWithBlock(c Block(1))))))"},
    }.each_with_index do |(source, expected), index|
      command_named_shape(source, "brace-after-local-#{index}").should eq(expected), source
    end
  end

  # Every expected shape below is the reading of pinned Crystal.
  it "gives a do block to the innermost command call without a receiver" do
    {
      {"f g 1 do\n  3\nend", "f(CallWithBlock(g(1) Block(3)))"},
      {"f a: g 1 do\n  3\nend", "f(a(CallWithBlock(g(1) Block(3))))"},
      {"f r.g 1 do\n  3\nend", "CallWithBlock(f(g(r 1)) Block(3))"},
      {"f g(1) do\n  3\nend", "CallWithBlock(f(g(1)) Block(3))"},
      {"f g do\n  3\nend", "CallWithBlock(f(g) Block(3))"},
      {"r.f g 1 do\n  3\nend", "f(r CallWithBlock(g(1) Block(3)))"},
      {"r.f s.g 1 do\n  3\nend", "CallWithBlock(f(r g(s 1)) Block(3))"},
      {"w(f 1, 2 do\n  3\nend, k: 4)", "w(CallWithBlock(f(1 2) Block(3)) k(4))"},
      {"w(f a: g 1 do\n  3\nend, k: 4)", "w(f(a(CallWithBlock(g(1) Block(3))) k(4)))"},
      {"while f 1 do\n  2\nend\n  3\nend", "While(CallWithBlock(f(1) Block(2)) 3)"},
      {"until r.f 1 do\n  2\nend\n  3\nend", "Until(CallWithBlock(f(r 1) Block(2)) 3)"},
    }.each_with_index do |(source, expected), index|
      command_named_shape(source, "do-owner-#{index}").should eq(expected), source
    end
  end

  it "rejects a tree that gives the do block to a nested call with a receiver" do
    source = "f r.g a do\n  b\nend"
    result = command_named_parse(source, "forged-do-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    nodes = result.tree.not_nil!.nodes
    receiver, argument, inner, outer, body, block, whole = nodes[0], nodes[1], nodes[2], nodes[3], nodes[4], nodes[5], nodes[6]
    {inner.name, outer.name, block.kind.block?, whole.kind.call_with_block?}.should eq({"g", "f", true, true})

    # The parsed tree passes when rebuilt node by node.
    command_named_tree(result.revision, {
      {receiver, receiver.span, [] of Int32}, {argument, argument.span, [] of Int32}, {inner, inner.span, [0, 1]},
      {outer, outer.span, [2]}, {body, body.span, [] of Int32}, {block, block.span, [4]}, {whole, whole.span, [3, 5]},
    }).nodes.size.should eq(7)

    inner_whole = AdamasV2::SourceSpan.new(result.revision, inner.span.start_byte, whole.span.end_byte)
    expect_raises(ArgumentError, "Call form or arity does not match the bounded grammar") do
      command_named_tree(result.revision, {
        {receiver, receiver.span, [] of Int32}, {argument, argument.span, [] of Int32}, {inner, inner.span, [0, 1]},
        {body, body.span, [] of Int32}, {block, block.span, [3]}, {whole, inner_whole, [2, 4]},
        {outer, whole.span, [5]},
      })
    end

    # The same arrangement is the right one when the nested call has no receiver.
    plain = command_named_parse("f g a do\n  b\nend", "forged-do-owner-plain")
    plain.status.should eq(AdamasV2::ParseStatus::Complete), plain.issue.try(&.message)
    nodes = plain.tree.not_nil!.nodes
    argument, inner, body, block, whole, outer = nodes[0], nodes[1], nodes[2], nodes[3], nodes[4], nodes[5]
    command_named_tree(plain.revision, {
      {argument, argument.span, [] of Int32}, {inner, inner.span, [0]}, {body, body.span, [] of Int32},
      {block, block.span, [2]}, {whole, whole.span, [1, 3]}, {outer, outer.span, [4]},
    }).nodes.size.should eq(6)
  end

  it "leaves a do block after a shorthand call to that call" do
    result = command_named_parse("f g &.y do\n  3\nend", "do-after-shorthand")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    with_block = tree.nodes.select(&.kind.call_with_block?)
    with_block.map { |node| tree.resolve(node.children.first).name }.should eq(["y"])
  end

  it "refuses a block after a command Yield" do
    {
      {"def m\n  yield do\n  end\nend", AdamasV2::ParseStatus::Rejected},
      {"def m\n  x = yield { 3 }\nend", AdamasV2::ParseStatus::Unsupported},
      {"def m\n  f 1, yield 2 do\n  end\nend", AdamasV2::ParseStatus::Unsupported},
    }.each_with_index do |(source, status), index|
      result = command_named_parse(source, "yield-block-#{index}")
      result.status.should eq(status), "#{source.inspect}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
    end
  end

  it "gives the arguments after a comma to the nearest command call" do
    {
      {"w(k: 4, l: f 1, 2)", "w(k(4) l(f(1 2)))"},
      {"w(f 1, 2, k: 4)", "w(f(1 2 k(4)))"},
      {"f a: :s { 3 }", "CallWithBlock(f(a(s)) Block(3))"},
      {"f a: x.end { 3 }", "f(a(CallWithBlock(end(x) Block(3))))"},
      {"f r.end k: 1, l: 2", "f(end(r k(1) l(2)))"},
      {"f b: 1, c: of if 1", "If(1 f(b(1) c(of)) Nop)"},
      {"f -1, b: 2", "f(-1 b(2))"},
      {"w(x ? y -1 : 2, m: 3)", "w(Ternary(x y(-1) 2) m(3))"},
      {"x ? f y, a: 1: 2", "Ternary(x f(y a(1)) 2)"},
      {"x ? f A: 2", "Ternary(x f(Path(A)) 2)"},
      {"f x ? g k: 1 : 3, k: 3", "f(Ternary(x g(k(1)) 3) k(3))"},
    }.each_with_index do |(source, expected), index|
      command_named_shape(source, "comma-owner-#{index}").should eq(expected), source
    end
  end

  it "never silently misreads the forms it leaves out" do
    {
      "w(f a: self { 3 }, k: 4)",
      "f 1, yield g do\n  3\nend",
      "w(f 1, 2,)",
      "f \"a\": 1",
      "x ? f \"a\" : 2",
      "x = x { 3 }",
    }.each_with_index do |source, index|
      result = command_named_parse(source, "left-out-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{source}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
    end
  end

  it "ends the arguments before a postfix condition" do
    {
      {"foo a: 1 if x", "If(x foo(a(1)) Nop)"},
      {"foo b, a: c + 1 unless x", "Unless(x foo(b a(+(c 1))) Nop)"},
      {"foo a: b { 1 } if x", "If(x foo(a(CallWithBlock(b Block(1)))) Nop)"},
      {"foo a: 1 if bar b: 2", "If(bar(b(2)) foo(a(1)) Nop)"},
      {"foo a: b.if", "foo(a(if(b)))"},
    }.each_with_index do |(source, expected), index|
      command_named_shape(source, "postfix-#{index}").should eq(expected), source
    end
  end

  it "keeps a wrapping operator inside its argument" do
    {
      {"foo a: b &+ c", "foo(a(&+(b c)))"},
      {"foo a: b &- c do\n  1\nend", "CallWithBlock(foo(a(&-(b c))) Block(1))"},
      {"foo a &+ b, c: 1", "foo(&+(a b) c(1))"},
      {"foo a: b &+\n  c", "foo(a(&+(b c)))"},
      {"foo a: 1, b: c &- 2 &+ d", "foo(a(1) b(&+(&-(c 2) d)))"},
    }.each_with_index do |(source, expected), index|
      command_named_shape(source, "wrapping-#{index}").should eq(expected), source
    end
  end

  it "keeps malformed named suffixes tree-free syntax errors" do
    sources = {
      {"duplicate", "class BadCommandNamed\n def run\n  encode pad: true, pad: false\n end\nend\n", AdamasV2::ParseStatus::Unsupported},
      {"positional-after-named", "class BadCommandOrder\n def run\n  encode pad: true, 1\n end\nend\n", AdamasV2::ParseStatus::Unsupported},
      {"missing-value", "class BadCommandValue\n def run\n  encode pad:\n end\nend\n", AdamasV2::ParseStatus::Rejected},
      {"trailing-comma", "class BadCommandComma\n def run\n  encode data, pad: true,\n end\nend\n", AdamasV2::ParseStatus::Rejected},
    }

    observed = [] of Tuple(String, AdamasV2::ParseStatus, String?)
    sources.each do |label, source, _|
      result = command_named_parse(source, label)
      observed << {label, result.status, result.issue.try(&.message)}
      result.tree.should be_nil
      result.root.should be_nil
    end
    observed_statuses = observed.map { |row| {row[0], row[1]} }
    expected_statuses = [] of Tuple(String, AdamasV2::ParseStatus)
    sources.each do |row|
      expected_statuses << {row[0], row[2]}
    end
    observed_statuses.should eq(expected_statuses), observed.inspect
  end

  it "keeps attached braces inside explicit nested value boundaries tree-free" do
    sources = {
      {"nested-call-brace-boundary", "def body\n  outer pad: inner(flag: true { |x| x })\nend\n"},
      {"grouped-value-brace-boundary", "def body\n  outer pad: (true { |x| x })\nend\n"},
    }

    sources.each do |label, source|
      result = command_named_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end
end
