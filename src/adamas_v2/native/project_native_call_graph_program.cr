require "set"
require "./project_hir_native_source_bridge"
require "./scalar_program"

module AdamasV2
  # One callable selected from the sealed project declaration graph and
  # lowered from its exact source-owned body. The reference lane is transport
  # identity only; source handles remain the declaration authority.
  class ProjectNativeCallGraphCallable
    getter reference : FunctionRef | NominalStaticMethodRef
    getter declaration : ProjectHirNodeHandle
    getter origin : ProjectSourceOrigin
    getter definition_ref : ProjectHirNodeHandle
    getter body_ref : ProjectHirNodeHandle
    getter body : ScalarTree
    getter result_type : ScalarValueType

    @parameter_types : Array(ScalarValueType)

    private def initialize(
      @reference : FunctionRef | NominalStaticMethodRef,
      @declaration : ProjectHirNodeHandle,
      @origin : ProjectSourceOrigin,
      @definition_ref : ProjectHirNodeHandle,
      @body_ref : ProjectHirNodeHandle,
      @body : ScalarTree,
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType,
    )
      @parameter_types = parameter_types.dup
    end

    def self.issue(
      reference : FunctionRef | NominalStaticMethodRef,
      declaration : ProjectHirNodeHandle,
      origin : ProjectSourceOrigin,
      definition_ref : ProjectHirNodeHandle,
      body_ref : ProjectHirNodeHandle,
      body : ScalarTree,
      parameter_types : Array(ScalarValueType),
      result_type : ScalarValueType,
    ) : ProjectNativeCallGraphCallable
      new(reference, declaration, origin, definition_ref, body_ref, body, parameter_types, result_type)
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end

    def parameter_count : Int32
      @parameter_types.size
    end
  end
end

require "./project_native_call_graph_source_validator"

