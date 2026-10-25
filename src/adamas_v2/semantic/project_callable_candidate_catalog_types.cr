module AdamasV2
  enum ProjectCallableCandidateCatalogRefusalReason
    ForeignOrStaleSite
    UnsupportedSiteName
  end

  abstract class ProjectCallableCandidateCatalogQuery
  end

  # A passive provisional same-spelling source-fact superset. Public
  # construction is not authority: later demand APIs must accept the exact
  # catalog and call site, then query internally rather than trust this value.
  class ProjectCallableCandidateCatalogProvisional < ProjectCallableCandidateCatalogQuery
    getter call_site : ProjectDeclarationCallSite
    getter coverage_state : ProjectDeclarationCoverageState
    @name : String
    @candidate_templates : Array(ProjectCallableCandidateTemplate)
    @unknown_barriers : Array(ProjectDeclarationUnknown)

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      name : String,
      @coverage_state : ProjectDeclarationCoverageState,
      candidate_templates : Array(ProjectCallableCandidateTemplate),
      unknown_barriers : Array(ProjectDeclarationUnknown),
    )
      @name = String.new(name.to_slice)
      @candidate_templates = candidate_templates.dup
      @unknown_barriers = unknown_barriers.dup
    end

    def name : String
      String.new(@name.to_slice)
    end

    def candidate_templates : Array(ProjectCallableCandidateTemplate)
      @candidate_templates.dup
    end

    def unknown_barriers : Array(ProjectDeclarationUnknown)
      @unknown_barriers.dup
    end
  end

  class ProjectCallableCandidateCatalogRefused < ProjectCallableCandidateCatalogQuery
    getter reason : ProjectCallableCandidateCatalogRefusalReason

    def initialize(@reason : ProjectCallableCandidateCatalogRefusalReason)
    end
  end

  # One inventory-issued callable declaration and its captured direct body, if
  # the existing declaration layout exposes exactly one matching body node.
  # This is a passive source record, not a resolution token. The original
  # event remains the authority for name, signature, owner, visibility, and
  # source ordinals.
  class ProjectCallableCandidateTemplate
    getter event : ProjectDeclarationEvent
    getter declaration : ProjectHirNodeHandle
    getter signature : ProjectHirNodeHandle?
    getter body : ProjectHirNodeHandle?

    def initialize(@event : ProjectDeclarationEvent, @body : ProjectHirNodeHandle?)
      @declaration = @event.declaration
      @signature = @event.signature
    end
  end
end
