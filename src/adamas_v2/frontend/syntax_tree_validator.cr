module AdamasV2
  # Validates the completed immutable arena before SyntaxTree publishes it.
  # It owns cross-node topology and orders shape checks after ref/slot checks.
  private class SyntaxTreeValidator
    def initialize(@revision : SourceRevision, @arena_id : ArenaId, @root : NodeRef, @nodes : Array(SyntaxNode))
      @shape_validator = SyntaxNodeShapeValidator.new(@revision)
    end

    def validate! : Nil
      raise ArgumentError.new("syntax tree arena belongs to another revision") unless @revision.valid_utf8?
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("syntax tree root must be the final arena node") unless @root.index == @nodes.size.to_i64 - 1

      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        node.name_span.try(&.validate_for!(@revision))
        node.end_span.try(&.validate_for!(@revision))
        raise ArgumentError.new("syntax node ref index must match its arena slot") unless node.ref.index == index.to_i64

        node_refs = node.children
        node_refs.each { |child| child.validate_for!(@arena_id, index.to_i64) }
        children = [] of SyntaxNode
        node_refs.each { |child| children << @nodes[child.index.to_i32] }
        postfix_control = SyntaxNodeExpressionValidator.postfix_control_node?(node, children)

        children.each_with_index do |child_node, child_index|
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("syntax child span must be contained in its parent")
          end
          if !postfix_control && child_index > 0
            previous = children[child_index - 1]
            if child_node.span.start_byte < previous.span.end_byte
              raise ArgumentError.new("syntax child spans must be ordered and non-overlapping")
            end
          end
        end

        members = nominal_body_members(node, children)
        assignments = nominal_body_assignment_facts(node, children)
        @shape_validator.validate!(SyntaxNodeShapeInput.new(@revision, node, children, members, assignments))
      end

      parent_count = Array(Int32).new(@nodes.size, 0)
      parent_index = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each do |child|
          child_index = child.index.to_i32
          parent_count[child_index] += 1
          raise ArgumentError.new("syntax nodes cannot have multiple parents") if parent_count[child_index] > 1
          parent_index[child_index] = parent.to_i32
        end
      end
      raise ArgumentError.new("syntax tree root cannot have a parent") unless parent_count[@root.index.to_i32] == 0
      @nodes.each_with_index do |_, index|
        next if index == @root.index

        raise ArgumentError.new("every non-root syntax node must have one parent") unless parent_count[index] == 1
      end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [@root.index.to_i32]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |child| pending << child.index.to_i32 }
      end
      raise ArgumentError.new("syntax tree contains unreachable nodes") unless reachable.all?

      validate_class_variable_assignment_ownership!(parent_index)
    end

    private def nominal_body_members(node : SyntaxNode, children : Array(SyntaxNode)) : Array(SyntaxNode)
      return [] of SyntaxNode unless node.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef)
      return [] of SyntaxNode unless body = children.last?
      return [] of SyntaxNode unless body.kind.in?(SyntaxNodeKind::NominalBody, SyntaxNodeKind::EnumBody)

      body.children.map { |ref| @nodes[ref.index.to_i32] }
    end

    private def nominal_body_assignment_facts(node : SyntaxNode, children : Array(SyntaxNode)) : Array(NominalBodyAssignmentFact)
      return [] of NominalBodyAssignmentFact unless node.kind.nominal_body?

      children.compact_map do |member|
        next unless member.kind.assign?

        target_ref = member.children.first?
        target = target_ref ? @nodes[target_ref.index.to_i32] : nil
        NominalBodyAssignmentFact.new(member, target)
      end
    end

    private def validate_class_variable_assignment_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.assign?
        target_ref = node.children.first?
        next unless target_ref && @nodes[target_ref.index.to_i32].kind.class_variable?

        parent = parent_index[index]
        unless parent >= 0 && @nodes[parent].kind.nominal_body?
          raise ArgumentError.new("ClassVariable Assign must be a direct member of a uniquely owned ModuleDef/ClassDef NominalBody")
        end

        body = @nodes[parent]
        owner = parent_index[parent]
        unless owner >= 0 && @nodes[owner].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
               @nodes[owner].children.last? == body.ref
          raise ArgumentError.new("ClassVariable Assign must be a direct member of a uniquely owned ModuleDef/ClassDef NominalBody")
        end
      end
    end
  end
end
