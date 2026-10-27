require "../spec_helper"

private def named_call_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-block-spec", "mem://named-call-block/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def named_call_block_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
  form : AdamasV2::CallForm,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.name == name && node.call_form == form
  end.not_nil!
end

private def named_call_block_named_argument(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.named_argument? && node.name == name }.not_nil!
end

private def named_call_block_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def named_call_block_ancestors(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |parent, parent_index|
    parent.children.each do |child|
      parents[child.index.to_i32] = parent_index.to_i32
    end
  end

  ancestors = [] of AdamasV2::SyntaxNode
  parent_index = parents[node.ref.index.to_i32]
  while parent_index >= 0
    parent = tree.nodes[parent_index]
    ancestors << parent
    parent_index = parents[parent_index]
  end
  ancestors
end

private def named_call_block_assert_named_call(
  result : AdamasV2::ParseResult,
  source : String,
  expected_call_name : String,
  expected_call_text : String,
  expected_form : AdamasV2::CallForm,
  expected_argument_name : String,
  expected_argument_text : String,
  required_context_kinds : Array(AdamasV2::SyntaxNodeKind) = [] of AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  call_start = source.byte_index(expected_call_text).not_nil!.to_i64
  calls = tree.nodes.select do |node|
    node.kind.call? && node.span.start_byte == call_start &&
      node.span.end_byte == call_start + expected_call_text.bytesize.to_i64
  end
  calls.size.should eq(1)
  call = calls.first
  call.name.should eq(expected_call_name)
  call.call_form.should eq(expected_form)
  named_call_block_source_text(result, call.span).should eq(expected_call_text)
  name_span = call.name_span.not_nil!
  name_span.start_byte.should eq(source.byte_index(expected_call_name).not_nil!.to_i64)
  named_call_block_source_text(result, name_span).should eq(expected_call_name)

  arguments = call.children.map { |ref| tree.resolve(ref) }
    .select { |node| node.kind.named_argument? && node.name == expected_argument_name }
  arguments.size.should eq(1)
  argument = arguments.first
  argument_start = source.byte_index(expected_argument_text).not_nil!.to_i64
  argument.span.start_byte.should eq(argument_start)
  argument.span.end_byte.should eq(argument_start + expected_argument_text.bytesize.to_i64)
  named_call_block_source_text(result, argument.span).should eq(expected_argument_text)
  key_span = argument.name_span.not_nil!
  key_start = source.byte_index(expected_argument_name).not_nil!.to_i64
  key_span.start_byte.should eq(key_start)
  key_span.end_byte.should eq(key_start + expected_argument_name.bytesize.to_i64)
  tree.nodes.select { |node| node.children.includes?(argument.ref) }.map(&.ref).should eq([call.ref])
  tree.named_call_argument_member?(argument.ref).should be_true

  ancestors = named_call_block_ancestors(tree, call)
  required_context_kinds.each do |kind|
    required_count = required_context_kinds.count(kind)
    ancestors.count { |ancestor| ancestor.kind == kind }.should be >= required_count
  end
  if required_context_kinds.empty?
    root = tree.resolve(tree.root)
    (root.ref == call.ref || (root.kind.expressions? && root.children.includes?(call.ref))).should be_true
  end
  call
end

private def named_call_block_assert_unsupported(
  source : String,
  label : String,
  offending_spelling : String? = nil,
) : Nil
  result = named_call_block_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  if spelling = offending_spelling
    span = issue.range.as(AdamasV2::SourceSpan)
    named_call_block_source_text(result, span).should eq(spelling)
  end
end

private def named_call_block_clone_node(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    span,
    name,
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
    block_parameters,
    header_span
  )
end

private def named_call_block_subtree(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::SyntaxNode,
  identity : String,
  span_overrides : Hash(Int32, AdamasV2::SourceSpan) = {} of Int32 => AdamasV2::SourceSpan,
) : AdamasV2::SyntaxTree
  retained = Set(Int32).new
  pending = [root.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next unless retained.add?(index)
    tree.nodes[index].children.each { |child| pending << child.index.to_i32 }
  end

  selected = tree.nodes.select { |node| retained.includes?(node.ref.index.to_i32) }
  arena = AdamasV2::ArenaId.create(tree.revision, identity)
  refs = {} of Int32 => AdamasV2::NodeRef
  selected.each_with_index do |node, index|
    refs[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, index.to_i64)
  end
  nodes = selected.map do |node|
    children = node.children.map { |child| refs[child.index.to_i32] }
    span = span_overrides[node.ref.index.to_i32]? || node.span
    named_call_block_clone_node(node, refs[node.ref.index.to_i32], children, span: span)
  end
  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[root.ref.index.to_i32], nodes)
end

private def named_call_block_without_visibility_wrapper(
  tree : AdamasV2::SyntaxTree,
  wrapper : AdamasV2::SyntaxNode,
  identity : String,
) : AdamasV2::SyntaxTree
  wrapper.kind.visibility_modifier?.should be_true
  wrapper.children.size.should eq(1)
  method_ref = wrapper.children.first
  method_span = tree.resolve(method_ref).span
  arena = AdamasV2::ArenaId.create(tree.revision, identity)
  remapped = {} of Int32 => AdamasV2::NodeRef
  next_index = 0_i64
  tree.nodes.each do |node|
    next if node.ref == wrapper.ref
    remapped[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, next_index)
    next_index += 1
  end

  nodes = tree.nodes.reject { |node| node.ref == wrapper.ref }.map do |node|
    children = node.children.map do |child|
      replacement = child == wrapper.ref ? method_ref : child
      remapped[replacement.index.to_i32]
    end
    span = if node.kind.nominal_body?
             method_span
           else
             node.span
           end
    named_call_block_clone_node(node, remapped[node.ref.index.to_i32], children, span: span)
  end
  AdamasV2::SyntaxTree.new(tree.revision, arena, remapped[tree.root.index.to_i32], nodes)
end

private def named_call_block_spoof_receiver_free_method(
  tree : AdamasV2::SyntaxTree,
  method : AdamasV2::SyntaxNode,
  source : String,
  identity : String,
) : AdamasV2::SyntaxTree
  insertion = method.name_span.not_nil!.start_byte.to_i32
  revision_source = String.new(source.to_slice[0...insertion]) + "self." + String.new(source.to_slice[insertion..])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-block-forged-tree", "mem://named-call-block/#{identity}", "root"),
    revision_source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, identity)
  delta = "self.".bytesize.to_i64

  rebase = ->(position : Int64) { position >= insertion.to_i64 ? position + delta : position }
  rebase_span = ->(span : AdamasV2::SourceSpan?) do
    if value = span
      start_byte = rebase.call(value.start_byte)
      end_byte = if value.end_byte > insertion.to_i64 || value.start_byte == insertion.to_i64
                   value.end_byte + delta
                 else
                   value.end_byte
                 end
      AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
    else
      nil
    end
  end

  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rebase_span.call(parameter.name_span).not_nil!)
    end
    forged_method = node.ref == method.ref
    forged_name_span = if forged_method
                         AdamasV2::SourceSpan.new(revision, insertion.to_i64, insertion.to_i64 + 4)
                       else
                         rebase_span.call(node.name_span)
                       end
    named_call_block_clone_node(
      node,
      ref,
      children,
      span: rebase_span.call(node.span).not_nil!,
      name: forged_method ? "self" : node.name,
      name_span: forged_name_span,
      header_span: rebase_span.call(node.header_span),
      end_span: rebase_span.call(node.end_span),
      block_parameters: block_parameters
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

describe "named call arguments in one attached do block" do
  it "attaches a do block to a parenthesized direct call with named arguments" do
    source = <<-CRYSTAL
      def body(data)
        to_base64(data.to_slice, CHARS_STD, pad: true) do |byte|
          yield byte
        end
      end
      CRYSTAL
    result = named_call_block_parse(source, "parenthesized-named-call-do-block")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("to_base64")
    call.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "Path", "NamedArgument"])
    constant_path = tree.resolve(call.children[1])
    constant_path.kind.to_s.should eq("Path")
    named_call_block_source_text(result, constant_path.span).should eq("CHARS_STD")

    named = tree.resolve(call.children.last)
    named.kind.named_argument?.should be_true
    named.name.should eq("pad")
    tree.named_call_argument_member?(named.ref).should be_true
    value = tree.resolve(named.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    value.value.should eq("true")
    named_call_block_source_text(result, named.span).should eq("pad: true")

    block.kind.block?.should be_true
    block.children.size.should eq(1)
    yield_node = tree.resolve(block.children.first)
    yield_node.kind.yield?.should be_true
    named_call_block_source_text(result, wrapper.span).should eq(
      "to_base64(data.to_slice, CHARS_STD, pad: true) do |byte|\n    yield byte\n  end"
    )
  end

  it "attaches brace or do blocks to named direct and receiver calls" do
    rows = {
      {"receiver-do", "def run(receiver, data)\n  receiver.decode(data, strict: true) do |value|\n    value\n  end\nend\n", "receiver.decode(data, strict: true)", AdamasV2::CallForm::ReceiverParenthesized},
      {"direct-brace", "def run(data)\n  decode(data, strict: true) { |value| value }\nend\n", "decode(data, strict: true)", AdamasV2::CallForm::ParenthesizedDirect},
      {"receiver-brace", "def run(receiver, data)\n  receiver.decode(data, strict: true) { |value| value }\nend\n", "receiver.decode(data, strict: true)", AdamasV2::CallForm::ReceiverParenthesized},
    }

    rows.each do |label, source, call_text, form|
      result = named_call_block_parse(source, label)
      call = named_call_block_assert_named_call(
        result,
        source,
        "decode",
        call_text,
        form,
        "strict",
        "strict: true",
        [AdamasV2::SyntaxNodeKind::CallWithBlock]
      )
      tree = result.tree.not_nil!
      owners = tree.nodes.select do |node|
        node.kind.call_with_block? && node.children.first? == call.ref
      end
      owners.size.should eq(1)
      owner = owners.first
      owner.children.size.should eq(2)
      block = tree.resolve(owner.children.last)
      block.kind.block?.should be_true
      owner.span.start_byte.should eq(call.span.start_byte)
      owner.span.end_byte.should eq(block.span.end_byte)
      block_text = named_call_block_source_text(result, block.span)
      if label.ends_with?("-do")
        block_text.should start_with("do")
      else
        block_text.should start_with("{")
      end
    end
  end

  it "keeps named-value and outer do block owners source-distinct" do
    source = "def run\n  outer(callback: inner(value: 1) { |inner| inner }) do |outer|\n    outer\n  end\nend\n"
    result = named_call_block_parse(source, "nested-named-value-brace-and-outer-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(2)
    outer_wrapper = wrappers.find do |wrapper|
      tree.resolve(wrapper.children.first).name == "outer"
    end.not_nil!
    outer_call = tree.resolve(outer_wrapper.children.first)
    outer_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    outer_argument = tree.resolve(outer_call.children.first)
    outer_argument.kind.named_argument?.should be_true
    outer_argument.name.should eq("callback")
    tree.named_call_argument_member?(outer_argument.ref).should be_true
    inner_wrapper = tree.resolve(outer_argument.children.first)
    inner_wrapper.kind.call_with_block?.should be_true
    inner_call = tree.resolve(inner_wrapper.children.first)
    inner_call.name.should eq("inner")
    inner_argument = tree.resolve(inner_call.children.first)
    inner_argument.kind.named_argument?.should be_true
    inner_argument.name.should eq("value")
    tree.named_call_argument_member?(inner_argument.ref).should be_true

    outer_block = tree.resolve(outer_wrapper.children.last)
    inner_block = tree.resolve(inner_wrapper.children.last)
    outer_block.kind.block?.should be_true
    inner_block.kind.block?.should be_true
    named_call_block_source_text(result, outer_call.span).should eq(
      "outer(callback: inner(value: 1) { |inner| inner })"
    )
    named_call_block_source_text(result, outer_argument.span).should eq(
      "callback: inner(value: 1) { |inner| inner }"
    )
    named_call_block_source_text(result, inner_call.span).should eq("inner(value: 1)")
    named_call_block_source_text(result, inner_wrapper.span).should eq("inner(value: 1) { |inner| inner }")
    outer_wrapper.span.start_byte.should eq(outer_call.span.start_byte)
    outer_wrapper.span.end_byte.should eq(outer_block.span.end_byte)
    inner_wrapper.span.start_byte.should eq(inner_call.span.start_byte)
    inner_wrapper.span.end_byte.should eq(inner_block.span.end_byte)

    root = tree.resolve(tree.root)
    named_call_block_subtree(tree, root, "nested-named-call-owner-rebase")

    span_overrides = {} of Int32 => AdamasV2::SourceSpan
    span_overrides[outer_wrapper.ref.index.to_i32] = outer_call.span
    expect_raises(ArgumentError) do
      named_call_block_subtree(tree, root, "nested-named-call-wrapper-span-forgery", span_overrides)
    end

    do_source = <<-CRYSTAL
      def run
        outer(callback: inner(value: 1) do |inner|
          inner
        end) do |outer|
          outer
        end
      end
      CRYSTAL
    do_result = named_call_block_parse(do_source, "nested-named-call-do-do")
    do_result.status.should eq(AdamasV2::ParseStatus::Complete), do_result.issue.try(&.message)
    do_tree = do_result.tree.not_nil!
    do_wrappers = do_tree.nodes.select(&.kind.call_with_block?)
    do_wrappers.size.should eq(2)
    do_outer_wrapper = do_wrappers.find do |wrapper|
      do_tree.resolve(wrapper.children.first).name == "outer"
    end.not_nil!
    do_outer_call = do_tree.resolve(do_outer_wrapper.children.first)
    do_outer_argument = do_tree.resolve(do_outer_call.children.first)
    do_outer_argument.kind.named_argument?.should be_true
    do_tree.named_call_argument_member?(do_outer_argument.ref).should be_true
    do_inner_wrapper = do_tree.resolve(do_outer_argument.children.first)
    do_inner_wrapper.kind.call_with_block?.should be_true
    do_inner_call = do_tree.resolve(do_inner_wrapper.children.first)
    do_inner_call.name.should eq("inner")
    do_tree.resolve(do_inner_wrapper.children.last).kind.block?.should be_true
    do_tree.resolve(do_outer_wrapper.children.last).kind.block?.should be_true
    do_inner_wrapper.span.end_byte.should eq(do_tree.resolve(do_inner_wrapper.children.last).span.end_byte)
    do_outer_wrapper.span.end_byte.should eq(do_tree.resolve(do_outer_wrapper.children.last).span.end_byte)
  end

  it "keeps an explicit block argument incompatible with an attached do block" do
    source = "def run(handler)\n  consume(callback: true, &handler) do |value|\n    value\n  end\nend\n"
    named_call_block_assert_unsupported(source, "explicit-block-argument-plus-do")
  end

  it "admits direct and assignment RHS calls beneath a receiver-parenthesized callback" do
    source = <<-CRYSTAL
      class AttachedNamedCallProbe
        private def inspect(component_path, file)
          prepare
          callbacks.each_with_index() do |component, index|
            File.info?(component_path, follow_symlinks: false)
            result = file.info?(component_path, follow_symlinks: true)
          end
          finish
        end
      end
      CRYSTAL
    result = named_call_block_parse(source, "receiver-parenthesized-multiple-statements")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    callback = named_call_block_call(tree, "each_with_index", AdamasV2::CallForm::ReceiverParenthesized)
    callback_block = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.first == callback.ref
    end.not_nil!
    block = tree.resolve(callback_block.children[1])
    block.kind.block?.should be_true
    block.children.size.should eq(2)

    direct = named_call_block_call(tree, "info?", AdamasV2::CallForm::ReceiverParenthesized)
    direct.name_span.should_not be_nil
    named_call_block_source_text(result, direct.name_span.not_nil!).should eq("info?")
    direct_argument = named_call_block_named_argument(tree, "follow_symlinks")
    tree.named_call_argument_member?(direct_argument.ref).should be_true
    tree.resolve(block.children[0]).ref.should eq(direct.ref)

    assignment = tree.resolve(block.children[1])
    assignment.kind.assign?.should be_true
    assignment.children.size.should eq(2)
    assigned_call = tree.resolve(assignment.children[1])
    assigned_call.kind.call?.should be_true
    assigned_call.name.should eq("info?")
    assigned_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    assigned_receiver = tree.resolve(assigned_call.children.first)
    assigned_receiver.kind.var?.should be_true
    assigned_receiver.name.should eq("file")
    assigned_argument = assigned_call.children.map { |ref| tree.resolve(ref) }
      .find { |node| node.kind.named_argument? }.not_nil!
    tree.named_call_argument_member?(assigned_argument.ref).should be_true

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "inspect" }.not_nil!
    body = tree.resolve(method.children[1])
    body.kind.method_body?.should be_true
    body.children.size.should eq(1)
    expressions = tree.resolve(body.children.first)
    expressions.kind.expressions?.should be_true
    expressions.children.size.should eq(3)
    expressions.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "CallWithBlock", "Call"])

    visibility = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children.first == method.ref }.not_nil!
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
  end

  it "admits a childless implicit callback and a protected method owner" do
    source = <<-CRYSTAL
      class ImplicitAttachedNamedCallProbe
        protected def inspect
          each do |entry|
            decode(key: entry)
          end
        end
      end
      CRYSTAL
    result = named_call_block_parse(source, "implicit-protected-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    callback_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    callback = tree.resolve(callback_block.children.first)
    callback.call_form.should eq(AdamasV2::CallForm::Implicit)
    callback.children.should be_empty
    callback.name.should eq("each")
    block = tree.resolve(callback_block.children[1])
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    decode = named_call_block_call(tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    argument = named_call_block_named_argument(tree, "key")
    tree.resolve(block.children.first).ref.should eq(decode.ref)
    tree.named_call_argument_member?(argument.ref).should be_true
    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
  end

  it "admits multiple independent callback owners in one module method" do
    source = <<-CRYSTAL
      module MultipleAttachedNamedCallProbe
        def inspect(component_path, file)
          components.each do |component|
            decode(key: component)
          end
          paths.each do |path|
            File.info?(component_path, follow_symlinks: false)
          end
        end
      end
      CRYSTAL
    result = named_call_block_parse(source, "multiple-independent-module-callbacks")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    callbacks = tree.nodes.select(&.kind.call_with_block?)
    callbacks.size.should eq(2)
    call_names = [] of String
    callbacks.each do |callback_block|
      block = tree.resolve(callback_block.children[1])
      block.kind.block?.should be_true
      block.children.size.should eq(1)
      statement = tree.resolve(block.children.first)
      call = if statement.kind.assign?
               tree.resolve(statement.children[1])
             else
               statement
             end
      call.kind.call?.should be_true
      call_name = call.name.not_nil!
      call_name.in?("decode", "info?").should be_true
      call_names << call_name
      named_argument = call.children.map { |ref| tree.resolve(ref) }
        .find(&.kind.named_argument?).not_nil!
      tree.named_call_argument_member?(named_argument.ref).should be_true
    end
    call_names.sort.should eq(["decode", "info?"])

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "inspect" }.not_nil!
    body = tree.resolve(method.children[1])
    expressions = tree.resolve(body.children.first)
    expressions.kind.expressions?.should be_true
    expressions.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["CallWithBlock", "CallWithBlock"])
  end

  it "admits source-bound target receivers and a chained callback receiver" do
    source = <<-CRYSTAL
      class NamedCallReceiverVariantsProbe
        def inspect(component_path)
          callbacks.each do
            file.info?(component_path, follow_symlinks: false)
          end
          callbacks.select(component_path).each do
            @file.info?(component_path, follow_symlinks: true)
          end
        end
      end
      CRYSTAL
    result = named_call_block_parse(source, "target-receivers-and-chained-callback")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    calls = tree.nodes.select { |node| node.kind.call? && node.name == "info?" }
      .sort_by(&.span.start_byte)
    calls.size.should eq(2)
    calls.each do |call|
      call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      call.name_span.should_not be_nil
      named_argument = call.children.map { |ref| tree.resolve(ref) }
        .find(&.kind.named_argument?).not_nil!
      tree.named_call_argument_member?(named_argument.ref).should be_true
    end

    unbound_receiver = tree.resolve(calls[0].children.first)
    unbound_receiver.kind.call?.should be_true
    unbound_receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    unbound_receiver.name.should eq("file")
    instance_receiver = tree.resolve(calls[1].children.first)
    instance_receiver.kind.to_s.should eq("InstanceVariable")
    instance_receiver.name.should eq("@file")

    chained_callback = tree.nodes.find do |node|
      next false unless node.kind.call? && node.name == "each" && node.call_form == AdamasV2::CallForm::Receiver
      receiver = tree.resolve(node.children.first)
      receiver.kind.call? && receiver.name == "select"
    end.not_nil!
    callback_block = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.first == chained_callback.ref
    end.not_nil!
    receiver = tree.resolve(chained_callback.children.first)
    receiver.kind.call?.should be_true
    receiver.name.should eq("select")
  end

  it "keeps ordinary named calls admitted outside the callback route" do
    source = "class OrdinaryNamedCallProbe\n  def run\n    decode(key: 1)\n  end\nend\n"
    result = named_call_block_parse(source, "ordinary-method-call")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    argument = named_call_block_named_argument(tree, "key")
    tree.named_call_argument_member?(argument.ref).should be_true
  end

  it "admits source-owned path receivers across root, control, and block expression slots" do
    sources = {
      {"top-level-path-receiver", "File.info?(component_path, follow_symlinks: false)\n"},
      {"nested-control-body", "class NamedCallControlOwnerProbe\n  def run(component_path)\n    callbacks.each do\n      if component_path\n        File.info?(component_path, follow_symlinks: false)\n      end\n    end\n  end\nend\n"},
      {"nested-do-body", "class NamedCallNestedDoOwnerProbe\n  def run(component_path)\n    callbacks.each do\n      nested.each do\n        File.info?(component_path, follow_symlinks: false)\n      end\n    end\n  end\nend\n"},
      {"brace-body", "class NamedCallBraceOwnerProbe\n  def run(component_path)\n    callbacks.each { |entry| File.info?(component_path, follow_symlinks: false) }\n  end\nend\n"},
      {"outer-call-assigned", "class NamedCallAssignmentOwnerProbe\n  def run(component_path)\n    result = callbacks.each do\n      File.info?(component_path, follow_symlinks: false)\n    end\n  end\nend\n"},
      {"control-owned-callback", "class NamedCallControlCallbackProbe\n  def run(component_path)\n    if component_path\n      callbacks.each do\n        File.info?(component_path, follow_symlinks: false)\n      end\n    end\n  end\nend\n"},
      {"receiver-method-typed", "class NamedCallReceiverMethodTypedProbe\n  def self.run(component_path : String) : Int32\n    callbacks.each do\n      File.info?(component_path, follow_symlinks: false)\n    end\n  end\nend\n"},
    }
    sources.each do |label, source|
      contexts = case label
                 when "nested-control-body", "control-owned-callback"
                   [AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::CallWithBlock]
                 when "nested-do-body"
                   [AdamasV2::SyntaxNodeKind::CallWithBlock, AdamasV2::SyntaxNodeKind::CallWithBlock]
                 when "brace-body", "outer-call-assigned"
                   [AdamasV2::SyntaxNodeKind::Block, AdamasV2::SyntaxNodeKind::CallWithBlock]
                 when "receiver-method-typed"
                   [AdamasV2::SyntaxNodeKind::MethodBody, AdamasV2::SyntaxNodeKind::MethodDef,
                    AdamasV2::SyntaxNodeKind::CallWithBlock]
                 else
                   [] of AdamasV2::SyntaxNodeKind
                 end
      result = named_call_block_parse(source, label)
      named_call_block_assert_named_call(
        result,
        source,
        "info?",
        "File.info?(component_path, follow_symlinks: false)",
        AdamasV2::CallForm::ReceiverParenthesized,
        "follow_symlinks",
        "follow_symlinks: false",
        contexts
      )
    end
  end

  it "admits a named-call brace body without a pipe header" do
    source = "class NamedCallBraceWithoutParameterProbe\n  def run(component_path)\n    callbacks.each { File.info?(component_path, follow_symlinks: false) }\n  end\nend\n"
    result = named_call_block_parse(source, "brace-body-without-pipe-parameter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    wrapper = tree.nodes.find do |node|
      next false unless node.kind.call_with_block?
      tree.resolve(node.children.first).name == "each"
    end.not_nil!
    wrapper.children.size.should eq(2)
    owner = tree.resolve(wrapper.children.first)
    owner.call_form.should eq(AdamasV2::CallForm::Receiver)
    owner.name.should eq("each")
    receiver = tree.resolve(owner.children.first)
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    receiver.name.should eq("callbacks")

    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.header_span.should be_nil
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    named_body = named_call_block_assert_named_call(
      result,
      source,
      "info?",
      "File.info?(component_path, follow_symlinks: false)",
      AdamasV2::CallForm::ReceiverParenthesized,
      "follow_symlinks",
      "follow_symlinks: false",
      [AdamasV2::SyntaxNodeKind::CallWithBlock, AdamasV2::SyntaxNodeKind::Block]
    )
    tree.resolve(block.children.first).ref.should eq(named_body.ref)
  end

  it "publishes named calls in nested control, operator-assignment, grouping, and assignment RHS slots" do
    sources = {
      {"call-under-inner-if", "class NamedCallInnerIfProbe\n  def run(component_path)\n    callbacks.each do\n      if true\n        decode(key: component_path)\n      end\n    end\n  end\nend\n"},
      {"opassign-target", "class NamedCallOpAssignProbe\n  def run(component_path)\n    result = component_path\n    callbacks.each do\n      result += decode(key: component_path)\n    end\n  end\nend\n"},
      {"parenthesized-rhs", "class NamedCallParenthesizedTargetProbe\n  def run(component_path)\n    callbacks.each do\n      result = (decode(key: component_path))\n    end\n  end\nend\n"},
      {"assignment-rhs-if-with-else", "class NamedCallNestedAssignWithElseProbe\n  def run(component_path)\n    callbacks.each do\n      result = if true\n        decode(key: component_path)\n      else\n        component_path\n      end\n    end\n  end\nend\n"},
    }
    sources.each do |label, source|
      contexts = case label
                 when "call-under-inner-if"
                   [AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::CallWithBlock]
                 when "opassign-target"
                   [AdamasV2::SyntaxNodeKind::OpAssign, AdamasV2::SyntaxNodeKind::CallWithBlock]
                 when "parenthesized-rhs"
                   [AdamasV2::SyntaxNodeKind::ExpressionsParen, AdamasV2::SyntaxNodeKind::Assign,
                    AdamasV2::SyntaxNodeKind::CallWithBlock]
                 else
                   [AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Assign,
                    AdamasV2::SyntaxNodeKind::CallWithBlock]
                 end
      result = named_call_block_parse(source, label)
      named_call_block_assert_named_call(
        result,
        source,
        "decode",
        "decode(key: component_path)",
        AdamasV2::CallForm::ParenthesizedDirect,
        "key",
        "key: component_path",
        contexts
      )
    end
  end

  it "publishes an assignment RHS If without else inside a named-call do body" do
    source = "class NamedCallNestedAssignWithoutElseProbe\n  def run(component_path)\n    callbacks.each do\n      result = if true\n        decode(key: component_path)\n      end\n    end\n  end\nend\n"
    result = named_call_block_parse(source, "assignment-rhs-if-without-else")
    call = named_call_block_assert_named_call(
      result,
      source,
      "decode",
      "decode(key: component_path)",
      AdamasV2::CallForm::ParenthesizedDirect,
      "key",
      "key: component_path",
      [AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Assign,
       AdamasV2::SyntaxNodeKind::CallWithBlock]
    )
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        tree.resolve(node.children[0]).kind.var? && tree.resolve(node.children[0]).name == "result"
    end.not_nil!
    target = tree.resolve(assignment.children[0])
    target.name.should eq("result")
    target.span.start_byte.should eq(source.byte_index("result").not_nil!.to_i64)
    named_call_block_source_text(result, target.span).should eq("result")
    assignment.span.start_byte.should eq(target.span.start_byte)
    assigned_if = tree.resolve(assignment.children[1])
    assigned_if.kind.if?.should be_true
    assigned_if.children.size.should eq(3)
    condition = tree.resolve(assigned_if.children[0])
    condition.kind.bool_literal?.should be_true
    named_call_block_source_text(result, condition.span).should eq("true")
    tree.resolve(assigned_if.children[1]).ref.should eq(call.ref)
    ending = assigned_if.end_span.not_nil!
    implicit_else = tree.resolve(assigned_if.children[2])
    implicit_else.kind.nop?.should be_true
    implicit_else.children.empty?.should be_true
    implicit_else.span.start_byte.should eq(ending.start_byte)
    implicit_else.span.end_byte.should eq(ending.start_byte)
    named_call_block_source_text(result, ending).should eq("end")
    assigned_if.span.start_byte.should eq(source.byte_index("if true").not_nil!.to_i64)
    assigned_if.span.end_byte.should eq(ending.end_byte)
    named_call_block_source_text(result, assigned_if.span).should eq(
      "if true\n        decode(key: component_path)\n      end"
    )
    assignment.span.end_byte.should eq(assigned_if.span.end_byte)
    named_call_block_source_text(result, assignment.span).should eq(
      "result = if true\n        decode(key: component_path)\n      end"
    )
  end

  it "admits ordinary untyped root methods and keeps receiver methods tree-free" do
    source = "def run(component_path)\n  callbacks.each do\n    File.info?(component_path, follow_symlinks: false)\n  end\nend\n"
    result = named_call_block_parse(source, "untyped-root-method")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method = tree.resolve(tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("run")
    named_call_block_source_text(result, method.span).should eq(source.chomp("\n"))
    method.children.size.should eq(2)
    signature = tree.resolve(method.children[0])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("component_path")
    named_call_block_source_text(result, parameter.name_span.not_nil!).should eq("component_path")
    body = tree.resolve(method.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)

    named_call_block_assert_named_call(
      result,
      source,
      "info?",
      "File.info?(component_path, follow_symlinks: false)",
      AdamasV2::CallForm::ReceiverParenthesized,
      "follow_symlinks",
      "follow_symlinks: false",
      [AdamasV2::SyntaxNodeKind::MethodBody, AdamasV2::SyntaxNodeKind::MethodDef,
       AdamasV2::SyntaxNodeKind::CallWithBlock]
    )

    receiver_source = "class NamedCallReceiverMethodProbe\n  def self.run(component_path)\n    callbacks.each do\n      File.info?(component_path, follow_symlinks: false)\n    end\n  end\nend\n"
    receiver_result = named_call_block_parse(receiver_source, "untyped-receiver-method")
    receiver_result.status.should eq(AdamasV2::ParseStatus::Complete), receiver_result.issue.try(&.message)
    receiver_tree = receiver_result.tree.not_nil!
    receiver_method = receiver_tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    receiver_tree.resolve(receiver_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver_signature = receiver_tree.resolve(receiver_method.children[1])
    receiver_signature.children.size.should eq(1)
    receiver_parameter = receiver_tree.resolve(receiver_signature.children.first)
    receiver_parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    receiver_parameter.name.should eq("component_path")
    named_call_block_assert_named_call(
      receiver_result,
      receiver_source,
      "info?",
      "File.info?(component_path, follow_symlinks: false)",
      AdamasV2::CallForm::ReceiverParenthesized,
      "follow_symlinks",
      "follow_symlinks: false",
      [AdamasV2::SyntaxNodeKind::MethodBody, AdamasV2::SyntaxNodeKind::MethodDef,
       AdamasV2::SyntaxNodeKind::CallWithBlock]
    )
  end

  it "rejects a detached Path-receiver named call at tree sealing" do
    source = <<-CRYSTAL
      class DetachedPathReceiverProbe
        def inspect(component_path)
          callbacks.each do
            File.info?(component_path, follow_symlinks: false)
          end
        end
      end
      CRYSTAL
    parsed = named_call_block_parse(source, "detached-path-receiver")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    direct_call = named_call_block_call(tree, "info?", AdamasV2::CallForm::ReceiverParenthesized)
    error = expect_raises(ArgumentError) do
      named_call_block_subtree(tree, direct_call, "detached-path-receiver-call")
    end
    error.message.should eq("NamedArgument must match one source-authenticated parenthesized method-call argument")
  end

  it "rejects visibility pruning and forged self-receiver omission at tree sealing" do
    source = <<-CRYSTAL
      class AttachedHeaderForgeryProbe
        private def inspect(component_path)
          callbacks.each do
            decode(key: component_path)
          end
        end
      end
      CRYSTAL
    parsed = named_call_block_parse(source, "forged-method-header-and-visibility")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "inspect" }.not_nil!
    visibility = tree.nodes.find do |node|
      node.kind.visibility_modifier? && node.children.first? == method.ref
    end.not_nil!

    visibility_error = expect_raises(ArgumentError) do
      named_call_block_without_visibility_wrapper(tree, visibility, "pruned-private-wrapper")
    end
    visibility_error.message.should eq("NamedArgument must match one source-authenticated parenthesized method-call argument")

    receiver_error = expect_raises(ArgumentError) do
      named_call_block_spoof_receiver_free_method(
        tree,
        method,
        source,
        "omitted-self-receiver-header"
      )
    end
    receiver_error.message.should eq("MethodDef requires its exact name, signature, body, and owned end")
  end
end
