require "../spec_helper"

private def proc_body_call_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-body-call-block", "mem://proc-body-call-block/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_body_call_block_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def proc_body_call_block_outer_literal(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode?
  return node if node.kind.proc_literal?

  node.children.each do |child_ref|
    found = proc_body_call_block_outer_literal(tree, tree.resolve(child_ref))
    return found unless found.nil?
  end

  nil
end

private def proc_body_call_block_root(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  proc_body_call_block_outer_literal(tree, tree.resolve(tree.root)).not_nil!
end

private def proc_body_call_block_body(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  literal = proc_body_call_block_root(tree)
  tree.resolve(literal.children.last)
end

private def proc_body_call_block_complete!(
  source : String,
  label : String,
) : Tuple(AdamasV2::ParseResult, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode)
  result = proc_body_call_block_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  {result, tree, proc_body_call_block_body(tree)}
end

private def proc_body_call_block_expect_unsupported!(source : String, label : String) : AdamasV2::ParseResult
  result = proc_body_call_block_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  span.end_byte.should be > span.start_byte
  result
end

private def proc_body_call_block_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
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
    yield rebuilt
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def proc_body_call_block_rebind_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
      node.integer_literal,
      node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(
          parameter.name,
          AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
        )
      end,
      node.header_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def proc_body_call_block_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  insertion_start : Int64,
  insertion_end : Int64,
  prefix_bytes : Int64,
) : AdamasV2::SourceSpan
  old_start = span.start_byte
  old_end = span.end_byte
  start_byte = old_start
  end_byte = old_end
  start_byte += prefix_bytes if old_start >= insertion_start
  start_byte += 1 if old_start >= insertion_end
  end_byte += prefix_bytes if old_end > insertion_start
  end_byte += 1 if old_end > insertion_end
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def proc_body_call_block_transplant_under_argument(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  old_body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
  old_call_block = tree.resolve(old_body.children.first)
  old_start = old_call_block.span.start_byte
  old_end = old_call_block.span.end_byte
  original = String.new(tree.revision.bytes)
  prefix = "consume("
  source = String.build do |io|
    io << original[0...old_start.to_i]
    io << prefix
    io << original[old_start.to_i...old_end.to_i]
    io << ')'
    io << original[old_end.to_i..]
  end
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "call-block-under-argument-forgery")
  insertion_index = old_body.ref.index.to_i
  consume_ref = AdamasV2::NodeRef.new(arena, insertion_index.to_i64)
  remap_ref = ->(old_ref : AdamasV2::NodeRef) do
    new_index = old_ref.index.to_i >= insertion_index ? old_ref.index + 1 : old_ref.index
    AdamasV2::NodeRef.new(arena, new_index)
  end
  nodes = [] of AdamasV2::SyntaxNode
  tree.nodes.each_with_index do |node, index|
    if index == insertion_index
      call_end = old_end + prefix.bytesize.to_i64 + 1
      consume_name = AdamasV2::SourceSpan.new(revision, old_start, old_start + "consume".bytesize.to_i64)
      consume_span = AdamasV2::SourceSpan.new(revision, old_start, call_end)
      call_block_ref = remap_ref.call(old_call_block.ref)
      nodes << AdamasV2::SyntaxNode.new(
        consume_ref,
        AdamasV2::SyntaxNodeKind::Call,
        consume_span,
        "consume",
        nil,
        [call_block_ref],
        AdamasV2::CallForm::ParenthesizedDirect,
        consume_name
      )
    end
    ref = remap_ref.call(node.ref)
    children = if node.ref == old_body.ref
                 [consume_ref]
               else
                 node.children.map { |child| remap_ref.call(child) }
               end
    span = proc_body_call_block_shift_span(node.span, revision, old_start, old_end, prefix.bytesize.to_i64)
    name_span = node.name_span.try do |value|
      proc_body_call_block_shift_span(value, revision, old_start, old_end, prefix.bytesize.to_i64)
    end
    end_span = node.end_span.try do |value|
      proc_body_call_block_shift_span(value, revision, old_start, old_end, prefix.bytesize.to_i64)
    end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        proc_body_call_block_shift_span(parameter.name_span, revision, old_start, old_end, prefix.bytesize.to_i64)
      )
    end
    header_span = node.header_span.try do |value|
      proc_body_call_block_shift_span(value, revision, old_start, old_end, prefix.bytesize.to_i64)
    end
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      end_span,
      node.integer_literal,
      parameters,
      header_span
    )
  end
  root = remap_ref.call(tree.root)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def proc_body_call_block_replace_byte(source : String, index : Int32, replacement : Char) : String
  String.build do |io|
    io << source[0...index]
    io << replacement
    io << source[index + 1..]
  end
end

