module AdamasV2
  # The inclusive upper corner represents the whole cell. An absent
  # coordinate is Int32::MAX. Keep the source guard for every finite bound.
  struct ProjectNativeInstanceLinkBounds
    def initialize(@guards = [] of ProjectNativeInstanceIRReferenceChoice)
    end

    def upper(parameter_id : Int32) : Int32
      @guards.find { |guard| guard.parameter_id == parameter_id }.try(&.threshold) || Int32::MAX
    end

    def cut(guard : ProjectNativeInstanceIRReferenceChoice) : self
      kept = @guards.reject { |old| old.parameter_id == guard.parameter_id }
      self.class.new(kept << guard)
    end

    def first : ProjectNativeInstanceIRReferenceChoice
      @guards.first
    end

    def each(& : ProjectNativeInstanceIRReferenceChoice ->) : Nil
      @guards.each { |guard| yield guard }
    end
  end

  class ProjectNativeInstanceLinkStates
    MAX_INDEPENDENT_STATES =   32
    MAX_TRANSFER_VISITS    = 4096
    MAX_TRANSFER_DEPTH     =   64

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
    @root : Branch | Int32 = 0
    @remaining = MAX_TRANSFER_VISITS
    @intervals = [ProjectNativeInstanceLinkBounds.new]
    getter? exhausted = false
    getter? multi_input : Bool
    getter? conditional = false

    def initialize(@multi_input = false, @shape_only = false)
    end

    # With only Int32 inputs all link fields start at self and every setter
    # arm is checked against fresh locals of one class. A representative
    # suffices for type and initialization checks, never for forwarding.
    def self.for_validation(method : ProjectNativeInstanceMethod) : self
      new(shape_only: independent_inputs?(method))
    end

    def self.for_analysis(method : ProjectNativeInstanceMethod) : self
      new(multi_input: independent_inputs?(method))
    end

    private def self.independent_inputs?(method : ProjectNativeInstanceMethod) : Bool
      parameters = method.parameters
      parameters.size > 1 && parameters.all?(&.value_type.kind.int32?)
    end

    def first : ProjectNativeInstanceLocalLinks
      @maps.first
    end

    def size : Int32
      @maps.size
    end

    # Both proofs and the forwarding cursor consume one trace per map,
    # in first-visit order. Never repeat the trace for a disconnected path.
    def each(& : ProjectNativeInstanceLocalLinks, Int32 ->) : Nil
      @maps.each_with_index { |links, index| yield links, index }
    end

    # Visit the high arm first. A low arm matches only at or below its
    # threshold and overrides the entire high subtree. Consequently the
    # last matching path wins, even for disconnected uses of the first map.
    def each_alternative(& : Int32, ProjectNativeInstanceLinkBounds ->) : Nil
      unless @multi_input
        @intervals.each_with_index { |bounds, i| yield i, bounds unless i.zero? }
        return
      end
      pending = [{@root, ProjectNativeInstanceLinkBounds.new}] of Tuple(Branch | Int32, ProjectNativeInstanceLinkBounds)
      first = true
      until pending.empty?
        node, bounds = pending.pop
        if node.is_a?(Branch)
          pending << {node.low, bounds.cut(node.guard)}
          pending << {node.high, bounds}
        else
          yield node, bounds unless first
          first = false
        end
      end
    end

    def store(
      receiver_id : Int32,
      field : ProjectNativeInstanceField,
      child_id : Int32,
      choice : ProjectNativeInstanceIRReferenceChoice? = nil,
    ) : Nil
      return if @exhausted
      key = {receiver_id, field}
      # Initialization adds the same fresh key to every distinct map.
      # Replacing an existing link can instead make two maps identical.
      can_merge = @multi_input && size > 1 && first.has_key?(key)
      if @shape_only || (!choice && !can_merge)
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
        @intervals.each_with_index { |bounds, i| @maps[i][key] = selected_child(choice, bounds) }
      end
    end

    # The single-input profile retains its K+1 interval and evidence contract.
    private def split_interval(guard : ProjectNativeInstanceIRReferenceChoice) : Nil
      cut = guard.threshold
      axis = guard.parameter_id
      index = @intervals.bsearch_index { |bounds| bounds.upper(axis) <= cut } || size
      return if @intervals[index]?.try(&.upper(axis)) == cut
      @intervals.insert(index, @intervals[index - 1].cut(guard))
      @maps.insert(index, @maps[index - 1].dup)
    end

    private def selected_child(node : ProjectNativeInstanceIRReferenceChoice, bounds : ProjectNativeInstanceLinkBounds) : Int32
      loop do
        if bounds.upper(node.parameter_id) > node.threshold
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
      @ranges = {} of Int32 => Tuple(Int64, Int64)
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
        cut = guard.threshold.to_i64
        # (lower, upper] with a sentinel below Int32::MIN. Never add one
        # to a source threshold, including Int32::MAX.
        lower, upper = @ranges[axis]? || {Int32::MIN.to_i64 - 1, Int32::MAX.to_i64}
        return apply(*high, depth + 1) if lower >= cut
        return apply(*low, depth + 1) if upper <= cut

        @ranges[axis] = {cut, upper}
        yes = apply(*high, depth + 1)
        return unless yes
        @ranges[axis] = {lower, cut}
        no = apply(*low, depth + 1)
        return unless no
        @ranges[axis] = {lower, upper}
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
