require "./project_hir/project_hir_private_generic_signature"

module AdamasV2
  # Exact overload candidates use the immutable declaration inventory.
  # The index separately inspects private declarations in the same snapshot
  # before lookup. Neither step infers the types of call expressions.
  private class ProjectCallableCandidate
    getter event : ProjectDeclarationEvent
    getter argument_types : Array(ProjectCallableScalarType)
    getter result_type : ProjectCallableScalarType?

    def initialize(
      @event : ProjectDeclarationEvent,
      argument_types : Array(ProjectCallableScalarType),
      @result_type : ProjectCallableScalarType?,
    )
      @argument_types = argument_types.dup
    end
  end

  class ProjectCallableIndex
    getter sources : ProjectHirSourceSnapshot
    getter inventory : ProjectDeclarationInventory

    @private_signatures : Hash(ProjectNominalNodeRef, ProjectHirPrivateGenericSignature::Result)
    @methods_by_name : Hash(String, Array(ProjectDeclarationEvent))
    @events_by_name : Hash(String, Array(ProjectDeclarationEvent))
    @events_by_source_ref : Hash(ProjectNominalNodeRef, ProjectDeclarationEvent)
    @call_sites_by_invocation_ref : Hash(ProjectNominalNodeRef, Array(ProjectDeclarationCallSite))
    @call_sites_by_call_ref : Hash(ProjectNominalNodeRef, Array(ProjectDeclarationCallSite))

    private def initialize(@sources : ProjectHirSourceSnapshot, @inventory : ProjectDeclarationInventory)
      raise ArgumentError.new("callable index requires an exact successful HIR snapshot") unless @sources.class == ProjectHirSourceSnapshot
      raise ArgumentError.new("callable index requires the source snapshot's declaration inventory") unless @inventory.class == ProjectDeclarationInventory
      @methods_by_name = {} of String => Array(ProjectDeclarationEvent)
      @events_by_name = {} of String => Array(ProjectDeclarationEvent)
      @events_by_source_ref = {} of ProjectNominalNodeRef => ProjectDeclarationEvent
      @call_sites_by_invocation_ref = {} of ProjectNominalNodeRef => Array(ProjectDeclarationCallSite)
      @call_sites_by_call_ref = {} of ProjectNominalNodeRef => Array(ProjectDeclarationCallSite)
      @inventory.events.each do |event|
        name = event.name
        if named_events = @events_by_name[name]?
          named_events << event
        else
          @events_by_name[name] = [event]
        end
        @events_by_source_ref[event.source_ref] = event
        if event.declaration_kind.method?
          if methods = @methods_by_name[name]?
            methods << event
          else
            @methods_by_name[name] = [event]
          end
        end
      end
      @private_signatures = ProjectHirPrivateGenericSignature.capture(@sources, @events_by_source_ref)
      @inventory.call_sites.each do |site|
        ref = site.invocation.source_ref
        if sites = @call_sites_by_invocation_ref[ref]?
          sites << site
        else
          @call_sites_by_invocation_ref[ref] = [site]
        end

        call_ref = site.call.source_ref
        if sites = @call_sites_by_call_ref[call_ref]?
          sites << site
        else
          @call_sites_by_call_ref[call_ref] = [site]
        end
      end
    end

    def self.from_snapshot(sources : ProjectHirSourceSnapshot) : ProjectCallableIndex
      raise ArgumentError.new("callable index requires an exact successful HIR snapshot") unless sources.class == ProjectHirSourceSnapshot
      new(sources, ProjectDeclarationInventory.from_snapshot(sources))
    end

    def private_signature(event : ProjectDeclarationEvent) : ProjectHirPrivateGenericSignature::Result?
      @private_signatures[event.source_ref]? if declaration_event(event.source_ref).try(&.same?(event))
    end

    # Same conservative family as the provisional candidate catalog.
    def unique_callable?(event : ProjectDeclarationEvent) : Bool
      return false unless declaration_event(event.source_ref).try(&.same?(event))
      return false unless event.declaration_kind.method? || event.declaration_kind.function?
      @events_by_name[event.name].count { |e| e.declaration_kind.method? || e.declaration_kind.function? } == 1
    end

    # A source reference includes its capture identity and source unit.
    def declaration_event(ref : ProjectNominalNodeRef) : ProjectDeclarationEvent?
      @events_by_source_ref[ref]?
    end

    # Confirms that a site is the exact object issued by this inventory. The
    # source-ref bucket avoids scanning the full captured project on each call.
    def owns_call_site?(site : ProjectDeclarationCallSite) : Bool
      return false unless site.class == ProjectDeclarationCallSite
      candidates = @call_sites_by_invocation_ref[site.invocation.source_ref]?
      candidates.try(&.any? { |candidate| candidate.same?(site) }) || false
    end

    # Returns the single inventory-issued fact whose raw call is this exact
    # snapshot-owned handle. CallWithBlock wrappers remain distinguishable by
    # their invocation handle; ambiguous raw-call projections are refused.
    def call_site_for_call(call : ProjectHirNodeHandle) : ProjectDeclarationCallSite?
      return nil unless call.class == ProjectHirNodeHandle
      @sources.resolve(call)
      candidates = @call_sites_by_call_ref[call.source_ref]?
      return nil unless candidates && candidates.not_nil!.size == 1
      site = candidates.not_nil!.first
      return nil unless owns_call_site?(site) && site.call.source_ref == call.source_ref
      site
    rescue ArgumentError | IndexError
      nil
    end

    # A diagnostic query for a bare call. It uses the same lexical context and
    # builtin type facts as explicit graph lookup without selecting a target.
    def zero_argument_root_function?(site : ProjectDeclarationCallSite) : Bool
      return false if @sources.adamas_modules?
      return false unless issued_call_site?(site) && site.invocation_kind.call? &&
                          site.call_form.try(&.implicit?) && site.block.nil? && site.call_children.empty?
      name = site.name
      return false unless name && root_function_call_context?(site, name)

      root_namespace = @sources.nominal_index.root_namespace_ref
      events = named_root_events(name, root_namespace)
      return false unless events && events.size == 1
      event = events.first
      return false unless root_callable_event?(event, root_namespace)
      definition = resolve(event.declaration)
      return false unless definition && !definition.is_abstract && !definition.path_is_absolute

      candidate = candidate_for_root_callable(event)
      return false unless candidate
      candidate.argument_types.empty? && !candidate.result_type.nil?
    end

    # `argument_types` are demand inputs supplied by the caller. This first
    # profile verifies that their count matches the source call shape, but does
    # not claim to infer those types from argument expressions.
    def lookup(call : ProjectHirNodeHandle, argument_types : Array(ProjectCallableScalarType)) : ProjectCallableLookupResult
      call_node = resolve(call)
      return ProjectCallableLookupInvalidReference.new(ProjectCallableInvalidReferenceReason::ForeignOrStaleCallHandle) unless call_node
      return unknown(ProjectCallableUnknownReason::UnsupportedOwnerProfile) if @sources.adamas_modules?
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
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) unless event.generic_parameter_list.nil? && !event.generic_callable?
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

    # Batch callers authenticate the exact inventory-issued site separately,
    # then use this declaration-only query without the legacy single-hook
    # barrier restriction. The batch session reconciles all barriers together.
    def lookup_for_batch(site : ProjectDeclarationCallSite, argument_types : Array(ProjectCallableScalarType)) : ProjectCallableLookupResult
      return ProjectCallableLookupInvalidReference.new(ProjectCallableInvalidReferenceReason::ForeignOrStaleCallHandle) unless issued_call_site?(site)
      # This index shares a root namespace across Crystal units. Only the
      # file-scoped scalar resolver may select an Adamas module target.
      return unknown(ProjectCallableUnknownReason::UnsupportedOwnerProfile) if @sources.adamas_modules?
      call_node = resolve(site.call)
      return ProjectCallableLookupInvalidReference.new(ProjectCallableInvalidReferenceReason::ForeignOrStaleCallHandle) unless call_node
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless valid_batch_call_site?(site, call_node.not_nil!)
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless argument_types.size == batch_argument_count(site, call_node.not_nil!)

      name = site.name
      return unknown(ProjectCallableUnknownReason::MissingMethodNameWitness) unless name && !name.not_nil!.empty?

      case site.call_form
      when CallForm::ParenthesizedDirect
        lookup_root_function_for_batch(site, name.not_nil!, argument_types)
      when CallForm::ReceiverParenthesized
        lookup_lexical_method_for_batch(site, call_node.not_nil!, name.not_nil!, argument_types)
      else
        unknown(ProjectCallableUnknownReason::UnsupportedCallShape)
      end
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
      # change formal mapping, a block argument is not positional, and a splat
      # changes arity; all are outside this exact profile.
      node.children.skip(1).all? do |argument_ref|
        argument = tree.resolve(argument_ref)
        !argument.kind.named_argument? && !argument.kind.block_argument? &&
          !argument.kind.call_argument_splat?
      end
    rescue ArgumentError | IndexError
      false
    end

    private def valid_batch_call_site?(site : ProjectDeclarationCallSite, call_node : SyntaxNode) : Bool
      return false unless site.invocation_kind.call? && site.block.nil?
      return false unless call_node.kind.call? && call_node.call_form == site.call_form
      return false unless call_node.name == site.name && call_node.name && !call_node.name.not_nil!.empty?
      return false unless site.call_form.try(&.parenthesized_direct?) || site.call_form.try(&.receiver_parenthesized?)

      children = call_node.children
      facts = site.call_children
      return false unless children.size == facts.size
      tree = @sources.tree_for(site.call.source_ref.unit_key)
      return false unless children.each_with_index.all? do |child_ref, index|
                            fact = facts[index]
                            fact.source_ref.unit_key == site.call.source_ref.unit_key &&
                            fact.source_ref.source_revision.id == site.call.source_ref.source_revision.id &&
                            fact.source_ref.arena_id == tree.arena_id &&
                            fact.source_ref.node_ref == child_ref &&
                            resolve(fact) != nil
                          end

      argument_facts = if site.call_form.try(&.parenthesized_direct?)
                         facts
                       else
                         facts.skip(1)
                       end
      argument_facts.all? do |fact|
        argument = resolve(fact)
        argument && !argument.not_nil!.kind.named_argument? && !argument.not_nil!.kind.block_argument? &&
          !argument.not_nil!.kind.call_argument_splat?
      end
    rescue ArgumentError | IndexError
      false
    end

    private def issued_call_site?(site : ProjectDeclarationCallSite) : Bool
      owns_call_site?(site)
    end

    private def batch_argument_count(site : ProjectDeclarationCallSite, call_node : SyntaxNode) : Int32
      if site.call_form.try(&.parenthesized_direct?)
        call_node.children.size
      elsif site.call_form.try(&.receiver_parenthesized?)
        call_node.children.size - 1
      else
        -1
      end
    end

    private def lookup_root_function_for_batch(
      site : ProjectDeclarationCallSite,
      name : String,
      argument_types : Array(ProjectCallableScalarType),
    ) : ProjectCallableLookupResult
      root_namespace = @sources.nominal_index.root_namespace_ref
      return unknown(ProjectCallableUnknownReason::UnsupportedOwnerProfile) unless root_function_call_context?(site, name)

      root_named_events = named_root_events(name, root_namespace)
      return unknown(ProjectCallableUnknownReason::MissingMethodNameWitness) unless root_named_events && !root_named_events.empty?

      candidates = [] of ProjectCallableCandidate
      root_named_events.each do |event|
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) unless root_callable_event?(event, root_namespace)
        candidate = candidate_for_root_callable(event)
        return unknown(ProjectCallableUnknownReason::UnsupportedTypeIdentity) unless candidate
        candidates << candidate.not_nil!
      end

      resolve_candidate_set(root_namespace, name, candidates, argument_types)
    end

    private def named_root_events(name : String, root_namespace : ProjectNominalNamespaceRef) : Array(ProjectDeclarationEvent)?
      @events_by_name[name]?.try &.select do |event|
        event.lexical_owner.nil? && event.lexical_owner_namespace.id == root_namespace.id
      end
    end

    # The selected declaration remains a root FunctionDef. A call made from a
    # certified direct-root self method is admitted only when that lexical owner
    # has no same-name method that could win before a root function.
    private def root_function_call_context?(site : ProjectDeclarationCallSite, name : String) : Bool
      root_namespace = @sources.nominal_index.root_namespace_ref
      unless owner = site.lexical_owner
        return false unless site.lexical_owner_namespace.id == root_namespace.id
        if callable = site.enclosing_callable
          return false unless site.enclosing_callable_category.root?
          event = @events_by_source_ref[callable.source_ref]?
          return false unless event && root_callable_event?(event.not_nil!, root_namespace)
        else
          return false unless site.enclosing_callable_category.not_callable?
        end
        return true
      end

      return false unless site.enclosing_callable_category.nominal?
      return false unless owner.source_ref.unit_key == site.call.source_ref.unit_key
      owner_slot = @sources.nominal_index.slot_for_declaration(owner.source_ref)
      return false unless owner_slot && graph_class_slot?(owner_slot.not_nil!) &&
                          owner_slot.not_nil!.namespace_ref.id == site.lexical_owner_namespace.id
      return false if owner_slot.not_nil!.parent_slot_id == 0_i64 && OwnerContextProfile.collides_with_root?(owner_slot.not_nil!.name)
      return false unless graph_class_contributions?(owner_slot.not_nil!)

      callable = site.enclosing_callable
      return false unless callable
      event = @events_by_source_ref[callable.not_nil!.source_ref]?
      return false unless event && event.not_nil!.callable_owner_category.nominal? &&
                          event.not_nil!.declaration_kind.method? && event.not_nil!.syntax_kind.method_def? &&
                          event.not_nil!.receiver_category.explicit_self? && event.not_nil!.visibility.public? &&
                          event.not_nil!.generic_parameter_list.nil? && !event.not_nil!.generic_callable? &&
                          event.not_nil!.lexical_owner.try(&.source_ref) == owner.source_ref &&
                          event.not_nil!.callable_owner_category == site.enclosing_callable_category &&
                          direct_method_member?(event.not_nil!, owner_slot.not_nil!)

      named_methods = @methods_by_name[name]?
      return false if named_methods.try(&.any? do |candidate|
                        @sources.nominal_index.slot_for_namespace(candidate.lexical_owner_namespace).try(&.id) == owner_slot.not_nil!.id
                      end) == true
      true
    rescue ArgumentError | IndexError
      false
    end

    private def lookup_lexical_method_for_batch(
      site : ProjectDeclarationCallSite,
      call_node : SyntaxNode,
      name : String,
      argument_types : Array(ProjectCallableScalarType),
    ) : ProjectCallableLookupResult
      receiver_ref = call_node.children.first?
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless receiver_ref
      tree = @sources.tree_for(site.call.source_ref.unit_key)
      receiver = child_handle(site.call, tree, receiver_ref.not_nil!)
      return unknown(ProjectCallableUnknownReason::UnsupportedCallShape) unless receiver
      owner_slot = resolve_graph_class_owner(receiver.not_nil!, site.lexical_owner_namespace)
      return unknown(ProjectCallableUnknownReason::UnsupportedOwnerProfile) unless owner_slot

      named_methods = @methods_by_name[name]?
      return unknown(ProjectCallableUnknownReason::MissingMethodNameWitness) unless named_methods
      owner_methods = named_methods.not_nil!.select do |event|
        namespace = @sources.nominal_index.slot_for_namespace(event.lexical_owner_namespace)
        namespace && namespace.not_nil!.id == owner_slot.not_nil!.id
      end
      return unknown(ProjectCallableUnknownReason::MissingMethodNameWitness) if owner_methods.empty?

      explicit_self = owner_methods.select do |event|
        event.callable_owner_category.nominal? && event.receiver_category.explicit_self?
      end
      return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) if explicit_self.empty? || explicit_self.size != owner_methods.size

      candidates = [] of ProjectCallableCandidate
      explicit_self.each do |event|
        return unknown(ProjectCallableUnknownReason::UnsupportedCandidate) unless event.visibility.public? &&
                                                                                  event.generic_parameter_list.nil? && !event.generic_callable? &&
                                                                                  direct_method_member?(event, owner_slot.not_nil!)
        candidate = candidate_for(event)
        return unknown(ProjectCallableUnknownReason::UnsupportedTypeIdentity) unless candidate
        candidates << candidate.not_nil!
      end

      resolve_candidate_set(owner_slot.not_nil!.namespace_ref, name, candidates, argument_types)
    end

    private def resolve_candidate_set(
      owner_namespace : ProjectNominalNamespaceRef,
      name : String,
      candidates : Array(ProjectCallableCandidate),
      argument_types : Array(ProjectCallableScalarType),
    ) : ProjectCallableLookupResult
      matching = candidates.select { |candidate| candidate.argument_types == argument_types }
      return ProjectCallableLookupAbsent.new(owner_namespace, name, candidates.size) if matching.empty?

      winner = matching.first.not_nil!
      matching.each do |candidate|
        if candidate.event.project_source_capture_event_ordinal > winner.event.project_source_capture_event_ordinal
          winner = candidate
        end
      end
      ProjectCallableLookupFound.new(
        winner.event.declaration,
        winner.event.signature.not_nil!,
        owner_namespace,
        argument_types,
        winner.result_type,
        winner.event.source_capture_event_ordinal,
        winner.event.project_source_capture_event_ordinal
      )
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

    private def resolve_graph_class_owner(
      receiver : ProjectHirNodeHandle,
      lexical_namespace : ProjectNominalNamespaceRef,
    ) : ProjectNominalSlotView?
      receiver_node = resolve(receiver)
      return nil unless receiver_node && receiver_node.not_nil!.kind.path?
      path_result = @sources.nominal_index.query_lexical_nominal_path(
        receiver.source_ref,
        lexical_namespace
      )
      return nil unless path_result.is_a?(ProjectNominalPathFound)
      slot = path_result.as(ProjectNominalPathFound).slot
      return nil unless graph_class_slot?(slot) && graph_class_contributions?(slot)
      slot
    rescue ArgumentError | IndexError
      nil
    end

    private def graph_class_slot?(slot : ProjectNominalSlotView) : Bool
      return false unless slot.kind.class? && !slot.is_abstract && slot.generic_header.nil?
      parent = @sources.nominal_index.parent_slot(slot)
      return false unless parent
      current = parent.not_nil!
      loop do
        return true if current.kind.root?
        return false unless current.kind.module? && current.generic_header.nil? && graph_module_contributions?(current)
        next_parent = @sources.nominal_index.parent_slot(current)
        return false unless next_parent
        current = next_parent.not_nil!
      end
    rescue ArgumentError | IndexError
      false
    end

    private def graph_class_contributions?(slot : ProjectNominalSlotView) : Bool
      contributions = slot.contributions
      return false if contributions.empty?
      parent = @sources.nominal_index.parent_slot(slot)
      return false unless parent
      contributions.all? do |contribution|
        event = @events_by_source_ref[contribution.declaration_ref]?
        next false unless event
        source_event = event.not_nil!
        next false unless source_event.declaration_kind.class? && source_event.syntax_kind.class_def?
        next false unless source_event.name == slot.name && source_event.visibility.public?
        next false unless source_event.generic_parameter_list.nil?
        next false unless source_event.lexical_owner_namespace.id == parent.not_nil!.id
        next false unless @sources.nominal_index.slot_for_declaration(contribution.declaration_ref).try(&.id) == slot.id
        name_path = source_event.name_path
        next false unless name_path && name_path.not_nil!.source_ref == contribution.name_path_ref && simple_relative_nominal_header?(name_path.not_nil!)
        declaration = resolve(source_event.declaration)
        next false unless declaration && declaration.not_nil!.kind.class_def? && !declaration.not_nil!.is_struct && !declaration.not_nil!.is_abstract
        children = declaration.not_nil!.children
        next false unless children.size == 2 && children.first == contribution.name_path_ref.node_ref
        tree = @sources.tree_for(contribution.declaration_ref.unit_key)
        body = tree.resolve(children.last)
        next false unless body.kind.nominal_body?
        path_result = @sources.nominal_index.query_lexical_nominal_path(
          name_path.not_nil!.source_ref,
          source_event.lexical_owner_namespace
        )
        path_result.is_a?(ProjectNominalPathFound) && path_result.as(ProjectNominalPathFound).slot.id == slot.id
      end
    rescue ArgumentError | IndexError
      false
    end

    private def graph_module_contributions?(slot : ProjectNominalSlotView) : Bool
      contributions = slot.contributions
      return false if contributions.empty?
      parent = @sources.nominal_index.parent_slot(slot)
      return false unless parent
      contributions.all? do |contribution|
        event = @events_by_source_ref[contribution.declaration_ref]?
        next false unless event
        source_event = event.not_nil!
        next false unless source_event.declaration_kind.module? && source_event.syntax_kind.module_def?
        next false unless source_event.name == slot.name && source_event.visibility.public?
        next false unless source_event.generic_parameter_list.nil?
        next false unless source_event.lexical_owner_namespace.id == parent.not_nil!.id
        next false unless @sources.nominal_index.slot_for_declaration(contribution.declaration_ref).try(&.id) == slot.id
        name_path = source_event.name_path
        next false unless name_path && name_path.not_nil!.source_ref == contribution.name_path_ref && simple_relative_nominal_header?(name_path.not_nil!)
        declaration = resolve(source_event.declaration)
        next false unless declaration && declaration.not_nil!.kind.module_def?
        children = declaration.not_nil!.children
        next false unless children.size == 2 && children.first == contribution.name_path_ref.node_ref
        tree = @sources.tree_for(contribution.declaration_ref.unit_key)
        next false unless tree.resolve(children.last).kind.nominal_body?
        path_result = @sources.nominal_index.query_lexical_nominal_path(
          name_path.not_nil!.source_ref,
          source_event.lexical_owner_namespace
        )
        path_result.is_a?(ProjectNominalPathFound) && path_result.as(ProjectNominalPathFound).slot.id == slot.id
      end
    rescue ArgumentError | IndexError
      false
    end

    private def simple_relative_nominal_header?(handle : ProjectHirNodeHandle) : Bool
      node = resolve(handle)
      return false unless node && node.not_nil!.kind.path? && !node.not_nil!.path_is_absolute
      return false unless node.not_nil!.children.size == 1
      segment = @sources.tree_for(handle.source_ref.unit_key).resolve(node.not_nil!.children.first)
      segment.kind.path_segment? && segment.name != nil && !segment.name.not_nil!.empty?
    rescue ArgumentError | IndexError
      false
    end

    private def direct_root_class_contributions?(slot : ProjectNominalSlotView) : Bool
      contributions = slot.contributions
      return false if contributions.empty?
      root_namespace = @sources.nominal_index.root_namespace_ref
      contributions.all? do |contribution|
        event = @events_by_source_ref[contribution.declaration_ref]?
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

      owner_event = @events_by_source_ref[owner_handle.not_nil!.source_ref]?
      return false unless owner_event
      owner_event = owner_event.not_nil!
      return false unless owner_event.declaration.source_ref == owner_handle.not_nil!.source_ref
      return false unless owner_event.declaration_kind.class? && owner_event.syntax_kind.class_def?
      return false unless owner_event.name == owner_slot.name && owner_event.visibility.public?
      return false unless owner_event.generic_parameter_list.nil?
      return false unless graph_class_contributions?(owner_slot)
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

      signature_children = signature.not_nil!.children.dup
      result_ref = if signature_children.last?.try { |ref| !tree.resolve(ref).kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::MethodSplatParameter) }
                     signature_children.pop
                   else
                     nil
                   end
      result_type = result_ref.try do |ref|
        result_handle = child_handle(signature_handle.not_nil!, tree, ref)
        return nil unless result_handle
        scalar_type_for_absolute_path(result_handle.not_nil!) || return nil
      end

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

      ProjectCallableCandidate.new(event, parameter_types, result_type)
    end

    private def root_callable_event?(event : ProjectDeclarationEvent, root_namespace : ProjectNominalNamespaceRef) : Bool
      return false unless event.callable_owner_category.root? && event.lexical_owner.nil? &&
                          event.lexical_owner_namespace.id == root_namespace.id && event.visibility.public? &&
                          event.generic_parameter_list.nil? && !event.generic_callable?
      (event.declaration_kind.function? && event.syntax_kind.function_def? && event.receiver_category.none?) ||
        (event.declaration_kind.method? && event.syntax_kind.method_def? && event.receiver_category.none?)
    end

    private def candidate_for_root_callable(event : ProjectDeclarationEvent) : ProjectCallableCandidate?
      definition = resolve(event.declaration)
      signature_handle = event.signature
      return nil unless definition && signature_handle
      signature = resolve(signature_handle.not_nil!)
      return nil unless signature
      tree = @sources.tree_for(event.declaration.source_ref.unit_key)
      definition_node = definition.not_nil!
      signature_node = signature.not_nil!
      is_function = definition_node.kind.function_def? && event.declaration_kind.function? && definition_node.children.size == 2
      is_root_method = definition_node.kind.method_def? && event.declaration_kind.method? && definition_node.children.size == 2
      return nil unless is_function || is_root_method
      signature_kind = is_function ? signature_node.kind.function_signature? : signature_node.kind.method_signature?
      body = tree.resolve(definition_node.children.last)
      body_kind = is_function ? body.kind.function_body? : body.kind.method_body?
      return nil unless signature_kind && body_kind && signature_handle.not_nil!.source_ref.node_ref == definition_node.children.first

      signature_children = signature_node.children.dup
      parameter_kind = is_function ? SyntaxNodeKind::Parameter : SyntaxNodeKind::MethodParameter
      has_result = signature_children.last?.try { |ref| !tree.resolve(ref).kind.in?(SyntaxNodeKind::Parameter, SyntaxNodeKind::MethodParameter,
        SyntaxNodeKind::MethodSplatParameter) } || false
      result_ref = has_result ? signature_children.pop : nil
      return nil if is_function && result_ref.nil?
      result_type = result_ref.try do |ref|
        handle = child_handle(signature_handle.not_nil!, tree, ref)
        return nil unless handle
        scalar_type_for_absolute_path(handle.not_nil!) || return nil
      end

      parameter_types = [] of ProjectCallableScalarType
      signature_children.each do |parameter_ref|
        parameter_handle = child_handle(signature_handle.not_nil!, tree, parameter_ref)
        return nil unless parameter_handle
        parameter = resolve(parameter_handle.not_nil!)
        return nil unless parameter && parameter.not_nil!.kind == parameter_kind
        return nil unless parameter.not_nil!.name && !parameter.not_nil!.name.not_nil!.empty?
        return nil unless parameter.not_nil!.external_parameter_name.nil?
        type_refs = parameter.not_nil!.children
        return nil unless type_refs.size == 1
        type_handle = child_handle(parameter_handle.not_nil!, tree, type_refs.first)
        return nil unless type_handle
        parameter_type = scalar_type_for_absolute_path(type_handle.not_nil!)
        return nil unless parameter_type
        parameter_types << parameter_type.not_nil!
      end
      ProjectCallableCandidate.new(event, parameter_types, result_type)
    rescue ArgumentError | IndexError
      nil
    end

    private def scalar_type_for_absolute_path(handle : ProjectHirNodeHandle) : ProjectCallableScalarType?
      name = simple_path_name(handle, absolute: true)
      return nil unless name
      name = name.not_nil!
      return nil unless {"Int32", "Bool"}.includes?(name)

      root_namespace = @sources.nominal_index.root_namespace_ref
      # The native profile supplies a bounded builtin registration only after
      # the captured project proves that no root declaration shadows it.
      return nil if @events_by_name[name]?.try(&.any? do |event|
                      event.lexical_owner_namespace.id == root_namespace.id
                    end) == true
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
