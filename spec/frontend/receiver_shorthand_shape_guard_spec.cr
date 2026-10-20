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

  nodes = [] of AdamasV2::SyntaxNode
  refs = {} of Int64 => AdamasV2::NodeRef
  rehome_span = ->(span : AdamasV2::SourceSpan?) {
    span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
  }

  ordered.each do |node|
    children = node.children.map { |child| refs[child.index] }
    call_form = node.call_form
    name = node.name
    if node.ref == target_call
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

    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      name,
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
      parameters,
      rehome_span.call(node.header_span)
    )
    refs[node.ref.index] = ref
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
  block.span.end_byte.should be < call.span.end_byte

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

  it "authenticates the direct-call name before publishing a shorthand form" do
    source = "class DirectOwner\n  def call : Bool\n    apply(1, &.positive?)\n  end\nend\n"
    result = receiver_shorthand_shape_parse(source, "direct-call-name")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = receiver_shorthand_shape_assert_call!(
      tree,
      source,
      "apply(1, &.positive?)",
      AdamasV2::CallForm::ParenthesizedDirectShorthand,
      "apply"
    )
    receiver_shorthand_shape_rehome(tree, source, "direct-call-name-control", call.ref)

    forged_source = source.sub("apply", "super")
    forged_source.should_not eq(source)
    forged_source.bytesize.should eq(source.bytesize)
    forged_parse = receiver_shorthand_shape_parse(forged_source, "direct-super-source")
    forged_parse.status.should_not eq(AdamasV2::ParseStatus::Complete)
    forged_parse.tree.should be_nil
    forged_parse.root.should be_nil

    expect_raises(ArgumentError) do
      receiver_shorthand_shape_rehome(tree, forged_source, "direct-super-name-forgery", call.ref, :super_name)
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

  it "keeps shorthand authorization out of defaults, receiver-qualified methods, and nested shorthand prefixes" do
    rejected_sources = {
      "class DefaultOwner\n  def call(value : Int32 = collect(1, &.positive?)) : Int32\n    value\n  end\nend\n",
      "class ReceiverMethodOwner\n  def self.call : Bool\n    collect(1, &.positive?)\n  end\nend\n",
      "class NestedOwner\n  def call : Bool\n    collect(collect(1, &.positive?), &.positive?)\n  end\nend\n",
    }

    rejected_sources.each_with_index do |source, index|
      result = receiver_shorthand_shape_parse(source, "unadmitted-owner-#{index}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end
end
