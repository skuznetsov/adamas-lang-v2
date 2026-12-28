module AdamasV2
  private class SchedulerProgram
    # An inlined binding can refer to a different frame operand.
    private def prefix_slot(node : SyntaxNode) : Int32?
      return unless node.kind.var? && !@elision.try(&.bindings)
      binding = @frame.locals[node.name]?
      binding.slot if binding && binding.kind.int?
    end

    private def prefix_bound(test : SyntaxNode) : PrefixBound?
      return unless test.kind.call? && test.call_form == CallForm::Operator && test.name == "<" && test.child_count == 2
      lhs, rhs = children(test)
      return unless index = prefix_slot(lhs)
      return unless bound = prefix_slot(rhs)
      PrefixBound.new(index, bound) if index != bound
    end

    # Guard 0 <= i and bound <= read_count once per private entry. Only
    # the true edge of i < bound may reach the first byte load. A failed
    # guard resumes the ordinary test, so even an empty loop cannot fault
    # early. Suspension and refill both end the private span.
    private def loop_prefixes(entries : Set(Int32), direct : Set(Int32)) : Hash(Int32, PrefixFact)
      proofs = {} of Int32 => PrefixFact
      return proofs unless @has_read_buffer && !entries.empty?
      incoming = Array.new(@cases.size) { [] of Int32 }
      direct.each do |pc|
        edge = @local_edges[pc]
        {edge.target, edge.alternate}.each do |target|
          incoming[target] << pc if target && direct.includes?(target)
        end
      end
      entries.each do |head|
        branch = @local_edges[head]
        test = branch.prefix
        next unless test.is_a?(PrefixBound)
        next unless done = branch.alternate
        read_pc = head + 1
        next unless branch.target == read_pc && incoming[read_pc] == [head]
        read = @local_edges[read_pc].prefix
        next unless read.is_a?(PrefixRead) && read.index == test.index

        # A direct edge from another loop bypasses ad_enter. Reject all
        # side entries, including backedge targets inside this loop.
        advances = 0
        add_pc = 0
        safe = (head...done).all? do |pc|
          next true unless direct.includes?(pc)
          next false if pc != head && entries.includes?(pc)
          next false unless incoming[pc].all? { |pred| head <= pred && pred < done }
          edge = @local_edges[pc]
          next false unless (edge.writes & (1_u64 << test.bound)).zero?
          next true if (edge.writes & (1_u64 << test.index)).zero?
          # The copy must consume the immediately preceding i + 1.
          # A checked overflow exits before that copy can take effect.
          advance = edge.prefix
          next false unless advance.is_a?(PrefixAdvance) && advance.index == test.index
          add_pc = pc - 1
          next false unless incoming[pc] == [add_pc]
          add = @local_edges[add_pc]
          increment = add.prefix
          advances += 1
          add.checked && add.linear && increment.is_a?(PrefixIncrement) && increment.index == test.index
        end
        next unless safe
        proofs[head] = test
        proofs[read_pc] = read
        # With one index write and no internal backedge, every fast
        # path to the add still has i < bound <= Int32::MAX. A second
        # advance can reuse the load proof but not this strict bound.
        if advances == 1
          proofs[add_pc] = @local_edges[add_pc].prefix.not_nil!
        end
      end
      proofs
    end
  end
end
