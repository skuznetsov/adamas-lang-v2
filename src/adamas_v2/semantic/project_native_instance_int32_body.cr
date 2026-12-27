require "./project_native_instance_ir"

module AdamasV2
  # Source shapes that the lowering of an Int32 body and its replay both use.
  # The nodes come from the sealed tree; neither side trusts the other's IDs.
  private module ProjectNativeInt32BodySource
    # Source controls the nesting, and both walks recurse once per level.
    MAX_DEPTH = 64

    # A body with a loop or an array access always takes this lane. One with a
    # call belongs to the lanes of allocating methods, and a body that the
    # field sequence covers stays there. The scan does not recurse.
    def self.applies?(origin : ProjectSourceOrigin, method : ProjectNativeInstanceMethod, body : SyntaxNode) : Bool
      calls = false
      pending = [body]
      while node = pending.pop?
        return true if node.kind.while? && body.kind.expressions?
        if node.kind.call?
          form = node.call_form
          return true if form && (form.index_read? || form.index_write?)
          calls ||= form.nil? || !form.operator?
        end
        node.children.each { |ref| pending << origin.tree.resolve(ref) }
      end
      !calls && (method.parameters.size > 1 || !ProjectNativeFieldSequenceSource.covers?(origin, body, method.parameters.first))
    end

    def self.children(origin : ProjectSourceOrigin, node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| origin.tree.resolve(ref) }
    end

    def self.statements(origin : ProjectSourceOrigin, body : SyntaxNode) : Array(SyntaxNode)
      return [] of SyntaxNode if body.kind.nop?
      body.kind.expressions? ? children(origin, body) : [body]
    end

    ARITHMETIC  = {"+", "-", "*", "&+", "&-", "&*", "//", "%"}
    COMPARISONS = {">", ">=", "<", "<=", "==", "!="}

    # One pair of parentheses holds one expression.
    def self.unwrap(origin : ProjectSourceOrigin, node : SyntaxNode) : SyntaxNode
      return node unless node.kind.expressions_paren? && node.children.size == 1
      origin.tree.resolve(node.children.first)
    end

    def self.operands(origin : ProjectSourceOrigin, node : SyntaxNode, operators : Tuple) : Tuple(SyntaxNode, SyntaxNode)?
      return unless node.kind.call? && node.call_form.try(&.operator?) == true && node.children.size == 2 && operators.includes?(node.name)
      {origin.tree.resolve(node.children.first), origin.tree.resolve(node.children.last)}
    end

    # The receiver, the index, and the stored value of an array access.
    def self.array_access(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, SyntaxNode, SyntaxNode?)?
      return unless node.kind.call? && (form = node.call_form)
      parts = children(origin, node)
      if form.index_read? && node.name == "[]" && parts.size == 2
        {parts[0], parts[1], nil}
      elsif form.index_write? && node.name == "[]=" && parts.size == 3
        {parts[0], parts[1], parts[2]}
      end
    end

    # The literal that is the whole index, within any parentheses.
    def self.literal_index(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, Int32)?
      until (inner = unwrap(origin, node)).same?(node)
        node = inner
      end
      ProjectNativeInstanceReferenceTailSource.literal(node).try { |literal| {node, literal} }
    end

    def self.variable(node : SyntaxNode) : String?
      node.name if node.kind.var? && node.children.empty? && node.name != "self"
    end

    # The receiver has the value ID 0 and the parameters follow it in order.
    def self.parameter_id(method : ProjectNativeInstanceMethod, name : String) : Int32?
      method.parameters.index { |parameter| parameter.name == name }.try(&.+(1))
    end

    def self.field(inventory : ProjectNativeInstanceInventory, method : ProjectNativeInstanceMethod, node : SyntaxNode, kind = ProjectNativeInstanceTypeKind::Int32) : ProjectNativeInstanceField?
      name = node.name
      return unless node.kind.instance_variable? && node.children.empty? && name && name.starts_with?('@')
      field = inventory.resolve_field(method.owner, name[1..])
      field if field && field.value_type.kind == kind
    end
  end

  # An Int32 method that uses only its parameters, its locals and the fields of
  # its receiver. Its locals are numbered slots, so a value ID never crosses a
  # statement and no block needs a merge of its own. A read of a local needs an
  # assignment on every path to it: Crystal gives any other local the type
  # `Int32 | Nil`.
  private class ProjectNativeInt32BodyLowering
    def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      @origin : ProjectSourceOrigin,
      @core_bindings : ProjectNativeCoreBindingSet?,
      @macro_call_admission : ProjectNativeMacroCallAdmission?,
    )
      @operations = [] of ProjectNativeInstanceIROperation
      @next_id = @method.parameters.size + 1
      @slots = {} of String => Int32
      @assigned = Set(String).new
    end

    def lower(body : SyntaxNode) : Array(ProjectNativeInstanceIROperation)
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      result = statements.pop? || raise unsupported(body)
      block(statements, 0)
      @operations << ProjectNativeInstanceIROperation.return_value(value(result, 0), @method.body)
      @operations
    end

    private def block(statements : Array(SyntaxNode), depth : Int32) : Nil
      statements.each { |statement| lower_statement(statement, depth) }
    end

    private def lower_statement(node : SyntaxNode, depth : Int32) : Nil
      check_depth(node, depth)
      source = handle(node)
      children = ProjectNativeInt32BodySource.children(@origin, node)
      case node.kind
      when .while?
        raise unsupported(node) unless children.size == 2
        @operations << ProjectNativeInstanceIROperation.loop_marker(ProjectNativeInstanceIROperationKind::LoopStart, source)
        left, right, binding = condition(children[0], depth)
        @operations << ProjectNativeInstanceIROperation.loop_condition(left, right, binding, handle(children[0]))
        # The body can run zero times.
        before = @assigned.dup
        block(ProjectNativeInt32BodySource.statements(@origin, children[1]), depth + 1)
        @assigned = before
        @operations << ProjectNativeInstanceIROperation.loop_marker(ProjectNativeInstanceIROperationKind::LoopEnd, source)
      when .if?
        raise unsupported(node) unless children.size.in?(2, 3)
        left, right, binding = condition(children[0], depth)
        @operations << ProjectNativeInstanceIROperation.field_if(left, right, binding, handle(children[0]))
        before = @assigned.dup
        block(ProjectNativeInt32BodySource.statements(@origin, children[1]), depth + 1)
        @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldElse, handle(children[2]? || node))
        after = @assigned
        @assigned = before
        block(ProjectNativeInt32BodySource.statements(@origin, children[2]), depth + 1) if children[2]?
        @assigned &= after
        @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldEnd, source)
      when .assign?
        raise unsupported(node) unless children.size == 2
        target = children[0]
        stored = value(children[1], depth)
        if name = ProjectNativeInt32BodySource.variable(target)
          if ProjectNativeInt32BodySource.parameter_id(@method, name)
            raise refusal("UnsupportedMethodStatement", "an Int32 method cannot assign its parameter", target)
          end
          slot = @slots[name] ||= @slots.size
          @assigned << name
          @operations << ProjectNativeInstanceIROperation.local_write(slot, stored, source)
        else
          @operations << ProjectNativeInstanceIROperation.field_write(stored, int32_field(target), source)
        end
      else
        # A discarded checked addition can still overflow.
        value(node, depth)
      end
    end

    private def condition(node : SyntaxNode, depth : Int32) : Tuple(Int32, Int32, ProjectNativeCoreBinding)
      call = ProjectNativeInt32BodySource.unwrap(@origin, node)
      operands = ProjectNativeInt32BodySource.operands(@origin, call, ProjectNativeInt32BodySource::COMPARISONS) ||
                 raise refusal("UnsupportedMethodCondition", "a condition in an Int32 method is one comparison of two Int32 values", node)
      left = value(operands[0], depth + 1)
      right = value(operands[1], depth + 1)
      {left, right, binding(call)}
    end

    private def value(node : SyntaxNode, depth : Int32) : Int32
      check_depth(node, depth)
      if node.kind.expressions_paren? && node.children.size == 1
        return value(ProjectNativeInt32BodySource.unwrap(@origin, node), depth + 1)
      end
      if operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::ARITHMETIC)
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        return issue { |id| ProjectNativeInstanceIROperation.binary_int32(id, left, right, binding(node), handle(node)) }
      end
      if name = ProjectNativeInt32BodySource.variable(node)
        if id = ProjectNativeInt32BodySource.parameter_id(@method, name)
          return id
        end
        unless (slot = @slots[name]?) && @assigned.includes?(name)
          raise refusal("UnassignedMethodLocal", "an Int32 method reads a local that some path does not assign", node)
        end
        return issue { |id| ProjectNativeInstanceIROperation.local_read(id, slot, handle(node)) }
      end
      if node.kind.instance_variable?
        field = int32_field(node)
        return issue { |id| ProjectNativeInstanceIROperation.field_read(id, field, handle(node)) }
      end
      if access = ProjectNativeInt32BodySource.array_access(@origin, node)
        return array_access(node, access, depth)
      end
      literal = ProjectNativeInstanceReferenceTailSource.literal(node) || raise unsupported(node)
      issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, literal, handle(node)) }
    end

    # Only a literal counts from the end in Adamas source. One outside the
    # array is an error here because it can never pass the check.
    private def array_index(node : SyntaxNode, length : Int32, depth : Int32) : Int32
      literal = ProjectNativeInt32BodySource.literal_index(@origin, node) unless @origin.tree.language_profile.crystal?
      return value(node, depth) unless literal
      source, index = literal
      unless -length <= index < length
        raise refusal("ArrayIndexOutOfBounds", "index #{index} is outside an array of #{length} elements", source)
      end
      index += length if index < 0
      issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, index, handle(source)) }
    end

    # Both operands are evaluated before the index is checked. A store has the
    # value that it stored.
    private def array_access(node : SyntaxNode, access : Tuple(SyntaxNode, SyntaxNode, SyntaxNode?), depth : Int32) : Int32
      receiver, index_node, stored_node = access
      field = ProjectNativeInt32BodySource.field(@inventory, @method, receiver, ProjectNativeInstanceTypeKind::Int32Array) ||
              raise refusal("InvalidArrayReceiver", "an index needs an Int32 array field of the receiver", node)
      index = array_index(index_node, field.value_type.array_length, depth + 1)
      unless stored_node
        return issue { |id| ProjectNativeInstanceIROperation.array_read(id, index, field, binding(node), handle(node)) }
      end
      stored = value(stored_node, depth + 1)
      @operations << ProjectNativeInstanceIROperation.array_write(index, stored, field, binding(node), handle(node))
      stored
    end

    private def issue(& : Int32 -> ProjectNativeInstanceIROperation) : Int32
      id = @next_id
      @operations << yield id
      @next_id += 1
      id
    end

    private def binding(node : SyntaxNode) : ProjectNativeCoreBinding
      if message = @macro_call_admission.try(&.refusal_for_revision_call(@origin.revision, @origin.tree, node))
        raise refusal("MacroAdmissionRefused", message, node)
      end
      selected = @core_bindings.try do |bindings|
        case node.name
        when "[]"  then bindings.int32_array_read_for(@inventory)
        when "[]=" then bindings.int32_array_write_for(@inventory)
        else            bindings.int32_operator_for(@inventory, node.name)
        end
      end
      selected || raise refusal("UnresolvedOperatorBinding", "operator spelling and scalar annotations do not prove the selected pinned Int32 operation", node)
    end

    private def int32_field(node : SyntaxNode) : ProjectNativeInstanceField
      ProjectNativeInt32BodySource.field(@inventory, @method, node) ||
        raise refusal("InvalidMethodField", "an Int32 method uses only its locals and Int32 fields of its receiver", node)
    end

    private def check_depth(node : SyntaxNode, depth : Int32) : Nil
      return if depth <= ProjectNativeInt32BodySource::MAX_DEPTH
      raise refusal("UnsupportedMethodStatement", "an Int32 method nests more than #{ProjectNativeInt32BodySource::MAX_DEPTH} levels deep", node)
    end

    private def handle(node : SyntaxNode) : ProjectHirNodeHandle
      @inventory.bridge.to_hir(@origin.ref(node.ref))
    end

    private def unsupported(node : SyntaxNode) : ProjectNativeInstanceIRRefusal
      refusal("UnsupportedMethodStatement", "an Int32 method supports only Int32 assignments, 'if', 'while', decimal literals, '+', '-', '*', '&+', '&-', '&*', '//' and '%', and an index into an Int32 array field", node)
    end

    private def refusal(code : String, message : String, node : SyntaxNode) : ProjectNativeInstanceIRRefusal
      ProjectNativeInstanceIRRefusal.new(code, message, handle(node))
    end
  end

  # Walk the source again and require exactly the operations that it implies,
  # with the same slots and value IDs.
  private class ProjectNativeInt32BodyReplay
    def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      @origin : ProjectSourceOrigin,
      @operations : Array(ProjectNativeInstanceIROperation),
    )
      @cursor = 0
      @next_id = @method.parameters.size + 1
      @slots = [] of String
      @assigned = Set(String).new
    end

    def validate!(body : SyntaxNode) : Nil
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      raise ArgumentError.new("Int32 body has no result") if statements.empty?
      statements[...-1].each { |statement| replay(statement, 0) }
      result = value(statements.last, 0)
      returned = take(:return_value, left: result)
      unless returned.source.source_ref == @method.body.source_ref && @cursor == @operations.size
        raise ArgumentError.new("Int32 body return differs from source or SSA")
      end
      @inventory.bridge.hir_snapshot.resolve(returned.source)
    end

    private def replay(node : SyntaxNode, depth : Int32) : Nil
      check_depth(depth)
      children = ProjectNativeInt32BodySource.children(@origin, node)
      if node.kind.while?
        raise ArgumentError.new("invalid loop") unless children.size == 2
        source!(take(:loop_start), node)
        condition(:loop_condition, children[0], depth)
        before = @assigned.dup
        arm(children[1], depth)
        @assigned = before
        source!(take(:loop_end), node)
      elsif node.kind.if?
        raise ArgumentError.new("invalid branch in an Int32 body") unless children.size.in?(2, 3)
        condition(:field_if, children[0], depth)
        before = @assigned.dup
        arm(children[1], depth)
        yes = @assigned
        @assigned = before
        no = children[2]?
        source!(take(:field_else), no || node)
        arm(no, depth) if no
        @assigned = Set(String).new(@assigned.select { |name| yes.includes?(name) })
        source!(take(:field_end), node)
      elsif node.kind.assign?
        raise ArgumentError.new("invalid assignment in an Int32 body") unless children.size == 2
        stored = value(children[1], depth)
        if name = ProjectNativeInt32BodySource.variable(children[0])
          raise ArgumentError.new("Int32 body assigns its parameter") if ProjectNativeInt32BodySource.parameter_id(@method, name)
          @slots << name unless @slots.includes?(name)
          @assigned << name
          source!(take(:local_write, left: stored, slot: @slots.index!(name)), node)
        else
          source!(take(:field_write, receiver: 0, left: stored, field: field!(children[0])), node)
        end
      else
        value(node, depth)
      end
    end

    private def arm(body : SyntaxNode, depth : Int32) : Nil
      ProjectNativeInt32BodySource.statements(@origin, body).each { |statement| replay(statement, depth + 1) }
    end

    private def condition(kind : ProjectNativeInstanceIROperationKind, node : SyntaxNode, depth : Int32) : Nil
      call = ProjectNativeInt32BodySource.unwrap(@origin, node)
      operands = ProjectNativeInt32BodySource.operands(@origin, call, ProjectNativeInt32BodySource::COMPARISONS) ||
                 raise ArgumentError.new("invalid condition in an Int32 body")
      left = value(operands[0], depth + 1)
      right = value(operands[1], depth + 1)
      source!(take(kind, left: left, right: right, operator: operator(call)), node)
    end

    private def value(node : SyntaxNode, depth : Int32) : Int32
      check_depth(depth)
      inner = ProjectNativeInt32BodySource.unwrap(@origin, node)
      return value(inner, depth + 1) unless inner.same?(node)
      if operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::ARITHMETIC)
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        kind = case node.name
               when "+"  then ProjectNativeInstanceIROperationKind::CheckedAddInt32
               when "-"  then ProjectNativeInstanceIROperationKind::CheckedSubtractInt32
               when "*"  then ProjectNativeInstanceIROperationKind::CheckedMultiplyInt32
               when "&+" then ProjectNativeInstanceIROperationKind::WrappingAddInt32
               when "&*" then ProjectNativeInstanceIROperationKind::WrappingMultiplyInt32
               when "//" then ProjectNativeInstanceIROperationKind::FloorDivideInt32
               when "%"  then ProjectNativeInstanceIROperationKind::FloorModuloInt32
               else           ProjectNativeInstanceIROperationKind::WrappingSubtractInt32
               end
        op = take(kind, result: @next_id, left: left, right: right, operator: operator(node))
      elsif name = ProjectNativeInt32BodySource.variable(node)
        if id = ProjectNativeInt32BodySource.parameter_id(@method, name)
          return id
        end
        raise ArgumentError.new("Int32 body reads an unassigned local") unless @assigned.includes?(name)
        op = take(:local_read, result: @next_id, slot: @slots.index!(name))
      elsif node.kind.instance_variable?
        op = take(:field_read, result: @next_id, receiver: 0, field: field!(node))
      elsif access = ProjectNativeInt32BodySource.array_access(@origin, node)
        receiver, index_node, stored_node = access
        array = ProjectNativeInt32BodySource.field(@inventory, @method, receiver, ProjectNativeInstanceTypeKind::Int32Array) ||
                raise ArgumentError.new("invalid array receiver in an Int32 body")
        index = array_index(index_node, array.value_type.array_length, depth + 1)
        if stored_node
          stored = value(stored_node, depth + 1)
          source!(take(:array_write, receiver: 0, left: index, right: stored, field: array, operator: ProjectNativeCoreBindingOperation::Int32ArrayWrite), node)
          return stored
        end
        op = take(:array_read, result: @next_id, receiver: 0, left: index, field: array, operator: ProjectNativeCoreBindingOperation::Int32ArrayRead)
      else
        literal = ProjectNativeInstanceReferenceTailSource.literal(node) || raise ArgumentError.new("invalid value in an Int32 body")
        op = take(:constant_int32, result: @next_id, literal: literal)
      end
      source!(op, node)
      @next_id += 1
      @next_id - 1
    end

    private def operator(node : SyntaxNode) : ProjectNativeCoreBindingOperation
      ProjectNativeCoreBindingOperation.for_int32_operator?(node.name) || raise ArgumentError.new("invalid operator in an Int32 body")
    end

    private def array_index(node : SyntaxNode, length : Int32, depth : Int32) : Int32
      literal = ProjectNativeInt32BodySource.literal_index(@origin, node) unless @origin.tree.language_profile.crystal?
      return value(node, depth) unless literal
      source, index = literal
      raise ArgumentError.new("array index in an Int32 body is out of bounds") unless -length <= index < length
      source!(take(:constant_int32, result: @next_id, literal: index < 0 ? index + length : index), source)
      @next_id += 1
      @next_id - 1
    end

    # Every operand that the operation does not have must be absent.
    private def take(
      kind : ProjectNativeInstanceIROperationKind,
      *,
      result : Int32? = nil,
      receiver : Int32? = nil,
      left : Int32? = nil,
      right : Int32? = nil,
      field : ProjectNativeInstanceField? = nil,
      operator : ProjectNativeCoreBindingOperation? = nil,
      slot : Int32? = nil,
      literal : Int32? = nil,
    ) : ProjectNativeInstanceIROperation
      op = @operations[@cursor]? || raise ArgumentError.new("missing Int32 body operation")
      @cursor += 1
      bound = op.core_binding
      authorized = operator && bound ? bound.authorized_for?(@inventory, operator) : operator.nil? && bound.nil?
      same_field = field ? op.field.try(&.same?(field)) == true : op.field.nil?
      unless op.kind == kind && op.result_id == result && op.receiver_id == receiver && op.left_id == left &&
             op.right_id == right && op.local_slot == slot && op.literal == literal && same_field && authorized &&
             op.initializer.nil? && op.initializer_scalar.nil? && op.scalar_call.nil? && op.factory_call.nil? && op.return_choice.nil?
        raise ArgumentError.new("Int32 body operation differs from source or SSA")
      end
      op
    end

    private def source!(op : ProjectNativeInstanceIROperation, node : SyntaxNode) : Nil
      @inventory.bridge.hir_snapshot.resolve(op.source)
      return if op.source.source_ref == @inventory.bridge.to_hir(@origin.ref(node.ref)).source_ref
      raise ArgumentError.new("Int32 body operation names another source node")
    end

    private def field!(node : SyntaxNode) : ProjectNativeInstanceField
      ProjectNativeInt32BodySource.field(@inventory, @method, node) || raise ArgumentError.new("invalid field in an Int32 body")
    end

    private def check_depth(depth : Int32) : Nil
      raise ArgumentError.new("Int32 body nests too deep") if depth > ProjectNativeInt32BodySource::MAX_DEPTH
    end
  end
end
