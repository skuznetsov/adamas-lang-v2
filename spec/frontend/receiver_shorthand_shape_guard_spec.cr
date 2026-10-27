require "../spec_helper"

private def receiver_shorthand_shape_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-shorthand-shape", "mem://receiver-shorthand-shape/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_shorthand_shape_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_shorthand_shape_append_postorder(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  visited : Array(Int64),
  ordered : Array(AdamasV2::SyntaxNode),
) : Nil
  return if visited.includes?(ref.index)

  visited << ref.index
  node = tree.resolve(ref)
  node.children.reverse.each do |child|
    receiver_shorthand_shape_append_postorder(tree, child, visited, ordered)
  end
  ordered << node
end

private def receiver_shorthand_shape_rehome(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  target_call : AdamasV2::NodeRef,
  mutation : Symbol = :none,
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(tree.revision.byte_size)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "receiver-shorthand-shape-#{label}")
  ordered = [] of AdamasV2::SyntaxNode
  receiver_shorthand_shape_append_postorder(tree, tree.root, ([] of Int64), ordered)

  stolen_named_ref : AdamasV2::NodeRef? = nil
  stolen_inner_call_ref : AdamasV2::NodeRef? = nil
  nested_block_wrapper_ref : AdamasV2::NodeRef? = nil
  outer_marker_start : Int64? = nil
  inner_marker_start : Int64? = nil
  if mutation == :steal_nested_named
    stolen_named = tree.nodes.find { |node| node.kind.to_s == "NamedArgument" && node.name == "tag" }.not_nil!
    stolen_inner_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "map" && node.ref != target_call && node.children.includes?(stolen_named.ref)
    end.not_nil!
    stolen_inner_call_ref = stolen_inner_call.ref
    stolen_named_ref = stolen_named.ref
  elsif mutation == :retarget_nested_placeholder
    first_marker = source.index("&.").not_nil!.to_i64
    outer_marker_start = first_marker
    inner_marker_start = source.index("&.", first_marker.to_i32 + 2).not_nil!.to_i64
  elsif mutation == :rehome_inner_do_to_command
    nested_wrapper = tree.nodes.find do |candidate|
      next false unless candidate.kind.call_with_block? && candidate.children.size == 2

      nested_call = tree.resolve(candidate.children.first)
      nested_call.kind.call? && nested_call.name == "inspect"
    end.not_nil!
    nested_block_wrapper_ref = nested_wrapper.ref
  end

  nodes = [] of AdamasV2::SyntaxNode
  refs = {} of Int64 => AdamasV2::NodeRef
  stolen_block_ref = nil.as(AdamasV2::NodeRef?)
  mutated_bound_var_count = 0
  mutation_target_start = source.index("item.positive?").try(&.to_i64)
  rehome_span = ->(span : AdamasV2::SourceSpan?) {
    span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
  }

  ordered.each do |node|
    children = node.children.map { |child| refs[child.index] }
    kind = node.kind
    call_form = node.call_form
    name = node.name
    name_span = node.name_span
    if mutation == :steal_nested_named && node.ref == stolen_inner_call_ref
      stolen_child = refs[stolen_named_ref.not_nil!.index]
      children.reject! { |child| child == stolen_child }
    elsif mutation == :rehome_inner_do_to_command && node.ref == nested_block_wrapper_ref
      # Remove the inner do wrapper so its exact source-owned Block can be
      # tested against the outer command call as a separate owner.
      stolen_block_ref = refs[node.children.last.index]
      refs[node.ref.index] = refs[node.children.first.index]
      next
    elsif node.ref == target_call
      case mutation
      when :drop_final_block
        children.pop
      when :move_block_before_prefix
        block = children.pop
        prefix_index = call_form == AdamasV2::CallForm::ParenthesizedDirectShorthand ? 0 : 1
        children.insert(prefix_index, block)
      when :duplicate_final_block
        children << children.last
      when :nonfinal_block
        prefix_index = call_form == AdamasV2::CallForm::ParenthesizedDirectShorthand ? 0 : 1
        prefix = nodes[children[prefix_index].index.to_i32]
        duplicate_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
        nodes << AdamasV2::SyntaxNode.new(
          duplicate_ref,
          prefix.kind,
          AdamasV2::SourceSpan.new(revision, prefix.span.start_byte, prefix.span.end_byte),
          prefix.name,
          prefix.value,
          ([] of AdamasV2::NodeRef),
          prefix.call_form,
          rehome_span.call(prefix.name_span),
          prefix.path_is_absolute,
          prefix.is_struct,
          prefix.is_abstract,
          prefix.visibility,
          rehome_span.call(prefix.end_span),
          prefix.integer_literal,
          prefix.block_parameters.map do |parameter|
            AdamasV2::BlockParameterMetadata.new(
              parameter.name,
              AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
            )
          end,
          rehome_span.call(prefix.header_span)
        )
        children << duplicate_ref
      when :swap_receiver_and_argument
        first = children[0]
        children[0] = children[1]
        children[1] = first
      when :legacy_form
        call_form = AdamasV2::CallForm::ReceiverParenthesizedShorthand
      when :super_name
        name = "super"
      when :steal_nested_named
        # Move the inner named entry to the outer call while preserving the
        # named entry's value subtree and all source/revision geometry.
        children.insert(children.size - 1, refs[stolen_named_ref.not_nil!.index])
      when :method_body_prefix, :function_body_prefix, :method_body_receiver, :function_body_receiver
        receiver_wrapper = mutation.in?(:method_body_receiver, :function_body_receiver)
        wrapped_index = if receiver_wrapper
                          0
                        else
                          call_form == AdamasV2::CallForm::ParenthesizedDirectShorthand ? 0 : 1
                        end
        wrapped_ref = children[wrapped_index]
        wrapped = nodes[wrapped_ref.index.to_i32]
        method_body_wrapper = mutation.in?(:method_body_prefix, :method_body_receiver)
        wrapper_kind = method_body_wrapper ? AdamasV2::SyntaxNodeKind::MethodBody : AdamasV2::SyntaxNodeKind::FunctionBody
        wrapper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
        nodes << AdamasV2::SyntaxNode.new(
          wrapper_ref,
          wrapper_kind,
          AdamasV2::SourceSpan.new(revision, wrapped.span.start_byte, wrapped.span.end_byte),
          nil,
          nil,
          [wrapped_ref],
          nil,
          nil,
          false,
          false,
          false,
          nil,
          nil,
          nil,
          ([] of AdamasV2::BlockParameterMetadata),
          nil
        )
        children[wrapped_index] = wrapper_ref
      end
    elsif mutation == :shift_placeholder && node.kind.implicit_block_receiver?
      # Move the zero-width placeholder from the authored dot to the ampersand.
      shifted = node.span.start_byte - 1
      span = AdamasV2::SourceSpan.new(revision, shifted, shifted)
      ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      nodes << AdamasV2::SyntaxNode.new(
        ref,
        node.kind,
        span,
        node.name,
        node.value,
        children,
        call_form,
        rehome_span.call(node.name_span),
        node.path_is_absolute,
        node.is_struct,
        node.is_abstract,
        node.visibility,
        rehome_span.call(node.end_span),
        node.integer_literal,
        node.block_parameters.map do |parameter|
          AdamasV2::BlockParameterMetadata.new(
            parameter.name,
            AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
          )
        end,
        rehome_span.call(node.header_span)
      )
      refs[node.ref.index] = ref
      next
    end

    if mutation == :method_block_bound_var_to_call && node.kind.var? && node.name == "item" &&
       node.span.start_byte == mutation_target_start
      receiver_shorthand_shape_text(revision, node.span).should eq("item")
      kind = AdamasV2::SyntaxNodeKind::Call
      call_form = AdamasV2::CallForm::Implicit
      name_span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
      mutated_bound_var_count += 1
    end

    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    span = if mutation == :retarget_nested_placeholder && node.kind.implicit_block_receiver? &&
              node.span.start_byte == inner_marker_start.not_nil! + 1
             point = outer_marker_start.not_nil! + 1
             AdamasV2::SourceSpan.new(revision, point, point)
           elsif mutation == :rehome_inner_do_to_command && node.kind.shorthand_block?
             body = nodes[children.first.index.to_i32]
             AdamasV2::SourceSpan.new(revision, node.span.start_byte, body.span.end_byte)
           elsif mutation == :rehome_inner_do_to_command && node.ref == target_call
             last_argument = nodes[children.last.index.to_i32]
             AdamasV2::SourceSpan.new(revision, node.span.start_byte, last_argument.span.end_byte)
           else
             AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
           end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      span,
      name,
      node.value,
      children,
      call_form,
      rehome_span.call(name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      rehome_span.call(node.end_span),
      node.integer_literal,
      parameters,
      rehome_span.call(node.header_span)
    )
    refs[node.ref.index] = ref

    if mutation == :rehome_inner_do_to_command && node.ref == target_call
      block_ref = stolen_block_ref.not_nil!
      block = nodes[block_ref.index.to_i32]
      wrapper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      nodes << AdamasV2::SyntaxNode.new(
        wrapper_ref,
        AdamasV2::SyntaxNodeKind::CallWithBlock,
        AdamasV2::SourceSpan.new(revision, span.start_byte, block.span.end_byte),
        nil,
        nil,
        [ref, block_ref],
        nil,
        nil,
        false,
        false,
        false,
        nil,
        nil,
        nil,
        ([] of AdamasV2::BlockParameterMetadata),
        nil
      )
      refs[node.ref.index] = wrapper_ref
    end
  end

  if mutation == :method_block_bound_var_to_call
    mutated_bound_var_count.should eq(1)
  end

  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index], nodes)
