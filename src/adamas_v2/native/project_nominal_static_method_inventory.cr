require "../semantic/project_nominal_index"
require "../semantic/owner_context_certificate"
require "./project_source_origin"
require "./nominal_static_method_index"

module AdamasV2
  # Issuer identity is private to this module. Entries can be copied as values,
  # but only this inventory's issuer can make an entry authenticatable here.
  private class ProjectNominalStaticMethodInventoryOwner
    def self.issue : ProjectNominalStaticMethodInventoryOwner
      new
    end

    private def initialize
    end
  end

  class ProjectNominalStaticMethodInventoryError < ArgumentError
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
      super(@diagnostic.message)
    end
  end

  # A project entry joins one canonical project class contribution with the
  # already source-authenticated local nominal-method record. The method ref
  # remains owned by the local index and never becomes a FunctionRef.
  class ProjectNominalStaticMethodEntry
    getter slot : ProjectNominalSlotView
    getter source_owner_ref : ProjectNominalNodeRef
    getter origin : ProjectSourceOrigin
    getter method_index : NominalStaticMethodIndex
    getter method_record : NominalStaticMethodRecord

    @issuer : ProjectNominalStaticMethodInventoryOwner

    private def initialize(
      @issuer : ProjectNominalStaticMethodInventoryOwner,
      @slot : ProjectNominalSlotView,
      @source_owner_ref : ProjectNominalNodeRef,
      @origin : ProjectSourceOrigin,
      @method_index : NominalStaticMethodIndex,
      @method_record : NominalStaticMethodRecord,
    )
    end

    # Public for the same-module adversary probe: a newly issued value must not
    # be accepted by an existing inventory even if all visible fields match.
    def self.issue(
      issuer : ProjectNominalStaticMethodInventoryOwner,
      slot : ProjectNominalSlotView,
      source_owner_ref : ProjectNominalNodeRef,
      origin : ProjectSourceOrigin,
      method_index : NominalStaticMethodIndex,
      method_record : NominalStaticMethodRecord,
    ) : ProjectNominalStaticMethodEntry
      new(issuer, slot, source_owner_ref, origin, method_index, method_record)
    end

    def same_binding?(
      other : ProjectNominalStaticMethodEntry,
      budget : ScalarCompileBudget? = nil,
    ) : Bool
      return false unless other.class == ProjectNominalStaticMethodEntry && issued_by?(other.@issuer)
      return false unless @method_record.parameter_count == other.@method_record.parameter_count
      count = @method_record.parameter_count
      budget.try(&.consume!(@method_record.definition_span, count * 2)) if count > 0

      @slot.same?(other.@slot) && @source_owner_ref == other.@source_owner_ref &&
        @origin.same?(other.@origin) &&
        @method_index.parse_result.same?(other.@method_index.parse_result) &&
        @method_index.syntax_tree.same?(other.@method_index.syntax_tree) &&
        @method_index.table_owner.same?(other.@method_index.table_owner) &&
        @method_index.certificate.same?(other.@method_index.certificate) &&
        @method_record.owner_proof.owned_by?(@method_index.certificate) &&
        other.@method_record.owner_proof.owned_by?(other.@method_index.certificate) &&
        @method_record.owner_proof.declaration_ref == other.@method_record.owner_proof.declaration_ref &&
        @method_record.owner_proof.name_path_ref == other.@method_record.owner_proof.name_path_ref &&
        @method_record.owner_proof.name_ref == other.@method_record.owner_proof.name_ref &&
        @method_record.owner_proof.name == other.@method_record.owner_proof.name &&
        @method_record.reference == other.@method_record.reference &&
        @method_record.owner_declaration_ref == other.@method_record.owner_declaration_ref &&
        @method_record.owner_name == other.@method_record.owner_name &&
        same_source_span?(@method_record.owner_span, other.@method_record.owner_span) &&
        @method_record.definition_ref == other.@method_record.definition_ref &&
        @method_record.definition_name == other.@method_record.definition_name &&
        same_source_span?(@method_record.definition_name_span, other.@method_record.definition_name_span) &&
        same_source_span?(@method_record.definition_span, other.@method_record.definition_span) &&
        @method_record.signature_ref == other.@method_record.signature_ref &&
        @method_record.receiver_ref == other.@method_record.receiver_ref &&
        @method_record.body_source_ref == other.@method_record.body_source_ref &&
        same_source_span?(@method_record.body_source_span, other.@method_record.body_source_span) &&
        @method_record.result_type == other.@method_record.result_type &&
        @method_record.body.same?(other.@method_record.body) &&
        same_parameters?(@method_record.parameters, other.@method_record.parameters)
    end

    def issued_by?(issuer : ProjectNominalStaticMethodInventoryOwner) : Bool
      issuer.class == ProjectNominalStaticMethodInventoryOwner && @issuer.same?(issuer)
    end

    private def same_parameters?(left : Array(ScalarParameter), right : Array(ScalarParameter)) : Bool
      return false unless left.size == right.size

      left.each_with_index.all? do |parameter, index|
        other = right[index]
        next false unless parameter.class == ScalarParameter && other.class == ScalarParameter
        begin
          parameter.name_span.validate_for!(@origin.revision)
          other.name_span.validate_for!(@origin.revision)
        rescue ArgumentError
          next false
        end
        parameter.name == other.name && parameter.value_type == other.value_type &&
          parameter.name_span.start_byte == other.name_span.start_byte &&
          parameter.name_span.end_byte == other.name_span.end_byte &&
          parameter.syntax_ref == other.syntax_ref
      end
    end

    private def same_source_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.validate_for!(@origin.revision)
      right.validate_for!(@origin.revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end
  end

  # Exact-source index for the one currently admitted project corridor:
  # root -> one required helper -> one unique direct helper ClassDef -> one
  # direct public self method with zero or one typed Int32 parameter. Unsupported method bodies remain
  # governed by the existing NominalStaticMethodIndex and ScalarLowerer.
  class ProjectNominalStaticMethodInventory
    getter source_origins : ProjectSourceOrigins
    getter project_snapshot : ProjectNominalIndexSnapshot

    @issuer : ProjectNominalStaticMethodInventoryOwner
    @entries : Array(ProjectNominalStaticMethodEntry)

    private def initialize(
      @source_origins : ProjectSourceOrigins,
      @project_snapshot : ProjectNominalIndexSnapshot,
      @issuer : ProjectNominalStaticMethodInventoryOwner,
      entries : Array(ProjectNominalStaticMethodEntry),
    )
      @entries = entries.dup
    end

    def self.build(
      source_origins : ProjectSourceOrigins,
      project_budget : ProjectNominalIndexBudget,
      scalar_budget : ScalarCompileBudget,
    ) : ProjectNominalStaticMethodInventory
      unless source_origins.class == ProjectSourceOrigins &&
             project_budget.class == ProjectNominalIndexBudget &&
             scalar_budget.class == ScalarCompileBudget
        raise ArgumentError.new("project nominal methods require exact sealed inputs and budgets")
      end

      project_build = ProjectNominalIndexBuilder.build(source_origins.parsed_snapshot, project_budget)
      project_snapshot = case project_build
                         when ProjectNominalIndexed
                           project_build.snapshot
                         when ProjectNominalUnavailable
                           code = project_build.reason.budget_exceeded? ? NativeDiagnosticCode::BudgetExceeded : NativeDiagnosticCode::UnsupportedSyntax
                           raise inventory_error(code, "project nominal method snapshot unavailable: #{project_build.message}")
                         when ProjectNominalRejected
                           diagnostic = project_build.diagnostics.first?
                           message = diagnostic.try(&.message) || "project nominal input was rejected"
                           span = case diagnostic
                                  when ProjectNominalInputDiagnostic
                                    diagnostic.span
                                  when ProjectNominalRegistrationDiagnostic
                                    diagnostic.rejected_span
                                  else
                                    nil
                                  end
                           raise inventory_error(
                             NativeDiagnosticCode::UnsupportedSyntax,
                             "project nominal method snapshot rejected: #{message}",
                             span,
                           )
                         else
                           raise inventory_error(NativeDiagnosticCode::InvalidScalarTree, "project nominal method snapshot returned an unknown result")
                         end

      facts = [] of Tuple(ProjectSourceOrigin, SyntaxNode, ProjectNominalSlotView)
      seen_slots = [] of ProjectNominalSlotView
      source_origins.origins.each do |origin|
        root_span = origin.tree.resolve(origin.tree.root).span
        charge!(scalar_budget, root_span, origin.tree.node_count.to_i64)
        origin.tree.nodes.each do |node|
          next unless node.kind.class_def?

          qualified = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, node.ref)
          slot = project_snapshot.slot_for_declaration(qualified)
          unless slot && slot.class == ProjectNominalSlotView &&
                 slot.namespace_ref.class == ProjectNominalNamespaceRef &&
                 slot.namespace_ref.owned_by?(project_snapshot.identity) &&
                 project_snapshot.slot_for_namespace(slot.namespace_ref).try(&.same?(slot)) == true
            raise inventory_error(
              NativeDiagnosticCode::UnsupportedSyntax,
              "class declaration is not a canonical project nominal contribution",
              node.span,
            )
          end

          if seen_slots.any? { |seen| seen.same?(slot) }
            raise inventory_error(
              NativeDiagnosticCode::UnsupportedSyntax,
              "duplicate project static-method class contribution",
              node.span,
            )
          end
          seen_slots << slot
          facts << {origin, node, slot}
        end
      end

      issuer = ProjectNominalStaticMethodInventoryOwner.issue
      if facts.empty?
        return new(source_origins, project_snapshot, issuer, [] of ProjectNominalStaticMethodEntry)
      end

      unless source_origins.origin_count == 2 && source_origins.require_edge_count == 1
        fact = facts.first
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "cross-unit nominal scalar methods require exactly two units and one resolved require edge",
          fact[1].span,
        )
      end
      unless facts.size == 1
        fact = facts[1]
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "cross-unit nominal scalar methods require one unique direct class contribution",
          fact[1].span,
        )
      end

      origin, owner_node, slot = facts.first
      root = source_origins.root_origin
      unless source_origins.owns?(origin) && !origin.same?(root) && top_level_refs(origin.tree).includes?(owner_node.ref)
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "the unique nominal method owner must be a direct dependency ClassDef",
          owner_node.span,
        )
      end

      owner_path = direct_class_children(origin, owner_node)[0]
      unless !owner_path.path_is_absolute && owner_path.children.size == 1
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal method owner must use one relative root path segment",
          owner_path.span,
        )
      end
      owner_segment = origin.tree.resolve(owner_path.children.first)
      owner_name = owner_segment.name
      unless owner_segment.kind.path_segment? && owner_name && !owner_name.empty?
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal method owner path must contain one source-owned name",
          owner_path.span,
        )
      end

      root_slot = project_snapshot.slot_for_namespace(project_snapshot.root_namespace_ref)
      contributions = slot.contributions
      unless slot.kind.class? && slot.name == owner_name && slot.parent_slot_id == root_slot.try(&.id) &&
             slot.generic_header.nil? && contributions.size == 1
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal method owner must be one unique non-generic root class slot",
          owner_node.span,
        )
      end
      contribution = contributions.first
      owner_ref = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, owner_node.ref)
      unless contribution.declaration_ref == owner_ref &&
             contribution.name_path_ref.unit_key == origin.unit_key &&
             contribution.name_path_ref.source_revision.same?(origin.revision) &&
             contribution.name_path_ref.arena_id.same?(origin.tree.arena_id) &&
             contribution.name_path_ref.node_ref == owner_path.ref &&
             same_span?(contribution.span, owner_node.span, origin.revision)
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal method owner must have one exact source contribution",
          owner_node.span,
        )
      end
      validate_registered_root_event!(project_snapshot, origin, owner_node, slot, owner_segment)

      method_index = build_local_method_index(origin, scalar_budget)
      records = method_index.records
      unless records.size == 1 && records.first.owner_declaration_ref == owner_node.ref &&
             records.first.owner_name == owner_name
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal method owner must contain one independently indexed direct method",
          owner_node.span,
        )
      end

      entry = ProjectNominalStaticMethodEntry.issue(
        issuer,
        slot,
        owner_ref,
        origin,
        method_index,
        records.first,
      )
      inventory = new(source_origins, project_snapshot, issuer, [entry])
      inventory.authenticate_entry!(entry, scalar_budget)
      inventory
    end

    def entry_count : Int32
      @entries.size
    end

    def entries : Array(ProjectNominalStaticMethodEntry)
      @entries.dup
    end

    def authenticate_entry!(
      entry : ProjectNominalStaticMethodEntry,
      budget : ScalarCompileBudget? = nil,
    ) : Nil
      unless entry.class == ProjectNominalStaticMethodEntry && entry.issued_by?(@issuer)
        raise ArgumentError.new("project method entry was not issued by this exact inventory")
      end

      origin = entry.origin
      owner_ref = entry.source_owner_ref
      unless origin.class == ProjectSourceOrigin && @source_origins.owns?(origin) &&
             owner_ref.class == ProjectNominalNodeRef && owner_ref.unit_key == origin.unit_key &&
             owner_ref.source_revision.same?(origin.revision) && owner_ref.arena_id.same?(origin.tree.arena_id)
        raise ArgumentError.new("project method entry has a foreign source owner")
      end

      canonical = @project_snapshot.slot_for_declaration(owner_ref)
      unless entry.slot.class == ProjectNominalSlotView && canonical.try(&.same?(entry.slot)) == true &&
             entry.slot.namespace_ref.owned_by?(@project_snapshot.identity) &&
             @project_snapshot.slot_for_namespace(entry.slot.namespace_ref).try(&.same?(entry.slot)) == true
        raise ArgumentError.new("project method entry has a copied or foreign nominal slot")
      end

      contribution = entry.slot.contributions
      unless contribution.size == 1 && contribution.first.declaration_ref == owner_ref
        raise ArgumentError.new("project method entry does not own the unique source contribution")
      end

      owner_node = origin.tree.resolve(owner_ref.node_ref)
      index = entry.method_index
      record = entry.method_record
      unless owner_node.kind.class_def? && index.class == NominalStaticMethodIndex &&
             record.class == NominalStaticMethodRecord && index.parse_result.same?(origin.parsed) &&
             index.syntax_tree.same?(origin.tree) && index.revision.same?(origin.revision) &&
             record.owner_declaration_ref == owner_node.ref && record.owner_name == entry.slot.name &&
             record.body.revision.same?(origin.revision) && record.body.result_type == ScalarValueType::Int32
        raise ArgumentError.new("project method entry differs from its exact local method record")
      end

      validate_parameter_sources!(origin, record, budget)

      index.validate_publication!(origin.parsed, origin.revision, origin.tree, index.snapshot, index.certificate, budget)
      resolved = index.resolve(record.reference)
      unless resolved == record
        raise ArgumentError.new("project method entry record is not the local index's exact record")
      end
    end

    def resolve_method!(
      reference : NominalStaticMethodRef,
      budget : ScalarCompileBudget? = nil,
    ) : ProjectNominalStaticMethodEntry
      unless reference.class == NominalStaticMethodRef
        raise ArgumentError.new("project method lookup requires an exact method reference")
      end

      @entries.each do |entry|
        next unless entry.method_record.reference == reference
        authenticate_entry!(entry, budget)
        entry.method_index.resolve(reference)
        return entry
      end
      raise ArgumentError.new("method reference is not in this project inventory")
    end

    def resolve!(
      path_ref : ProjectNominalNodeRef,
      namespace : ProjectNominalNamespaceRef,
      claim : ProjectNominalPathFound,
      budget : ScalarCompileBudget? = nil,
    ) : ProjectNominalStaticMethodEntry
      unless path_ref.class == ProjectNominalNodeRef && namespace.class == ProjectNominalNamespaceRef &&
             claim.class == ProjectNominalPathFound
        raise ArgumentError.new("project method resolution requires exact path, namespace, and query claim values")
      end

      root = @source_origins.root_origin
      unless path_ref.unit_key == root.unit_key && path_ref.source_revision.class == SourceRevision &&
             path_ref.source_revision.same?(root.revision) && path_ref.arena_id.same?(root.tree.arena_id) &&
             namespace.owned_by?(@project_snapshot.identity) && @project_snapshot.root_namespace?(namespace) &&
             claim.snapshot_id.same?(@project_snapshot.identity) && claim.slot.class == ProjectNominalSlotView
        raise ArgumentError.new("project method query belongs to another source or nominal snapshot")
      end

      root.tree.resolve(path_ref.node_ref)
      query = @project_snapshot.query_nominal_path(path_ref, namespace, ProjectNominalLookupMode::NominalPath)
      found = query.as?(ProjectNominalPathFound) || raise ArgumentError.new("project method receiver is not a known nominal path")
      found_canonical = @project_snapshot.slot_for_namespace(found.slot.namespace_ref)
      unless found.snapshot_id.same?(@project_snapshot.identity) && found.slot.class == ProjectNominalSlotView &&
             found.slot.namespace_ref.class == ProjectNominalNamespaceRef &&
             found.slot.namespace_ref.owned_by?(@project_snapshot.identity) &&
             found_canonical.try(&.same?(found.slot)) == true && found.slot.same?(claim.slot)
        raise ArgumentError.new("project method query claim is stale, copied, or foreign")
      end

      entry = @entries.find { |candidate| candidate.slot.same?(found.slot) }
      raise ArgumentError.new("project method receiver has no authenticated direct method") unless entry
      entry = entry.not_nil!
      authenticate_entry!(entry, budget)
      entry
    end

    def owns_dependency_class?(origin : ProjectSourceOrigin, ref : NodeRef) : Bool
      return false unless origin.class == ProjectSourceOrigin && @source_origins.owns?(origin)
      @entries.any? do |entry|
        entry.origin.same?(origin) && entry.source_owner_ref.node_ref == ref
      end
    end

    private def validate_parameter_sources!(
      origin : ProjectSourceOrigin,
      record : NominalStaticMethodRecord,
      budget : ScalarCompileBudget? = nil,
    ) : Nil
      definition = origin.tree.resolve(record.definition_ref)
      signature = origin.tree.resolve(record.signature_ref)
      definition_children = definition.children
      budget.try(&.consume!(record.definition_span, record.parameter_count)) if record.parameter_count > 0
      parameters = record.parameters
      unless definition.kind.method_def? && definition_children.size == 3 &&
             definition_children[0] == record.receiver_ref && definition_children[1] == record.signature_ref &&
             definition_children[2] == record.body_source_ref && signature.kind.method_signature? &&
             parameters.size.in?(0, 1) && signature.children.size == parameters.size + 1
        raise ArgumentError.new("project method parameter list differs from its exact source definition")
      end

      parameters.each_with_index do |parameter, index|
        unless parameter.class == ScalarParameter && parameter.value_type == ScalarValueType::Int32 &&
               parameter.syntax_ref.class == NodeRef
          raise ArgumentError.new("project method parameter is not an exact Int32 source fact")
        end
        resolved = begin
          parameter.name_span.validate_for!(origin.revision)
          parameter.syntax_ref.validate_for!(origin.tree.arena_id, origin.tree.node_count)
          @source_origins.resolve(origin.ref(parameter.syntax_ref))
        rescue ArgumentError | IndexError
          raise ArgumentError.new("project method parameter source ref or span is not owned by its sealed origin")
        end
        source_parameter = resolved.node
        unless resolved.origin.same?(origin) && source_parameter.class == SyntaxNode &&
               source_parameter.ref == signature.children[index] && source_parameter.ref == parameter.syntax_ref &&
               source_parameter.kind.method_parameter? && source_parameter.children.size == 1 &&
               source_parameter.name == parameter.name &&
               source_parameter.name_span.try { |span| same_project_span?(span, parameter.name_span, origin.revision) } == true
          raise ArgumentError.new("project method parameter fact differs from its exact sealed MethodParameter")
        end

        restriction = origin.tree.resolve(source_parameter.children.first)
        unless int32_type_path?(origin.tree, restriction)
          raise ArgumentError.new("project method parameter restriction is not the exact Int32 source type")
        end
      end

      result = origin.tree.resolve(signature.children.last)
      unless int32_type_path?(origin.tree, result)
        raise ArgumentError.new("project method result is not the exact Int32 source type")
      end
    end

    private def int32_type_path?(tree : SyntaxTree, node : SyntaxNode) : Bool
      return false unless node.kind.path? && !node.path_is_absolute && node.children.size == 1

      segment = tree.resolve(node.children.first)
      segment.kind.path_segment? && segment.name == "Int32"
    end

    private def same_project_span?(left : SourceSpan, right : SourceSpan, revision : SourceRevision) : Bool
      left.validate_for!(revision)
      right.validate_for!(revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end

    private def self.build_local_method_index(
      origin : ProjectSourceOrigin,
      budget : ScalarCompileBudget,
    ) : NominalStaticMethodIndex
      nominal_result = NominalIndexBuilder.build(origin.parsed)
      nominal = case nominal_result
                when NominalIndexIndexed
                  nominal_result.index
                when NominalIndexRejected
                  raise inventory_error(
                    NativeDiagnosticCode::UnsupportedSyntax,
                    "dependency class cannot be sealed by the local nominal index",
                    origin.tree.resolve(origin.tree.root).span,
                  )
                else
                  raise inventory_error(
                    NativeDiagnosticCode::UnsupportedSyntax,
                    "dependency class has no supported local nominal index",
                    origin.tree.resolve(origin.tree.root).span,
                  )
                end

      owner_result = OwnerContextIssuer.issue(origin.parsed, nominal)
      certificate = case owner_result
                    when OwnerContextIssued
                      owner_result.certificate
                    when OwnerContextUnavailable
                      raise inventory_error(
                        NativeDiagnosticCode::UnsupportedSyntax,
                        owner_result.message,
                        origin.tree.resolve(origin.tree.root).span,
                      )
                    else
                      raise inventory_error(
                        NativeDiagnosticCode::UnsupportedSyntax,
                        "dependency owner profile is unavailable",
                        origin.tree.resolve(origin.tree.root).span,
                      )
                    end

      method_result = NominalStaticMethodIndex.build(origin.parsed, nominal, certificate, budget)
      case method_result
      when NominalStaticMethodIndexBuilt
        method_result.index
      when NominalStaticMethodIndexUnavailable
        raise ProjectNominalStaticMethodInventoryError.new(method_result.diagnostic)
      else
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "dependency nominal method index is unavailable",
          origin.tree.resolve(origin.tree.root).span,
        )
      end
    end

    private def self.direct_class_children(
      origin : ProjectSourceOrigin,
      owner : SyntaxNode,
    ) : Tuple(SyntaxNode, SyntaxNode)
      unless owner.children.size == 2
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner must have one direct path and body", owner.span)
      end
      path = origin.tree.resolve(owner.children[0])
      body = origin.tree.resolve(owner.children[1])
      unless path.kind.path? && body.kind.nominal_body?
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner must have one direct path and body", owner.span)
      end
      {path, body}
    end

    private def self.validate_registered_root_event!(
      snapshot : ProjectNominalIndexSnapshot,
      origin : ProjectSourceOrigin,
      owner : SyntaxNode,
      slot : ProjectNominalSlotView,
      owner_segment : SyntaxNode,
    ) : Nil
      event = snapshot.events.find do |candidate|
        candidate.source_ref.unit_key == origin.unit_key &&
          candidate.source_ref.source_revision.same?(origin.revision) &&
          candidate.source_ref.arena_id.same?(origin.tree.arena_id) &&
          candidate.source_ref.node_ref == owner.ref
      end
      unless event && event.state.registered? && event.slot_id == slot.id &&
             event.path_segment_refs.size == 1 && event.path_segment_refs.first.node_ref == owner_segment.ref
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal owner event is not a direct registered root contribution",
          owner.span,
        )
      end
    end

    private def self.top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [tree.root]
    end

    private def self.same_span?(left : SourceSpan, right : SourceSpan, revision : SourceRevision) : Bool
      left.validate_for!(revision)
      right.validate_for!(revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end

    private def self.charge!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end

    private def self.inventory_error(
      code : NativeDiagnosticCode,
      message : String,
      span : SourceSpan? = nil,
    ) : ProjectNominalStaticMethodInventoryError
      ProjectNominalStaticMethodInventoryError.new(NativeDiagnostic.new(code, message, span))
    end
  end
end
