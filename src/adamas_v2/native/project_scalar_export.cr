require "./scalar_c_export_abi"

module AdamasV2
  private class ProjectScalarExportRefusal < ArgumentError
    getter diagnostic : NativeDiagnostic

    def initialize(message : String, span : SourceSpan, code : NativeDiagnosticCode = NativeDiagnosticCode::UnsupportedSyntax)
      super(message)
      @diagnostic = NativeDiagnostic.new(code, message, span)
    end
  end

  # ABI facts come from the exact root declaration in the sealed inventory.
  class ProjectScalarExport
    getter abi : ScalarCExportABI

    private def initialize(@candidate : ProjectFunctionCandidate, @abi : ScalarCExportABI)
    end

    def kind : ScalarExportKind
      @abi.kind
    end

    def allows_local_union? : Bool
      kind.scalar? && @candidate.origin.tree.language_profile.experimental_adamas?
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
      @candidate.same?(other.@candidate) && @abi.same_abi?(other.abi)
    end

    def self.capture(
      origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      budget : ScalarCompileBudget,
    ) : ProjectScalarExport?
      export = capture_entry(origins, inventory, budget)
      # Field types belong to the whole root. Its synthetic main always has
      # scalar scope, even when the authenticated C entry borrows bytes.
      if (span = inventory.match_domains.try(&.borrowed_field_span)) && !export.try(&.kind.borrows_bytes?)
        raise ProjectScalarExportRefusal.new("a UInt32 enum field requires a borrowed export", span, NativeDiagnosticCode::InvalidType)
      end
      export
    end

    private def self.capture_entry(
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
      if !origins.adamas_modules? && (origins.origin_count != 1 || origins.require_edge_count != 0)
        raise ProjectScalarExportRefusal.new("a scalar C library requires one source file without imports", definition.span)
      end

      root_node = root.tree.resolve(root.tree.root)
      if root_node.kind.expressions?
        stack_profile = ScalarStackObjectProfile.build(origins) if inventory.no_alloc_count > 0
        root_node.children.each do |ref|
          node = root.tree.resolve(ref)
          budget.consume!(node.span)
          next if origins.adamas_modules? && node.kind.require?
          next if node.kind.function_def? || inventory.failure_declaration?(root, node) || stack_profile.try(&.owns?(ref))
          next if ProjectFunctionInventory.failure_method_definition?(origins, root, node)

          refuse_helper!(root.tree, node) if node.kind.method_def?
          if node.kind.visibility_modifier?
            declaration = root.tree.resolve(node.children.first)
            if declaration.kind.method_def?
              keyword = node.visibility.not_nil!.private? ? "private" : "protected"
              start = node.span.start_byte
              span = SourceSpan.new(root.tree.revision, start, start + keyword.bytesize)
              raise ProjectScalarExportRefusal.new("scalar def helper '#{declaration.name}' does not support visibility modifiers", span)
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
      budget.consume!(signature.span, signature.child_count)
      result_type = candidate.result_type
      parameters = candidate.parameter_types
      abi = ScalarCExportABI.capture(parameters, result_type) if result_type
      unless candidate.supported? && abi
        message = if result_type.try(&.frame_type?) || parameters.any?(&.frame_type?)
                    "hosted frame C export requires BorrowedBytes and FrameOutput parameters, in that order, and a FrameStatus result"
                  elsif result_type.try(&.borrowed_int32?) || parameters.any?(&.borrowed_int32?)
                    "borrowed Int32 C export requires a first BorrowedInt32 parameter, scalar integer remainder, and an Int32 result"
                  elsif result_type.try(&.borrowed_byte_type?) || parameters.any?(&.borrowed_byte_type?)
                    "borrowed C export requires a single first BorrowedBytes parameter, scalar integer remainder, and a UInt32 result"
                  else
                    "scalar C export requires Int32 or UInt64 parameters and result"
                  end
        raise ProjectScalarExportRefusal.new(message, signature.span)
      end
      if origins.adamas_modules? && !abi.kind.scalar?
        raise ProjectScalarExportRefusal.new("module C entries require scalar integer parameters and result", signature.span)
      end
      if inventory.typed_failure_mode? && inventory.candidates_named("export_result").empty? &&
         (status_map = capture_status_map(root.tree, inventory, definition, candidate))
        names = status_map.c_names(name)
        prefix = name.underscore.upcase
        identifiers = ["#{prefix}_OK", "#{prefix}_INVALID_ARGUMENT"] + names
        unless identifiers.all? { |identifier| identifier.matches?(/\A[A-Z][A-Z0-9_]*\z/) } &&
               identifiers.uniq.size == identifiers.size && !identifiers.includes?(name)
          raise ProjectScalarExportRefusal.new("scalar C export status names must be distinct ASCII C identifiers", candidate.name_span)
        end
        abi = ScalarCExportABI.capture(parameters, result_type.not_nil!, status_map)
        raise ProjectScalarExportRefusal.new("status-mapped scalar C export requires an Int32 result", signature.span) unless abi
      end
      new(candidate, abi)
    end

    # The only mapped export form is a single direct helper call followed by
    # explicit status entries. No expression in this list is evaluated here.
    private def self.capture_status_map(
      tree : SyntaxTree,
      inventory : ProjectFunctionInventory,
      definition : SyntaxNode,
      export : ProjectFunctionCandidate,
    ) : ScalarStatusMap?
      body = tree.resolve(definition.children.last)
      return unless body.kind.function_body?
      statements = ScalarContractSyntax.statements(tree, body.children)
      prefix = ScalarContractSyntax.prefix(tree, statements)
      return unless statements.size == prefix + 1
      expression = tree.resolve(statements[prefix])
      return unless expression.kind.call? && expression.name == "export_result"
      unless direct_call?(expression) && expression.children.size >= 2
        raise ProjectScalarExportRefusal.new("export_result requires a direct helper call and status mappings", expression.span)
      end
      unless export.result_type == ScalarValueType::Int32 && export.parameter_types.all?(&.integer?)
        raise ProjectScalarExportRefusal.new("status-mapped scalar C export requires an Int32 result and scalar integer parameters", export.name_span)
      end

      call = tree.resolve(expression.children.first)
      unless direct_call?(call) && (helper_name = call.name) &&
             call.children.all? { |ref| simple_argument?(tree.resolve(ref)) }
        raise ProjectScalarExportRefusal.new("export_result requires a direct named fallible scalar helper call", call.span)
      end
      lookup = inventory.lookup_top_level_free_function(helper_name)
      unless lookup.is_a?(ProjectFunctionUnique)
        raise ProjectScalarExportRefusal.new("export_result requires a unique named fallible scalar helper", call.span)
      end
      helper = lookup.candidate
      domain = helper.failure_domain
      unless !helper.same?(export) && helper.supported? && helper.fallible? && domain &&
             helper.result_type == export.result_type
        raise ProjectScalarExportRefusal.new("export_result requires a named fallible scalar helper with the same Int32 result", call.span)
      end

      if domain.has_payload?
        raise ProjectScalarExportRefusal.new("export_result cannot map errors with fields", call.span)
      end
      variants = [] of SyntaxNode
      tags = [] of Int32
      codes = [] of Int32
      expression.children.skip(1).each do |ref|
        status = tree.resolve(ref)
        unless direct_call?(status) && status.name == "status" && status.children.size == 2
          raise ProjectScalarExportRefusal.new("expected status(Domain::Variant, positive Int32 literal)", status.span)
        end
        variant, literal = status.children.map { |child| tree.resolve(child) }
        tag = domain.tag(tree, variant)
        unless tag
          raise ProjectScalarExportRefusal.new("status variant must belong to the helper's declared failure domain", variant.span)
        end
        if tags.includes?(tag)
          raise ProjectScalarExportRefusal.new("duplicate status variant in export_result", variant.span)
        end
        code = literal.kind.number_literal? ? literal.integer_literal.try(&.int32_value) : nil
        unless code && code > 0
          raise ProjectScalarExportRefusal.new("status code must be a positive Int32 literal", literal.span)
        end
        if codes.includes?(code)
          raise ProjectScalarExportRefusal.new("status codes must be distinct", literal.span)
        end
        variants << variant
        tags << tag
        codes << code
      end
      unless tags.sort == domain.tags.sort
        raise ProjectScalarExportRefusal.new("status mappings must cover every declared failure variant exactly once", expression.span)
      end
      ScalarStatusMap.capture(tree, domain, variants, codes)
    end

    private def self.direct_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.call_form == CallForm::ParenthesizedDirect
    end

    private def self.simple_argument?(node : SyntaxNode) : Bool
      !node.kind.named_argument? && !node.kind.call_argument_splat? && !node.kind.block_argument?
    end

    private def self.refuse_helper!(tree : SyntaxTree, node : SyntaxNode) : NoReturn
      signature = tree.resolve(node.children.first)
      name_span = node.name_span.not_nil!
      helper = "scalar def helper '#{node.name}'"
      result : SyntaxNode? = nil

      signature.children.each do |ref|
        part = tree.resolve(ref)
        case part.kind
        when .method_parameter?
          children = part.children
          restriction = children.first?.try { |child| tree.resolve(child) }
          param = "#{helper} parameter '#{part.name}'"
          if restriction.nil? || restriction.kind.parameter_default?
            raise ProjectScalarExportRefusal.new("#{param} requires an explicit type", part.name_span.not_nil!)
          end
          if default = children[1]?
            raise ProjectScalarExportRefusal.new("#{param} does not support a default value", tree.resolve(default).span)
          end
        when .method_splat_parameter?
          raise ProjectScalarExportRefusal.new("#{helper} does not support splat parameters", part.span)
        else
          result = part if part.kind.common_type_root?
        end
      end

      unless result
        raise ProjectScalarExportRefusal.new("#{helper} requires an explicit result type", name_span)
      end
      if tree.resolve(node.children.last).child_count == 0 && (type = ProjectFunctionInventory.scalar_type(tree, result.ref))
        raise ProjectScalarExportRefusal.new("#{helper} requires a body that returns #{type}", name_span)
      end

      raise ProjectScalarExportRefusal.new("#{helper} has a signature outside the native scalar slice", signature.span)
    end
  end
end
