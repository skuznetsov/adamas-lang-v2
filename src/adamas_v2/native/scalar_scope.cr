module AdamasV2
  # Only root functions own these contextual calls. Leave implicit member
  # calls to the same receiver checks as any other method name.
  module ScalarScopeSyntax
    def self.obligation?(tree : SyntaxTree, node : SyntaxNode) : Bool
      return false unless tree.language_profile.experimental_adamas? && node.kind.call? &&
                          node.name.in?("defer", "own") &&
                          node.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ImplicitArguments) &&
                          !tree.adamas_root_callable?(node.name.not_nil!)
      while parent = tree.parent_of(node.ref)
        return false if parent.kind.class_def? || parent.kind.module_def? || parent.kind.enum_def?
        node = parent
      end
      true
    end

    def self.ownership?(tree : SyntaxTree, node : SyntaxNode) : Bool
      node.name == "own" && obligation?(tree, node)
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

    def self.loop_break?(tree : SyntaxTree, node : SyntaxNode) : Bool
      return false unless node.kind.break? && node.child_count == 0 && return_statement?(tree, node)
      while parent = tree.parent_of(node.ref)
        return true if parent.kind.while?
        return false if parent.kind.function_body? || parent.kind.method_body?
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
        if obligation?(tree, node) || node.kind.return? || node.kind.break?
          expected[node.span.start_byte] = node
        end
        pending.concat(node.children)
      end
      body.nodes.each do |node|
        next unless node.kind.defer_call? || node.kind.own_cursor? || node.kind.success_return? || node.kind.cursor_break?
        syntax = expected.delete(node.span.start_byte)
        unless syntax && result && syntax.span.end_byte == node.span.end_byte
          raise ArgumentError.new("scope operation differs from its callable source")
        end
        budget.consume!(syntax.span)
        if node.kind.cursor_break?
          unless body.owned_cursor && loop_break?(tree, syntax)
            raise ArgumentError.new("cursor break differs from its enclosing loop")
          end
          next
        end
        if node.kind.own_cursor?
          unless ownership?(tree, syntax) && roots.includes?(syntax.ref) && body.owned_cursor.try(&.source) == syntax.ref
            raise ArgumentError.new("own requires its original direct statement and operations")
          end
          next
        end
        raise ArgumentError.new("scope operation requires one operand") unless syntax.child_count == 1
        child = body.resolve(node.children.first)
        operand = tree.resolve(syntax.children.first)
        unless child.span.start_byte == operand.span.start_byte && child.span.end_byte == operand.span.end_byte
          raise ArgumentError.new("scope operand differs from its source")
        end
        if node.kind.defer_call?
          unless syntax.name == "defer" && obligation?(tree, syntax) && syntax.call_form == CallForm::ParenthesizedDirect &&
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
