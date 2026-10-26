require "set"

module AdamasV2
  # Projects authenticated brace call blocks in postfix conditions for the
  # existing semantic and native conservative guards. CallBlockOwnerValidator
  # and CallBlockSourceShapeValidator remain the source and shape authorities.
  private class ReceiverBracePostfixControlOwnerValidator
    @nodes : Array(SyntaxNode)
    @common_call_block_routes : Array(Bool)
    @source_shape_validator : CallBlockSourceShapeValidator

    def initialize(
      @nodes : Array(SyntaxNode),
      @common_call_block_routes : Array(Bool),
      @source_shape_validator : CallBlockSourceShapeValidator,
    )
    end

    def project_members : Set(NodeRef)
      members = Set(NodeRef).new
      contains_brace_call_block = Array(Bool).new(@nodes.size, false)
      condition_roots = [] of Int32

      # SyntaxTreeValidator checks each child ref against its exclusive
      # parent index before this projection; NodeRef rejects refs >= that
      # bound, so children precede parents in every published tree.
      index = 0
      while index < @nodes.size
        node = @nodes[index]
        contains = authenticated_brace_call_block?(node, index)

        unless lexical_body_boundary?(node)
          if node.kind.call_with_block?
            if call_ref = node.children.first?
              contains ||= contains_brace_call_block[call_ref.index.to_i32]
            end
          else
            node.children.each do |child|
              contains ||= contains_brace_call_block[child.index.to_i32]
            end
          end
        end

        contains_brace_call_block[index] = contains
        if postfix_control?(node)
          if condition = node.children.first?
            condition_index = condition.index.to_i32
            if contains_brace_call_block[condition_index]
              members << node.ref
              condition_roots << condition_index
            end
          end
        end
        index += 1
      end

      mark_condition_members(condition_roots, members)
      members
    end

    private def postfix_control?(node : SyntaxNode) : Bool
      node.end_span.nil? && node.children.size == 3 && (node.kind.if? || node.kind.unless?)
    end

    private def authenticated_brace_call_block?(node : SyntaxNode, index : Int32) : Bool
      return false unless node.kind.call_with_block? && @common_call_block_routes[index]? == true
      block_ref = node.children.last?
      return false unless block_ref
      block = @nodes[block_ref.index.to_i32]?
      !!(block && @source_shape_validator.brace_block?(block))
    end

    private def mark_condition_members(condition_roots : Array(Int32), members : Set(NodeRef)) : Nil
      visited = Array(Bool).new(@nodes.size, false)
      pending = condition_roots.dup

      until pending.empty?
        index = pending.pop
        next if index < 0 || index >= @nodes.size || visited[index]
        visited[index] = true

        node = @nodes[index]
        if node.kind.call_with_block?
          if authenticated_brace_call_block?(node, index)
            members << node.ref
            if block_ref = node.children.last?
              members << block_ref
            end
          end
          if call_ref = node.children.first?
            pending << call_ref.index.to_i32
          end
          # A callback body is an ownership boundary. Postfix controls inside
          # it are projected from their own condition roots.
          next
        end

        next if lexical_body_boundary?(node)
        node.children.each { |child| pending << child.index.to_i32 }
      end
    end

    private def lexical_body_boundary?(node : SyntaxNode) : Bool
      node.kind.block? || node.kind.method_def? || node.kind.method_body? ||
        node.kind.function_def? || node.kind.function_body? ||
        node.kind.proc_literal? || node.kind.proc_literal_body?
    end
  end
end
