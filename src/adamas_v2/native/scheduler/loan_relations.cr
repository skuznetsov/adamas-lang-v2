module AdamasV2
  private class SchedulerProgram
    # The bits are possible outcomes. For equality-only types the two
    # unequal outcomes stay together and imply no order or union tag.
    @[Flags]
    private enum LoanOrder
      Less
      Equal
      Greater

      def self.for_operator(op : String?) : self?
        case op
        when "<"  then Less
        when "<=" then Less | Equal
        when ">"  then Greater
        when ">=" then Greater | Equal
        when "==" then Equal
        when "!=" then Less | Greater
        end
      end

      def reverse : self
        result = self & Equal
        result |= Greater if includes?(Less)
        result |= Less if includes?(Greater)
        result
      end

      def through(other : self) : self
        return All if (includes?(Less) && other.includes?(Greater)) ||
                      (includes?(Greater) && other.includes?(Less))
        # In a monotone chain, a tie requires two ties.
        outcomes = self | other
        outcomes &= ~Equal unless includes?(Equal) && other.includes?(Equal)
        outcomes
      end

      def test(predicate : self) : Bool?
        overlap = self & predicate
        return false if overlap == LoanOrder::None
        true if overlap == self
      end
    end

    private class LoanValues
      protected getter orders, predicates

      def initialize(@facts = {} of String => LoanFact?, @orders = {} of Tuple(String, String) => LoanOrder,
                     @predicates = {} of String => LoanPredicate)
      end

      delegate :[], :[]?, :[]=, :each_key, :has_key?, to: @facts

      def fork : self
        LoanValues.new(@facts.dup, @orders.dup, @predicates.dup)
      end

      def order(a : String, b : String) : LoanOrder
        return LoanOrder::Equal if a == b
        @orders.fetch({a, b}, LoanOrder::All)
      end

      # Propagate only tightened pairs. Each directed pair can lose at
      # most two bits. Bound the pre-lowering walk even on invalid input.
      def relate(a : String, b : String, allowed : LoanOrder) : Nil
        @facts[a] = nil unless @facts.has_key?(a)
        @facts[b] = nil unless @facts.has_key?(b)
        return if @facts.size > 64 || allowed.includes?(order(a, b))
        pending = [{a, b, allowed}]
        until pending.empty?
          x, y, constraint = pending.pop
          old = order(x, y)
          narrowed = old & constraint
          next if narrowed == old || narrowed == LoanOrder::None
          @orders[{x, y}] = narrowed
          @orders[{y, x}] = narrowed.reverse
          @facts.each_key do |z|
            next if z == x || z == y
            if tail = @orders[{y, z}]?
              via_y = narrowed.through(tail)
              pending << {x, z, via_y} unless via_y == LoanOrder::All
            end
            if head = @orders[{z, x}]?
              via_x = head.through(narrowed)
              pending << {z, y, via_x} unless via_x == LoanOrder::All
            end
          end
        end
      end

      def predicate(name : String) : LoanPredicate?
        @predicates[name]?
      end

      def forget(name : String) : Nil
        @facts[name] = nil
        @orders.reject! { |pair, _| pair.includes?(name) }
        # A write breaks the link, not the Boolean sampled before it.
        @predicates.reject! { |key, test| key == name || test.inputs.includes?(name) }
      end

      def assign(name : String, value : LoanFact?, source : String?, test : LoanPredicate?) : Nil
        return if name == source
        forget(name)
        @facts[name] = value
        relate(name, source, LoanOrder::Equal) if source
        if test && !test.inputs.includes?(name)
          # A short-circuited operand may have appeared only in a fork.
          test.inputs.each { |input| @facts[input] = nil unless @facts.has_key?(input) }
          @predicates[name] = test
        end
      end

      def merge_relations(other : LoanValues) : Nil
        @predicates.reject! { |key, test| other.predicate(key) != test }
        @orders.reject! do |pair, mask|
          merged = mask | other.order(*pair)
          next true if merged == LoanOrder::All
          @orders[pair] = merged unless merged == mask
          false
        end
      end

      def project(other : LoanValues) : Nil
        each_key { |name| @facts[name] = other[name]? }
        @predicates = other.predicates.select do |key, test|
          @facts.has_key?(key) && test.inputs.all? { |input| @facts.has_key?(input) }
        end
        @orders = other.orders.select { |pair, _| pair.all? { |name| @facts.has_key?(name) } }
      end
    end
  end
end
