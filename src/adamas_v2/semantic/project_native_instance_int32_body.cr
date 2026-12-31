require "./project_native_instance_ir"

module AdamasV2
  # Source shapes that the lowering of an Int32 body and its replay both use.
  # The nodes come from the sealed tree; neither side trusts the other's IDs.
  private module ProjectNativeInt32BodySource
    # Source controls the nesting, and both walks recurse once per level.
    MAX_DEPTH = 64

    # A body with a loop or an array access always takes this lane. One with a
    # call belongs to the lanes of allocating methods, unless the receiver of
    # each call is that of the method or an instance variable. A body that the
    # field sequence covers stays there. Those lanes need a parameter and only
    # Int32 types, so any other method always comes here. The scan does not
    # recurse.
    def self.applies?(origin : ProjectSourceOrigin, method : ProjectNativeInstanceMethod, body : SyntaxNode) : Bool
      return true if method.parameters.empty? || method.result_type.kind.bool? || !bool_parameters(method).empty?
      calls = false
      pending = [body]
      while node = pending.pop?
        return true if loop?(node) && body.kind.expressions?
        if node.kind.call?
          form = node.call_form
          return true if form && (form.index_read? || form.index_write?)
          calls ||= (form.nil? || !form.operator?) && inner_call(origin, node).nil?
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

    ARITHMETIC  = {"+", "-", "*", "&+", "&-", "&*", "//", "%", "&", "|", "^", "<<", ">>"}
    COMPARISONS = {">", ">=", "<", "<=", "==", "!="}
    # The operators between two Bool values that evaluate both.
    BOOL_BITWISE  = {"&", "|", "^"}
    BOOL_EQUALITY = {"==", "!="}
    # The compound assignments of a Bool that can skip the right side.
    BOOL_LOGICAL = {"||", "&&"}

    # One pair of parentheses holds one expression.
    def self.unwrap(origin : ProjectSourceOrigin, node : SyntaxNode) : SyntaxNode
      return node unless node.kind.expressions_paren? && node.children.size == 1
      origin.tree.resolve(node.children.first)
    end

    def self.operands(origin : ProjectSourceOrigin, node : SyntaxNode, operators : Tuple) : Tuple(SyntaxNode, SyntaxNode)?
      return unless node.kind.call? && node.call_form.try(&.operator?) == true && node.children.size == 2 && operators.includes?(node.name)
      {origin.tree.resolve(node.children.first), origin.tree.resolve(node.children.last)}
    end

    # Crystal reads `a == b == c` as `a == b && b == c`, for Bool values too.
    # Parentheses around `a == b` make it an operand.
    def self.chain?(origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      parts = operands(origin, node, COMPARISONS)
      !parts.nil? && !operands(origin, parts[0], COMPARISONS).nil?
    end

    # The operand of a prefix operator, and the constant that Int32 combines
    # with it: `-x` is `0 - x` and `~x` is `x ^ -1`.
    def self.prefix(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, Int32)?
      return unless node.kind.call? && node.call_form.try(&.operator?) == true && node.children.size == 1
      operand = origin.tree.resolve(node.children.first)
      case node.name
      when "-" then {operand, 0}
      when "~" then {operand, -1}
      end
    end

    # The target, the operator of a compound assignment, and the right side.
    def self.assignment(origin : ProjectSourceOrigin, node : SyntaxNode) : Tuple(SyntaxNode, String?, SyntaxNode)?
      return unless node.children.size == 2
      if node.kind.op_assign?
        operator = node.name
        return unless ARITHMETIC.includes?(operator) || BOOL_LOGICAL.includes?(operator)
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

    def self.loop?(node : SyntaxNode) : Bool
      node.kind.while? || node.kind.until?
    end

    # A loop that only a jump can leave.
    def self.endless?(origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      return false unless node.kind.while? && node.children.size == 2
      test = unwrap(origin, origin.tree.resolve(node.children.first))
      test.kind.bool_literal? && test.value == "true"
    end

    # The end of a path through the code around it.
    def self.jump?(node : SyntaxNode) : Bool
      node.kind.return? || node.kind.break? || node.kind.next?
    end

    # A last statement `return x` gives the value `x`.
    def self.last_value(origin : ProjectSourceOrigin, node : SyntaxNode) : SyntaxNode
      node.kind.return? && node.children.size == 1 ? origin.tree.resolve(node.children.first) : node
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

    # A call on the receiver of the calling method, or on an instance variable.
    record InnerCall, variable : SyntaxNode?, name : String, arguments : Array(SyntaxNode)

    def self.inner_call(origin : ProjectSourceOrigin, node : SyntaxNode) : InnerCall?
      return unless node.kind.call? && (form = node.call_form) && (name = node.name)
      parts = children(origin, node)
      return InnerCall.new(nil, name, parts) if form.implicit? || form.parenthesized_direct? || form.implicit_arguments?
      return unless form.receiver? || form.receiver_parenthesized? || form.receiver_command_arguments?
      receiver = parts.shift? || return
      return unless receiver.children.empty?
      if receiver.kind.instance_variable?
        InnerCall.new(receiver, name, parts)
      elsif receiver.kind.var? && receiver.name == "self"
        InnerCall.new(nil, name, parts)
      end
    end

    # The method that such a call runs, and the field that has its receiver.
    # The name and the number of arguments select the method. No class has a
    # superclass, so the object in a field has exactly the class of the field.
    def self.inner_call_target(
      inventory : ProjectNativeInstanceInventory, method : ProjectNativeInstanceMethod, call : InnerCall, result : ProjectNativeInstanceTypeKind,
    ) : Tuple(ProjectNativeInstanceMethod, ProjectNativeInstanceField?)?
      owner = method.owner
      if variable = call.variable
        holder = field(inventory, method, variable, ProjectNativeInstanceTypeKind::Reference)
        owner = holder.try(&.value_type.nominal_key) || return
      end
      target = inventory.resolve_method(owner, call.name, call.arguments.size)
      {target, holder} if target && target.result_type.kind == result && ProjectNativeInstanceMethodIR.scalar_signature?(target)
    end

    # A call that returns a Bool.
    def self.predicate(origin : ProjectSourceOrigin, inventory : ProjectNativeInstanceInventory, method : ProjectNativeInstanceMethod, node : SyntaxNode) : InnerCall?
      call = inner_call(origin, node)
      call if call && inner_call_target(inventory, method, call, ProjectNativeInstanceTypeKind::Bool)
    end

    def self.bool_literal(node : SyntaxNode) : Int32?
      (node.value == "true" ? 1 : 0) if node.kind.bool_literal?
    end

    # Whether an expression gives a Bool. `bools` names the locals that hold
    # one. An arm that ends with a jump gives no value, so any other arm can
    # decide. The scan does not recurse.
    def self.bool?(origin : ProjectSourceOrigin, inventory : ProjectNativeInstanceInventory, method : ProjectNativeInstanceMethod, node : SyntaxNode, bools : Set(String)) : Bool
      pending = [node]
      while node = pending.pop?
        if !(inner = unwrap(origin, node)).same?(node)
          pending << inner
        elsif parts = branch(origin, node)
          {parts[1], parts[2]}.each { |arm| statements(origin, arm).last?.try { |last| pending << last } }
        elsif parts = assignment(origin, node)
          pending << (parts[1] ? parts[0] : parts[2])
        elsif parts = operands(origin, node, BOOL_BITWISE)
          pending << parts[0] << parts[1]
        elsif name = variable(node)
          return true if bools.includes?(name)
        elsif node.kind.bool_literal? || node.kind.not? || node.kind.and? || node.kind.or? ||
              operands(origin, node, COMPARISONS) || bool_field(inventory, method, node) || predicate(origin, inventory, method, node)
          return true
        end
      end
      false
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

    def self.bool_parameters(method : ProjectNativeInstanceMethod) : Set(String)
      method.parameters.select(&.value_type.kind.bool?).map(&.name).to_set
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

    def self.bool_field(inventory : ProjectNativeInstanceInventory, method : ProjectNativeInstanceMethod, node : SyntaxNode) : ProjectNativeInstanceField?
      field(inventory, method, node, ProjectNativeInstanceTypeKind::Bool)
    end
  end

  # An Int32 method that uses only its parameters, its locals, the fields of its
  # receiver and other such methods of its receiver. Its locals, the parameters
  # that it assigns and the results of
  # its conditional values are numbered slots. So no block needs a merge of its
  # own: a value ID crosses blocks only from the code before a conditional value
  # to the code after it. A read of a local needs an assignment on every path to
  # it: Crystal gives any other local the type `Int32 | Nil`.
  #
  # `&&`, `||` and `!` are jumps between comparisons. The last comparison of a
  # condition is the operation of the branch or the loop. Each other one is a
  # test: one result goes on to the code that follows, the other jumps to a
  # later label.
  #
  # `break`, `next` and an early `return` jump to a later label too. An early
  # `return` first writes its value to a slot, which the end of the method
  # reads.
  private class ProjectNativeInt32BodyLowering
    # A place that code can jump to. It has a number after the first jump.
    private class Target
      property label : Int32?
    end

    private class Loop
      # The end of the body, and the code after the loop.
      getter again = Target.new
      getter over : Target
      # The locals that have a value at each `break`.
      property assigned : Set(String)?

      def initialize(@over : Target)
      end
    end

    # The locals that have a value if the condition holds, and if it does not.
    private alias Outcome = Tuple(Set(String), Set(String))

    def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      @origin : ProjectSourceOrigin,
      @core_bindings : ProjectNativeCoreBindingSet?,
      @macro_call_admission : ProjectNativeMacroCallAdmission?,
      @lower_target : Proc(ProjectNativeInstanceMethod, ProjectHirNodeHandle, ProjectNativeInstanceIRCallee),
    )
      @operations = [] of ProjectNativeInstanceIROperation
      @next_id = @method.parameters.size + 1
      @slots = {} of String => Int32
      # The parameters and locals that hold a Bool. Any other one holds an Int32.
      @bools = ProjectNativeInt32BodySource.bool_parameters(@method).as(Set(String))
      @next_slot = 0
      @next_label = 0
      # The locals that have a value here. Nil after a jump.
      @assigned = Set(String).new.as(Set(String)?)
      # Whether code runs here. Nothing runs after an endless loop either, but
      # Crystal counts the locals of that path at the end of an `if`.
      @runs = true
      # Nil within the condition of a loop.
      @loops = [] of Loop?
      @finish = Target.new
      @result_slot = nil.as(Int32?)
    end

    def lower(body : SyntaxNode) : Array(ProjectNativeInstanceIROperation)
      ProjectNativeInt32BodySource.assigned_parameters(@origin, @method, body).each do |name|
        write_local(name, ProjectNativeInt32BodySource.parameter_id(@method, name).not_nil!, @method.body)
      end
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      result = statements.pop? || raise unsupported(body)
      block(statements, 0)
      result_id = last_value(ProjectNativeInt32BodySource.last_value(@origin, result), 0, @method.result_type.kind.bool?)
      if slot = @result_slot
        @operations << ProjectNativeInstanceIROperation.local_write(slot, result_id, @method.body) if result_id
        @operations << ProjectNativeInstanceIROperation.jump_label(@finish.label.not_nil!, @method.body)
        result_id = issue { |id| ProjectNativeInstanceIROperation.local_read(id, slot, @method.body) }
      end
      result_id || raise refusal("MissingReturnValue", "an Int32 method needs a path that ends with a value", result)
      @operations << ProjectNativeInstanceIROperation.return_value(result_id, @method.body)
      @operations
    end

    private def block(statements : Array(SyntaxNode), depth : Int32) : Nil
      statements.each { |statement| lower_statement(statement, depth) }
    end

    # The value of the last statement of a method or of an arm. There is none
    # if a jump ends each path through it.
    private def last_value(node : SyntaxNode, depth : Int32, bool : Bool) : Int32?
      if ProjectNativeInt32BodySource.jump?(node) || ProjectNativeInt32BodySource.endless?(@origin, node)
        lower_statement(node, depth)
        raise unsupported(node) if @runs
      elsif parts = ProjectNativeInt32BodySource.branch(@origin, node)
        check_reachable(node)
        branch_value(node, parts, depth, bool)
      else
        check_reachable(node)
        bool ? truth(node, depth) : value(node, depth)
      end
    end

    private def lower_statement(node : SyntaxNode, depth : Int32) : Nil
      check_depth(node, depth)
      check_reachable(node)
      if ProjectNativeInt32BodySource.loop?(node)
        lower_loop(node, depth)
      elsif ProjectNativeInt32BodySource.jump?(node)
        jump(node, depth)
      elsif parts = ProjectNativeInt32BodySource.branch(@origin, node)
        lower_branch(node, parts, depth)
      elsif parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        assign(node, parts, depth)
      elsif bool?(node)
        truth(node, depth)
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
      @loops << nil
      if endless = ProjectNativeInt32BodySource.endless?(@origin, node)
        @operations << ProjectNativeInstanceIROperation.loop_marker(ProjectNativeInstanceIROperationKind::LoopForever, handle(condition_node))
        after = locals.dup
      else
        holds, fails = condition(condition_node, node.kind.until?, depth, met, other, true, ProjectNativeInstanceIROperationKind::LoopCondition)
        # The body can run zero times.
        @assigned, after = node.kind.until? ? {fails, holds} : {holds, fails}
        place(met, node)
      end
      @loops[-1] = current = Loop.new(other)
      block(ProjectNativeInt32BodySource.statements(@origin, body), depth + 1)
      @loops.pop
      place(current.again, node)
      # The body of an endless loop can also end with a jump.
      @assigned = endless ? current.assigned || (@assigned && after) : common(after, current.assigned)
      @runs = !endless || !current.assigned.nil?
      @operations << ProjectNativeInstanceIROperation.loop_marker(ProjectNativeInstanceIROperationKind::LoopEnd, handle(node))
      place(other, node)
    end

    private def jump(node : SyntaxNode, depth : Int32) : Nil
      if node.kind.return?
        unless node.children.size == 1
          raise refusal("MissingReturnValue", "a 'return' in an Int32 method needs one value", node)
        end
        operand = @origin.tree.resolve(node.children.first)
        stored = @method.result_type.kind.bool? ? truth(operand, depth + 1) : value(operand, depth + 1)
        slot = @result_slot ||= new_slot
        @operations << ProjectNativeInstanceIROperation.local_write(slot, stored, handle(node))
        target = @finish
      else
        raise refusal("UnsupportedJumpValue", "a 'break' or 'next' in an Int32 method takes no value", node) unless node.children.empty?
        # Crystal ends the inner loop for a `break` in its condition.
        current = @loops.last? || raise refusal("MisplacedJump", "a 'break' or 'next' in an Int32 method belongs in the body of a loop", node)
        current.assigned = common(@assigned, current.assigned) if node.kind.break?
        target = node.kind.break? ? current.over : current.again
      end
      @operations << ProjectNativeInstanceIROperation.jump(target.label ||= new_label, handle(node))
      @assigned = nil
      @runs = false
    end

    # The locals that have a value on both paths. A path that ended with a jump
    # has no say.
    private def common(one : Set(String)?, two : Set(String)?) : Set(String)?
      one && two ? one & two : one || two
    end

    private def locals : Set(String)
      @assigned.not_nil!
    end

    private def check_reachable(node : SyntaxNode) : Nil
      return if @runs
      raise refusal("UnreachableStatement", "this statement never runs: a 'return', 'break' or 'next' ends every path to it", node)
    end

    # With a slot, each arm ends with a value for it.
    private def lower_branch(node : SyntaxNode, parts : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?), depth : Int32, slot : Int32? = nil, bool : Bool = false) : Nil
      condition_node, yes, no = parts
      met, other = Target.new, Target.new
      @assigned, without = condition(condition_node, false, depth, met, other, true, ProjectNativeInstanceIROperationKind::FieldIf)
      place(met, node)
      arm(node, yes, depth + 1, slot, bool)
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldElse, handle(no || node))
      after, continues = @assigned, @runs
      @assigned, @runs = without, true
      place(other, node)
      arm(node, no, depth + 1, slot, bool)
      @assigned = common(@assigned, after)
      @runs ||= continues
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldEnd, handle(node))
    end

    private def arm(node : SyntaxNode, body : SyntaxNode?, depth : Int32, slot : Int32?, bool : Bool) : Nil
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      return block(statements, depth) unless slot
      last = statements.pop? || raise refusal("MissingBranchValue", "each arm of a conditional value in an Int32 method needs a value", node)
      block(statements, depth)
      last_value(last, depth, bool).try { |stored| @operations << ProjectNativeInstanceIROperation.local_write(slot, stored, handle(node)) }
    end

    private def branch_value(node : SyntaxNode, parts : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?), depth : Int32, bool : Bool = false) : Int32?
      slot = new_slot
      lower_branch(node, parts, depth, slot, bool)
      issue { |id| ProjectNativeInstanceIROperation.local_read(id, slot, handle(node)) } if @runs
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
      return assign_unless_decided(node, target, operator, right, depth) if operator && ProjectNativeInt32BodySource::BOOL_LOGICAL.includes?(operator)
      name = ProjectNativeInt32BodySource.variable(target)
      field = bool_field(target) || int32_field(target) unless name
      if operator && ProjectNativeInt32BodySource::BOOL_BITWISE.includes?(operator) && bool?(target)
        bool = true
        old = truth(target, depth)
        raise bool_operand(node) unless bool?(right)
        stored = combine(node, operator, old, truth(right, depth))
      elsif operator
        old = value(target, depth)
        stored = combine(node, operator, old, value(right, depth))
      else
        raise refusal("UselessAssignment", "an assignment of a variable to itself has no effect", node) if ProjectNativeInt32BodySource.no_effect?(@origin, target, right)
        bool = bool?(right)
        if field && field.value_type.kind.bool? != bool
          raise refusal("MixedFieldType", "a field of an Int32 method gets a value of its own type, Int32 or Bool", node)
        end
        stored = bool ? truth(right, depth) : value(right, depth)
      end
      if name
        # The right side can assign the same local.
        if @slots.has_key?(name) && @bools.includes?(name) != (bool || false)
          raise refusal("MixedLocalType", "a local or a parameter of an Int32 method holds either Int32 values or Bool values", node)
        end
        @bools << name if bool
        write_local(name, stored, handle(node))
      elsif field
        @operations << ProjectNativeInstanceIROperation.field_write(stored, field, handle(node))
      end
      stored
    end

    # `a ||= b` is `a || (a = b)`, and `a &&= b` is `a && (a = b)`.
    private def assign_unless_decided(node : SyntaxNode, target : SyntaxNode, operator : String, right : SyntaxNode, depth : Int32) : Int32
      raise unsupported(node) unless bool?(target)
      raise refusal("UselessAssignment", "an assignment of a variable to itself has no effect", node) if ProjectNativeInt32BodySource.no_effect?(@origin, target, right)
      old = truth(target, depth)
      zero = issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, 0, handle(node)) }
      @operations << ProjectNativeInstanceIROperation.field_if(old, zero, binding(node, "!="), handle(node), operator == "||")
      before = locals.dup
      raise bool_operand(node) unless bool?(right)
      stored = truth(right, depth + 1)
      if name = ProjectNativeInt32BodySource.variable(target)
        write_local(name, stored, handle(node))
      else
        @operations << ProjectNativeInstanceIROperation.field_write(stored, bool_field(target).not_nil!, handle(node))
      end
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldElse, handle(node))
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldEnd, handle(node))
      @assigned = before
      truth(target, depth)
    end

    private def bool?(node : SyntaxNode) : Bool
      ProjectNativeInt32BodySource.bool?(@origin, @inventory, @method, node, @bools)
    end

    # The values of both operands if one of the operators joins two Bool values.
    private def bool_pair(node : SyntaxNode, operators : Tuple, depth : Int32) : Tuple(Int32, Int32)?
      left, right = ProjectNativeInt32BodySource.operands(@origin, node, operators) || return
      unless bool?(left)
        raise bool_operand(node) if bool?(right)
        return
      end
      left_id = truth(left, depth + 1)
      raise bool_operand(node) unless bool?(right)
      {left_id, truth(right, depth + 1)}
    end

    # A Bool that no comparison gives. Nil for any other expression.
    private def held_truth(node : SyntaxNode, depth : Int32) : Int32?
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        return branch_value(node, parts, depth, true) || raise missing_branch_value(node)
      end
      if (parts = ProjectNativeInt32BodySource.assignment(@origin, node)) && bool?(node)
        return assign(node, parts, depth + 1)
      end
      if (name = ProjectNativeInt32BodySource.variable(node)) && @bools.includes?(name)
        return read_local(node, name)
      end
      if field = bool_field(node)
        return read_field(node, field)
      end
      if call = ProjectNativeInt32BodySource.predicate(@origin, @inventory, @method, node)
        return inner_call(node, call, depth, ProjectNativeInstanceTypeKind::Bool)
      end
      if pair = bool_pair(node, ProjectNativeInt32BodySource::BOOL_BITWISE, depth)
        combine(node, node.name.not_nil!, pair[0], pair[1])
      end
    end

    private def bool_field(node : SyntaxNode) : ProjectNativeInstanceField?
      ProjectNativeInt32BodySource.bool_field(@inventory, @method, node)
    end

    private def read_field(node : SyntaxNode, field : ProjectNativeInstanceField) : Int32
      issue { |id| ProjectNativeInstanceIROperation.field_read(id, field, handle(node)) }
    end

    # A parameter that the body does not assign has no slot.
    private def read_local(node : SyntaxNode, name : String) : Int32
      slot = @slots[name]?
      if slot.nil? && (id = ProjectNativeInt32BodySource.parameter_id(@method, name))
        return id
      end
      unless slot && locals.includes?(name)
        raise refusal("UnassignedMethodLocal", "an Int32 method reads a local that some path does not assign", node)
      end
      issue { |id| ProjectNativeInstanceIROperation.local_read(id, slot, handle(node)) }
    end

    private def combine(node : SyntaxNode, operator : String, left : Int32, right : Int32) : Int32
      issue { |id| ProjectNativeInstanceIROperation.binary_int32(id, left, right, binding(node, operator), handle(node)) }
    end

    private def write_local(name : String, stored : Int32, source : ProjectHirNodeHandle) : Nil
      slot = @slots[name] ||= new_slot
      locals << name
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
      raise refusal("ComparisonChain", "an Int32 method does not support a chain of comparisons such as 'a < b < c'", node) if ProjectNativeInt32BodySource.chain?(@origin, node)
      if left_id = held_truth(node, depth)
        right_id = issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, 0, handle(node)) }
        test = binding(node, "!=")
      elsif pair = bool_pair(node, ProjectNativeInt32BodySource::BOOL_EQUALITY, depth)
        left_id, right_id = pair
        test = binding(node)
      else
        operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::COMPARISONS) ||
                   raise refusal("UnsupportedMethodCondition", "a condition in an Int32 method joins comparisons of two Int32 values, and other Bool values, with '&&', '||' and '!'", node)
        left_id = value(operands[0], depth + 1)
        right_id = value(operands[1], depth + 1)
        test = binding(node)
      end
      jump_if = onward == negated
      @operations << case last
      when Nil
        target = onward ? other : met
        label = target.label ||= new_label
        ProjectNativeInstanceIROperation.condition_test(left_id, right_id, test, handle(node), jump_if, label)
      when .loop_condition?
        ProjectNativeInstanceIROperation.loop_condition(left_id, right_id, test, handle(node), jump_if)
      else
        ProjectNativeInstanceIROperation.field_if(left_id, right_id, test, handle(node), jump_if)
      end
      {locals.dup, locals.dup}
    end

    private def place(target : Target, node : SyntaxNode) : Nil
      target.label.try { |label| @operations << ProjectNativeInstanceIROperation.jump_label(label, handle(node)) }
    end

    private def new_label : Int32
      @next_label += 1
      @next_label - 1
    end

    # A Bool is the Int32 1 or 0. It leaves the method or an arm or goes to a
    # local, a parameter or a field, and a condition compares it with 0. Only
    # the emitter knows that a field holds it in one byte.
    private def truth(node : SyntaxNode, depth : Int32) : Int32
      check_depth(node, depth)
      inner = ProjectNativeInt32BodySource.unwrap(@origin, node)
      return truth(inner, depth + 1) unless inner.same?(node)
      if literal = ProjectNativeInt32BodySource.bool_literal(node)
        return issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, literal, handle(node)) }
      end
      if held = held_truth(node, depth)
        return held
      end
      slot = new_slot
      met, other = Target.new, Target.new
      holds, fails = condition(node, false, depth, met, other, true, ProjectNativeInstanceIROperationKind::FieldIf)
      place(met, node)
      store_truth(node, slot, 1)
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldElse, handle(node))
      place(other, node)
      store_truth(node, slot, 0)
      @operations << ProjectNativeInstanceIROperation.field_marker(ProjectNativeInstanceIROperationKind::FieldEnd, handle(node))
      @assigned = holds & fails
      issue { |id| ProjectNativeInstanceIROperation.local_read(id, slot, handle(node)) }
    end

    private def store_truth(node : SyntaxNode, slot : Int32, literal : Int32) : Nil
      stored = issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, literal, handle(node)) }
      @operations << ProjectNativeInstanceIROperation.local_write(slot, stored, handle(node))
    end

    private def bool_operand(node : SyntaxNode) : ProjectNativeInstanceIRRefusal
      refusal("BoolOperand", "a Bool in an Int32 method stands only in a condition, in an assignment, as an argument or as a result, and with another Bool in '==', '!=', '&', '|' and '^'", node)
    end

    private def missing_branch_value(node : SyntaxNode) : ProjectNativeInstanceIRRefusal
      refusal("MissingBranchValue", "a conditional value in an Int32 method needs an arm that gives a value", node)
    end

    private def value(node : SyntaxNode, depth : Int32) : Int32
      check_depth(node, depth)
      if node.kind.expressions_paren? && node.children.size == 1
        return value(ProjectNativeInt32BodySource.unwrap(@origin, node), depth + 1)
      end
      if parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        raise bool_operand(node) if bool?(node)
        return assign(node, parts, depth + 1)
      end
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        return branch_value(node, parts, depth) || raise missing_branch_value(node)
      end
      if operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::ARITHMETIC)
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        return issue { |id| ProjectNativeInstanceIROperation.binary_int32(id, left, right, binding(node), handle(node)) }
      end
      if parts = ProjectNativeInt32BodySource.prefix(@origin, node)
        operand, constant = parts
        left = value(operand, depth + 1)
        right = issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, constant, handle(node)) }
        left, right = right, left if node.name == "-"
        return issue { |id| ProjectNativeInstanceIROperation.binary_int32(id, left, right, binding(node), handle(node)) }
      end
      if name = ProjectNativeInt32BodySource.variable(node)
        raise bool_operand(node) if @bools.includes?(name)
        return read_local(node, name)
      end
      if node.kind.instance_variable?
        raise bool_operand(node) if bool_field(node)
        return read_field(node, int32_field(node))
      end
      if access = ProjectNativeInt32BodySource.array_access(@origin, node)
        return array_access(node, access, depth)
      end
      if call = ProjectNativeInt32BodySource.inner_call(@origin, node)
        return inner_call(node, call, depth, ProjectNativeInstanceTypeKind::Int32)
      end
      literal = ProjectNativeInstanceReferenceTailSource.literal(node) || raise unsupported(node)
      issue { |id| ProjectNativeInstanceIROperation.constant_int32(id, literal, handle(node)) }
    end

    # An Int32 method never stores a reference. So the object in a field is the
    # same one before and after the arguments are evaluated.
    private def inner_call(node : SyntaxNode, call : ProjectNativeInt32BodySource::InnerCall, depth : Int32, result : ProjectNativeInstanceTypeKind) : Int32
      unless selected = ProjectNativeInt32BodySource.inner_call_target(@inventory, @method, call, result)
        where = call.variable ? "of the object in a reference field" : "of its own class"
        raise refusal("UnresolvedMethodCall", "an Int32 method calls only methods #{where} that take Int32 or Bool values and return an Int32", node)
      end
      target, holder = selected
      check_macros(node)
      ids = call.arguments.map_with_index do |argument, index|
        target.parameters[index].value_type.kind.bool? ? truth(argument, depth + 1) : value(argument, depth + 1)
      end
      sealed = ProjectNativeInstanceIRInnerCall.new(@lower_target.call(target, handle(node)), ids)
      return issue { |id| ProjectNativeInstanceIROperation.call_field(id, holder, sealed, handle(node)) } if holder
      issue { |id| ProjectNativeInstanceIROperation.call_self(id, sealed, handle(node)) }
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
      check_macros(node) if node.kind.call?
      selected = @core_bindings.try do |bindings|
        case spelling
        when "[]"  then bindings.int32_array_read_for(@inventory)
        when "[]=" then bindings.int32_array_write_for(@inventory)
        else
          # A call that returns a Bool names its method, not the test.
          if node.kind.call? && node.children.size == 1 && spelling == node.name
            bindings.int32_prefix_for(@inventory, spelling)
          else
            bindings.int32_operator_for(@inventory, spelling)
          end
        end
      end
      selected || raise refusal("UnresolvedOperatorBinding", "operator spelling and scalar annotations do not prove the selected pinned Int32 operation", node)
    end

    private def check_macros(node : SyntaxNode) : Nil
      message = @macro_call_admission.try(&.refusal_for_revision_call(@origin.revision, @origin.tree, node))
      raise refusal("MacroAdmissionRefused", message, node) if message
    end

    private def int32_field(node : SyntaxNode) : ProjectNativeInstanceField
      ProjectNativeInt32BodySource.field(@inventory, @method, node) ||
        raise refusal("InvalidMethodField", "an Int32 method uses only its locals and the Int32 and Bool fields of its receiver", node)
    end

    private def check_depth(node : SyntaxNode, depth : Int32) : Nil
      return if depth <= ProjectNativeInt32BodySource::MAX_DEPTH
      raise refusal("UnsupportedMethodStatement", "an Int32 method nests more than #{ProjectNativeInt32BodySource::MAX_DEPTH} levels deep", node)
    end

    private def handle(node : SyntaxNode) : ProjectHirNodeHandle
      @inventory.bridge.to_hir(@origin.ref(node.ref))
    end

    private def unsupported(node : SyntaxNode) : ProjectNativeInstanceIRRefusal
      refusal("UnsupportedMethodStatement", "an Int32 method supports only Int32 and Bool assignments, 'if', 'unless', '? :', 'while', 'until', 'return', 'break', 'next', decimal literals, '+', '-', '*', '&+', '&-', '&*', '//', '%', '&', '|', '^', '~', '<<' and '>>', an index into an Int32 array field, and calls of Int32 methods on 'self' or on the object in a field", node)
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
      # The names of the parameters and locals that hold 1 or 0 for a Bool.
      @bools = ProjectNativeInt32BodySource.bool_parameters(@method).as(Set(String))
      # Nil after a jump.
      @assigned = Set(String).new.as(Set(String)?)
      # False after a jump and after a loop that never ends.
      @runs = true
      @labels = 0
      @around = [] of Around?
      @finish = [nil] of Int32?
      @returned = nil.as(Int32?)
    end

    def validate!(body : SyntaxNode) : Nil
      ProjectNativeInt32BodySource.assigned_parameters(@origin, @method, body).each do |name|
        whole!(write_local(name, ProjectNativeInt32BodySource.parameter_id(@method, name).not_nil!))
      end
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      raise ArgumentError.new("Int32 body has no result") if statements.empty?
      statements[...-1].each { |statement| replay(statement, 0) }
      result = outcome(ProjectNativeInt32BodySource.last_value(@origin, statements.last), 0, @method.result_type.kind.bool?)
      # Early returns meet the last value in one slot.
      if slot = @returned
        whole!(take(:local_write, left: result, slot: slot)) if result
        whole!(take(:jump_label, label: @finish[0]))
        result = @next_id
        whole!(take(:local_read, result: result, slot: slot))
      end
      whole!(take(:return_value, left: result || raise ArgumentError.new("Int32 body has no result")))
      raise ArgumentError.new("Int32 body continues after its return") unless @cursor == @operations.size
    end

    # These operations belong to the method, not to a statement.
    private def whole!(op : ProjectNativeInstanceIROperation) : Nil
      @inventory.bridge.hir_snapshot.resolve(op.source)
      return if op.source.source_ref == @method.body.source_ref
      raise ArgumentError.new("Int32 body operation names a part of the body")
    end

    # Nil if no path reaches the end of the node.
    private def outcome(node : SyntaxNode, depth : Int32, bool : Bool) : Int32?
      raise ArgumentError.new("value in an Int32 body never runs") unless @runs
      return leave(node, depth) if ProjectNativeInt32BodySource.jump?(node)
      if ProjectNativeInt32BodySource.endless?(@origin, node)
        replay(node, depth)
        raise ArgumentError.new("loop in an Int32 body has no value") if @runs
        return
      end
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        return choice(node, parts, depth, bool)
      end
      bool ? truth(node, depth) : value(node, depth)
    end

    # The labels at the end of the body of a loop and after the loop, and the
    # locals that have a value on each path to the code after it.
    private record Around, again : Array(Int32?), after : Array(Int32?), assigned : Array(Set(String))

    private def leave(node : SyntaxNode, depth : Int32) : Nil
      check_depth(depth)
      children = ProjectNativeInt32BodySource.children(@origin, node)
      raise ArgumentError.new("invalid value of a jump in an Int32 body") unless children.size == (node.kind.return? ? 1 : 0)
      if operand = children.first?
        stored = @method.result_type.kind.bool? ? truth(operand, depth + 1) : value(operand, depth + 1)
        slot = @returned ||= new_slot
        source!(take(:local_write, left: stored, slot: slot), node)
        label = @finish
      else
        around = @around.last? || raise ArgumentError.new("jump in an Int32 body has no loop")
        around.assigned << locals if node.kind.break?
        label = node.kind.break? ? around.after : around.again
      end
      source!(take(:jump, label: label[0] ||= next_label), node)
      @assigned = nil
      @runs = false
    end

    # No variable has an empty name.
    private def new_slot : Int32
      @slots << ""
      @slots.size - 1
    end

    private def locals : Set(String)
      @assigned || raise ArgumentError.new("operation in an Int32 body never runs")
    end

    private def replay(node : SyntaxNode, depth : Int32) : Nil
      check_depth(depth)
      raise ArgumentError.new("statement in an Int32 body never runs") unless @runs
      if ProjectNativeInt32BodySource.jump?(node)
        leave(node, depth)
      elsif ProjectNativeInt32BodySource.loop?(node)
        children = ProjectNativeInt32BodySource.children(@origin, node)
        raise ArgumentError.new("invalid loop") unless children.size == 2
        source!(take(:loop_start), node)
        @around << nil
        before = nil.as(Set(String)?)
        if ProjectNativeInt32BodySource.endless?(@origin, node)
          before = locals.dup
          source!(take(:loop_forever), children[0])
          around = Around.new([nil] of Int32?, [nil] of Int32?, [] of Set(String))
        else
          exits = condition(:loop_condition, children[0], depth, node.kind.while?)
          label!(exits.met, node)
          around = Around.new([nil] of Int32?, [exits.other] of Int32?, [node.kind.while? ? exits.assigned_if_not : exits.assigned_if_met])
          @assigned = node.kind.while? ? exits.assigned_if_met : exits.assigned_if_not
        end
        @around[-1] = around
        arm(node, children[1], depth, nil, false)
        @around.pop
        label!(around.again[0], node)
        source!(take(:loop_end), node)
        label!(around.after[0], node)
        ended = @assigned.nil?
        @assigned = around.assigned.reduce? { |one, two| one & two }
        @runs = !@assigned.nil?
        # An `if` around a loop that never ends still sees the locals that had
        # a value before it.
        @assigned ||= before unless ended
      elsif parts = ProjectNativeInt32BodySource.branch(@origin, node)
        branch(node, parts, depth, nil, false)
      elsif parts = ProjectNativeInt32BodySource.assignment(@origin, node)
        assign(node, parts, depth)
      elsif bool?(node)
        truth(node, depth)
      else
        value(node, depth)
      end
    end

    private def branch(node : SyntaxNode, parts : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?), depth : Int32, slot : Int32?, bool : Bool) : Nil
      test, met, other = parts
      exits = condition(:field_if, test, depth)
      label!(exits.met, node)
      @assigned = exits.assigned_if_met
      arm(node, met, depth, slot, bool)
      yes, continues = @assigned, @runs
      @assigned, @runs = exits.assigned_if_not, true
      source!(take(:field_else), other || node)
      label!(exits.other, node)
      arm(node, other, depth, slot, bool)
      if yes && (no = @assigned)
        @assigned = Set(String).new(no.select { |name| yes.includes?(name) })
      else
        @assigned ||= yes
      end
      @runs ||= continues
      source!(take(:field_end), node)
    end

    private def arm(node : SyntaxNode, body : SyntaxNode?, depth : Int32, slot : Int32?, bool : Bool) : Nil
      statements = ProjectNativeInt32BodySource.statements(@origin, body)
      if slot
        raise ArgumentError.new("arm of a conditional value has no value") if statements.empty?
        statements[...-1].each { |statement| replay(statement, depth + 1) }
        if stored = outcome(statements.last, depth + 1, bool)
          source!(take(:local_write, left: stored, slot: slot), node)
        end
      else
        statements.each { |statement| replay(statement, depth + 1) }
      end
    end

    private def choice(node : SyntaxNode, parts : Tuple(SyntaxNode, SyntaxNode?, SyntaxNode?), depth : Int32, bool : Bool) : Int32?
      slot = new_slot
      branch(node, parts, depth, slot, bool)
      result!(take(:local_read, result: @next_id, slot: slot), node) if @runs
    end

    # A Bool outside a condition is 1 or 0.
    private def truth(node : SyntaxNode, depth : Int32) : Int32
      check_depth(depth)
      inner = ProjectNativeInt32BodySource.unwrap(@origin, node)
      return truth(inner, depth + 1) unless inner.same?(node)
      if literal = ProjectNativeInt32BodySource.bool_literal(node)
        return result!(take(:constant_int32, result: @next_id, literal: literal), node)
      end
      if ready = direct_truth(node, depth)
        return ready
      end
      slot = new_slot
      exits = condition(:field_if, node, depth)
      {exits.met, exits.other}.each_with_index do |label, index|
        source!(take(:field_else), node) if index == 1
        label!(label, node)
        stored = result!(take(:constant_int32, result: @next_id, literal: 1 - index), node)
        source!(take(:local_write, left: stored, slot: slot), node)
      end
      source!(take(:field_end), node)
      @assigned = exits.assigned_if_met & exits.assigned_if_not
      result!(take(:local_read, result: @next_id, slot: slot), node)
    end

    # A Bool that needs no comparison, or nil.
    private def direct_truth(node : SyntaxNode, depth : Int32) : Int32?
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        choice(node, parts, depth, true) || raise ArgumentError.new("conditional value in an Int32 body has no value")
      elsif (parts = ProjectNativeInt32BodySource.assignment(@origin, node)) && bool?(node)
        assign(node, parts, depth + 1)
      elsif read = read_bool(node)
        read
      elsif call = ProjectNativeInt32BodySource.predicate(@origin, @inventory, @method, node)
        called(node, call, depth, ProjectNativeInstanceTypeKind::Bool)
      elsif ids = both_truths(node, ProjectNativeInt32BodySource::BOOL_BITWISE, depth)
        combine(node, node.name.not_nil!, ids[0], ids[1])
      end
    end

    # The operands of an operator between two Bool values.
    private def both_truths(node : SyntaxNode, operators : Tuple, depth : Int32) : Tuple(Int32, Int32)?
      parts = ProjectNativeInt32BodySource.operands(@origin, node, operators)
      return if parts.nil? || parts.none? { |part| bool?(part) }
      first, second = parts
      raise ArgumentError.new("Bool operator in an Int32 body has an Int32 operand") unless bool?(first)
      one = truth(first, depth + 1)
      raise ArgumentError.new("Bool operator in an Int32 body has an Int32 operand") unless bool?(second)
      {one, truth(second, depth + 1)}
    end

    private def called(node : SyntaxNode, call : ProjectNativeInt32BodySource::InnerCall, depth : Int32, kind : ProjectNativeInstanceTypeKind) : Int32
      target, holder = ProjectNativeInt32BodySource.inner_call_target(@inventory, @method, call, kind) ||
                       raise ArgumentError.new("invalid call in an Int32 body")
      ids = target.parameters.zip(call.arguments).map do |parameter, argument|
        parameter.value_type.kind.bool? ? truth(argument, depth + 1) : value(argument, depth + 1)
      end
      op = take(holder ? ProjectNativeInstanceIROperationKind::CallField : ProjectNativeInstanceIROperationKind::CallSelf, result: @next_id, receiver: 0, field: holder, target: target)
      raise ArgumentError.new("call in an Int32 body has other arguments") unless op.inner_call.not_nil!.to_a == ids
      result!(op, node)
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
      name = ProjectNativeInt32BodySource.variable(target)
      if operator && ProjectNativeInt32BodySource::BOOL_LOGICAL.includes?(operator)
        return assign_if_open(node, target, operator == "||", right, depth)
      elsif operator && bool?(target)
        raise ArgumentError.new("invalid compound assignment of a Bool in an Int32 body") unless ProjectNativeInt32BodySource::BOOL_BITWISE.includes?(operator)
        field = ProjectNativeInt32BodySource.bool_field(@inventory, @method, target)
        old = truth(target, depth)
        raise ArgumentError.new("Bool in an Int32 body is combined with an Int32") unless bool?(right)
        stored = combine(node, operator, old, truth(right, depth))
      elsif operator
        old = value(target, depth)
        stored = combine(node, operator, old, value(right, depth))
      elsif name.nil?
        field = ProjectNativeInt32BodySource.bool_field(@inventory, @method, target)
        raise ArgumentError.new("field in an Int32 body gets a value of another type") unless bool?(right) == !field.nil?
        stored = field ? truth(right, depth) : value(right, depth)
      elsif bool?(right)
        stored = truth(right, depth)
        raise ArgumentError.new("Int32 local in an Int32 body gets a Bool") if @slots.includes?(name) && !@bools.includes?(name)
        @bools << name
      else
        stored = value(right, depth)
        raise ArgumentError.new("Bool local in an Int32 body gets an Int32") if @bools.includes?(name)
      end
      if name
        source!(write_local(name, stored), node)
      else
        source!(take(:field_write, receiver: 0, left: stored, field: field || field!(target)), node)
      end
      stored
    end

    # `||=` stores if the target is false, and `&&=` if it is true. The value is
    # then in the target.
    private def assign_if_open(node : SyntaxNode, target : SyntaxNode, negative : Bool, right : SyntaxNode, depth : Int32) : Int32
      raise ArgumentError.new("Int32 in an Int32 body decides an assignment") unless bool?(target)
      old = truth(target, depth)
      zero = result!(take(:constant_int32, result: @next_id, literal: 0), node)
      source!(take(:field_if, left: old, right: zero, operator: ProjectNativeCoreBindingOperation::Int32NotEqual, jump_if: negative), node)
      sure = locals.dup
      raise ArgumentError.new("Bool in an Int32 body gets an Int32") unless bool?(right)
      stored = truth(right, depth + 1)
      if name = ProjectNativeInt32BodySource.variable(target)
        source!(write_local(name, stored), node)
      else
        source!(take(:field_write, receiver: 0, left: stored, field: ProjectNativeInt32BodySource.bool_field(@inventory, @method, target)), node)
      end
      source!(take(:field_else), node)
      source!(take(:field_end), node)
      @assigned = sure
      truth(target, depth)
    end

    private def bool?(node : SyntaxNode) : Bool
      ProjectNativeInt32BodySource.bool?(@origin, @inventory, @method, node, @bools)
    end

    private def read_bool(node : SyntaxNode) : Int32?
      if field = ProjectNativeInt32BodySource.bool_field(@inventory, @method, node)
        return result!(take(:field_read, result: @next_id, receiver: 0, field: field), node)
      end
      name = ProjectNativeInt32BodySource.variable(node)
      return unless name && @bools.includes?(name)
      if !@slots.includes?(name) && (id = ProjectNativeInt32BodySource.parameter_id(@method, name))
        return id
      end
      raise ArgumentError.new("Int32 body reads an unassigned local") unless locals.includes?(name)
      result!(take(:local_read, result: @next_id, slot: @slots.index!(name)), node)
    end

    private def combine(node : SyntaxNode, spelling : String, left : Int32, right : Int32) : Int32
      result!(take(arithmetic(spelling), result: @next_id, left: left, right: right, operator: operator(spelling)), node)
    end

    private def write_local(name : String, stored : Int32) : ProjectNativeInstanceIROperation
      @slots << name unless @slots.includes?(name)
      locals << name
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
    # With `positive` false, the condition holds if its source does not.
    private def condition(kind : ProjectNativeInstanceIROperationKind, node : SyntaxNode, depth : Int32, positive : Bool = true) : Exits
      met = [nil] of Int32?
      other = [nil] of Int32?
      assigned = part(kind, node, positive, depth, met, other)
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
      raise ArgumentError.new("chain of comparisons in an Int32 body") if ProjectNativeInt32BodySource.chain?(@origin, node)
      if left = direct_truth(node, depth)
        right = result!(take(:constant_int32, result: @next_id, literal: 0), node)
        test = ProjectNativeCoreBindingOperation::Int32NotEqual
      elsif ids = both_truths(node, ProjectNativeInt32BodySource::BOOL_EQUALITY, depth)
        left, right = ids
        test = operator(node.name)
      else
        operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::COMPARISONS) ||
                   raise ArgumentError.new("invalid condition in an Int32 body")
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        test = operator(node.name)
      end
      if kind.condition_test?
        target = goes_on ? other : met
        number = target[0] ||= next_label
      end
      # The comparison jumps if the part does not have the result `goes_on`.
      jump_if = positive ? !goes_on : goes_on
      source!(take(kind, left: left, right: right, operator: test, label: number, jump_if: jump_if), node)
      {locals.dup, locals.dup}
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
        raise ArgumentError.new("Int32 value in an Int32 body is a Bool") if bool?(node)
        return assign(node, parts, depth + 1)
      end
      if parts = ProjectNativeInt32BodySource.branch(@origin, node)
        return choice(node, parts, depth, false) || raise ArgumentError.new("conditional value in an Int32 body has no value")
      end
      if operands = ProjectNativeInt32BodySource.operands(@origin, node, ProjectNativeInt32BodySource::ARITHMETIC)
        left = value(operands[0], depth + 1)
        right = value(operands[1], depth + 1)
        return combine(node, node.name.not_nil!, left, right)
      elsif parts = ProjectNativeInt32BodySource.prefix(@origin, node)
        operand, constant = parts
        operand_id = value(operand, depth + 1)
        constant_id = result!(take(:constant_int32, result: @next_id, literal: constant), node)
        if node.name == "-"
          op = take(:checked_subtract_int32, result: @next_id, left: constant_id, right: operand_id, operator: ProjectNativeCoreBindingOperation::Int32Negate)
        else
          op = take(:bitwise_xor_int32, result: @next_id, left: operand_id, right: constant_id, operator: ProjectNativeCoreBindingOperation::Int32Complement)
        end
      elsif name = ProjectNativeInt32BodySource.variable(node)
        raise ArgumentError.new("Int32 value in an Int32 body is a Bool") if @bools.includes?(name)
        if !@slots.includes?(name) && (id = ProjectNativeInt32BodySource.parameter_id(@method, name))
          return id
        end
        raise ArgumentError.new("Int32 body reads an unassigned local") unless locals.includes?(name)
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
      elsif call = ProjectNativeInt32BodySource.inner_call(@origin, node)
        return called(node, call, depth, ProjectNativeInstanceTypeKind::Int32)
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
      when "&"  then ProjectNativeInstanceIROperationKind::BitwiseAndInt32
      when "|"  then ProjectNativeInstanceIROperationKind::BitwiseOrInt32
      when "^"  then ProjectNativeInstanceIROperationKind::BitwiseXorInt32
      when "<<" then ProjectNativeInstanceIROperationKind::ShiftLeftInt32
      when ">>" then ProjectNativeInstanceIROperationKind::ShiftRightInt32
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
      target : ProjectNativeInstanceMethod? = nil,
    ) : ProjectNativeInstanceIROperation
      op = @operations[@cursor]? || raise ArgumentError.new("missing Int32 body operation")
      @cursor += 1
      bound = op.core_binding
      authorized = operator && bound ? bound.authorized_for?(@inventory, operator) : operator.nil? && bound.nil?
      same_field = field ? op.field.try(&.same?(field)) == true : op.field.nil?
      callee = op.inner_call.try(&.callee)
      # A recursive call gets its body after this seal, with the same checks.
      same_target = target ? callee && callee.method.same?(target) : callee.nil?
      if same_target && (body = callee.try(&.body?))
        same_target = body.inventory.same?(@inventory) && body.allocation_count == 0
      end
      unless op.kind == kind && op.result_id == result && op.receiver_id == receiver && op.left_id == left &&
             op.right_id == right && op.local_slot == slot && op.literal == literal && op.label == label && op.jump_if? == jump_if && same_field && authorized && same_target &&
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
