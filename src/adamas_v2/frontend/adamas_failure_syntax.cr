module AdamasV2
  private class AdamasFailureReturnOwnerError < ArgumentError
    getter span : SourceSpan

    def initialize(@span : SourceSpan, message : String)
      super(message)
    end
  end

  private module AdamasFailureSyntax
    private CHANNEL_REQUIRED   = "'fail =>' requires a root 'def' with a 'fails' clause in the current callable body"
    private STATEMENT_REQUIRED = "'fail =>' requires a statement position in a fallible function body"

    def self.propagating_receiver?(revision : SourceRevision, operand : SyntaxNode) : Bool
      finish = operand.span.end_byte
      operand.kind.call? && operand.call_form.try(&.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized)) == true &&
        finish > operand.span.start_byte && finish + 1 < revision.byte_size &&
        revision.byte_at(finish - 1) == ')'.ord.to_u8 && revision.byte_at(finish) == '?'.ord.to_u8 &&
        revision.byte_at(finish + 1) == '.'.ord.to_u8
    end

    def self.validate_shape!(
      layout : SyntaxSourceLayout,
      node : SyntaxNode,
      children : Array(SyntaxNode),
      facts : SyntaxNodeShapeFacts,
    ) : Nil
      child = children.first?
      unless layout.experimental_adamas? && children.size == 1 && child &&
             node.span.end_byte == child.span.end_byte && facts.no_payload && facts.no_call_metadata &&
             node.multi_assignment_layout.nil?
        raise ArgumentError.new("typed failure syntax requires the Adamas profile and one source-owned child")
      end

      start = node.span.start_byte
      child_start = child.span.start_byte
      if node.kind.failure_restriction?
        keyword_end = start + 5
        unless child.kind.common_type_root? && child_start > keyword_end &&
               layout.identifier_token_at?(start, keyword_end, "fails") &&
               layout.skip_horizontal_only(keyword_end, child_start) == child_start
          raise ArgumentError.new("FailureRestriction requires an exact 'fails' clause and a same-line type")
        end
      else
        keyword_end = start + 4
        arrow_start = layout.skip_horizontal_only(keyword_end, child_start)
        unless ExpressionGrammar.ordinary_expression_kind?(child.kind) && arrow_start && arrow_start + 2 <= child_start &&
               layout.receiver_free_identifier_token_at?(start, keyword_end, "fail") &&
               layout.operator_token_at?(arrow_start, arrow_start + 2, "=>") &&
               layout.skip_horizontal_only(arrow_start + 2, child_start) == child_start
          raise ArgumentError.new("FailureReturn requires exact 'fail =>' syntax and a same-line value")
        end
      end
    end

    # A restriction leaf authenticates both complete identifier tokens and the
    # horizontal gap. No trivia, payload, or child can supply its authority.
    def self.validate_no_alloc_shape!(layout : SyntaxSourceLayout, node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      validate_no_effect_shape!(layout, node, children, facts, "alloc")
    end

    def self.validate_no_raise_shape!(layout : SyntaxSourceLayout, node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      validate_no_effect_shape!(layout, node, children, facts, "raise")
    end

    private def self.validate_no_effect_shape!(layout : SyntaxSourceLayout, node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts, effect : String) : Nil
      start = node.span.start_byte
      finish = node.span.end_byte
      no_end = start + 2
      word_start = finish - effect.bytesize
      unless layout.experimental_adamas? && children.empty? && facts.no_payload && facts.no_call_metadata &&
             node.multi_assignment_layout.nil? && node.block_parameters.empty? && node.header_span.nil? &&
             word_start > no_end && layout.identifier_token_at?(start, no_end, "no") &&
             layout.skip_horizontal_only(no_end, word_start) == word_start &&
             layout.identifier_token_at?(word_start, finish, effect)
        raise ArgumentError.new("effect restriction requires exact source-owned 'no #{effect}' tokens")
      end
    end

    # A signature may not omit an immediately following source clause. This
    # also prevents reinterpreting its words as the first body expression.
    def self.no_alloc_follows?(layout : SyntaxSourceLayout, revision : SourceRevision, previous_end : Int64) : Bool
      no_effect_follows?(layout, revision, previous_end, "alloc")
    end

    def self.no_raise_follows?(layout : SyntaxSourceLayout, revision : SourceRevision, previous_end : Int64) : Bool
      no_effect_follows?(layout, revision, previous_end, "raise")
    end

    private def self.no_effect_follows?(layout : SyntaxSourceLayout, revision : SourceRevision, previous_end : Int64, effect : String) : Bool
      start = layout.skip_horizontal_only(previous_end, revision.byte_size)
      return false unless start && start > previous_end && start + 2 <= revision.byte_size &&
                          layout.identifier_token_at?(start, start + 2, "no")
      word = layout.skip_horizontal_only(start + 2, revision.byte_size)
      !!(word && word > start + 2 && word + effect.bytesize <= revision.byte_size &&
        layout.identifier_token_at?(word, word + effect.bytesize, effect))
    end

    def self.keyword_follows?(layout : SyntaxSourceLayout, revision : SourceRevision, previous_end : Int64, keyword : String) : Bool
      start = layout.skip_horizontal_only(previous_end, revision.byte_size)
      !!(start && start > previous_end && start + keyword.bytesize <= revision.byte_size &&
        layout.identifier_token_at?(start, start + keyword.bytesize, keyword))
    end

    def self.failure_child(signature : SyntaxNode, nodes : Array(SyntaxNode)) : SyntaxNode?
      index = signature.children.size - 1
      return nil if index < 0
      index -= 1 if nodes[signature.children[index].index.to_i32].kind.no_raise_restriction?
      return nil if index < 0
      index -= 1 if nodes[signature.children[index].index.to_i32].kind.no_alloc_restriction?
      return nil if index < 0
      child = nodes[signature.children[index].index.to_i32]
      child if child.kind.failure_restriction?
    end

    def self.validate_ownership!(revision : SourceRevision, root : NodeRef, nodes : Array(SyntaxNode), parents : Array(Int32)) : Nil
      nodes.each do |node|
        if node.kind.try_propagation? && (operand = node.children.first?) &&
           node.span.start_byte == nodes[operand.index.to_i32].span.start_byte
          owner = parent(node, nodes, parents)
          unless owner && owner.children.first? == node.ref && owner.span.start_byte == node.span.start_byte &&
                 owner.span.end_byte > node.span.end_byte &&
                 (owner.kind.call? || owner.kind.nil_predicate? || owner.kind.cast? || owner.kind.nilable_cast? ||
                 owner.kind.is_a_predicate? || owner.kind.responds_to_predicate? || owner.kind.read_instance_var?)
            raise ArgumentError.new("postfix propagation must own the receiver of the following member access")
          end
        elsif node.kind.failure_restriction?
          signature = parent(node, nodes, parents)
          definition = signature.try { |owner| parent(owner, nodes, parents) }
          unless signature && definition && signature.kind.method_signature? && failure_child(signature, nodes) == node &&
                 root_method?(definition, root, nodes, parents)
            raise ArgumentError.new("FailureRestriction requires the signature of a root MethodDef")
          end
        elsif node.kind.no_alloc_restriction? || node.kind.no_raise_restriction?
          signature = parent(node, nodes, parents)
          definition = signature.try { |owner| parent(owner, nodes, parents) }
          final_slot = signature && signature.children.last? == node.ref
          before_raise = signature && node.kind.no_alloc_restriction? && signature.children.size >= 2 &&
                         signature.children[-2] == node.ref &&
                         nodes[signature.children.last.index.to_i32].kind.no_raise_restriction?
          valid_owner = if signature && definition && (final_slot || before_raise)
                          if signature.kind.method_signature?
                            (root_method?(definition, root, nodes, parents) && !failure_child(signature, nodes).nil?) ||
                              instance_method?(definition, signature, nodes, parents)
                          elsif signature.kind.function_signature?
                            root_function?(definition, root, nodes, parents)
                          else
                            false
                          end
                        else
                          false
                        end
          raise ArgumentError.new("effect restriction requires an ordered signature slot of a supported concrete callable") unless valid_owner
        elsif node.kind.failure_return?
          if message = failure_return_refusal(node, root, nodes, parents)
            keyword = SourceSpan.new(revision, node.span.start_byte, node.span.start_byte + 4)
            raise AdamasFailureReturnOwnerError.new(keyword, message)
          end
        end
      end
    end

    private def self.failure_return_refusal(node : SyntaxNode, root : NodeRef, nodes : Array(SyntaxNode), parents : Array(Int32)) : String?
      while owner = parent(node, nodes, parents)
        case owner.kind
        when .method_body?
          definition = parent(owner, nodes, parents)
          return CHANNEL_REQUIRED unless definition && root_method?(definition, root, nodes, parents)
          signature = nodes[definition.children.first.index.to_i32]
          return nil if failure_child(signature, nodes)
          return CHANNEL_REQUIRED
        when .function_body?, .block?, .proc_literal_body?
          return CHANNEL_REQUIRED
        when .expressions?, .when_body?, .else_arm?
          # Sequences and case bodies preserve the enclosing statement slot.
        when .when_arm?
          return STATEMENT_REQUIRED unless node.kind.when_body?
        when .case?
          return STATEMENT_REQUIRED unless node.kind.when_arm? || node.kind.else_arm?
        when .if?, .unless?
          return STATEMENT_REQUIRED unless owner.end_span && node.ref != owner.children.first
        when .while?, .until?
          return STATEMENT_REQUIRED unless node.ref == owner.children[1]?
        when .begin_expression?, .exception_handler?, .rescue_arm?, .exception_else_arm?, .exception_ensure_arm?
          return "'fail =>' is unavailable in 'begin' and exception-handler bodies"
        else
          return STATEMENT_REQUIRED
        end
        node = owner
      end
      CHANNEL_REQUIRED
    end

    private def self.root_method?(node : SyntaxNode, root : NodeRef, nodes : Array(SyntaxNode), parents : Array(Int32)) : Bool
      return false unless node.kind.method_def? && node.children.size == 2
      node.ref == root || (nodes[root.index.to_i32].kind.expressions? && parents[node.ref.index.to_i32] == root.index)
    end

    # Only a direct, public instance method of a concrete class may own this
    # restriction. A forged signature must not acquire authority by moving its
    # marker to a receiver, initializer, wrapper, or unsupported formal.
    private def self.instance_method?(definition : SyntaxNode, signature : SyntaxNode, nodes : Array(SyntaxNode), parents : Array(Int32)) : Bool
      return false unless definition.kind.method_def? && definition.children.size == 2 &&
                          definition.children.first == signature.ref && definition.name != "initialize" &&
                          !definition.is_abstract && definition.visibility.nil?
      body_index = parents[definition.ref.index.to_i32]
      return false if body_index < 0
      body = nodes[body_index]
      return false unless body.kind.nominal_body?
      owner_index = parents[body_index]
      return false if owner_index < 0
      owner = nodes[owner_index]
      return false unless owner.kind.class_def? && !owner.is_struct && !owner.is_abstract && owner.children.last? == body.ref
      return false if failure_child(signature, nodes)
      children = signature.children
      return false if children.size < 2
      result_index = children.size - 1
      result_index -= 1 if nodes[children[result_index].index.to_i32].kind.no_raise_restriction?
      result_index -= 1 if result_index >= 0 && nodes[children[result_index].index.to_i32].kind.no_alloc_restriction?
      return false if result_index < 0
      result = nodes[children[result_index].index.to_i32]
      return false unless result.kind.common_type_root?
      children[0...result_index].all? do |ref|
        parameter = nodes[ref.index.to_i32]
        parameter.kind.method_parameter? && parameter.children.size == 1 &&
          parameter.external_parameter_name.nil? && nodes[parameter.children.first.index.to_i32].kind.common_type_root?
      end
    end

    private def self.root_function?(node : SyntaxNode, root : NodeRef, nodes : Array(SyntaxNode), parents : Array(Int32)) : Bool
      return false unless node.kind.function_def? && node.children.size == 2
      node.ref == root || (nodes[root.index.to_i32].kind.expressions? && parents[node.ref.index.to_i32] == root.index)
    end

    private def self.parent(node : SyntaxNode, nodes : Array(SyntaxNode), parents : Array(Int32)) : SyntaxNode?
      index = parents[node.ref.index.to_i32]
      nodes[index] if index >= 0
    end
  end
end
