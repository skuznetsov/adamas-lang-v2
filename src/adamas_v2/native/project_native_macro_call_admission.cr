require "../semantic/pinned_crystal_macro_profile"
require "./project_native_macro_source_effects"

module AdamasV2
  # Authorizes ordinary native call resolution only after the exact source
  # call's ordered Crystal macro lookup has been shown not to select a macro.
  # Instances are minted by the revision or project factories below; callers
  # cannot inject an unverified context.
  class ProjectNativeMacroCallAdmission
    REFUSAL_INCOMPLETE_CONTEXT = "native macro lookup effects are incomplete for this call"
    REFUSAL_PROFILE_MISMATCH   = "pinned macro lookup profile differs from the authenticated Crystal source profile"
    REFUSAL_UNKNOWN_LOOKUP     = "native macro lookup encountered an unknown source scope"
    REFUSAL_MACRO_SELECTED     = "Crystal macro lookup selects this call before ordinary resolution"
    REFUSAL_INVALID_CONTEXT    = "native macro lookup context is not bound to this exact call"

    @pinned_environment : PinnedCrystalSourceEnvironment?
    @requested_target : String
    @profile : PinnedCrystalMacroProfile
    @project_mode : Bool
    @project_origins : ProjectSourceOrigins?
    @project_bridge : ProjectHirNativeSourceBridge?
    @project_index : ProjectCallableIndex?
    @project_effects : ProjectNativeMacroSourceEffects?
    @revision_capture_attempted : Bool
    @revision_capture_revision : SourceRevision?
    @revision_capture_tree : SyntaxTree?
    @revision_effects : ProjectNativeMacroRevisionEffects?

    private def initialize(
      @pinned_environment : PinnedCrystalSourceEnvironment?,
      requested_target : String,
      @project_mode : Bool,
      @project_origins : ProjectSourceOrigins?,
      @project_bridge : ProjectHirNativeSourceBridge?,
      @project_index : ProjectCallableIndex?,
      @project_effects : ProjectNativeMacroSourceEffects?,
    )
      @requested_target = String.new(requested_target.to_slice)
      @profile = PinnedCrystalMacroProfile.default_v1
      @revision_capture_attempted = false
      @revision_capture_revision = nil
      @revision_capture_tree = nil
      @revision_effects = nil
    end

    def self.for_revision(
      requested_target : String,
      pinned_environment : PinnedCrystalSourceEnvironment? = nil,
    ) : ProjectNativeMacroCallAdmission
      new(pinned_environment, requested_target, false, nil, nil, nil, nil)
    end

    def self.for_project(
      origins : ProjectSourceOrigins,
      bridge : ProjectHirNativeSourceBridge,
      index : ProjectCallableIndex,
      requested_target : String,
      pinned_environment : PinnedCrystalSourceEnvironment? = nil,
      scheduled : SchedulerProgram? = nil,
    ) : ProjectNativeMacroCallAdmission
      effects = ProjectNativeMacroSourceEffects.capture(origins, bridge, index, scheduled)
      new(pinned_environment, requested_target, true, origins, bridge, index, effects)
    rescue ArgumentError | IndexError | OverflowError
      new(pinned_environment, requested_target, true, origins, bridge, index, nil)
    end

    def self.capture_project(
      origins : ProjectSourceOrigins,
      source_budget : ProjectNominalIndexBudget,
      requested_target : String,
      pinned_environment : PinnedCrystalSourceEnvironment? = nil,
      scheduled : SchedulerProgram? = nil,
    ) : ProjectNativeMacroCallAdmission
      case captured = ProjectHirNativeSourceBridge.capture(origins, source_budget)
      when ProjectHirNativeSourceBridge
        index = ProjectCallableIndex.from_snapshot(captured.hir_snapshot)
        for_project(origins, captured, index, requested_target, pinned_environment, scheduled)
      else
        unavailable_project(requested_target, pinned_environment)
      end
    rescue ArgumentError | IndexError | OverflowError
      unavailable_project(requested_target, pinned_environment)
    end

    def self.unavailable_project(
      requested_target : String,
      pinned_environment : PinnedCrystalSourceEnvironment? = nil,
    ) : ProjectNativeMacroCallAdmission
      new(pinned_environment, requested_target, true, nil, nil, nil, nil)
    end

    # Checks aggregate declaration effects before any lane can publish output.
    # Callable bodies remain demand-driven and are checked only when selected.
    def refusal_for_project_effects : String?
      project_effects_refusal.try(&.message)
    end

    def project_effects_refusal : ProjectNativeMacroEffectRefusal?
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_PROFILE_MISMATCH) unless profile_supported?
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT) unless @project_mode

      effects = @project_effects
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT) unless effects
      return effects.not_nil!.refusal.not_nil! if effects.not_nil!.refusal
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT) unless effects.not_nil!.complete?
      nil
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT)
    end

    # A graph-local admission must cover the exact sealed source closure used
    # by its resolver. Re-capturing an equivalent tree is not the same proof.
    def authenticates_project_origins?(origins : ProjectSourceOrigins) : Bool
      return false unless @project_mode
      captured = @project_origins
      captured.try(&.same?(origins)) == true
    rescue ArgumentError | IndexError
      false
    end

    # Checks aggregate effects for a single source revision. This must run
    # before lowering, even when the executable root contains no calls.
    def refusal_for_revision_effects(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
    ) : String?
      revision_effects_refusal(revision, syntax_tree).try(&.message)
    end

    def revision_effects_refusal(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
    ) : ProjectNativeMacroEffectRefusal?
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_PROFILE_MISMATCH) unless profile_supported?
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_INVALID_CONTEXT) unless exact_revision_tree?(revision, syntax_tree)
      effects = revision_effects_for(revision, syntax_tree)
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT) unless effects
      return effects.not_nil!.refusal.not_nil! if effects.not_nil!.refusal
      return ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT) unless effects.not_nil!.complete?
      nil
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroEffectRefusal.new(REFUSAL_INCOMPLETE_CONTEXT)
    end

    # Called by source-revision scalar lowerers immediately before their
    # ordinary call resolvers. A project-bound instance maps the exact tree
    # and call back to the issued project site instead of weakening the check
    # to single-file facts.
    def refusal_for_revision_call(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
      call : SyntaxNode,
    ) : String?
      return REFUSAL_PROFILE_MISMATCH unless profile_supported?
      return REFUSAL_INVALID_CONTEXT unless exact_revision_call?(revision, syntax_tree, call)

      if @project_mode
        return REFUSAL_INCOMPLETE_CONTEXT if refusal = refusal_for_project_effects
        index = @project_index
        return REFUSAL_INCOMPLETE_CONTEXT unless index
        site = project_site_for_call(revision, syntax_tree, call)
        return REFUSAL_INCOMPLETE_CONTEXT unless site
        return refusal_for_project_call(index.not_nil!, site.not_nil!)
      end

      effects = revision_effects_for(revision, syntax_tree)
      return REFUSAL_INCOMPLETE_CONTEXT unless effects
      return effects.not_nil!.refusal_reason if effects.not_nil!.refusal_reason
      return REFUSAL_INCOMPLETE_CONTEXT unless effects.not_nil!.complete?
      context = effects.not_nil!.context_for(call)
      return REFUSAL_INCOMPLETE_CONTEXT unless context
      return REFUSAL_INVALID_CONTEXT unless exact_revision_context?(revision, syntax_tree, call, context.not_nil!)
      refusal_for_lookup_context(context.not_nil!)
    rescue ArgumentError | IndexError | OverflowError
      REFUSAL_INCOMPLETE_CONTEXT
    end

    # Reuse the captured project context to check a diagnostic suggestion.
    # A macro-selected call must never get a suggestion for an ordinary def.
    def zero_argument_graph_function?(syntax_tree : SyntaxTree, call : SyntaxNode) : Bool
      revision = syntax_tree.revision
      return false unless syntax_tree.language_profile.experimental_adamas? && @project_mode &&
                          exact_revision_call?(revision, syntax_tree, call)
      index = @project_index
      return false unless index && (site = project_site_for_call(revision, syntax_tree, call))
      index.zero_argument_root_function?(site) && refusal_for_project_call(index, site).nil?
    end

    # The exact site is checked against the captured index and the effects
    # owner's context. A missing or foreign owner never grants ordinary lookup.
    def refusal_for_project_call(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
    ) : String?
      return REFUSAL_PROFILE_MISMATCH unless profile_supported?
      return REFUSAL_INCOMPLETE_CONTEXT unless @project_mode
      return REFUSAL_INVALID_CONTEXT unless captured_project_index?(index) && index.owns_call_site?(site)

      effects = @project_effects
      return REFUSAL_INCOMPLETE_CONTEXT unless effects
      return effects.not_nil!.refusal_reason if effects.not_nil!.refusal_reason
      return REFUSAL_INCOMPLETE_CONTEXT unless effects.not_nil!.complete?
      context = effects.not_nil!.context_for(site)
      return REFUSAL_INCOMPLETE_CONTEXT unless context
      return REFUSAL_INVALID_CONTEXT unless exact_project_context?(index, site, context.not_nil!)
      refusal_for_lookup_context(context.not_nil!)
    rescue ArgumentError | IndexError | OverflowError
      REFUSAL_INCOMPLETE_CONTEXT
    end

    private def profile_supported? : Bool
      identity = if environment = @pinned_environment
                   PinnedCrystalMacroProfileIdentity.from_source_profile(
                     environment.profile,
                     "prelude",
                     [] of String,
                   )
                 else
                   PinnedCrystalMacroProfileIdentity.from_current_source_lock("prelude", [] of String)
                 end
      identity.target == @requested_target && @profile.supports?(identity)
    rescue ArgumentError
      false
    end

    private def exact_revision_call?(revision : SourceRevision, syntax_tree : SyntaxTree, call : SyntaxNode) : Bool
      return false unless exact_revision_tree?(revision, syntax_tree) && call.class == SyntaxNode
      resolved = syntax_tree.resolve(call.ref)
      resolved.same?(call) && resolved.kind.call?
    rescue ArgumentError | IndexError
      false
    end

    private def exact_revision_tree?(revision : SourceRevision, syntax_tree : SyntaxTree) : Bool
      revision.class == SourceRevision && syntax_tree.class == SyntaxTree && syntax_tree.revision.same?(revision)
    rescue ArgumentError | IndexError
      false
    end

    private def revision_effects_for(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
    ) : ProjectNativeMacroRevisionEffects?
      if @revision_capture_attempted && @revision_capture_revision.try(&.same?(revision)) == true &&
         @revision_capture_tree.try(&.same?(syntax_tree)) == true
        return @revision_effects
      end

      @revision_capture_attempted = true
      @revision_capture_revision = revision
      @revision_capture_tree = syntax_tree
      @revision_effects = ProjectNativeMacroSourceEffects.capture_revision(revision, syntax_tree)
    end

    private def exact_revision_context?(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
      call : SyntaxNode,
      context : ProjectNativeMacroCallContext,
    ) : Bool
      context.site.nil? && context.tree.same?(syntax_tree) &&
        context.call.same?(call) && syntax_tree.resolve(call.ref).same?(call) &&
        syntax_tree.revision.same?(revision)
    rescue ArgumentError | IndexError
      false
    end

    private def captured_project_index?(index : ProjectCallableIndex) : Bool
      captured = @project_index
      origins = @project_origins
      bridge = @project_bridge
      return false unless captured && origins && bridge

      captured.not_nil!.same?(index) &&
        origins.not_nil!.same?(bridge.not_nil!.source_origins) &&
        bridge.not_nil!.hir_snapshot.same?(index.sources)
    rescue ArgumentError
      false
    end

    private def project_site_for_call(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
      call : SyntaxNode,
    ) : ProjectDeclarationCallSite?
      origins = @project_origins
      bridge = @project_bridge
      index = @project_index
      return nil unless origins && bridge && index

      origin = origins.not_nil!.origins.find do |candidate|
        candidate.revision.same?(revision) && candidate.tree.same?(syntax_tree)
      end
      return nil unless origin

      source_ref = origin.not_nil!.ref(call.ref)
      handle = bridge.not_nil!.to_hir(source_ref)
      index.not_nil!.call_site_for_call(handle)
    rescue ArgumentError | IndexError
      nil
    end

    private def exact_project_context?(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
      context : ProjectNativeMacroCallContext,
    ) : Bool
      return false unless context.site.try(&.same?(site)) == true
      return false unless context.call_handle.try(&.same?(site.call)) == true
      return false unless index.owns_call_site?(context.site.not_nil!)

      bridge = @project_bridge || return false
      origin = @project_origins.try(&.origin_for(site.call.source_ref.unit_key)) || return false
      source_ref = bridge.to_native(site.call)
      context.source_unit_key == site.call.source_ref.unit_key &&
        source_ref.owner.same?(origin.owner) && source_ref.source_revision.same?(origin.revision) &&
        context.tree.same?(origin.tree) && context.call.ref == source_ref.node_ref &&
        context.call.same?(origin.tree.resolve(source_ref.node_ref))
    rescue ArgumentError | IndexError
      false
    end

    private def refusal_for_lookup_context(context : ProjectNativeMacroCallContext) : String?
      steps = context.lookup_steps
      return REFUSAL_INCOMPLETE_CONTEXT if steps.empty?

      steps.each do |step|
        case step
        when ProjectNativeMacroPinnedLookupStep
          outcome = @profile.lookup_local(
            step.receiver,
            context.name,
            context.positional_count,
            context.named_external_names,
            step.source_def_stop,
          )
          case outcome
          when PinnedCrystalMacroLookupKind::MacroSelected
            return REFUSAL_MACRO_SELECTED
          when PinnedCrystalMacroLookupKind::OrdinaryDefStop
            return nil
          when PinnedCrystalMacroLookupKind::NotFound
            # Continue in the source-authenticated parent order.
          else
            return REFUSAL_UNKNOWN_LOOKUP
          end
        when ProjectNativeMacroSourceLookupStep
          return REFUSAL_UNKNOWN_LOOKUP unless step.complete?
          return REFUSAL_MACRO_SELECTED if step.macro_names.includes?(context.name)
          return nil if step.def_names.includes?(context.name)
        when ProjectNativeMacroUnresolvedParentLookupStep
          return REFUSAL_UNKNOWN_LOOKUP
        when ProjectNativeMacroNoMacroLookupStep
          return nil
        else
          return REFUSAL_UNKNOWN_LOOKUP
        end
      end

      # Every lookup step was complete and returned NotFound. The native
      # ordinary resolver may proceed with that negative macro result.
      nil
    end
  end
end
