module AdamasV2
  # A defer is contextual. Ordinary declarations named defer keep their
  # call semantics. A registration must dominate every exit that uses it.
  module ScalarScopeSyntax
    def self.registration?(tree : SyntaxTree, node : SyntaxNode) : Bool
      tree.language_profile.experimental_adamas? && node.kind.call? &&
        node.name == "defer" && node.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ImplicitArguments) &&
        !tree.adamas_root_callable?("defer")
    end

    # A value transfer may end a branch, but cannot be an argument, a
    # condition, a deferred operand or a guard.
    def self.return_statement?(tree : SyntaxTree, node : SyntaxNode) : Bool
      while parent = tree.parent_of(node.ref)
        case parent.kind
        when .function_body?, .method_body?
          return true
        when .expressions?
        when .if?, .unless?
          return false unless parent.end_span && node.ref != parent.children.first
        when .while?
          return false unless node.ref == parent.children[1]?
        when .when_body?, .else_arm?
        when .when_arm?
          return false unless node.kind.when_body?
        when .case?
          return false unless parent.value == "match" && (node.kind.when_arm? || node.kind.else_arm?)
        else
          return false
        end
        node = parent
      end
      false
    end

    def self.return_value?(tree : SyntaxTree, node : SyntaxNode) : Bool
      return false unless node.child_count == 1 && return_statement?(tree, node)
      operand = tree.resolve(node.children.first)
      start = node.span.start_byte + 6
      start < operand.span.start_byte && node.span.end_byte == operand.span.end_byte &&
        SyntaxSourceLayout.new(tree.revision, language_profile: tree.language_profile)
          .skip_horizontal_only(start, operand.span.start_byte) == operand.span.start_byte
    end

    # Revisit the exact authored nodes at publication. The inner call has
    # its own source reference, target and argument checks in enqueue_calls.
    def self.validate!(tree : SyntaxTree, roots : Array(NodeRef), body : ScalarTree,
                       result : ScalarValueType?, budget : ScalarCompileBudget) : Nil
      return unless tree.language_profile.experimental_adamas?
      expected = {} of Int64 => SyntaxNode
      pending = roots.dup
      while ref = pending.pop?
        node = tree.resolve(ref)
        if registration?(tree, node) || node.kind.return?
          expected[node.span.start_byte] = node
        end
        pending.concat(node.children)
      end
      body.nodes.each do |node|
        next unless node.kind.defer_call? || node.kind.success_return?
        syntax = expected.delete(node.span.start_byte)
        unless syntax && result && syntax.span.end_byte == node.span.end_byte && syntax.child_count == 1
          raise ArgumentError.new("scope operation differs from its callable source")
        end
        budget.consume!(syntax.span)
        child = body.resolve(node.children.first)
        operand = tree.resolve(syntax.children.first)
        unless child.span.start_byte == operand.span.start_byte && child.span.end_byte == operand.span.end_byte
          raise ArgumentError.new("scope operand differs from its source")
        end
        if node.kind.defer_call?
          unless registration?(tree, syntax) && syntax.call_form == CallForm::ParenthesizedDirect &&
                 roots.includes?(syntax.ref) && child.function_syntax_ref == operand.ref
            raise ArgumentError.new("defer requires its original direct call and statement")
          end
        elsif !syntax.kind.return? || !return_value?(tree, syntax) || body.value_type(child.ref) != result
          raise ArgumentError.new("return differs from its declared type or statement")
        end
      end
      raise ArgumentError.new("scalar body dropped a scope operation") unless expected.empty?
    end
  end
end
