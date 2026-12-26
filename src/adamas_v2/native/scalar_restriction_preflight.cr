require "./project_source_origin"

module AdamasV2
  # A root def with fails also uses MethodSignature. The frontend only
  # authorizes the remaining method markers on concrete class members.
  private class ScalarRestrictionNativePreflight
    getter method_contract : SourceSpan?
    getter? required : Bool = false
    @failure = false
    @root_contract = false

    def initialize(origins : ProjectSourceOrigins)
      origins.origins.each do |origin|
        tree = origin.tree
        next unless tree.language_profile.experimental_adamas?
        tree.nodes.each do |node|
          if node.kind.failure_restriction?
            @failure = true
            @required = true
            next
          end
          next unless node.kind.function_signature? || node.kind.method_signature?
          children = node.children
          next unless last = children.last?
          marker = tree.resolve(last)
          next unless marker.kind.no_alloc_restriction?
          if node.kind.function_signature? || children.any? { |ref| tree.resolve(ref).kind.failure_restriction? }
            @required = true
            @root_contract = true
          else
            @method_contract ||= marker.span
          end
        end
      end
    end

    # Preserve the full native instance profile for standalone reference
    # programs, and the scalar export and failure profiles for their own ABIs.
    def mixed_profile(origins : ProjectSourceOrigins) : ScalarStackObjectProfile?
      return nil unless (@root_contract || @method_contract) && !@failure && origins.origin_count == 1
      tree = origins.root_origin.tree
      return nil unless tree.root_c_exports.empty?
      root = tree.resolve(tree.root)
      refs = root.kind.expressions? ? root.children : [root.ref]
      has_functions = refs.any? { |ref| tree.resolve(ref).kind.function_def? }
      return nil unless has_functions || @method_contract
      profile = ScalarStackObjectProfile.build(origins, mixed: true) || return nil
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

    def unproved_method : NativeCompileResult
      NativeCompileResult.new(nil, NativeDiagnostic.new(
        NativeDiagnosticCode::NoAllocUnproven,
        "cannot prove no alloc for an instance method outside a closed native instance program",
        @method_contract.not_nil!,
      ))
    end
  end
end
