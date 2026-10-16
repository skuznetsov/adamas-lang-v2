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
    named_call_block_clone_node(node, refs[node.ref.index.to_i32], children)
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

  it "returns typed tree-free refusal for path receivers outside one direct nominal do body" do
    sources = {
      {"top-level-path-receiver", "File.info?(component_path, follow_symlinks: false)\n"},
      {"nested-control-body", "class NamedCallControlOwnerProbe\n  def run(component_path)\n    callbacks.each do\n      if component_path\n        File.info?(component_path, follow_symlinks: false)\n      end\n    end\n  end\nend\n"},
      {"nested-do-body", "class NamedCallNestedDoOwnerProbe\n  def run(component_path)\n    callbacks.each do\n      nested.each do\n        File.info?(component_path, follow_symlinks: false)\n      end\n    end\n  end\nend\n"},
      {"brace-body", "class NamedCallBraceOwnerProbe\n  def run(component_path)\n    callbacks.each { File.info?(component_path, follow_symlinks: false) }\n  end\nend\n"},
      {"outer-call-assigned", "class NamedCallAssignmentOwnerProbe\n  def run(component_path)\n    result = callbacks.each do\n      File.info?(component_path, follow_symlinks: false)\n    end\n  end\nend\n"},
      {"control-owned-callback", "class NamedCallControlCallbackProbe\n  def run(component_path)\n    if component_path\n      callbacks.each do\n        File.info?(component_path, follow_symlinks: false)\n      end\n    end\n  end\nend\n"},
      {"top-level-method", "def run(component_path)\n  callbacks.each do\n    File.info?(component_path, follow_symlinks: false)\n  end\nend\n"},
      {"receiver-method-untyped", "class NamedCallReceiverMethodProbe\n  def self.run(component_path)\n    callbacks.each do\n      File.info?(component_path, follow_symlinks: false)\n    end\n  end\nend\n"},
      {"receiver-method-typed", "class NamedCallReceiverMethodTypedProbe\n  def self.run(component_path : String) : Int32\n    callbacks.each do\n      File.info?(component_path, follow_symlinks: false)\n    end\n  end\nend\n"},
    }
    sources.each do |label, source|
      if label == "receiver-method-untyped"
        named_call_block_assert_unsupported(source, label, "component_path")
      elsif label == "receiver-method-typed"
        named_call_block_assert_unsupported(source, label, "follow_symlinks")
      else
        named_call_block_assert_unsupported(source, label)
      end
    end
  end

  it "requires source-authenticated direct statement or simple assignment RHS slots" do
    sources = {
      {"call-under-inner-if", "class NamedCallInnerIfProbe\n  def run(component_path)\n    callbacks.each do\n      if true\n        decode(key: component_path)\n      end\n    end\n  end\nend\n"},
      {"opassign-target", "class NamedCallOpAssignProbe\n  def run(component_path)\n    result = component_path\n    callbacks.each do\n      result += decode(key: component_path)\n    end\n  end\nend\n"},
      {"parenthesized-rhs", "class NamedCallParenthesizedTargetProbe\n  def run(component_path)\n    callbacks.each do\n      result = (decode(key: component_path))\n    end\n  end\nend\n"},
      {"assignment-not-direct-block-child", "class NamedCallNestedAssignProbe\n  def run(component_path)\n    callbacks.each do\n      result = if true\n        decode(key: component_path)\n      end\n    end\n  end\nend\n"},
    }
    sources.each do |label, source|
      named_call_block_assert_unsupported(source, label)
    end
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
    error.message.should eq("named call arguments require one direct nominal do-block owner")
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
    visibility_error.message.should eq("named call arguments require one direct nominal do-block owner")

    receiver_error = expect_raises(ArgumentError) do
      named_call_block_spoof_receiver_free_method(
        tree,
        method,
        source,
        "omitted-self-receiver-header"
      )
    end
    receiver_error.message.should eq("named call arguments require one direct nominal do-block owner")
  end
end
