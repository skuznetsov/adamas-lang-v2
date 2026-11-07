require "set"

module AdamasV2
  # Indexes source roots that are direct argument values. The caller must build
  # this only after the syntax tree validator has authenticated node refs,
  # spans, and call shapes; this index is a binding lookup aid, not evidence of
  # source ownership on its own.
  private class ArgumentValueRootIndex
    @source_starts : Set(Int64)

    def initialize(nodes : Array(SyntaxNode))
      @source_starts = Set(Int64).new
      collect!(nodes)
    end

    def includes_source_start?(source_start : Int64) : Bool
      @source_starts.includes?(source_start)
    end

    private def collect!(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |node|
        case node.kind
        when .call?
          source_call_argument_refs(nodes, node).each do |ref|
            @source_starts << node_for(nodes, ref).span.start_byte
          end
        when .named_argument?
          if value_ref = node.children.first?
            @source_starts << node_for(nodes, value_ref).span.start_byte
          end
        when .yield?
          node.children.each { |ref| @source_starts << node_for(nodes, ref).span.start_byte }
        end
      end
    end

    private def source_call_argument_refs(nodes : Array(SyntaxNode), call : SyntaxNode) : Array(NodeRef)
      refs = call.children
      form = call.call_form
      return [] of NodeRef unless form

      arguments = case form
                  when CallForm::ParenthesizedDirect, CallForm::ImplicitArguments,
                       CallForm::ParenthesizedDirectShorthand
                    refs
                  when CallForm::IndexWrite
                    # IndexWrite stores [receiver, index, assigned value]. Only
                    # the index expression has argument-value-root semantics.
                    refs.size == 3 ? [refs[1]] : [] of NodeRef
                  when CallForm::Receiver, CallForm::ReceiverParenthesized,
                       CallForm::ReceiverCommandArguments, CallForm::ReceiverParenthesizedShorthand,
                       CallForm::ReceiverParenthesizedShorthandWithArguments,
                       CallForm::IndexRead, CallForm::IndexReadSafe
                    refs.skip(1).to_a
                  else
                    [] of NodeRef
                  end

      if form.in?(CallForm::ParenthesizedDirectShorthand, CallForm::ImplicitArguments,
           CallForm::ReceiverCommandArguments,
           CallForm::ReceiverParenthesizedShorthand,
           CallForm::ReceiverParenthesizedShorthandWithArguments) && !arguments.empty?
        arguments.pop if node_for(nodes, arguments.last).kind.shorthand_block?
      end

      if !arguments.empty? && node_for(nodes, arguments.last).kind.block_argument?
        wrapper = node_for(nodes, arguments.pop)
        if operand = wrapper.children.first?
          arguments << operand
        end
      end

      arguments.map do |ref|
        argument = node_for(nodes, ref)
        if argument.kind.call_argument_splat?
          argument.children.first? || ref
        else
          ref
        end
      end
    end

    private def node_for(nodes : Array(SyntaxNode), ref : NodeRef) : SyntaxNode
      nodes[ref.index.to_i32]
    end
  end
end
