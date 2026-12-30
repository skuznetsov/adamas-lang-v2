module AdamasV2
  private class CompileSessionPendingPinnedExpansion
    getter selections : Array(PinnedRequireSelected)
    getter discovered : DiscoveredLocalRequire
    getter origin_root_id : String
    property next_selection : Int32

    def initialize(@selections : Array(PinnedRequireSelected), @discovered : DiscoveredLocalRequire, @origin_root_id : String)
      @next_selection = 0
    end
  end

  private class CompileSessionFrame
    getter unit : CapturedUnit
    getter depth : Int32
    getter origin_root_id : String?
    getter requires : Array(DiscoveredLocalRequire)
    property next_require : Int32
    property pending_pinned_expansion : CompileSessionPendingPinnedExpansion?
    @module_import_targets : Set(SourceUnitKey)?

    def initialize(
      @unit : CapturedUnit,
      @depth : Int32,
      @origin_root_id : String?,
      @requires : Array(DiscoveredLocalRequire),
    )
      @next_require = 0
      @pending_pinned_expansion = nil
    end

    def duplicate_import?(target : SourceUnitKey) : Bool
      !(@module_import_targets ||= Set(SourceUnitKey).new).add?(target)
    end
  end

  # Captures and parses the local source graph plus an explicitly configured,
  # lock-bound pinned source profile. It never loads a profile implicitly.
  class CompileSession
    @source_provider : SourceProvider
    @unit_parser : SingleUnitParserPort
    @budget : CompileSessionBudget
    @pinned_configuration : PinnedCrystalSourceEnvironment | PinnedProfileRefusal | Nil

    def initialize(
      *,
      @source_provider : SourceProvider,
      @unit_parser : SingleUnitParserPort,
      @budget : CompileSessionBudget,
      @pinned_configuration : PinnedCrystalSourceEnvironment | PinnedProfileRefusal | Nil = nil,
      @experimental_adamas : Bool = false,
    )
    end

    def run(*, root_path : String, target : String? = nil) : ParsedSourceSnapshot
      context = @source_provider.context
      resolver = LocalRequireResolver.new(context)
      root_key = context.key_for(root_path)

      case configuration = @pinned_configuration
      when PinnedProfileRefusal
        return configured_refusal_snapshot(
          root_key,
          CompileDiagnosticCode::PinnedProfileRefusal,
          configuration.code.to_s,
          configuration.message
        )
      when PinnedCrystalSourceEnvironment
        unless requested_target = target
          return configured_refusal_snapshot(
            root_key,
            CompileDiagnosticCode::PinnedTargetMismatch,
            "MissingTarget",
            "a configured pinned profile requires an explicit requested target"
          )
        end
        unless requested_target == configuration.target
          return configured_refusal_snapshot(
            root_key,
            CompileDiagnosticCode::PinnedTargetMismatch,
            PinnedRequireRefusalCode::TargetMismatch.to_s,
            "requested target differs from the configured pinned profile"
          )
        end
      end

      pinned_environment = @pinned_configuration.as?(PinnedCrystalSourceEnvironment)
      capture = CompileSessionUnitCapture.new(@source_provider, @unit_parser, @budget, pinned_environment)
      local_edges = [] of LocalRequireEdge
      pinned_edges = [] of PinnedRequireEdge
      diagnostics = [] of CompileDiagnostic
      frames = [] of CompileSessionFrame
      contains_pinned_sources = false
      closure_status = SourceClosureStatus::CapturedForLocalProfile

      root_result = resolver.validate_root(root_path, experimental_adamas: @experimental_adamas)
      if root_target = root_result.as?(LocalRequireTarget)
        root_path = root_target.canonical_absolute_path
        root_key = context.key_for(root_path)
        outcome = capture.capture_local(
          root_path, root_key, 0_u64, root_key, nil, nil,
          root: true, language_profile: root_target.language_profile
        )
        closure_status = absorb_outcome(closure_status, outcome, diagnostics)
        if outcome.complete?
          root_unit = outcome.captured.not_nil!
          root_parse = outcome.parse_result.not_nil!
          frames << CompileSessionFrame.new(root_unit, 0, nil, LocalRequireDiscovery.discover(root_parse))
        end
      else
        failure = root_result.as(LocalRequirePathFailure)
        closure_status = merge_closure_status(closure_status, path_closure_status(failure.resolution))
        code = failure.resolution.missing? ? CompileDiagnosticCode::MissingSource : CompileDiagnosticCode::UnsupportedRequire
        message = failure.resolution.missing? ? "selected root source is missing" : "selected root is outside the admitted source profile"
        diagnostics << CompileDiagnostic.new(CompileDiagnosticPhase::Capture, code, message, root_key, nil)
      end

      until frames.empty?
        frame = frames.last
        if pending = frame.pending_pinned_expansion
          if pending.next_selection >= pending.selections.size
            frame.pending_pinned_expansion = nil
            next
          end

          discovered = pending.discovered
          edge_ordinal = (local_edges.size + pinned_edges.size).to_u64
          if local_edges.size + pinned_edges.size >= @budget.max_require_edges
            pinned_edges << PinnedRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              pending.origin_root_id,
              nil,
              PinnedRequireEdgeResolution::BudgetExceeded,
              "RequireEdgeBudget"
            )
            frame.pending_pinned_expansion = nil
            closure_status = merge_closure_status(closure_status, SourceClosureStatus::BudgetExceeded)
            diagnostics << budget_diagnostic("require edge budget exceeded", frame.unit.key, frame.unit.revision, discovered.source_range)
            break
          end

          selected = pending.selections[pending.next_selection]
          pending.next_selection += 1
          closure_status = handle_pinned_selected(
            selected,
            pending.origin_root_id,
            frame,
            discovered,
            edge_ordinal,
            capture,
            frames,
            pinned_edges,
            diagnostics,
            closure_status
          )
          next
        end

        if frame.next_require >= frame.requires.size
          frames.pop
          next
        end

        discovered = frame.requires[frame.next_require]
        frame.next_require += 1
        edge_ordinal = (local_edges.size + pinned_edges.size).to_u64

        if local_edges.size + pinned_edges.size >= @budget.max_require_edges
          if frame.origin_root_id
            contains_pinned_sources = true
            pinned_edges << PinnedRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              frame.origin_root_id,
              nil,
              PinnedRequireEdgeResolution::BudgetExceeded,
              "RequireEdgeBudget"
            )
          else
            local_edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              nil,
              LocalRequireResolution::BudgetExceeded
            )
          end
          closure_status = merge_closure_status(closure_status, SourceClosureStatus::BudgetExceeded)
          diagnostics << budget_diagnostic("require edge budget exceeded", frame.unit.key, frame.unit.revision, discovered.source_range)
          break
        end

        if origin_root_id = frame.origin_root_id
          contains_pinned_sources = true
          closure_status = handle_pinned_resolution(
            pinned_environment.not_nil!,
            target.not_nil!,
            origin_root_id,
            frame,
            discovered,
            edge_ordinal,
            local_edges.size + pinned_edges.size,
            capture,
            frames,
            pinned_edges,
            diagnostics,
            closure_status
          )
        else
          case resolution = resolver.resolve(
            frame.unit.canonical_absolute_path,
            discovered.literal,
            consumer_profile: frame.unit.language_profile,
            module_import: discovered.module_import?
          )
          when LocalRequirePathFailure
            if resolution.resolution.unknown_external_dependency? && pinned_environment && !discovered.module_import?
              contains_pinned_sources = true
              closure_status = handle_pinned_resolution(
                pinned_environment,
                target.not_nil!,
                nil,
                frame,
                discovered,
                edge_ordinal,
                local_edges.size + pinned_edges.size,
                capture,
                frames,
                pinned_edges,
                diagnostics,
                closure_status
              )
            else
              edge_resolution = resolution.resolution
              local_edges << LocalRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, nil, edge_resolution)
              closure_status = merge_closure_status(closure_status, path_closure_status(edge_resolution))
              code, message = require_diagnostic_details(edge_resolution, discovered.literal, discovered.module_import?)
              diagnostics << CompileDiagnostic.new(CompileDiagnosticPhase::Discovery, code, message, frame.unit.key, frame.unit.revision, discovered.source_range)
            end
          when LocalRequireTarget
            target_path = resolution.canonical_absolute_path
            target_key = context.key_for(target_path)
            if discovered.module_import?
              duplicate = frame.duplicate_import?(target_key)
              if duplicate || frames.any? { |active| active.unit.key == target_key }
                status = duplicate ? SourceClosureStatus::Rejected : SourceClosureStatus::Cycle
                code = duplicate ? CompileDiagnosticCode::DuplicateModuleImport : CompileDiagnosticCode::RequireCycle
                message = duplicate ? "duplicate module import" : "module import cycle"
                local_edges << LocalRequireEdge.new(
                  frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range,
                  edge_ordinal, target_key, duplicate ? LocalRequireResolution::Resolved : LocalRequireResolution::Cycle
                )
                closure_status = merge_closure_status(closure_status, status)
                diagnostics << CompileDiagnostic.new(
                  CompileDiagnosticPhase::Discovery, code, "#{message}: #{discovered.literal}",
                  frame.unit.key, frame.unit.revision, discovered.source_range
                )
                next
              end
            end
            if capture.units.has_key?(target_key)
              local_edges << LocalRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, target_key, LocalRequireResolution::Resolved)
              next
            end

            if frame.depth >= @budget.max_dependency_depth
              local_edges << LocalRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, target_key, LocalRequireResolution::BudgetExceeded)
              closure_status = merge_closure_status(closure_status, SourceClosureStatus::BudgetExceeded)
              diagnostics << budget_diagnostic("dependency depth budget exceeded", frame.unit.key, frame.unit.revision, discovered.source_range)
              next
            end
            if capture.unit_count >= @budget.max_units
              local_edges << LocalRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, target_key, LocalRequireResolution::BudgetExceeded)
              closure_status = merge_closure_status(closure_status, SourceClosureStatus::BudgetExceeded)
              diagnostics << budget_diagnostic("source unit budget exceeded", frame.unit.key, frame.unit.revision, discovered.source_range)
              next
            end

            child_ordinal = capture.captured_order.size.to_u64
            outcome = capture.capture_local(
              target_path,
              target_key,
              child_ordinal,
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range,
              root: false,
              language_profile: resolution.language_profile
            )
            closure_status = absorb_outcome(closure_status, outcome, diagnostics)
            edge_resolution = outcome.local_resolution || LocalRequireResolution::CaptureFailure
            captured = outcome.captured
            local_edges << LocalRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, captured.try(&.key) || target_key, edge_resolution)
            if captured && outcome.complete?
              parsed = outcome.parse_result.not_nil!
              frames << CompileSessionFrame.new(captured, frame.depth + 1, nil, LocalRequireDiscovery.discover(parsed))
            end
          else
            local_edges << LocalRequireEdge.new(
              frame.unit.key,
              frame.unit.revision,
              discovered.literal,
              discovered.source_range,
              edge_ordinal,
              nil,
              LocalRequireResolution::UnsupportedPath
            )
            closure_status = merge_closure_status(closure_status, SourceClosureStatus::Unsupported)
            diagnostics << CompileDiagnostic.new(
              CompileDiagnosticPhase::Discovery,
              CompileDiagnosticCode::UnsupportedRequire,
              "local require resolver returned an unsupported result",
              frame.unit.key,
              frame.unit.revision,
              discovered.source_range
            )
          end
        end
      end

      capture_status, revalidation_diagnostics = capture.revalidate_all
      diagnostics.concat(revalidation_diagnostics)
      if contains_pinned_sources && closure_status.captured_for_local_profile?
        closure_status = SourceClosureStatus::CapturedWithPinnedSources
      end

      units = capture.units
      parses = capture.parses
      sources = ProjectSourceSnapshot.new(
        root_key,
        units,
        local_edges,
        closure_status,
        capture_status,
        pinned_edges,
        contains_pinned_sources,
        context.canonical_project_root
      )
      ready = closure_status.captured_for_local_profile? && capture_status.stable? &&
              !contains_pinned_sources && parses.size == units.size && parses.values.all?(&.status.complete?)
      readiness = ready ? CompileReadiness::ReadyForSemanticPhase : CompileReadiness::NotReady
      ParsedSourceSnapshot.new(sources, parses, diagnostics, readiness)
    end

    private def configured_refusal_snapshot(
      root_key : SourceUnitKey,
      code : CompileDiagnosticCode,
      detail_code : String,
      message : String,
    ) : ParsedSourceSnapshot
      diagnostic = CompileDiagnostic.new(CompileDiagnosticPhase::Capture, code, message, root_key, nil, nil, detail_code)
      sources = ProjectSourceSnapshot.new(
        root_key,
        Hash(SourceUnitKey, CapturedUnit).new,
        ([] of LocalRequireEdge),
        SourceClosureStatus::Rejected,
        SourceCaptureStatus::Stable,
        ([] of PinnedRequireEdge),
        true
      )
      ParsedSourceSnapshot.new(sources, Hash(SourceUnitKey, ParseResult).new, [diagnostic], CompileReadiness::NotReady)
    end

    private def handle_pinned_resolution(
      environment : PinnedCrystalSourceEnvironment,
      target : String,
      origin_root_id : String?,
      frame : CompileSessionFrame,
      discovered : DiscoveredLocalRequire,
      edge_ordinal : UInt64,
      edge_count : Int32,
      capture : CompileSessionUnitCapture,
      frames : Array(CompileSessionFrame),
      edges : Array(PinnedRequireEdge),
      diagnostics : Array(CompileDiagnostic),
      current_status : SourceClosureStatus,
    ) : SourceClosureStatus
      case resolution = environment.resolve(target, origin_root_id, frame.unit.canonical_absolute_path, discovered.literal)
      when PinnedRequireSelected
        handle_pinned_selected(resolution, origin_root_id || resolution.origin_root_id, frame, discovered, edge_ordinal, capture, frames, edges, diagnostics, current_status)
      when PinnedRequireExpansion
        expansion = resolution
        selections = expansion.selections
        if reason = pinned_expansion_budget_reason(selections, frame, edge_count, capture)
          edges << PinnedRequireEdge.new(
            frame.unit.key,
            frame.unit.revision,
            discovered.literal,
            discovered.source_range,
            edge_ordinal,
            origin_root_id || expansion.origin_root_id,
            nil,
            PinnedRequireEdgeResolution::BudgetExceeded,
            reason
          )
          message = pinned_expansion_budget_message(reason)
          diagnostics << budget_diagnostic(message, frame.unit.key, frame.unit.revision, discovered.source_range)
          return merge_closure_status(current_status, SourceClosureStatus::BudgetExceeded)
        end

        if selections.empty?
          edges << PinnedRequireEdge.new(
            frame.unit.key,
            frame.unit.revision,
            discovered.literal,
            discovered.source_range,
            edge_ordinal,
            expansion.origin_root_id,
            nil,
            PinnedRequireEdgeResolution::ExpandedEmpty
          )
          return current_status
        end

        frame.pending_pinned_expansion = CompileSessionPendingPinnedExpansion.new(selections, discovered, origin_root_id || expansion.origin_root_id)
        current_status
      when PinnedRequireNotFound
        edges << PinnedRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, origin_root_id, nil, PinnedRequireEdgeResolution::NotFound)
        diagnostics << CompileDiagnostic.new(
          CompileDiagnosticPhase::Discovery,
          CompileDiagnosticCode::UnknownExternalDependency,
          "pinned source profile does not contain require target: #{discovered.literal}",
          frame.unit.key,
          frame.unit.revision,
          discovered.source_range
        )
        merge_closure_status(current_status, SourceClosureStatus::UnknownExternalDependency)
      when PinnedRequireRefusal
        edges << PinnedRequireEdge.new(frame.unit.key, frame.unit.revision, discovered.literal, discovered.source_range, edge_ordinal, origin_root_id, nil, PinnedRequireEdgeResolution::Refused, resolution.code.to_s)
        diagnostics << pinned_refusal_diagnostic(resolution, frame.unit.key, frame.unit.revision, discovered.source_range)
        merge_closure_status(current_status, SourceClosureStatus::Rejected)
      else
        edges << PinnedRequireEdge.new(
          frame.unit.key,
          frame.unit.revision,
          discovered.literal,
          discovered.source_range,
          edge_ordinal,
          origin_root_id,
          nil,
          PinnedRequireEdgeResolution::Refused,
          "UnsupportedResolution"
        )
        diagnostics << CompileDiagnostic.new(
          CompileDiagnosticPhase::Discovery,
          CompileDiagnosticCode::PinnedRequireRefusal,
          "pinned source resolver returned an unsupported result",
          frame.unit.key,
          frame.unit.revision,
          discovered.source_range,
          "UnsupportedResolution"
        )
        merge_closure_status(current_status, SourceClosureStatus::Rejected)
      end
    end

    private def handle_pinned_selected(
      selected : PinnedRequireSelected,
      origin_root_id : String,
      frame : CompileSessionFrame,
      discovered : DiscoveredLocalRequire,
      edge_ordinal : UInt64,
      capture : CompileSessionUnitCapture,
      frames : Array(CompileSessionFrame),
      edges : Array(PinnedRequireEdge),
      diagnostics : Array(CompileDiagnostic),
      current_status : SourceClosureStatus,
    ) : SourceClosureStatus
      if target_key = capture.captured_key(selected.canonical_path, selected.resolution_root_id)
        edges << PinnedRequireEdge.new(
          frame.unit.key,
          frame.unit.revision,
          discovered.literal,
          discovered.source_range,
          edge_ordinal,
          origin_root_id,
          target_key,
          PinnedRequireEdgeResolution::Resolved
        )
        return current_status
      end

      if frame.depth >= @budget.max_dependency_depth
        edges << PinnedRequireEdge.new(
          frame.unit.key,
          frame.unit.revision,
          discovered.literal,
          discovered.source_range,
          edge_ordinal,
          origin_root_id,
          nil,
          PinnedRequireEdgeResolution::BudgetExceeded,
          "DependencyDepth"
        )
        diagnostics << budget_diagnostic("dependency depth budget exceeded", frame.unit.key, frame.unit.revision, discovered.source_range)
        return merge_closure_status(current_status, SourceClosureStatus::BudgetExceeded)
      end

      if capture.unit_count >= @budget.max_units
        edges << PinnedRequireEdge.new(
          frame.unit.key,
          frame.unit.revision,
          discovered.literal,
          discovered.source_range,
          edge_ordinal,
          origin_root_id,
          nil,
          PinnedRequireEdgeResolution::BudgetExceeded,
          "SourceUnitBudget"
        )
        diagnostics << budget_diagnostic("source unit budget exceeded", frame.unit.key, frame.unit.revision, discovered.source_range)
        return merge_closure_status(current_status, SourceClosureStatus::BudgetExceeded)
      end

      child_ordinal = capture.captured_order.size.to_u64
      outcome = capture.capture_pinned(selected, child_ordinal, frame.unit.key, frame.unit.revision, discovered.source_range)
      next_status = absorb_outcome(current_status, outcome, diagnostics)
      captured = outcome.captured
      edges << PinnedRequireEdge.new(
        frame.unit.key,
        frame.unit.revision,
        discovered.literal,
        discovered.source_range,
        edge_ordinal,
        origin_root_id,
        captured.try(&.key),
        outcome.pinned_resolution || PinnedRequireEdgeResolution::CaptureFailure,
        outcome.diagnostic.try(&.detail_code)
      )
      if captured && outcome.complete?
        parsed = outcome.parse_result.not_nil!
        child_origin = capture.origin_root_id_for(captured.key)
        frames << CompileSessionFrame.new(captured, frame.depth + 1, child_origin, LocalRequireDiscovery.discover(parsed))
      end
      next_status
    end

    private def pinned_expansion_budget_reason(
      selections : Array(PinnedRequireSelected),
      frame : CompileSessionFrame,
      edge_count : Int32,
      capture : CompileSessionUnitCapture,
    ) : String?
      edge_cost = selections.empty? ? 1 : selections.size
      return "RequireEdgeBudget" if edge_cost > @budget.max_require_edges - edge_count

      unique = {} of Tuple(String, String) => Bool
      missing_count = 0_i64
      expected_bytes = 0_i64
      remaining_bytes = @budget.max_aggregate_bytes - capture.aggregate_bytes

      selections.each do |selected|
        key = {selected.canonical_path, selected.resolution_root_id}
        next if capture.captured_key(key[0], key[1])
        next if unique.has_key?(key)
        unique[key] = true

        return "SourceByteBudget" if selected.expected_bytes < 0 || selected.expected_bytes > @budget.max_file_bytes
        return "AggregateByteBudget" if selected.expected_bytes > remaining_bytes - expected_bytes
        expected_bytes += selected.expected_bytes
        missing_count += 1
      end

      return "DependencyDepth" if missing_count > 0 && frame.depth >= @budget.max_dependency_depth
      return "SourceUnitBudget" if capture.unit_count.to_i64 + missing_count > @budget.max_units
      nil
    end

    private def pinned_expansion_budget_message(reason : String) : String
      case reason
      when "RequireEdgeBudget"   then "require edge budget exceeded"
      when "SourceByteBudget"    then "source byte budget exceeded"
      when "AggregateByteBudget" then "aggregate byte budget exceeded"
      when "DependencyDepth"     then "dependency depth budget exceeded"
      when "SourceUnitBudget"    then "source unit budget exceeded"
      else                            "pinned expansion budget exceeded"
      end
    end

    private def absorb_outcome(
      current : SourceClosureStatus,
      outcome : CompileSessionUnitCaptureOutcome,
      diagnostics : Array(CompileDiagnostic),
    ) : SourceClosureStatus
      if status = outcome.closure_status
        current = merge_closure_status(current, status)
      end
      diagnostics << outcome.diagnostic.not_nil! if outcome.diagnostic
      current
    end

    private def merge_closure_status(current : SourceClosureStatus, candidate : SourceClosureStatus) : SourceClosureStatus
      closure_rank(candidate) > closure_rank(current) ? candidate : current
    end

    private def closure_rank(status : SourceClosureStatus) : Int32
      case status
      when SourceClosureStatus::CapturedForLocalProfile   then 0
      when SourceClosureStatus::CapturedWithPinnedSources then 1
      when SourceClosureStatus::UnknownExternalDependency then 2
      when SourceClosureStatus::Missing                   then 3
      when SourceClosureStatus::Unsupported               then 4
      when SourceClosureStatus::Cycle                     then 5
      when SourceClosureStatus::Rejected                  then 6
      when SourceClosureStatus::BudgetExceeded            then 7
      else                                                     Int32::MAX
      end
    end

    private def path_closure_status(resolution : LocalRequireResolution) : SourceClosureStatus
      case resolution
      when LocalRequireResolution::Missing                   then SourceClosureStatus::Missing
      when LocalRequireResolution::UnsupportedPath           then SourceClosureStatus::Unsupported
      when LocalRequireResolution::UnknownExternalDependency then SourceClosureStatus::UnknownExternalDependency
      when LocalRequireResolution::BudgetExceeded            then SourceClosureStatus::BudgetExceeded
      when LocalRequireResolution::Cycle                     then SourceClosureStatus::Cycle
      else                                                        SourceClosureStatus::Rejected
      end
    end

    private def require_diagnostic_details(resolution : LocalRequireResolution, literal : String, module_import : Bool = false) : Tuple(CompileDiagnosticCode, String)
      directive = module_import ? "import" : "require"
      case resolution
      when LocalRequireResolution::Missing
        {CompileDiagnosticCode::MissingRequire, "local #{directive} target is missing: #{literal}"}
      when LocalRequireResolution::UnsupportedPath
        {CompileDiagnosticCode::UnsupportedRequire, "local #{directive} spelling is outside the admitted profile: #{literal}"}
      when LocalRequireResolution::UnknownExternalDependency
        {CompileDiagnosticCode::UnknownExternalDependency, "external dependency is not resolved by this profile: #{literal}"}
      when LocalRequireResolution::BudgetExceeded
        {CompileDiagnosticCode::BudgetExceeded, "require edge budget exceeded"}
      when LocalRequireResolution::Cycle
        {CompileDiagnosticCode::RequireCycle, "require cycle encountered: #{literal}"}
      else
        {CompileDiagnosticCode::CaptureFailure, "local #{directive} target could not be captured: #{literal}"}
      end
    end

    private def pinned_refusal_diagnostic(
      refusal : PinnedRequireRefusal,
      key : SourceUnitKey,
      revision : SourceRevision,
      range : SourceSpan,
    ) : CompileDiagnostic
      CompileDiagnostic.new(
        CompileDiagnosticPhase::Discovery,
        CompileDiagnosticCode::PinnedRequireRefusal,
        refusal.message,
        key,
        revision,
        range,
        refusal.code.to_s
      )
    end

    private def budget_diagnostic(message : String, key : SourceUnitKey, revision : SourceRevision?, range : SourceSpan?) : CompileDiagnostic
      CompileDiagnostic.new(CompileDiagnosticPhase::Discovery, CompileDiagnosticCode::BudgetExceeded, message, key, revision, range)
    end
  end
end
