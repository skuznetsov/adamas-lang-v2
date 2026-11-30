require "./scalar_c_export_abi"

module AdamasV2
  private class ProjectScalarExportRefusal < ArgumentError
    getter diagnostic : NativeDiagnostic

    def initialize(message : String, span : SourceSpan)
      super(message)
      @diagnostic = NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, message, span)
    end
  end

  # ABI facts come from the exact root declaration in the sealed inventory.
  class ProjectScalarExport
    getter kind : ScalarExportKind

    private def initialize(@candidate : ProjectFunctionCandidate, @kind : ScalarExportKind)
    end

    def name : String
      @candidate.name
    end

    def reference : FunctionRef
      @candidate.reference
    end

    def span : SourceSpan
      @candidate.name_span
    end

    def same_declaration?(other : ProjectScalarExport) : Bool
      @candidate.same?(other.@candidate)
    end

    def self.capture(
      origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      budget : ScalarCompileBudget,
    ) : ProjectScalarExport?
      root = origins.root_origin
      exports = root.tree.root_c_exports
      return nil if exports.empty?
      definition = exports.first
      if exports.size > 1
        raise ProjectScalarExportRefusal.new("a scalar C library requires exactly one root fun", exports[1].span)
      end
      if origins.origin_count != 1 || origins.require_edge_count != 0
        raise ProjectScalarExportRefusal.new("a scalar C library requires one source file without imports", definition.span)
      end

      root_node = root.tree.resolve(root.tree.root)
      if root_node.kind.expressions?
        root_node.children.each do |ref|
          node = root.tree.resolve(ref)
          budget.consume!(node.span)
          next if node.kind.function_def?

          if node.kind.method_def?
            signature = root.tree.resolve(node.children.first)
            unless signature.children.any? { |child| root.tree.resolve(child).kind.common_type_root? }
              message = "scalar def helper '#{node.name}' requires an explicit result type"
              raise ProjectScalarExportRefusal.new(message, node.name_span.not_nil!)
            end
          end
          raise ProjectScalarExportRefusal.new("a scalar C library admits only the export and scalar def helpers at file scope", node.span)
        end
      end

      name = definition.name.not_nil!
      candidate = inventory.candidates_named(name).find do |entry|
        entry.origin.same?(root) && entry.definition_ref.node_ref == definition.ref
      end
      raise ArgumentError.new("scalar C export is missing from its sealed inventory") unless candidate

      if name == "main" || !name.matches?(/\A[A-Za-z][A-Za-z0-9_]*\z/)
        raise ProjectScalarExportRefusal.new("scalar C export requires an ASCII C identifier starting with a letter and distinct from main", candidate.name_span)
      end
      signature = root.tree.resolve(definition.children.first)
      budget.consume!(signature.span, candidate.parameter_count + 1)
      result_type = candidate.result_type
      parameters = candidate.parameter_types
      kind = ScalarCExportABI.kind(parameters, result_type) if result_type
      unless candidate.supported? && kind
        message = if result_type.try(&.frame_type?) || parameters.any?(&.frame_type?)
                    "hosted frame C export requires BorrowedBytes and FrameOutput parameters, in that order, and a FrameStatus result"
                  elsif result_type.try(&.borrowed_byte_type?) || parameters.any?(&.borrowed_byte_type?)
                    "borrowed C export requires a single first BorrowedBytes parameter, scalar integer remainder, and a UInt32 result"
                  else
                    "scalar C export requires Int32 or UInt64 parameters and result"
                  end
        raise ProjectScalarExportRefusal.new(message, signature.span)
      end
      new(candidate, kind)
    end
  end
end
