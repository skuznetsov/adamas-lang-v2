module AdamasV2
  # One private source-owned signature reserved before helper bodies lower.
  private struct NominalStaticMethodReservationEntry
    getter owner_proof : FreshRootClassOwner
    getter owner_ref : NodeRef
    getter owner_name : String
    getter owner_span : SourceSpan
    getter definition_ref : NodeRef
    getter method_name : String
    getter method_name_span : SourceSpan
    getter definition_span : SourceSpan
    getter receiver_ref : NodeRef
    getter signature_ref : NodeRef
    getter body_source_ref : NodeRef
    getter body_source_span : SourceSpan
    getter reference : NominalStaticMethodRef

    @parameters : Array(ScalarParameter)

    def initialize(
      @owner_proof : FreshRootClassOwner,
      @owner_ref : NodeRef,
      owner_name : String,
      @owner_span : SourceSpan,
      @definition_ref : NodeRef,
      method_name : String,
      @method_name_span : SourceSpan,
      @definition_span : SourceSpan,
      @receiver_ref : NodeRef,
      @signature_ref : NodeRef,
      @body_source_ref : NodeRef,
      @body_source_span : SourceSpan,
      @reference : NominalStaticMethodRef,
      parameters : Array(ScalarParameter),
    )
      @owner_name = owner_name.dup
      @method_name = method_name.dup
      @parameters = parameters.dup
    end

    def parameter_count : Int32
      @parameters.size
    end

    def parameter_type_at(index : Int32) : ScalarValueType
      @parameters[index].value_type
    end

    def parameter_types : Array(ScalarValueType)
      @parameters.map(&.value_type)
    end
  end

  # Private build-time resolver. It is tied to one parsed tree and contains
  # only the issuer-authenticated owner/signature reservations for that unit.
  private class NominalStaticMethodReservation
    @parse_result : ParseResult
    @revision : SourceRevision
    @syntax_tree : SyntaxTree
    @certificate : OwnerContextCertificate
    @table_owner : NominalStaticMethodTableOwner
    @node_count : Int64
    @entries : Array(NominalStaticMethodReservationEntry)
    @entries_by_owner : Hash(String, Int32)

    def initialize(
      @parse_result : ParseResult,
      @syntax_tree : SyntaxTree,
      @revision : SourceRevision,
      @certificate : OwnerContextCertificate,
      @table_owner : NominalStaticMethodTableOwner,
      entries : Array(NominalStaticMethodReservationEntry),
      budget : ScalarCompileBudget?,
    )
      unless @parse_result.class == ParseResult && @revision.same?(@syntax_tree.revision) &&
             @parse_result.revision.same?(@revision) && @parse_result.tree.try(&.same?(@syntax_tree)) == true &&
             @certificate.class == OwnerContextCertificate && @certificate.bound_to?(@revision, @syntax_tree, @certificate.snapshot) &&
             @table_owner.class == NominalStaticMethodTableOwner
        raise ArgumentError.new("nominal signature reservation is not bound to one certified source tree")
      end

      span = @syntax_tree.resolve(@syntax_tree.root).span
      charge_count!(budget, span, entries.size.to_i64 * 2_i64)
      @node_count = @syntax_tree.node_count
      @entries = entries.dup
      @entries_by_owner = {} of String => Int32
      entries.each_with_index do |entry, slot|
        charge_count!(budget, entry.owner_span, entry.owner_name.bytesize.to_i64 + entry.method_name.bytesize.to_i64)
        charge_count!(budget, entry.definition_span, 5_i64 + entry.parameter_count.to_i64 * 2_i64)
        unless entry.class == NominalStaticMethodReservationEntry &&
               entry.owner_proof.class == FreshRootClassOwner && entry.owner_proof.owned_by?(@certificate) &&
               entry.owner_proof.declaration_ref == entry.owner_ref && entry.owner_proof.name == entry.owner_name &&
               entry.reference.class == NominalStaticMethodRef && entry.reference.slot == slot.to_i64 &&
               entry.parameter_count.in?(0, 1) &&
               (entry.parameter_count == 0 || entry.parameter_type_at(0).int32?) &&
               !entry.owner_name.empty? && !entry.method_name.empty? && !@entries_by_owner.has_key?(entry.owner_name)
          raise ArgumentError.new("nominal signature reservation facts are not unique source-owned entries")
        end
        entry.owner_ref.validate_for!(@syntax_tree.arena_id, @node_count)
        entry.definition_ref.validate_for!(@syntax_tree.arena_id, @node_count)
        entry.receiver_ref.validate_for!(@syntax_tree.arena_id, @node_count)
        entry.signature_ref.validate_for!(@syntax_tree.arena_id, @node_count)
        entry.body_source_ref.validate_for!(@syntax_tree.arena_id, @node_count)
        entry.method_name_span.validate_for!(@revision)
        entry.owner_span.validate_for!(@revision)
        entry.definition_span.validate_for!(@revision)
        entry.body_source_span.validate_for!(@revision)
        entry.reference.validate_for!(@table_owner, entries.size.to_i64)
        @entries_by_owner[entry.owner_name] = slot.to_i32
      end
    end

    def bound_to?(syntax_tree : SyntaxTree, revision : SourceRevision) : Bool
      @syntax_tree.same?(syntax_tree) && @revision.same?(revision) && syntax_tree.revision.same?(revision) &&
        @parse_result.revision.same?(revision) && @parse_result.tree.try(&.same?(syntax_tree)) == true &&
        @certificate.class == OwnerContextCertificate && @certificate.bound_to?(revision, syntax_tree, @certificate.snapshot) &&
        @node_count == syntax_tree.node_count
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
      unless bound_to?(syntax_tree, @revision)
        return invalid("reserved method call belongs to another source tree", call_span)
      end

      unless syntax_tree.arena_id.class == ArenaId && owner_ref.class == NodeRef &&
             owner_ref.owner.class == ArenaId && call_ref.class == NodeRef && call_ref.owner.class == ArenaId
        return invalid("reserved helper call requires exact source refs and arena owners", call_span)
      end
      owner_ref.validate_for!(syntax_tree.arena_id, @node_count)
      call_ref.validate_for!(syntax_tree.arena_id, @node_count)
      owner_path = syntax_tree.resolve(owner_ref)
      call = syntax_tree.resolve(call_ref)
      unless owner_path.class == SyntaxNode && call.class == SyntaxNode
        return invalid("reserved helper call requires exact syntax nodes", call_span)
      end
      charge_count!(budget, call_span, owner_path.child_count.to_i64 + call.child_count.to_i64)
      owner_children = owner_path.children
      call_children = call.children
      unless owner_path.kind.path? && !owner_path.path_is_absolute && owner_children.size == 1 &&
             call.kind.call? && call.call_form.try(&.receiver_parenthesized?) == true &&
             call_children.first? == owner_ref && argument_count >= 0 && call_children.size == argument_count + 1 &&
             call.name == method_name && same_span?(call.span, call_span) &&
             call.name_span.try { |span| same_span?(span, name_span) } == true
        return unresolved("helper call is outside the direct owner-qualified source form", call_span)
      end

      owner_segment = syntax_tree.resolve(owner_children.first)
      unless owner_segment.class == SyntaxNode
        return unresolved("helper call receiver segment is not an exact source node", call_span)
      end
      owner_name = owner_segment.name
      unless owner_segment.kind.path_segment? && owner_name
        return unresolved("helper call receiver is not one source-owned root name", call_span)
      end
      slot = @entries_by_owner[owner_name.not_nil!]?
      return unresolved("helper call receiver is not a reserved owner", call_span) unless slot
      entry = @entries[slot.not_nil!]
      unless entry.owner_proof.class == FreshRootClassOwner && entry.owner_proof.owned_by?(@certificate) &&
             entry.owner_proof.declaration_ref == entry.owner_ref && entry.owner_proof.name == owner_name
        return invalid("reserved helper owner proof no longer matches its source owner", call_span)
      end
      return unresolved("helper owner has no method with this name", call_span) unless entry.method_name == method_name
      return unresolved("helper call arity differs from its reserved signature", call_span) unless argument_count == entry.parameter_count

      entry.reference.validate_for!(@table_owner, @entries.size.to_i64)
      charge_count!(budget, call_span, entry.parameter_count.to_i64 * 2_i64 + 2_i64)
      NominalStaticMethodResolution.new(
        entry.reference,
        ScalarValueType::Int32,
        entry.parameter_types,
        nil,
      )
    rescue ex : ArgumentError | IndexError
      invalid("helper call ref is not owned by its reserved source tree", call_span)
    end

    def entry_for(reference : NominalStaticMethodRef) : NominalStaticMethodReservationEntry
      unless reference.class == NominalStaticMethodRef
        raise ArgumentError.new("reserved method lookup requires an exact method reference")
      end
      reference.validate_for!(@table_owner, @entries.size.to_i64)
      @entries[reference.slot.to_i32]
    end

    def entry_count : Int32
      @entries.size
    end

    def table_owner : NominalStaticMethodTableOwner
      @table_owner
    end

    private def charge_count!(budget : ScalarCompileBudget?, span : SourceSpan, count : Int64) : Nil
      return unless budget
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def unresolved(message : String, range : SourceSpan) : NominalStaticMethodResolution
      NominalStaticMethodResolution.new(
        nil,
        nil,
        [] of ScalarValueType,
        NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, message, range),
      )
    end

    private def invalid(message : String, range : SourceSpan) : NominalStaticMethodResolution
      NominalStaticMethodResolution.new(
        nil,
        nil,
        [] of ScalarValueType,
        NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, message, range),
      )
    end
  end
end
