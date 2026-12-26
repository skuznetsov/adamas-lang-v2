require "./project_source_origin"

module AdamasV2
  # A root def with fails also uses MethodSignature. The frontend only
  # authorizes the remaining method markers on concrete class members.
  private class ScalarRestrictionNativePreflight
    getter method_contract : SourceSpan?
    getter? required : Bool = false

    def initialize(origins : ProjectSourceOrigins)
      origins.origins.each do |origin|
        tree = origin.tree
        next unless tree.language_profile.experimental_adamas?
        tree.nodes.each do |node|
          if node.kind.failure_restriction?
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
          else
            @method_contract ||= marker.span
          end
        end
      end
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
