module AdamasV2
  private class SchedulerProgram
    # Match a binary run detector on four existing Int32 locals. Inlined
    # bindings, aliases, additional stores and unmatched arms fall back.
    record RunSelect, high : Int32, low : Int32, state : Int32, tally : Int32,
      rise : Int32, fall : Int32, scratch : Int32

    private def run_literal(node : SyntaxNode) : Int32?
      node.integer_literal.try(&.int32_value) if node.kind.number_literal?
    end

    private def run_store(node : SyntaxNode, value : Int32, *, increment = false) : Int32?
      return unless increment ? (node.kind.op_assign? && node.name == "+") : node.kind.assign?
      lhs, rhs = children(node)
      prefix_slot(lhs) if run_literal(rhs) == value
    end

    private def run_equality(node : SyntaxNode) : Tuple(Int32, Int32)?
      return unless node.kind.call? && node.call_form == CallForm::Operator && node.name == "==" && node.child_count == 2
      lhs, rhs = children(node)
      return unless slot = prefix_slot(lhs)
      return unless value = run_literal(rhs)
      {slot, value}
    end

    private def run_arm(body : SyntaxNode, high : Bool)
      statements = sequence(body)
      return unless statements.size == 3
      return unless counter = run_store(statements[0], 1, increment: true)
      return unless reset = run_store(statements[1], 0)
      change = statements[2]
      return unless change.kind.if?
      test, yes, no = children(change)
      return unless test.kind.and? && (no.kind.nop? || sequence(no).empty?)
      left, right = children(test)
      return unless state = run_equality(left)
      return unless threshold = run_equality(right)
      return unless state[1] == (high ? 0 : 1) && threshold[0] == counter
      updates = sequence(yes)
      return unless updates.size == (high ? 2 : 1) && run_store(updates[0], high ? 1 : 0) == state[0]
      if high
        return unless tally = run_store(updates[1], 1, increment: true)
      end
      {counter, reset, state[0], threshold[1], tally}
    end

    private def run_select(yes : SyntaxNode, no : SyntaxNode, scratch : Int32) : RunSelect?
      return unless a = run_arm(yes, true)
      return unless b = run_arm(no, false)
      return unless a[0] == b[1] && a[1] == b[0] && a[2] == b[2]
      return unless tally = a[4]
      slots = [a[0], b[0], a[2], tally]
      return unless slots.uniq.size == 4 && slots.all? { |s| s < scratch }
      RunSelect.new(a[0], b[0], a[2], tally, a[3], b[3], scratch)
    end

    # Verify the lowered graph independently of the syntax match.
    # All folded turns must be inside the budgeted, forward-only copy.
    private def run_graph?(pc : Int32, s : RunSelect, direct : Set(Int32)) : Bool
      hi, lo, join = pc + 1, pc + 12, pc + 20
      return false unless (pc..join).all? { |i| direct.includes?(i) }
      return false unless @local_edges[pc].target == hi && @local_edges[pc].alternate == lo && @local_edges[pc].writes == 0
      scratch = s.scratch
      { {hi, s.high, s.low, hi + 10}, {lo, s.low, s.high, join} }.each do |arm, counter, reset, done|
        slots = [scratch, counter, reset, scratch, scratch, -1, s.state]
        slots.concat([scratch, s.tally]) if arm == hi
        slots << -1
        slots.each_with_index do |slot, i|
          edge = @local_edges[arm + i]
          return false unless edge.writes == (slot < 0 ? 0_u64 : 1_u64 << slot)
          return false unless edge.target == arm + i + 1
          alternate = i == 3 ? arm + 5 : (i == 5 ? done : nil)
          return false unless edge.alternate == alternate
          checked = i == 0 || (i == 7 && arm == hi)
          return false unless edge.checked == checked
          if checked
            src = i == 0 ? counter : s.tally
            return false unless edge.prefix == PrefixIncrement.new(src, scratch)
            return false unless @local_edges[arm + i + 1].prefix == PrefixAdvance.new(src)
          end
        end
      end
      skip = @local_edges[lo - 1]
      skip.target == join && !skip.checked && !skip.alternate && skip.writes == 0
    end

    private def emit_run_select(io : IO, pc : Int32, edge : LocalEdge, words : Array(Int32), direct : Set(Int32)) : Bool
      return false unless s = edge.run
      return false unless test = edge.entry_test
      return false unless run_graph?(pc, s, direct)
      hi, lo, join = pc + 1, pc + 12, pc + 20
      stop = words.empty? ? "ad_stop" : "ad_flush"
      a, b, state, total, tmp = {s.high, s.low, s.state, s.tally, s.scratch}.map { |slot| "t->v[#{slot}]" }
      # Only the selected run can overflow. A missed rise adds zero
      # even at INT32_MAX. The state store precedes a tally fault.
      # Charge the same logical turns with or without a trace buffer.
      body = <<-C
        {
          const int high = !!(#{test});
          const int start = high ? #{hi} : #{lo};
        #if AD_PROFILE
          lane->trace[n] = pc;
          lane->trace[n + 1] = start;
        #endif
          n += 2;
          if (__builtin_add_overflow(high ? #{a} : #{b}, 1, &#{tmp})) {
            pc = start + 1;
            [[clang::always_inline]] ad_fail(r, AD_OVERFLOW, 0);
            goto #{stop};
          }
          #{a} = high ? #{tmp} : 0;
          #{b} = high ? 0 : #{tmp};
          const int eligible = (#{state} == (high ^ 1));
          const int change = eligible & (#{tmp} == (high ? #{s.rise} : #{s.fall}));
          const int rise = change & high;
          #{state} = change ? high : #{state};
        #if AD_PROFILE
          int z = n;
          lane->trace[z++] = start + 1;
          lane->trace[z++] = start + 2;
          lane->trace[z++] = start + 3;
          if (eligible) lane->trace[z++] = start + 4;
          lane->trace[z++] = start + 5;
          if (change) {
            lane->trace[z++] = start + 6;
            lane->trace[z++] = start + 7;
          }
        #endif
          n += 4 + eligible + 2 * change;
          if (__builtin_add_overflow(#{total}, rise, &#{tmp})) {
            pc = #{hi + 8};
            [[clang::always_inline]] ad_fail(r, AD_OVERFLOW, 0);
            goto #{stop};
          }
          #{total} = #{tmp};
          #{tmp} = rise ? #{total} : change;
        #if AD_PROFILE
          if (rise) {
            lane->trace[n] = #{hi + 8};
            lane->trace[n + 1] = #{hi + 9};
          }
          if (high) lane->trace[n + 2 * rise] = #{hi + 10};
        #endif
          n += high + 2 * rise;
          pc = #{join};
          goto ad_loop#{join};
        }
        C
      words.each { |slot| body = body.gsub("t->v[#{slot}]", "ad_v#{slot}") }
      io << body << '\n'
      true
    end
  end
end
