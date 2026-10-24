module AdamasV2
  # A query-local exact overload index built from the immutable source facts
  # already captured by ProjectHirSourceSnapshot. It does not rewalk syntax or
  # infer the types of call expressions.
  private class ProjectCallableCandidate
    getter event : ProjectDeclarationEvent
    getter argument_types : Array(ProjectCallableScalarType)
    getter result_type : ProjectCallableScalarType

    def initialize(
      @event : ProjectDeclarationEvent,
      argument_types : Array(ProjectCallableScalarType),
      @result_type : ProjectCallableScalarType,
    )
      @argument_types = argument_types.dup
    end
  end

  class ProjectCallableIndex
    getter sources : ProjectHirSourceSnapshot
    getter inventory : ProjectDeclarationInventory

    @methods_by_name : Hash(String, Array(ProjectDeclarationEvent))

    private def initialize(@sources : ProjectHirSourceSnapshot, @inventory : ProjectDeclarationInventory)
      raise ArgumentError.new("callable index requires an exact successful HIR snapshot") unless @sources.class == ProjectHirSourceSnapshot
      raise ArgumentError.new("callable index requires the source snapshot's declaration inventory") unless @inventory.class == ProjectDeclarationInventory
      @methods_by_name = {} of String => Array(ProjectDeclarationEvent)
      @inventory.events.each do |event|
        next unless event.declaration_kind.method?
        name = event.name
        if events = @methods_by_name[name]?
          events << event
        else
          @methods_by_name[name] = [event]
        end
      end
    end

    def self.from_snapshot(sources : ProjectHirSourceSnapshot) : ProjectCallableIndex
      raise ArgumentError.new("callable index requires an exact successful HIR snapshot") unless sources.class == ProjectHirSourceSnapshot
      new(sources, ProjectDeclarationInventory.from_snapshot(sources))
    end

    # `argument_types` are demand inputs supplied by the caller. This first
    # profile verifies that their count matches the source call shape, but does
    # not claim to infer those types from argument expressions.
    def lookup(call : ProjectHirNodeHandle, argument_types : Array(ProjectCallableScalarType)) : ProjectCallableLookupResult
      call_node = resolve(call)
      return ProjectCallableLookupInvalidReference.new(ProjectCallableInvalidReferenceReason::ForeignOrStaleCallHandle) unless call_node
      call_tree = @sources.tree_for(call.source_ref.unit_key)
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless supported_call_shape?(call_node, call_tree)

      children = call_node.children
      receiver_ref = children.first
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless receiver_ref
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless argument_types.size == children.size - 1

      target_barrier = authenticated_target_barrier(call)
      return target_barrier if target_barrier.is_a?(ProjectCallableLookupResult)

      receiver = child_handle(call, call_tree, receiver_ref.not_nil!)
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless receiver
      owner_slot = resolve_direct_root_owner(receiver.not_nil!)
      return unknown(ProjectCallableUnknownReason::UnsupportedOwnerProfile) unless owner_slot

      method_name = call_node.name.not_nil!
      candidates = @methods_by_name[method_name]?
      return unknown(ProjectCallableUnknownReason::MissingMethodNameWitness) unless candidates

      owner_candidates = candidates.select do |event|
        namespace = @sources.nominal_index.slot_for_namespace(event.lexical_owner_namespace)
        namespace && namespace.not_nil!.id == owner_slot.namespace_ref.id
      end
      explicit_self_candidates = owner_candidates.select do |event|
        event.callable_owner_category.nominal? && event.receiver_category.explicit_self?
      end
      return unknown(ProjectCallableUnknownReason::MissingMethodNameWitness) if explicit_self_candidates.empty?

      # This profile is source ordered. A later same-name definition is not
      # treated as visible to a call before it; conservatively leave that
      # forward-reference case unresolved until call-order semantics are wider.
      target_event = target_barrier.as(ProjectDeclarationUnknown)
      if explicit_self_candidates.any? { |event| event.project_source_capture_event_ordinal > target_event.project_source_capture_event_ordinal }
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate)
      end

      parsed_candidates = [] of ProjectCallableCandidate
      explicit_self_candidates.each do |event|
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) unless event.visibility.public?
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) unless event.generic_parameter_list.nil?
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) unless direct_method_member?(event, owner_slot)
        candidate = candidate_for(event)
        return unknown(ProjectCallableUnknownReason::UnsupportedTypeIdentity) unless candidate
        parsed_candidates << candidate.not_nil!
      end

      demand = argument_types.dup
      matching = parsed_candidates.select { |candidate| candidate.argument_types == demand }
      return ProjectCallableLookupAbsent.new(owner_slot.namespace_ref, method_name, parsed_candidates.size) if matching.empty?

      winner = matching.first.not_nil!
      matching.each do |candidate|
        if candidate.event.project_source_capture_event_ordinal > winner.event.project_source_capture_event_ordinal
          winner = candidate
        end
      end
      ProjectCallableLookupFound.new(
        winner.event.declaration,
        winner.event.signature.not_nil!,
        owner_slot.namespace_ref,
        demand,
        winner.result_type,
        winner.event.source_capture_event_ordinal,
        winner.event.project_source_capture_event_ordinal
      )
    rescue ArgumentError | IndexError
      unknown(ProjectCallableUnknownReason::UnsupportedCallShape)
    end

    private def authenticated_target_barrier(call : ProjectHirNodeHandle) : ProjectDeclarationUnknown | ProjectCallableLookupUnknown
      unknowns = @inventory.unknowns
      target = unknowns.find { |entry| entry.node.source_ref == call.source_ref }
      return unknown(ProjectCallableUnknownReason::TargetHookNotProven) unless target
      return unknown(ProjectCallableUnknownReason::TargetHookNotProven) unless target.not_nil!.reason.unexpanded_hook?
      return unknown(ProjectCallableUnknownReason::TargetHookNotProven) unless target.not_nil!.lexical_owner.nil?
      return unknown(ProjectCallableUnknownReason::TargetHookNotProven) unless @sources.nominal_index.root_namespace?(target.not_nil!.lexical_owner_namespace)
      return unknown(ProjectCallableUnknownReason::OtherDeclarationBarrier, unknowns.map(&.node)) unless unknowns.size == 1
      return unknown(ProjectCallableUnknownReason::TargetHookNotProven) unless @inventory.coverage_state.partial?
      target.not_nil!
    end

    private def supported_call_shape?(node : SyntaxNode, tree : SyntaxTree) : Bool
      return false unless node.kind.call? && node.call_form == CallForm::ReceiverParenthesized
      return false unless node.name && !node.name.not_nil!.empty? && node.children.size >= 1

      # The caller supplies an already-checked positional type vector. Labels
      # change formal mapping and are outside this exact profile.
      node.children.skip(1).all? do |argument_ref|
        !tree.resolve(argument_ref).kind.named_argument?
      end
    rescue ArgumentError | IndexError
      false
    end

    private def resolve_direct_root_owner(receiver : ProjectHirNodeHandle) : ProjectNominalSlotView?
      receiver_name = simple_path_name(receiver, absolute: false)
      return nil unless receiver_name
      root_namespace = @sources.nominal_index.root_namespace_ref
      path_result = @sources.nominal_index.query_nominal_path(
        receiver.source_ref,
        root_namespace,
        ProjectNominalLookupMode::NominalPath
      )
      return nil unless path_result.is_a?(ProjectNominalPathFound)
      slot = path_result.as(ProjectNominalPathFound).slot
      return nil unless receiver_name == slot.name
      return nil unless slot.kind.class? && slot.parent_slot_id == 0_i64 && !slot.is_abstract && slot.generic_header.nil?
      return nil unless @sources.nominal_index.slot_for_namespace(slot.namespace_ref).try(&.id) == slot.id
      return nil if OwnerContextProfile.collides_with_root?(slot.name)
      return nil unless direct_root_class_contributions?(slot)
      slot
    end

    private def direct_root_class_contributions?(slot : ProjectNominalSlotView) : Bool
      contributions = slot.contributions
      return false if contributions.empty?
      root_namespace = @sources.nominal_index.root_namespace_ref
      contributions.all? do |contribution|
        event = @inventory.events.find { |candidate| candidate.source_ref == contribution.declaration_ref }
        next false unless event
        next false unless event.not_nil!.declaration_kind.class? && event.not_nil!.syntax_kind.class_def?
        next false unless event.not_nil!.name == slot.name && event.not_nil!.visibility.public?
        next false unless event.not_nil!.lexical_owner_namespace.id == root_namespace.id
        next false unless event.not_nil!.generic_parameter_list.nil?
        next false unless event.not_nil!.lexical_owner.nil?
        next false unless @sources.nominal_index.slot_for_declaration(contribution.declaration_ref).try(&.id) == slot.id
        name_path_handle = event.not_nil!.name_path
        next false unless name_path_handle && name_path_handle.not_nil!.source_ref == contribution.name_path_ref

        owner = resolve(event.not_nil!.declaration)
        next false unless owner && owner.not_nil!.kind.class_def? && !owner.not_nil!.is_struct && !owner.not_nil!.is_abstract
        owner_children = owner.not_nil!.children
        next false unless owner_children.size == 2 && owner_children.first == contribution.name_path_ref.node_ref

        tree = @sources.tree_for(contribution.declaration_ref.unit_key)
        path_handle = child_handle(event.not_nil!.declaration, tree, owner_children.first)
        next false unless path_handle && simple_path_name(path_handle.not_nil!, absolute: false) == slot.name
        body = tree.resolve(owner_children.last)
        next false unless body.kind.nominal_body?
        true
      end
    end

    private def direct_method_member?(event : ProjectDeclarationEvent, owner_slot : ProjectNominalSlotView) : Bool
      owner_handle = event.lexical_owner
      return false unless owner_handle
      owner_node = resolve(owner_handle.not_nil!)
      method_node = resolve(event.declaration)
      return false unless owner_node && method_node
      return false unless owner_node.not_nil!.kind.class_def? && method_node.not_nil!.kind.method_def?
      return false unless method_node.not_nil!.name == event.name
      return false unless event.lexical_owner_namespace.id == owner_slot.namespace_ref.id

      owner_children = owner_node.not_nil!.children
      return false unless owner_children.size == 2
      tree = @sources.tree_for(owner_handle.not_nil!.source_ref.unit_key)
      body = tree.resolve(owner_children.last)
      return false unless body.kind.nominal_body?
      return false unless body.children.includes?(event.declaration.source_ref.node_ref)

      owner_event = @inventory.events.find { |candidate| candidate.source_ref == owner_handle.not_nil!.source_ref }
      return false unless owner_event
      owner_event = owner_event.not_nil!
      return false unless owner_event.declaration.source_ref == owner_handle.not_nil!.source_ref
      return false unless owner_event.declaration_kind.class? && owner_event.syntax_kind.class_def?
      return false unless owner_event.name == owner_slot.name && owner_event.visibility.public?
      return false unless owner_event.lexical_owner.nil? && owner_event.generic_parameter_list.nil?
      return false unless @sources.nominal_index.slot_for_declaration(owner_event.source_ref).try(&.id) == owner_slot.id
      return false unless owner_slot.contributions.any? { |contribution| contribution.declaration_ref == owner_event.source_ref }
      return false unless event.receiver && event.receiver.not_nil!.source_ref.node_ref == method_node.not_nil!.children.first
      return false unless event.signature && event.signature.not_nil!.source_ref.node_ref == method_node.not_nil!.children[1]
      true
    end

    private def candidate_for(event : ProjectDeclarationEvent) : ProjectCallableCandidate?
      signature_handle = event.signature
      return nil unless signature_handle
      declaration = resolve(event.declaration)
      signature = resolve(signature_handle.not_nil!)
      return nil unless declaration && signature
      return nil unless declaration.not_nil!.kind.method_def? && declaration.not_nil!.children.size == 3
      method_children = declaration.not_nil!.children
      tree = @sources.tree_for(event.declaration.source_ref.unit_key)
      receiver = tree.resolve(method_children[0])
      body = tree.resolve(method_children[2])
      return nil unless receiver.kind.method_self_receiver? && receiver.value == "self" && body.kind.method_body?
      return nil unless signature.not_nil!.kind.method_signature?
      return nil unless signature_handle.not_nil!.source_ref.node_ref == method_children[1]

      signature_children = signature.not_nil!.children
      return nil if signature_children.empty?
      result_ref = signature_children.pop
      result_handle = child_handle(signature_handle.not_nil!, tree, result_ref)
      return nil unless result_handle
      result_type = scalar_type_for_absolute_path(result_handle.not_nil!)
      return nil unless result_type

      parameter_types = [] of ProjectCallableScalarType
      signature_children.each do |parameter_ref|
        parameter_handle = child_handle(signature_handle.not_nil!, tree, parameter_ref)
        return nil unless parameter_handle
        parameter = resolve(parameter_handle.not_nil!)
        return nil unless parameter && parameter.not_nil!.kind.method_parameter?
        return nil unless parameter.not_nil!.name && !parameter.not_nil!.name.not_nil!.empty?
        return nil unless parameter.not_nil!.external_parameter_name.nil?
        type_ref = parameter.not_nil!.children
        return nil unless type_ref.size == 1
        type_handle = child_handle(parameter_handle.not_nil!, tree, type_ref.first)
        return nil unless type_handle
        parameter_type = scalar_type_for_absolute_path(type_handle.not_nil!)
        return nil unless parameter_type
        parameter_types << parameter_type.not_nil!
      end

      ProjectCallableCandidate.new(event, parameter_types, result_type.not_nil!)
    end

    private def scalar_type_for_absolute_path(handle : ProjectHirNodeHandle) : ProjectCallableScalarType?
      name = simple_path_name(handle, absolute: true)
      return nil unless name
      name = name.not_nil!
      return nil unless {"Int32", "Bool"}.includes?(name)

      root_namespace = @sources.nominal_index.root_namespace_ref
      # The native profile supplies a bounded builtin registration only after
      # the captured project proves that no root declaration shadows it.
      return nil if @inventory.events.any? do |event|
                      event.name == name && event.lexical_owner_namespace.id == root_namespace.id
                    end
      path_result = @sources.nominal_index.query_nominal_path(
        handle.source_ref,
        root_namespace,
        ProjectNominalLookupMode::NominalPath
      )
      return nil unless path_result.is_a?(ProjectNominalPathAbsentWithinCapturedProjectInventory)

      registration = OwnerContextProfile.root_registration(name)
      return nil unless registration && !registration.not_nil!.is_alias?
      case {name, registration.not_nil!.kind}
      when {"Int32", "Crystal::IntegerType"}
        ProjectCallableScalarType::Int32
      when {"Bool", "Crystal::BoolType"}
        ProjectCallableScalarType::Bool
      else
        nil
      end
    end

    private def simple_path_name(handle : ProjectHirNodeHandle, absolute : Bool) : String?
      node = resolve(handle)
      return nil unless node && node.not_nil!.kind.path? && node.not_nil!.path_is_absolute == absolute
      children = node.not_nil!.children
      return nil unless children.size == 1
      tree = @sources.tree_for(handle.source_ref.unit_key)
      segment = tree.resolve(children.first)
      return nil unless segment.kind.path_segment? && segment.name && !segment.name.not_nil!.empty?
      segment.name.not_nil!
    rescue ArgumentError | IndexError
      nil
    end

    private def child_handle(parent : ProjectHirNodeHandle, tree : SyntaxTree, ref : NodeRef) : ProjectHirNodeHandle?
      @sources.handle(parent.source_ref.unit_key, tree, ref)
    rescue ArgumentError | IndexError
      nil
    end

    private def resolve(handle : ProjectHirNodeHandle) : SyntaxNode?
      return nil unless handle.class == ProjectHirNodeHandle
      @sources.resolve(handle)
    rescue ArgumentError | IndexError
      nil
    end

    private def unknown(
      reason : ProjectCallableUnknownReason,
      barriers : Array(ProjectHirNodeHandle) = [] of ProjectHirNodeHandle,
    ) : ProjectCallableLookupUnknown
      ProjectCallableLookupUnknown.new(reason, barriers)
    end
  end
end
