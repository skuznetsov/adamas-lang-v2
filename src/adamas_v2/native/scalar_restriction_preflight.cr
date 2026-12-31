require "./project_source_origin"
require "../semantic/project_hir/project_hir_private_generic_signature"

module AdamasV2
  # A root def with fails also uses MethodSignature. The frontend only
  # authorizes the remaining method markers on concrete class members.
  private class ScalarRestrictionNativePreflight
    getter method_contract : SourceSpan?
    getter no_raise_method : SourceSpan?
    @no_raise_root = false
    getter user_contract : SourceSpan?
    getter cleanup : SourceSpan?
    getter async_worker : SourceSpan?
    getter named_constraint : SourceSpan?
    getter private_inference : SourceSpan?
    getter? has_classes : Bool = false
    getter collision : SourceSpan?
    getter? required : Bool = false
    @failure = false
    @root_contract = false

    def initialize(origins : ProjectSourceOrigins)
      origins.origins.each do |origin|
        tree = origin.tree
        next unless tree.language_profile.experimental_adamas?
        @async_worker ||= tree.first_async_worker_span
        @private_inference ||= ProjectHirPrivateGenericSignature.root_candidates(tree).first?.try(&.span)
        tree.nodes.each do |node|
          @user_contract ||= node.span if ScalarContractSyntax.directive?(tree, node)
          @cleanup ||= node.span if ScalarScopeSyntax.obligation?(tree, node)
          @has_classes = true if node.kind.class_def?
          @named_constraint ||= node.span if node.kind.named_constraint?
          if (node.kind.function_def? || node.kind.method_def?) && node.name.in?("requires", "ensures", "invariant", "old", "result")
            @collision ||= node.name_span || node.span
          end
          if node.kind.failure_restriction?
            @failure = true
            @required = true
            next
          end
          next unless node.kind.function_signature? || node.kind.method_signature?
          children = node.children
          root = node.kind.function_signature? || children.any? { |ref| tree.resolve(ref).kind.failure_restriction? }
          if children.last?.try { |ref| tree.resolve(ref).kind.no_raise_restriction? }
            marker = tree.resolve(children.pop)
            if root
              @required = true
              @no_raise_root = true
            else
              @no_raise_method ||= marker.span
            end
          end
          next unless last = children.last?
          marker = tree.resolve(last)
          next unless marker.kind.no_alloc_restriction?
          if root
            @required = true
            @root_contract = true
          else
            @method_contract ||= marker.span
          end
        end
      end
    end

    # A selected scheduler checks every worker's failure channel and
    # whole-run no alloc obligation. Keep other contracts on their own paths.
    def scheduler_eligible? : Bool
      !@private_inference && !@named_constraint && !@no_raise_root && !@no_raise_method && !@method_contract &&
        !@cleanup && !@user_contract && (!@required || @root_contract || @failure)
    end

    # Preserve the full native instance profile for standalone reference
    # programs, and the scalar export and failure profiles for their own ABIs.
    def mixed_profile(origins : ProjectSourceOrigins) : ScalarStackObjectProfile?
      return nil unless (@root_contract || @method_contract || @no_raise_root || @no_raise_method || (@user_contract && @has_classes)) && !@failure && origins.origin_count == 1
      tree = origins.root_origin.tree
      return nil unless tree.root_c_exports.empty?
      root = tree.resolve(tree.root)
      refs = root.kind.expressions? ? root.children : [root.ref]
      has_functions = refs.any? { |ref| tree.resolve(ref).kind.function_def? }
      return nil unless has_functions || @method_contract || @no_raise_method || @user_contract
      profile = ScalarStackObjectProfile.build(origins, mixed: true) || return nil
      return profile if @user_contract || @no_raise_method || @no_raise_root
      if @method_contract
        return profile if has_functions || !profile.int32_fields_only?
      elsif @root_contract
        # Getter-only functions keep their existing export-capable pipeline.
        return profile unless ScalarStackObjectProfile.build(origins)
        refs.each do |ref|
          node = tree.resolve(ref)
          return profile if node.kind.call? && node.name == "puts"
          next unless node.kind.function_def? && (signature = node.children.first?)
          # Outside this closed program the scalar ABI reserves UInt32 for
          # borrowed bytes and requires unqualified scalar type names.
          tree.resolve(signature).children.each do |part|
            type = tree.resolve(part)
            type = tree.resolve(type.children.first) if type.kind.parameter? && type.children.size == 1
            next unless scalar = profile.field_type(type)
            return profile if scalar.u_int32? || type.path_is_absolute
          end
        end
      end
      nil
    end

    # The scalar C ABI already admits getter-only objects under no alloc.
    # Reuse that proof only for inert classes with no executable clauses.
    def scalar_export_objects?(origins : ProjectSourceOrigins) : Bool
      @root_contract && !@method_contract && !origins.root_origin.tree.root_c_exports.empty? &&
        !ScalarStackObjectProfile.build(origins).nil?
    end

    def unproved_method : NativeCompileResult
      NativeCompileResult.new(nil, NativeDiagnostic.new(
        NativeDiagnosticCode::NoAllocUnproven,
        "cannot prove no alloc for an instance method outside a closed native instance program",
        @method_contract.not_nil!,
      ))
    end
  end
end
