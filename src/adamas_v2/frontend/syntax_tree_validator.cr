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

      validate_receiver_method_ownership!(parent_index)
      validate_parameter_default_ownership!(parent_index)
      validate_call_block_ownership!(parent_index)
      validate_class_variable_assignment_ownership!(parent_index)
    end

    private def validate_call_block_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.block?

        parent = parent_index[index]
        unless parent >= 0 && @nodes[parent].kind.call_with_block? &&
               @nodes[parent].children.last? == node.ref
          raise ArgumentError.new("Block must be the second child of one CallWithBlock owner")
        end
      end
    end

    private def validate_parameter_default_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.parameter_default?

        parent_index_for_default = parent_index[index]
        unless parent_index_for_default >= 0
          raise ArgumentError.new("ParameterDefault must be child slot 1 of a typed method parameter")
        end
        parameter = @nodes[parent_index_for_default]
        unless parameter.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter) &&
               parameter.children.size == 2 && parameter.children[1]? == node.ref
          raise ArgumentError.new("ParameterDefault must be child slot 1 of a typed method parameter")
        end
      end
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
        next unless member.kind.assign? || member.kind.op_assign?

        target_ref = member.children.first?
        target = target_ref ? @nodes[target_ref.index.to_i32] : nil
        NominalBodyAssignmentFact.new(member, target)
      end
    end

    private def validate_class_variable_assignment_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.assign? || node.kind.op_assign?
        target_ref = node.children.first?
        next unless target_ref && @nodes[target_ref.index.to_i32].kind.class_variable?

        if node.kind.op_assign?
          validate_class_variable_op_assignment_ownership!(node, index, parent_index)
          next
        end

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

    private def validate_class_variable_op_assignment_ownership!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      failure = "ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor"
      parent_index_for_write = parent_index[index]
      if parent_index_for_write >= 0 && @nodes[parent_index_for_write].kind.nominal_body?
        body = @nodes[parent_index_for_write]
        owner_index = parent_index[parent_index_for_write]
        unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
               @nodes[owner_index].children.last? == body.ref
          raise ArgumentError.new(failure)
        end
        return
      end

      method_body_index = admitted_method_body_for_op_assignment(index, parent_index)
      raise ArgumentError.new(failure) unless method_body_index

      method_index = parent_index[method_body_index.not_nil!]
      unless method_index >= 0 && @nodes[method_index].kind.method_def? &&
             @nodes[method_index].children.last? == @nodes[method_body_index.not_nil!].ref
        raise ArgumentError.new(failure)
      end
      nominal_index = parent_index[method_index]
      unless nominal_index >= 0 && @nodes[nominal_index].kind.nominal_body?
        raise ArgumentError.new(failure)
      end
      owner_index = parent_index[nominal_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
             @nodes[owner_index].children.last? == @nodes[nominal_index].ref
        raise ArgumentError.new(failure)
      end
    end

    private def admitted_method_body_for_op_assignment(index : Int32, parent_index : Array(Int32)) : Int32?
      parent = parent_index[index]
      return nil if parent < 0

      # Direct statement: MethodBody -> OpAssign.
      return parent if @nodes[parent].kind.method_body?

      # Optional body wrapper: MethodBody -> Expressions -> OpAssign.
      if @nodes[parent].kind.expressions?
        method_body = parent_index[parent]
        return method_body if method_body >= 0 && @nodes[method_body].kind.method_body?
        return nil
      end

      # Local initializer: MethodBody -> Assign(Var, OpAssign), optionally
      # beneath the one existing multi-statement Expressions body wrapper.
      return nil unless @nodes[parent].kind.assign?
      assignment = @nodes[parent]
      children = assignment.children
      return nil unless children.size == 2 && children[1] == @nodes[index].ref &&
                        @nodes[children[0].index.to_i32].kind.var?

      container = parent_index[parent]
      return container if container >= 0 && @nodes[container].kind.method_body?
      if container >= 0 && @nodes[container].kind.expressions?
        method_body = parent_index[container]
        return method_body if method_body >= 0 && @nodes[method_body].kind.method_body?
      end
      nil
    end

    private def validate_receiver_method_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        if node.kind.method_self_receiver?
          method_index = parent_index[index]
          unless method_index >= 0 && @nodes[method_index].kind.method_def? &&
                 @nodes[method_index].children.first? == node.ref
            raise ArgumentError.new("MethodSelfReceiver must be the first child of its MethodDef")
          end
        elsif node.kind.self_type?
          owner_index = parent_index[index]
          owner_kind = owner_index >= 0 ? @nodes[owner_index].kind : nil
          if owner_kind.try(&.method_parameter?)
            validate_self_parameter_owner!(index, owner_index, parent_index)
          else
            signature_index = owner_index
            unless signature_index >= 0 && @nodes[signature_index].kind.method_signature? &&
                   @nodes[signature_index].children.last? == node.ref
              raise ArgumentError.new("SelfType must be a MethodParameter restriction or final MethodSignature result")
            end
            method_index = parent_index[signature_index]
            receiver_ref = method_index >= 0 ? @nodes[method_index].children.first? : nil
            unless method_index >= 0 && @nodes[method_index].kind.method_def? &&
                   receiver_ref && @nodes[receiver_ref.index.to_i32].kind.method_self_receiver? &&
                   @nodes[method_index].children[1]? == @nodes[signature_index].ref
              raise ArgumentError.new("SelfType result requires a receiver-bearing MethodDef owner")
            end
          end
        elsif node.kind.method_def? && receiver_bearing_method?(node)
          body_index = parent_index[index]
          unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
            raise ArgumentError.new("receiver-bearing MethodDef must be a direct NominalBody member")
          end
          owner_index = parent_index[body_index]
          body = @nodes[body_index]
          unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
                 @nodes[owner_index].children.last? == body.ref
            raise ArgumentError.new("receiver-bearing MethodDef requires the final NominalBody of a ModuleDef/ClassDef owner")
          end
        end
      end
    end

    private def validate_self_parameter_owner!(self_index : Int32, parameter_index : Int32, parent_index : Array(Int32)) : Nil
      parameter = @nodes[parameter_index]
      has_optional_default = parameter.children.size == 2 && @nodes[parameter.children[1].index.to_i32].kind.parameter_default?
      unless parameter.kind.method_parameter? && (parameter.children.size == 1 || has_optional_default) && parameter.children.first == @nodes[self_index].ref
        raise ArgumentError.new("SelfType parameter must be the restriction child of MethodParameter, optionally followed by a default")
      end

      signature_index = parent_index[parameter_index]
      unless signature_index >= 0 && @nodes[signature_index].kind.method_signature?
        raise ArgumentError.new("SelfType parameter requires a MethodSignature owner")
      end
      method_index = parent_index[signature_index]
      unless method_index >= 0
        raise ArgumentError.new("SelfType parameter requires a receiver-free MethodDef owner")
      end
      method = @nodes[method_index]
      body_ref = method.children.last?
      unless method.kind.method_def? && method.children.size == 2 &&
             method.children.first == @nodes[signature_index].ref && body_ref &&
             @nodes[body_ref.index.to_i32].kind.method_body?
        raise ArgumentError.new("SelfType parameter requires a receiver-free MethodDef owner")
      end

      body_index = parent_index[method_index]
      unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
        raise ArgumentError.new("SelfType parameter MethodDef must be a direct NominalBody member")
      end
      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0
        raise ArgumentError.new("SelfType parameter requires the final NominalBody of a ModuleDef/ClassDef owner")
      end
      owner = @nodes[owner_index]
      unless owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) && owner.children.last? == body.ref
        raise ArgumentError.new("SelfType parameter requires the final NominalBody of a ModuleDef/ClassDef owner")
      end
    end

    private def receiver_bearing_method?(node : SyntaxNode) : Bool
      first = node.children.first?
      first ? @nodes[first.index.to_i32].kind.method_self_receiver? : false
    end
  end
end
