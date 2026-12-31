require "./project_native_instance_ir"
require "./project_native_instance_reference_flow"
require "./project_native_instance_projection_effect"
require "set"

module AdamasV2
  enum ProjectNativeInstanceEscape
    NoEscape
    EscapesToCaller
    EscapesToForeignSlot
    EscapesToThread
    Unknown
  end

  enum ProjectNativeInstanceEscapeUnknown
    MissingAllocation
    BudgetExhausted
    UncoveredUse
  end

  record ProjectNativeInstanceEscapeFact,
    escape : ProjectNativeInstanceEscape,
    scope : ProjectHirNodeHandle,
    allocation : ProjectHirNodeHandle?,
    evidence : Array(ProjectHirNodeHandle),
    dependencies : Array(ProjectHirNodeHandle),
    unknown_reason : ProjectNativeInstanceEscapeUnknown? do
    # Facts share the covered method trace. Do not expose its mutable storage.
    def evidence : Array(ProjectHirNodeHandle)
      @evidence.dup
    end

    def dependencies : Array(ProjectHirNodeHandle)
      @dependencies.dup
    end
  end

  record ProjectNativeInstanceForeignEscapeFact,
    escape : ProjectNativeInstanceEscape,
    unknown_reason : ProjectNativeInstanceEscapeUnknown?,
    retained_at : ProjectHirNodeHandle?,
    released_at : ProjectHirNodeHandle?,
    path : Array(ProjectNativeInstanceStrongEdge) do
    def path : Array(ProjectNativeInstanceStrongEdge)
      @path.dup
    end
  end

  record ProjectNativeInstanceThreadEscapeFact,
    escape : ProjectNativeInstanceEscape,
    unknown_reason : ProjectNativeInstanceEscapeUnknown?,
    published_at : ProjectHirNodeHandle?,
    joined_at : ProjectHirNodeHandle?,
    path : Array(ProjectNativeInstanceStrongEdge),
    transfers : Array(ProjectNativeInstanceReferenceTransfer) = [] of ProjectNativeInstanceReferenceTransfer do
    def transfers : Array(ProjectNativeInstanceReferenceTransfer)
      @transfers.dup
    end

    def path : Array(ProjectNativeInstanceStrongEdge)
      @path.dup
    end
  end

  # Index a single handoff. Each caller supplies its own root and snapshot.
  # Only the graph walk and its coverage rules are shared.
  private class ProjectNativeInstanceStrongClosure
    @allocations : Hash(Int32, ProjectNativeInstanceReferenceAllocation)
    @seen : Set(Int32)
    @parents : Hash(Int32, ProjectNativeInstanceStrongEdge?)
    @reason : ProjectNativeInstanceEscapeUnknown?

    def initialize(program : ProjectNativeInstanceProgram, root : ProjectNativeInstanceReferenceAllocation?, max_operations : Int32,
                   missing_root : ProjectNativeInstanceEscapeUnknown = ProjectNativeInstanceEscapeUnknown::UncoveredUse, &)
      raise ArgumentError.new("escape operation budget must be nonnegative") if max_operations < 0
      @allocations = program.reference_allocations.to_h { |allocation| {allocation.logical_object_id, allocation} }
      @seen = Set(Int32).new
      @parents = {} of Int32 => ProjectNativeInstanceStrongEdge?
      @reason = nil
      unless root && @allocations[root.logical_object_id]?.try(&.same?(root))
        @reason = missing_root
        return
      end
      if max_operations.zero?
        @reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
        return
      end
      # The budget covers distinct reachable allocations after source replay.
      # Discover the root before traversing any edge. Its empty path
      # must survive both a self link and a return from another object.
      @parents[root.logical_object_id] = nil
      pending = [root] of ProjectNativeInstanceReferenceAllocation
      index = 0
      while index < pending.size
        holder = pending[index]
        index += 1
        if @seen.size == max_operations
          @reason ||= ProjectNativeInstanceEscapeUnknown::BudgetExhausted
          return
        end
        @seen.add(holder.logical_object_id)
        edges, unresolved = yield holder
        # Keep the first incomplete cause in breadth-first field order.
        @reason ||= ProjectNativeInstanceEscapeUnknown::UncoveredUse if unresolved
        edges.each do |edge|
          child_id = edge.retained.logical_object_id
          # Mark on enqueue, including siblings sharing a cyclic component.
          next if @parents.has_key?(child_id)
          @parents[child_id] = edge
          pending << edge.retained
        end
      end
    end

    # An empty path proves the root itself. A missing path proves absence
    # only if coverage is complete.
    def path_to(allocation : ProjectNativeInstanceReferenceAllocation) : Tuple(Array(ProjectNativeInstanceStrongEdge)?, ProjectNativeInstanceEscapeUnknown?)
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return {nil, ProjectNativeInstanceEscapeUnknown::UncoveredUse}
      end
      current = allocation.logical_object_id
      return {nil, @reason} unless @seen.includes?(current)
      path = [] of ProjectNativeInstanceStrongEdge
      while edge = @parents[current]?
        path << edge
        current = edge.holder.logical_object_id
      end
      {path.reverse!, nil}
    end
  end

  class ProjectNativeInstanceForeignEscapeAnalysis
    @closure : ProjectNativeInstanceStrongClosure
    @retained_at : ProjectHirNodeHandle?
    @released_at : ProjectHirNodeHandle?

    def initialize(program : ProjectNativeInstanceProgram, max_operations : Int32)
      raise ArgumentError.new("foreign escape query requires a sealed instance program") unless program.class == ProjectNativeInstanceProgram
      region = program.foreign_retention
      @retained_at = region.try(&.retained_at)
      @released_at = region.try(&.released_at)
      flow : ProjectNativeInstanceReferenceFlow? = nil
      root = region.try { |boundary| program.constructions[boundary.retained.slot]? }
      @closure = ProjectNativeInstanceStrongClosure.new(program, root, max_operations) do |holder|
        (flow ||= ProjectNativeInstanceReferenceFlow.new(program)).foreign_strong_edges(holder)
      end
    end

    def query(allocation : ProjectNativeInstanceReferenceAllocation) : ProjectNativeInstanceForeignEscapeFact
      path, reason = @closure.path_to(allocation)
      if path
        return ProjectNativeInstanceForeignEscapeFact.new(:escapes_to_foreign_slot, nil, @retained_at, @released_at, path)
      end
      escape = reason ? ProjectNativeInstanceEscape::Unknown : ProjectNativeInstanceEscape::NoEscape
      ProjectNativeInstanceForeignEscapeFact.new(escape, reason, nil, nil, [] of ProjectNativeInstanceStrongEdge)
    end
  end

  class ProjectNativeInstanceThreadEscapeAnalysis
    @closure : ProjectNativeInstanceStrongClosure
    @published_at : ProjectHirNodeHandle?
    @joined_at : ProjectHirNodeHandle?
    @transfers : Array(ProjectNativeInstanceReferenceTransfer)

    def initialize(program : ProjectNativeInstanceProgram, max_operations : Int32)
      raise ArgumentError.new("thread escape query requires a sealed instance program") unless program.class == ProjectNativeInstanceProgram
      thread = program.joined_thread
      @published_at = thread.try(&.published_at)
      @joined_at = thread.try(&.source)
      raise ArgumentError.new("escape operation budget must be nonnegative") if max_operations < 0
      flow = ProjectNativeInstanceReferenceFlow.new(program)
      origin = flow.thread_capture_origin(max_transfers: max_operations)
      @transfers = origin.transfers
      reason = if origin.unknown_reason.try(&.budget_exhausted?)
                 ProjectNativeInstanceEscapeUnknown::BudgetExhausted
               else
                 ProjectNativeInstanceEscapeUnknown::UncoveredUse
               end
      # Charge historical transfers once, then walk only outgoing live fields.
      @closure = ProjectNativeInstanceStrongClosure.new(program, origin.allocation, max_operations - @transfers.size, reason) do |holder|
        flow.thread_strong_edges(holder)
      end
    end

    def query(allocation : ProjectNativeInstanceReferenceAllocation) : ProjectNativeInstanceThreadEscapeFact
      path, reason = @closure.path_to(allocation)
      if path
        return ProjectNativeInstanceThreadEscapeFact.new(:escapes_to_thread, nil, @published_at, @joined_at, path, @transfers)
      end
      escape = reason ? ProjectNativeInstanceEscape::Unknown : ProjectNativeInstanceEscape::NoEscape
      ProjectNativeInstanceThreadEscapeFact.new(escape, reason, nil, nil, [] of ProjectNativeInstanceStrongEdge)
    end
  end

  # Cover the method once and issue one fact per allocation only after the
  # complete use trace has been checked. The budget includes each leaf invocation.
  class ProjectNativeInstanceEscapeAnalysis
    # This query covers only the private foreign slot's retention interval.
    # It makes no claim about general escape or the lifetime of the objects.
    def self.foreign_retention(
      program : ProjectNativeInstanceProgram,
      max_operations : Int32,
    ) : ProjectNativeInstanceForeignEscapeAnalysis
      ProjectNativeInstanceForeignEscapeAnalysis.new(program, max_operations)
    end

    # Reachability from the captured local during the joined worker only.
    def self.thread_publication(
      program : ProjectNativeInstanceProgram,
      max_operations : Int32,
    ) : ProjectNativeInstanceThreadEscapeAnalysis
      ProjectNativeInstanceThreadEscapeAnalysis.new(program, max_operations)
    end

    def self.query(ir : ProjectNativeInstanceMethodIR, max_operations : Int32) : ProjectNativeInstanceEscapeFact
      facts = query_all(ir, max_operations)
      return facts.first if facts.size == 1
      reason = facts.empty? ? ProjectNativeInstanceEscapeUnknown::MissingAllocation : ProjectNativeInstanceEscapeUnknown::UncoveredUse
      ProjectNativeInstanceEscapeFact.new(ProjectNativeInstanceEscape::Unknown, ir.method.declaration,
        ir.allocation.try(&.source), [] of ProjectHirNodeHandle, [] of ProjectHirNodeHandle, reason)
    end

    def self.query_all(ir : ProjectNativeInstanceMethodIR, max_operations : Int32) : Array(ProjectNativeInstanceEscapeFact)
      raise ArgumentError.new("escape query requires a sealed instance method") unless ir.class == ProjectNativeInstanceMethodIR
      raise ArgumentError.new("escape operation budget must be nonnegative") if max_operations < 0
      new(ir.method.declaration, max_operations).analyze(ir)
    end

    private def initialize(@scope : ProjectHirNodeHandle, @remaining : Int32)
      @evidence = [] of ProjectHirNodeHandle
      @dependencies = [] of ProjectHirNodeHandle
    end

    protected def analyze(ir : ProjectNativeInstanceMethodIR) : Array(ProjectNativeInstanceEscapeFact)
      allocations = ir.allocations
      by_id = {} of Int32 => ProjectNativeInstanceIROperation
      bindings = ProjectNativeInstanceLinkStates.for_analysis(ir.method)
      returned_ids = [] of Int32
      classes = {} of Int32 => ProjectNativeInstanceTypeKey
      # Accumulate the edges between fresh objects during the budgeted walk,
      # from constructors and setters, even if later overwritten.
      if ir.method.result_type.kind.reference?
        edges = Hash(Int32, Set(Int32)).new { |h, id| h[id] = Set(Int32).new }
      end
      scalar_result : Int32? = nil
      reason : ProjectNativeInstanceEscapeUnknown? = nil
      ir.operations.each do |operation|
        unless cover(operation)
          reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
          break
        end
        case operation.kind
        when .allocate?
          id = operation.result_id
          unless id && !by_id.has_key?(id)
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
          by_id[id] = operation
        when .initialize_field?
          receiver = operation.receiver_id
          value = operation.left_id
          field = operation.field
          initializer = operation.initializer
          # Constructors bind self, a formal or an earlier fresh local.
          # Subsequent setters write only into fresh locals of this body, so
          # no edge can publish a fresh object into caller-owned storage.
          scalar = field.try(&.value_type.scalar?) && (!value || !by_id.has_key?(value))
          zero_fill = field.try(&.value_type.kind.int32_array?) && !value && operation.initializer_scalar.nil?
          reference = if field && field.value_type.kind.reference? && value && initializer
                        if value == receiver
                          field.value_type.nominal_key.try(&.same_type?(initializer.klass.type_key))
                        elsif klass = classes[value]?
                          # A returned holder also publishes this object.
                          edges.try { |targets| targets[receiver] << value } if receiver
                          field.value_type.nominal_key.try(&.same_type?(klass))
                        elsif value > 0
                          ir.formals[value]?.try { |formal| formal.value_type.same_type?(field.value_type) }
                        end
                      end
          unless receiver && by_id.has_key?(receiver) && (scalar || zero_fill || reference) && initializer
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
          classes[receiver] = initializer.klass.type_key
          if field.try(&.value_type.kind.reference?)
            bindings.each { |links, _| ProjectNativeInstanceProjectionEffect.record_initialization(links, operation) }
          end
        when .call_int32?
          call = operation.scalar_call
          receiver = operation.receiver_id
          unless call && receiver && by_id.has_key?(receiver)
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
          if call.target.reference_tail
            @dependencies << call.target.method.declaration
            store = ProjectNativeInstanceProjectionEffect.visit_setter(ir, operation, by_id) do |source, _|
              unless cover_source(source)
                reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
                break
              end
            end
            break if reason
            unless store && call.reference_id
              reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
              break
            end
            if edges
              targets = edges[receiver]
              targets << call.reference_id.not_nil!
              if choice = call.choice
                choice.each_guard { |guard| targets << guard.then_id << guard.else_id }
              end
            end
            bindings.store(receiver, store.field, call.reference_id.not_nil!, call.choice)
            if bindings.exhausted?
              reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
              break
            end
            scalar_result = operation.result_id
            next
          end
          if projection = call.projection
            first_target : Int32? = nil
            bindings.each do |links, _|
              holder = receiver
              projection.each_with_index do |step, index|
                resolved = ProjectNativeInstanceProjectionEffect.step_origin(ir, holder, by_id, links, step)
                unless resolved && (by_id.has_key?(resolved[0]) || index == projection.size - 1)
                  reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
                  break
                end
                @dependencies << step.target.method.declaration
                step.target.operations.each do |getter_operation|
                  unless cover(getter_operation)
                    reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
                    break
                  end
                end
                break if reason
                holder = resolved[0]
              end
              break if reason
              unless ProjectNativeInstanceProjectionEffect.compatible_targets?(first_target, holder, by_id)
                reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
                break
              end
              first_target ||= holder
              unless call.target.projected_scalar_read
                reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
                break
              end
              @dependencies << call.target.method.declaration
              if failure = cover_leaf(call.target)
                reason = failure
                break
              end
            end
          else
            @dependencies << call.target.method.declaration
            reason = cover_leaf(call.target)
          end
          break if reason
          scalar_result = operation.result_id
        when .return_value?
          value = operation.left_id
          if choice = operation.return_choice
            choice.each_guard do |guard|
              unless cover_source(guard.condition) && cover_source(guard.then_call) && cover_source(guard.else_call)
                reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
                break
              end
              unless by_id.has_key?(guard.then_id) && by_id.has_key?(guard.else_id)
                reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
                break
              end
              returned_ids << guard.then_id << guard.else_id
            end
          elsif value && by_id.has_key?(value)
            returned_ids << value
          elsif !scalar_result || operation.left_id != scalar_result
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
        else
          reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
          break
        end
      end
      reason ||= ProjectNativeInstanceEscapeUnknown::UncoveredUse unless by_id.size == allocations.size && (!returned_ids.empty? || scalar_result)
      retained = Set(Int32).new
      if !reason && edges
        # Reachability is directional. Incoming links from local objects
        # neither publish their holders nor require recursion through cycles.
        # Each call may select any leaf. Walk their union once, without
        # enumerating combinations of setter and return guards.
        pending = returned_ids
        until pending.empty?
          id = pending.pop
          next unless retained.add?(id)
          edges[id]?.try { |targets| targets.each { |child| pending << child } }
        end
      end
      allocations.map do |allocation|
        escape = if reason
                   ProjectNativeInstanceEscape::Unknown
                 elsif allocation.result_id.try { |id| retained.includes?(id) }
                   ProjectNativeInstanceEscape::EscapesToCaller
                 else
                   ProjectNativeInstanceEscape::NoEscape
                 end
        ProjectNativeInstanceEscapeFact.new(escape, @scope, allocation.source, @evidence, @dependencies, reason)
      end
    end

    # `path` has the methods on the way from the first one to this one.
    private def cover_leaf(ir : ProjectNativeInstanceMethodIR, path = [ir.method]) : ProjectNativeInstanceEscapeUnknown?
      ir.operations.each do |operation|
        return ProjectNativeInstanceEscapeUnknown::BudgetExhausted unless cover(operation)
        safe = case operation.kind
               when .field_read?
                 operation.receiver_id == 0 && operation.field.try(&.value_type.scalar?) == true
               when .field_write?
                 operation.receiver_id == 0 && operation.left_id != nil && operation.left_id != 0 &&
                   operation.field.try(&.value_type.scalar?) == true
               when .field_if?, .field_else?, .field_end?, .int32_arithmetic?,
                    .loop_start?, .loop_condition?, .loop_forever?, .loop_end?, .condition_test?, .jump?, .jump_label?, .constant_int32?, .local_read?
                 true
               when .local_write?
                 # A local holds an Int32. The receiver is not one.
                 operation.left_id != nil && operation.left_id != 0
               when .array_read?, .array_write?
                 operation.receiver_id == 0 && operation.left_id != nil && operation.left_id != 0 &&
                   (operation.kind.array_read? || (operation.right_id != nil && operation.right_id != 0)) &&
                   operation.field.try(&.value_type.kind.int32_array?) == true
               when .return_value?
                 operation.left_id != 0 && ir.method.result_type.scalar?
               when .inner_call?
                 # The callee gets only Int32 values. Its receiver is the same
                 # one, or an object that this one can already reach.
                 call = operation.inner_call
                 if call && operation.receiver_id == 0 && call.none?(0) && call.target.allocation.nil? && call.target.reference_tail.nil?
                   target = call.target.method
                   @dependencies << target.declaration
                   # A recursive call runs only operations of this path.
                   if !path.includes?(target) && (reason = cover_leaf(call.target, path + [target]))
                     return reason
                   end
                   true
                 else
                   false
                 end
               else
                 false
               end
        return ProjectNativeInstanceEscapeUnknown::UncoveredUse unless safe
      end
      nil
    end

    private def cover(operation : ProjectNativeInstanceIROperation) : Bool
      cover_source(operation.source)
    end

    private def cover_source(source : ProjectHirNodeHandle) : Bool
      return false if @remaining == 0
      @remaining -= 1
      @evidence << source
      true
    end
  end
end
