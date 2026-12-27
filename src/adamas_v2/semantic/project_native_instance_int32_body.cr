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

    def self.statements(origin : ProjectSourceOrigin, body : SyntaxNode?) : Array(SyntaxNode)
      return [] of SyntaxNode if body.nil? || body.kind.nop?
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

    # The target, the operator of a compound assignment, and the right side.
    def self.assignment(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, String?, SyntaxNode)?
      return unless node.children.size == 2
      if node.kind.op_assign?
        operator = node.name
        return unless ARITHMETIC.includes?(operator)
      elsif !node.kind.assign?
        return
      end
      {origin.tree.resolve(node.children.first), operator, origin.tree.resolve(node.children.last)}
    end

    # Crystal refuses `x = x` and `@x = @x`.
    def self.no_effect?(origin : ProjectSourceOrigin, target : SyntaxNode, right : SyntaxNode) : Bool
      while (inner = unwrap(origin, right)) != right
        right = inner
      end
      right.kind == target.kind && right.name == target.name && (right.kind.var? || right.kind.instance_variable?)
    end

    # The operands of `&&` or `||`, and whether both must hold.
    def self.logical(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, SyntaxNode, Bool)?
      return unless (node.kind.and? || node.kind.or?) && node.children.size == 2
      {origin.tree.resolve(node.children.first), origin.tree.resolve(node.children.last), node.kind.and?}
    end

    def self.negated(origin : ProjectSourceOrigin, node : SyntaxNode) : SyntaxNode?
      origin.tree.resolve(node.children.first) if node.kind.not? && node.children.size == 1
    end

    # The condition, the arm that runs if it holds, and the other arm.
    def self.branch(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?)?
      return unless (node.kind.if? || node.kind.unless? || node.kind.ternary?) && node.children.size.in?(2, 3)
      parts = children(origin, node)
      node.kind.unless? ? {parts[0], parts[2]?, parts[1]} : {parts[0], parts[1], parts[2]?}
    end

    # A parameter that the body assigns lives in a slot like a local. The scan
    # does not recurse.
    def self.assigned_parameters(origin : ProjectSourceOrigin, method : ProjectNativeInstanceMethod, body : SyntaxNode) : Array(String)
      assigned = Set(String).new
      pending = [body]
      while node = pending.pop?
        parts = assignment(origin, node)
        parts.try { |target, _, _| variable(target).try { |name| assigned << name } }
        node.children.each { |ref| pending << origin.tree.resolve(ref) }
      end
      method.parameters.map(&.name).select { |name| assigned.includes?(name) }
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
  # its receiver. Its locals, the parameters that it assigns and the results of
  # its conditional values are numbered slots. So no block needs a merge of its
  # own: a value ID crosses blocks only from the code before a conditional value
  # to the code after it. A read of a local needs an assignment on every path to
  # it: Crystal gives any other local the type `Int32 | Nil`.
  #
  # `&&`, `||` and `!` are jumps between comparisons. The last comparison of a
  # condition is the operation of the branch or the loop. Each other one is a
  # test: one result goes on to the code that follows, the other jumps to a
  # later label.
  private class ProjectNativeInt32BodyLowering
    # A place that a condition can jump to. It has a number after the first jump.
    private class Target
      property label : Int32?
    end

    # The locals that have a value if the condition holds, and if it does not.
    private alias Outcome = Tuple(Set(String), Set(String))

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
      @next_slot = 0
      @next_label = 0
      @assigned = Set(String).new
    end

    def lower(body : SyntaxNode) : Array(ProjectNativeInstanceIROperation)
      ProjectNativeInt32BodySource.assigned_parameters(@origin, @method, body).each do |name|
        write_local(name, ProjectNativeInt32BodySource.parameter_id(@method, name).not_nil!, @method.body)
      end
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
      if node.kind.while?
        lower_loop(node, depth)
      elsif parts = ProjectNativeInt32BodySource.branch(@origin, node)
        lower_branch(node, parts, depth)
      elsif parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        assign(node, parts, depth)
      else
        # A discarded checked addition can still overflow.
        value(node, depth)
      end
    end

    private def lower_loop(node : SyntaxNode, depth : Int32) : Nil
      raise unsupported(node) unless node.children.size == 2
      condition_node, body = ProjectNativeInt32BodySource.children(@origin, node)
      @operations << ProjectNativeInstanceIROperation.loop_marker(ProjectNativeInstanceIROperationKind::LoopStart, handle(node))
      met, other = Target.new, Target.new
      # The body can run zero times.
      @assigned, after = condition(condition_node, false, depth, met, other, true, ProjectNativeInstanceIROperationKind::LoopCondition)
      place(met, node)
      block(ProjectNativeInt32BodySource.statements(@origin, body), depth + 1)
      @assigned = after
      @operations << ProjectNativeInstanceIROperation.loop_marker(ProjectNativeInstanceIROperationKind::LoopEnd, handle(node))
      place(other, node)
    end

    # With a slot, each arm ends with a value for it.
    private def lower_branch(node : SyntaxNode, parts : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?), depth : Int32, slot : Int32? = nil) : Nil
      condition_node, yes, no = parts
      met, other = Target.new, Target.new
      @assigned, without = condition(condition_node, false, depth, met, other, true, ProjectNativeInstanceIROperationKind::FieldIf)
      place(met, node)
      arm(node, yes, depth + 1, slot)
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldElse, handle(no || node))
      after = @assigned
      @assigned = without
      place(other, node)
      arm(node, no, depth + 1, slot)
      @assigned &= after
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldEnd, handle(node))
    end

    private def arm(node : SyntaxNode, body : SyntaxNode?, depth : Int32, slot : Int32?) : Nil
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      return block(statements, depth) unless slot
      last = statements.pop? || raise refusal("MissingBranchValue", "each arm of a conditional value in an Int32 method needs an Int32 value", node)
      block(statements, depth)
      @operations << ProjectNativeInstanceIROperation.local_write(slot, value(last, depth), handle(node))
    end

    # The value of an assignment is the value that it stores. A compound
    # assignment reads its target before the right side, and evaluates an
    # index once.
    private def assign(node : SyntaxNode, parts : Tuple(SyntaxNode, String?, SyntaxNode), depth : Int32) : Int32
      target, operator, right = parts
      if operator && (access = ProjectNativeInt32BodySource.array_access(@origin, target))
        field = array_field(access[0], target)
        index = array_index(access[1], field.value_type.array_length, depth + 1)
        old = issue { |id| ProjectNativeInstanceIROperation.array_read(id, index, field, binding(target), handle(target)) }
        stored = combine(node, operator, old, value(right, depth))
        @operations << ProjectNativeInstanceIROperation.array_write(index, stored, field, binding(node, "[]="), handle(node))
        return stored
      end
      name = ProjectNativeInt32BodySource.variable(target)
      field = int32_field(target) unless name
      if operator
        old = value(target, depth)
        stored = combine(node, operator, old, value(right, depth))
      else
        raise refusal("UselessAssignment", "an assignment of a variable to itself has no effect", node) if ProjectNativeInt32BodySource.no_effect?(@origin, target, right)
        stored = value(right, depth)
      end
      if name
        write_local(name, stored, handle(node))
      elsif field
        @operations << ProjectNativeInstanceIROperation.field_write(stored, field, handle(node))
      end
      stored
    end

    private def combine(node : SyntaxNode, operator : String, left : Int32, right : Int32) : Int32
      issue { |id| ProjectNativeInstanceIROperation.binary_int32(id, left, right, binding(node, operator), handle(node)) }
    end

    private def write_local(name : String, stored : Int32, source : ProjectHirNodeHandle) : Nil
      slot = @slots[name] ||= new_slot
      @assigned << name
      @operations << ProjectNativeInstanceIROperation.local_write(slot, stored, source)
    end

    private def new_slot : Int32
      @next_slot += 1
      @next_slot - 1
    end

    # The code after this condition runs if its result is `onward`. The other
    # result jumps. The last comparison is the operation `last`, and its jump
    # is part of the branch or the loop.
    private def condition(
      node : SyntaxNode, negated : Bool, depth : Int32, met : Target, other : Target, onward : Bool,
      last : ProjectNativeInstanceIROperationKind? = nil,
    ) : Outcome
      check_depth(node, depth)
      inner = ProjectNativeInt32BodySource.unwrap(@origin, node)
      return condition(inner, negated, depth + 1, met, other, onward, last) unless inner.same?(node)
      if inner = ProjectNativeInt32BodySource.negated(@origin, node)
        yes, no = condition(inner, !negated, depth + 1, met, other, onward, last)
        return {no, yes}
      end
      if parts = ProjectNativeInt32BodySource.logical(@origin, node)
        left, right, both = parts
        # `!(a && b)` is `!a || !b`.
        needs_both = both != negated
        middle = Target.new
        yes, no = condition(left, negated, depth + 1, needs_both ? middle : met, needs_both ? other : middle, needs_both)
        always = yes & no
        place(middle, node)
        @assigned = (both ? yes : always).dup
        earlier = @slots.keys
        added, _ = condition(right, negated, depth + 1, met, other, onward, last)
        # Crystal lets a local that the right side of `&&` assigns lose `Nil`
        # only if no code before the right side assigns it. It never does so
        # for the right side of `||`.
        return {both ? yes | (added - earlier) : always.dup, always}
      end
      operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::COMPARISONS) ||
                 raise refusal("UnsupportedMethodCondition", "a condition in an Int32 method joins comparisons of two Int32 values with '&&', '||' and '!'", node)
      left_id = value(operands[0], depth + 1)
      right_id = value(operands[1], depth + 1)
      jump_if = onward == negated
      @operations << case last
      when Nil
        target = onward ? other : met
        label = target.label ||= new_label
        ProjectNativeInstanceIROperation.condition_test(left_id, right_id, binding(node), handle(node), jump_if, label)
      when .loop_condition?
        ProjectNativeInstanceIROperation.loop_condition(left_id, right_id, binding(node), handle(node), jump_if)
      else
        ProjectNativeInstanceIROperation.field_if(left_id, right_id, binding(node), handle(node), jump_if)
      end
      {@assigned.dup, @assigned.dup}
    end

    private def place(target : Target, node : SyntaxNode) : Nil
      target.label.try { |label| @operations << ProjectNativeInstanceIROperation.jump_label(label, handle(node)) }
    end

    private def new_label : Int32
      @next_label += 1
      @next_label - 1
    end

    private def value(node : SyntaxNode, depth : Int32) : Int32
      check_depth(node, depth)
      if node.kind.expressions_paren? && node.children.size == 1
        return value(ProjectNativeInt32BodySource.unwrap(@origin, node), depth + 1)
      end
      if parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        return assign(node, parts, depth + 1)
      end
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        slot = new_slot
        lower_branch(node, parts, depth, slot)
        return issue { |id| ProjectNativeInstanceIROperation.local_read(id, slot, handle(node)) }
      end
      if operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::ARITHMETIC)
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        return issue { |id| ProjectNativeInstanceIROperation.binary_int32(id, left, right, binding(node), handle(node)) }
      end
      if name = ProjectNativeInt32BodySource.variable(node)
        slot = @slots[name]?
        if slot.nil? && (id = ProjectNativeInt32BodySource.parameter_id(@method, name))
          return id
        end
        unless slot && @assigned.includes?(name)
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
      field = array_field(receiver, node)
      index = array_index(index_node, field.value_type.array_length, depth + 1)
      unless stored_node
        return issue { |id| ProjectNativeInstanceIROperation.array_read(id, index, field, binding(node), handle(node)) }
      end
      stored = value(stored_node, depth + 1)
      @operations << ProjectNativeInstanceIROperation.array_write(index, stored, field, binding(node), handle(node))
      stored
    end

    private def array_field(receiver : SyntaxNode, node : SyntaxNode) : ProjectNativeInstanceField
      ProjectNativeInt32BodySource.field(@inventory, @method, receiver, ProjectNativeInstanceTypeKind::Int32Array) ||
        raise refusal("InvalidArrayReceiver", "an index needs an Int32 array field of the receiver", node)
    end

    private def issue(& : Int32 -> ProjectNativeInstanceIROperation) : Int32
      id = @next_id
      @operations << yield id
      @next_id += 1
      id
    end

    # The operators of a compound assignment have no call node. Each has an
    # Int32 or an array as its receiver, which no macro of a project can have.
    private def binding(node : SyntaxNode, spelling : String? = node.name) : ProjectNativeCoreBinding
      if node.kind.call? && (message = @macro_call_admission.try(&.refusal_for_revision_call(@origin.revision, @origin.tree, node)))
        raise refusal("MacroAdmissionRefused", message, node)
      end
      selected = @core_bindings.try do |bindings|
        case spelling
        when "[]"  then bindings.int32_array_read_for(@inventory)
        when "[]=" then bindings.int32_array_write_for(@inventory)
        else            bindings.int32_operator_for(@inventory, spelling)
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
      refusal("UnsupportedMethodStatement", "an Int32 method supports only Int32 assignments, 'if', 'unless', '? :', 'while', decimal literals, '+', '-', '*', '&+', '&-', '&*', '//' and '%', and an index into an Int32 array field", node)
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
      @labels = 0
    end

    def validate!(body : SyntaxNode) : Nil
      ProjectNativeInt32BodySource.assigned_parameters(@origin, @method, body).each do |name|
        written = write_local(name, ProjectNativeInt32BodySource.parameter_id(@method, name).not_nil!)
        raise ArgumentError.new("Int32 body copies a parameter from another source") unless written.source.source_ref == @method.body.source_ref
      end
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
      if node.kind.while?
        children = ProjectNativeInt32BodySource.children(@origin, node)
        raise ArgumentError.new("invalid loop") unless children.size == 2
        source!(take(:loop_start), node)
        exits = condition(:loop_condition, children[0], depth)
        label!(exits.met, node)
        @assigned = exits.assigned_if_met
        arm(node, children[1], depth, nil)
        @assigned = exits.assigned_if_not
        source!(take(:loop_end), node)
        label!(exits.other, node)
      elsif parts = ProjectNativeInt32BodySource.branch(@origin, node)
        branch(node, parts, depth, nil)
      elsif parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        assign(node, parts, depth)
      else
        value(node, depth)
      end
    end

    private def branch(node : SyntaxNode, parts : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?), depth : Int32, slot : Int32?) : Nil
      test, met, other = parts
      exits = condition(:field_if, test, depth)
      label!(exits.met, node)
      @assigned = exits.assigned_if_met
      arm(node, met, depth, slot)
      yes = @assigned
      @assigned = exits.assigned_if_not
      source!(take(:field_else), other || node)
      label!(exits.other, node)
      arm(node, other, depth, slot)
      @assigned = Set(String).new(@assigned.select { |name| yes.includes?(name) })
      source!(take(:field_end), node)
    end

    private def arm(node : SyntaxNode, body : SyntaxNode?, depth : Int32, slot : Int32?) : Nil
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      if slot
        raise ArgumentError.new("arm of a conditional value has no value") if statements.empty?
        statements[...-1].each { |statement| replay(statement, depth + 1) }
        source!(take(:local_write, left: value(statements.last, depth + 1), slot: slot), node)
      else
        statements.each { |statement| replay(statement, depth + 1) }
      end
    end

    private def assign(node : SyntaxNode, parts : Tuple(SyntaxNode, String?, SyntaxNode), depth : Int32) : Int32
      target, operator, right = parts
      if operator && (access = ProjectNativeInt32BodySource.array_access(@origin, target))
        array = array_field!(access[0])
        index = array_index(access[1], array.value_type.array_length, depth + 1)
        old = result!(take(:array_read, result: @next_id, receiver: 0, left: index, field: array, operator: ProjectNativeCoreBindingOperation::Int32ArrayRead), target)
        stored = combine(node, operator, old, value(right, depth))
        source!(take(:array_write, receiver: 0, left: index, right: stored, field: array, operator: ProjectNativeCoreBindingOperation::Int32ArrayWrite), node)
        return stored
      end
      if operator
        old = value(target, depth)
        stored = combine(node, operator, old, value(right, depth))
      else
        stored = value(right, depth)
      end
      if name = ProjectNativeInt32BodySource.variable(target)
        source!(write_local(name, stored), node)
      else
        source!(take(:field_write, receiver: 0, left: stored, field: field!(target)), node)
      end
      stored
    end

    private def combine(node : SyntaxNode, spelling : String, left : Int32, right : Int32) : Int32
      result!(take(arithmetic(spelling), result: @next_id, left: left, right: right, operator: operator(spelling)), node)
    end

    private def write_local(name : String, stored : Int32) : ProjectNativeInstanceIROperation
      @slots << name unless @slots.includes?(name)
      @assigned << name
      take(:local_write, left: stored, slot: @slots.index!(name))
    end

    private def result!(op : ProjectNativeInstanceIROperation, node : SyntaxNode) : Int32
      source!(op, node)
      @next_id += 1
      @next_id - 1
    end

    # The labels that the comparisons of one condition jump to when it holds
    # and when it does not, and the locals that then have a value.
    private record Exits, met : Int32?, other : Int32?, assigned_if_met : Set(String), assigned_if_not : Set(String)

    # Read the comparisons from left to right. Each one but the last decides a
    # part of the condition, and the jump goes to the first code that still
    # depends on that part.
    private def condition(kind : ProjectNativeInstanceIROperationKind, node : SyntaxNode, depth : Int32) : Exits
      met = [nil] of Int32?
      other = [nil] of Int32?
      assigned = part(kind, node, true, depth, met, other)
      Exits.new(met[0], other[0], assigned[0], assigned[1])
    end

    # `positive` is false under an odd number of `!`. A one-element array holds
    # the number of a label, or nil before the first jump to it. The operation
    # `kind` ends the whole condition, and `condition_test` ends any other part.
    # Such a part continues with the next one if it has the result `goes_on`.
    private def part(
      kind : ProjectNativeInstanceIROperationKind, node : SyntaxNode, positive : Bool, depth : Int32,
      met : Array(Int32?), other : Array(Int32?), goes_on : Bool = true,
    ) : Tuple(Set(String), Set(String))
      check_depth(depth)
      inner = ProjectNativeInt32BodySource.unwrap(@origin, node)
      return part(kind, inner, positive, depth + 1, met, other, goes_on) unless inner.same?(node)
      if inner = ProjectNativeInt32BodySource.negated(@origin, node)
        return part(kind, inner, !positive, depth + 1, met, other, goes_on).reverse
      end
      if parts = ProjectNativeInt32BodySource.logical(@origin, node)
        first, second, conjunction = parts
        between = [nil] of Int32?
        # The first part holds and more must hold, or it fails and more can hold.
        if conjunction == positive
          assigned = part(:condition_test, first, positive, depth + 1, between, other, true)
        else
          assigned = part(:condition_test, first, positive, depth + 1, met, between, false)
        end
        surely = assigned[0] & assigned[1]
        label!(between[0], node)
        @assigned = (conjunction ? assigned[0] : surely).dup
        # A local that has a slot here keeps its state from the first part.
        slots = @slots.size
        added = part(kind, second, positive, depth + 1, met, other, goes_on)[0]
        return {surely.dup, surely} unless conjunction
        return {assigned[0] | added.select { |name| @slots.index!(name) >= slots }.to_set, surely}
      end
      operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::COMPARISONS) ||
                 raise ArgumentError.new("invalid condition in an Int32 body")
      left = value(operands[0], depth + 1)
      right = value(operands[1], depth + 1)
      if kind.condition_test?
        target = goes_on ? other : met
        number = target[0] ||= next_label
      end
      # The comparison jumps if the part does not have the result `goes_on`.
      jump_if = positive ? !goes_on : goes_on
      source!(take(kind, left: left, right: right, operator: operator(node.name), label: number, jump_if: jump_if), node)
      {@assigned.dup, @assigned.dup}
    end

    private def next_label : Int32
      @labels += 1
      @labels - 1
    end

    private def label!(number : Int32?, node : SyntaxNode) : Nil
      source!(take(:jump_label, label: number), node) if number
    end

    private def value(node : SyntaxNode, depth : Int32) : Int32
      check_depth(depth)
      inner = ProjectNativeInt32BodySource.unwrap(@origin, node)
      return value(inner, depth + 1) unless inner.same?(node)
      if parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        return assign(node, parts, depth + 1)
      end
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        # No variable has an empty name.
        @slots << ""
        slot = @slots.size - 1
        branch(node, parts, depth, slot)
        return result!(take(:local_read, result: @next_id, slot: slot), node)
      end
      if operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::ARITHMETIC)
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        return combine(node, node.name.not_nil!, left, right)
      elsif name = ProjectNativeInt32BodySource.variable(node)
        if !@slots.includes?(name) && (id = ProjectNativeInt32BodySource.parameter_id(@method, name))
          return id
        end
        raise ArgumentError.new("Int32 body reads an unassigned local") unless @assigned.includes?(name)
        op = take(:local_read, result: @next_id, slot: @slots.index!(name))
      elsif node.kind.instance_variable?
        op = take(:field_read, result: @next_id, receiver: 0, field: field!(node))
      elsif access = ProjectNativeInt32BodySource.array_access(@origin, node)
        receiver, index_node, stored_node = access
        array = array_field!(receiver)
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
      result!(op, node)
    end

    private def arithmetic(spelling : String) : ProjectNativeInstanceIROperationKind
      case spelling
      when "+"  then ProjectNativeInstanceIROperationKind::CheckedAddInt32
      when "-"  then ProjectNativeInstanceIROperationKind::CheckedSubtractInt32
      when "*"  then ProjectNativeInstanceIROperationKind::CheckedMultiplyInt32
      when "&+" then ProjectNativeInstanceIROperationKind::WrappingAddInt32
      when "&*" then ProjectNativeInstanceIROperationKind::WrappingMultiplyInt32
      when "//" then ProjectNativeInstanceIROperationKind::FloorDivideInt32
      when "%"  then ProjectNativeInstanceIROperationKind::FloorModuloInt32
      else           ProjectNativeInstanceIROperationKind::WrappingSubtractInt32
      end
    end

    private def operator(spelling : String?) : ProjectNativeCoreBindingOperation
      ProjectNativeCoreBindingOperation.for_int32_operator?(spelling) || raise ArgumentError.new("invalid operator in an Int32 body")
    end

    private def array_field!(receiver : SyntaxNode) : ProjectNativeInstanceField
      ProjectNativeInt32BodySource.field(@inventory, @method, receiver, ProjectNativeInstanceTypeKind::Int32Array) ||
        raise ArgumentError.new("invalid array receiver in an Int32 body")
    end

    private def array_index(node : SyntaxNode, length : Int32, depth : Int32) : Int32
      literal = ProjectNativeInt32BodySource.literal_index(@origin, node) unless @origin.tree.language_profile.crystal?
      return value(node, depth) unless literal
      source, index = literal
      raise ArgumentError.new("array index in an Int32 body is out of bounds") unless -length <= index < length
      result!(take(:constant_int32, result: @next_id, literal: index < 0 ? index + length : index), source)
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
      label : Int32? = nil,
      jump_if : Bool = false,
    ) : ProjectNativeInstanceIROperation
      op = @operations[@cursor]? || raise ArgumentError.new("missing Int32 body operation")
      @cursor += 1
      bound = op.core_binding
      authorized = operator && bound ? bound.authorized_for?(@inventory, operator) : operator.nil? && bound.nil?
      same_field = field ? op.field.try(&.same?(field)) == true : op.field.nil?
      unless op.kind == kind && op.result_id == result && op.receiver_id == receiver && op.left_id == left &&
             op.right_id == right && op.local_slot == slot && op.literal == literal && op.label == label && op.jump_if? == jump_if && same_field && authorized &&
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
