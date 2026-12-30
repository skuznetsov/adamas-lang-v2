require "../semantic/project_nominal_index"

module AdamasV2
  # Opaque identity for one sealed project source graph. Identity, rather than
  # source-key equality, prevents refs from another seal over the same trees.
  class ProjectSourceOwner
  end

  class ProjectSourceRef
    getter owner : ProjectSourceOwner
    getter unit_key : SourceUnitKey
    getter source_revision : SourceRevision
    getter arena_id : ArenaId
    getter node_ref : NodeRef

    def initialize(
      @owner : ProjectSourceOwner,
      @unit_key : SourceUnitKey,
      @source_revision : SourceRevision,
      @arena_id : ArenaId,
      @node_ref : NodeRef,
    )
    end
  end

  enum ProjectSourceRefErrorCode
    ForeignOwner
    UnknownUnit
    RevisionMismatch
    ArenaMismatch
    ForeignNodeReference
  end

  class ProjectSourceRefError < ArgumentError
    getter code : ProjectSourceRefErrorCode

    def initialize(@code : ProjectSourceRefErrorCode, message : String)
      super(message)
    end
  end

  class ProjectSourceResolvedNode
    getter origin : ProjectSourceOrigin
    getter ref : ProjectSourceRef
    getter node : SyntaxNode

    def initialize(@origin : ProjectSourceOrigin, @ref : ProjectSourceRef, @node : SyntaxNode)
    end
  end

  # The exact captured, parsed, and tree objects admitted for one unit.
  class ProjectSourceOrigin
    getter owner : ProjectSourceOwner
    getter captured : CapturedUnit
    getter parsed : ParseResult
    getter tree : SyntaxTree

    def initialize(@owner : ProjectSourceOwner, @captured : CapturedUnit, @parsed : ParseResult, @tree : SyntaxTree)
      unless @parsed.class == ParseResult && @parsed.status.complete? && @parsed.tree.try(&.same?(@tree)) == true &&
             @parsed.revision.same?(@captured.revision) && @tree.revision.same?(@captured.revision)
        raise ArgumentError.new("project source origin must retain exact captured parse objects")
      end
    end

    def unit_key : SourceUnitKey
      @captured.key
    end

    def revision : SourceRevision
      @captured.revision
    end

    def ref(node_ref : NodeRef) : ProjectSourceRef
      begin
        @tree.resolve(node_ref)
      rescue ArgumentError | IndexError
        raise ProjectSourceRefError.new(ProjectSourceRefErrorCode::ForeignNodeReference, "node reference does not belong to this source origin")
      end
      ProjectSourceRef.new(@owner, unit_key, revision, @tree.arena_id, node_ref)
    end
  end

  abstract class ProjectSourceOriginsSealResult
  end

  class ProjectSourceOriginsSealed < ProjectSourceOriginsSealResult
    getter origins : ProjectSourceOrigins

    def initialize(@origins : ProjectSourceOrigins)
    end
  end

  class ProjectSourceOriginsUnavailable < ProjectSourceOriginsSealResult
    getter reason : ProjectNominalUnavailableReason
    getter message : String

    def initialize(@reason : ProjectNominalUnavailableReason, @message : String)
    end
  end

  class ProjectSourceOriginsRejected < ProjectSourceOriginsSealResult
    getter diagnostic : ProjectNominalInputDiagnostic

    def initialize(@diagnostic : ProjectNominalInputDiagnostic)
    end
  end

  # A bounded, immutable ownership view over the exact validated source graph.
  class ProjectSourceOrigins
    getter owner : ProjectSourceOwner
    getter parsed_snapshot : ParsedSourceSnapshot
    getter root_unit_key : SourceUnitKey

    @ordered_origins : Array(ProjectSourceOrigin)
    @origins_by_unit : Hash(SourceUnitKey, ProjectSourceOrigin)
    @ordered_require_edges : Array(LocalRequireEdge)
    @require_edges_by_consumer : Hash(SourceUnitKey, Array(LocalRequireEdge))

    private def initialize(
      @owner : ProjectSourceOwner,
      @parsed_snapshot : ParsedSourceSnapshot,
      origins : Array(ProjectSourceOrigin),
      require_edges : Array(LocalRequireEdge),
      require_edges_by_consumer : Hash(SourceUnitKey, Array(LocalRequireEdge)),
    )
      @root_unit_key = @parsed_snapshot.sources.root
      @ordered_origins = origins.dup
      @origins_by_unit = {} of SourceUnitKey => ProjectSourceOrigin
      @ordered_origins.each do |origin|
        raise ArgumentError.new("duplicate source origin unit") if @origins_by_unit.has_key?(origin.unit_key)
        @origins_by_unit[origin.unit_key] = origin
      end
      @ordered_require_edges = require_edges.dup
      @require_edges_by_consumer = require_edges_by_consumer.transform_values(&.dup)
      raise ArgumentError.new("sealed project root has no source origin") unless @origins_by_unit.has_key?(@root_unit_key)
    end

    def self.seal(
      parsed : ParsedSourceSnapshot,
      budget : ProjectNominalIndexBudget,
    ) : ProjectSourceOriginsSealResult
      case validation = ProjectNominalInputValidator.validate(parsed, budget)
      when ProjectNominalInputValid
        build_sealed(parsed, validation.input)
      when ProjectNominalInputUnavailable
        ProjectSourceOriginsUnavailable.new(validation.reason, validation.message)
      when ProjectNominalInputRejected
        ProjectSourceOriginsRejected.new(validation.diagnostic)
      else
        rejected("InvalidProjectValidation", "project source validation returned an unsupported result")
      end
    rescue ArgumentError | IndexError | OverflowError
      rejected("MalformedProjectSnapshot", "project source origins could not be sealed")
    end

    def origins : Array(ProjectSourceOrigin)
      @ordered_origins.dup
    end

    def origin_count : Int32
      @ordered_origins.size
    end

    # Functions, types and typed failures share one source visibility boundary.
    def adamas_modules? : Bool
      @parsed_snapshot.adamas_modules?
    end

    def admits_call?(caller : ProjectSourceOrigin, definition : ProjectSourceRef, expected : ProjectSourceOrigin) : Bool
      admits_declaration?(caller, definition, expected)
    end

    # Both type and function lookups must check the exact source edge
    # independently of the spelling used to find the candidate.
    def admits_declaration?(caller : ProjectSourceOrigin, definition : ProjectSourceRef, expected : ProjectSourceOrigin) : Bool
      return false unless owns?(caller)
      target = resolve(definition)
      return false unless target.origin.same?(expected)
      return true unless adamas_modules?
      return true if target.origin.same?(caller)
      return false unless target.origin.tree.module_export?(target.node)
      edges = @require_edges_by_consumer[caller.unit_key]?
      !!edges && edges.any? { |edge| edge.target == target.origin.unit_key }
    end

    def require_edge_count : Int32
      @ordered_require_edges.size
    end

    def require_edge_count_for(origin : ProjectSourceOrigin) : Int32
      raise ArgumentError.new("require edges require an exact sealed source origin") unless owns?(origin)
      (@require_edges_by_consumer[origin.unit_key]? || [] of LocalRequireEdge).size
    end

    def require_edges : Array(LocalRequireEdge)
      @ordered_require_edges.dup
    end

    def require_edges_by_consumer : Hash(SourceUnitKey, Array(LocalRequireEdge))
      @require_edges_by_consumer.transform_values(&.dup)
    end

    def require_edges_for(origin : ProjectSourceOrigin) : Array(LocalRequireEdge)
      raise ArgumentError.new("require edges require an exact sealed source origin") unless owns?(origin)
      (@require_edges_by_consumer[origin.unit_key]? || [] of LocalRequireEdge).dup
    end

    def root_origin : ProjectSourceOrigin
      @origins_by_unit[@root_unit_key]
    end

    def origins_by_unit : Hash(SourceUnitKey, ProjectSourceOrigin)
      @origins_by_unit.dup
    end

    def origin_for(unit_key : SourceUnitKey) : ProjectSourceOrigin?
      @origins_by_unit[unit_key]?
    end

    def origin_for_span(span : SourceSpan) : ProjectSourceOrigin?
      @ordered_origins.find do |origin|
        begin
          span.validate_for!(origin.revision)
          true
        rescue ArgumentError
          false
        end
      end
    end

    def owns?(origin : ProjectSourceOrigin) : Bool
      return false unless origin.class == ProjectSourceOrigin && origin.owner.same?(@owner)
      @origins_by_unit[origin.unit_key]?.try(&.same?(origin)) == true
    end

    def resolve(ref : ProjectSourceRef) : ProjectSourceResolvedNode
      unless ref.class == ProjectSourceRef && ref.owner.class == ProjectSourceOwner && ref.owner.same?(@owner)
        raise ProjectSourceRefError.new(ProjectSourceRefErrorCode::ForeignOwner, "source reference belongs to a different project seal")
      end

      origin = @origins_by_unit[ref.unit_key]?
      raise ProjectSourceRefError.new(ProjectSourceRefErrorCode::UnknownUnit, "source reference unit is outside this project seal") unless origin
      origin = origin.not_nil!

      unless ref.source_revision.class == SourceRevision && ref.source_revision.same?(origin.revision)
        raise ProjectSourceRefError.new(ProjectSourceRefErrorCode::RevisionMismatch, "source reference belongs to a different source revision")
      end
      unless ref.arena_id.class == ArenaId && ref.arena_id.same?(origin.tree.arena_id)
        raise ProjectSourceRefError.new(ProjectSourceRefErrorCode::ArenaMismatch, "source reference belongs to a different syntax arena")
      end

      node = begin
        origin.tree.resolve(ref.node_ref)
      rescue ArgumentError | IndexError
        raise ProjectSourceRefError.new(ProjectSourceRefErrorCode::ForeignNodeReference, "source reference slot is invalid for its syntax arena")
      end
      ProjectSourceResolvedNode.new(origin, ref, node)
    end

    private def self.build_sealed(parsed : ParsedSourceSnapshot, input : ProjectNominalValidatedInput) : ProjectSourceOriginsSealResult
      unless input.parsed.same?(parsed)
        return rejected("ParsedSnapshotIdentityMismatch", "validated project input does not retain the supplied parsed snapshot")
      end

      captured_by_key = parsed.sources.units
      parsed_by_key = parsed.parses
      units = input.units_in_replay_order.sort_by(&.captured.discovery_ordinal)
      owner = ProjectSourceOwner.new
      origins = [] of ProjectSourceOrigin
      units.each do |unit|
        captured = unit.captured
        parse_result = unit.parsed
        tree = unit.tree
        unless captured_by_key[captured.key]?.try(&.same?(captured)) == true &&
               parsed_by_key[captured.key]?.try(&.same?(parse_result)) == true &&
               parse_result.revision.same?(captured.revision) && parse_result.tree.try(&.same?(tree)) == true &&
               tree.revision.same?(captured.revision)
          return rejected("SourceOriginIdentityMismatch", "validated unit does not retain exact captured source objects", captured.key, captured.revision)
        end
        origins << ProjectSourceOrigin.new(owner, captured, parse_result, tree)
      end
      ProjectSourceOriginsSealed.new(new(
        owner,
        parsed,
        origins,
        parsed.sources.local_requires,
        input.edges_by_consumer
      ))
    end

    private def self.rejected(
      code : String,
      message : String,
      unit_key : SourceUnitKey? = nil,
      revision : SourceRevision? = nil,
    ) : ProjectSourceOriginsRejected
      ProjectSourceOriginsRejected.new(ProjectNominalInputDiagnostic.new(code, message, unit_key, revision))
    end
  end
end
