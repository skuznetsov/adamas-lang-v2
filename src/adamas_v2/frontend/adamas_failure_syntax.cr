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
          unless signature && definition && signature.kind.method_signature? && signature.children.last? == node.ref &&
                 root_method?(definition, root, nodes, parents)
            raise ArgumentError.new("FailureRestriction requires the signature of a root MethodDef")
          end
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
          restriction = signature.children.last?
          return nil if restriction && nodes[restriction.index.to_i32].kind.failure_restriction?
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

    private def self.parent(node : SyntaxNode, nodes : Array(SyntaxNode), parents : Array(Int32)) : SyntaxNode?
      index = parents[node.ref.index.to_i32]
      nodes[index] if index >= 0
    end
  end
end
