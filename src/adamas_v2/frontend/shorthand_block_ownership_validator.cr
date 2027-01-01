module AdamasV2
  # Reconstructs the source-backed call-slot proof from the final immutable
  # tree. Parse-time ShorthandArgumentSlot is intentionally not serialized.
  private class ShorthandBlockOwnershipValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      owned_receivers = {} of Int32 => Int32

      @nodes.each_with_index do |node, index|
        case node.kind
        when .call?
          if form = node.call_form
            if form.in?(CallForm::ParenthesizedDirectShorthand,
                 CallForm::ReceiverParenthesizedShorthand,
                 CallForm::ReceiverParenthesizedShorthandWithArguments) ||
               (form.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments) &&
               node.children.last?.try { |ref| @nodes[ref.index.to_i32].kind.shorthand_block? } == true)
              validate_shorthand_call_owner!(index)
            end
          end
        when .shorthand_block?
          validate_block_owner!(index, parent_index, owned_receivers)
        end
      end

      @nodes.each_with_index do |node, index|
        next unless node.kind.implicit_block_receiver?
        unless owned_receivers.has_key?(index)
          raise ArgumentError.new("ImplicitBlockReceiver must be the leaf of its owning shorthand body")
        end
      end
    end

    private def validate_shorthand_call_owner!(call_index : Int32) : Nil
      call = @nodes[call_index]
      children = call.children
      form = call.call_form || raise ArgumentError.new("ShorthandBlock call must carry its exact owner form")
      if form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments? ||
         form.receiver_command_arguments?
        receiver = children.first?
        unless receiver && SyntaxNodeExpressionValidator.receiver_expression_kind?(@nodes[receiver.index.to_i32].kind)
          raise ArgumentError.new("ShorthandBlock owner receiver must be a receiver expression")
        end
      end
      block_slot = case form
                   when CallForm::ParenthesizedDirectShorthand
                     unless !children.empty? && valid_call_argument_prefix?(children, 0, children.size - 1)
                       raise ArgumentError.new("ParenthesizedDirectShorthand must own arguments followed by ShorthandBlock")
                     end
                     children.size - 1
                   when CallForm::ReceiverParenthesizedShorthand
                     unless children.size == 2
                       raise ArgumentError.new("ReceiverParenthesizedShorthand must own exactly [receiver, ShorthandBlock]")
                     end
                     1
                   when CallForm::ReceiverParenthesizedShorthandWithArguments
                     unless children.size >= 3 && valid_call_argument_prefix?(children, 1, children.size - 1)
                       raise ArgumentError.new("ReceiverParenthesizedShorthandWithArguments must own a receiver, arguments, and ShorthandBlock")
                     end
                     children.size - 1
                   when CallForm::ImplicitArguments
                     unless !children.empty? && valid_call_argument_prefix?(children, 0, children.size - 1)
                       raise ArgumentError.new("ImplicitArguments command call must own positional arguments followed by ShorthandBlock")
                     end
                     children.size - 1
                   when CallForm::ReceiverCommandArguments
                     unless children.size >= 2 && valid_call_argument_prefix?(children, 1, children.size - 1)
                       raise ArgumentError.new("ReceiverCommandArguments must own a receiver, arguments, and final ShorthandBlock")
                     end
                     children.size - 1
                   else
                     raise ArgumentError.new("ShorthandBlock call must carry its exact owner form")
                   end
      unless @nodes[children[block_slot].index.to_i32].kind.shorthand_block?
        raise ArgumentError.new("ShorthandBlock must be the final call child")
      end
      block = @nodes[children[block_slot].index.to_i32]
      command_owner = form.implicit_arguments? || form.receiver_command_arguments?
      exact_end = command_owner ? block.span.end_byte == call.span.end_byte : block.span.end_byte < call.span.end_byte
      unless block.span.start_byte > call.span.start_byte && exact_end
        raise ArgumentError.new("ShorthandBlock must occupy the source-owned final argument of its Call")
      end
    end

    private def valid_call_argument_prefix?(children : Array(NodeRef), start_index : Int32, final_block_index : Int32) : Bool
      return false unless start_index >= 0 && final_block_index >= start_index && final_block_index < children.size

      index = start_index
      while index < final_block_index
        kind = @nodes[children[index].index.to_i32].kind
        return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) || kind.named_argument? ||
                            ExpressionGrammar.call_argument_wrapper_kind?(kind)
        index += 1
      end
      true
    end

    private def validate_block_owner!(
      block_index : Int32,
      parent_index : Array(Int32),
      owned_receivers : Hash(Int32, Int32),
    ) : Nil
      block = @nodes[block_index]
      parent = parent_index[block_index]
      unless parent >= 0
        raise ArgumentError.new("ShorthandBlock requires a direct ReceiverParenthesizedShorthand owner")
      end

      owner = @nodes[parent]
      owner_children = owner.children
      form = owner.call_form
      direct_owner = owner.kind.call? && form.try(&.parenthesized_direct_shorthand?) == true &&
                     !owner_children.empty? && owner_children.last?.try(&.index) == block_index
      direct_command_owner = owner.kind.call? && form.try(&.implicit_arguments?) == true &&
                             !owner_children.empty? && owner_children.last?.try(&.index) == block_index
      receiver_owner = owner.kind.call? && form.try(&.receiver_parenthesized_shorthand?) == true &&
                       owner_children.size == 2 && owner_children[1].index == block_index
      receiver_arguments_owner = owner.kind.call? && form.try(&.receiver_parenthesized_shorthand_with_arguments?) == true &&
                                 owner_children.size >= 3 && owner_children.last?.try(&.index) == block_index
      receiver_command_owner = owner.kind.call? && form.try(&.receiver_command_arguments?) == true &&
                               owner_children.size >= 2 && owner_children.last?.try(&.index) == block_index
      unless direct_owner || direct_command_owner || receiver_owner || receiver_arguments_owner || receiver_command_owner
        raise ArgumentError.new("ShorthandBlock requires a direct call owner with a final shorthand child")
      end

      unless block.span.start_byte + 1 < block.span.end_byte &&
             @revision.byte_at(block.span.start_byte) == '&'.ord.to_u8 &&
             @revision.byte_at(block.span.start_byte + 1) == '.'.ord.to_u8
        raise ArgumentError.new("ShorthandBlock must own exact adjacent '&.' source bytes")
      end

      body_ref = block.children.first
      body_index = body_ref.index.to_i32
      body = @nodes[body_index]
      placeholder_index = body_receiver_placeholder(body_index)
      unless placeholder_index && body_placeholder_indices(body_index).size == 1
        raise ArgumentError.new("ShorthandBlock body must have one source-owned implicit receiver on its receiver spine")
      end

      placeholder_node_index = placeholder_index.not_nil!
      placeholder = @nodes[placeholder_node_index]
      unless placeholder.kind.implicit_block_receiver? &&
             placeholder.span.start_byte == block.span.start_byte + 1 &&
             placeholder.span.end_byte == placeholder.span.start_byte &&
             @revision.byte_at(placeholder.span.start_byte) == '.'.ord.to_u8
        raise ArgumentError.new("ImplicitBlockReceiver must be the leaf of its owning shorthand body")
      end

      if owned_receivers.has_key?(placeholder_node_index)
        raise ArgumentError.new("ImplicitBlockReceiver must be the leaf of its owning shorthand body")
      end
      owned_receivers[placeholder_node_index] = block_index
    end

    private def body_receiver_placeholder(body_index : Int32) : Int32?
      current = body_index
      loop do
        node = @nodes[current]
        return current if node.kind.implicit_block_receiver?

        receiver_index = case node.kind
                         when .is_a_predicate?
                           return nil unless node.children.size == 2
                           node.children.first.index.to_i32
                         when .call?
                           if name = node.name
                             if name.in?("is_a?", "as", "responds_to?", "nil?", "as?")
                               raise ArgumentError.new("ShorthandBlock body cannot represent a dedicated suffix as an ordinary Call")
                             end
                           end
                           form = node.call_form
                           unless form && (form.receiver? || form.receiver_parenthesized? ||
                                  form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments? ||
                                  form.receiver_command_arguments? || form.index_read? || form.index_read_safe?)
                             return nil
                           end
                           return nil unless node.children.any?
                           node.children.first.index.to_i32
                         when .call_with_block?
                           unless node.children.size == 2 &&
                                  @nodes[node.children[0].index.to_i32].kind.call? &&
                                  @nodes[node.children[1].index.to_i32].kind.block?
                             return nil
                           end
                           node.children.first.index.to_i32
                         when .nil_predicate?, .nilable_cast?, .cast?
                           return nil unless node.children.any?
                           node.children.first.index.to_i32
                         when .not?
                           return nil unless node.children.size == 1
                           node.children.first.index.to_i32
                         else
                           return nil
                         end
        current = receiver_index
      end
    end

    private def body_placeholder_indices(root_index : Int32) : Array(Int32)
      found = [] of Int32
      pending = [root_index]
      until pending.empty?
        index = pending.pop
        node = @nodes[index]
        # A nested block owns and validates its own placeholder. Do not count
        # that receiver as a candidate for the enclosing block.
        next if node.kind.shorthand_block?
        found << index if node.kind.implicit_block_receiver?
        node.children.each { |child| pending << child.index.to_i32 }
      end
      found
    end
  end
end
