require "../semantic/project_nominal_index"
require "../semantic/owner_context_certificate"
require "./project_source_origin"
require "./nominal_static_method_index"

module AdamasV2
  alias ProjectNominalStaticMethodOwnerFact = Tuple(ProjectSourceOrigin, SyntaxNode, ProjectNominalSlotView, ProjectNominalNodeRef)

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
      budget.try(&.consume!(@method_record.definition_span, count * 2 + 2))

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
  # root -> one required helper -> multiple unique direct helper ClassDefs,
  # each with exactly one direct public self method and zero or one typed
  # Int32 parameter. Unsupported method bodies remain governed by the existing
  # NominalStaticMethodIndex and ScalarLowerer.
  class ProjectNominalStaticMethodInventory
    getter source_origins : ProjectSourceOrigins
    getter project_snapshot : ProjectNominalIndexSnapshot

    @issuer : ProjectNominalStaticMethodInventoryOwner
    @entries : Array(ProjectNominalStaticMethodEntry)
    @dependency_owner_refs : Hash(ProjectNominalNodeRef, Bool)
    @source_node_bound : Int64

    private def initialize(
      @source_origins : ProjectSourceOrigins,
      @project_snapshot : ProjectNominalIndexSnapshot,
      @issuer : ProjectNominalStaticMethodInventoryOwner,
      entries : Array(ProjectNominalStaticMethodEntry),
      @dependency_owner_refs : Hash(ProjectNominalNodeRef, Bool),
      @source_node_bound : Int64,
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

      root_origin = source_origins.root_origin
      root_span = root_origin.tree.resolve(root_origin.tree.root).span
      charge!(scalar_budget, root_span, source_origins.origin_count.to_i64)
      origins = source_origins.origins
      source_node_bound = 0_i64
      origins.each do |origin|
        count = origin.tree.node_count
        if count > ScalarCompileBudget::MAX_ITEMS.to_i64 - source_node_bound
          raise ScalarBudgetExceeded.new(root_span)
        end
        source_node_bound += count
      end

      facts = collect_owner_facts(source_origins, project_snapshot, origins, root_origin, scalar_budget)

      issuer = ProjectNominalStaticMethodInventoryOwner.issue
      if facts.empty?
        return new(
          source_origins,
          project_snapshot,
          issuer,
          [] of ProjectNominalStaticMethodEntry,
          {} of ProjectNominalNodeRef => Bool,
          source_node_bound,
        )
      end

      unless source_origins.origin_count == 2 && source_origins.require_edge_count == 1
        fact = facts.first
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "cross-unit nominal scalar methods require exactly two units and one resolved require edge",
          fact[1].span,
        )
      end

      charge!(scalar_budget, root_span, origins.size.to_i64)
      dependency_origin = origins.find { |origin| !origin.same?(root_origin) }
      unless dependency_origin
        fact = facts.first
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner has no direct dependency source", fact[1].span)
      end
      dependency_origin = dependency_origin.not_nil!
      charge!(scalar_budget, root_span, facts.size.to_i64)
      if foreign_fact = facts.find { |fact| !fact[0].same?(dependency_origin) }
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owners must belong to the one direct dependency source", foreign_fact[1].span)
      end

      method_index = build_local_method_index(dependency_origin, scalar_budget)
      charge!(scalar_budget, root_span, method_index.record_count.to_i64)
      records = method_index.records
      unless records.size == facts.size
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "project owner facts do not cover the exact local nominal method records",
          facts.first[1].span,
        )
      end

      entries, joined_owners = join_local_records(dependency_origin, facts, records, method_index, issuer, scalar_budget, root_span)

      charge!(scalar_budget, root_span, entries.size.to_i64)
      inventory = new(source_origins, project_snapshot, issuer, entries, joined_owners, source_node_bound)
      charge!(scalar_budget, root_span, entries.size.to_i64)
      entries.each { |entry| inventory.authenticate_entry!(entry, scalar_budget) }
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

      charge!(budget, entry.method_record.owner_span, entry.slot.contribution_count.to_i64)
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
      charge!(budget, record.definition_span, index.record_count.to_i64)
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

      root = @source_origins.root_origin
      charge!(budget, root.tree.resolve(root.tree.root).span, @entries.size.to_i64)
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

      path_node = root.tree.resolve(path_ref.node_ref)
      query = @project_snapshot.query_nominal_path(path_ref, namespace, ProjectNominalLookupMode::NominalPath)
      found = query.as?(ProjectNominalPathFound) || raise ArgumentError.new("project method receiver is not a known nominal path")
      found_canonical = @project_snapshot.slot_for_namespace(found.slot.namespace_ref)
      unless found.snapshot_id.same?(@project_snapshot.identity) && found.slot.class == ProjectNominalSlotView &&
             found.slot.namespace_ref.class == ProjectNominalNamespaceRef &&
             found.slot.namespace_ref.owned_by?(@project_snapshot.identity) &&
             found_canonical.try(&.same?(found.slot)) == true && found.slot.same?(claim.slot)
        raise ArgumentError.new("project method query claim is stale, copied, or foreign")
      end

      charge!(budget, path_node.span, @entries.size.to_i64)
      entry = @entries.find { |candidate| candidate.slot.same?(found.slot) }
      raise ArgumentError.new("project method receiver has no authenticated direct method") unless entry
      entry = entry.not_nil!
      authenticate_entry!(entry, budget)
      entry
    end

    def owns_dependency_class?(origin : ProjectSourceOrigin, ref : NodeRef) : Bool
      return false unless origin.class == ProjectSourceOrigin && @source_origins.owns?(origin)
      begin
        ref.validate_for!(origin.tree.arena_id, origin.tree.node_count)
        qualified = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, ref)
        @dependency_owner_refs.has_key?(qualified)
      rescue ArgumentError | IndexError
        false
      end
    end

    private def validate_parameter_sources!(
      origin : ProjectSourceOrigin,
      record : NominalStaticMethodRecord,
      budget : ScalarCompileBudget? = nil,
    ) : Nil
      definition = origin.tree.resolve(record.definition_ref)
      signature = origin.tree.resolve(record.signature_ref)
      parameter_count = record.parameter_count
      unless parameter_count.in?(0, 1) && definition.child_count == 3 && signature.child_count == parameter_count + 1
        raise ArgumentError.new("project method parameter list differs from its exact source definition")
      end
      charge!(budget, record.definition_span, definition.child_count.to_i64 + signature.child_count.to_i64 + parameter_count.to_i64 * 3_i64 + 1_i64)
      definition_children = definition.children
      signature_children = signature.children
      parameters = record.parameters
      unless definition.kind.method_def? && definition_children.size == 3 &&
             definition_children[0] == record.receiver_ref && definition_children[1] == record.signature_ref &&
             definition_children[2] == record.body_source_ref && signature.kind.method_signature? &&
             parameters.size == parameter_count && signature_children.size == parameters.size + 1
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
        unless source_parameter.class == SyntaxNode && source_parameter.child_count == 1
          raise ArgumentError.new("project method parameter fact differs from its exact sealed MethodParameter")
        end
        charge!(budget, record.definition_span, source_parameter.child_count.to_i64)
        parameter_children = source_parameter.children
        unless resolved.origin.same?(origin) && source_parameter.class == SyntaxNode &&
               source_parameter.ref == signature_children[index] && source_parameter.ref == parameter.syntax_ref &&
               source_parameter.kind.method_parameter? && parameter_children.size == 1 &&
               source_parameter.name == parameter.name &&
               source_parameter.name_span.try { |span| same_project_span?(span, parameter.name_span, origin.revision) } == true
          raise ArgumentError.new("project method parameter fact differs from its exact sealed MethodParameter")
        end

        restriction = origin.tree.resolve(parameter_children.first)
        unless int32_type_path?(origin.tree, restriction, budget)
          raise ArgumentError.new("project method parameter restriction is not the exact Int32 source type")
        end
      end

      result = origin.tree.resolve(signature_children.last)
      unless int32_type_path?(origin.tree, result, budget)
        raise ArgumentError.new("project method result is not the exact Int32 source type")
      end
    end

    private def int32_type_path?(
      tree : SyntaxTree,
      node : SyntaxNode,
      budget : ScalarCompileBudget? = nil,
    ) : Bool
      return false unless node.kind.path? && !node.path_is_absolute && node.child_count == 1

      charge!(budget, node.span, node.child_count.to_i64)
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

    private def charge!(budget : ScalarCompileBudget?, span : SourceSpan, count : Int64) : Nil
      return unless budget
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end

    private def self.collect_owner_facts(
      source_origins : ProjectSourceOrigins,
      project_snapshot : ProjectNominalIndexSnapshot,
      origins : Array(ProjectSourceOrigin),
      root_origin : ProjectSourceOrigin,
      budget : ScalarCompileBudget,
    ) : Array(ProjectNominalStaticMethodOwnerFact)
      root_span = root_origin.tree.resolve(root_origin.tree.root).span
      charge_scaled!(budget, root_span, project_snapshot.event_count.to_i64, 2_i64)
      events_by_owner = {} of ProjectNominalNodeRef => ProjectNominalIndexEvent
      project_snapshot.events.each do |event|
        unless event.source_ref.class == ProjectNominalNodeRef && !events_by_owner.has_key?(event.source_ref)
          raise inventory_error(NativeDiagnosticCode::InvalidScalarTree, "project nominal events must have unique exact source owners", root_span)
        end
        events_by_owner[event.source_ref] = event
      end

      facts = [] of ProjectNominalStaticMethodOwnerFact
      seen_slots = {} of Int64 => Bool
      origins.each do |origin|
        tree = origin.tree
        root = tree.resolve(tree.root)
        top_level_count = root.kind.nop? ? 0_i64 : root.kind.expressions? ? root.child_count.to_i64 : 1_i64
        charge_scaled!(budget, root.span, top_level_count, 3_i64)
        refs = top_level_refs(tree)
        direct_refs = {} of NodeRef => Bool
        refs.each { |ref| direct_refs[ref] = true }

        # A nested class must not disappear merely because the project join
        # considers only direct declarations. The nodes getter is defensive.
        charge_scaled!(budget, root.span, tree.node_count, 2_i64)
        tree.nodes.each do |node|
          next unless node.kind.class_def?
          unless direct_refs.has_key?(node.ref)
            raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "only direct root classes can contribute nominal method records", node.span)
          end
        end

        owner_refs = [] of NodeRef
        refs.each do |ref|
          owner_refs << ref if tree.resolve(ref).kind.class_def?
        end
        charge!(budget, root.span, owner_refs.size.to_i64)
        owner_refs.each do |owner_ref|
          owner = tree.resolve(owner_ref)
          facts << validate_owner_fact!(source_origins, project_snapshot, origin, root_origin, owner, events_by_owner, seen_slots, budget)
        end
      end
      facts
    end

    private def self.validate_owner_fact!(
      source_origins : ProjectSourceOrigins,
      project_snapshot : ProjectNominalIndexSnapshot,
      origin : ProjectSourceOrigin,
      root_origin : ProjectSourceOrigin,
      owner : SyntaxNode,
      events_by_owner : Hash(ProjectNominalNodeRef, ProjectNominalIndexEvent),
      seen_slots : Hash(Int64, Bool),
      budget : ScalarCompileBudget,
    ) : ProjectNominalStaticMethodOwnerFact
      charge!(budget, owner.span, 1_i64)
      owner_ref = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, owner.ref)
      unless source_origins.owns?(origin) && owner.kind.class_def?
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owners must be direct classes in a sealed source origin", owner.span)
      end

      slot = project_snapshot.slot_for_declaration(owner_ref)
      unless slot && slot.not_nil!.class == ProjectNominalSlotView &&
             slot.not_nil!.namespace_ref.class == ProjectNominalNamespaceRef &&
             slot.not_nil!.namespace_ref.owned_by?(project_snapshot.identity) &&
             project_snapshot.slot_for_namespace(slot.not_nil!.namespace_ref).try(&.same?(slot.not_nil!)) == true
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner is not an exact canonical project class slot", owner.span)
      end
      slot = slot.not_nil!

      if slot.contribution_count > 1
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "duplicate project static-method class contribution", owner.span)
      end
      charge!(budget, owner.span, 1_i64)
      if seen_slots.has_key?(slot.id)
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "duplicate project static-method class contribution", owner.span)
      end
      seen_slots[slot.id] = true

      unless !origin.same?(root_origin) && slot.kind.class? && slot.generic_header.nil? &&
             slot.parent_slot_id == 0_i64 && slot.namespace_ref.id == slot.id
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner is not a unique nongeneric root class slot", owner.span)
      end

      owner_path, owner_body = direct_class_children(origin, owner, budget)
      unless owner_path.child_count == 1 && !owner_path.path_is_absolute && owner_body.kind.nominal_body?
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner must have one direct root path and body", owner.span)
      end
      charge!(budget, owner_path.span, owner_path.child_count.to_i64)
      path_segment = origin.tree.resolve(owner_path.children.first)
      unless path_segment.kind.path_segment? && path_segment.name == slot.name
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner path differs from its canonical root slot", owner_path.span)
      end
      charge!(budget, owner_path.span, 1_i64)
      path_ref = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, owner_path.ref)

      charge!(budget, owner.span, slot.contribution_count.to_i64)
      contributions = slot.contributions
      contribution = contributions.first?
      unless contributions.size == 1 && contribution && contribution.declaration_ref == owner_ref &&
             contribution.name_path_ref == path_ref &&
             contribution.source_revision.same?(origin.revision) && contribution.declaration_ref.arena_id.same?(origin.tree.arena_id) &&
             same_span?(contribution.span, owner.span, origin.revision)
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner is not the exact unique source contribution", owner.span)
      end
      contribution = contribution.not_nil!

      event = events_by_owner[owner_ref]?
      unless event && contribution.event_ordinal == event.source_event_ordinal &&
             contribution.project_event_ordinal == event.project_event_ordinal
        raise inventory_error(NativeDiagnosticCode::InvalidScalarTree, "project nominal event differs from its canonical owner contribution", owner.span)
      end
      validate_registered_root_event!(event, owner_ref, origin, owner, slot, owner_path, path_segment, budget)
      charge!(budget, owner.span, 1_i64)
      {origin, owner, slot, owner_ref}
    end

    private def self.join_local_records(
      dependency_origin : ProjectSourceOrigin,
      facts : Array(ProjectNominalStaticMethodOwnerFact),
      records : Array(NominalStaticMethodRecord),
      method_index : NominalStaticMethodIndex,
      issuer : ProjectNominalStaticMethodInventoryOwner,
      budget : ScalarCompileBudget,
      source_span : SourceSpan,
    ) : Tuple(Array(ProjectNominalStaticMethodEntry), Hash(ProjectNominalNodeRef, Bool))
      unless facts.size == records.size
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "project owner facts do not cover the exact local nominal method records", source_span)
      end

      charge_scaled!(budget, source_span, facts.size.to_i64, 2_i64)
      facts_by_owner = {} of ProjectNominalNodeRef => ProjectNominalStaticMethodOwnerFact
      facts.each do |fact|
        unless fact[0].same?(dependency_origin) && !facts_by_owner.has_key?(fact[3])
          raise inventory_error(NativeDiagnosticCode::InvalidScalarTree, "project method owner facts are not unique exact dependency refs", fact[1].span)
        end
        facts_by_owner[fact[3]] = fact
      end

      charge_scaled!(budget, source_span, records.size.to_i64, 2_i64)
      entries = [] of ProjectNominalStaticMethodEntry
      joined_owners = {} of ProjectNominalNodeRef => Bool
      records.each_with_index do |record, position|
        charge!(budget, record.owner_span, 1_i64)
        owner_ref = ProjectNominalNodeRef.new(
          dependency_origin.unit_key,
          dependency_origin.revision,
          dependency_origin.tree.arena_id,
          record.owner_declaration_ref,
        )
        fact = facts_by_owner[owner_ref]?
        unless fact && !joined_owners.has_key?(owner_ref) && facts[position][3] == owner_ref &&
               record.owner_declaration_ref == fact[1].ref && record.owner_name == fact[2].name &&
               record.owner_proof.declaration_ref == fact[1].ref && record.owner_proof.name == fact[2].name
          raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "local method record does not bind the same source-ordered project owner", record.owner_span)
        end
        fact = fact.not_nil!
        entries << ProjectNominalStaticMethodEntry.issue(issuer, fact[2], owner_ref, dependency_origin, method_index, record)
        joined_owners[owner_ref] = true
      end

      charge!(budget, source_span, facts.size.to_i64)
      unless joined_owners.size == facts.size && facts.all? { |fact| joined_owners.has_key?(fact[3]) }
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "project owner facts do not cover the exact local nominal method records", source_span)
      end
      {entries, joined_owners}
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

      method_result = NominalStaticMethodIndex.build(
        origin.parsed,
        nominal,
        certificate,
        budget,
        allow_helper_body_calls: true,
      )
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
      budget : ScalarCompileBudget,
    ) : Tuple(SyntaxNode, SyntaxNode)
      unless owner.kind.class_def? && owner.child_count == 2
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner must have one direct path and body", owner.span)
      end
      charge!(budget, owner.span, owner.child_count.to_i64)
      children = owner.children
      path = origin.tree.resolve(children[0])
      body = origin.tree.resolve(children[1])
      unless path.kind.path? && body.kind.nominal_body?
        raise inventory_error(NativeDiagnosticCode::UnsupportedSyntax, "nominal method owner must have one direct path and body", owner.span)
      end
      {path, body}
    end

    private def self.validate_registered_root_event!(
      event : ProjectNominalIndexEvent?,
      owner_ref : ProjectNominalNodeRef,
      origin : ProjectSourceOrigin,
      owner : SyntaxNode,
      slot : ProjectNominalSlotView,
      owner_path : SyntaxNode,
      owner_segment : SyntaxNode,
      budget : ScalarCompileBudget,
    ) : Nil
      unless event && event.source_ref == owner_ref && event.state.registered? && event.slot_id == slot.id
        raise inventory_error(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nominal owner event is not a direct registered root contribution",
          owner.span,
        )
      end
      charge!(budget, owner_path.span, owner_path.child_count.to_i64)
      path_refs = event.path_segment_refs
      charge!(budget, owner_path.span, 1_i64)
      segment_ref = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, owner_segment.ref)
      unless path_refs.size == owner_path.child_count && path_refs.first? == segment_ref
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

    private def self.charge_scaled!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64, factor : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if factor <= 0 || count > ScalarCompileBudget::MAX_ITEMS.to_i64 / factor
      charge!(budget, span, count * factor)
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
