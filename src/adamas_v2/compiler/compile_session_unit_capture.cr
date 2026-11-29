module AdamasV2
  class CompileSessionUnitCaptureOutcome
    getter captured : CapturedUnit?
    getter parse_result : ParseResult?
    getter closure_status : SourceClosureStatus?
    getter local_resolution : LocalRequireResolution?
    getter pinned_resolution : PinnedRequireEdgeResolution?
    getter diagnostic : CompileDiagnostic?

    def initialize(
      @captured : CapturedUnit? = nil,
      @parse_result : ParseResult? = nil,
      @closure_status : SourceClosureStatus? = nil,
      @local_resolution : LocalRequireResolution? = nil,
      @pinned_resolution : PinnedRequireEdgeResolution? = nil,
      @diagnostic : CompileDiagnostic? = nil,
    )
    end

    def complete? : Bool
      captured = @captured
      parsed = @parse_result
      !!captured && !!parsed && parsed.status.complete? && @diagnostic.nil?
    end
  end

  # Owns the shared bounded capture/parse/revalidation ledger for local and
  # pinned origins. CompileSession owns graph order and edge policy only.
  class CompileSessionUnitCapture
    @source_provider : SourceProvider
    @unit_parser : SingleUnitParserPort
    @budget : CompileSessionBudget
    @pinned_environment : PinnedCrystalSourceEnvironment?
    @units = {} of SourceUnitKey => CapturedUnit
    @parses = {} of SourceUnitKey => ParseResult
    @captured_order = [] of CapturedUnit
    @pinned_keys = {} of SourceUnitKey => Bool
    @pinned_origins = {} of SourceUnitKey => String
    @identity_keys = {} of Tuple(String, String) => SourceUnitKey
    @aggregate_bytes = 0_i64

    def initialize(
      @source_provider : SourceProvider,
      @unit_parser : SingleUnitParserPort,
      @budget : CompileSessionBudget,
      @pinned_environment : PinnedCrystalSourceEnvironment?,
    )
    end

    def units : Hash(SourceUnitKey, CapturedUnit)
      @units.dup
    end

    def parses : Hash(SourceUnitKey, ParseResult)
      @parses.dup
    end

    def captured_order : Array(CapturedUnit)
      @captured_order.dup
    end

    def unit_count : Int32
      @units.size
    end

    def aggregate_bytes : Int64
      @aggregate_bytes
    end

    def origin_root_id_for(key : SourceUnitKey) : String?
      value = @pinned_origins[key]?
      value.try { |origin| String.new(origin.to_slice) }
    end

    def captured_key(path : String, resolution_root_id : String) : SourceUnitKey?
      @identity_keys[{path, resolution_root_id}]?
    end

    def capture_local(
      path : String,
      key : SourceUnitKey,
      ordinal : UInt64,
      diagnostic_unit : SourceUnitKey,
      diagnostic_revision : SourceRevision?,
      range : SourceSpan?,
      *,
      root : Bool,
      language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    ) : CompileSessionUnitCaptureOutcome
      capture(
        path, key, nil, ordinal, diagnostic_unit, diagnostic_revision, range,
        root: root, language_profile: language_profile
      )
    end

    def capture_pinned(
      selection : PinnedRequireSelected,
      ordinal : UInt64,
      diagnostic_unit : SourceUnitKey,
      diagnostic_revision : SourceRevision,
      range : SourceSpan,
    ) : CompileSessionUnitCaptureOutcome
      capture(
        selection.canonical_path,
        nil,
        selection,
        ordinal,
        diagnostic_unit,
        diagnostic_revision,
        range,
        root: false
      )
    end

    def revalidate_all : Tuple(SourceCaptureStatus, Array(CompileDiagnostic))
      diagnostics = [] of CompileDiagnostic
      capture_status = SourceCaptureStatus::Stable
      limit = FileSourceProvider.effective_read_limit(@budget.max_file_bytes, Int32::MAX.to_i64)

      @captured_order.each do |captured|
        if @pinned_keys.has_key?(captured.key)
          environment = @pinned_environment
          unless environment
            capture_status = SourceCaptureStatus::ChangedDuringCapture
            diagnostics << pinned_revalidation_diagnostic(
              captured,
              PinnedRequireRefusalCode::InvalidProfile.to_s,
              "captured pinned source has no configured source environment"
            )
            next
          end

          outcome = environment.revalidate(captured, limit)
          next if outcome.is_a?(PinnedRequireRevalidationSuccess)

          capture_status = SourceCaptureStatus::ChangedDuringCapture
          diagnostics << pinned_revalidation_diagnostic(captured, outcome.code.to_s, outcome.message)
        else
          outcome = @source_provider.revalidate(captured, limit)
          next if outcome.is_a?(SourceRevalidationUnchanged)

          capture_status = SourceCaptureStatus::ChangedDuringCapture
          diagnostics << CompileDiagnostic.new(
            CompileDiagnosticPhase::Revalidation,
            CompileDiagnosticCode::StaleSnapshot,
            revalidation_message(outcome),
            captured.key,
            captured.revision
          )
        end
      end

      {capture_status, diagnostics}
    end

    private def capture(
      path : String,
      expected_key : SourceUnitKey?,
      selection : PinnedRequireSelected?,
      ordinal : UInt64,
      diagnostic_unit : SourceUnitKey,
      diagnostic_revision : SourceRevision?,
      range : SourceSpan?,
      *,
      root : Bool,
      language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    ) : CompileSessionUnitCaptureOutcome
      remaining = remaining_aggregate_bytes
      unless remaining
        return budget_outcome("aggregate byte budget is exhausted", diagnostic_unit, diagnostic_revision, range, pinned: !!selection)
      end

      limit = FileSourceProvider.effective_read_limit(@budget.max_file_bytes, remaining)
      if selection && selection.expected_bytes > limit
        return budget_outcome("source byte budget exceeded", diagnostic_unit, diagnostic_revision, range, pinned: true)
      end

      captured = if selected = selection
                   environment = @pinned_environment
                   unless environment
                     return pinned_refusal_outcome(
                       PinnedRequireRefusalCode::InvalidProfile.to_s,
                       "pinned source environment is unavailable",
                       diagnostic_unit,
                       diagnostic_revision,
                       range
                     )
                   end
                   case result = environment.capture(selected, ordinal, limit)
                   when PinnedRequireCaptureSuccess
                     result.captured
                   when PinnedRequireCaptureRefusal
                     return pinned_refusal_outcome(result.code.to_s, result.message, diagnostic_unit, diagnostic_revision, range)
                   else
                     return pinned_refusal_outcome(
                       PinnedRequireRefusalCode::CaptureFailure.to_s,
                       "pinned source provider returned an unsupported capture result",
                       diagnostic_unit,
                       diagnostic_revision,
                       range
                     )
                   end
                 else
                   local_key = expected_key.not_nil!
                   case result = @source_provider.capture(path, ordinal, limit)
                   when CapturedUnit
                     result
                   when SourceCaptureFailure
                     return local_capture_failure_outcome(result, local_key, diagnostic_unit, diagnostic_revision, range, root: root)
                   else
                     return CompileSessionUnitCaptureOutcome.new(
                       nil,
                       nil,
                       SourceClosureStatus::Rejected,
                       root ? nil : LocalRequireResolution::CaptureFailure,
                       nil,
                       CompileDiagnostic.new(
                         CompileDiagnosticPhase::Capture,
                         CompileDiagnosticCode::CaptureFailure,
                         "source provider returned an unsupported capture result",
                         diagnostic_unit,
                         diagnostic_revision,
                         range
                       )
                     )
                   end
                 end

      unless captured.byte_count <= limit && aggregate_can_add?(captured.byte_count)
        return budget_outcome("provider capture exceeded the remaining aggregate byte budget", diagnostic_unit, diagnostic_revision, range, pinned: !!selection)
      end

      expected_resolution_root_id = selection.try(&.resolution_root_id) || @source_provider.context.resolution_root_id
      expected_path = selection.try(&.canonical_path) || path
      expected_identity = captured.canonical_absolute_path == expected_path &&
                          captured.key.resolution_root_id == expected_resolution_root_id &&
                          captured.key.uri == expected_path && captured.revision.unit == captured.key &&
                          captured.discovery_ordinal == ordinal
      expected_identity &&= captured.key == expected_key.not_nil! if expected_key
      unless expected_identity && owned_capture?(captured, expected_path, ordinal, limit)
        return capture_ownership_outcome(captured, diagnostic_unit, diagnostic_revision, range, root: root, pinned: !!selection)
      end

      unless language_profile.crystal?
        captured = CapturedUnit.new(expected_path, captured.revision, ordinal, language_profile: language_profile)
      end
      @units[captured.key] = captured
      @captured_order << captured
      @aggregate_bytes += captured.byte_count
      @identity_keys[{captured.canonical_absolute_path, captured.key.resolution_root_id}] = captured.key
      if selected = selection
        @pinned_keys[captured.key] = true
        @pinned_origins[captured.key] = selected.origin_root_id
      end

      parse_result = @unit_parser.parse_unit(captured, @budget.parse_budget)
      unless owned_parse?(parse_result, captured)
        return CompileSessionUnitCaptureOutcome.new(
          captured,
          nil,
          SourceClosureStatus::Rejected,
          LocalRequireResolution::Resolved,
          selection ? PinnedRequireEdgeResolution::Resolved : nil,
          CompileDiagnostic.new(
            CompileDiagnosticPhase::Parse,
            CompileDiagnosticCode::ParserOwnershipMismatch,
            "parser returned a result for a different source revision or language profile",
            captured.key,
            captured.revision
          )
        )
      end

      @parses[captured.key] = parse_result
      if parse_result.status.complete?
        CompileSessionUnitCaptureOutcome.new(
          captured,
          parse_result,
          nil,
          LocalRequireResolution::Resolved,
          selection ? PinnedRequireEdgeResolution::Resolved : nil
        )
      else
        issue = parse_result.issue.not_nil!
        CompileSessionUnitCaptureOutcome.new(
          captured,
          parse_result,
          SourceClosureStatus::Rejected,
          LocalRequireResolution::Resolved,
          selection ? PinnedRequireEdgeResolution::Resolved : nil,
          CompileDiagnostic.new(
            CompileDiagnosticPhase::Parse,
            CompileDiagnosticCode::ParseFailure,
            issue.message,
            captured.key,
            captured.revision,
            issue.range
          )
        )
      end
    end

    private def local_capture_failure_outcome(
      failure : SourceCaptureFailure,
      key : SourceUnitKey,
      diagnostic_unit : SourceUnitKey,
      diagnostic_revision : SourceRevision?,
      range : SourceSpan?,
      *,
      root : Bool,
    ) : CompileSessionUnitCaptureOutcome
      closure = capture_closure_status(failure.code)
      edge = capture_edge_resolution(failure.code)
      diagnostic = if failure.code.too_large?
                     budget_diagnostic("source byte budget exceeded", diagnostic_unit, diagnostic_revision, range)
                   elsif root && failure.code.missing?
                     CompileDiagnostic.new(CompileDiagnosticPhase::Capture, CompileDiagnosticCode::MissingSource, "selected root source is missing", key, nil)
                   elsif !root && failure.code.missing?
                     CompileDiagnostic.new(CompileDiagnosticPhase::Discovery, CompileDiagnosticCode::MissingRequire, "local require target is missing", diagnostic_unit, diagnostic_revision, range)
                   else
                     CompileDiagnostic.new(CompileDiagnosticPhase::Capture, CompileDiagnosticCode::CaptureFailure, "source capture failed: #{failure.code}", diagnostic_unit, diagnostic_revision, range)
                   end
      CompileSessionUnitCaptureOutcome.new(nil, nil, closure, root ? nil : edge, nil, diagnostic)
    end

    private def capture_ownership_outcome(
      captured : CapturedUnit,
      diagnostic_unit : SourceUnitKey,
      diagnostic_revision : SourceRevision?,
      range : SourceSpan?,
      *,
      root : Bool,
      pinned : Bool,
    ) : CompileSessionUnitCaptureOutcome
      diagnostic = CompileDiagnostic.new(
        CompileDiagnosticPhase::Capture,
        CompileDiagnosticCode::CaptureOwnershipMismatch,
        "provider capture does not match the requested path, key, ordinal, or byte bound",
        diagnostic_unit,
        diagnostic_revision,
        range
      )
      CompileSessionUnitCaptureOutcome.new(
        nil,
        nil,
        SourceClosureStatus::Rejected,
        pinned || root ? nil : LocalRequireResolution::CaptureFailure,
        pinned ? PinnedRequireEdgeResolution::CaptureFailure : nil,
        diagnostic
      )
    end

    private def pinned_refusal_outcome(
      detail_code : String,
      message : String,
      diagnostic_unit : SourceUnitKey,
      diagnostic_revision : SourceRevision?,
      range : SourceSpan?,
    ) : CompileSessionUnitCaptureOutcome
      CompileSessionUnitCaptureOutcome.new(
        nil,
        nil,
        SourceClosureStatus::Rejected,
        nil,
        PinnedRequireEdgeResolution::Refused,
        CompileDiagnostic.new(
          CompileDiagnosticPhase::Capture,
          CompileDiagnosticCode::PinnedRequireRefusal,
          message,
          diagnostic_unit,
          diagnostic_revision,
          range,
          detail_code
        )
      )
    end

    private def budget_outcome(
      message : String,
      key : SourceUnitKey,
      revision : SourceRevision?,
      range : SourceSpan?,
      *,
      pinned : Bool,
    ) : CompileSessionUnitCaptureOutcome
      CompileSessionUnitCaptureOutcome.new(
        nil,
        nil,
        SourceClosureStatus::BudgetExceeded,
        pinned ? nil : LocalRequireResolution::BudgetExceeded,
        pinned ? PinnedRequireEdgeResolution::BudgetExceeded : nil,
        budget_diagnostic(message, key, revision, range)
      )
    end

    private def remaining_aggregate_bytes : Int64?
      return nil if @aggregate_bytes < 0 || @aggregate_bytes > @budget.max_aggregate_bytes
      @budget.max_aggregate_bytes - @aggregate_bytes
    end

    private def aggregate_can_add?(byte_count : Int64) : Bool
      return false if byte_count < 0 || @aggregate_bytes < 0 || @aggregate_bytes > @budget.max_aggregate_bytes
      byte_count <= @budget.max_aggregate_bytes - @aggregate_bytes
    end

    private def owned_capture?(captured : CapturedUnit, path : String, ordinal : UInt64, limit : Int64) : Bool
      return false unless captured.canonical_absolute_path == path && captured.discovery_ordinal == ordinal
      return false unless captured.language_profile.crystal?
      return false if captured.byte_count < 0 || captured.byte_count > limit
      bytes = captured.revision.bytes
      captured.revision.byte_size == captured.byte_count && bytes.size.to_i64 == captured.byte_count &&
        Digest::SHA256.hexdigest(bytes) == captured.content_sha256
    end

    private def owned_parse?(result : ParseResult, captured : CapturedUnit) : Bool
      return false unless result.class == ParseResult && result.revision.same?(captured.revision) &&
                          result.language_profile == captured.language_profile
      if tree = result.tree
        return false unless tree.class == SyntaxTree && tree.revision.same?(captured.revision) &&
                            tree.language_profile == captured.language_profile
      end
      true
    end

    private def capture_closure_status(code : SourceCaptureFailureCode) : SourceClosureStatus
      case code
      when SourceCaptureFailureCode::Missing  then SourceClosureStatus::Missing
      when SourceCaptureFailureCode::TooLarge then SourceClosureStatus::BudgetExceeded
      else                                         SourceClosureStatus::Rejected
      end
    end

    private def capture_edge_resolution(code : SourceCaptureFailureCode) : LocalRequireResolution
      case code
      when SourceCaptureFailureCode::Missing  then LocalRequireResolution::Missing
      when SourceCaptureFailureCode::TooLarge then LocalRequireResolution::BudgetExceeded
      else                                         LocalRequireResolution::CaptureFailure
      end
    end

    private def budget_diagnostic(message : String, key : SourceUnitKey, revision : SourceRevision?, range : SourceSpan?) : CompileDiagnostic
      CompileDiagnostic.new(CompileDiagnosticPhase::Discovery, CompileDiagnosticCode::BudgetExceeded, message, key, revision, range)
    end

    private def pinned_revalidation_diagnostic(captured : CapturedUnit, detail_code : String, message : String) : CompileDiagnostic
      CompileDiagnostic.new(
        CompileDiagnosticPhase::Revalidation,
        CompileDiagnosticCode::PinnedRequireRefusal,
        message,
        captured.key,
        captured.revision,
        nil,
        detail_code
      )
    end

    private def revalidation_message(outcome : SourceRevalidation) : String
      case outcome
      when SourceRevalidationChanged
        "source changed after capture"
      when SourceRevalidationFailure
        "source revalidation failed: #{outcome.code}"
      else
        "source revalidation failed"
      end
    end
  end
end
