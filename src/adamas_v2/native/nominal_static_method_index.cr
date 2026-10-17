require "./nominal_static_method_reservation"
require "./nominal_static_method_call_graph"

module AdamasV2
  # One source-bound scalar body together with its direct static method and
  # issuer-authenticated nominal owner. Records are values; authority remains
  # in the concrete index that issued their method-table references.
  struct NominalStaticMethodRecord
    getter reference : NominalStaticMethodRef
    getter owner_proof : FreshRootClassOwner
    getter owner_declaration_ref : NodeRef
    getter owner_span : SourceSpan
    getter definition_ref : NodeRef
    getter definition_name_span : SourceSpan
    getter definition_span : SourceSpan
    getter receiver_ref : NodeRef
    getter signature_ref : NodeRef
    getter body_source_ref : NodeRef
    getter body_source_span : SourceSpan
    @parameters : Array(ScalarParameter)
    getter result_type : ScalarValueType
    getter body : ScalarTree

    @owner_name : String
    @definition_name : String

    def initialize(
      @reference : NominalStaticMethodRef,
      @owner_proof : FreshRootClassOwner,
      @owner_declaration_ref : NodeRef,
      owner_name : String,
      @owner_span : SourceSpan,
      @definition_ref : NodeRef,
      definition_name : String,
      @definition_name_span : SourceSpan,
      @definition_span : SourceSpan,
      @receiver_ref : NodeRef,
      @signature_ref : NodeRef,
      @body_source_ref : NodeRef,
      @body_source_span : SourceSpan,
      parameters : Array(ScalarParameter),
      @result_type : ScalarValueType,
      @body : ScalarTree,
    )
      @parameters = parameters.dup
      @owner_name = owner_name.dup
      @definition_name = definition_name.dup
    end

    def owner_name : String
      @owner_name.dup
    end

    def definition_name : String
      @definition_name.dup
    end

    def parameters : Array(ScalarParameter)
      @parameters.dup
    end

    def parameter_count : Int32
      @parameters.size
    end

    def parameter_types : Array(ScalarValueType)
      @parameters.map(&.value_type)
    end
  end

  abstract class NominalStaticMethodIndexBuildResult
  end

  class NominalStaticMethodIndexBuilt < NominalStaticMethodIndexBuildResult
    getter index : NominalStaticMethodIndex

    def initialize(@index : NominalStaticMethodIndex)
    end
  end

  class NominalStaticMethodIndexUnavailable < NominalStaticMethodIndexBuildResult
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
    end
  end

  # A source-ordered, immutable second call-target lane. This index deliberately
  # has no string lookup API: callers must present the exact parsed receiver
  # Path and Call refs, which are joined to an issuer-owned fresh class proof.
  struct NominalStaticMethodIndex
    getter parse_result : ParseResult
    getter revision : SourceRevision
    getter syntax_tree : SyntaxTree
    getter snapshot : NominalIndexSnapshot
    getter certificate : OwnerContextCertificate
    getter table_owner : NominalStaticMethodTableOwner

    @records : Array(NominalStaticMethodRecord)
    @node_count : Int64

    private def initialize(
      @parse_result : ParseResult,
      @revision : SourceRevision,
      @syntax_tree : SyntaxTree,
      @snapshot : NominalIndexSnapshot,
      @certificate : OwnerContextCertificate,
      @table_owner : NominalStaticMethodTableOwner,
      records : Array(NominalStaticMethodRecord),
    )
      @records = records.dup
      @node_count = @syntax_tree.node_count
    end

    def self.build(
      parse_result : ParseResult,
      snapshot : NominalIndexSnapshot,
      certificate : OwnerContextCertificate,
      budget : ScalarCompileBudget = ScalarCompileBudget.new,
      allow_helper_body_calls : Bool = false,
    ) : NominalStaticMethodIndexBuildResult
      unless certificate.class == OwnerContextCertificate
        return unavailable(NativeDiagnosticCode::InvalidScalarTree, "nominal methods require an exact issuer certificate")
      end

      tree = parse_result.tree
      unless parse_result.status.complete? && parse_result.issue.nil? && tree
        return unavailable(NativeDiagnosticCode::ParseFailure, "nominal methods require a complete source parse")
      end

      revision = parse_result.revision
      syntax_tree = tree.not_nil!
      unless syntax_tree.revision.same?(revision) && snapshot.source_revision.same?(revision) &&
             snapshot.arena_id == syntax_tree.arena_id && certificate.bound_to?(revision, syntax_tree, snapshot)
        return unavailable(NativeDiagnosticCode::InvalidScalarTree, "nominal method inputs do not share one parse, tree, snapshot, and owner certificate")
      end
      unless revision.valid_utf8?
        return unavailable(NativeDiagnosticCode::InvalidScalarTree, "nominal method source must be valid UTF-8")
      end

      root_node = syntax_tree.resolve(syntax_tree.root)
      root_span = root_node.span
      charge_scaled!(budget, root_span, syntax_tree.node_count, 2_i64)
      top_level_count = root_node.kind.nop? ? 0_i64 : root_node.kind.expressions? ? root_node.child_count.to_i64 : 1_i64
      charge_scaled!(budget, root_span, top_level_count, 2_i64)
      top_level_refs = top_level_refs(syntax_tree)
      owner_refs = top_level_refs.select { |ref| syntax_tree.resolve(ref).kind.class_def? }
      charge_count!(budget, root_span, owner_refs.size.to_i64)
      direct_owner_refs = {} of NodeRef => Bool
      owner_refs.each { |ref| direct_owner_refs[ref] = true }
      all_class_count = 0_i64
      syntax_tree.nodes.each do |node|
        next unless node.kind.class_def?
        all_class_count += 1_i64
        unless direct_owner_refs.has_key?(node.ref)
          return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "only direct root classes can contribute nominal method records", node.span)
        end
      end
      unless owner_refs.size.to_i64 == all_class_count
        return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "only direct root classes can contribute nominal method records")
      end

      # Snapshot events are source-node facts. Index one defensive copy rather
      # than rescanning the full event vector for each owner.
      charge_scaled!(budget, root_span, snapshot.event_count.to_i64, 2_i64)
      events_by_owner = {} of NodeRef => NominalIndexEvent
      snapshot.events.each do |event|
        events_by_owner[event.source_node_ref] ||= event
      end

      charge_count!(budget, root_span, owner_refs.size.to_i64)
      prepared = [] of PreparedNominalMethod
      owner_refs.each do |owner_ref|
        owner = syntax_tree.resolve(owner_ref)
        proof_result = certificate.certify_fresh_root_class(syntax_tree, owner_ref)
        proof = proof_result.as?(FreshRootClassOwner)
        unless proof && proof.not_nil!.class == FreshRootClassOwner && proof.not_nil!.owned_by?(certificate)
          return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "class declaration has no issuer-authenticated fresh root owner", owner.span)
        end

        charge_count!(budget, owner.span, owner.child_count.to_i64)
        owner_children = owner.children
        event = events_by_owner[owner_ref]?
        owner_diagnostic = validate_owner_slot(parse_result, syntax_tree, snapshot, certificate, proof.not_nil!, owner, owner_children, event, budget)
        if owner_diagnostic
          return NominalStaticMethodIndexUnavailable.new(owner_diagnostic)
        end

        body = syntax_tree.resolve(owner_children[1])
        charge_count!(budget, body.span, body.child_count.to_i64)
        members = body.children
        unless members.size == 1
          return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "each nominal class must contain exactly one direct static method", body.span)
        end

        method_result = prepare_method(syntax_tree, revision, proof.not_nil!, owner, syntax_tree.resolve(members.first), budget)
        return method_result if method_result.is_a?(NominalStaticMethodIndexUnavailable)
        prepared << method_result.as(PreparedNominalMethod)
      end

      table_owner = NominalStaticMethodTableOwner.issue
      charge_scaled!(budget, root_span, prepared.size.to_i64, 2_i64)
      references = [] of NominalStaticMethodRef
      reservation_entries = [] of NominalStaticMethodReservationEntry
      prepared.each_with_index do |entry, slot|
        reference = NominalStaticMethodRef.issue(table_owner, slot.to_i64)
        references << reference
        reservation_entries << reservation_entry(entry, reference, budget)
      end
      reservation = if allow_helper_body_calls
                      NominalStaticMethodReservation.new(
                        parse_result,
                        syntax_tree,
                        revision,
                        certificate,
                        table_owner,
                        reservation_entries,
                        budget,
                      )
                    end

      charge_count!(budget, root_span, prepared.size.to_i64)
      bodies = [] of ScalarTree
      prepared.each do |entry|
        charge_count!(budget, entry.body_source_span, entry.body_statement_count.to_i64 + entry.parameter_count.to_i64)
        lowered = ScalarLowerer.new(revision).lower_roots(
          syntax_tree,
          entry.body_statements,
          entry.body_sequence_span,
          entry.parameters,
          budget: budget,
          nominal_method_reservation: reservation,
        )
        return NominalStaticMethodIndexUnavailable.new(lowered.diagnostic.not_nil!) unless lowered.success?

        body = lowered.tree.not_nil!
        unless body.result_type == ScalarValueType::Int32
          return unavailable(NativeDiagnosticCode::InvalidType, "nominal static method body must have Int32 type", entry.body_source_span)
        end
        bodies << body
      end

      charge_count!(budget, root_span, prepared.size.to_i64)
      records = prepared.each_with_index.map do |entry, slot|
        charge_count!(budget, entry.definition_span, entry.parameter_count.to_i64 * 2_i64)
        NominalStaticMethodRecord.new(
          references[slot],
          entry.owner_proof,
          entry.owner_ref,
          entry.owner_name,
          entry.owner_span,
          entry.definition_ref,
          entry.definition_name,
          entry.definition_name_span,
          entry.definition_span,
          entry.receiver_ref,
          entry.signature_ref,
          entry.body_source_ref,
          entry.body_source_span,
          entry.parameters,
          ScalarValueType::Int32,
          bodies[slot],
        )
      end.to_a

      charge_count!(budget, root_span, records.size.to_i64)
      index = new(parse_result, revision, syntax_tree, snapshot, certificate, table_owner, records)
      index.validate_publication!(parse_result, revision, syntax_tree, snapshot, certificate, budget)
      NominalStaticMethodIndexBuilt.new(index)
    rescue ex : NominalStaticMethodCallGraphError
      NominalStaticMethodIndexUnavailable.new(ex.diagnostic)
    rescue ex : ArgumentError | IndexError
      unavailable(NativeDiagnosticCode::InvalidScalarTree, "nominal method source or snapshot failed structural validation")
    rescue ex : ScalarBudgetExceeded
      unavailable(NativeDiagnosticCode::BudgetExceeded, ex.message.not_nil!, ex.range)
    end

    # Compatibility alias for callers that describe the table identity as its
    # owner. The opaque owner is shared only by this index's refs.
    def owner : NominalStaticMethodTableOwner
      @table_owner
    end

    def records : Array(NominalStaticMethodRecord)
      @records.dup
    end

    def record_count : Int32
      @records.size
    end

    def bound_to?(
      revision : SourceRevision,
      tree : SyntaxTree,
      snapshot : NominalIndexSnapshot,
      certificate : OwnerContextCertificate,
    ) : Bool
      return false unless @certificate.class == OwnerContextCertificate && certificate.class == OwnerContextCertificate

      @revision.same?(revision) && @syntax_tree.same?(tree) && @snapshot.same?(snapshot) &&
        @certificate.same?(certificate) && @parse_result.revision.same?(revision) &&
        @parse_result.tree.try(&.same?(tree)) == true && @certificate.bound_to?(revision, tree, snapshot) &&
        @node_count == tree.node_count && tree.arena_id == @snapshot.arena_id
    end

    def validate_publication!(
      parse_result : ParseResult,
      revision : SourceRevision,
      tree : SyntaxTree,
      snapshot : NominalIndexSnapshot,
      certificate : OwnerContextCertificate,
      budget : ScalarCompileBudget? = nil,
    ) : Nil
      unless @certificate.class == OwnerContextCertificate && certificate.class == OwnerContextCertificate
        raise ArgumentError.new("nominal method index requires an exact issuer certificate")
      end

      unless @parse_result.same?(parse_result) && bound_to?(revision, tree, snapshot, certificate)
        raise ArgumentError.new("nominal method index is not bound to this exact parse and semantic context")
      end

      root_span = tree.resolve(tree.root).span
      root_node = tree.resolve(tree.root)
      top_level_count = root_node.kind.nop? ? 0_i64 : root_node.kind.expressions? ? root_node.child_count.to_i64 : 1_i64
      charge_scaled!(budget, root_span, top_level_count, 2_i64)
      source_owner_refs = top_level_refs(tree).select { |ref| tree.resolve(ref).kind.class_def? }
      charge_count!(budget, root_span, @records.size.to_i64)
      record_owner_refs = @records.map(&.owner_declaration_ref)
      charge_count!(budget, root_span, record_owner_refs.size.to_i64)
      seen_owner_refs = {} of NodeRef => Bool
      unique_record_owners = record_owner_refs.all? do |ref|
        !seen_owner_refs.has_key?(ref) && (seen_owner_refs[ref] = true)
      end
      charge_count!(budget, root_span, record_owner_refs.size.to_i64)
      same_source_order = source_owner_refs == record_owner_refs
      unless same_source_order && unique_record_owners
        raise ArgumentError.new("nominal method records must cover every direct ClassDef in source order")
      end

      charge_count!(budget, root_span, @records.size.to_i64)
      unless @records.each_with_index.all? do |record, slot|
               record.class == NominalStaticMethodRecord &&
               record.reference.class == NominalStaticMethodRef && record.reference.slot == slot.to_i64
             end
        raise ArgumentError.new("nominal method records must be exact and source-ordered")
      end

      charge_count!(budget, root_span, @records.size.to_i64)
      @records.each do |record|
        unless record.reference.class == NominalStaticMethodRef
          raise ArgumentError.new("nominal method records require exact method references")
        end
        record.reference.validate_for!(@table_owner, @records.size.to_i64)
        owner = tree.resolve(record.owner_declaration_ref)
        charge_count!(budget, record.owner_span, owner.child_count.to_i64)
        owner_children = owner.children
        unless owner.kind.class_def? && owner_children.size == 2
          raise ArgumentError.new("nominal method record owner has no exact source NominalBody")
        end
        owner_body = tree.resolve(owner_children[1])
        charge_count!(budget, record.owner_span, owner_body.child_count.to_i64)
        body_members = owner_body.children
        unless owner_body.kind.nominal_body? && body_members.size == 1 && body_members.first == record.definition_ref
          raise ArgumentError.new("nominal method record definition is not the owner's sole exact source body member")
        end
        proof_result = certificate.certify_fresh_root_class(tree, record.owner_declaration_ref)
        proof = proof_result.as?(FreshRootClassOwner)
        unless owner.kind.class_def? && proof && proof.not_nil!.class == FreshRootClassOwner &&
               record.owner_proof.class == FreshRootClassOwner && proof.not_nil!.owned_by?(certificate) &&
               proof.not_nil!.declaration_ref == record.owner_declaration_ref &&
               proof.not_nil!.name == record.owner_name && record.owner_proof.owned_by?(certificate) &&
               record.owner_proof.declaration_ref == record.owner_declaration_ref &&
               same_span?(owner.span, record.owner_span) &&
               record.body.revision.same?(revision) && record.body.result_type == record.result_type &&
               record.result_type == ScalarValueType::Int32
          raise ArgumentError.new("nominal method record does not match its source-owned class and typed body")
        end

        validate_record_signature!(record, tree, budget)

        resolved = resolve(record.reference)
        unless resolved.definition_ref == record.definition_ref && resolved.body.same?(record.body)
          raise ArgumentError.new("nominal method ref does not resolve to its exact immutable record")
        end
      end

      reservation = reservation_for_records(budget)
      if diagnostic = NominalStaticMethodCallGraph.validate!(tree, @records, reservation, budget)
        raise NominalStaticMethodCallGraphError.new(diagnostic)
      end
    end

    def certified_nominal_declaration_refs(parse_result : ParseResult) : Array(NodeRef)
      unless @certificate.class == OwnerContextCertificate
        raise ArgumentError.new("nominal declaration refs require an exact issuer certificate")
      end
      unless @parse_result.same?(parse_result)
        raise ArgumentError.new("nominal declaration refs require the exact indexed ParseResult")
      end
      @records.map(&.owner_declaration_ref)
    end

    def resolve(reference : NominalStaticMethodRef) : NominalStaticMethodRecord
      unless @certificate.class == OwnerContextCertificate
        raise ArgumentError.new("nominal method index has an invalid certificate authority")
      end
      unless @table_owner.class == NominalStaticMethodTableOwner
        raise ArgumentError.new("nominal method index has an invalid table owner")
      end
      unless reference.class == NominalStaticMethodRef
        raise ArgumentError.new("nominal method index requires an exact method reference")
      end

      reference.validate_for!(@table_owner, @records.size.to_i64)
      slot = reference.slot
      record = @records[slot.to_i32]
      unless record.class == NominalStaticMethodRecord && record.reference.class == NominalStaticMethodRef &&
             record.owner_proof.class == FreshRootClassOwner &&
             record.owner_proof.owned_by?(@certificate) && record.reference == reference
        raise ArgumentError.new("nominal method table entry does not match its opaque reference")
      end
      record
    end

    def resolve_source_call(
      parse_result : ParseResult,
      owner_ref : NodeRef,
      call_ref : NodeRef,
      method_name : String,
      argument_count : Int32,
      call_span : SourceSpan,
      name_span : SourceSpan,
      budget : ScalarCompileBudget? = nil,
    ) : NominalStaticMethodResolution
      unless @certificate.class == OwnerContextCertificate &&
             @parse_result.same?(parse_result) && @parse_result.tree.try(&.same?(@syntax_tree)) == true
        return unresolved("nominal method call belongs to another parse result", call_span)
      end

      owner_ref.validate_for!(@syntax_tree.arena_id, @node_count)
      call_ref.validate_for!(@syntax_tree.arena_id, @node_count)
      owner_path = @syntax_tree.resolve(owner_ref)
      call = @syntax_tree.resolve(call_ref)
      charge_count!(budget, call_span, owner_path.child_count.to_i64 + call.child_count.to_i64)
      owner_path_children = owner_path.children
      call_children = call.children
      unless owner_path.kind.path? && !owner_path.path_is_absolute && owner_path_children.size == 1 &&
             call.kind.call? && call.call_form.try(&.receiver_parenthesized?) == true &&
             call_children.first? == owner_ref && argument_count >= 0 && call_children.size == argument_count + 1 &&
             call.name == method_name && same_span?(call.span, call_span) && call.name_span.try { |span| same_span?(span, name_span) } == true &&
             call.name_span.try(&.start_byte) == name_span.start_byte && call.name_span.try(&.end_byte) == name_span.end_byte
        return unresolved("source call does not match one direct owner method call", call_span)
      end

      receiver_name = @syntax_tree.resolve(owner_path_children.first)
      receiver_name_text = receiver_name.name
      unless receiver_name.kind.path_segment? && receiver_name_text
        return unresolved("explicit receiver is not one source-owned root name", call_span)
      end
      receiver_name_text = receiver_name_text.not_nil!
      charge_count!(budget, call_span, @records.size.to_i64)
      record = @records.find do |candidate|
        candidate.class == NominalStaticMethodRecord && candidate.owner_proof.class == FreshRootClassOwner &&
          candidate.owner_proof.owned_by?(@certificate) && candidate.owner_name == receiver_name_text &&
          candidate.owner_proof.name == receiver_name_text
      end
      return unresolved("explicit receiver does not name a certified source owner", call_span) unless record
      record = record.not_nil!
      return unresolved("owner has no direct method with this name", call_span) unless record.definition_name == method_name
      return unresolved("source call arity differs from its exact method signature", call_span) unless argument_count == record.parameter_count

      charge_count!(budget, call_span, record.parameter_count.to_i64 * 2_i64 + 2_i64)
      NominalStaticMethodResolution.new(
        record.reference,
        record.result_type,
        record.parameter_types,
        nil,
      )
    rescue ex : ArgumentError | IndexError
      unresolved("source call reference is not owned by the indexed syntax tree", call_span)
    end

    private def reservation_for_records(budget : ScalarCompileBudget?) : NominalStaticMethodReservation
      root_span = @syntax_tree.resolve(@syntax_tree.root).span
      charge_scaled!(budget, root_span, @records.size.to_i64, 2_i64)
      entries = [] of NominalStaticMethodReservationEntry
      @records.each do |record|
        charge_count!(budget, record.definition_span, record.parameter_count.to_i64 * 2_i64 + 2_i64)
        owner_name = record.owner_name
        method_name = record.definition_name
        charge_count!(budget, record.owner_span, owner_name.bytesize.to_i64 + method_name.bytesize.to_i64)
        parameters = record.parameters
        entries << NominalStaticMethodReservationEntry.new(
          record.owner_proof,
          record.owner_declaration_ref,
          owner_name,
          record.owner_span,
          record.definition_ref,
          method_name,
          record.definition_name_span,
          record.definition_span,
          record.receiver_ref,
          record.signature_ref,
          record.body_source_ref,
          record.body_source_span,
          record.reference,
          parameters,
        )
      end
      NominalStaticMethodReservation.new(
        @parse_result,
        @syntax_tree,
        @revision,
        @certificate,
        @table_owner,
        entries,
        budget,
      )
    end

    private def self.prepare_method(
      tree : SyntaxTree,
      revision : SourceRevision,
      owner_proof : FreshRootClassOwner,
      owner : SyntaxNode,
      definition : SyntaxNode,
      budget : ScalarCompileBudget,
    ) : PreparedNominalMethod | NominalStaticMethodIndexUnavailable
      unless definition.kind.method_def? && definition.visibility.nil? && definition.child_count == 3
        return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "class body must contain one direct public def self method", definition.span)
      end

      charge_count!(budget, definition.span, definition.child_count.to_i64)
      children = definition.children
      receiver = tree.resolve(children[0])
      signature = tree.resolve(children[1])
      body_source = tree.resolve(children[2])
      name = definition.name
      name_span = definition.name_span
      unless receiver.kind.method_self_receiver? && receiver.value == "self" && signature.kind.method_signature? &&
             signature.child_count.in?(1, 2) && body_source.kind.method_body? && body_source.child_count == 1 &&
             name && name_span
        return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "method must be explicit self with at most one positional parameter and one body", definition.span)
      end

      if name == "new"
        return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "constructor dispatch is outside the nominal static-method slice", name_span.not_nil!)
      end

      parameter_count = signature.child_count - 1
      charge_count!(budget, signature.span, signature.child_count.to_i64 + parameter_count.to_i64 * 2_i64)
      signature_refs = signature.children
      parameter_refs = signature_refs[0...-1]
      parameters = [] of ScalarParameter
      parameter_refs.each do |parameter_ref|
        parameter = tree.resolve(parameter_ref)
        parameter_name = parameter.name
        parameter_name_span = parameter.name_span
        unless parameter.class == SyntaxNode && parameter.kind.method_parameter? &&
               parameter.child_count == 1 && parameter_name && parameter_name_span
          return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "nominal static method parameter must be one explicitly typed positional MethodParameter", parameter.span)
        end
        charge_count!(budget, parameter.span, parameter.child_count.to_i64)
        parameter_children = parameter.children
        restriction = tree.resolve(parameter_children.first)
        unless restriction.kind.path?
          return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "nominal static method parameter restriction must be one Int32 path", definition.span)
        end
        unless int32_type_path?(tree, restriction, budget)
          return unavailable(NativeDiagnosticCode::InvalidType, "nominal static method parameters require an explicit Int32 restriction", restriction.span)
        end
        parameters << ScalarParameter.new(parameter_name, ScalarValueType::Int32, parameter_name_span, parameter.ref)
      end

      result_ref = signature_refs.last
      result_node = tree.resolve(result_ref)
      unless int32_type_path?(tree, result_node, budget)
        return unavailable(NativeDiagnosticCode::InvalidType, "nominal static methods require an explicit Int32 result type", result_node.span)
      end

      charge_count!(budget, body_source.span, body_source.child_count.to_i64 + 1_i64)
      body_refs = body_source.children
      statements = [] of NodeRef
      body_refs.each do |ref|
        expression = tree.resolve(ref)
        if expression.kind.expressions?
          charge_count!(budget, expression.span, expression.child_count.to_i64)
          statements.concat(expression.children)
        else
          statements << ref
        end
      end
      if statements.empty?
        return unavailable(NativeDiagnosticCode::UnsupportedSyntax, "nominal static method body must produce a scalar value", body_source.span)
      end
      first = tree.resolve(statements.first).span
      last = tree.resolve(statements.last).span
      sequence_span = SourceSpan.new(revision, first.start_byte, last.end_byte)
      budget.consume!(definition.span)
      charge_count!(budget, body_source.span, statements.size.to_i64 + parameters.size.to_i64)
      PreparedNominalMethod.new(
        owner_proof,
        owner.ref,
        owner_proof.name,
        owner.span,
        definition.ref,
        name.not_nil!,
        name_span.not_nil!,
        definition.span,
        receiver.ref,
        signature.ref,
        body_source.ref,
        body_source.span,
        parameters,
        statements,
        sequence_span,
      )
    rescue ex : ScalarBudgetExceeded
      unavailable(NativeDiagnosticCode::BudgetExceeded, ex.message.not_nil!, ex.range)
    end

    private def self.reservation_entry(
      prepared : PreparedNominalMethod,
      reference : NominalStaticMethodRef,
      budget : ScalarCompileBudget,
    ) : NominalStaticMethodReservationEntry
      charge_count!(budget, prepared.definition_span, prepared.parameter_count.to_i64 * 2_i64 + 2_i64)
      charge_count!(
        budget,
        prepared.owner_span,
        prepared.owner_name.bytesize.to_i64 + prepared.definition_name.bytesize.to_i64,
      )
      NominalStaticMethodReservationEntry.new(
        prepared.owner_proof,
        prepared.owner_ref,
        prepared.owner_name,
        prepared.owner_span,
        prepared.definition_ref,
        prepared.definition_name,
        prepared.definition_name_span,
        prepared.definition_span,
        prepared.receiver_ref,
        prepared.signature_ref,
        prepared.body_source_ref,
        prepared.body_source_span,
        reference,
        prepared.parameters,
      )
    end

    private def self.validate_owner_slot(
      parse_result : ParseResult,
      tree : SyntaxTree,
      snapshot : NominalIndexSnapshot,
      certificate : OwnerContextCertificate,
      proof : FreshRootClassOwner,
      owner : SyntaxNode,
      children : Array(NodeRef),
      event : NominalIndexEvent?,
      budget : ScalarCompileBudget,
    ) : NativeDiagnostic?
      unless certificate.class == OwnerContextCertificate && proof.class == FreshRootClassOwner &&
             proof.declaration_ref == owner.ref && proof.owned_by?(certificate)
        return NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "owner proof does not match its declaration",
          owner.span
        )
      end

      unless owner.kind.class_def? && children.size == 2
        return NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "owner declaration must have one path and one nominal body",
          owner.span
        )
      end
      path = tree.resolve(children[0])
      unless path.ref == proof.name_path_ref && path.kind.path? && path.child_count == 1
        return NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "owner proof does not match the source class path",
          owner.span
        )
      end
      budget.consume!(path.span, path.child_count)
      path_children = path.children
      unless path_children.first == proof.name_ref
        return NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "owner proof does not match the source class path",
          owner.span
        )
      end

      unless event && event.not_nil!.state.registered? && event.not_nil!.slot_id
        return NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "class registration is not a direct resolved nominal event",
          owner.span
        )
      end
      charge_count!(budget, owner.span, event.not_nil!.footprint_count.to_i64)
      unless event.not_nil!.footprints.empty?
        return NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "class registration is not a direct resolved nominal event",
          owner.span
        )
      end
      slot_id = event.not_nil!.slot_id.not_nil!
      slot = snapshot.slot_for_declaration(owner.ref)
      unless slot && slot.not_nil!.id == slot_id && slot.not_nil!.name == proof.name &&
             slot.not_nil!.kind.class? && slot.not_nil!.generic_header.nil? &&
             slot.not_nil!.parent_slot_id == 0_i64 && slot.not_nil!.namespace_ref.id == slot.not_nil!.id &&
             slot.not_nil!.namespace_ref.owned_by?(snapshot.snapshot_id)
        return NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "class is not a unique fresh root nominal slot",
          owner.span
        )
      end

      charge_count!(budget, owner.span, slot.not_nil!.contribution_count.to_i64)
      contributions = slot.not_nil!.contributions
      contribution = contributions.first?
      charge_count!(budget, owner.span, path.child_count.to_i64)
      event_path_refs = event.not_nil!.path_segment_refs
      unless contributions.size == 1 && contribution && contribution.node_ref == owner.ref &&
             contribution.name_path_ref == path.ref && contribution.source_revision.same?(parse_result.revision) &&
             contribution.arena_id == tree.arena_id && same_span?(contribution.span, owner.span) &&
             contribution.event_ordinal == event.not_nil!.event_ordinal && event_path_refs == path_children
        return NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "nominal slot contribution does not match the exact source owner",
          owner.span
        )
      end
      nil
    rescue ex : ArgumentError | IndexError
      NativeDiagnostic.new(
        NativeDiagnosticCode::InvalidScalarTree,
        "nominal owner registration failed source binding",
        owner.span
      )
    end

    private def self.int32_type_path?(
      tree : SyntaxTree,
      node : SyntaxNode,
      budget : ScalarCompileBudget? = nil,
    ) : Bool
      return false unless node.kind.path? && !node.path_is_absolute && node.child_count == 1

      charge_count!(budget, node.span, node.child_count.to_i64)
      segment = tree.resolve(node.children.first)
      segment.kind.path_segment? && segment.name == "Int32"
    end

    private def validate_record_signature!(
      record : NominalStaticMethodRecord,
      tree : SyntaxTree,
      budget : ScalarCompileBudget? = nil,
    ) : Nil
      definition = tree.resolve(record.definition_ref)
      signature = tree.resolve(record.signature_ref)
      unless record.parameter_count.in?(0, 1)
        raise ArgumentError.new("nominal method parameter count is outside the admitted source profile")
      end
      charge_count!(budget, record.definition_span, definition.child_count.to_i64 + signature.child_count.to_i64)
      definition_children = definition.children
      signature_children = signature.children
      unless definition.kind.method_def? && definition_children.size == 3 &&
             definition_children[0] == record.receiver_ref && definition_children[1] == record.signature_ref &&
             definition_children[2] == record.body_source_ref && signature.kind.method_signature? &&
             record.parameter_count.in?(0, 1) && signature_children.size == record.parameter_count + 1
        raise ArgumentError.new("nominal method signature differs from its ordered parameter record")
      end

      charge_count!(budget, record.definition_span, record.parameter_count.to_i64 + 1_i64)
      parameters = record.parameters
      parameters.each_with_index do |parameter, index|
        unless parameter.class == ScalarParameter && parameter.value_type == ScalarValueType::Int32 &&
               parameter.syntax_ref.class == NodeRef
          raise ArgumentError.new("nominal method parameter record is not an exact Int32 source fact")
        end
        begin
          parameter.name_span.validate_for!(tree.revision)
          parameter.syntax_ref.validate_for!(tree.arena_id, @node_count)
        rescue ArgumentError
          raise ArgumentError.new("nominal method parameter ref or span is not owned by its exact source signature")
        end
        syntax_parameter = begin
          tree.resolve(signature_children[index])
        rescue ArgumentError | IndexError
          raise ArgumentError.new("nominal method signature parameter ref is not source-owned")
        end
        unless syntax_parameter.class == SyntaxNode && syntax_parameter.ref == parameter.syntax_ref &&
               syntax_parameter.kind.method_parameter? && syntax_parameter.child_count == 1 &&
               syntax_parameter.name == parameter.name && syntax_parameter.name_span.try { |span| same_span?(span, parameter.name_span) } == true
          raise ArgumentError.new("nominal method parameter fact differs from its exact MethodParameter source node")
        end
        charge_count!(budget, record.definition_span, syntax_parameter.child_count.to_i64)
        restriction = tree.resolve(syntax_parameter.children.first)
        unless restriction.class == SyntaxNode && source_int32_type_path?(tree, restriction, budget)
          raise ArgumentError.new("nominal method parameter source restriction is not the exact Int32 type")
        end
      end

      result = tree.resolve(signature_children.last)
      unless source_int32_type_path?(tree, result, budget)
        raise ArgumentError.new("nominal method source result differs from its Int32 record")
      end

      # A parameterless record has no parameter/local-slot binding to check;
      # avoid allocating defensive copies of the complete body-local vectors.
      return if parameters.empty?

      local_count = record.body.local_count
      charge_scaled!(budget, record.definition_span, local_count.to_i64, 2_i64)
      names = record.body.local_names
      types = record.body.local_types
      unless names.size == types.size && names.size == record.body.local_count && names.size >= parameters.size
        raise ArgumentError.new("nominal method body local metadata is incomplete")
      end
      parameters.each_with_index do |parameter, index|
        unless names[index] == parameter.name && types[index] == parameter.value_type
          raise ArgumentError.new("nominal method parameter slots must match the ordered source signature")
        end
      end
    end

    private def self.top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [tree.root]
    end

    private def self.same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def self.unavailable(
      code : NativeDiagnosticCode,
      message : String,
      range : SourceSpan? = nil,
    ) : NominalStaticMethodIndexUnavailable
      NominalStaticMethodIndexUnavailable.new(NativeDiagnostic.new(code, message, range))
    end

    private def top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [tree.root]
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def source_int32_type_path?(
      tree : SyntaxTree,
      node : SyntaxNode,
      budget : ScalarCompileBudget? = nil,
    ) : Bool
      return false unless node.kind.path? && !node.path_is_absolute && node.child_count == 1

      charge_count!(budget, node.span, node.child_count.to_i64)
      segment = tree.resolve(node.children.first)
      segment.kind.path_segment? && segment.name == "Int32"
    end

    private def self.charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end

    private def self.charge_scaled!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64, factor : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if factor <= 0 || count > ScalarCompileBudget::MAX_ITEMS.to_i64 / factor
      charge_count!(budget, span, count * factor)
    end

    private def charge_count!(budget : ScalarCompileBudget?, span : SourceSpan, count : Int64) : Nil
      return unless budget
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end

    private def charge_scaled!(budget : ScalarCompileBudget?, span : SourceSpan, count : Int64, factor : Int64) : Nil
      return unless budget
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if factor <= 0 || count > ScalarCompileBudget::MAX_ITEMS.to_i64 / factor
      charge_count!(budget, span, count * factor)
    end

    private def unresolved(message : String, range : SourceSpan) : NominalStaticMethodResolution
      NominalStaticMethodResolution.new(
        nil,
        nil,
        [] of ScalarValueType,
        NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, message, range),
      )
    end
  end

  private struct PreparedNominalMethod
    getter owner_proof : FreshRootClassOwner
    getter owner_ref : NodeRef
    getter owner_name : String
    getter owner_span : SourceSpan
    getter definition_ref : NodeRef
    getter definition_name : String
    getter definition_name_span : SourceSpan
    getter definition_span : SourceSpan
    getter receiver_ref : NodeRef
    getter signature_ref : NodeRef
    getter body_source_ref : NodeRef
    getter body_source_span : SourceSpan
    getter body_sequence_span : SourceSpan
    @parameters : Array(ScalarParameter)
    @body_statements : Array(NodeRef)

    def initialize(
      @owner_proof : FreshRootClassOwner,
      @owner_ref : NodeRef,
      @owner_name : String,
      @owner_span : SourceSpan,
      @definition_ref : NodeRef,
      @definition_name : String,
      @definition_name_span : SourceSpan,
      @definition_span : SourceSpan,
      @receiver_ref : NodeRef,
      @signature_ref : NodeRef,
      @body_source_ref : NodeRef,
      @body_source_span : SourceSpan,
      parameters : Array(ScalarParameter),
      body_statements : Array(NodeRef),
      @body_sequence_span : SourceSpan,
    )
      @parameters = parameters.dup
      @body_statements = body_statements.dup
    end

    def parameters : Array(ScalarParameter)
      @parameters.dup
    end

    def parameter_count : Int32
      @parameters.size
    end

    def body_statement_count : Int32
      @body_statements.size
    end

    def body_statements : Array(NodeRef)
      @body_statements.dup
    end
  end
end
