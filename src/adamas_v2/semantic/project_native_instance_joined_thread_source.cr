require "set"

module AdamasV2
  # The frontend already owns this syntax. Extract only the three statements
  # whose execution can be represented by the native joined-thread instruction.
  private record ProjectNativeInstanceJoinedThreadSource,
    create : SyntaxNode,
    invocation : SyntaxNode,
    output_argument : SyntaxNode do
    def self.candidate?(tree : SyntaxTree, join : SyntaxNode) : Bool
      return false unless join.kind.call? && join.name == "join" &&
                          join.call_form.try(&.receiver?) == true && join.children.size == 1
      wrapped = tree.resolve(join.children.first)
      return false unless wrapped.kind.call_with_block? && wrapped.children.size == 2
      create = tree.resolve(wrapped.children.first)
      return false unless create.kind.call? && create.name == "new" &&
                          create.call_form.try(&.receiver?) == true && create.children.size == 1
      thread_path?(tree, tree.resolve(create.children.first))
    end

    def self.resolve(
      tree : SyntaxTree,
      initialization : SyntaxNode,
      join : SyntaxNode,
      output : SyntaxNode,
    ) : self?
      return unless tree.language_profile.crystal? && candidate?(tree, join)

      root = tree.resolve(tree.root)
      statements = root.kind.expressions? ? root.children : [root.ref]
      index = statements.index(join.ref)
      return unless index && index > 0 && statements[index - 1] == initialization.ref && statements[index + 1]? == output.ref

      initial = assignment(tree, initialization)
      return unless initial
      target, zero = initial
      name = target.name
      return unless name && zero.kind.number_literal? && zero.integer_literal.try(&.raw_spelling) == "0"

      wrapped = tree.resolve(join.children.first)
      create = tree.resolve(wrapped.children.first)
      block = tree.resolve(wrapped.children.last)
      return unless tree.resolve(create.children.first).path_is_absolute &&
                    block.kind.block? && block.block_parameters.empty? && block.children.size == 1

      worker = assignment(tree, tree.resolve(block.children.first))
      return unless worker
      worker_target, invocation = worker
      return unless worker_target.name == name && invocation.kind.call? &&
                    invocation.call_form.try(&.receiver_parenthesized?) == true && invocation.children.size == 2

      return unless output.kind.call? && output.name == "puts" && output.call_form.try(&.parenthesized_direct?) == true &&
                    output.children.size == 1
      output_argument = tree.resolve(output.children.first)
      return unless output_argument.kind.var? && output_argument.name == name
      return unless private_result_local?(tree, statements, name, [target.ref, worker_target.ref, output_argument.ref])

      new(create, invocation, output_argument)
    end

    def self.getter_compatible?(invocation : ProjectNativeInstanceInvocation) : Bool
      ir = invocation.method_ir
      ops = ir.operations
      return false unless invocation.class == ProjectNativeInstanceInvocation &&
                          ir.class == ProjectNativeInstanceMethodIR &&
                          invocation.argument.is_a?(Int32) && invocation.counter.nil? &&
                          ir.allocation_count == 0 && ir.reference_tail.nil? &&
                          ir.method.result_type.kind.reference? && ops.size == 2
      read, returned = ops
      field = read.field
      return false unless field
      read.kind.field_read? && read.receiver_id == 0 &&
        field.owner.same_type?(ir.method.owner) && field.value_type.kind.reference? &&
        field.value_type.same_type?(ir.method.result_type) &&
        returned.kind.return_value? && returned.left_id == read.result_id
    end

    # Trace the saved value through earlier calls in main. A getter reads
    # its receiver. A forwarding method selects exactly one of its inputs.
    def self.capture_compatible?(
      reference : ProjectNativeInstanceReference,
      owner : ProjectNativeInstanceTypeKey,
      roots : Hash(Int32, ProjectNativeInstanceClass),
      results : Hash(Int32, ProjectNativeInstanceInvocation),
    ) : Bool
      seen = Set(Int32).new
      current = reference
      expected = owner
      while current.is_a?(ProjectNativeInstanceResultRef)
        id = current.value_id
        return false unless seen.add?(id)
        call = results[id]?
        return false unless call && call.result_id == id &&
                            call.method_ir.method.result_type.nominal_key.try(&.same_type?(expected))
        expected = call.method_ir.method.owner
        # A factory starts a new origin even when it receives a reference.
        return true if call.class == ProjectNativeInstanceInvocation && call.counter.nil? &&
                       call.method_ir.class == ProjectNativeInstanceMethodIR && call.method_ir.returned_allocation
        argument = call.argument
        case argument
        when Int32
          return false unless getter_compatible?(call)
          current = call.receiver
        when ProjectNativeInstanceReference
          return false unless call.class == ProjectNativeInstanceInvocation && call.counter.nil? &&
                              call.method_ir.class == ProjectNativeInstanceMethodIR &&
                              (formal = call.method_ir.forwarded_reference_formal)
          current = formal.parameter ? argument : call.receiver
        else
          return false
        end
      end
      current.is_a?(ProjectNativeInstanceRootRef) &&
        roots[current.slot]?.try(&.type_key.same_type?(expected)) == true
    end

    # Collect the main namespace only. Stop before the joined instruction so
    # its worker-local result IDs cannot shadow main results.
    def self.capture_prefix(instructions : Array(ProjectNativeInstanceProgramInstruction)) : Tuple(Hash(Int32, ProjectNativeInstanceClass), Hash(Int32, ProjectNativeInstanceInvocation))
      roots = {} of Int32 => ProjectNativeInstanceClass
      results = {} of Int32 => ProjectNativeInstanceInvocation
      instructions.each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          roots[instruction.logical_object_id] = instruction.klass
        when ProjectNativeInstanceInvocation
          results[instruction.result_id] = instruction if instruction.method_ir.method.result_type.kind.reference?
        when ProjectNativeInstanceJoinedThreadInstruction
          break
        end
      end
      {roots, results}
    end

    def self.worker_compatible?(invocation : ProjectNativeInstanceInvocation, klass : ProjectNativeInstanceClass) : Bool
      ir = invocation.method_ir
      invocation.class == ProjectNativeInstanceInvocation && ir.class == ProjectNativeInstanceMethodIR &&
        invocation.argument.is_a?(Int32) && invocation.counter.nil? &&
        ir.allocation_count == 0 && ir.reference_tail.nil? &&
        klass.fields.size == 1 && klass.fields.first.value_type.kind.int32? &&
        ir.method.result_type.kind.int32? && ir.method.parameters.first.value_type.kind.int32? &&
        ir.operations.all? do |operation|
          case operation.kind
          when .field_read?
            operation.receiver_id == 0 && operation.field.try { |field| field.owner.same_type?(ir.method.owner) && field.value_type.kind.int32? } == true
          when .wrapping_add_int32?, .wrapping_subtract_int32?, .return_value?
            true
          else
            false
          end
        end
    end

    private def self.assignment(tree : SyntaxTree, node : SyntaxNode) : Tuple(SyntaxNode, SyntaxNode)?
      return unless node.kind.assign? && node.children.size == 2
      target = tree.resolve(node.children.first)
      return unless target.kind.var?
      {target, tree.resolve(node.children.last)}
    end

    private def self.thread_path?(tree : SyntaxTree, path : SyntaxNode) : Bool
      return false unless path.kind.path? && path.children.size == 1
      segment = tree.resolve(path.children.first)
      segment.kind.path_segment? && segment.name == "Thread"
    end

    private def self.private_result_local?(tree : SyntaxTree, statements : Array(NodeRef), name : String, allowed : Array(NodeRef)) : Bool
      pending = statements.dup
      while ref = pending.pop?
        node = tree.resolve(ref)
        next if node.kind.class_def? || node.kind.module_def? || node.kind.require?
        return false if node.kind.var? && node.name == name && !allowed.includes?(node.ref)
        pending.concat(node.children)
      end
      true
    end
  end
end
