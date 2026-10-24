module AdamasV2
  # An immutable source occurrence projected through one successful HIR
  # snapshot. Its handles cannot be consumed by a different snapshot token.
  class ProjectDeclarationCallSite
    getter invocation : ProjectHirNodeHandle
    getter call : ProjectHirNodeHandle
    getter block : ProjectHirNodeHandle?
    @call_children : Array(ProjectHirNodeHandle)
    getter lexical_owner : ProjectHirNodeHandle?
    getter lexical_owner_namespace : ProjectNominalNamespaceRef
    getter enclosing_callable : ProjectHirNodeHandle?
    getter enclosing_callable_category : ProjectDeclarationCallableOwnerCategory
    getter invocation_kind : ProjectDeclarationCallSiteInvocationKind
    getter call_form : CallForm?
    getter scope : ProjectDeclarationCallSiteScope
    getter span : SourceSpan
    getter call_span : SourceSpan
    getter name_span : SourceSpan?
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter hook_barrier : ProjectHirNodeHandle?
    getter hook_barrier_reason : ProjectDeclarationUnknownReason?
    @name : String?

    def initialize(
      @invocation : ProjectHirNodeHandle,
      @call : ProjectHirNodeHandle,
      @block : ProjectHirNodeHandle?,
      call_children : Array(ProjectHirNodeHandle),
      @lexical_owner : ProjectHirNodeHandle?,
      @lexical_owner_namespace : ProjectNominalNamespaceRef,
      @enclosing_callable : ProjectHirNodeHandle?,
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
      @hook_barrier : ProjectHirNodeHandle?,
      @hook_barrier_reason : ProjectDeclarationUnknownReason?,
    )
      raise ArgumentError.new("call-site HIR handles must share one source unit") unless @invocation.source_ref.unit_key == @call.source_ref.unit_key
      raise ArgumentError.new("call-site hook barrier handle and reason must be paired") if @hook_barrier.nil? != @hook_barrier_reason.nil?
      raise ArgumentError.new("call-site hook barrier must be its invocation handle") if @hook_barrier && @hook_barrier.not_nil!.source_ref != @invocation.source_ref
      handles = [@block, @lexical_owner, @enclosing_callable, @hook_barrier].compact
      handles.concat(call_children)
      raise ArgumentError.new("call-site HIR handles must share one source unit") unless handles.all? { |handle| handle.source_ref.unit_key == @invocation.source_ref.unit_key }
      @call_children = call_children.dup
      @name = name.try { |value| String.new(value.to_slice) }
    end

    def call_children : Array(ProjectHirNodeHandle)
      @call_children.dup
    end

    def name : String?
      @name.try { |value| String.new(value.to_slice) }
    end

    def source_ref : ProjectNominalNodeRef
      @invocation.source_ref
    end
  end
end