end

private def receiver_shorthand_shape_call(
  tree : AdamasV2::SyntaxTree,
  source : String,
  spelling : String,
  form : AdamasV2::CallForm,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.call_form == form && receiver_shorthand_shape_text(tree.revision, node.span) == spelling
  end.not_nil!
end

private def receiver_shorthand_shape_assert_call!(
  tree : AdamasV2::SyntaxTree,
  source : String,
  spelling : String,
  form : AdamasV2::CallForm,
  expected_name : String? = nil,
) : AdamasV2::SyntaxNode
  call = receiver_shorthand_shape_call(tree, source, spelling, form)
  expected_name ||= form == AdamasV2::CallForm::ReceiverParenthesizedShorthand ? "map" : "collect"
  call.name.should eq(expected_name)
  receiver_shorthand_shape_text(tree.revision, call.span).should eq(spelling)

  block_ref = call.children.last
  block = tree.resolve(block_ref)
  block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
  receiver_shorthand_shape_text(tree.revision, block.span).should eq("&.positive?")
  block.children.size.should eq(1)
  body = tree.resolve(block.children.first)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  body.call_form.should eq(AdamasV2::CallForm::Receiver)
  body.name.should eq("positive?")
  body.children.size.should eq(1)
  placeholder = tree.resolve(body.children.first)
  placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
  placeholder.span.start_byte.should eq(block.span.start_byte + 1)
  placeholder.span.end_byte.should eq(placeholder.span.start_byte)
  if form.in?(AdamasV2::CallForm::ImplicitArguments, AdamasV2::CallForm::ReceiverCommandArguments)
    block.span.end_byte.should eq(call.span.end_byte)
  else
    block.span.end_byte.should be < call.span.end_byte
  end

  case form
  when AdamasV2::CallForm::ParenthesizedDirectShorthand
    call.children.size.should eq(2)
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_shorthand_shape_text(tree.revision, argument.span).should eq("1")
  when AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    call.children.size.should eq(3)
    receiver = tree.resolve(call.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("items")
    argument = tree.resolve(call.children[1])
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_shorthand_shape_text(tree.revision, argument.span).should eq("1")
  when AdamasV2::CallForm::ImplicitArguments
    call.children.size.should eq(3)
    argument = tree.resolve(call.children[0])
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq("value")
    receiver_shorthand_shape_text(tree.revision, argument.span).should eq("value")
    separator = tree.resolve(call.children[1])
    separator.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    receiver_shorthand_shape_text(tree.revision, separator.span).should eq("\", \"")
  when AdamasV2::CallForm::ReceiverCommandArguments
    call.children.size.should eq(4)
    receiver = tree.resolve(call.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")
    argument = tree.resolve(call.children[1])
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq("value")
    separator = tree.resolve(call.children[2])
    separator.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    receiver_shorthand_shape_text(tree.revision, separator.span).should eq("\", \"")
  when AdamasV2::CallForm::ReceiverParenthesizedShorthand
    call.children.size.should eq(2)
    tree.resolve(call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  else
    raise "unexpected receiver shorthand form #{form}"
  end
  call
end

describe "receiver shorthand immutable shape guards" do
  it "publishes exact direct, receiver-with-arguments, and legacy child layouts after reverse allocation" do
    direct_source = "class Owner\n  def direct : Bool\n    collect(1, &.positive?)\n  end\nend\n"
    direct = receiver_shorthand_shape_parse(direct_source, "direct-shorthand")
    direct.status.should eq(AdamasV2::ParseStatus::Complete), direct.issue.try(&.message)
    direct_tree = direct.tree.not_nil!
    direct_call = receiver_shorthand_shape_assert_call!(
      direct_tree,
      direct_source,
      "collect(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand
    )
    reverse_direct = receiver_shorthand_shape_rehome(
      direct_tree,
      direct_source,
      "direct-reverse-allocation",
      direct_call.ref
    )
    receiver_shorthand_shape_assert_call!(
      reverse_direct,
      direct_source,
      "collect(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand
    )
    reverse_direct.nodes.last.ref.should eq(reverse_direct.root)

    receiver_source = "class Owner\n  def receiver(items : Items) : Bool\n    items.collect(1, &.positive?)\n  end\nend\n"
    receiver = receiver_shorthand_shape_parse(receiver_source, "receiver-shorthand-arguments")
    receiver.status.should eq(AdamasV2::ParseStatus::Complete), receiver.issue.try(&.message)
    receiver_tree = receiver.tree.not_nil!
    receiver_call = receiver_shorthand_shape_assert_call!(
      receiver_tree,
      receiver_source,
      "items.collect(1, &.positive?)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
    reverse_receiver = receiver_shorthand_shape_rehome(
      receiver_tree,
      receiver_source,
      "receiver-reverse-allocation",
      receiver_call.ref
    )
    receiver_shorthand_shape_assert_call!(
      reverse_receiver,
      receiver_source,
      "items.collect(1, &.positive?)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
    reverse_receiver.nodes.last.ref.should eq(reverse_receiver.root)

    legacy_source = "class Owner\n  def legacy(items : Items) : Bool\n    items.map(&.positive?)\n  end\nend\n"
    legacy = receiver_shorthand_shape_parse(legacy_source, "legacy-receiver-shorthand")
    legacy.status.should eq(AdamasV2::ParseStatus::Complete), legacy.issue.try(&.message)
    receiver_shorthand_shape_assert_call!(
      legacy.tree.not_nil!,
      legacy_source,
      "items.map(&.positive?)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthand
    )
  end

  it "rejects malformed final-block order" do
    fixtures = {
      {"class DirectOwner\n  def call : Bool\n    collect(1, &.positive?)\n  end\nend\n", "collect(1, &.positive?)", AdamasV2::CallForm::ParenthesizedDirectShorthand},
      {"class ReceiverOwner\n  def call(items : Items) : Bool\n    items.collect(1, &.positive?)\n  end\nend\n", "items.collect(1, &.positive?)", AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments},
    }

    fixtures.each_with_index do |(source, spelling, form), index|
      result = receiver_shorthand_shape_parse(source, "child-order-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      call = receiver_shorthand_shape_assert_call!(tree, source, spelling, form)

      {
        :drop_final_block,
        :move_block_before_prefix,
        :duplicate_final_block,
        :nonfinal_block,
      }.each do |mutation|
        expect_raises(ArgumentError) do
          receiver_shorthand_shape_rehome(tree, source, "#{index}-#{mutation}", call.ref, mutation)
        end
      end

      if form == AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
        expect_raises(ArgumentError) do
          receiver_shorthand_shape_rehome(tree, source, "wrong-call-form", call.ref, :legacy_form)
        end
        expect_raises(ArgumentError) do
          receiver_shorthand_shape_rehome(tree, source, "receiver-prefix-reordered", call.ref, :swap_receiver_and_argument)
        end
      end
    end
  end

  it "authenticates command-call shorthand as the final source-owned child" do
    source = "class CommandOwner\n  def call(value : Int32)\n    join value, \", \", &.positive?\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "command-final-block-order")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    spelling = "join value, \", \", &.positive?"
    call = receiver_shorthand_shape_assert_call!(
      tree,
      source,
      spelling,
      AdamasV2::CallForm::ImplicitArguments,
      "join",
    )
    tree.resolve(call.children[0]).name.should eq("value")
    tree.resolve(call.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)

    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "command-block-before-argument", call.ref, :move_block_before_prefix)
    end
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "command-block-omitted", call.ref, :drop_final_block)
    end

    receiver_source = "class CommandOwner\n  def call(receiver : CommandOwner, value : Int32)\n    receiver.join value, \", \", &.positive?\n  end\nend\n"
    receiver_result = receiver_shorthand_shape_parse(receiver_source, "receiver-command-final-block-order")
    receiver_result.status.should eq(AdamasV2::ParseStatus::Complete), receiver_result.issue.try(&.message)
    receiver_tree = receiver_result.tree.not_nil!
    receiver_spelling = "receiver.join value, \", \", &.positive?"
    receiver_call = receiver_shorthand_shape_assert_call!(
      receiver_tree,
      receiver_source,
      receiver_spelling,
      AdamasV2::CallForm::ReceiverCommandArguments,
      "join",
    )
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(
        receiver_tree,
        receiver_source,
        "receiver-command-block-before-argument",
        receiver_call.ref,
        :move_block_before_prefix,
      )
    end
  end

  it "rejects a MethodBody-shaped direct-call prefix" do
    source = "class DirectOwner\n  def call : Bool\n    collect(1, &.positive?)\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "direct-method-body-prefix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = receiver_shorthand_shape_assert_call!(
      tree,
      source,
      "collect(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand
    )
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "direct-method-body-prefix-forgery", call.ref, :method_body_prefix)
    end
  end

  it "rejects a FunctionBody-shaped direct-call prefix" do
    source = "class DirectOwner\n  def call : Bool\n    collect(1, &.positive?)\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "direct-function-body-prefix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = receiver_shorthand_shape_assert_call!(
      tree,
      source,
      "collect(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand
    )
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "direct-function-body-prefix-forgery", call.ref, :function_body_prefix)
    end
  end

  it "rejects a MethodBody-shaped receiver-call prefix" do
    source = "class ReceiverOwner\n  def call(items : Items) : Bool\n    items.collect(1, &.positive?)\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "receiver-method-body-prefix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = receiver_shorthand_shape_assert_call!(
      tree,
      source,
      "items.collect(1, &.positive?)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "receiver-method-body-prefix-forgery", call.ref, :method_body_prefix)
    end
  end

  it "rejects a FunctionBody-shaped receiver-call prefix" do
    source = "class ReceiverOwner\n  def call(items : Items) : Bool\n    items.collect(1, &.positive?)\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "receiver-function-body-prefix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = receiver_shorthand_shape_assert_call!(
      tree,
      source,
      "items.collect(1, &.positive?)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "receiver-function-body-prefix-forgery", call.ref, :function_body_prefix)
    end
  end

  it "rejects statement wrappers at every receiver edge while accepting the unchanged rehomed controls" do
    fixtures = {
      {"class ReceiverOwner\n  def call(value : Values) : Values\n    value.map\n  end\nend\n", "value.map", AdamasV2::CallForm::Receiver},
      {"class ReceiverOwner\n  def call(value : Values) : Values\n    value.map(1)\n  end\nend\n", "value.map(1)", AdamasV2::CallForm::ReceiverParenthesized},
      {"class ReceiverOwner\n  def call(value : Values) : Bool\n    value.map(&.positive?)\n  end\nend\n", "value.map(&.positive?)", AdamasV2::CallForm::ReceiverParenthesizedShorthand},
      {"class ReceiverOwner\n  def call(value : Values) : Bool\n    value.map(1, &.positive?)\n  end\nend\n", "value.map(1, &.positive?)", AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments},
    }

    fixtures.each_with_index do |(source, spelling, form), index|
      result = receiver_shorthand_shape_parse(source, "receiver-kind-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      call = receiver_shorthand_shape_call(tree, source, spelling, form)
      call.children.should_not be_empty
      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      receiver.name.should eq("value")
      receiver_shorthand_shape_text(tree.revision, receiver.span).should eq("value")

      receiver_shorthand_shape_rehome(tree, source, "receiver-kind-control-#{index}", call.ref)
      {
        :method_body_receiver,
        :function_body_receiver,
      }.each do |mutation|
        rejection = expect_raises(ArgumentError) do
          receiver_shorthand_shape_rehome(tree, source, "receiver-kind-#{index}-#{mutation}", call.ref, mutation)
        end
        rejection.message.not_nil!.should contain("Receiver call child")
      end
    end
  end

  it "authenticates shorthand names for ordinary calls and super" do
    apply_source = "class DirectOwner\n  def call : Bool\n    apply(1, &.positive?)\n  end\nend\n"
    apply_result = receiver_shorthand_shape_parse(apply_source, "direct-call-name")
    apply_result.status.should eq(AdamasV2::ParseStatus::Complete), apply_result.issue.try(&.message)
    apply_tree = apply_result.tree.not_nil!
    apply_call = receiver_shorthand_shape_assert_call!(
      apply_tree,
      apply_source,
      "apply(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand,
      "apply"
    )
    receiver_shorthand_shape_rehome(apply_tree, apply_source, "direct-call-name-control", apply_call.ref)

    super_source = apply_source.sub("apply", "super")
    super_source.should_not eq(apply_source)
    super_source.bytesize.should eq(apply_source.bytesize)
    super_result = receiver_shorthand_shape_parse(super_source, "direct-super-source")
    super_result.status.should eq(AdamasV2::ParseStatus::Complete), super_result.issue.try(&.message)
    super_tree = super_result.tree.not_nil!
    super_call = receiver_shorthand_shape_assert_call!(
      super_tree,
      super_source,
      "super(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand,
      "super"
    )
    receiver_shorthand_shape_rehome(super_tree, super_source, "direct-super-name-control", super_call.ref)

    # An unchanged ordinary-call tree cannot claim source spelling `super`.
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(apply_tree, super_source, "apply-tree-over-super-source", apply_call.ref)
    end

    # Retagging a call node cannot claim the source spelling `apply`.
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(apply_tree, apply_source, "super-name-over-apply-source", apply_call.ref, :super_name)
    end
  end

  it "binds commas, the adjacent marker, and the placeholder point to this source revision" do
    fixtures = {
      {"class DirectOwner\n  def call : Bool\n    collect(1, &.positive?)\n  end\nend\n", "collect(1, &.positive?)", AdamasV2::CallForm::ParenthesizedDirectShorthand},
      {"class ReceiverOwner\n  def call(items : Items) : Bool\n    items.collect(1, &.positive?)\n  end\nend\n", "items.collect(1, &.positive?)", AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments},
    }

    fixtures.each_with_index do |(source, spelling, form), index|
      result = receiver_shorthand_shape_parse(source, "source-authentication-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      call = receiver_shorthand_shape_assert_call!(tree, source, spelling, form)
      receiver_shorthand_shape_rehome(tree, source, "same-source-control-#{index}", call.ref)

      missing_comma = source.sub(", &.", "  &.")
      missing_comma.should_not eq(source)
      missing_comma.bytesize.should eq(source.bytesize)
      expect_raises(ArgumentError) do
        receiver_shorthand_shape_rehome(tree, missing_comma, "missing-comma-#{index}", call.ref)
      end

      forged_marker = source.sub("&.", "&&")
      forged_marker.should_not eq(source)
      forged_marker.bytesize.should eq(source.bytesize)
      expect_raises(ArgumentError) do
        receiver_shorthand_shape_rehome(tree, forged_marker, "forged-marker-#{index}", call.ref)
      end

      expect_raises(ArgumentError) do
        receiver_shorthand_shape_rehome(tree, source, "misplaced-placeholder-#{index}", call.ref, :shift_placeholder)
      end
    end
  end

  it "binds an index-read receiver placeholder to the shorthand dot" do
    source = "class ReceiverIndexOwner\n  def call(items : Array(Int32))\n    items.map(&.[0])\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "receiver-index-marker-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    spelling = "items.map(&.[0])"
    call = receiver_shorthand_shape_call(
      tree,
      source,
      spelling,
      AdamasV2::CallForm::ReceiverParenthesizedShorthand
    )
    call.children.size.should eq(2)
    block = tree.resolve(call.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    marker = source.index("&.").not_nil!.to_i64
    block.span.start_byte.should eq(marker)
    body = tree.resolve(block.children.first)
    body.call_form.should eq(AdamasV2::CallForm::IndexRead)
    body.name.should eq("[]")
    body.children.size.should eq(2)
    placeholder = tree.resolve(body.children.first)
    placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    placeholder.span.start_byte.should eq(marker + 1)
    placeholder.span.end_byte.should eq(marker + 1)
    index = tree.resolve(body.children.last)
    receiver_shorthand_shape_text(tree.revision, index.span).should eq("0")

    receiver_shorthand_shape_rehome(tree, source, "receiver-index-marker-control", call.ref)
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "receiver-index-placeholder-off-dot", call.ref, :shift_placeholder)
    end
  end

  it "admits shorthand in defaults, receiver-qualified methods, and nested prefixes" do
    cases = [
      {"parameter-default", "class DefaultOwner\n  def call(value : Int32 = collect(1, &.positive?)) : Int32\n    value\n  end\nend\n", 1},
      {"receiver-qualified-method", "class ReceiverMethodOwner\n  def self.call : Bool\n    collect(1, &.positive?)\n  end\nend\n", 1},
      {"nested-prefix", "class NestedOwner\n  def call : Bool\n    collect(collect(1, &.positive?), &.positive?)\n  end\nend\n", 2},
    ]

    cases.each do |(label, source, expected_calls)|
      result = receiver_shorthand_shape_parse(source, "composed-owner-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      calls = tree.nodes.select { |node| node.kind.call? && node.name == "collect" }.sort_by(&.span.start_byte)
      calls.size.should eq(expected_calls)
      blocks = tree.nodes.select(&.kind.shorthand_block?).sort_by(&.span.start_byte)
      blocks.size.should eq(expected_calls)
      calls.each do |call|
        call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirectShorthand)
        call.children.size.should eq(2)
        block = tree.resolve(call.children.last)
        block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
        marker = source.index("&.", block.span.start_byte.to_i32).not_nil!.to_i64
        block.span.start_byte.should eq(marker)
        receiver_shorthand_shape_text(tree.revision, block.span).should start_with("&.")
      end

      case label
      when "parameter-default"
        parameter = tree.nodes.find do |node|
          node.kind == AdamasV2::SyntaxNodeKind::MethodParameter && node.name == "value"
        end.not_nil!
        default = tree.resolve(parameter.children.last)
        default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
        default.children.first.should eq(calls.first.ref)
      when "receiver-qualified-method"
        method = tree.nodes.find { |node| node.kind.method_def? && node.name == "call" }.not_nil!
        tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      when "nested-prefix"
        outer = calls.first
        inner = calls.last
        outer.children.first.should eq(inner.ref)
        outer_block = tree.resolve(outer.children.last)
        inner_block = tree.resolve(inner.children.last)
        outer_block.ref.should_not eq(inner_block.ref)
      end
    end
  end

  it "rejects a nested named argument stolen by the enclosing shorthand call" do
    expression = "values.map(key: helper(1), &.inner.map(tag: helper(2), &.upcase))"
    source = "class NestedNamedOwner\n  def call(values : Values)\n    #{expression}\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "nested-named-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = receiver_shorthand_shape_call(
      tree,
      source,
      expression,
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
    tag = tree.nodes.find { |node| node.kind.to_s == "NamedArgument" && node.name == "tag" }.not_nil!
    inner = tree.nodes.find do |node|
      node.kind.call? && node.name == "map" && node.ref != outer.ref && node.children.includes?(tag.ref)
    end.not_nil!
    tree.resolve(outer.children[1]).name.should eq("key")
    tree.resolve(inner.children[1]).ref.should eq(tag.ref)

    receiver_shorthand_shape_rehome(tree, source, "nested-named-unchanged-control", outer.ref)
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "nested-named-stolen-forgery", outer.ref, :steal_nested_named)
    end
  end

  it "rejects an inner shorthand placeholder retargeted to the outer marker" do
    expression = "values.map(key: helper(1), &.inner.map(tag: helper(2), &.upcase))"
    source = "class NestedMarkerOwner\n  def call(values : Values)\n    #{expression}\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "nested-marker-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = receiver_shorthand_shape_call(
      tree,
      source,
      expression,
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
    markers = [] of Int64
    offset = 0
    while marker = source.index("&.", offset)
      markers << marker.to_i64
      offset = marker + 2
    end
    markers.size.should eq(2)
    placeholders = tree.nodes.select(&.kind.implicit_block_receiver?).sort_by(&.span.start_byte)
    placeholders.map(&.span.start_byte).should eq(markers.map { |marker| marker + 1 })

    receiver_shorthand_shape_rehome(tree, source, "nested-marker-unchanged-control", outer.ref)
    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, source, "nested-marker-retargeted-forgery", outer.ref, :retarget_nested_placeholder)
    end
  end

  it "authenticates a method-owned explicit block nested under a shorthand body" do
    source = "class ShorthandNestedMethodOwner\n  def run(values : Values, item : Int32)\n    values.try(&.any? { |item| item.positive? }.to_s)\n    item\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "method-nested-explicit-block")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    outer = receiver_shorthand_shape_call(
      tree,
      source,
      "values.try(&.any? { |item| item.positive? }.to_s)",
      AdamasV2::CallForm::ReceiverParenthesizedShorthand
    )
    outer_block = tree.resolve(outer.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_shape_text(tree.revision, outer_block.span).should eq("&.any? { |item| item.positive? }.to_s")
    shorthand_body = tree.resolve(outer_block.children.first)
    shorthand_body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    shorthand_body.name.should eq("to_s")
    shorthand_body.call_form.should eq(AdamasV2::CallForm::Receiver)

    inner = tree.resolve(shorthand_body.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    attached = tree.resolve(inner.children.first)
    attached.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    attached.name.should eq("any?")
    attached.call_form.should eq(AdamasV2::CallForm::Receiver)
    explicit_block = tree.resolve(inner.children.last)
    explicit_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    explicit_block.block_parameters.map(&.name).should eq(["item"])
    explicit_block.block_parameters.size.should eq(1)
    receiver_shorthand_shape_text(tree.revision, explicit_block.block_parameters.first.name_span).should eq("item")
    placeholder = tree.resolve(attached.children.first)
    placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    marker = source.index("&.").not_nil!.to_i64
    placeholder.span.start_byte.should eq(marker + 1)
    placeholder.span.end_byte.should eq(marker + 1)

    item_reads = tree.nodes.select { |node| node.kind.var? && node.name == "item" }.sort_by(&.span.start_byte)
    item_reads.size.should eq(2)
    item_reads.map { |node| receiver_shorthand_shape_text(tree.revision, node.span) }.should eq(["item", "item"])
    inner_item_start = source.index("item.positive?").not_nil!.to_i64
    item_reads.first.span.start_byte.should eq(inner_item_start)
    outer_item_start = source.rindex("item\n").not_nil!.to_i64
    item_reads.last.span.start_byte.should eq(outer_item_start)

    receiver_shorthand_shape_rehome(tree, source, "method-nested-explicit-block-control", outer.ref)
    error = expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(
        tree,
        source,
        "method-nested-explicit-block-bound-local-forgery",
        outer.ref,
        :method_block_bound_var_to_call
      )
    end
    error.message.should eq("MethodBody brace CallWithBlock binding: implicit Call for bound local item must be a Var")
  end

  it "rejects rehoming a shorthand-body do block onto its command call" do
    source = "class SameCallShorthandBlockOwner\n  def run(io : IO)\n    join io, \", \", &.inspect(io) do |value|\n      value\n    end\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "same-call-shorthand-and-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.call? && node.name == "join" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.children.last?.try { |ref| tree.resolve(ref).kind.shorthand_block? } == true
    end.not_nil!
    receiver_shorthand_shape_text(tree.revision, outer.span).should contain("join io, \", \", &.inspect(io)")

    nested = tree.nodes.find do |node|
      next false unless node.kind.call_with_block? && node.children.size == 2

      call = tree.resolve(node.children.first)
      call.kind.call? && call.name == "inspect"
    end.not_nil!
    inner_block = tree.resolve(nested.children.last)
    inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    inner_block.block_parameters.map(&.name).should eq(["value"])
    receiver_shorthand_shape_text(tree.revision, inner_block.block_parameters.first.name_span).should eq("value")

    receiver_shorthand_shape_rehome(tree, source, "same-call-shorthand-and-do-control", outer.ref)
    error = expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(
        tree,
        source,
        "same-call-shorthand-and-do-forgery",
        outer.ref,
        :rehome_inner_do_to_command
      )
    end
    error.message.should_not be_nil
    error.message.not_nil!.should contain("CallWithBlock")
  end
end
