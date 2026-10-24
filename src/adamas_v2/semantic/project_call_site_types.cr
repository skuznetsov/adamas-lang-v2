module AdamasV2
  enum ProjectDeclarationCallSiteInvocationKind
    Call
    CallWithBlock
  end

  # This records only the collector's syntactic traversal lane. It does not
  # classify a call as runtime code or as a macro/hook.
  enum ProjectDeclarationCallSiteScope
    DeclarationScope
    NonDeclarationScan
  end

  # Walk-local syntax facts. This intentionally lives outside the event
  # producer so the collector only decides when to emit a fact.
  private class NominalCapturedCallSiteFact
    getter invocation_ref : NodeRef
    getter call_ref : NodeRef
    getter block_ref : NodeRef?
    getter lexical_owner_ref : NodeRef?
    getter enclosing_callable_ref : NodeRef?
    getter invocation_kind : ProjectDeclarationCallSiteInvocationKind
    getter call_form : CallForm?
    getter scope : ProjectDeclarationCallSiteScope
    getter span : SourceSpan
    getter call_span : SourceSpan
    getter name_span : SourceSpan?
    getter hook_barrier_ref : NodeRef?
    getter hook_barrier_reason : ProjectDeclarationUnknownReason?
    @call_child_refs : Array(NodeRef)
    @name : String?

    def initialize(
      @invocation_ref : NodeRef,
      @call_ref : NodeRef,
      @block_ref : NodeRef?,
      call_child_refs : Array(NodeRef),
      @lexical_owner_ref : NodeRef?,
      @enclosing_callable_ref : NodeRef?,
      @invocation_kind : ProjectDeclarationCallSiteInvocationKind,
      @call_form : CallForm?,
      name : String?,
      @scope : ProjectDeclarationCallSiteScope,
      @span : SourceSpan,
      @call_span : SourceSpan,
      @name_span : SourceSpan?,
      @hook_barrier_ref : NodeRef?,
      @hook_barrier_reason : ProjectDeclarationUnknownReason?,
    )
      if @invocation_kind.call?
        raise ArgumentError.new("plain call-site invocation must be its call node") unless @invocation_ref == @call_ref
        raise ArgumentError.new("plain call-site invocation cannot carry a block") if @block_ref
      else
        raise ArgumentError.new("call-with-block invocation must wrap a distinct call node") if @invocation_ref == @call_ref
        raise ArgumentError.new("call-with-block invocation requires a block") unless @block_ref
      end
      raise ArgumentError.new("captured call-site barrier ref and reason must be paired") if @hook_barrier_ref.nil? != @hook_barrier_reason.nil?
      if @scope.declaration_scope?
        raise ArgumentError.new("declaration-scope call site must retain its exact hook barrier") unless @hook_barrier_ref == @invocation_ref && @hook_barrier_reason.try(&.unexpanded_hook?)
      else
        raise ArgumentError.new("nondeclaration call site cannot claim a hook barrier") if @hook_barrier_ref || @hook_barrier_reason
      end
      @call_child_refs = call_child_refs.dup
      @name = name.try { |value| String.new(value.to_slice) }
    end

    def call_child_refs : Array(NodeRef)
      @call_child_refs.dup
    end

    def name : String?
      @name.try { |value| String.new(value.to_slice) }
    end
  end

  # A source-qualified raw invocation fact sealed by ProjectNominalIndexSnapshot.
  # Every reference belongs to the same captured unit; handles are issued later
  # by the exact owning ProjectHirSourceSnapshot.
  class ProjectNominalSourceCallSite
    getter invocation_ref : ProjectNominalNodeRef
    getter call_ref : ProjectNominalNodeRef
    getter block_ref : ProjectNominalNodeRef?
    getter lexical_owner_ref : ProjectNominalNodeRef?
    getter lexical_owner_namespace_ref : ProjectNominalNamespaceRef
    getter enclosing_callable_ref : ProjectNominalNodeRef?
    getter enclosing_callable_category : ProjectDeclarationCallableOwnerCategory
    getter invocation_kind : ProjectDeclarationCallSiteInvocationKind
    getter call_form : CallForm?
    getter scope : ProjectDeclarationCallSiteScope
    getter span : SourceSpan
    getter call_span : SourceSpan
    getter name_span : SourceSpan?
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter hook_barrier_ref : ProjectNominalNodeRef?
    getter hook_barrier_reason : ProjectDeclarationUnknownReason?
    @call_child_refs : Array(ProjectNominalNodeRef)
    @name : String?

    def initialize(
      @invocation_ref : ProjectNominalNodeRef,
      @call_ref : ProjectNominalNodeRef,
      @block_ref : ProjectNominalNodeRef?,
      call_child_refs : Array(ProjectNominalNodeRef),
      @lexical_owner_ref : ProjectNominalNodeRef?,
      @lexical_owner_namespace_ref : ProjectNominalNamespaceRef,
      @enclosing_callable_ref : ProjectNominalNodeRef?,
      @enclosing_callable_category : ProjectDeclarationCallableOwnerCategory,
      @invocation_kind : ProjectDeclarationCallSiteInvocationKind,
      @call_form : CallForm?,
      name : String?,
      @scope : ProjectDeclarationCallSiteScope,
      @span : SourceSpan,
      @call_span : SourceSpan,
      @name_span : SourceSpan?,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
      @hook_barrier_ref : ProjectNominalNodeRef?,
      @hook_barrier_reason : ProjectDeclarationUnknownReason?,
    )
      raise ArgumentError.new("call-site invocation and call must belong to one source unit") unless @invocation_ref.unit_key == @call_ref.unit_key
      raise ArgumentError.new("call-site ordinal cannot be negative") if @source_capture_event_ordinal < 0 || @project_source_capture_event_ordinal < 0
      raise ArgumentError.new("call-site hook barrier reference and reason must be paired") if @hook_barrier_ref.nil? != @hook_barrier_reason.nil?
      raise ArgumentError.new("call-site hook barrier must identify its invocation") if @hook_barrier_ref && @hook_barrier_ref != @invocation_ref
      raise ArgumentError.new("declaration-scope call site must preserve its hook barrier") if @scope.declaration_scope? && !@hook_barrier_reason.try(&.unexpanded_hook?)
      raise ArgumentError.new("nondeclaration call site cannot claim a hook barrier") if @scope.non_declaration_scan? && @hook_barrier_ref
      raise ArgumentError.new("call-with-block site requires a block reference") if @invocation_kind.call_with_block? && !@block_ref
      raise ArgumentError.new("plain call site cannot carry a block reference") if @invocation_kind.call? && @block_ref
      refs = [@call_ref, @block_ref, @lexical_owner_ref, @enclosing_callable_ref, @hook_barrier_ref].compact
      refs.concat(call_child_refs)
      raise ArgumentError.new("call-site references must belong to one source unit") unless refs.all? { |ref| ref.unit_key == @invocation_ref.unit_key }
      @call_child_refs = call_child_refs.dup
      @name = name.try { |value| String.new(value.to_slice) }
    end

    def name : String?
      @name.try { |value| String.new(value.to_slice) }
    end

    def call_child_refs : Array(ProjectNominalNodeRef)
      @call_child_refs.dup
    end

    def source_ref : ProjectNominalNodeRef
      @invocation_ref
    end
  end
end
