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
    MAX_INDEPENDENT_STATES = 32

    private record Cell,
      bounds : ProjectNativeInstanceLinkBounds,
      links : ProjectNativeInstanceLocalLinks

    @cells = [Cell.new(ProjectNativeInstanceLinkBounds.new, ProjectNativeInstanceLocalLinks.new)]
    @cuts = {} of Int32 => Array(Int32)
    getter? exhausted = false
    getter? conditional = false

    def initialize(@bounded = false, @shape_only = false)
    end

    # Multiple Int32 formals exclude external references. Every constructor
    # initializes its links to self and every setter arm is checked separately
    # against fresh locals of that same class. One representative therefore
    # suffices for type and initialization checks, even beyond the proof cap.
    def self.for_validation(method : ProjectNativeInstanceMethod) : self
      new(shape_only: independent_inputs?(method))
    end

    def self.for_analysis(method : ProjectNativeInstanceMethod) : self
      new(bounded: independent_inputs?(method))
    end

    private def self.independent_inputs?(method : ProjectNativeInstanceMethod) : Bool
      parameters = method.parameters
      parameters.size > 1 && parameters.all?(&.value_type.kind.int32?)
    end

    def first : ProjectNativeInstanceLocalLinks
      @cells.first.links
    end

    def size : Int32
      @cells.size
    end

    def independent? : Bool
      @cuts.size > 1
    end

    # The all-MAX cell is first. Every subsequent corner follows all
    # corners that dominate it, even when cuts on different axes interleave.
    def each(& : ProjectNativeInstanceLocalLinks, ProjectNativeInstanceLinkBounds? ->) : Nil
      @cells.each_with_index { |cell, index| yield cell.links, index.zero? ? nil : cell.bounds }
    end

    def store(
      receiver_id : Int32,
      field : ProjectNativeInstanceField,
      child_id : Int32,
      choice : ProjectNativeInstanceIRReferenceChoice? = nil,
    ) : Nil
      return if @exhausted
      key = {receiver_id, field}
      unless choice && !@shape_only
        @cells.each { |cell| cell.links[key] = child_id }
        return
      end

      @conditional = true
      choice.each_guard do |guard|
        split(guard)
        return if @exhausted
      end
      @cells.each { |cell| cell.links[key] = selected_child(choice, cell.bounds) }
    end

    private def split(guard : ProjectNativeInstanceIRReferenceChoice) : Nil
      cut = guard.threshold
      return if cut == Int32::MAX
      axis = guard.parameter_id
      cuts = @cuts[axis] ||= [Int32::MAX]
      index = cuts.bsearch_index { |upper| upper <= cut } || cuts.size
      return if cuts[index]? == cut

      # One new interval on this axis for every combination of the others.
      # Check before cloning any maps. Never multiply unbounded axis sizes.
      if (@bounded || independent?) && size // cuts.size > MAX_INDEPENDENT_STATES - size
        @exhausted = true
        return
      end
      upper = cuts[index - 1]
      cuts.insert(index, cut)
      unless independent?
        split_cell(index - 1, guard)
        return
      end
      # Insert each low half immediately after its high half. Walk backwards
      # so no newly inserted cell can be visited a second time.
      (@cells.size - 1).downto(0) do |i|
        split_cell(i, guard) if @cells[i].bounds.upper(axis) == upper
      end
    end

    private def split_cell(index, guard) : Nil
      cell = @cells[index]
      @cells.insert(index + 1, Cell.new(cell.bounds.cut(guard), cell.links.dup))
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
  end
end
