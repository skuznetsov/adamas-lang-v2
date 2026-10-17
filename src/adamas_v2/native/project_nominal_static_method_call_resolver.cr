require "./project_nominal_static_method_inventory"

module AdamasV2
  # Resolves only a direct receiver call in the exact project
  # root. The source path is re-queried against the sealed project snapshot;
  # local method-table refs remain a distinct call-target lane.
  class ProjectNominalStaticMethodCallResolver
    getter caller_origin : ProjectSourceOrigin

    @source_origins : ProjectSourceOrigins
    @methods : ProjectNominalStaticMethodInventory

    def initialize(
      @source_origins : ProjectSourceOrigins,
      @methods : ProjectNominalStaticMethodInventory,
      @caller_origin : ProjectSourceOrigin,
    )
      unless @source_origins.class == ProjectSourceOrigins &&
             @methods.class == ProjectNominalStaticMethodInventory &&
             @caller_origin.class == ProjectSourceOrigin &&
             @methods.source_origins.same?(@source_origins) &&
             @caller_origin.same?(@source_origins.root_origin) &&
             @source_origins.owns?(@caller_origin)
        raise ArgumentError.new("project method resolver requires the exact sealed root and inventory")
      end
    end

    def resolve_source_call(
      syntax_tree : SyntaxTree,
      owner_ref : NodeRef,
      call_ref : NodeRef,
      method_name : String,
      argument_count : Int32,
      call_span : SourceSpan,
      name_span : SourceSpan,
      budget : ScalarCompileBudget? = nil,
    ) : NominalStaticMethodResolution
      unless syntax_tree.class == SyntaxTree && syntax_tree.same?(@caller_origin.tree) &&
             method_name.class == String && call_span.class == SourceSpan && name_span.class == SourceSpan
        return unresolved("explicit receiver call belongs to another source tree", call_span)
      end

      owner_ref.validate_for!(@caller_origin.tree.arena_id, @caller_origin.tree.node_count)
      call_ref.validate_for!(@caller_origin.tree.arena_id, @caller_origin.tree.node_count)
      call_span.validate_for!(@caller_origin.revision)
      name_span.validate_for!(@caller_origin.revision)
      owner_path = @caller_origin.tree.resolve(owner_ref)
      call = @caller_origin.tree.resolve(call_ref)
      unless owner_path.kind.path? && !owner_path.path_is_absolute && owner_path.children.size == 1 &&
             call.kind.call? && call.call_form.try(&.receiver_parenthesized?) == true &&
             call.children.first? == owner_ref && argument_count >= 0 && call.children.size == argument_count + 1 &&
             call.name == method_name &&
             same_span?(call.span, call_span) &&
             call.name_span.try { |span| same_span?(span, name_span) } == true
        return unresolved("source call does not match one direct project owner method call", call_span)
      end

      receiver_segment = @caller_origin.tree.resolve(owner_path.children.first)
      receiver_name = receiver_segment.name
      unless receiver_segment.kind.path_segment? && receiver_name && !receiver_name.empty?
        return unresolved("explicit receiver is not one source-owned root name", call_span)
      end

      path_ref = ProjectNominalNodeRef.new(
        @caller_origin.unit_key,
        @caller_origin.revision,
        @caller_origin.tree.arena_id,
        owner_ref,
      )
      snapshot = @methods.project_snapshot
      namespace = snapshot.root_namespace_ref
      claim = snapshot.query_nominal_path(path_ref, namespace, ProjectNominalLookupMode::NominalPath)
      found = claim.as?(ProjectNominalPathFound)
      return unresolved("explicit receiver has no unique captured project class", call_span) unless found

      entry = @methods.resolve!(path_ref, namespace, found.not_nil!, budget)
      record = entry.method_record
      unless record.class == NominalStaticMethodRecord &&
             record.owner_name == receiver_name.not_nil! &&
             record.definition_name == method_name
        return unresolved("project class has no direct method with this name", call_span)
      end
      return unresolved("source call arity differs from its exact project method signature", call_span) unless argument_count == record.parameter_count

      budget.try(&.consume!(call_span, record.parameter_count * 2)) if record.parameter_count > 0
      NominalStaticMethodResolution.new(record.reference, record.result_type, record.parameter_types, nil)
    rescue error : ArgumentError | IndexError
      unresolved("source call reference is not owned by the sealed project root", call_span)
    end

    private def unresolved(message : String, span : SourceSpan) : NominalStaticMethodResolution
      NominalStaticMethodResolution.new(
        nil,
        nil,
        [] of ScalarValueType,
        NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, message, span),
      )
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.validate_for!(@caller_origin.revision)
      right.validate_for!(@caller_origin.revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end
  end
end
