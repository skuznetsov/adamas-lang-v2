module AdamasV2
  private class ProjectNominalReplaySourceDeclaration
    getter fact : NominalCapturedSourceDeclarationFact
    getter source_ref : ProjectNominalNodeRef
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter full_source_event_ordinal : Int32
    getter project_full_source_event_ordinal : Int64

    def initialize(
      @fact : NominalCapturedSourceDeclarationFact,
      @source_ref : ProjectNominalNodeRef,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
      @full_source_event_ordinal : Int32,
      @project_full_source_event_ordinal : Int64,
    )
    end
  end

  private class ProjectNominalReplaySourceUnknown
    getter source_ref : ProjectNominalNodeRef
    getter reason : ProjectDeclarationUnknownReason
    getter lexical_owner_ref : ProjectNominalNodeRef?
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64

    def initialize(
      @source_ref : ProjectNominalNodeRef,
      @reason : ProjectDeclarationUnknownReason,
      @lexical_owner_ref : ProjectNominalNodeRef?,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
    )
    end
  end

  private class ProjectNominalReplaySourceCallSite
    getter fact : NominalCapturedCallSiteFact
    getter invocation_ref : ProjectNominalNodeRef
    getter call_ref : ProjectNominalNodeRef
    getter block_ref : ProjectNominalNodeRef?
    @call_child_refs : Array(ProjectNominalNodeRef)
    getter lexical_owner_ref : ProjectNominalNodeRef?
    getter enclosing_callable_ref : ProjectNominalNodeRef?
    getter enclosing_callable_category : ProjectDeclarationCallableOwnerCategory
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64

    def initialize(
      @fact : NominalCapturedCallSiteFact,
      @invocation_ref : ProjectNominalNodeRef,
      @call_ref : ProjectNominalNodeRef,
      @block_ref : ProjectNominalNodeRef?,
      call_child_refs : Array(ProjectNominalNodeRef),
      @lexical_owner_ref : ProjectNominalNodeRef?,
      @enclosing_callable_ref : ProjectNominalNodeRef?,
      @enclosing_callable_category : ProjectDeclarationCallableOwnerCategory,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
    )
      @call_child_refs = call_child_refs.dup
    end

    def call_child_refs : Array(ProjectNominalNodeRef)
      @call_child_refs.dup
    end
  end

  private class ProjectNominalReplayReady
    getter image : NominalRegistrationImage
    getter owner_by_node : Hash(NodeRef, ProjectNominalNodeRef)
    getter fact_by_node : Hash(NodeRef, NominalDeclarationFact)
    getter declaration_ordinals : Hash(NodeRef, Int64)
    getter source_event_ordinals : Hash(NodeRef, Int32)
    getter source_declarations : Array(ProjectNominalReplaySourceDeclaration)
    getter source_unknowns : Array(ProjectNominalReplaySourceUnknown)
    @source_call_sites : Array(ProjectNominalReplaySourceCallSite)

    def initialize(
      @image : NominalRegistrationImage,
      owners : Hash(NodeRef, ProjectNominalNodeRef),
      facts : Hash(NodeRef, NominalDeclarationFact),
      ordinals : Hash(NodeRef, Int64),
      source_ordinals : Hash(NodeRef, Int32),
      source_declarations : Array(ProjectNominalReplaySourceDeclaration),
      source_unknowns : Array(ProjectNominalReplaySourceUnknown),
      source_call_sites : Array(ProjectNominalReplaySourceCallSite),
    )
      @owner_by_node = owners.dup
      @fact_by_node = facts.dup
      @declaration_ordinals = ordinals.dup
      @source_event_ordinals = source_ordinals.dup
      @source_declarations = source_declarations.dup
      @source_unknowns = source_unknowns.dup
      @source_call_sites = source_call_sites.dup
    end

    def source_call_sites : Array(ProjectNominalReplaySourceCallSite)
      @source_call_sites.dup
    end
  end

  private abstract class ProjectNominalReplayResult
  end

  private class ProjectNominalReplayComplete < ProjectNominalReplayResult
    getter replay : ProjectNominalReplayReady

    def initialize(@replay : ProjectNominalReplayReady)
    end
  end

  private class ProjectNominalReplayConflict < ProjectNominalReplayResult
    getter diagnostics : Array(ProjectNominalRegistrationDiagnostic)

    def initialize(diagnostics : Array(ProjectNominalRegistrationDiagnostic))
      @diagnostics = diagnostics.dup
    end
  end

  private class ProjectNominalReplayInvalid < ProjectNominalReplayResult
    getter code : String
    getter message : String

    def initialize(@code : String, @message : String)
    end
  end

  private class ProjectNominalReplayBudgetExceeded < ProjectNominalReplayResult
    getter message : String

    def initialize(@message : String)
    end
  end

  private class ProjectNominalReplayFrame
    getter unit : ProjectNominalValidatedUnit
    property event_index : Int32
    property edge_index : Int32

    def initialize(@unit : ProjectNominalValidatedUnit)
      @event_index = 0
      @edge_index = 0
    end
  end

  # Interleaves each unit's already validated source-order inventory at its
  # authored require events. The shared registration reducer remains the sole
  # implementation of prefix, conflict, and Unknown semantics.
  private class ProjectNominalEventReplay
    def self.replay(input : ProjectNominalValidatedInput, budget : ProjectNominalIndexBudget) : ProjectNominalReplayResult
      return ProjectNominalReplayInvalid.new("EmptyProject", "project replay has no root unit") if input.units_in_replay_order.empty?

      units_by_key = {} of SourceUnitKey => ProjectNominalValidatedUnit
      input.units_in_replay_order.each { |unit| units_by_key[unit.captured.key] = unit }
      root = input.parsed.sources.root
      root_unit = units_by_key[root]?
      return ProjectNominalReplayInvalid.new("RootUnitMissing", "project replay root is absent") unless root_unit

      file_scoped = input.parsed.adamas_modules? && units_by_key.size > 1
      registration = NominalRegistrationReplay.new(file_scoped: file_scoped)
      owners = {} of NodeRef => ProjectNominalNodeRef
      facts = {} of NodeRef => NominalDeclarationFact
      declaration_ordinals = {} of NodeRef => Int64
      source_event_ordinals = {} of NodeRef => Int32
      source_declarations = [] of ProjectNominalReplaySourceDeclaration
      source_unknowns = [] of ProjectNominalReplaySourceUnknown
      source_call_sites = [] of ProjectNominalReplaySourceCallSite
      callable_categories = {} of NodeRef => ProjectDeclarationCallableOwnerCategory
      source_declaration_refs = Set(NodeRef).new
      stack = [ProjectNominalReplayFrame.new(root_unit)]
      visited = Set(SourceUnitKey).new
      visited.add(root)
      project_event_ordinal = 0_i64
      project_full_source_event_ordinal = 0_i64
      project_source_capture_event_ordinal = 0_i64

      until stack.empty?
        frame = stack.last
        events = frame.unit.inventory.source_events
        if frame.event_index >= events.size
          edges = input.edges_by_consumer[frame.unit.captured.key]
          return ProjectNominalReplayInvalid.new("RequireEventCountMismatch", "require events do not match validated edges") unless frame.edge_index == edges.size
          stack.pop
          next
        end

        event = events[frame.event_index]
        frame.event_index += 1
        unless event.source_capture_event_ordinal == frame.event_index - 1
          return ProjectNominalReplayInvalid.new("MalformedCapturedEvent", "unit source-capture ordinals are not contiguous")
        end
        return ProjectNominalReplayBudgetExceeded.new("project source-capture event budget exceeded during replay") if project_source_capture_event_ordinal >= budget.max_nodes
        current_source_capture_ordinal = project_source_capture_event_ordinal
        project_source_capture_event_ordinal += 1_i64
        if call_site = event.call_site
          unit = frame.unit
          local_fact = call_site
          lexical_owner = if local_owner_ref = local_fact.lexical_owner_ref
                            owners[local_owner_ref]?
                          end
          if local_fact.lexical_owner_ref && lexical_owner.nil?
            return ProjectNominalReplayInvalid.new("CallSiteOwnerMissing", "call site lost its earlier lexical owner declaration")
          end
          enclosing_callable = if local_callable_ref = local_fact.enclosing_callable_ref
                                 owners[local_callable_ref]?
                               end
          if local_fact.enclosing_callable_ref && enclosing_callable.nil?
            return ProjectNominalReplayInvalid.new("CallSiteCallableMissing", "call site lost its earlier enclosing callable declaration")
          end
          callable_category = if local_callable_ref = local_fact.enclosing_callable_ref
                                callable_categories[local_callable_ref]?
                              else
                                ProjectDeclarationCallableOwnerCategory::NotCallable
                              end
          if local_fact.enclosing_callable_ref && callable_category.nil?
            return ProjectNominalReplayInvalid.new("CallSiteCallableMissing", "call site enclosing declaration is not a captured callable")
          end
          source_call_sites << ProjectNominalReplaySourceCallSite.new(
            local_fact,
            ProjectNominalNodeRef.new(unit.captured.key, unit.captured.revision, unit.inventory.arena_id, local_fact.invocation_ref),
            ProjectNominalNodeRef.new(unit.captured.key, unit.captured.revision, unit.inventory.arena_id, local_fact.call_ref),
            local_fact.block_ref.try { |ref| ProjectNominalNodeRef.new(unit.captured.key, unit.captured.revision, unit.inventory.arena_id, ref) },
            local_fact.call_child_refs.map { |ref| ProjectNominalNodeRef.new(unit.captured.key, unit.captured.revision, unit.inventory.arena_id, ref) },
            lexical_owner,
            enclosing_callable,
            callable_category || ProjectDeclarationCallableOwnerCategory::Unknown,
            event.source_capture_event_ordinal,
            current_source_capture_ordinal
          )
        end
        if unknown = event.unknown
          unit = frame.unit
          lexical_owner = if local_owner_ref = unknown.lexical_owner_ref
                            owners[local_owner_ref]?
                          end
          if unknown.lexical_owner_ref && lexical_owner.nil?
            return ProjectNominalReplayInvalid.new("UnknownOwnerMissing", "source Unknown lost its earlier lexical owner declaration")
          end
          source_unknowns << ProjectNominalReplaySourceUnknown.new(
            ProjectNominalNodeRef.new(unit.captured.key, unit.captured.revision, unit.inventory.arena_id, unknown.node_ref),
            unknown.reason,
            lexical_owner,
            event.source_capture_event_ordinal,
            current_source_capture_ordinal
          )
        elsif fact = event.declaration
          return ProjectNominalReplayBudgetExceeded.new("project full-source event budget exceeded during replay") if project_full_source_event_ordinal >= budget.max_nodes
          current_full_source_ordinal = project_full_source_event_ordinal
          project_full_source_event_ordinal += 1_i64
          unit = frame.unit
          local_ref = fact.node_ref
          return ProjectNominalReplayInvalid.new("DuplicateDeclarationRef", "a source declaration ref occurs more than once") if source_declaration_refs.includes?(local_ref)
          source_declaration_refs.add(local_ref)
          qualified_ref = ProjectNominalNodeRef.new(
            unit.captured.key,
            unit.captured.revision,
            unit.inventory.arena_id,
            local_ref
          )
          owners[local_ref] = qualified_ref
          source_ordinal = event.full_source_event_ordinal
          return ProjectNominalReplayInvalid.new("MalformedCapturedEvent", "source declaration has no full-source ordinal") unless source_ordinal
          source_declarations << ProjectNominalReplaySourceDeclaration.new(
            fact,
            qualified_ref,
            event.source_capture_event_ordinal,
            current_source_capture_ordinal,
            source_ordinal,
            current_full_source_ordinal
          )

          if fact.declaration_kind.function? || fact.declaration_kind.method?
            callable_categories[local_ref] = fact.callable_owner_category
          end

          if nominal_fact = fact.nominal_fact
            return ProjectNominalReplayBudgetExceeded.new("project event budget exceeded during replay") if project_event_ordinal >= budget.max_events
            current_ordinal = project_event_ordinal
            project_event_ordinal += 1_i64
            legacy_source_ordinal = event.legacy_source_event_ordinal
            return ProjectNominalReplayInvalid.new("MalformedCapturedEvent", "nominal declaration has no legacy source ordinal") unless legacy_source_ordinal
            facts[local_ref] = nominal_fact
            declaration_ordinals[local_ref] = current_ordinal
            source_event_ordinals[local_ref] = legacy_source_ordinal
            registration.feed(nominal_fact, unit.captured.revision, unit.inventory.arena_id, false)
            unless registration.diagnostics.empty?
              return ProjectNominalReplayConflict.new(qualified_diagnostics(registration.diagnostics, owners, facts, registration))
            end
          elsif event.legacy_source_event_ordinal
            return ProjectNominalReplayInvalid.new("MalformedCapturedEvent", "callable declaration unexpectedly carries a legacy ordinal")
          end
        elsif event.require_ref
          return ProjectNominalReplayBudgetExceeded.new("project full-source event budget exceeded during replay") if project_full_source_event_ordinal >= budget.max_nodes
          project_full_source_event_ordinal += 1_i64
          return ProjectNominalReplayBudgetExceeded.new("project event budget exceeded during replay") if project_event_ordinal >= budget.max_events
          project_event_ordinal += 1_i64
          edges = input.edges_by_consumer[frame.unit.captured.key]
          edge = edges[frame.edge_index]?
          return ProjectNominalReplayInvalid.new("RequireEventCountMismatch", "require event has no corresponding resolved edge") unless edge
          frame.edge_index += 1
          local_ref = event.require_ref.not_nil!
          return ProjectNominalReplayInvalid.new("RequireEventSourceMismatch", "require event differs from its edge owner") unless require_event_matches?(frame.unit, local_ref, edge)
          target = edge.target
          return ProjectNominalReplayInvalid.new("RequireTargetMissing", "validated require edge has no target") unless target
          if !visited.includes?(target)
            child = units_by_key[target]?
            return ProjectNominalReplayInvalid.new("RequireTargetMissing", "resolved target is absent from replay units") unless child
            visited.add(target)
            stack << ProjectNominalReplayFrame.new(child)
          end
        elsif event.call_site
          # Call-site-only facts intentionally do not consume the legacy
          # full-source or nominal event ordinals.
        else
          return ProjectNominalReplayInvalid.new("MalformedCapturedEvent", "captured event has no payload")
        end
      end

      replay_result = registration.finish
      unless image = replay_result.image
        return ProjectNominalReplayConflict.new(qualified_diagnostics(replay_result.diagnostics, owners, facts, registration))
      end
      ProjectNominalReplayComplete.new(
        ProjectNominalReplayReady.new(
          image,
          owners,
          facts,
          declaration_ordinals,
          source_event_ordinals,
          source_declarations,
          source_unknowns,
          source_call_sites
        )
      )
    rescue ArgumentError | IndexError | OverflowError
      ProjectNominalReplayInvalid.new("MalformedReplay", "validated project events could not be replayed")
    end

    private def self.require_event_matches?(unit : ProjectNominalValidatedUnit, ref : NodeRef, edge : LocalRequireEdge) : Bool
      return false unless edge.consumer == unit.captured.key && edge.consumer_revision.id == unit.captured.revision.id
      node = unit.tree.resolve(ref)
      node.kind.require? && node.value == edge.literal && node.span == edge.source_range
    end

    private def self.qualified_diagnostics(
      diagnostics : Array(NominalRegistrationDiagnostic),
      owners : Hash(NodeRef, ProjectNominalNodeRef),
      facts : Hash(NodeRef, NominalDeclarationFact),
      registration : NominalRegistrationReplay,
    ) : Array(ProjectNominalRegistrationDiagnostic)
      diagnostics.map do |diagnostic|
        first_local_ref = if diagnostic.code.generic_header_conflict?
                            registration.generic_header_owner_ref(diagnostic.first_source_ref) || diagnostic.first_source_ref
                          else
                            diagnostic.first_source_ref
                          end
        first_ref = owners[first_local_ref]?
        rejected_ref = owners[diagnostic.rejected_source_ref]?
        first_fact = facts[first_local_ref]?
        rejected_fact = facts[diagnostic.rejected_source_ref]?
        unless first_ref && rejected_ref && first_fact && rejected_fact
          raise ArgumentError.new("registration conflict lost its qualified source owner")
        end
        ProjectNominalRegistrationDiagnostic.new(
          diagnostic.code,
          diagnostic.message,
          first_ref,
          rejected_ref,
          first_fact.declaration_span,
          rejected_fact.declaration_span
        )
      end
    end
  end
end
