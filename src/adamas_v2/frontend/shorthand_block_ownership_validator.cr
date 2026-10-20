module AdamasV2
  # Reconstructs the source-backed call-slot proof from the final immutable
  # tree. Parse-time ShorthandArgumentSlot is intentionally not serialized.
  private class ShorthandBlockOwnershipValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      owned_receivers = {} of Int32 => Int32

      @nodes.each_with_index do |node, index|
        case node.kind
        when .call?
          if form = node.call_form
            if form.in?(CallForm::ParenthesizedDirectShorthand,
                 CallForm::ReceiverParenthesizedShorthand,
                 CallForm::ReceiverParenthesizedShorthandWithArguments)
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
      form = call.call_form || raise ArgumentError.new("ShorthandBlock call must carry its exact parenthesized form")
      if form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments?
        receiver = children.first?
        unless receiver && SyntaxNodeExpressionValidator.ordinary_expression_kind?(@nodes[receiver.index.to_i32].kind)
          raise ArgumentError.new("ShorthandBlock owner receiver must be an ordinary expression")
        end
      end
      block_slot = case form
                   when CallForm::ParenthesizedDirectShorthand
                     unless !children.empty? && valid_ordinary_argument_prefix?(children, 0, children.size - 1)
                       raise ArgumentError.new("ParenthesizedDirectShorthand must own ordinary positional arguments followed by ShorthandBlock")
                     end
                     children.size - 1
                   when CallForm::ReceiverParenthesizedShorthand
                     unless children.size == 2
                       raise ArgumentError.new("ReceiverParenthesizedShorthand must own exactly [receiver, ShorthandBlock]")
                     end
                     1
                   when CallForm::ReceiverParenthesizedShorthandWithArguments
                     unless children.size >= 3 && valid_ordinary_argument_prefix?(children, 1, children.size - 1)
                       raise ArgumentError.new("ReceiverParenthesizedShorthandWithArguments must own a receiver, positional arguments, and ShorthandBlock")
                     end
                     children.size - 1
                   else
                     raise ArgumentError.new("ShorthandBlock call must carry its exact parenthesized form")
                   end
      unless @nodes[children[block_slot].index.to_i32].kind.shorthand_block?
        raise ArgumentError.new("ShorthandBlock must be the final parenthesized call child")
      end
      block = @nodes[children[block_slot].index.to_i32]
      unless block.span.start_byte > call.span.start_byte && block.span.end_byte < call.span.end_byte
        raise ArgumentError.new("ShorthandBlock must occupy the source-owned final argument of its parenthesized Call")
      end
    end

    private def valid_ordinary_argument_prefix?(children : Array(NodeRef), start_index : Int32, final_block_index : Int32) : Bool
      return false unless start_index >= 0 && final_block_index >= start_index && final_block_index < children.size

      index = start_index
      while index < final_block_index
        kind = @nodes[children[index].index.to_i32].kind
        return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind)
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
      receiver_owner = owner.kind.call? && form.try(&.receiver_parenthesized_shorthand?) == true &&
                       owner_children.size == 2 && owner_children[1].index == block_index
      receiver_arguments_owner = owner.kind.call? && form.try(&.receiver_parenthesized_shorthand_with_arguments?) == true &&
                                 owner_children.size >= 3 && owner_children.last?.try(&.index) == block_index
      unless direct_owner || receiver_owner || receiver_arguments_owner
        raise ArgumentError.new("ShorthandBlock requires a direct ReceiverParenthesizedShorthand owner")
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

      validate_owner_ancestry!(parent, parent_index)
    end

    private def body_receiver_placeholder(body_index : Int32) : Int32?
      current = body_index
      loop do
        node = @nodes[current]
        return current if node.kind.implicit_block_receiver?

        receiver_index = case node.kind
                         when .call?
                           if name = node.name
                             if name.in?("is_a?", "as", "responds_to?", "nil?", "as?")
                               raise ArgumentError.new("ShorthandBlock body cannot represent a dedicated suffix as an ordinary Call")
                             end
                           end
                           form = node.call_form
                           unless form && (form.receiver? || form.receiver_parenthesized?)
                             return nil
                           end
                           return nil unless node.children.any?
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
        found << index if node.kind.implicit_block_receiver?
        node.children.each { |child| pending << child.index.to_i32 }
      end
      found
    end

    private def validate_owner_ancestry!(owner_call_index : Int32, parent_index : Array(Int32)) : Nil
      current = owner_call_index
      loop do
        parent = parent_index[current]
        if parent < 0
          raise ArgumentError.new("ShorthandBlock requires a MethodBody ancestor")
        end

        container = @nodes[parent]
        slot = container.children.index(@nodes[current].ref)
        unless slot
          raise ArgumentError.new("ShorthandBlock owner ancestry must identify its child slot")
        end
        case container.kind
        when .method_signature?, .parameter_default?
          raise ArgumentError.new("ShorthandBlock cannot be owned from a MethodSignature or ParameterDefault")
        when .shorthand_block?
          raise ArgumentError.new("nested shorthand blocks are outside the method-body expression slice")
        when .method_body?
          unless slot == 0
            raise ArgumentError.new("ShorthandBlock requires a direct MethodBody expression slot")
          end
          return
        when .call?
          form = container.call_form
          if form.try(&.operator?) == true
            unless valid_binary_owner_edge?(container, slot)
              raise ArgumentError.new("ShorthandBlock requires a source-owned binary operand path")
            end
          else
            unless slot == 0 && form &&
                   (form.receiver? || form.receiver_parenthesized? || form.receiver_parenthesized_shorthand? ||
                   form.receiver_parenthesized_shorthand_with_arguments?)
              raise ArgumentError.new("ShorthandBlock requires a direct method-body receiver-expression path")
            end
          end
        when .or?, .and?
          unless valid_binary_owner_edge?(container, slot)
            raise ArgumentError.new("ShorthandBlock requires a source-owned binary operand path")
          end
        when .expressions_paren?
          unless slot == 0 && valid_group_owner_edge?(container)
            raise ArgumentError.new("ShorthandBlock requires an exact source-owned parenthesized expression")
          end
        when .nil_predicate?, .nilable_cast?, .cast?
          unless slot == 0
            raise ArgumentError.new("ShorthandBlock requires a direct method-body receiver-expression path")
          end
        when .assign?
          unless slot == 1
            raise ArgumentError.new("ShorthandBlock requires a direct method-body assignment value")
          end
        when .not?
          unless slot == 0 && container.children.size == 1
            raise ArgumentError.new("Not may preserve only its source-owned operand receiver path")
          end
        when .expressions?
          # Expressions is the method-body statement container. Its ordered
          # children are independently source-validated by shape validation.
        else
          raise ArgumentError.new("ShorthandBlock requires a direct MethodBody expression slot")
        end
        current = parent
      end
    end

    private def valid_group_owner_edge?(group : SyntaxNode) : Bool
      children = group.children
      return false unless children.size == 1

      child = @nodes[children.first.index.to_i32]
      span = group.span
      return false unless span.end_byte - span.start_byte >= 3 &&
                          span.start_byte < child.span.start_byte && child.span.end_byte <= span.end_byte - 1 &&
                          @revision.byte_at(span.start_byte) == '('.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == ')'.ord.to_u8

      interior_start = span.start_byte + 1
      interior_end = span.end_byte - 1
      @layout.skip_horizontal_only(interior_start, child.span.start_byte) == child.span.start_byte &&
        @layout.skip_horizontal_only(child.span.end_byte, interior_end) == interior_end
    end

    private def valid_binary_owner_edge?(binary : SyntaxNode, slot : Int32) : Bool
      children = binary.children
      return false unless children.size == 2 && slot.in?(0, 1)

      left = @nodes[children[0].index.to_i32]
      right = @nodes[children[1].index.to_i32]
      return false unless left.span.start_byte < left.span.end_byte && right.span.start_byte < right.span.end_byte &&
                          binary.span.start_byte == left.span.start_byte && binary.span.end_byte == right.span.end_byte

      operator = case binary.kind
                 when .or?
                   "||"
                 when .and?
                   "&&"
                 when .call?
                   name = binary.name
                   return false unless binary.call_form.try(&.operator?) == true && name &&
                                       name.in?("+", "-", "*", "//", "&", "<<", "<", "<=", ">", ">=", "==", "!=")
                   name
                 else
                   return false
                 end

      operator_span = binary.name_span
      if binary.kind.call?
        return false unless operator_span
        operator_span.not_nil!.validate_for!(@revision)
        return false unless operator_span.not_nil!.start_byte >= left.span.end_byte &&
                            operator_span.not_nil!.end_byte <= right.span.start_byte &&
                            @layout.span_matches?(operator_span.not_nil!, operator)
        return false unless valid_horizontal_operator_gaps?(left.span, operator_span.not_nil!, right.span)
      else
        operator_start = @layout.skip_horizontal_only(left.span.end_byte, right.span.start_byte)
        return false unless operator_start && operator_start + operator.bytesize.to_i64 <= right.span.start_byte &&
                            @layout.span_matches_at?(operator_start, operator)
        after_operator = operator_start + operator.bytesize.to_i64
        after_gap = if operator.in?("&&", "||")
                      @layout.skip_syntax_trivia(after_operator, right.span.start_byte)
                    else
                      @layout.skip_horizontal_only(after_operator, right.span.start_byte)
                    end
        return false unless after_gap == right.span.start_byte
      end

      true
    end

    private def valid_horizontal_operator_gaps?(left : SourceSpan, name : SourceSpan, right : SourceSpan) : Bool
      @layout.skip_horizontal_only(left.end_byte, name.start_byte) == name.start_byte &&
        @layout.skip_horizontal_only(name.end_byte, right.start_byte) == right.start_byte
    end
  end
end