private def proc_body_call_block_expect_expression_family!(
  expression_source : String,
  label : String,
  expected_kind : AdamasV2::SyntaxNodeKind,
  expected_call_form : AdamasV2::CallForm? = nil,
)
  source = "->(values : Array, value : Int32, receiver : Receiver) { receiver.try { |item| #{expression_source} } }"
  _result, tree, body = proc_body_call_block_complete!(source, label)
  wrapper = tree.resolve(body.children.first)
  block = tree.resolve(wrapper.children.last)
  block.children.size.should eq(1)
  expression = tree.resolve(block.children.first)
  expression.kind.should eq(expected_kind)
  expression.call_form.should eq(expected_call_form)
end

describe "brace call blocks in typed Proc bodies" do
  it "admits a receiver brace block as the direct Proc-body expression with exact source ownership" do
    source = "->(values : Array) { values.map { |item| item } }"
    result, tree, body = proc_body_call_block_complete!(source, "direct-receiver")
    body.children.size.should eq(1)

    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("map")
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    block.header_span.should_not be_nil
    proc_body_call_block_text(result, block.header_span.not_nil!).should eq("|item|")
    parameter = block.block_parameters.first
    proc_body_call_block_text(result, parameter.name_span).should eq("item")
    block.children.size.should eq(1)
    tree.resolve(block.children.first).name.should eq("item")
    tree.resolve(block.children.first).kind.var?.should be_true
    proc_body_call_block_text(result, block.span).should eq("{ |item| item }")
    proc_body_call_block_text(result, block.end_span.not_nil!).should eq("}")
    proc_body_call_block_text(result, wrapper.span).should eq("values.map { |item| item }")
  end

  it "admits a literal as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "1",
      "block-body-literal",
      AdamasV2::SyntaxNodeKind::NumberLiteral
    )
  end

  it "admits an operator as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "value + 1",
      "block-body-operator",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::Operator
    )
  end

  it "admits grouping as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "(value + 1)",
      "block-body-grouping",
      AdamasV2::SyntaxNodeKind::ExpressionsParen
    )
  end

  it "admits generic type application as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "Array(Int32)",
      "block-body-generic-application",
      AdamasV2::SyntaxNodeKind::GenericApplication
    )
  end

  it "admits a nilable cast as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "value.as?(Int32)",
      "block-body-nilable-cast",
      AdamasV2::SyntaxNodeKind::NilableCast
    )
  end

  it "admits a type predicate as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "value.is_a?(Int32)",
      "block-body-type-predicate",
      AdamasV2::SyntaxNodeKind::IsAPredicate
    )
  end

  it "admits an index read as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "values[0]",
      "block-body-index-read",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::IndexRead
    )
  end

  it "admits a safe index read as a brace-block expression root" do
    proc_body_call_block_expect_expression_family!(
      "values[0]?",
      "block-body-index-read-safe",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::IndexReadSafe
    )
  end

  it "admits the bin-shaped receiver brace block as a complete plain-Assign RHS" do
    source = "->(options : Options) { pinned_configuration = options.pinned_profile.try { |profile| profile.load(options.target) } }"
    result, tree, body = proc_body_call_block_complete!(source, "assignment-rhs")
    body.children.size.should eq(1)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("pinned_configuration")

    wrapper = tree.resolve(assignment.children.last)
    wrapper.kind.call_with_block?.should be_true
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("try")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["profile"])
    block.children.size.should eq(1)
    body_call = tree.resolve(block.children.first)
    body_call.kind.call?.should be_true
    body_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    body_call.name.should eq("load")
    body_call.children.size.should eq(2)
    tree.resolve(body_call.children.first).name.should eq("profile")
    tree.resolve(body_call.children.first).kind.var?.should be_true
    proc_body_call_block_text(result, wrapper.span).should eq(
      "options.pinned_profile.try { |profile| profile.load(options.target) }"
    )
  end

  it "preserves receiver-parenthesized positional argument order around the brace block" do
    source = "->(values : Array, seed : Int32, input : Int32) { values.transform(seed, input) { |profile| profile + seed } }"
    result, tree, body = proc_body_call_block_complete!(source, "receiver-parenthesized-order")
    wrapper = tree.resolve(body.children.first)
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("transform")
    call.children.size.should eq(3)
    call.children.map { |ref| proc_body_call_block_text(result, tree.resolve(ref).span) }
      .should eq(["values", "seed", "input"])
    block = tree.resolve(wrapper.children.last)
    body_expression = tree.resolve(block.children.first)
    body_expression.call_form.should eq(AdamasV2::CallForm::Operator)
    body_expression.name.should eq("+")
    body_expression.children.map { |ref| tree.resolve(ref).name }.should eq(["profile", "seed"])
    body_expression.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }
  end

  it "captures Proc and outer locals, shadows and restores a Proc parameter, and does not leak a block name" do
    source = <<-CR
      outer = 1
      captured = 2
      ->(outer : Int32, seed : Int32, values : Array) {
        first = values.map { |outer| combine(outer, seed, captured) }
        second = values.map { |fresh_item| fresh_item }
        outer
        fresh_item
      }
    CR
    result, tree, body = proc_body_call_block_complete!(source, "binding-scope")
    body.children.size.should eq(4)
    first_assignment = tree.resolve(body.children[0])
    first_wrapper = tree.resolve(first_assignment.children.last)
    first_block = tree.resolve(first_wrapper.children.last)
    first_block.block_parameters.map(&.name).should eq(["outer"])
    combined = tree.resolve(first_block.children.first)
    combined.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    combined.children.map { |ref| tree.resolve(ref).name }.should eq(["outer", "seed", "captured"])
    combined.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }

    second_assignment = tree.resolve(body.children[1])
    second_block = tree.resolve(tree.resolve(second_assignment.children.last).children.last)
    second_block.block_parameters.map(&.name).should eq(["fresh_item"])
    second_block.children.size.should eq(1)
    tree.resolve(second_block.children.first).kind.var?.should be_true

    restored_outer = tree.resolve(body.children[2])
    restored_outer.kind.var?.should be_true
    restored_outer.name.should eq("outer")
    escaped_name = tree.resolve(body.children[3])
    escaped_name.kind.call?.should be_true
    escaped_name.call_form.should eq(AdamasV2::CallForm::Implicit)
    escaped_name.name.should eq("fresh_item")
    escaped_name.children.should be_empty
    proc_body_call_block_text(result, escaped_name.span).should eq("fresh_item")
  end

  it "captures method locals before block overlay and restores the method binding afterward" do
    source = <<-CR
      class ProcBodyCallBlockCapture
        def run(input : Int32, values : Array)
          captured = input
          ->(seed : Int32) { values.transform(captured) { |captured| captured + seed } }
          captured
        end
      end
    CR
    _result, tree, body = proc_body_call_block_complete!(source, "method-capture-and-shadow")
    wrapper = tree.resolve(body.children.first)
    call = tree.resolve(wrapper.children.first)
    call.children.size.should eq(2)
    outer_values = tree.resolve(call.children.first)
    outer_capture = tree.resolve(call.children.last)
    outer_values.kind.var?.should be_true
    outer_values.name.should eq("values")
    outer_capture.kind.var?.should be_true
    outer_capture.name.should eq("captured")

    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["captured"])
    block_body = tree.resolve(block.children.first)
    block_body.call_form.should eq(AdamasV2::CallForm::Operator)
    block_body.children.each do |ref|
      child = tree.resolve(ref)
      child.kind.var?.should be_true
    end
    block_body.children.map { |ref| tree.resolve(ref).name }.should eq(["captured", "seed"])

    final_capture_start = source.rindex("captured").not_nil!.to_i64
    final_capture = tree.nodes.find do |node|
      node.span.start_byte == final_capture_start &&
        node.span.end_byte == final_capture_start + "captured".bytesize.to_i64
    end.not_nil!
    final_capture.kind.var?.should be_true
    final_capture.name.should eq("captured")
  end

  it "lets a block parameter shadow the still-initializing assignment target" do
    source = "->(receiver : Receiver) { fresh = receiver.try { |fresh| fresh } }"
    _result, tree, body = proc_body_call_block_complete!(source, "initializing-target-shadow")
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    target = tree.resolve(assignment.children.first)
    target.name.should eq("fresh")
    target.kind.var?.should be_true
    wrapper = tree.resolve(assignment.children.last)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["fresh"])
    block.children.size.should eq(1)
    shadowed = tree.resolve(block.children.first)
    shadowed.name.should eq("fresh")
    shadowed.kind.var?.should be_true
  end

  it "classifies a call argument before the brace-block parameter scope is installed" do
    source = "->(input : Int32) { receiver.transform(fresh) { |fresh| fresh } }"
    _result, tree, body = proc_body_call_block_complete!(source, "argument-before-block-overlay")
    wrapper = tree.resolve(body.children.first)
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.children.size.should eq(2)
    positional_fresh = tree.resolve(call.children.last)
    positional_fresh.kind.call?.should be_true
    positional_fresh.call_form.should eq(AdamasV2::CallForm::Implicit)
    positional_fresh.name.should eq("fresh")
    positional_fresh.children.should be_empty

    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["fresh"])
    block_fresh = tree.resolve(block.children.first)
    block_fresh.kind.var?.should be_true
    block_fresh.name.should eq("fresh")
  end

  it "rejects a forged Var where the pre-block positional name was an implicit Call" do
    source = "->(input : Int32) { receiver.transform(fresh) { |fresh| fresh } }"
    _result, tree, _body = proc_body_call_block_complete!(source, "forged-pre-block-argument")
    error = expect_raises(ArgumentError) do
      proc_body_call_block_rebuild_tree(tree, "forged-pre-block-argument-tree") do |node|
        if node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "fresh"
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Var,
            node.span,
            node.name,
            node.value,
            [] of AdamasV2::NodeRef
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")
  end

  it "accepts a source-authentic CallWithBlock transplanted under a Proc call argument" do
    source = "->(input : Int32) { receiver.transform(input) { |item| item } }"
    _result, tree, _body = proc_body_call_block_complete!(source, "call-block-under-argument-donor")
    unchanged = proc_body_call_block_rebind_tree(
      tree,
      String.new(tree.revision.bytes),
      "call-block-under-argument-unchanged-control"
    )
    unchanged.root.index.should eq(unchanged.nodes.size.to_i64 - 1)
    transplanted = proc_body_call_block_transplant_under_argument(tree)
    transplanted.root.index.should eq(transplanted.nodes.size.to_i64 - 1)
    String.new(transplanted.revision.bytes).should eq(
      "->(input : Int32) { consume(receiver.transform(input) { |item| item }) }"
    )

    result, parsed, body = proc_body_call_block_complete!(
      String.new(transplanted.revision.bytes),
      "call-block-under-argument-complete"
    )
    body.children.size.should eq(1)
    consume = parsed.resolve(body.children.first)
    consume.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.name.should eq("consume")
    consume.children.size.should eq(1)
    proc_body_call_block_text(result, consume.span).should eq(
      "consume(receiver.transform(input) { |item| item })"
    )

    wrapper = parsed.resolve(consume.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_body_call_block_text(result, wrapper.span).should eq(
      "receiver.transform(input) { |item| item }"
    )
    call = parsed.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("transform")
    call.children.size.should eq(2)
    block = parsed.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    proc_body_call_block_text(result, block.header_span.not_nil!).should eq("|item|")
    proc_body_call_block_text(result, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    item = parsed.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
    proc_body_call_block_text(result, item.span).should eq("item")
  end

  it "accepts unchanged rebuilds and source rebinds as controls for the transplant forgery" do
    source = "->(input : Int32) { receiver.transform(input) { |item| item } }"
    _result, tree, _body = proc_body_call_block_complete!(source, "call-block-transplant-controls")
    rebuilt = proc_body_call_block_rebuild_tree(tree, "call-block-transplant-control-rebuild") { |node| node }
    rebuilt.root.index.should eq(rebuilt.nodes.size.to_i64 - 1)
    rebound = proc_body_call_block_rebind_tree(
      tree,
      String.new(tree.revision.bytes),
      "call-block-transplant-control-rebind"
    )
    rebound.root.index.should eq(rebound.nodes.size.to_i64 - 1)
  end

  it "admits receiver brace CallWithBlock through the direct nominal MethodBody owner route" do
    source = <<-CR
      class ProcBodyMethodBraceProbe
        def run(input : Int32)
          input.transform(input) { |item| item }
        end
      end
    CR
    result = proc_body_call_block_parse(source, "method-body-brace-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    tree.nodes.select(&.kind.proc_literal?).should be_empty
    tree.nodes.select(&.kind.proc_literal_body?).should be_empty

    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)

    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("transform")
    call.children.size.should eq(2)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("input")
    argument = tree.resolve(call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq("input")

    block.block_parameters.map(&.name).should eq(["item"])
    block.header_span.should_not be_nil
    proc_body_call_block_text(result, block.header_span.not_nil!).should eq("|item|")
    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body.name.should eq("item")
    proc_body_call_block_text(result, wrapper.span).should eq("input.transform(input) { |item| item }")
  end

  it "rejects a receiver CallWithBlock tree rebound to a changed pipe byte" do
    source = "->(values : Array) { values.map { |item| item } }"
    _result, tree, _body = proc_body_call_block_complete!(source, "source-authenticity-control")
    changed_pipe = proc_body_call_block_replace_byte(source, source.index('|').not_nil!, ',')
    expect_raises(ArgumentError) do
      proc_body_call_block_rebind_tree(tree, changed_pipe, "forged-block-pipe")
    end
  end

  it "rejects a receiver CallWithBlock tree rebound to a changed block-body byte" do
    source = "->(values : Array) { values.map { |item| item } }"
    _result, tree, _body = proc_body_call_block_complete!(source, "source-authentic-body-control")
    body_name = source.rindex("item").not_nil!
    changed_body = proc_body_call_block_replace_byte(source, body_name, 'x')
    expect_raises(ArgumentError) do
      proc_body_call_block_rebind_tree(tree, changed_body, "forged-block-body")
    end
  end

  it "rejects a receiver CallWithBlock tree rebound to a changed closing brace" do
    source = "->(values : Array) { values.map { |item| item } }"
    _result, tree, _body = proc_body_call_block_complete!(source, "source-authentic-brace-control")
    closing_brace = source.index('}').not_nil!
    changed_brace = proc_body_call_block_replace_byte(source, closing_brace, ']')
    expect_raises(ArgumentError) do
      proc_body_call_block_rebind_tree(tree, changed_brace, "forged-block-brace")
    end
  end

  it "returns a tree-free typed refusal for a malformed unmatched brace call block" do
    source = "->(seed : Int32) { receiver.try { |item| item }"
    result = proc_body_call_block_parse(source, "malformed-unmatched-brace")
    (result.status == AdamasV2::ParseStatus::Rejected || result.status == AdamasV2::ParseStatus::Unsupported).should be_true
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.should_not be_nil
    issue = result.issue.not_nil!
    issue.range.validate_for!(result.revision)
    if issue.range.start_byte == issue.range.end_byte
      issue.range.start_byte.should eq(result.revision.byte_size)
    else
      issue.range.end_byte.should be > issue.range.start_byte
    end
  end

  it "admits a receiver CallWithBlock nested under another call argument" do
    source = "->(seed : Int32) { consume(receiver.try { |item| item }) }"
    result, tree, body = proc_body_call_block_complete!(source, "nested-call-argument")
    body.children.size.should eq(1)
    consume = tree.resolve(body.children.first)
    consume.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.name.should eq("consume")
    consume.children.size.should eq(1)
    proc_body_call_block_text(result, consume.span).should eq(
      "consume(receiver.try { |item| item })"
    )

    wrapper = tree.resolve(consume.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_body_call_block_text(result, wrapper.span).should eq("receiver.try { |item| item }")
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("try")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    proc_body_call_block_text(result, block.header_span.not_nil!).should eq("|item|")
    proc_body_call_block_text(result, block.end_span.not_nil!).should eq("}")
    item = tree.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
    proc_body_call_block_text(result, item.span).should eq("item")
  end

  it "admits a parenthesized receiver CallWithBlock with its wrapper span" do
    source = "->(seed : Int32) { (receiver.try { |item| item }) }"
    result, tree, body = proc_body_call_block_complete!(source, "parenthesized-call-block")
    body.children.size.should eq(1)
    grouping = tree.resolve(body.children.first)
    grouping.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    proc_body_call_block_text(result, grouping.span).should eq("(receiver.try { |item| item })")
    grouping.children.size.should eq(1)
    wrapper = tree.resolve(grouping.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_body_call_block_text(result, wrapper.span).should eq("receiver.try { |item| item }")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    body_expression = tree.resolve(block.children.first)
    body_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_expression.name.should eq("item")
  end

  it "admits a receiver-free parenthesized brace call block with exact source ownership" do
    source = "->(seed : Int32) { identity(1) { |item| item } }"
    result, tree, body = proc_body_call_block_complete!(source, "receiver-free-call-block")
    body.children.size.should eq(1)

    wrapper = tree.resolve(body.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_body_call_block_text(result, wrapper.span).should eq("identity(1) { |item| item }")
    wrapper.children.size.should eq(2)

    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("identity")
    call.children.size.should eq(1)
    proc_body_call_block_text(result, call.span).should eq("identity(1)")
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    proc_body_call_block_text(result, argument.span).should eq("1")

    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    proc_body_call_block_text(result, block.header_span.not_nil!).should eq("|item|")
    proc_body_call_block_text(result, block.end_span.not_nil!).should eq("}")
    block.children.size.should eq(1)
    item = tree.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
    proc_body_call_block_text(result, item.span).should eq("item")
  end

  it "keeps a zero-parameter brace block tree-free Unsupported" do
    proc_body_call_block_expect_unsupported!(
      "->(seed : Int32) { receiver.try { || seed } }",
      "zero-block-parameters"
    )
  end

  it "admits multiple ordinary brace-block parameters in a Proc body" do
    source = "->(seed : Int32) { receiver.try { |left, right| left } }"
    result, tree, body = proc_body_call_block_complete!(source, "multiple-block-parameters")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["left", "right"])
    block.children.size.should eq(1)
  end

  it "keeps a typed brace-block parameter tree-free Unsupported" do
    proc_body_call_block_expect_unsupported!(
      "->(seed : Int32) { receiver.try { |item : Int32| item } }",
      "typed-block-parameter"
    )
  end

  it "keeps a defaulted brace-block parameter tree-free Unsupported" do
    proc_body_call_block_expect_unsupported!(
      "->(seed : Int32) { receiver.try { |item = seed| item } }",
      "defaulted-block-parameter"
    )
  end

  it "keeps a suffixed brace-block parameter tree-free Unsupported" do
    proc_body_call_block_expect_unsupported!(
      "->(seed : Int32) { receiver.try { |item?| seed } }",
      "suffixed-block-parameter"
    )
  end

  it "admits a discard brace-block parameter without binding a readable name" do
    source = "->(seed : Int32) { receiver.try { |_| seed } }"
    result, tree, body = proc_body_call_block_complete!(source, "discard-block-parameter")
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["_"])
    header_span = block.header_span.not_nil!
    proc_body_call_block_text(result, header_span).should eq("|_|")
    parameter = block.block_parameters.first
    proc_body_call_block_text(result, parameter.name_span).should eq("_")
    block.children.size.should eq(1)
    seed = tree.resolve(block.children.first)
    seed.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    seed.name.should eq("seed")
    proc_body_call_block_text(result, seed.span).should eq("seed")
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
    tree.nodes.any? { |node| node.kind.call? && node.name == "_" }.should be_false
  end

  it "binds a destructured brace-block parameter inside a Proc and retains captured parameters" do
    source = "->(seed : Int32) { receiver.try { |(left, right)| seed; left } }"
    result, tree, body = proc_body_call_block_complete!(source, "destructured-proc-block-parameter")

    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.size.should eq(1)
    block.block_parameters.first.tuple?.should be_true
    block.block_parameters.first.named_leaves.map(&.name).should eq(["left", "right"])

    captured = tree.nodes.find { |node| node.kind.var? && node.name == "seed" }.not_nil!
    captured.name.should eq("seed")
    proc_body_call_block_text(result, captured.span).should eq("seed")
    destructured = tree.nodes.find { |node| node.kind.var? && node.name == "left" }.not_nil!
    destructured.name.should eq("left")
    proc_body_call_block_text(result, destructured.span).should eq("left")
  end

  it "admits a named argument and captured Proc value beside a brace block" do
    source = "->(seed : Int32) { receiver.transform(value: seed) { |item| item } }"
    result, tree, body = proc_body_call_block_complete!(source, "named-call-block-argument")

    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    proc_body_call_block_text(result, wrapper.span).should eq(
      "receiver.transform(value: seed) { |item| item }"
    )
    wrapper.children.size.should eq(2)

    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("transform")
    receiver = tree.resolve(call.children.first)
    receiver.kind.call?.should be_true
    receiver.name.should eq("receiver")
    proc_body_call_block_text(result, receiver.span).should eq("receiver")

    named = tree.resolve(call.children.last)
    named.kind.named_argument?.should be_true
    named.name.should eq("value")
    tree.named_call_argument_member?(named.ref).should be_true
    proc_body_call_block_text(result, named.name_span.not_nil!).should eq("value")
    captured = tree.resolve(named.children.first)
    captured.kind.var?.should be_true
    captured.name.should eq("seed")
    proc_body_call_block_text(result, captured.span).should eq("seed")

    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    item = tree.resolve(block.children.first)
    item.kind.var?.should be_true
    item.name.should eq("item")
    proc_body_call_block_text(result, item.span).should eq("item")
  end

  it "preserves a Proc-local splat argument under its brace-block call owner" do
    source = "->(values : Array) { receiver.transform(*values) { |item| item } }"
    result, tree, body = proc_body_call_block_complete!(source, "splat-block-call-argument")

    body.children.size.should eq(1)
    owner = tree.resolve(body.children.first)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_body_call_block_text(result, owner.span).should eq(
      "receiver.transform(*values) { |item| item }"
    )
    owner.children.size.should eq(2)

    call = tree.resolve(owner.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("transform")
    call.children.size.should eq(2)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.name.should eq("receiver")

    splat = tree.resolve(call.children.last)
    splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
    splat.children.size.should eq(1)
    proc_body_call_block_text(result, splat.span).should eq("*values")
    operand = tree.resolve(splat.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    operand.name.should eq("values")
    proc_body_call_block_text(result, operand.span).should eq("values")

    block = tree.resolve(owner.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    item = tree.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
  end

  it "admits a receiver CallWithBlock as a binary operator operand" do
    source = "->(seed : Int32) { receiver.try { |item| item } + seed }"
    result, tree, body = proc_body_call_block_complete!(source, "operator-wrapped-call-block")
    body.children.size.should eq(1)
    operator = tree.resolve(body.children.first)
    operator.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    operator.call_form.should eq(AdamasV2::CallForm::Operator)
    proc_body_call_block_text(result, operator.span).should eq(
      "receiver.try { |item| item } + seed"
    )
    operator.children.size.should eq(2)
    wrapper = tree.resolve(operator.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    proc_body_call_block_text(result, wrapper.span).should eq("receiver.try { |item| item }")
    right = tree.resolve(operator.children.last)
    right.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    right.name.should eq("seed")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    item = tree.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
  end

  it "keeps a multiline receiver brace block tree-free Unsupported" do
    source = "->(seed : Int32) { receiver.try {\n |item| item\n} }"
    proc_body_call_block_expect_unsupported!(source, "multiline-call-block")
  end

  it "admits an empty brace-block body in a Proc body" do
    source = "->(seed : Int32) { receiver.try { |item| } }"
    result, tree, body = proc_body_call_block_complete!(source, "empty-call-block-body")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.should be_empty
  end

  it "admits multiple ordered brace-block body statements in a Proc body" do
    source = "->(seed : Int32) { receiver.try { |item| item; item } }"
    result, tree, body = proc_body_call_block_complete!(source, "multi-statement-call-block-body")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    block = tree.resolve(wrapper.children.last)
    block.children.size.should eq(2)
    items = block.children.map { |child| tree.resolve(child) }
    items.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var])
    items.map(&.name).should eq(["item", "item"])
    first_item_start = source.index("item; item").not_nil!.to_i64
    items.map(&.span.start_byte).should eq([first_item_start, first_item_start + "item; ".bytesize])
    items.each { |item| proc_body_call_block_text(result, item.span).should eq("item") }
  end

  it "authenticates assignment statements and keeps their bindings inside the brace block" do
    source = "->(seed : Int32) { receiver.try { |item| local = item; local }; local }"
    result, tree, body = proc_body_call_block_complete!(source, "assignment-call-block-body")

    body.children.size.should eq(2)
    wrapper = tree.resolve(body.children.first)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(2)
    assignment = tree.resolve(block.children.first)
    assignment.kind.assign?.should be_true
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("local")
    proc_body_call_block_text(result, target.span).should eq("local")
    assigned_value = tree.resolve(assignment.children.last)
    assigned_value.kind.var?.should be_true
    assigned_value.name.should eq("item")
    read_inside = tree.resolve(block.children.last)
    read_inside.kind.var?.should be_true
    read_inside.name.should eq("local")

    read_after = tree.resolve(body.children.last)
    read_after.kind.call?.should be_true
    read_after.call_form.should eq(AdamasV2::CallForm::Implicit)
    read_after.name.should eq("local")
    proc_body_call_block_text(result, read_after.span).should eq("local")
  end

  it "rejects a block local read while its assignment is initializing" do
    source = "->(seed : Int32) { receiver.try { |item| local = local } }"
    result = proc_body_call_block_parse(source, "assignment-call-block-self-initialization")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "admits prefix If in a Proc-body brace callback with its local binding" do
    source = "->(seed : Int32) { receiver.try { |item| if item; item; end } }"
    result, tree, body = proc_body_call_block_complete!(source, "prefix-if-call-block-body")
    body.children.size.should eq(1)

    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    proc_body_call_block_text(result, wrapper.span).should eq("receiver.try { |item| if item; item; end }")

    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("try")
    proc_body_call_block_text(result, call.span).should eq("receiver.try")

    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    conditional = tree.resolve(block.children.first)
    conditional.kind.if?.should be_true
    conditional.children.size.should eq(3)

    condition = tree.resolve(conditional.children[0])
    condition.kind.var?.should be_true
    condition.name.should eq("item")
    proc_body_call_block_text(result, condition.span).should eq("item")
    body_read = tree.resolve(conditional.children[1])
    body_read.kind.var?.should be_true
    body_read.name.should eq("item")
    proc_body_call_block_text(result, body_read.span).should eq("item")

    empty_else = tree.resolve(conditional.children[2])
    empty_else.kind.nop?.should be_true
    proc_body_call_block_text(result, empty_else.span).should eq("")
  end

  it "admits a nested typed Proc in a brace block and restores the callback parameter" do
    source = "->(seed : Int32) { receiver.try { |item| ->(item : Int32) { seed + item }; item } }"
    result, tree, body = proc_body_call_block_complete!(source, "nested-proc-call-block-body")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(2)

    nested = tree.resolve(block.children.first)
    nested.kind.proc_literal?.should be_true
    nested.children.map { |ref| tree.resolve(ref).kind.to_s }
      .should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
    proc_body_call_block_text(result, tree.resolve(nested.children[1]).span).should eq("item : Int32")
    nested_body = tree.resolve(nested.children.last)
    expression = tree.resolve(nested_body.children.first)
    expression.kind.call?.should be_true
    expression.call_form.should eq(AdamasV2::CallForm::Operator)
    expression.name.should eq("+")
    expression.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
    expression.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }

    restored_item = tree.resolve(block.children.last)
    restored_item.kind.var?.should be_true
    restored_item.name.should eq("item")
    proc_body_call_block_text(result, restored_item.span).should eq("item")
  end

  it "continues a do call block from a Proc-body expression" do
    source = "->(value : Int32) { identity(value) do\n  1\nend }"
    result, tree, body = proc_body_call_block_complete!(source, "proc-body-attached-do-call")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    proc_body_call_block_text(result, wrapper.span).should eq("identity(value) do\n  1\nend")

    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("identity")
    call.children.size.should eq(1)
    argument = tree.resolve(call.children.first)
    argument.kind.var?.should be_true
    argument.name.should eq("value")

    block = tree.resolve(wrapper.children.last)
    block.children.size.should eq(1)
    number = tree.resolve(block.children.first)
    number.kind.number_literal?.should be_true
    proc_body_call_block_text(result, block.end_span.not_nil!).should eq("end")
  end

  it "admits empty-formal Proc literals in callback assignment and argument positions" do
    source = "->(seed : Int32) { receiver.try { |item| assigned = ->() { local = seed + item; local }; consume(->() { assigned }); local } }"
    result, tree, body = proc_body_call_block_complete!(source, "nested-proc-callback-value-positions")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(3)

    assignment = tree.resolve(block.children.first)
    assignment.kind.assign?.should be_true
    assigned_name = tree.resolve(assignment.children.first)
    assigned_name.kind.var?.should be_true
    assigned_name.name.should eq("assigned")
    first_proc = tree.resolve(assignment.children.last)
    first_proc.kind.proc_literal?.should be_true
    first_proc.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["ProcLiteralArrow", "ProcLiteralBody"])
    first_body = tree.resolve(first_proc.children.last)
    first_body.children.size.should eq(2)
    local_assignment = tree.resolve(first_body.children.first)
    local_assignment.kind.assign?.should be_true
    local_target = tree.resolve(local_assignment.children.first)
    local_target.kind.var?.should be_true
    local_target.name.should eq("local")
    addition = tree.resolve(local_assignment.children.last)
    addition.kind.call?.should be_true
    addition.name.should eq("+")
    addition.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
    addition.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }
    local_read = tree.resolve(first_body.children.last)
    local_read.kind.var?.should be_true
    local_read.name.should eq("local")

    consume = tree.resolve(block.children[1])
    consume.kind.call?.should be_true
    consume.name.should eq("consume")
    consume.children.size.should eq(1)
    second_proc = tree.resolve(consume.children.first)
    second_proc.kind.proc_literal?.should be_true
    second_proc.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["ProcLiteralArrow", "ProcLiteralBody"])
    second_body = tree.resolve(second_proc.children.last)
    second_body.children.size.should eq(1)
    assigned_read = tree.resolve(second_body.children.first)
    assigned_read.kind.var?.should be_true
    assigned_read.name.should eq("assigned")

    nonleaked_local = tree.resolve(block.children.last)
    nonleaked_local.kind.call?.should be_true
    nonleaked_local.call_form.should eq(AdamasV2::CallForm::Implicit)
    nonleaked_local.name.should eq("local")
    proc_body_call_block_text(result, nonleaked_local.span).should eq("local")
  end

  it "admits a Proc in the Call child of a call with an attached block" do
    source = "->(seed : Int32) { consume(->() { seed }) { |item| seed + item } }"
    result, tree, body = proc_body_call_block_complete!(source, "proc-child-of-attached-block-call")
    body.children.size.should eq(1)
    wrapper = tree.resolve(body.children.first)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("consume")
    call.children.size.should eq(1)

    literal = tree.resolve(call.children.first)
    literal.kind.proc_literal?.should be_true
    literal.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["ProcLiteralArrow", "ProcLiteralBody"])
    literal_body = tree.resolve(literal.children.last)
    captured_seed = tree.resolve(literal_body.children.first)
    captured_seed.kind.var?.should be_true
    captured_seed.name.should eq("seed")
    proc_body_call_block_text(result, captured_seed.span).should eq("seed")

    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    sum = tree.resolve(block.children.first)
    sum.kind.call?.should be_true
    sum.name.should eq("+")
    sum.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
    sum.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }
  end

  it "admits nested receiver brace blocks in source order within a Proc body" do
    source = "->(seed : Int32) { receiver.try { |item| item.map { |inner| inner } } }"
    result, tree, body = proc_body_call_block_complete!(source, "nested-call-block-body")
    body.children.size.should eq(1)
    outer_wrapper = tree.resolve(body.children.first)
    outer_wrapper.kind.call_with_block?.should be_true
    outer_block = tree.resolve(outer_wrapper.children.last)
    outer_block.block_parameters.map(&.name).should eq(["item"])
    outer_block.children.size.should eq(1)
    inner_wrapper = tree.resolve(outer_block.children.first)
    inner_wrapper.kind.call_with_block?.should be_true
    inner_call = tree.resolve(inner_wrapper.children.first)
    inner_call.name.should eq("map")
    inner_block = tree.resolve(inner_wrapper.children.last)
    inner_block.block_parameters.map(&.name).should eq(["inner"])
    inner_block.children.size.should eq(1)
  end
end
