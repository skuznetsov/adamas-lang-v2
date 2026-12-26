module AdamasV2
  class ProjectNativeInstanceLinkStates
    MAX_INDEPENDENT_STATES =   32
    MAX_TRANSFER_VISITS    = 4096
    MAX_TRANSFER_DEPTH     =   64

    # Signed values in (lower, upper]. The sentinel below MIN keeps MIN
    # reachable without ever computing the successor of a source threshold.
    record GuardRange, lower : Int64 = Int32::MIN.to_i64 - 1, upper : Int64 = Int32::MAX.to_i64 do
      def decide(cut : Int32) : Bool?
        return true if lower >= cut
        return false if upper <= cut
        nil
      end

      # Only an undecided guard splits the interval.
      def branch(cut : Int32, above : Bool) : self
        above ? copy_with(lower: cut.to_i64) : copy_with(upper: cut.to_i64)
      end
    end

    # A leaf indexes one complete map. Distinct paths may name the same
    # leaf. Count occurrences too, so sharing cannot hide an unbounded
    # number of predicates at a later projection.
    class Branch
      getter guard : ProjectNativeInstanceIRReferenceChoice
      getter high : Branch | Int32
      getter low : Branch | Int32
      getter paths : Int32

      def initialize(@guard, @high, @low, @paths)
      end
    end

    # Declare the element type just as in Transfer. With a Hash subclass
    # in scope Crystal 1.21 otherwise infers a narrower type than dup returns.
    @maps = [ProjectNativeInstanceLocalLinks.new] of ProjectNativeInstanceLocalLinks
    getter root : Branch | Int32 = 0
    @remaining = MAX_TRANSFER_VISITS
    # Single-input intervals in descending order. The first extends to
    # Int32::MAX. Each later interval starts at its guard's inclusive cut.
    @intervals = [nil] of ProjectNativeInstanceIRReferenceChoice?
    @exhausted = false
    getter? multi_input : Bool
    getter? conditional = false
    # One feasible state for the checks to use once there are too many. Its
    # links lead only to objects that the method constructs itself.
    @representative : ProjectNativeInstanceLocalLinks?
    @factory_results = Set(Int32).new

    def initialize(@multi_input = false, @formals : Int32? = nil)
      @representative = ProjectNativeInstanceLocalLinks.new if @multi_input && @formals
    end

    # A constructor sets every link of its object, and a setter replaces it by
    # an object of the same class. As long as links lead only to objects that
    # the method constructs itself, one state answers the type and
    # initialization checks for all of them. The method does not know the links
    # inside a reference parameter or a factory result. Once a link leads
    # there, the checks need every state. Forwarding always does.
    def self.for_validation(method : ProjectNativeInstanceMethod) : self
      new(multi_input: several_inputs?(method), formals: method.parameters.size)
    end

    def self.for_analysis(method : ProjectNativeInstanceMethod) : self
      new(multi_input: several_inputs?(method))
    end

    # Only the thresholds of one Int32 parameter have a common order. Reference
    # parameters cannot guard a choice.
    private def self.several_inputs?(method : ProjectNativeInstanceMethod) : Bool
      method.parameters.count(&.value_type.kind.int32?) > 1
    end

    # The states are incomplete and no single one can stand for all of them.
    def exhausted? : Bool
      @exhausted && @representative.nil?
    end

    # Call this before storing the result of a factory call.
    def add_factory_result(id : Int32) : Nil
      @factory_results << id
    end

    def first : ProjectNativeInstanceLocalLinks
      maps.first
    end

    def size : Int32
      maps.size
    end

    private def maps : Array(ProjectNativeInstanceLocalLinks)
      links = @representative
      @exhausted && links ? [links] : @maps
    end

    private def constructed?(id : Int32, formals : Int32) : Bool
      id > formals && !@factory_results.includes?(id)
    end

    private def store_representative(key, child_id : Int32, choice : ProjectNativeInstanceIRReferenceChoice?) : Nil
      return unless (links = @representative) && (formals = @formals)
      known = constructed?(child_id, formals)
      choice.try(&.each_guard do |guard|
        known &&= constructed?(guard.then_id, formals) && constructed?(guard.else_id, formals)
      end)
      if known
        links[key] = child_id
      else
        @representative = nil
      end
    end

    # Both proofs and the forwarding cursor consume one trace per map,
    # in first-visit order. Never repeat the trace for a disconnected path.
    def each(& : ProjectNativeInstanceLocalLinks, Int32 ->) : Nil
      maps.each_with_index { |links, index| yield links, index }
    end

    def each_interval_cut(& : Int32, ProjectNativeInstanceIRReferenceChoice ->) : Nil
      @intervals.each_with_index { |guard, index| yield index, guard if guard }
    end

    def store(
      receiver_id : Int32,
      field : ProjectNativeInstanceField,
      child_id : Int32,
      choice : ProjectNativeInstanceIRReferenceChoice? = nil,
    ) : Nil
      key = {receiver_id, field}
      store_representative(key, child_id, choice)
      return if @exhausted
      # Initialization adds the same fresh key to every distinct map.
      # Replacing an existing link can instead make two maps identical.
      can_merge = @multi_input && size > 1 && first.has_key?(key)
      if !choice && !can_merge
        @maps.each { |links| links[key] = child_id }
        return
      end

      @conditional = true
      if @multi_input
        transfer = Transfer.new(@maps, key, @remaining)
        if root = transfer.apply(@root, choice, child_id)
          @root = root
          @maps = transfer.maps
          @remaining = transfer.remaining
        else
          @exhausted = true
        end
      elsif choice
        choice.each_guard { |guard| split_interval(guard) }
        @intervals.each_with_index do |guard, i|
          @maps[i][key] = selected_child(choice, guard.try(&.threshold) || Int32::MAX)
        end
      end
    end

    # The single-input profile retains its K+1 interval and evidence contract.
    private def split_interval(guard : ProjectNativeInstanceIRReferenceChoice) : Nil
      cut = guard.threshold
      return if cut == Int32::MAX
      index = @intervals.bsearch_index { |old| old && old.threshold <= cut } || size
      return if @intervals[index]?.try(&.threshold) == cut
      @intervals.insert(index, guard)
      @maps.insert(index, @maps[index - 1].dup)
    end

    private def selected_child(node : ProjectNativeInstanceIRReferenceChoice, upper : Int32) : Int32
      loop do
        if upper > node.threshold
          nested = node.then_choice
          return node.then_id unless nested
        else
          nested = node.else_choice
          return node.else_id unless nested
        end
        node = nested
      end
    end

    # Rebuild a bounded selector for one strong store. The new setter
    # chooses its child, then the old selector supplies the other fields.
    # Publish neither maps nor predicates if the transfer is incomplete.
    private class Transfer
      getter maps = [] of ProjectNativeInstanceLocalLinks
      getter remaining : Int32
      @ranges = Hash(Int32, GuardRange).new(GuardRange.new)
      @branches = {} of Tuple(Int32, Int32, Branch | Int32, Branch | Int32) => Branch

      def initialize(@old : Array(ProjectNativeInstanceLocalLinks),
                     @key : Tuple(Int32, ProjectNativeInstanceField), @remaining)
      end

      def apply(old : Branch | Int32, choice : ProjectNativeInstanceIRReferenceChoice?, child : Int32,
                depth = 0) : Branch | Int32 | Nil
        return if @remaining == 0 || depth > MAX_TRANSFER_DEPTH
        @remaining -= 1
        if choice
          guard = choice
          high = {old, choice.then_choice, choice.then_id}
          low = {old, choice.else_choice, choice.else_id}
        elsif old.is_a?(Branch)
          guard = old.guard
          high = {old.high, nil, child}
          low = {old.low, nil, child}
        else
          return intern(@old[old], child)
        end

        axis = guard.parameter_id
        cut = guard.threshold
        prior = @ranges[axis]
        taken = prior.decide(cut)
        return apply(*high, depth + 1) if taken
        return apply(*low, depth + 1) if taken == false

        @ranges[axis] = prior.branch(cut, true)
        yes = apply(*high, depth + 1)
        return unless yes
        @ranges[axis] = prior.branch(cut, false)
        no = apply(*low, depth + 1)
        return unless no
        @ranges[axis] = prior
        return yes if yes == no
        paths = (yes.is_a?(Branch) ? yes.paths : 1) + (no.is_a?(Branch) ? no.paths : 1)
        return if paths > MAX_INDEPENDENT_STATES
        @branches[{axis, guard.threshold, yes, no}] ||= Branch.new(guard, yes, no, paths)
      end

      private def intern(old : ProjectNativeInstanceLocalLinks, child : Int32) : Int32?
        # Compare the resulting complete maps before allocating another one.
        # Every path has exactly the same initialized fields.
        @maps.each_with_index do |other, i|
          next unless other[@key] == child
          return i if old.all? { |key, value| key == @key || other[key] == value }
        end
        return if @maps.size == MAX_INDEPENDENT_STATES
        links = old.dup
        links[@key] = child
        @maps << links
        @maps.size - 1
      end
    end
  end
end
