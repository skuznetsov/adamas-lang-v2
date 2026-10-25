require "./project_callable_candidate_catalog_types"
require "./project_callable_index"

module AdamasV2
  # Source-owned callable templates attached to one exact callable index.
  # Discovery is intentionally provisional: this type does not close names,
  # choose overloads, or claim that a missing spelling is semantically absent.
  class ProjectCallableCandidateCatalog
    @index : ProjectCallableIndex
    @sources : ProjectHirSourceSnapshot
    @templates : Array(ProjectCallableCandidateTemplate)
    @templates_by_name : Hash(String, Array(ProjectCallableCandidateTemplate))
    @call_sites : Array(ProjectDeclarationCallSite)
    @unknown_barriers : Array(ProjectDeclarationUnknown)
    @coverage_state : ProjectDeclarationCoverageState

    private def initialize(
      @index : ProjectCallableIndex,
      @sources : ProjectHirSourceSnapshot,
      templates : Array(ProjectCallableCandidateTemplate),
      templates_by_name : Hash(String, Array(ProjectCallableCandidateTemplate)),
      call_sites : Array(ProjectDeclarationCallSite),
      unknown_barriers : Array(ProjectDeclarationUnknown),
      @coverage_state : ProjectDeclarationCoverageState,
    )
      @templates = templates.dup
      @templates_by_name = {} of String => Array(ProjectCallableCandidateTemplate)
      templates_by_name.each do |name, candidates|
        @templates_by_name[String.new(name.to_slice)] = candidates.dup
      end
      @call_sites = call_sites.dup
      @unknown_barriers = unknown_barriers.dup
    end

    def self.from_index(index : ProjectCallableIndex) : ProjectCallableCandidateCatalog
      raise ArgumentError.new("candidate catalog requires an exact callable index") unless index.class == ProjectCallableIndex
      sources = index.sources
      inventory = index.inventory
      raise ArgumentError.new("candidate catalog requires an exact HIR snapshot") unless sources.class == ProjectHirSourceSnapshot
      raise ArgumentError.new("candidate catalog requires an exact declaration inventory") unless inventory.class == ProjectDeclarationInventory

      templates = [] of ProjectCallableCandidateTemplate
      templates_by_name = {} of String => Array(ProjectCallableCandidateTemplate)
      inventory.events.each do |event|
        next unless event.declaration_kind.function? || event.declaration_kind.method?
        raise ArgumentError.new("candidate catalog encountered an unsupported declaration event") unless event.class == ProjectDeclarationEvent

        declaration = sources.resolve(event.declaration)
        expected_kind = event.declaration_kind.function? ? declaration.kind.function_def? : declaration.kind.method_def?
        raise ArgumentError.new("callable event syntax differs from its declaration kind") unless expected_kind && event.syntax_kind == declaration.kind

        if signature = event.signature
          signature_node = sources.resolve(signature)
          unless signature.source_ref.unit_key == event.declaration.source_ref.unit_key &&
                 signature.source_ref.node_ref.in?(declaration.children)
            raise ArgumentError.new("callable signature is not a direct child of its declaration")
          end
          expected_signature = event.declaration_kind.function? ? signature_node.kind.function_signature? : signature_node.kind.method_signature?
          raise ArgumentError.new("callable signature kind differs from its declaration") unless expected_signature
        end

        tree = sources.tree_for(event.declaration.source_ref.unit_key)
        body_refs = declaration.children.select do |child_ref|
          child = tree.resolve(child_ref)
          event.declaration_kind.function? ? child.kind.function_body? : child.kind.method_body?
        end
        body = if body_refs.size == 1
                 sources.handle(event.declaration.source_ref.unit_key, tree, body_refs.first)
               else
                 nil
               end
        template = ProjectCallableCandidateTemplate.new(event, body)
        templates << template
        name = event.name
        if named_templates = templates_by_name[name]?
          named_templates << template
        else
          templates_by_name[name] = [template]
        end
      end

      call_sites = inventory.call_sites
      call_sites.each do |site|
        raise ArgumentError.new("candidate catalog encountered an unowned call site") unless index.owns_call_site?(site)
        sources.resolve(site.invocation)
        sources.resolve(site.call)
      end
      unknowns = inventory.unknowns
      unknowns.each do |unknown|
        raise ArgumentError.new("candidate catalog encountered an unowned Unknown handle") unless unknown.node.class == ProjectHirNodeHandle
        sources.resolve(unknown.node)
      end

      new(index, sources, templates, templates_by_name, call_sites, unknowns, inventory.coverage_state)
    end

    def templates : Array(ProjectCallableCandidateTemplate)
      @templates.dup
    end

    def call_sites : Array(ProjectDeclarationCallSite)
      @call_sites.dup
    end

    def unknown_barriers : Array(ProjectDeclarationUnknown)
      @unknown_barriers.dup
    end

    def coverage_state : ProjectDeclarationCoverageState
      @coverage_state
    end

    # Same-spelling inventory facts are a safe provisional superset only. No
    # visibility, owner, receiver, arity, type, or overload decision is made.
    def query(site : ProjectDeclarationCallSite) : ProjectCallableCandidateCatalogQuery
      return ProjectCallableCandidateCatalogRefused.new(
        ProjectCallableCandidateCatalogRefusalReason::ForeignOrStaleSite
      ) unless site.class == ProjectDeclarationCallSite && @index.owns_call_site?(site)

      begin
        @sources.resolve(site.invocation)
        @sources.resolve(site.call)
      rescue ArgumentError | IndexError
        return ProjectCallableCandidateCatalogRefused.new(
          ProjectCallableCandidateCatalogRefusalReason::ForeignOrStaleSite
        )
      end

      name = site.name
      unless name && !name.not_nil!.empty?
        return ProjectCallableCandidateCatalogRefused.new(
          ProjectCallableCandidateCatalogRefusalReason::UnsupportedSiteName
        )
      end

      candidates = @templates_by_name[name.not_nil!]? || [] of ProjectCallableCandidateTemplate
      ProjectCallableCandidateCatalogProvisional.new(
        site,
        name.not_nil!,
        @coverage_state,
        candidates,
        @unknown_barriers
      )
    end
  end
end
