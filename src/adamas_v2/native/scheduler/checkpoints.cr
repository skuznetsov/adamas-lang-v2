module AdamasV2
  private class SchedulerProgram
    private def checkpoint_range(mask : UInt64) : Tuple(Int32, Int32)
      first = mask.zero? ? 0 : mask.trailing_zeros_count.to_i
      {first, 64 - mask.leading_zeros_count.to_i - first}
    end

    # One comparison can distinguish two regions only if no private
    # transition crosses the cut in either direction. A visible successor
    # ends the span, even if its PC is on the other side of the cut.
    private def checkpoint_bounds(io : IO, entries : Set(Int32), words : Array(Int32)) : Nil
      last = Array.new(@cases.size, -1)
      writes = Array.new(@cases.size, 0_u64)
      flush = words.reduce(0_u64) { |mask, word| mask | (1_u64 << word) }
      @local_edges.each do |pc, edge|
        # Every fast entry may publish the entire shared set on exit.
        writes[pc] = edge.writes | (entries.includes?(pc) ? flush : 0_u64)
        {edge.target, edge.alternate}.each do |target|
          next unless target && @local_edges.has_key?(target)
          lo, hi = Math.min(pc, target), Math.max(pc, target)
          last[lo] = Math.max(last[lo], hi)
        end
      end

      suffix = writes.dup
      (@cases.size - 2).downto(0) { |pc| suffix[pc] |= suffix[pc + 1] }
      first, width = checkpoint_range(suffix[0])
      io << "#define AD_CHECKPOINT_FIRST #{first}\n"
      io << "#define AD_CHECKPOINT_WORDS #{width}\n"

      # Minimize the larger checkpoint. Keep one fixed copy unless
      # both sides shrink. The first legal minimum wins ties.
      best = nil
      prefix = 0_u64
      furthest = -1
      @cases.each_index do |pc|
        next unless @local_edges.has_key?(pc)
        if pc > furthest && !prefix.zero? && !suffix[pc].zero?
          low, high = checkpoint_range(prefix), checkpoint_range(suffix[pc])
          size = Math.max(low[1], high[1])
          if size < width
            best = {pc, low, high}
            width = size
          end
        end
        prefix |= writes[pc]
        furthest = Math.max(furthest, last[pc])
      end
      return unless best
      cut, low, high = best
      io << "#define AD_REGION_PC #{cut}\n"
      io << "#define AD_LOW_FIRST #{low[0]}\n#define AD_LOW_WORDS #{low[1]}\n"
      io << "#define AD_HIGH_FIRST #{high[0]}\n#define AD_HIGH_WORDS #{high[1]}\n"
    end
  end
end
