require "./project_native_instance_program"
require "./project_native_instance_escape_analysis"
require "./project_native_instance_taint_analysis"
require "set"

module AdamasV2
  enum ProjectNativeInstanceRetentionUnknownReason
    BudgetExhausted
    UncoveredMethod
    UnresolvedCall
    RecursiveEdge
    ReferenceRetained
  end

  # One immutable, demand-scoped result for a sealed method in a sealed
  # program. Retention and escape remain independent fact families.
  class ProjectNativeInstanceRetentionSummary
    getter scope : ProjectHirNodeHandle
    getter retention_state : ProjectNativeInstanceEffectState
    getter no_escape : ProjectNativeInstanceEscape
    getter witness : ProjectNativeInstanceReferenceStore?
    getter coverage_complete : Bool
    getter retention_unknown_reason : ProjectNativeInstanceRetentionUnknownReason?
    getter no_escape_unknown_reason : ProjectNativeInstanceRetentionUnknownReason?
    @dependencies : Array(ProjectHirNodeHandle)
    @unresolved_cycle_edges : Array(ProjectHirNodeHandle)

    protected def initialize(
      @scope : ProjectHirNodeHandle,
      @retention_state : ProjectNativeInstanceEffectState,
      @no_escape : ProjectNativeInstanceEscape,
      @witness : ProjectNativeInstanceReferenceStore?,
      dependencies : Array(ProjectHirNodeHandle),
      unresolved_cycle_edges : Array(ProjectHirNodeHandle),
      @coverage_complete : Bool,
      @retention_unknown_reason : ProjectNativeInstanceRetentionUnknownReason?,
      @no_escape_unknown_reason : ProjectNativeInstanceRetentionUnknownReason?,
    )
      @dependencies = dependencies.dup
      @unresolved_cycle_edges = unresolved_cycle_edges.dup
    end

    def dependencies : Array(ProjectHirNodeHandle)
      @dependencies.dup
    end

    def unresolved_cycle_edges : Array(ProjectHirNodeHandle)
      @unresolved_cycle_edges.dup
    end
  end

  # Shadow-only query over the program's sealed reachable method set. This
  # corridor is a functional graph, so an iterative path and repeated-node
  # check identify its sole possible SCC without constructing cyclic IR objects
  # or running a fixed point.
  class ProjectNativeInstanceRetentionAnalysis
    @path : Array(Int32)
    @path_positions : Hash(Int32, Int32)
    @edge_targets : Hash(Int32, Int32)
    @cycle_start : Int32?
    @complete : Bool
    @cut_reason : ProjectNativeInstanceRetentionUnknownReason?

    private record MethodFact,
      retention_state : ProjectNativeInstanceEffectState,
      no_escape : ProjectNativeInstanceEscape,
      witness : ProjectNativeInstanceReferenceStore?,
      retention_unknown_reason : ProjectNativeInstanceRetentionUnknownReason?,
      no_escape_unknown_reason : ProjectNativeInstanceRetentionUnknownReason?

    def self.query(
      program : ProjectNativeInstanceProgram,
      entry : ProjectNativeInstanceMethodIR,
      *,
      max_methods : Int32,
    ) : ProjectNativeInstanceRetentionSummary
      raise ArgumentError.new("retention method budget must be nonnegative") if max_methods < 0
      raise ArgumentError.new("retention query requires a sealed instance program") unless program.class == ProjectNativeInstanceProgram
      raise ArgumentError.new("retention query requires a sealed instance method") unless entry.class == ProjectNativeInstanceMethodIR

      new(program, entry, max_methods).query
    end

    private def initialize(
      @program : ProjectNativeInstanceProgram,
      @entry : ProjectNativeInstanceMethodIR,
      @max_methods : Int32,
    )
      @path = [] of Int32
      @path_positions = {} of Int32 => Int32
      @edge_targets = {} of Int32 => Int32
      @cycle_start = nil
      @complete = false
      @cut_reason = nil
    end

    protected def query : ProjectNativeInstanceRetentionSummary
      entry_index = @program.method_index?(@entry.method) ||
                    raise ArgumentError.new("retention entry method is outside the exact instance program")
      unless @program.method_ir_at(entry_index).same?(@entry)
        raise ArgumentError.new("retention entry IR is not the exact sealed program method")
      end

      discover(entry_index)
      facts = evaluate_facts
      entry_fact = facts[entry_index]? || unknown_fact(@cut_reason || ProjectNativeInstanceRetentionUnknownReason::UncoveredMethod)
      cycle_indices = cycle_component
      dependencies = dependencies_for(entry_index, @path)
      cycle_edges = cycle_edges_for(cycle_indices)

      ProjectNativeInstanceRetentionSummary.new(
        @entry.method.declaration,
        entry_fact.retention_state,
        entry_fact.no_escape,
        entry_fact.witness,
        dependencies,
        cycle_edges,
        @complete,
        entry_fact.retention_unknown_reason,
        entry_fact.no_escape_unknown_reason,
      )
    end

    private def discover(entry_index : Int32) : Nil
      current = entry_index
      loop do
        if position = @path_positions[current]?
          @cycle_start = position
          @complete = true
          return
        end

        if @path.size >= @max_methods
          @cut_reason = ProjectNativeInstanceRetentionUnknownReason::BudgetExhausted
          return
        end

        @path_positions[current] = @path.size
        @path << current
        method_ir = @program.method_ir_at(current)
        tail = method_ir.reference_tail
        unless tail
          @cut_reason = ProjectNativeInstanceRetentionUnknownReason::UncoveredMethod
          return
        end

        call = tail.call
        unless call
          @complete = true
          return
        end

        unless target_index = @program.method_index?(call.target)
          @cut_reason = ProjectNativeInstanceRetentionUnknownReason::UnresolvedCall
          return
        end
        @edge_targets[current] = target_index
        current = target_index
      end
    end

    private def evaluate_facts : Hash(Int32, MethodFact)
      facts = {} of Int32 => MethodFact
      if start = @cycle_start
        @path[start, @path.size - start].each do |index|
          tail = @program.method_ir_at(index).reference_tail
          if tail && (store = tail.store)
            facts[index] = retained_fact(store)
          else
            facts[index] = unknown_recursive_fact
          end
        end
        (start - 1).downto(0) do |position|
          index = @path[position]
          facts[index] = fold_from_successor(index, facts)
        end
        return facts
      end

      last_position = @path.size - 1
      if last_position >= 0
        last_index = @path[last_position]
        tail = @program.method_ir_at(last_index).reference_tail
        if tail && !tail.call
          facts[last_index] = if store = tail.store
                                retained_fact(store)
                              else
                                absent_fact
                              end
        else
          facts[last_index] = partial_fact(last_index)
        end

        (last_position - 1).downto(0) do |position|
          index = @path[position]
          facts[index] = fold_from_successor(index, facts)
        end
      end
      facts
    end

    private def fold_from_successor(index : Int32, facts : Hash(Int32, MethodFact)) : MethodFact
      tail = @program.method_ir_at(index).reference_tail
      return partial_fact(index) unless tail
      if store = tail.store
        return retained_fact(store)
      end

      target_index = @edge_targets[index]?
      return partial_fact(index) unless target_index
      target_fact = facts[target_index]?
      return partial_fact(index) unless target_fact

      case target_fact.retention_state
      when .known_present?
        if witness = target_fact.witness
          retained_fact(witness)
        else
          unknown_fact(ProjectNativeInstanceRetentionUnknownReason::UncoveredMethod)
        end
      when .known_absent?
        if target_fact.no_escape.no_escape?
          absent_fact
        else
          unknown_fact(target_fact.no_escape_unknown_reason || ProjectNativeInstanceRetentionUnknownReason::RecursiveEdge)
        end
      else
        unknown_fact(target_fact.retention_unknown_reason || ProjectNativeInstanceRetentionUnknownReason::RecursiveEdge)
      end
    end

    private def partial_fact(index : Int32) : MethodFact
      tail = @program.method_ir_at(index).reference_tail
      if tail && (store = tail.store)
        retained_fact(store)
      else
        unknown_fact(@cut_reason || ProjectNativeInstanceRetentionUnknownReason::UncoveredMethod)
      end
    end

    private def retained_fact(store : ProjectNativeInstanceReferenceStore) : MethodFact
      MethodFact.new(
        ProjectNativeInstanceEffectState::KnownPresent,
        ProjectNativeInstanceEscape::Unknown,
        store,
        nil,
        ProjectNativeInstanceRetentionUnknownReason::ReferenceRetained,
      )
    end

    private def absent_fact : MethodFact
      MethodFact.new(
        ProjectNativeInstanceEffectState::KnownAbsent,
        ProjectNativeInstanceEscape::NoEscape,
        nil,
        nil,
        nil,
      )
    end

    private def unknown_recursive_fact : MethodFact
      unknown_fact(ProjectNativeInstanceRetentionUnknownReason::RecursiveEdge)
    end

    private def unknown_fact(reason : ProjectNativeInstanceRetentionUnknownReason) : MethodFact
      MethodFact.new(
        ProjectNativeInstanceEffectState::Unknown,
        ProjectNativeInstanceEscape::Unknown,
        nil,
        reason,
        reason,
      )
    end

    private def cycle_component : Array(Int32)
      if start = @cycle_start
        @path[start, @path.size - start]
      else
        [] of Int32
      end
    end

    private def dependencies_for(entry_index : Int32, path : Array(Int32)) : Array(ProjectHirNodeHandle)
      included = Set(Int32).new
      path.each { |index| included.add(index) }
      included.add(entry_index)
      ordered_indices = included.to_a.sort
      dependencies = [] of ProjectHirNodeHandle
      seen = Set(ProjectNominalNodeRef).new
      ordered_indices.each do |index|
        method_ir = @program.method_ir_at(index)
        append_dependency(dependencies, seen, method_ir.method.declaration)
        append_dependency(dependencies, seen, method_ir.method.body)
        tail = method_ir.reference_tail
        next unless tail
        if store = tail.store
          append_dependency(dependencies, seen, store.source)
          append_dependency(dependencies, seen, store.field.declaration)
        end
        if call = tail.call
          append_dependency(dependencies, seen, call.source)
          append_dependency(dependencies, seen, call.target.declaration)
        end
      end
      dependencies
    end

    private def append_dependency(
      dependencies : Array(ProjectHirNodeHandle),
      seen : Set(ProjectNominalNodeRef),
      handle : ProjectHirNodeHandle,
    ) : Nil
      dependencies << handle if seen.add?(handle.source_ref)
    end

    private def cycle_edges_for(cycle_indices : Array(Int32)) : Array(ProjectHirNodeHandle)
      return [] of ProjectHirNodeHandle if cycle_indices.empty?
      edges = [] of ProjectHirNodeHandle
      seen = Set(ProjectNominalNodeRef).new
      # Every discovered cycle member has its unique outgoing edge inside the
      # component; the repeated-node cut is what established this component.
      cycle_indices.sort.each do |index|
        method_ir = @program.method_ir_at(index)
        tail = method_ir.reference_tail
        call = tail.try(&.call)
        next unless call
        append_dependency(edges, seen, call.source)
      end
      edges
    end
  end
end
