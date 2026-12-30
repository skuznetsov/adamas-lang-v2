module AdamasV2
  # Only isolated experimental roots with a parsed match may introduce enum
  # values. Their private representation never conveys nominal identity.
  class ScalarMatchContext
    getter inventory : ProjectFunctionInventory
    getter candidate : ProjectFunctionCandidate?
    getter domains : DeclaredFailureDomains

    def self.for(inventory : ProjectFunctionInventory, candidate : ProjectFunctionCandidate? = nil) : self?
      inventory.match_domains.try { |domains| new(inventory, candidate, domains) }
    end

    private def initialize(@inventory : ProjectFunctionInventory, @candidate : ProjectFunctionCandidate?, @domains : DeclaredFailureDomains)
    end

    def enum_name(ref : ProjectSourceRef?) : String
      domain = ref.try { |source| @domains.resolve(source.node_ref) }
      raise ArgumentError.new("missing declared enum type") unless domain && domain.type_names.size == 1
      domain.type_names.first
    end

    def literal(node : SyntaxNode) : Tuple(String, Int32)?
      tree = @domains.tree
      node = tree.resolve(node.children.first) if node.kind.variant_application?
      return unless node.kind.path? && !node.path_is_absolute && node.children.size == 2
      name = tree.resolve(node.children.first).name
      return unless name && @domains.declaration_for(name)
      path = "#{name}::#{tree.resolve(node.children.last).name}"
      tag = @domains.variants_for(name).not_nil![path]?
      {path, tag} if tag
    end

    def validate_literal!(node : ScalarNode, children : Array(ScalarNode), &type_for : ScalarNode -> ScalarValueType) : Nil
      path = node.name.not_nil!
      fields = @domains.fields_for(path)
      if fields.empty?
        unless children.empty? && node.span.end_byte == node.span.start_byte + path.bytesize
          raise ArgumentError.new("unit variant must retain its exact path")
        end
        return
      end
      source = @inventory.constructor_at(node.span.start_byte)
      unless source && source.span.end_byte == node.span.end_byte && literal(source) == {path, node.value} &&
             source.child_count == fields.size + 1 && children.size == fields.size
        raise ArgumentError.new("enum constructor differs from its source")
      end
      args = source.children
      children.each_with_index do |child, i|
        span = @domains.tree.resolve(args[i + 1]).span
        unless span.start_byte == child.span.start_byte && span.end_byte == child.span.end_byte && (yield child) == fields[i].type
          raise ArgumentError.new("enum field differs from its typed source argument")
        end
      end
    end

    def result_domain(ref : FunctionRef) : DeclaredFailureDomain
      DeclaredFailureDomain.new(@domains, [result_name(@inventory.resolve(ref))])
    end

    def result_name(candidate : ProjectFunctionCandidate) : String
      enum_name(candidate.signature_fact.not_nil!.result_type_ref)
    end
  end

  # Recompute nominal types from source declarations in both lowering and
  # ScalarTree validation. Never infer an enum from the patterns in its arms.
  class ScalarMatchFlow
    getter context : ScalarMatchContext
    @locals = {} of Int32 => String
    @values = {} of NodeRef => String
    @private_slots = Set(Int32).new
    @scopes = {} of NodeRef => Array(ScalarMatchBinding)
    @guards = Set(NodeRef).new

    def initialize(@context : ScalarMatchContext)
      if caller = @context.candidate
        caller.signature_fact.not_nil!.parameters.each_with_index do |param, slot|
          @locals[slot] = @context.enum_name(param.type_ref) if param.scalar_type.try(&.enum_value?)
        end
      end
    end

    def subject_domain(subject : NodeRef) : DeclaredFailureDomain?
      if name = @values[subject]?
        DeclaredFailureDomain.new(@context.domains, [name])
      end
    end

    def bind_field(binding : ScalarMatchBinding) : Nil
      if name = binding.enum_name
        @locals[binding.slot] = name
      end
    end

    def record(node : ScalarNode, type : ScalarValueType) : Nil
      children = node.children
      if node.kind.call? && (target = node.function_ref)
        callee = @context.inventory.resolve(target)
        raise ArgumentError.new("missing enum call argument") if children.size < callee.parameter_count
        callee.signature_fact.not_nil!.parameters.each_with_index do |param, index|
          if param.scalar_type.try(&.enum_value?)
            check!(node, @values[children[index]]?, @context.enum_name(param.type_ref))
          end
        end
        if callee.result_type.try(&.enum_value?) && !node.kind.match_call?
          name = @context.result_name(callee)
          children.skip(callee.parameter_count).each { |arm| check!(node, @values[arm]?, name) }
          @values[node.ref] = name
          return
        end
      end
      if node.kind.success_return?
        if candidate = @context.candidate
          if candidate.result_type.try(&.enum_value?)
            check!(node, @values[children.first]?, @context.result_name(candidate))
          end
        end
      end
      return unless type.enum_value?

      name = case node.kind
             when .descriptor_read?
               if (candidate = @context.candidate) && candidate.result_type.try(&.enum_value?)
                 @context.result_name(candidate)
               end
             when .enum_literal?
               path = node.name.not_nil!
               owner = path.partition("::")[0]
               unless @context.domains.variants_for(owner).try(&.[path]?) == node.value
                 raise ScalarMatchError.new(node.span, "unknown native enum variant #{path}")
               end
               @context.domains.fields_for(path).each_with_index do |field, i|
                 if expected = field.enum_name
                   check!(node, @values[children[i]]?, expected)
                 end
               end
               owner
             when .local_read?
               @locals[node.local_slot.not_nil!]?
             when .assign?
               slot = node.local_slot.not_nil!
               rhs = @values[children.first]?
               check!(node, rhs, @locals[slot]) if @locals.has_key?(slot)
               @locals[slot] = rhs if rhs
               rhs
             when .sequence?, .group?, .discard_assign?
               @values[children.last]?
             when .match?, .match_call?, .if?, .unless?
               arms = node.match_plan.try(&.arm_refs(children)) || children.last(2)
               # A terminating arm has no value and contributes no identity.
               names = arms.compact_map { |ref| @values[ref]? }.uniq
               raise ScalarMatchError.new(node.span, "native branches must return the same enum type") unless names.size == 1
               names.first
             end
      raise ScalarMatchError.new(node.span, "native enum value has no declared type") unless name
      @values[node.ref] = name
    end

    def validate_result!(root : ScalarNode) : Nil
      if name = @values[root.ref]?
        candidate = @context.candidate
        unless candidate && candidate.result_type.try(&.enum_value?)
          raise ScalarMatchError.new(root.span, "native enum values require an explicit enum result type")
        end
        check!(root, name, @context.result_name(candidate))
      end
    end

    private def check!(node : ScalarNode, actual : String?, expected : String) : Nil
      unless actual == expected
        raise ScalarMatchError.new(node.span, "native enum type must be #{expected}")
      end
    end

    def validate_bindings!(nodes : Array(ScalarNode), names : Array(String), types : Array(ScalarValueType), revision : SourceRevision) : Nil
      unless @context.class == ScalarMatchContext && @context.domains.tree.revision.same?(revision)
        raise ArgumentError.new("match context belongs to another source")
      end
      nodes.each do |node|
        next unless plan = node.match_plan
        raise ArgumentError.new("unsupported match plan") unless plan.class == ScalarMatchPlan
        plan.bindings.each do |group|
          group.each do |binding|
            slot = binding.slot
            unless slot >= 0 && names[slot]? == ScalarMatchPlan.local_name(slot) &&
                   types[slot]? == binding.type && @private_slots.add?(slot)
              raise ArgumentError.new("native match binding requires one private, typed slot")
            end
            bind_field(binding)
          end
        end
      end
      names.each_with_index do |name, slot|
        if name.starts_with?("$match:") && !@private_slots.includes?(slot)
          raise ArgumentError.new("orphaned native match binding")
        end
      end
    end

    def validate_guard_node!(node : ScalarNode) : Nil
      if (target = node.function_ref) && @context.inventory.resolve(target).parameter_types.any? { |type| type.frame_output? || type.borrowed_int32? }
        raise ScalarMatchError.new(node.span, "native match guard cannot pass an output handle")
      end
      case node.kind
      when .assign?, .discard_assign?, .local_op_assign_checked?, .descriptor?, .take_u16_be?, .try_read_u16_be?,
           .frame_stage_output?, .borrowed_int32_store?, .try_call?, .failure_return?, .success_return?, .defer_call?, .own_cursor?, .cursor_break?, .match_call?, .handled_call?
        raise ScalarMatchError.new(node.span, "native match guard cannot assign, write output or transfer failure")
      end
    end

    # Guard and body share the same binders. Walking each subtree separately
    # restores outer slots before a sibling guard can read them.
    def validate_scopes!(nodes : Array(ScalarNode), root : NodeRef) : Nil
      return if @private_slots.empty? && @guards.empty? && !nodes.any?(&.kind.take_u16_be?)
      active = {} of String => Array(Int32)
      pending = [{root, false}]
      depth = 0
      guard_depth = 0
      until pending.empty?
        ref, leaving = pending.pop
        node = nodes[ref.index.to_i32]
        bindings = @scopes[ref]?
        guard = @guards.includes?(ref)
        if leaving
          bindings.try &.each { |binding| active[binding.name].pop }
          depth -= 1 if node.match_plan
          guard_depth -= 1 if guard
          next
        end
        bindings.try &.each { |binding| (active[binding.name] ||= [] of Int32) << binding.slot }
        depth += 1 if node.match_plan
        guard_depth += 1 if guard
        validate_guard_node!(node) if guard_depth > 0
        if depth > 0 && node.kind.take_u16_be?
          raise ArgumentError.new("take_u16_be is outside the native match scope")
        end
        if (slot = node.local_slot) && (name = node.name)
          expected = active[name]?.try(&.last?)
          if expected || @private_slots.includes?(slot)
            unless node.kind.local_read? && slot == expected
              raise ArgumentError.new("native match binding differs from its innermost arm")
            end
          end
        end
        pending << {ref, true} if bindings || node.match_plan || guard
        node.children.reverse_each { |child| pending << {child, false} }
      end
    end

    def validate_plan!(node : ScalarNode, plan : ScalarMatchPlan, children : Array(ScalarNode), types : Array(ScalarValueType)) : Nil
      tree = @context.domains.tree
      unless plan.class == ScalarMatchPlan && tree.same?(plan.tree) && plan.node.span.same?(node.span) &&
             plan.fallible? == node.kind.match_call? && children.size >= plan.tail_count
        raise ArgumentError.new("native match lost its source or arms")
      end
      subject = tree.resolve(plan.node.children.first)
      if node.kind.match_call?
        target = node.function_ref || raise ArgumentError.new("native match requires a function")
        callee = @context.inventory.resolve(target)
        unless subject.ref == node.function_syntax_ref && children.size == callee.parameter_count + plan.tail_count &&
               callee.fallible? && callee.result_type == plan.type && callee.failure_domain.same?(plan.domain)
          raise ArgumentError.new("native match differs from the source call")
        end
        domain = callee.failure_domain
        success = @context.result_domain(target) if plan.type.enum_value?
      else
        unless children.size == 1 + plan.tail_count && same_span?(children.first.span, subject.span) &&
               types[children.first.ref.index.to_i32] == plan.type
          raise ArgumentError.new("native match differs from the source subject")
        end
        domain = subject_domain(children.first.ref)
      end
      expected = ScalarMatchPlan.capture(tree, plan.node, plan.type, domain, fallible: plan.fallible?,
        binding_slot: plan.binding_slot, success_domain: success)
      unless plan.keys == expected.keys && plan.arms == expected.arms && plan.success_indices == expected.success_indices &&
             plan.guards == expected.guards && plan.bindings == expected.bindings && plan.tests == expected.tests &&
             plan.binding_slot == expected.binding_slot && plan.binding_name == expected.binding_name &&
             plan.fallback_index == expected.fallback_index &&
             plan.domain.try(&.type_names) == expected.domain.try(&.type_names)
        raise ArgumentError.new("native match dispatch differs from its source")
      end
      bindings = expected.bindings
      guards = expected.guards
      cursor = children.size - expected.tail_count
      expected.arms.each_with_index do |ref, index|
        group = bindings[index]
        if guard = guards[index]
          test = children[cursor]
          cursor += 1
          unless same_span?(test.span, tree.resolve(guard).span) && types[test.ref.index.to_i32].bool?
            raise ArgumentError.new("native match guard differs from its Bool source")
          end
          @guards << test.ref
          @scopes[test.ref] = group unless group.empty?
        end
        arm = children[cursor]
        cursor += 1
        @scopes[arm.ref] = group unless group.empty?
        body = tree.resolve(ref)
        first = body.kind.when_body? || body.kind.else_arm? ? tree.resolve(body.children.first) : body
        last = body.kind.when_body? || body.kind.else_arm? ? tree.resolve(body.children.last) : body
        unless arm.span.start_byte == first.span.start_byte && arm.span.end_byte == last.span.end_byte
          raise ArgumentError.new("native match arm differs from its source")
        end
      end
    end

    private def same_span?(a : SourceSpan, b : SourceSpan) : Bool
      a.start_byte == b.start_byte && a.end_byte == b.end_byte
    end
  end
end
