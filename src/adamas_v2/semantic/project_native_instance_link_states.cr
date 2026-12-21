module AdamasV2
  # All guards of a local method test the same immutable Int32 argument.
  # In descending order each interval ends at its inclusive upper bound,
  # which is also a representative for every comparison seen so far.
  class ProjectNativeInstanceLinkStates
    private record Interval,
      upper : Int32,
      boundary : ProjectNativeInstanceIRReferenceChoice?,
      links : ProjectNativeInstanceLocalLinks

    @intervals = [Interval.new(Int32::MAX, nil, ProjectNativeInstanceLocalLinks.new)]
    @parameter_id : Int32?

    def first : ProjectNativeInstanceLocalLinks
      @intervals.first.links
    end

    def size : Int32
      @intervals.size
    end

    def conditional? : Bool
      !@parameter_id.nil?
    end

    # The first map is the highest interval. Each later boundary's true
    # outcome selects the preceding maps, its false outcome the new one.
    def each(& : ProjectNativeInstanceLocalLinks, ProjectNativeInstanceIRReferenceChoice? ->) : Nil
      @intervals.each { |interval| yield interval.links, interval.boundary }
    end

    def store(
      receiver_id : Int32,
      field : ProjectNativeInstanceField,
      child_id : Int32,
      choice : ProjectNativeInstanceIRReferenceChoice? = nil,
    ) : Nil
      key = {receiver_id, field}
      unless choice
        @intervals.each { |interval| interval.links[key] = child_id }
        return
      end

      # Each new cut splits exactly one map. Repeated thresholds and MAX
      # need no split. Never fork the whole frontier at a source branch.
      choice.each_guard do |guard|
        @parameter_id ||= guard.parameter_id
        raise ArgumentError.new("local link guards must share one parameter") unless guard.parameter_id == @parameter_id
        index = @intervals.bsearch_index { |part| part.upper <= guard.threshold } || @intervals.size
        next if @intervals[index]?.try(&.upper) == guard.threshold
        @intervals.insert(index, Interval.new(guard.threshold, guard, @intervals[index - 1].links.dup))
      end
      @intervals.each do |interval|
        interval.links[key] = selected_child(choice, interval.upper)
      end
    end

    private def selected_child(node : ProjectNativeInstanceIRReferenceChoice, value : Int32) : Int32
      loop do
        if value > node.threshold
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
