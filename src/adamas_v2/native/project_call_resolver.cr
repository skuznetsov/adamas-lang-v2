require "./project_function_inventory"

module AdamasV2
  enum ProjectCallResolutionFailureKind
    UnknownLookupDomain
    MissingCapturedFunction
    MultipleCandidates
    UnsupportedSignature
    WrongArity
  end

  # The existing scalar lowering lane catches ScalarCallResolutionError. This
  # subtype preserves that contract while retaining the project caller origin.
  class ProjectCallResolutionError < ScalarCallResolutionError
    getter caller_origin : ProjectSourceOrigin
    getter failure_kind : ProjectCallResolutionFailureKind

    def initialize(
      @caller_origin : ProjectSourceOrigin,
      @failure_kind : ProjectCallResolutionFailureKind,
      code : NativeDiagnosticCode,
      message : String,
      span : SourceSpan,
    )
      super(NativeDiagnostic.new(code, message, span))
    end
  end

  # A call resolver bound to one origin in one sealed project snapshot.
  class ProjectCallResolver < ScalarCallResolver
    getter caller_origin : ProjectSourceOrigin
    getter inventory : ProjectFunctionInventory

    @source_origins : ProjectSourceOrigins

    def initialize(
      @source_origins : ProjectSourceOrigins,
      @inventory : ProjectFunctionInventory,
      @caller_origin : ProjectSourceOrigin,
    )
      unless @inventory.source_origins.same?(@source_origins) && @source_origins.owns?(@caller_origin)
        raise ArgumentError.new("project call resolver caller must belong to its inventory seal")
      end
    end

    def zero_argument_function?(name : String) : Bool
      if lookup = @inventory.lookup_top_level_free_function(name, @caller_origin).as?(ProjectFunctionUnique)
        return lookup.candidate.supported? && !lookup.candidate.fallible? && lookup.candidate.parameter_count.zero?
      end
      false
    end

    def resolve(name : String, argument_count : Int32, span : SourceSpan) : ScalarResolvedCall
      span.validate_for!(@caller_origin.revision)
      case lookup = @inventory.lookup_top_level_free_function(name, @caller_origin)
      when ProjectFunctionUnknown
        raise ProjectCallResolutionError.new(
          @caller_origin,
          ProjectCallResolutionFailureKind::UnknownLookupDomain,
          NativeDiagnosticCode::UnsupportedSyntax,
          lookup.reason,
          span
        )
      when ProjectFunctionAbsentWithinCapturedTopLevelFreeFunctions
        raise ProjectCallResolutionError.new(
          @caller_origin,
          ProjectCallResolutionFailureKind::MissingCapturedFunction,
          NativeDiagnosticCode::UnresolvedImplicitCall,
          @source_origins.adamas_modules? ? "function '#{name}' is not visible here. Define it locally or import its exporting file directly" : "no captured top-level free function named #{name}",
          span
        )
      when ProjectFunctionMultiple
        raise ProjectCallResolutionError.new(
          @caller_origin,
          ProjectCallResolutionFailureKind::MultipleCandidates,
          NativeDiagnosticCode::UnsupportedSyntax,
          "multiple captured top-level free functions named #{name} are unsupported",
          span
        )
      when ProjectFunctionUnique
        candidate = lookup.candidate
        @inventory.resolve(candidate.reference)
        unless @source_origins.admits_call?(@caller_origin, candidate.definition_ref, candidate.origin)
          raise ProjectCallResolutionError.new(
            @caller_origin,
            ProjectCallResolutionFailureKind::UnknownLookupDomain,
            NativeDiagnosticCode::InvalidScalarTree,
            "function candidate source origin or module visibility does not match the inventory seal",
            span
          )
        end
        unless candidate.supported?
          raise ProjectCallResolutionError.new(
            @caller_origin,
            ProjectCallResolutionFailureKind::UnsupportedSignature,
            NativeDiagnosticCode::UnsupportedSyntax,
            candidate.unsupported_reason || "function signature is outside the supported scalar types",
            span
          )
        end
        unless candidate.parameter_count == argument_count
          raise ProjectCallResolutionError.new(
            @caller_origin,
            ProjectCallResolutionFailureKind::WrongArity,
            NativeDiagnosticCode::InvalidType,
            "function call argument count differs from its captured signature",
            span
          )
        end
        result_type = candidate.result_type || raise ArgumentError.new("supported project function has no result type")
        ScalarResolvedCall.new(candidate.reference, candidate.parameter_types, result_type, candidate.failure_type, candidate.failure_domain)
      else
        raise ProjectCallResolutionError.new(
          @caller_origin,
          ProjectCallResolutionFailureKind::UnknownLookupDomain,
          NativeDiagnosticCode::InvalidScalarTree,
          "project function inventory returned an unsupported lookup result",
          span
        )
      end
    end
  end
end
