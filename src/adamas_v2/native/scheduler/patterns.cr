module AdamasV2
  private class SchedulerProgram
    private record Pattern, kind : Kind, key : Int32?, fields : Array(Pattern)
    private record PatternBinding, name : String, kind : Kind, offset : Int32

    @pattern_bindings = [] of Set(String)

    # Match and on bindings are read-only. Nested arms may shadow them
    # and restore the outer bindings on exit.
    private def reject_pattern_write(node : SyntaxNode) : Nil
      if (name = node.name) && @pattern_bindings.any? { |group| group.includes?(name) }
        reject(node, "scheduled binding '#{name}' is read-only")
      end
    end

    # Guards must be observationally pure. In particular, channel operations
    # can suspend or mutate state and cannot be discarded by a failed guard.
    private def validate_scheduler_guard(node : SyntaxNode) : Nil
      case node.kind
      when .var?, .number_literal?, .bool_literal?
        reject(node, "invalid scheduled guard") unless node.child_count == 0
      when .and?, .or?, .not?, .expressions_paren?
        children(node).each { |child| validate_scheduler_guard(child) }
      when .call?
        reject(node, "scheduled match guard must be pure") unless node.call_form == CallForm::Operator
        children(node).each { |child| validate_scheduler_guard(child) }
      else
        reject(node, "scheduled match guard must be pure")
      end
    end

    # A nil key represents a wildcard or binding. The matrix is specialized
    # by constructor, so nested enum and boolean fields participate in coverage.
    private def pattern_wildcard(kind : Kind) : Pattern
      Pattern.new(kind, nil, [] of Pattern)
    end

    private def pattern_constructors(kind : Kind) : Array(Pattern)?
      if kind == Kind::Bool
        return [0, 1].map { |key| Pattern.new(kind, key, [] of Pattern) }
      end
      unless kind.alternatives.empty?
        return kind.alternatives.map_with_index { |member, tag| Pattern.new(kind, tag, [pattern_wildcard(member)]) }
      end
      return nil if kind.variants.empty?
      kind.variants.values.map_with_index do |fields, tag|
        Pattern.new(kind, tag, fields.map { |field| pattern_wildcard(field) })
      end
    end

    private def specialize_patterns(rows : Array(Array(Pattern)), ctor : Pattern) : Array(Array(Pattern))
      rows.compact_map do |row|
        first = row.first
        if first.key.nil?
          ctor.fields.map { |field| pattern_wildcard(field.kind) } + row[1..]
        elsif first.key == ctor.key
          first.fields + row[1..]
        end
      end
    end

    private def useful_pattern?(rows : Array(Array(Pattern)), vector : Array(Pattern), node : SyntaxNode, budget : Array(Int32)) : Bool
      budget[0] += 1 + rows.size
      reject(node, "scheduled match coverage exceeds analysis budget") if budget[0] > 100_000
      return rows.empty? if vector.empty?
      return true if rows.empty?
      head, tail = vector.first, vector[1..]
      if head.key
        return useful_pattern?(specialize_patterns(rows, head), head.fields + tail, node, budget)
      end
      if rows.all? { |row| row.first.key.nil? }
        return useful_pattern?(rows.map { |row| row[1..] }, tail, node, budget)
      end
      if constructors = pattern_constructors(head.kind)
        return constructors.any? do |ctor|
          useful_pattern?(specialize_patterns(rows, ctor), ctor.fields + tail, node, budget)
        end
      end
      defaults = rows.select { |row| row.first.key.nil? }.map { |row| row[1..] }
      useful_pattern?(defaults, tail, node, budget)
    end

    private def parse_scheduler_pattern(node : SyntaxNode, kind : Kind, offset : Int32,
                                        bindings : Array(PatternBinding), names : Set(String)) : Pattern
      if kind.settled? || kind.outcome
        return outcome_pattern(node, kind, kind.outcome, bindings, names)
      end
      return pattern_wildcard(kind) if node.kind.wildcard_pattern?
      if node.kind.var? && node.child_count == 0
        name = node.name.not_nil!
        reject(node, "duplicate scheduled match binding '#{name}'") unless names.add?(name)
        bindings << PatternBinding.new(name, kind, offset)
        return pattern_wildcard(kind)
      end
      if !kind.variants.empty?
        path = node.kind.variant_application? ? children(node).first : node
        args = node.kind.variant_application? ? children(node)[1..] : [] of SyntaxNode
        reject(node, "expected a scheduled enum variant pattern") unless path.kind.path? && path.child_count == 2 && !path.path_is_absolute
        owner, variant = variant_path(path)
        reject(node, "scheduled match variant has the wrong enum type") unless owner == kind
        fields = kind.variants[variant]?
        reject(node, "scheduled match has an unknown enum variant") unless fields
        reject(node, "scheduled match variant has the wrong payload count") unless args.size == fields.size
        tag = kind.variants.keys.index(variant).not_nil!
        field_offset = offset + 1
        patterns = args.map_with_index do |arg, i|
          field = fields[i]
          parsed = parse_scheduler_pattern(arg, field, field_offset, bindings, names)
          field_offset += field.width
          parsed
        end
        return Pattern.new(kind, tag, patterns)
      end
      if kind == Kind::Bool && node.kind.bool_literal?
        return Pattern.new(kind, node.value == "true" ? 1 : 0, [] of Pattern)
      end
      if kind == Kind::Int && node.kind.number_literal?
        value = node.integer_literal.try(&.int32_value)
        reject(node, "scheduled match literal must fit Int32") unless value
        return Pattern.new(kind, value, [] of Pattern)
      end
      reject(node, "unsupported scheduled match pattern")
    end

    private def scheduler_pattern_test(pattern : Pattern, subject : Value, offset : Int32 = 0) : String
      key = pattern.key
      return "1" unless key
      tests = ["(#{subject.words[offset]} == #{key == Int32::MIN ? "INT32_MIN" : key})"]
      field_offset = offset + 1
      pattern.fields.each do |field|
        tests << scheduler_pattern_test(field, subject, field_offset)
        field_offset += field.kind.width
      end
      "(#{tests.join(" && ")})"
    end

    private def match_statement(node : SyntaxNode, tail : Bool) : Bool
      parts = children(node)
      reject(node, "scheduled match requires at least one arm") if node.value != "match" || parts.size < 2
      base = @frame.slots
      value = expression(parts.first, allow_outcome: true)
      pending_capacity = @frame.heap.try(&.pending)
      unless value.kind == Kind::Int || value.kind == Kind::Bool || !value.kind.variants.empty?
        reject(parts.first, "scheduled match requires an integer, boolean or enum value")
      end
      # The subject must survive guard evaluation and any suspension it causes.
      if value.kind.outcome
        # A joined outcome already occupies a fresh, private frame range.
        subject = value
      else
        slot = allocate(parts.first, value.kind)
        emit(assign_value(slot, value))
        subject = frame_value(slot, value.kind)
      end
      held = @frame.slots
      rows = [] of Array(Pattern)
      budget = [0]
      skips = [] of Int32
      pending = nil.as(Int32?)
      fallback = false
      join = OwnerJoin.new(@frame)
      parts[1..].each_with_index do |arm, index|
        if pc = pending
          jump(pc, @cases.size)
          pending = nil
        end
        @frame.slots = held
        locals = @frame.locals.dup
        @frame.depth += 1
        if arm.kind.else_arm?
          reject(arm, "scheduled match else must be last") unless index == parts.size - 2
          reject(arm, "scheduled match else is unreachable") unless useful_pattern?(rows, [pattern_wildcard(value.kind)], arm, budget)
          fallback = true
          join.arm(@frame.depth) { statements(children(arm).flat_map { |part| sequence(part) }, tail, arm) }
        else
          reject(arm, "expected scheduled when arm") unless arm.kind.when_arm? && arm.child_count == 2
          header, body = children(arm)
          reject(arm, "invalid scheduled when arm") unless header.kind.when_header? && body.kind.when_body?
          patterns = children(header)
          guard = header.value == "guard" ? patterns.pop? : nil
          reject(header, "scheduled when requires a pattern") if patterns.empty?
          parsed = [] of Pattern
          bindings = [] of PatternBinding
          patterns.each do |pattern|
            arm_bindings = [] of PatternBinding
            result = parse_scheduler_pattern(pattern, value.kind, 0, arm_bindings, Set(String).new)
            reject(pattern, "a scheduled ok arm must be separate") if value.kind.outcome && result.key == 0 && patterns.size > 1
            reject(pattern, "scheduled match alternatives cannot bind names") if patterns.size > 1 && !arm_bindings.empty?
            reject(pattern, "unreachable scheduled match pattern") unless useful_pattern?(rows, [result], pattern, budget)
            reject(pattern, "duplicate scheduled match alternative") if parsed.includes?(result)
            parsed << result
            bindings.concat(arm_bindings)
            rows << [result] unless guard
          end
          branch = reserve
          matched = @cases.size
          if value.kind.outcome && value.kind.variants["ok"].first == Kind::OwnedBytes && parsed.first.key == 0
            reject(header, "an owned result requires an unguarded ok(name) arm") if guard || bindings.size != 1
            owned_name = bindings.first.name
            reject(header, "a buffer requires a fresh local") if locals.has_key?(owned_name)
            # Bind the successful allocation against the split state.
            # Each preceding arm restored the incoming owner slots.
            owner_slot = available_owner(header)
            add_owner(owner_slot, owned_name, 0)
            @frame.heap.try { |heap| heap.owners[owner_slot] = pending_capacity.not_nil! }
          end
          bindings.each do |binding|
            if binding.kind == Kind::OwnedBytes
              @frame.locals[binding.name] = Local.new(held, binding.kind, @frame)
              next
            end
            dst = allocate(arm, binding.kind)
            field = Value.new(subject.words[binding.offset, binding.kind.width], binding.kind)
            emit(assign_value(dst, field))
            @frame.locals[binding.name] = Local.new(dst, binding.kind)
          end
          guard_branch = nil.as(Int32?)
          if condition_node = guard
            validate_scheduler_guard(condition_node)
            test = condition(condition_node)
            guard_branch = reserve
          end
          body_start = @cases.size
          @pattern_bindings << bindings.map(&.name).to_set
          join.arm(@frame.depth) { statements(children(body).flat_map { |part| sequence(part) }, tail, arm) }
          @pattern_bindings.pop
          skip = reserve
          skips << skip
          # A failed guard follows the same continuation as a failed pattern.
          pending = reserve
          jump(skip, -1)
          tests = parsed.map { |pattern| scheduler_pattern_test(pattern, subject) }.join(" || ")
          @cases[branch] = "t->pc = (#{tests}) ? #{matched} : #{pending};"
          if guard_branch && test
            @cases[guard_branch] = "t->pc = (#{test}) ? #{body_start} : #{pending};"
          end
        end
        @frame.depth -= 1
        @frame.locals = locals
      end
      if pc = pending
        jump(pc, @cases.size)
      end
      if value.kind.outcome
        success = Pattern.new(value.kind, 0, [pattern_wildcard(value.kind.variants["ok"].first)])
        reject(node, "a fallible match requires exhaustive ok coverage") if useful_pattern?(rows, [success], node, budget)
      end
      unless fallback
        reject(node, "non-exhaustive scheduled match") if useful_pattern?(rows, [pattern_wildcard(value.kind)], node, budget)
        @cases << "ad_fail(r, AD_INVALID, 0);"
      end
      skips.each { |pc| jump(pc, @cases.size) }
      @frame.slots = base
      join.merge
    end
  end
end
