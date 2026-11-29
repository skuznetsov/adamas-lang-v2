require "./project_declaration_call_site"
require "../frontend/callable_type_formals"

module AdamasV2
  class ProjectDeclarationEvent
    getter declaration : ProjectHirNodeHandle
    getter lexical_owner : ProjectHirNodeHandle?
    getter lexical_owner_namespace : ProjectNominalNamespaceRef
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter full_source_event_ordinal : Int32
    getter project_full_source_event_ordinal : Int64
    getter syntax_kind : SyntaxNodeKind
    getter declaration_kind : ProjectDeclarationKind
    getter callable_owner_category : ProjectDeclarationCallableOwnerCategory
    getter receiver_category : ProjectDeclarationReceiverCategory
    getter span : SourceSpan
    getter name_span : SourceSpan?
    getter visibility : ProjectDeclarationVisibility
    getter name_path : ProjectHirNodeHandle?
    getter signature : ProjectHirNodeHandle?
    getter receiver : ProjectHirNodeHandle?
    getter generic_parameter_list : ProjectHirNodeHandle?
    getter callable_forall_list : ProjectHirNodeHandle?

    @name : String
    @callable_type_formal_refs : Array(ProjectHirNodeHandle)

    def initialize(
      @declaration : ProjectHirNodeHandle,
      @lexical_owner : ProjectHirNodeHandle?,
      @lexical_owner_namespace : ProjectNominalNamespaceRef,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
      @full_source_event_ordinal : Int32,
      @project_full_source_event_ordinal : Int64,
      @syntax_kind : SyntaxNodeKind,
      @declaration_kind : ProjectDeclarationKind,
      @callable_owner_category : ProjectDeclarationCallableOwnerCategory,
      @receiver_category : ProjectDeclarationReceiverCategory,
      name : String,
      @span : SourceSpan,
      @name_span : SourceSpan?,
      @visibility : ProjectDeclarationVisibility,
      @name_path : ProjectHirNodeHandle?,
      @signature : ProjectHirNodeHandle?,
      @receiver : ProjectHirNodeHandle?,
      @generic_parameter_list : ProjectHirNodeHandle?,
      @callable_forall_list : ProjectHirNodeHandle?,
      callable_type_formal_refs : Array(ProjectHirNodeHandle) = [] of ProjectHirNodeHandle,
    )
      raise ArgumentError.new("declaration inventory name must be nonempty") if name.empty?
      @name = String.new(name.to_slice)
      @callable_type_formal_refs = callable_type_formal_refs.dup
    end

    def name : String
      String.new(@name.to_slice)
    end

    def source_ref : ProjectNominalNodeRef
      @declaration.source_ref
    end

    # Source-owned binders in authored order. Crystal's trailing forall list
    # and Adamas's inline parameter markers share this projection.
    def callable_type_formal_refs : Array(ProjectHirNodeHandle)
      @callable_type_formal_refs.dup
    end

    def generic_callable? : Bool
      !@callable_forall_list.nil? || !@callable_type_formal_refs.empty?
    end
  end

  class ProjectDeclarationUnknown
    getter node : ProjectHirNodeHandle
    getter lexical_owner : ProjectHirNodeHandle?
    getter lexical_owner_namespace : ProjectNominalNamespaceRef
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter reason : ProjectDeclarationUnknownReason

    def initialize(
      @node : ProjectHirNodeHandle,
      @lexical_owner : ProjectHirNodeHandle?,
      @lexical_owner_namespace : ProjectNominalNamespaceRef,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
      @reason : ProjectDeclarationUnknownReason,
    )
    end
  end

  # An immutable source-fact projection owned by one successful HIR snapshot.
  # It deliberately makes no name-resolution, overload, generic-binding, or
  # body-inference claim.
  class ProjectDeclarationInventory
    @events : Array(ProjectDeclarationEvent)
    @unknowns : Array(ProjectDeclarationUnknown)
    @call_sites : Array(ProjectDeclarationCallSite)
    @coverage_state : ProjectDeclarationCoverageState

    private def initialize(
      events : Array(ProjectDeclarationEvent),
      unknowns : Array(ProjectDeclarationUnknown),
      call_sites : Array(ProjectDeclarationCallSite),
      @coverage_state : ProjectDeclarationCoverageState,
    )
      @events = events.dup
      @unknowns = unknowns.dup
      @call_sites = call_sites.dup
      raise ArgumentError.new("complete declaration inventory cannot contain Unknown barriers") if @coverage_state.complete? && !@unknowns.empty?
      raise ArgumentError.new("partial declaration inventory requires an Unknown barrier") if @coverage_state.partial? && @unknowns.empty?
    end

    def self.from_snapshot(sources : ProjectHirSourceSnapshot) : ProjectDeclarationInventory
      raise ArgumentError.new("declaration inventory requires an exact successful HIR snapshot") unless sources.class == ProjectHirSourceSnapshot

      nominal = sources.nominal_index
      events = nominal.source_declaration_events.map do |source_event|
        declaration = sources.handle(source_event.source_ref)
        lexical_owner = source_event.lexical_owner_ref.try { |ref| sources.handle(ref) }
        name_path = source_event.name_path_ref.try { |ref| sources.handle(ref) }
        signature = source_event.signature_ref.try { |ref| sources.handle(ref) }
        receiver = source_event.receiver_ref.try { |ref| sources.handle(ref) }
        generic_parameter_list = source_event.generic_parameter_list_ref.try { |ref| sources.handle(ref) }
        callable_forall_list = source_event.callable_forall_list_ref.try { |ref| sources.handle(ref) }
        callable_type_formal_refs = if signature
                                      tree = sources.tree_for(signature.not_nil!.source_ref.unit_key)
                                      signature_node = sources.resolve(signature.not_nil!)
                                      CallableTypeFormals.refs(tree, signature_node).map do |ref|
                                        sources.handle(signature.not_nil!.source_ref.unit_key, tree, ref)
                                      end
                                    else
                                      [] of ProjectHirNodeHandle
                                    end
        ProjectDeclarationEvent.new(
          declaration,
          lexical_owner,
          source_event.lexical_owner_namespace_ref,
          source_event.source_capture_event_ordinal,
          source_event.project_source_capture_event_ordinal,
          source_event.full_source_event_ordinal,
          source_event.project_full_source_event_ordinal,
          source_event.syntax_kind,
          source_event.declaration_kind,
          source_event.callable_owner_category,
          source_event.receiver_category,
          source_event.name,
          source_event.span,
          source_event.name_span,
          source_event.visibility,
          name_path,
          signature,
          receiver,
          generic_parameter_list,
          callable_forall_list,
          callable_type_formal_refs
        )
      end
      unknowns = nominal.source_declaration_unknowns.map do |source_unknown|
        lexical_owner = source_unknown.lexical_owner_ref.try { |ref| sources.handle(ref) }
        ProjectDeclarationUnknown.new(
          sources.handle(source_unknown.source_ref),
          lexical_owner,
          source_unknown.lexical_owner_namespace_ref,
          source_unknown.source_capture_event_ordinal,
          source_unknown.project_source_capture_event_ordinal,
          source_unknown.reason
        )
      end
      call_sites = nominal.source_call_sites.map do |source_call_site|
        ProjectDeclarationCallSite.new(
          sources.handle(source_call_site.invocation_ref),
          sources.handle(source_call_site.call_ref),
          source_call_site.block_ref.try { |ref| sources.handle(ref) },
          source_call_site.call_child_refs.map { |ref| sources.handle(ref) },
          source_call_site.lexical_owner_ref.try { |ref| sources.handle(ref) },
          source_call_site.lexical_owner_namespace_ref,
          source_call_site.enclosing_callable_ref.try { |ref| sources.handle(ref) },
          source_call_site.enclosing_callable_category,
          source_call_site.invocation_kind,
          source_call_site.call_form,
          source_call_site.name,
          source_call_site.scope,
          source_call_site.span,
          source_call_site.call_span,
          source_call_site.name_span,
          source_call_site.source_capture_event_ordinal,
          source_call_site.project_source_capture_event_ordinal,
          source_call_site.hook_barrier_ref.try { |ref| sources.handle(ref) },
          source_call_site.hook_barrier_reason
        )
      end
      new(events, unknowns, call_sites, nominal.source_declaration_coverage_state)
    end

    def events : Array(ProjectDeclarationEvent)
      @events.dup
    end

    def unknowns : Array(ProjectDeclarationUnknown)
      @unknowns.dup
    end

    def call_sites : Array(ProjectDeclarationCallSite)
      @call_sites.dup
    end

    def coverage_state : ProjectDeclarationCoverageState
      @coverage_state
    end
  end
end
