module AdamasV2
  # The same tree indexes lenders (newest first) and starts within one
  # return arm (lowest offset first). Bounds only exclude impossible runs.
  class NativeInstanceRootLoanIndex
    record Bound, width : Int32, deadline : Int32 do
      def admits?(size, last) : Bool
        width >= size && deadline >= last
      end

      def either(other : Bound) : Bound
        # A reserved start retains its width for reopening only.
        return other if deadline < 0
        return self if other.deadline < 0
        Bound.new(Math.max(width, other.width), Math.max(deadline, other.deadline))
      end

      def both(other : Bound) : Bound
        Bound.new(Math.min(width, other.width), Math.min(deadline, other.deadline))
      end
    end

    EMPTY = Bound.new(0, -1)

    @base = 1
    @bounds : Array(Bound)

    def initialize(size : Int32, &block : Int32 -> Bound)
      while @base < size
        @base *= 2
      end
      @bounds = Array(Bound).new(@base * 2, EMPTY)
      size.times { |i| @bounds[@base + i] = yield i }
      (@base - 1).downto(1) { |i| refresh(i) }
    end

    def bound : Bound
      @bounds[1]
    end

    def [](index : Int32) : Bound
      @bounds[@base + index]
    end

    def []=(index : Int32, value : Bound)
      node = @base + index
      @bounds[node] = value
      while node > 1
        node //= 2
        refresh(node)
      end
    end

    # Yield nil when different descendants supplied the two maxima but
    # neither child qualifies. Charge this dead end just like a false hit.
    # Every expanded node lies on a path to a charged hit or dead end.
    def each_candidate(width : Int32, last : Int32, & : Int32? ->)
      return unless bound.admits?(width, last)
      node = 1
      loop do
        if node >= @base
          yield node - @base
        elsif @bounds[node * 2].admits?(width, last)
          node *= 2
          next
        elsif @bounds[node * 2 + 1].admits?(width, last)
          node = node * 2 + 1
          next
        else
          yield nil
        end
        # Ascend to the next admissible right sibling.
        while node > 1 && (node.odd? || !@bounds[node + 1].admits?(width, last))
          node //= 2
        end
        return if node == 1
        node += 1
      end
    end

    private def refresh(node)
      @bounds[node] = @bounds[2 * node].either(@bounds[2 * node + 1])
    end
  end
end
