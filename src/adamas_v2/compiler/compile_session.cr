module AdamasV2
  private class CompileSessionFrame
    getter unit : CapturedUnit
    getter depth : Int32
    getter requires : Array(DiscoveredLocalRequire)
    property next_require : Int32

    def initialize(@unit : CapturedUnit, @depth : Int32, @requires : Array(DiscoveredLocalRequire))
      @next_require = 0
    end
  end

  # Captures and parses the source graph admitted by the local-require profile.
  # Each invocation owns fresh traversal state and publishes immutable copies.
  class CompileSession
    @source_provider : SourceProvider
    @unit_parser : SingleUnitParserPort
    @budget : CompileSessionBudget

    def initialize(
      *,
      @source_provider : SourceProvider,
      @unit_parser : SingleUnitParserPort,
      @budget : CompileSessionBudget,
    )
    end

    def run(*, root_path : String) : ParsedSourceSnapshot
      context = @source_provider.context
      resolver = LocalRequireResolver.new(context)

      # Do not touch caller input with Path/File APIs before the resolver has
      # rejected malformed bytes such as NUL.
      normalized_root = root_path
      root_key = context.key_for(root_path)
      units = Hash(SourceUnitKey, CapturedUnit).new
      parses = Hash(SourceUnitKey, ParseResult).new
      edges = [] of LocalRequireEdge
      diagnostics = [] of CompileDiagnostic
      captured_order = [] of CapturedUnit
      active = Hash(SourceUnitKey, Bool).new
      frames = [] of CompileSessionFrame
      aggregate_bytes = 0_i64
      closure_status = SourceClosureStatus::CapturedForLocalProfile
      capture_status = SourceCaptureStatus::Stable

      root_path_result = resolver.validate_root(root_path)
      if root_target = root_path_result.as?(LocalRequireTarget)
        normalized_root = root_target.canonical_absolute_path
        root_key = context.key_for(normalized_root)
        remaining = remaining_aggregate_bytes(aggregate_bytes)
        if remaining
          root_limit = FileSourceProvider.effective_read_limit(@budget.max_file_bytes, remaining)
          root_capture = @source_provider.capture(normalized_root, 0_u64, root_limit)
          if captured = root_capture.as?(CapturedUnit)
            if captured.byte_count > root_limit || !aggregate_can_add?(aggregate_bytes, captured.byte_count)
              closure_status = SourceClosureStatus::BudgetExceeded
              diagnostics << budget_diagnostic("provider capture exceeded the remaining aggregate byte budget", root_key, nil, nil)
            elsif owned_capture?(captured, normalized_root, root_key, 0_u64, root_limit)
              units[root_key] = captured
              captured_order << captured
              aggregate_bytes += captured.byte_count
              parse_result = @unit_parser.parse(captured.revision, @budget.parse_budget)
              if owned_parse?(parse_result, captured)
                parses[root_key] = parse_result
                if parse_result.status.complete?
                  root_requires = LocalRequireDiscovery.discover(parse_result)
                  frames << CompileSessionFrame.new(captured, 0, root_requires)
                  active[root_key] = true
                else
                  closure_status = SourceClosureStatus::Rejected
                  issue = parse_result.issue.not_nil!
                  diagnostics << CompileDiagnostic.new(
                    CompileDiagnosticPhase::Parse,
                    CompileDiagnosticCode::ParseFailure,
                    issue.message,
                    root_key,
                    captured.revision,
                    issue.range
                  )
                end
              else
                closure_status = SourceClosureStatus::Rejected
                diagnostics << CompileDiagnostic.new(
                  CompileDiagnosticPhase::Parse,
                  CompileDiagnosticCode::ParserOwnershipMismatch,
                  "parser returned a result owned by a different source revision",
                  root_key,
                  captured.revision
                )
              end
            else
              closure_status = SourceClosureStatus::Rejected
              diagnostics << CompileDiagnostic.new(
                CompileDiagnosticPhase::Capture,
                CompileDiagnosticCode::CaptureOwnershipMismatch,
                "provider capture does not match the requested path, key, ordinal, or byte bound",
                root_key,
                nil
              )
            end
          elsif failure = root_capture.as?(SourceCaptureFailure)
            closure_status = capture_closure_status(failure.code)
            diagnostics << capture_diagnostic(failure, root_key, nil, nil, root: true)
          end
        else
          closure_status = SourceClosureStatus::BudgetExceeded
          diagnostics << budget_diagnostic("aggregate byte budget is already exhausted", root_key, nil, nil)
        end
      else
        failure = root_path_result.as(LocalRequirePathFailure)
        closure_status = path_closure_status(failure.resolution)
        code = failure.resolution.missing? ? CompileDiagnosticCode::MissingSource : CompileDiagnosticCode::UnsupportedRequire
        message = failure.resolution.missing? ? "selected root source is missing" : "selected root is outside the admitted source profile"
        diagnostics << CompileDiagnostic.new(CompileDiagnosticPhase::Capture, code, message, root_key, nil)
      end

      until frames.empty?
        frame = frames.last
        if frame.next_require >= frame.requires.size
          active.delete(frame.unit.key)
          frames.pop
          next
        end

        discovered = frame.requires[frame.next_require]
        frame.next_require += 1
        edge_ordinal = edges.size.to_u64

        if edges.size >= @budget.max_require_edges
          edges << LocalRequireEdge.new(
            frame.unit.key,
            frame.unit.revision,
            discovered.literal,
            discovered.source_range,
            edge_ordinal,
            nil,
            LocalRequireResolution::BudgetExceeded
          )
          closure_status = SourceClosureStatus::BudgetExceeded
          diagnostics << budget_diagnostic(
            "require edge budget exceeded",
            frame.unit.key,
            frame.unit.revision,
            discovered.source_range
          )
          # One refused edge is a sufficient budget witness. Do not continue
          # scanning the remainder of an already over-budget graph.
          break
        end

        case resolution = resolver.resolve(frame.unit.canonical_absolute_path, discovered.literal)
        when LocalRequirePathFailure
          edge_resolution = resolution.resolution
          edges << LocalRequireEdge.new(
            frame.unit.key,
            frame.unit.revision,
            discovered.literal,
            discovered.source_range,
            edge_ordinal,
            nil,
            edge_resolution
          )
          closure_status = path_closure_status(edge_resolution)
          code, message = require_diagnostic_details(edge_resolution, discovered.literal)
          diagnostics << CompileDiagnostic.new(
            CompileDiagnosticPhase::Discovery,
            code,
            message,
            frame.unit.key,
            frame.unit.revision,
            discovered.source_range
          )
        when LocalRequireTarget
          target_path = resolution.canonical_absolute_path
          target_key = context.key_for(target_path)

          # A back-edge is classified before depth limits, including when it
          # points at the root whose depth is zero.
          if active.has_key?(target_key)
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              LocalRequireResolution::Cycle
            )
            closure_status = SourceClosureStatus::Cycle
            diagnostics << CompileDiagnostic.new(
              CompileDiagnosticPhase::Discovery,
              CompileDiagnosticCode::RequireCycle,
              "local require cycle reaches #{target_path}",
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range
            )
            next
          end

          if units.has_key?(target_key)
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              LocalRequireResolution::Resolved
            )
            next
          end

          if frame.depth >= @budget.max_dependency_depth
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              LocalRequireResolution::BudgetExceeded
            )
            closure_status = SourceClosureStatus::BudgetExceeded
            diagnostics << budget_diagnostic(
              "dependency depth budget exceeded",
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range
            )
            next
          end

          if units.size >= @budget.max_units
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              LocalRequireResolution::BudgetExceeded
            )
            closure_status = SourceClosureStatus::BudgetExceeded
            diagnostics << budget_diagnostic(
              "source unit budget exceeded",
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range
            )
            next
          end

          remaining = remaining_aggregate_bytes(aggregate_bytes)
          unless remaining
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              LocalRequireResolution::BudgetExceeded
            )
            closure_status = SourceClosureStatus::BudgetExceeded
            diagnostics << budget_diagnostic(
              "aggregate byte budget is exhausted",
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range
            )
            next
          end

          child_ordinal = captured_order.size.to_u64
          child_limit = FileSourceProvider.effective_read_limit(@budget.max_file_bytes, remaining)
          capture_result = @source_provider.capture(target_path, child_ordinal, child_limit)
          if captured = capture_result.as?(CapturedUnit)
            if captured.byte_count > child_limit || !aggregate_can_add?(aggregate_bytes, captured.byte_count)
              edges << LocalRequireEdge.new(
                frame.unit.key,
                frame.unit.revision,
                discovered.literal,
                discovered.source_range,
                edge_ordinal,
                target_key,
                LocalRequireResolution::BudgetExceeded
              )
              closure_status = SourceClosureStatus::BudgetExceeded
              diagnostics << budget_diagnostic(
                "provider capture exceeded the remaining aggregate byte budget",
                frame.unit.key,
                frame.unit.revision,
                discovered.source_range
              )
              next
            end

            unless owned_capture?(captured, target_path, target_key, child_ordinal, child_limit)
              closure_status = SourceClosureStatus::Rejected
              edges << LocalRequireEdge.new(
                frame.unit.key,
                frame.unit.revision,
                discovered.literal,
                discovered.source_range,
                edge_ordinal,
                target_key,
                LocalRequireResolution::CaptureFailure
              )
              diagnostics << CompileDiagnostic.new(
                CompileDiagnosticPhase::Capture,
                CompileDiagnosticCode::CaptureOwnershipMismatch,
                "provider capture does not match the requested path, key, ordinal, or byte bound",
                frame.unit.key,
                frame.unit.revision,
                discovered.source_range
              )
              next
            end

            units[target_key] = captured
            captured_order << captured
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              LocalRequireResolution::Resolved
            )
            aggregate_bytes += captured.byte_count
            parse_result = @unit_parser.parse(captured.revision, @budget.parse_budget)
            unless owned_parse?(parse_result, captured)
              closure_status = SourceClosureStatus::Rejected
              diagnostics << CompileDiagnostic.new(
                CompileDiagnosticPhase::Parse,
                CompileDiagnosticCode::ParserOwnershipMismatch,
                "parser returned a result owned by a different source revision",
                target_key,
                captured.revision
              )
              next
            end

            parses[target_key] = parse_result
            if parse_result.status.complete?
              child_requires = LocalRequireDiscovery.discover(parse_result)
              next_depth = frame.depth + 1
              frames << CompileSessionFrame.new(captured, next_depth, child_requires)
              active[target_key] = true
            else
              closure_status = SourceClosureStatus::Rejected
              issue = parse_result.issue.not_nil!
              diagnostics << CompileDiagnostic.new(
                CompileDiagnosticPhase::Parse,
                CompileDiagnosticCode::ParseFailure,
                issue.message,
                target_key,
                captured.revision,
                issue.range
              )
            end
          elsif failure = capture_result.as?(SourceCaptureFailure)
            edge_resolution = capture_edge_resolution(failure.code)
            edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              target_key,
              edge_resolution
            )
            closure_status = capture_closure_status(failure.code)
            diagnostics << capture_diagnostic(
              failure,
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range,
              root: false
            )
          end
        end
      end

      captured_order.each do |captured|
        revalidation_limit = FileSourceProvider.effective_read_limit(@budget.max_file_bytes, Int32::MAX.to_i64)
        outcome = @source_provider.revalidate(captured, revalidation_limit)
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

      sources = ProjectSourceSnapshot.new(root_key, units, edges, closure_status, capture_status)
      ready = closure_status.captured_for_local_profile? && capture_status.stable? &&
              parses.size == units.size && parses.values.all?(&.status.complete?)
      readiness = ready ? CompileReadiness::ReadyForSemanticPhase : CompileReadiness::NotReady
      ParsedSourceSnapshot.new(sources, parses, diagnostics, readiness)
    end

    private def remaining_aggregate_bytes(aggregate_bytes : Int64) : Int64?
      return nil if aggregate_bytes < 0 || aggregate_bytes > @budget.max_aggregate_bytes
      @budget.max_aggregate_bytes - aggregate_bytes
    end

    private def aggregate_can_add?(aggregate_bytes : Int64, byte_count : Int64) : Bool
      return false if aggregate_bytes < 0 || byte_count < 0
      return false if aggregate_bytes > @budget.max_aggregate_bytes
      byte_count <= @budget.max_aggregate_bytes - aggregate_bytes
    end

    private def owned_capture?(captured : CapturedUnit, path : String, key : SourceUnitKey, ordinal : UInt64, limit : Int64) : Bool
      return false unless captured.canonical_absolute_path == path
      return false unless captured.key == key && captured.revision.unit == key
      return false unless captured.discovery_ordinal == ordinal
      return false if captured.byte_count < 0 || captured.byte_count > limit

      bytes = captured.revision.bytes
      captured.revision.byte_size == captured.byte_count &&
        bytes.size.to_i64 == captured.byte_count &&
        Digest::SHA256.hexdigest(bytes) == captured.content_sha256
    end

    private def owned_parse?(result : ParseResult, captured : CapturedUnit) : Bool
      result.revision.id == captured.revision.id && result.revision.unit == captured.key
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

    private def path_closure_status(resolution : LocalRequireResolution) : SourceClosureStatus
      case resolution
      when LocalRequireResolution::Missing                   then SourceClosureStatus::Missing
      when LocalRequireResolution::UnsupportedPath           then SourceClosureStatus::Unsupported
      when LocalRequireResolution::UnknownExternalDependency then SourceClosureStatus::UnknownExternalDependency
      when LocalRequireResolution::BudgetExceeded            then SourceClosureStatus::BudgetExceeded
      else                                                        SourceClosureStatus::Rejected
      end
    end

    private def require_diagnostic_details(resolution : LocalRequireResolution, literal : String) : Tuple(CompileDiagnosticCode, String)
      case resolution
      when LocalRequireResolution::Missing
        {CompileDiagnosticCode::MissingRequire, "local require target is missing: #{literal}"}
      when LocalRequireResolution::UnsupportedPath
        {CompileDiagnosticCode::UnsupportedRequire, "local require spelling is outside the admitted profile: #{literal}"}
      when LocalRequireResolution::UnknownExternalDependency
        {CompileDiagnosticCode::UnknownExternalDependency, "external dependency is not resolved by this profile: #{literal}"}
      when LocalRequireResolution::BudgetExceeded
        {CompileDiagnosticCode::BudgetExceeded, "require edge budget exceeded"}
      else
        {CompileDiagnosticCode::CaptureFailure, "local require target could not be captured: #{literal}"}
      end
    end

    private def capture_diagnostic(
      failure : SourceCaptureFailure,
      key : SourceUnitKey,
      revision : SourceRevision?,
      range : SourceSpan?,
      *,
      root : Bool,
    ) : CompileDiagnostic
      if failure.code.too_large?
        budget_diagnostic("source byte budget exceeded", key, revision, range)
      elsif root && failure.code.missing?
        CompileDiagnostic.new(CompileDiagnosticPhase::Capture, CompileDiagnosticCode::MissingSource, "selected root source is missing", key, revision, range)
      elsif !root && failure.code.missing?
        CompileDiagnostic.new(CompileDiagnosticPhase::Discovery, CompileDiagnosticCode::MissingRequire, "local require target is missing", key, revision, range)
      else
        CompileDiagnostic.new(CompileDiagnosticPhase::Capture, CompileDiagnosticCode::CaptureFailure, "source capture failed: #{failure.code}", key, revision, range)
      end
    end

    private def budget_diagnostic(message : String, key : SourceUnitKey, revision : SourceRevision?, range : SourceSpan?) : CompileDiagnostic
      CompileDiagnostic.new(CompileDiagnosticPhase::Discovery, CompileDiagnosticCode::BudgetExceeded, message, key, revision, range)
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