module AdamasV2
  # A source-authenticated, closed callable graph ready for backend emission.
  # It is intentionally independent of the legacy project function inventory
  # and nominal method records: the one HIR/source bridge and exact reached
  # declaration handles are the authority for this graph.
  class ProjectNativeCallGraphProgram
    getter bridge : ProjectHirNativeSourceBridge
    getter main_origin : ProjectSourceOrigin
    getter main : ScalarTree
    getter function_owner : FunctionProgramOwner
    getter method_owner : NominalStaticMethodTableOwner
    getter aggregate_budget_used : Int32

    @entries : Array(ProjectNativeCallGraphCallable)
    @validation_budget_used : Int32

    private def initialize(
      @bridge : ProjectHirNativeSourceBridge,
      @main_origin : ProjectSourceOrigin,
      @main : ScalarTree,
      entries : Array(ProjectNativeCallGraphCallable),
      @function_owner : FunctionProgramOwner,
      @method_owner : NominalStaticMethodTableOwner,
      @aggregate_budget_used : Int32,
      @validation_budget_used : Int32,
    )
      @entries = entries.dup
    end

    def self.issue(
      bridge : ProjectHirNativeSourceBridge,
      main_origin : ProjectSourceOrigin,
      main : ScalarTree,
      entries : Array(ProjectNativeCallGraphCallable),
      function_owner : FunctionProgramOwner,
      method_owner : NominalStaticMethodTableOwner,
      budget : ScalarCompileBudget = ScalarCompileBudget.new,
    ) : ProjectNativeCallGraphProgram
      raise ArgumentError.new("graph publication requires the exact aggregate compile budget") unless budget.class == ScalarCompileBudget
      before_validation = budget.used
      budget_used = ProjectNativeCallGraphValidator.validate!(
        bridge,
        main_origin,
        main,
        entries,
        function_owner,
        method_owner,
        budget,
      )
      validation_charge = budget.used - before_validation
      new(bridge, main_origin, main, entries, function_owner, method_owner, budget_used, validation_charge)
    end

    def callables : Array(ProjectNativeCallGraphCallable)
      @entries.dup
    end

    # Re-run the publication checks at the plan boundary. The same exact
    # source snapshot and graph must still satisfy the aggregate budget.
    def validate! : Nil
      used = ProjectNativeCallGraphValidator.validate!(
        @bridge,
        @main_origin,
        @main,
        @entries,
        @function_owner,
        @method_owner,
      )
      raise ArgumentError.new("graph validation budget changed after publication") unless used == @validation_budget_used
    end
  end

  # Keeps source identity, signature, call-edge, and closure checks out of the
  # data container. This validator deliberately refuses cycles until the
  # graph lowering path has an explicit recursive-call contract.
  class ProjectNativeCallGraphValidator
    private def initialize
    end

    def self.validate!(
      bridge : ProjectHirNativeSourceBridge,
      main_origin : ProjectSourceOrigin,
      main : ScalarTree,
      entries : Array(ProjectNativeCallGraphCallable),
      function_owner : FunctionProgramOwner,
      method_owner : NominalStaticMethodTableOwner,
      budget : ScalarCompileBudget = ScalarCompileBudget.new,
    ) : Int32
      exact!(bridge, ProjectHirNativeSourceBridge, "graph requires an exact source/HIR bridge")
      origins = bridge.source_origins
      exact!(origins, ProjectSourceOrigins, "graph bridge has no exact source seal")
      exact!(bridge.hir_snapshot, ProjectHirSourceSnapshot, "graph bridge has no exact HIR snapshot")
      exact!(main_origin, ProjectSourceOrigin, "graph main requires an exact source origin")
      exact!(main, ScalarTree, "graph main requires an exact scalar tree")
      exact!(function_owner, FunctionProgramOwner, "graph requires an exact function-table owner")
      exact!(method_owner, NominalStaticMethodTableOwner, "graph requires an exact method-table owner")
      raise ArgumentError.new("graph main origin must be the sealed project root") unless origins.owns?(main_origin) && main_origin.same?(origins.root_origin)

      ProjectScalarProgramValidator.validate_source_graph!(origins, budget)
      root_span = main_origin.tree.resolve(main_origin.tree.root).span
      charge!(budget, root_span, main.nodes.size.to_i64 + 1_i64)
      main.validate!
      raise ArgumentError.new("graph main must return Int32") unless main.result_type.int32?
      validate_tree_source!(bridge, main_origin, main, nil)

      function_entries = {} of FunctionRef => ProjectNativeCallGraphCallable
      method_entries = {} of NominalStaticMethodRef => ProjectNativeCallGraphCallable
      function_indexes = {} of FunctionRef => Int32
      method_indexes = {} of NominalStaticMethodRef => Int32
      function_slots = [] of Int64
      method_slots = [] of Int64
      declaration_specializations = {} of Tuple(SourceUnitKey, Int64) => Array(Array(ScalarValueType))
      parent_indexes = ProjectNativeCallGraphSourceValidator.parent_indexes(origins, budget)

      generic_calls = ProjectNativeCallGraphSourceValidator::GenericCalls.new(bridge)
      entries.each_with_index do |entry, entry_index|
        exact!(entry, ProjectNativeCallGraphCallable, "graph entries require exact immutable callable records")
        reference = entry.reference
        exact_lane_ref!(reference)
        declaration = resolve_handle!(bridge, entry.declaration, entry.origin)
        definition = resolve_handle!(bridge, entry.definition_ref, entry.origin)
        body = resolve_handle!(bridge, entry.body_ref, entry.origin)
        raise ArgumentError.new("graph entry declaration and definition differ") unless same_source_node?(bridge, entry.declaration, entry.definition_ref)
        raise ArgumentError.new("graph entry declaration is not the exact definition node") unless declaration.node.ref == definition.node.ref
        raise ArgumentError.new("graph body is not a direct child of its definition") unless definition.node.children.last? == body.node.ref
        raise ArgumentError.new("graph entry origin is not in the sealed source closure") unless origins.owns?(entry.origin)
        parent_index = parent_indexes[entry.origin.unit_key]?
        raise ArgumentError.new("graph entry source origin is outside the exact parent-index closure") unless parent_index
        ProjectNativeCallGraphSourceValidator.validate_entry_shape!(bridge, entry, definition.node, body.node, parent_index.not_nil!, generic_calls)

        native_declaration = bridge.to_native(entry.declaration)
        key = {native_declaration.unit_key, native_declaration.node_ref.index}
        specialization = entry.parameter_types
        if specializations = declaration_specializations[key]?
          raise ArgumentError.new("graph contains a duplicate source specialization") if specializations.includes?(specialization)
          specializations << specialization
        else
          declaration_specializations[key] = [specialization]
        end
        validate_tree_source!(bridge, entry.origin, entry.body, body.node)
        validate_callable_payload!(budget, entry, body.node.span)

        case reference
        when FunctionRef
          raise ArgumentError.new("graph function reference has a foreign lane owner") unless reference.owner.same?(function_owner)
          raise ArgumentError.new("duplicate graph FunctionRef") if function_entries.has_key?(reference)
          function_entries[reference] = entry
          function_indexes[reference] = entry_index.to_i32
          function_slots << reference.slot
        when NominalStaticMethodRef
          reference.validate_for!(method_owner, Int64::MAX)
          raise ArgumentError.new("duplicate graph nominal method reference") if method_entries.has_key?(reference)
          method_entries[reference] = entry
          method_indexes[reference] = entry_index.to_i32
          method_slots << reference.slot
        else
          raise ArgumentError.new("graph entry has an unsupported reference lane")
        end
      end

      validate_dense_slots!(function_slots, "FunctionRef")
      validate_dense_slots!(method_slots, "NominalStaticMethodRef")
      function_entries.each_key do |reference|
        reference.validate_for!(function_owner, function_entries.size.to_i64)
      end
      method_entries.each_key do |reference|
        reference.validate_for!(method_owner, method_entries.size.to_i64)
      end

      main_edges = validate_tree_calls!(bridge, main_origin, main, function_entries, method_entries, function_indexes, method_indexes, parent_indexes, generic_calls)
      graph_edges = [] of Array(Int32)
      entries.each do |entry|
        graph_edges << validate_tree_calls!(bridge, entry.origin, entry.body, function_entries, method_entries, function_indexes, method_indexes, parent_indexes, generic_calls)
      end

      reachable = Set(Int32).new
      pending = main_edges.dup
      until pending.empty?
        index = pending.pop
        next unless reachable.add?(index)
        pending.concat(graph_edges[index])
      end
      raise ArgumentError.new("graph entries differ from the exact main-reachable closure") unless reachable.size == entries.size
      reject_cycles!(graph_edges, reachable)

      # Reserve bounded headroom for the backend entry/map copies as part of
      # the same aggregate compile budget as source and scalar trees.
      reservation = entries.size.to_i64 * 4_i64 + function_slots.size.to_i64 + method_slots.size.to_i64
      charge!(budget, root_span, reservation) if reservation > 0
      budget.used
    end

    private def self.validate_callable_payload!(
      budget : ScalarCompileBudget,
      entry : ProjectNativeCallGraphCallable,
      body_span : SourceSpan,
    ) : Nil
      body = entry.body
      body.validate!
      raise ArgumentError.new("graph callable body result differs from checked result type") unless body.result_type == entry.result_type
      raise ArgumentError.new("graph callable formals must be checked Int32 or Bool") unless entry.parameter_types.all? { |type| type.int32? || type.bool? }
      raise ArgumentError.new("graph callable result must be Int32 or Bool") unless entry.result_type.int32? || entry.result_type.bool?
      local_types = body.local_types
      raise ArgumentError.new("graph callable body has fewer locals than parameters") if local_types.size < entry.parameter_count
      entry.parameter_types.each_with_index do |type, index|
        raise ArgumentError.new("graph callable local parameter type differs from checked signature") unless local_types[index] == type
      end
      charge!(budget, body_span, body.nodes.size.to_i64 + entry.parameter_count.to_i64 * 2_i64 + 2_i64)
    end

    private def self.validate_tree_calls!(
      bridge : ProjectHirNativeSourceBridge,
      origin : ProjectSourceOrigin,
      tree : ScalarTree,
      function_entries : Hash(FunctionRef, ProjectNativeCallGraphCallable),
      method_entries : Hash(NominalStaticMethodRef, ProjectNativeCallGraphCallable),
      function_indexes : Hash(FunctionRef, Int32),
      method_indexes : Hash(NominalStaticMethodRef, Int32),
      parent_indexes : Hash(SourceUnitKey, Hash(NodeRef, NodeRef)),
      generic_calls : ProjectNativeCallGraphSourceValidator::GenericCalls,
    ) : Array(Int32)
      entries = [] of Int32
      tree.nodes.each do |node|
        next unless node.kind.function_call?
        call_ref = node.function_syntax_ref || raise ArgumentError.new("graph FunctionCall has no exact source syntax ref")
        call_syntax = origin.tree.resolve(call_ref)
        name_span = node.function_name_span || raise ArgumentError.new("graph FunctionCall has no exact source name span")
        syntax_name_span = call_syntax.name_span || raise ArgumentError.new("graph call syntax has no exact name span")
        unless call_syntax.kind.call? && call_syntax.name == node.name && same_span?(node.span, call_syntax.span, origin.revision) && same_span?(name_span, syntax_name_span, origin.revision)
          raise ArgumentError.new("graph FunctionCall differs from its exact source call node")
        end
        target = node.call_target || raise ArgumentError.new("graph FunctionCall has no tagged target")
        exact!(target, ScalarCallTarget, "graph FunctionCall requires an exact tagged target")
        reference = target.reference
        exact_lane_ref!(reference)
        entry = case reference
                when FunctionRef
                  function_entries[reference]?
                when NominalStaticMethodRef
                  method_entries[reference]?
                else
                  nil
                end
        callable = entry || raise ArgumentError.new("graph FunctionCall target is outside the exact reachable closure")
        generic_calls.check_target!(call_ref, callable.declaration)
        ProjectNativeCallGraphSourceValidator.validate_call_target!(bridge, origin, call_syntax, callable, parent_indexes)
        argument_refs = node.children
        syntax_children = call_syntax.children
        syntax_arguments = case reference
                           when FunctionRef
                             syntax_children
                           when NominalStaticMethodRef
                             syntax_children[1..]? || [] of NodeRef
                           else
                             [] of NodeRef
                           end
        raise ArgumentError.new("graph call operands differ from exact source call operands") unless syntax_arguments.size == argument_refs.size
        argument_refs.each_with_index do |argument, index|
          argument_node = tree.resolve(argument)
          syntax_argument = origin.tree.resolve(syntax_arguments[index])
          raise ArgumentError.new("graph call operand escapes its exact source expression") unless same_span?(argument_node.span, syntax_argument.span, origin.revision)
        end
        parameter_types = callable.parameter_types
        raise ArgumentError.new("graph FunctionCall argument count differs from selected signature") unless argument_refs.size == parameter_types.size
        raise ArgumentError.new("graph FunctionCall result differs from selected signature") unless node.call_result_type == callable.result_type
        argument_refs.each_with_index do |argument, index|
          raise ArgumentError.new("graph FunctionCall actual type differs from selected formal") unless tree.value_type(argument) == parameter_types[index]
        end
        edge_index = case reference
                     when FunctionRef
                       function_indexes[reference]?
                     when NominalStaticMethodRef
                       method_indexes[reference]?
                     else
                       nil
                     end
        entries << (edge_index || raise ArgumentError.new("graph target has no exact closure transport index"))
      end
      entries
    end

    private def self.validate_tree_source!(
      bridge : ProjectHirNativeSourceBridge,
      origin : ProjectSourceOrigin,
      tree : ScalarTree,
      body : SyntaxNode?,
    ) : Nil
      origins = bridge.source_origins
      raise ArgumentError.new("graph scalar tree revision differs from its exact source origin") unless tree.revision.same?(origin.revision)
      upper = body ? body.not_nil!.span : origin.tree.resolve(origin.tree.root).span
      tree.nodes.each do |node|
        node.span.validate_for!(origin.revision)
        unless node.span.start_byte >= upper.start_byte && node.span.end_byte <= upper.end_byte
          raise ArgumentError.new("graph scalar node escapes its exact source body")
        end
      end
      raise ArgumentError.new("graph scalar tree origin is outside source bridge") unless origins.owns?(origin)
    end

    private def self.resolve_handle!(
      bridge : ProjectHirNativeSourceBridge,
      handle : ProjectHirNodeHandle,
      expected_origin : ProjectSourceOrigin,
    ) : ProjectSourceResolvedNode
      exact!(handle, ProjectHirNodeHandle, "graph source references require exact HIR handles")
      native_ref = bridge.to_native(handle)
      resolved = bridge.source_origins.resolve(native_ref)
      raise ArgumentError.new("graph HIR handle resolves outside its retained source origin") unless resolved.origin.same?(expected_origin)
      resolved
    end

    private def self.same_source_node?(
      bridge : ProjectHirNativeSourceBridge,
      left : ProjectHirNodeHandle,
      right : ProjectHirNodeHandle,
    ) : Bool
      left_ref = bridge.to_native(left)
      right_ref = bridge.to_native(right)
      left_ref.unit_key == right_ref.unit_key && left_ref.source_revision.same?(right_ref.source_revision) &&
        left_ref.arena_id.same?(right_ref.arena_id) && left_ref.node_ref == right_ref.node_ref
    end

    private def self.reject_cycles!(edges : Array(Array(Int32)), reachable : Set(Int32)) : Nil
      indegrees = Array(Int32).new(edges.size, 0)
      reachable.each do |parent|
        edges[parent].each do |child|
          next unless reachable.includes?(child)
          indegrees[child] += 1
        end
      end
      ready = [] of Int32
      reachable.each { |index| ready << index if indegrees[index] == 0 }
      visited = 0
      until ready.empty?
        parent = ready.pop
        visited += 1
        edges[parent].each do |child|
          next unless reachable.includes?(child)
          indegrees[child] -= 1
          ready << child if indegrees[child] == 0
        end
      end
      raise ArgumentError.new("recursive callable cycles are outside the initial graph profile") unless visited == reachable.size
    end

    private def self.validate_dense_slots!(slots : Array(Int64), lane : String) : Nil
      sorted = slots.sort
      sorted.each_with_index do |slot, index|
        raise ArgumentError.new("graph #{lane} slots must be dense and unique") unless slot == index.to_i64
      end
    end

    private def self.same_span?(left : SourceSpan, right : SourceSpan, revision : SourceRevision) : Bool
      left.validate_for!(revision)
      right.validate_for!(revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end

    private def self.exact_lane_ref!(reference : FunctionRef | NominalStaticMethodRef) : Nil
      case reference
      when FunctionRef
        exact!(reference, FunctionRef, "graph function refs require an exact lane value")
        exact!(reference.owner, FunctionProgramOwner, "graph function refs require an exact owner")
      when NominalStaticMethodRef
        exact!(reference, NominalStaticMethodRef, "graph method refs require an exact lane value")
      end
    end

    private def self.exact!(value, expected, message : String) : Nil
      raise ArgumentError.new(message) unless value.class == expected
    end

    private def self.charge!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      raise ArgumentError.new("graph compile budget charge is invalid") if count <= 0 || count > Int32::MAX
      budget.consume!(span, count.to_i32)
    end
  end
end
