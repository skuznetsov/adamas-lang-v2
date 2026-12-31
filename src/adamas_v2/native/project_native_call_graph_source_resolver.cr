require "../semantic/project_callable_batch_session"
require "./project_hir_native_source_bridge"
require "./scalar_source_call_resolver"

module AdamasV2
  # Registers a selected declaration with the one graph builder that owns
  # dense references, body checking, and memoized result types.
  alias ProjectNativeCallGraphTargetRegistration = Proc(
    ProjectCallableLookupFound,
    ProjectDeclarationCallSite,
    Array(ScalarValueType),
    ScalarSourceCallResolution,
  )

  # Origin-bound adapter between checked scalar lowering and the immutable
  # semantic batch session. It maps only exact source call occurrences through
  # the retained bridge; it does not resolve names or traverse syntax itself.
  class ProjectNativeCallGraphSourceResolver < ScalarSourceCallResolver
    getter origin : ProjectSourceOrigin

    @bridge : ProjectHirNativeSourceBridge
    @index : ProjectCallableIndex
    @session : ProjectCallableBatchSession
    @target_registration : ProjectNativeCallGraphTargetRegistration
    @macro_call_admission : ProjectNativeMacroCallAdmission?

    def initialize(
      @bridge : ProjectHirNativeSourceBridge,
      @index : ProjectCallableIndex,
      @session : ProjectCallableBatchSession,
      @origin : ProjectSourceOrigin,
      @target_registration : ProjectNativeCallGraphTargetRegistration,
      @macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
      @contract_inventory : ProjectFunctionInventory? = nil,
      @enclosing_bindings : Array(ProjectCallableScalarType)? = nil,
    )
      unless @bridge.class == ProjectHirNativeSourceBridge &&
             @index.class == ProjectCallableIndex && @session.class == ProjectCallableBatchSession &&
             @index.sources.same?(@bridge.hir_snapshot) && @session.index.same?(@index) &&
             @bridge.source_origins.owns?(@origin) &&
             (@contract_inventory.nil? || @contract_inventory.not_nil!.source_origins.same?(@bridge.source_origins))
        raise ArgumentError.new("source-call resolver inputs must share one captured bridge, index, session, and origin")
      end
    end

    def resolve_source_call(
      syntax_tree : SyntaxTree,
      call_ref : NodeRef,
      argument_refs : Array(NodeRef),
      argument_types : Array(ScalarValueType),
      budget : ScalarCompileBudget?,
    ) : ScalarSourceCallResolution
      site = exact_site(syntax_tree, call_ref)
      unless supported_call_site?(site, syntax_tree, call_ref, argument_refs)
        refuse(NativeDiagnosticCode::UnsupportedSyntax, "source call shape is outside the graph profile", site.call_span)
      end
      unless argument_types.size == argument_refs.size
        refuse(NativeDiagnosticCode::InvalidScalarTree, "source argument types differ in count from the checked call", site.call_span)
      end
      if (inventory = @contract_inventory) && (name = site.name) && site.call_form == CallForm::ParenthesizedDirect
        candidate = inventory.lookup_top_level_free_function(name)
        if candidate.is_a?(ProjectFunctionUnique) && candidate.candidate.no_raise? && !candidate.candidate.fallible?
          refuse(NativeDiagnosticCode::UnsupportedSyntax,
            "graph callers cannot call the concrete no raise function '#{name}'", site.call_span)
        end
        if candidate.is_a?(ProjectFunctionUnique) && candidate.candidate.no_alloc? && !candidate.candidate.fallible?
          refuse(NativeDiagnosticCode::UnsupportedSyntax,
            "graph callers cannot call the concrete no alloc function '#{name}'", site.call_span)
        end
        if candidate.is_a?(ProjectFunctionUnique) && candidate.candidate.fallible?
          refuse(NativeDiagnosticCode::InvalidType,
            "fallible call '#{name}' requires 'try' in a function with a typed error channel. Graph callers have no such channel.",
            site.call_span)
        end
      end
      generic_candidate = @session.has_generic_callable_candidate?(site)
      if generic_candidate
        admission = @macro_call_admission || refuse(
          NativeDiagnosticCode::UnsupportedSyntax,
          "generic graph selection requires authenticated macro admission",
          site.call_span,
        )
        unless admission.authenticates_project_origins?(@bridge.source_origins)
          refuse(NativeDiagnosticCode::UnsupportedSyntax, "generic graph selection requires admission for this exact project source closure", site.call_span)
        end
        if refusal = admission.project_effects_refusal
          refuse(NativeDiagnosticCode::UnsupportedSyntax, refusal.message, refusal.span || site.call_span)
        end
        call = syntax_tree.resolve(call_ref)
        if refusal = admission.refusal_for_revision_call(@origin.revision, syntax_tree, call)
          refuse(NativeDiagnosticCode::UnsupportedSyntax, refusal.not_nil!, site.call_span)
        end
      else
        refuse_macro_selected!(syntax_tree, call_ref, site.call_span)
      end

      demand = argument_refs.map_with_index do |ref, index|
        callable_type(argument_types[index], syntax_tree.resolve(ref).span)
      end
      selection = if bindings = @enclosing_bindings
                    @session.select_generic_body_call(site, demand, bindings)
                  else
                    @session.select(site, demand)
                  end
      case selection
      when ProjectCallableLookupFound
        resolution = @target_registration.call(selection, site, argument_types)
        expected_parameters = selection.argument_types.map { |type| scalar_type(type, site.call_span) }
        unless resolution.parameter_types == expected_parameters
          refuse(NativeDiagnosticCode::InvalidType, "checked body formal types differ from selected source signature", site.call_span)
        end
        resolution
      when ProjectCallableLookupAbsent
        if selection.known_candidate_count > 0
          refuse(NativeDiagnosticCode::InvalidType, "checked call argument types do not match a captured source signature", site.call_span)
        else
          refuse(NativeDiagnosticCode::UnresolvedImplicitCall, "no captured source callable matches this call", site.call_span)
        end
      when ProjectCallableLookupUnknown
        if selection.reason.missing_method_name_witness?
          refuse(NativeDiagnosticCode::UnresolvedImplicitCall, "no captured source callable matches this call", site.call_span)
        elsif selection.reason.unsupported_type_identity?
          message = if generic_candidate
                      "native graph call '#{site.name}' requires unshadowed builtin Int32 and Bool types"
                    else
                      "native graph call '#{site.name}' has a signature outside the concrete graph profile. Parameters require builtin ::Int32 and results require builtin ::Int32 or ::Bool"
                    end
          refuse(NativeDiagnosticCode::UnsupportedSyntax, message, site.call_span)
        else
          refuse(NativeDiagnosticCode::UnsupportedSyntax, "source call selection is unknown: #{selection.reason}", site.call_span)
        end
      when ProjectCallableLookupInvalidReference
        refuse(NativeDiagnosticCode::InvalidScalarTree, "source call site is foreign or stale", site.call_span)
      else
        refuse(NativeDiagnosticCode::InvalidScalarTree, "callable batch returned an unsupported selection result", site.call_span)
      end
    rescue error : ScalarCallResolutionError
      raise error
    rescue ArgumentError | IndexError
      refuse(NativeDiagnosticCode::InvalidScalarTree, "source call could not be authenticated by the captured project", nil)
    end

    def record_primitive(
      syntax_tree : SyntaxTree,
      operator_ref : NodeRef,
      operand_refs : Array(NodeRef),
      operand_types : Array(ScalarValueType),
      result_type : ScalarValueType,
      budget : ScalarCompileBudget?,
    ) : Nil
      site = exact_site(syntax_tree, operator_ref)
      unless site.invocation_kind.call? && site.block.nil? && site.call_form.try(&.operator?)
        refuse(NativeDiagnosticCode::UnsupportedSyntax, "operator is not an admitted direct primitive site", site.call_span)
      end
      refuse_macro_selected!(syntax_tree, operator_ref, site.call_span)

      expected_refs = site.call_children.map do |child|
        @bridge.to_native(child).node_ref
      end
      unless expected_refs == operand_refs
        refuse(NativeDiagnosticCode::InvalidScalarTree, "operator operands differ from their ordered source children", site.call_span)
      end

      operand_handles = operand_refs.map { |ref| hir_handle(syntax_tree, ref) }
      demand_types = operand_types.map { |type| callable_type(type, site.call_span) }
      result = @session.record_primitive(site, operand_handles, demand_types, callable_type(result_type, site.call_span))
      unless result.is_a?(ProjectCallableBatchPrimitiveRecorded)
        refuse(NativeDiagnosticCode::UnsupportedSyntax, "operator site has no authenticated primitive disposition", site.call_span)
      end
      nil
    rescue error : ScalarCallResolutionError
      raise error
    rescue ArgumentError | IndexError
      refuse(NativeDiagnosticCode::InvalidScalarTree, "operator site could not be authenticated by the captured project", nil)
    end

    private def exact_site(syntax_tree : SyntaxTree, call_ref : NodeRef) : ProjectDeclarationCallSite
      unless syntax_tree.class == SyntaxTree && syntax_tree.same?(@origin.tree)
        refuse(NativeDiagnosticCode::InvalidScalarTree, "scalar call tree differs from its captured source origin", nil)
      end
      handle = hir_handle(syntax_tree, call_ref)
      site = @index.call_site_for_call(handle)
      refuse(NativeDiagnosticCode::InvalidScalarTree, "source call has no unique issued inventory site", nil) unless site
      site.not_nil!
    end

    private def refuse_macro_selected!(syntax_tree : SyntaxTree, call_ref : NodeRef, span : SourceSpan?) : Nil
      return unless admission = @macro_call_admission

      call = syntax_tree.resolve(call_ref)
      refusal = admission.refusal_for_revision_call(@origin.revision, syntax_tree, call)
      if refusal
        refuse(NativeDiagnosticCode::UnsupportedSyntax, refusal.not_nil!, span)
      end
    rescue ArgumentError | IndexError
      refuse(NativeDiagnosticCode::UnsupportedSyntax, "macro admission could not authenticate the exact source call", span)
    end

    private def hir_handle(syntax_tree : SyntaxTree, ref : NodeRef) : ProjectHirNodeHandle
      raise ArgumentError.new("source call tree differs from its captured origin") unless syntax_tree.same?(@origin.tree)
      @bridge.to_hir(@origin.ref(ref))
    end

    private def supported_call_site?(
      site : ProjectDeclarationCallSite,
      syntax_tree : SyntaxTree,
      call_ref : NodeRef,
      argument_refs : Array(NodeRef),
    ) : Bool
      return false unless @index.owns_call_site?(site)
      return false unless site.invocation_kind.call? && site.block.nil?
      return false unless site.call.source_ref.unit_key == @origin.unit_key && site.call.source_ref.node_ref == call_ref

      call_node = syntax_tree.resolve(call_ref)
      return false unless call_node.kind.call? && call_node.call_form == site.call_form && call_node.name == site.name
      children = call_node.children
      facts = site.call_children
      return false unless children.size == facts.size
      return false unless children.each_with_index.all? do |child_ref, index|
                            child = facts[index]
                            child.source_ref.unit_key == @origin.unit_key &&
                            @bridge.to_native(child).node_ref == child_ref
                          end

      call_form = site.call_form
      return false unless call_form
      expected_arguments = case call_form
                           when CallForm::ParenthesizedDirect
                             children
                           when CallForm::ReceiverParenthesized
                             children.skip(1).to_a
                           else
                             return false
                           end
      expected_arguments == argument_refs
    rescue ArgumentError | IndexError
      false
    end

    private def callable_type(type : ScalarValueType, span : SourceSpan) : ProjectCallableScalarType
      case type
      when ScalarValueType::Int32
        ProjectCallableScalarType::Int32
      when ScalarValueType::Bool
        ProjectCallableScalarType::Bool
      when ScalarValueType::UInt64
        refuse(NativeDiagnosticCode::InvalidType, "UInt64 is outside the native call graph. This position supports Int32 and Bool", span)
      else
        refuse(NativeDiagnosticCode::InvalidType, "source callable argument has no value type", span)
      end
    end

    private def scalar_type(type : ProjectCallableScalarType, span : SourceSpan) : ScalarValueType
      case type
      when ProjectCallableScalarType::Int32
        ScalarValueType::Int32
      when ProjectCallableScalarType::Bool
        ScalarValueType::Bool
      else
        refuse(NativeDiagnosticCode::InvalidType, "source callable signature has no scalar value type", span)
      end
    end

    private def refuse(code : NativeDiagnosticCode, message : String, span : SourceSpan?) : NoReturn
      raise ScalarCallResolutionError.new(NativeDiagnostic.new(code, message, span))
    end
  end
end
