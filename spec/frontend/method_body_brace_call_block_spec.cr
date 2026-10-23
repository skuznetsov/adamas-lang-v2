require "../spec_helper"

private def method_body_brace_call_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-body-brace-call-block-#{label}", "mem://method-body-brace-call-block/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_body_brace_call_block_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def method_body_brace_call_block_implicit_call(node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    AdamasV2::SyntaxNodeKind::Call,
    node.span,
    node.name,
    nil,
    ([] of AdamasV2::NodeRef),
    AdamasV2::CallForm::Implicit,
    node.span,
    false,
    false,
    false,
    nil,
    nil,
    nil,
    ([] of AdamasV2::BlockParameterMetadata),
    nil
  )
end

private def method_body_brace_call_block_var(node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    AdamasV2::SyntaxNodeKind::Var,
    node.span,
    node.name,
    nil,
    [] of AdamasV2::NodeRef
  )
end

private def method_body_brace_call_block_replace_node(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  nodes[replacement.ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def method_body_brace_call_block_index(index : Int64, removed_index : Int32) : Int64
  index > removed_index.to_i64 ? index - 1 : index
end

private def method_body_brace_call_block_without_visibility(
  tree : AdamasV2::SyntaxTree,
  visibility : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  removed_index = visibility.ref.index.to_i32
  method_ref = visibility.children.first
  rewritten = [] of AdamasV2::SyntaxNode

  nodes.each_with_index do |node, old_index|
    next if old_index == removed_index

    children = node.children.map do |child|
      replacement = child == visibility.ref ? method_ref : child
      AdamasV2::NodeRef.new(
        tree.arena_id,
        method_body_brace_call_block_index(replacement.index, removed_index)
      )
    end
    rewritten << AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(
        tree.arena_id,
        method_body_brace_call_block_index(node.ref.index, removed_index)
      ),
      node.kind,
      node.span,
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
      node.header_span
    )
  end

  root = AdamasV2::NodeRef.new(
    tree.arena_id,
    method_body_brace_call_block_index(tree.root.index, removed_index)
  )
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, rewritten)
end

private def method_body_brace_call_block_refusal(source : String, label : String) : AdamasV2::ParseResult
  result = method_body_brace_call_block_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
  result
end

describe "receiver brace call blocks in direct method bodies" do
  it "parses the source-shaped raw-ledger callback" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def reconstruct(revision : SourceRevision, memory : Memory) : Int32
          @raw_ledger.each { |range| memory.write(range.raw_bytes(revision)) }
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "raw-ledger")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("each")
    tree.resolve(call.children.first).name.should eq("@raw_ledger")
    method_body_brace_call_block_text(result.revision, call.span).should eq("@raw_ledger.each")

    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["range"])
    method_body_brace_call_block_text(result.revision, wrapper.span).should eq(
      "@raw_ledger.each { |range| memory.write(range.raw_bytes(revision)) }"
    )
    method_body_brace_call_block_text(result.revision, block.span).should eq(
      "{ |range| memory.write(range.raw_bytes(revision)) }"
    )
    method_body_brace_call_block_text(result.revision, block.header_span.not_nil!).should eq("|range|")
    method_body_brace_call_block_text(result.revision, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    write = tree.resolve(block.children.first)
    write.kind.call?.should be_true
    write.name.should eq("write")
    method_body_brace_call_block_text(result.revision, write.span).should eq("memory.write(range.raw_bytes(revision))")
  end

  it "accepts a Var as the one direct receiver-block body" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def map(receiver : Receiver, seed : Seed) : Int32
          receiver.each(seed) {|x| x}
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "var-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("each")
    method_body_brace_call_block_text(result.revision, call.span).should eq("receiver.each(seed)")
    call.children.size.should eq(2)
    receiver, seed = call.children.map { |ref| tree.resolve(ref) }
    receiver.kind.var?.should be_true
    receiver.name.should eq("receiver")
    seed.kind.var?.should be_true
    seed.name.should eq("seed")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["x"])
    body = tree.resolve(block.children.first)
    body.kind.var?.should be_true
    body.name.should eq("x")
  end

  it "admits a direct receiver brace call as a local assignment RHS" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def assign(receiver : Receiver) : Receiver
          result = receiver.each { |item| item }
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "assignment-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    method_body_brace_call_block_text(result.revision, assignment.span).should eq(
      "result = receiver.each { |item| item }"
    )

    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("result")
    method_body_brace_call_block_text(result.revision, target.span).should eq("result")

    wrapper = tree.resolve(assignment.children.last)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    method_body_brace_call_block_text(result.revision, wrapper.span).should eq(
      "receiver.each { |item| item }"
    )
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("each")
    method_body_brace_call_block_text(result.revision, call.span).should eq("receiver.each")
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    method_body_brace_call_block_text(result.revision, block.header_span.not_nil!).should eq("|item|")
    method_body_brace_call_block_text(result.revision, block.end_span.not_nil!).should eq("}")
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body.name.should eq("item")
    method_body_brace_call_block_text(result.revision, body.span).should eq("item")
  end

  it "replays method, rescue, and block bindings only within their owning scopes" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallBindingProbe
        private def run(rows : Rows) : Rows
          begin
            prepare(rows)
          rescue err: Fault::Error
            return err
          end
          rows.each(err) { |rows| rows }
          rows
        end

        def unrelated
          rows
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "binding-replay")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    tree.nodes.any?(&.kind.visibility_modifier?).should be_true
    tree.nodes.any? { |node| node.kind.method_def? && node.name == "run" }.should be_true
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    arm = tree.resolve(begin_node.children[1])
    arm.kind.rescue_arm?.should be_true
    arm.name.should eq("err")
    method_body_brace_call_block_text(result.revision, arm.name_span.not_nil!).should eq("err")

    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    call.name.should eq("each")
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.children.size.should eq(2)
    receiver, rescue_argument = call.children.map { |ref| tree.resolve(ref) }
    receiver.kind.var?.should be_true
    receiver.name.should eq("rows")
    rescue_argument.kind.var?.should be_true
    rescue_argument.name.should eq("err")
    method_body_brace_call_block_text(result.revision, wrapper.span).should eq("rows.each(err) { |rows| rows }")

    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["rows"])
    body = tree.resolve(block.children.first)
    body.kind.var?.should be_true
    body.name.should eq("rows")
    method_body_brace_call_block_text(result.revision, body.span).should eq("rows")

    after_block = tree.nodes.find do |node|
      node.kind.var? && node.name == "rows" && node.span.start_byte > wrapper.span.end_byte
    end.not_nil!
    after_block.kind.var?.should be_true
    method_body_brace_call_block_text(result.revision, after_block.span).should eq("rows")

    unrelated_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "unrelated" }.not_nil!
    unrelated_body = tree.resolve(unrelated_method.children.last)
    unrelated_read = tree.resolve(unrelated_body.children.first)
    unrelated_read.kind.call?.should be_true
    unrelated_read.call_form.should eq(AdamasV2::CallForm::Implicit)
    unrelated_read.name.should eq("rows")
  end

  it "restores rescue and brace callback names after a copied callback scope" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallRescueReplayProbe
        def run
          clients = Clients
          clients.each { |first| first }
          clients.each do
            result = begin
              clients.lookup(key: 7)
            rescue first: Domain::Primary | Domain::Fallback
              return first
            rescue second: Domain::Secondary
              return first
            end
            result
          end
          first
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "brace-rescue-replay")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    brace_wrapper = tree.nodes.find do |node|
      node.kind.call_with_block? &&
        method_body_brace_call_block_text(result.revision, node.span) == "clients.each { |first| first }"
    end.not_nil!
    brace_block = tree.resolve(brace_wrapper.children.last)
    brace_block.block_parameters.map(&.name).should eq(["first"])
    brace_value = tree.resolve(brace_block.children.first)
    brace_value.kind.var?.should be_true
    brace_value.name.should eq("first")

    do_wrapper = tree.nodes.find do |node|
      node.kind.call_with_block? &&
        method_body_brace_call_block_text(result.revision, node.span).starts_with?("clients.each do")
    end.not_nil!
    do_block = tree.resolve(do_wrapper.children.last)
    do_block.header_span.should be_nil
    do_block.block_parameters.should be_empty

    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    first_arm = tree.resolve(begin_node.children[1])
    first_arm.name.should eq("first")
    first_return = tree.resolve(first_arm.children.last)
    first_return.kind.return?.should be_true
    rescue_read = tree.resolve(first_return.children.first)
    rescue_read.kind.var?.should be_true
    rescue_read.name.should eq("first")

    after_callback = tree.nodes.find do |node|
      node.span.start_byte > do_wrapper.span.end_byte && node.name == "first" && node.kind.call?
    end.not_nil!
    after_callback.call_form.should eq(AdamasV2::CallForm::Implicit)
    method_body_brace_call_block_text(result.revision, after_callback.span).should eq("first")

    error = expect_raises(ArgumentError) do
      method_body_brace_call_block_replace_node(tree, method_body_brace_call_block_var(after_callback))
    end
    error.message.not_nil!.should contain("MethodBody brace CallWithBlock binding:")
  end

  it "restores an unbound block name to an implicit call after the block" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallBindingProbe
        def run(receiver : Receiver) : Int32
          receiver.each { |item| item }
          item
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "unbound-block-name")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(wrapper.children.last)
    body = tree.resolve(block.children.first)
    body.kind.var?.should be_true
    body.name.should eq("item")

    after_block = tree.nodes.find do |node|
      node.span.start_byte > wrapper.span.end_byte && node.name == "item" && node.kind.call?
    end.not_nil!
    after_block.call_form.should eq(AdamasV2::CallForm::Implicit)
    method_body_brace_call_block_text(result.revision, after_block.span).should eq("item")

    error = expect_raises(ArgumentError) do
      method_body_brace_call_block_replace_node(tree, method_body_brace_call_block_var(after_block))
    end
    error.message.not_nil!.should contain("MethodBody brace CallWithBlock binding:")
  end

  it "keeps rescue bindings in the callback argument scope" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallBindingProbe
        private def run(rows : Rows) : Rows
          begin
            prepare(rows)
          rescue err: Fault::Error
            return err
          end
          rows.each(err) { |rows| rows }
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "rescue-binding-mutation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    argument = tree.resolve(call.children[1])
    argument.kind.var?.should be_true
    argument.name.should eq("err")

    error = expect_raises(ArgumentError) do
      method_body_brace_call_block_replace_node(tree, method_body_brace_call_block_implicit_call(argument))
    end
    error.message.not_nil!.should contain("MethodBody brace CallWithBlock binding:")
  end

  it "admits ordinary parameter and body forms in a direct method body" do
    cases = [
      {"no-header", "receiver.each { receiver }", [] of String, 1},
      {"two-parameters", "receiver.each { |left, right| left }", ["left", "right"], 1},
      {"empty-body", "receiver.each { |item| }", ["item"], 0},
      {"multiple-body-statements", "receiver.each { |item| item; item }", ["item"], 2},
      {"multiline-body", "receiver.each { |item|\n item }", ["item"], 1},
    ]

    cases.each do |label, statement, expected_parameters, expected_body_count|
      body = statement.split("\n").map { |line| "        #{line}" }.join("\n")
      source = "class MethodBodyBraceCallProbe\n" +
               "  def invalid(receiver : Receiver) : Int32\n" +
               "#{body}\n" +
               "  end\nend\n"
      result = method_body_brace_call_block_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
      call = tree.resolve(wrapper.children.first)
      call.kind.call?.should be_true
      call.name.should eq("each")
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
      block = tree.resolve(wrapper.children.last)
      block.kind.block?.should be_true
      block.block_parameters.map(&.name).should eq(expected_parameters)
      block.children.size.should eq(expected_body_count)
    end
  end

  it "rejects a newline between the brace opener and its block header" do
    statement = "receiver.each {\n |item| item }"
    body = statement.split("\n").map { |line| "        #{line}" }.join("\n")
    source = "class MethodBodyBraceCallProbe\n" +
             "  def invalid(receiver : Receiver) : Int32\n" +
             "#{body}\n" +
             "  end\nend\n"
    method_body_brace_call_block_refusal(source, "newline-before-block-header")
  end

  it "admits a receiver brace block nested inside a direct call argument" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def nested(receiver : Receiver) : Int32
          consume(receiver.each { |x| x + 1 })
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "nested-call-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    consume = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume"
    end.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.children.size.should eq(1)
    method_body_brace_call_block_text(result.revision, consume.span).should eq(
      "consume(receiver.each { |x| x + 1 })"
    )

    wrapper = tree.resolve(consume.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    method_body_brace_call_block_text(result.revision, wrapper.span).should eq(
      "receiver.each { |x| x + 1 }"
    )
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("each")
    method_body_brace_call_block_text(result.revision, call.span).should eq("receiver.each")

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["x"])
    method_body_brace_call_block_text(result.revision, block.header_span.not_nil!).should eq("|x|")
    method_body_brace_call_block_text(result.revision, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body.call_form.should eq(AdamasV2::CallForm::Operator)
    method_body_brace_call_block_text(result.revision, body.span).should eq("x + 1")
    tree.resolve(body.children.first).name.should eq("x")
  end

  it "admits a brace call block in a prefix control condition" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def conditional(receiver : Receiver) : Int32
          if receiver.ready? { |item| item.ready? }
            1
          else
            0
          end
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "prefix-condition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    conditional.children.size.should eq(3)
    wrapper = tree.resolve(conditional.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    method_body_brace_call_block_text(result.revision, wrapper.span).should eq(
      "receiver.ready? { |item| item.ready? }"
    )
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("ready?")
    call.children.size.should eq(1)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    method_body_brace_call_block_text(result.revision, block.header_span.not_nil!).should eq("|item|")
    method_body_brace_call_block_text(result.revision, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    body_call = tree.resolve(block.children.first)
    body_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_call.name.should eq("ready?")
    method_body_brace_call_block_text(result.revision, body_call.span).should eq("item.ready?")
  end

  it "preserves the separate postfix receiver-brace condition route" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def postfix(items : Items) : Bool
          items.each { |items| items }
          fallback() unless items.ready? { |item| item.ready? }
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "postfix-condition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.any? { |node| node.kind.unless? }.should be_true
    tree.nodes.count(&.kind.call_with_block?).should eq(2)
    direct_wrapper = tree.nodes.find do |node|
      node.kind.call_with_block? && method_body_brace_call_block_text(result.revision, node.span).starts_with?("items.each")
    end.not_nil!
    postfix_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "items" && node.span.start_byte > direct_wrapper.span.end_byte
    end.not_nil!
    method_body_brace_call_block_text(result.revision, postfix_read.span).should eq("items")
  end

  it "admits a source-owned receiver brace block in an explicit self method" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallProbe
        def self.run(receiver : Receiver) : Receiver
          receiver.each { |item| item }
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "explicit-self-method")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method.children.size.should eq(3)
    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver.value.should eq("self")
    method_body_brace_call_block_text(result.revision, receiver.span).should eq("self")

    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("each")
    receiver_var = tree.resolve(call.children.first)
    receiver_var.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver_var.name.should eq("receiver")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    item = tree.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
    method_body_brace_call_block_text(result.revision, item.span).should eq("item")
  end

  it "requires the source visibility wrapper for a visibility-owned callback" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallBindingProbe
        private def run(rows : Rows) : Rows
          rows.each { |rows| rows }
        end
      end
      CRYSTAL

    result = method_body_brace_call_block_parse(source, "missing-visibility-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    expect_raises(ArgumentError) do
      method_body_brace_call_block_without_visibility(tree, visibility)
    end
  end

  it "authenticates block parameter reads before, inside, and after the block" do
    source = <<-CRYSTAL
      class MethodBodyBraceCallBindingProbe
        private def run(rows : Rows) : Rows
          rows.each { |rows| rows }
          rows
        end
      end
      CRYSTAL
    result = method_body_brace_call_block_parse(source, "binding-mutation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)
    before_block = tree.resolve(call.children.first)
    inside_block = tree.resolve(block.children.first)
    after_block = tree.nodes.find do |node|
      node.kind.var? && node.name == "rows" && node.span.start_byte > wrapper.span.end_byte
    end.not_nil!

    {
      {"receiver", before_block},
      {"block-body", inside_block},
      {"after-block", after_block},
    }.each do |label, original|
      original.kind.var?.should be_true
      replacement = method_body_brace_call_block_implicit_call(original)
      error = expect_raises(ArgumentError) do
        method_body_brace_call_block_replace_node(tree, replacement)
      end
      error.message.not_nil!.should contain("MethodBody brace CallWithBlock binding:")
    end
  end
end
