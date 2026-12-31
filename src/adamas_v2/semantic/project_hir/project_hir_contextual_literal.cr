require "./project_hir_formal_explanation"
require "./project_hir_local_types"

module AdamasV2
  # A term is local to one candidate. Only an independently synthesized
  # type can participate in input equality. Defaults and empty leaves are
  # retained separately until every independent expression has settled.
  private class ProjectHirContextualLiteral
    alias Term = ProjectHirContextualLiteral
    alias Reason = ProjectHirFormalNotApplicableReason
    record Failure, reason : Reason, literal : ProjectHirNodeHandle, target : ProjectHirTypeKey

    getter source : ProjectHirNodeHandle
    getter known : ProjectHirTypeKey?
    getter fallback : ProjectHirTypeKey?
    getter conflict : Failure?

    private def initialize(
      @source : ProjectHirNodeHandle,
      @known : ProjectHirTypeKey?,
      @fallback : ProjectHirTypeKey? = nil,
      @integer : Int64 | UInt64 | Nil = nil,
      @elements : Array(Term)? = nil,
      @conflict : Failure? = nil,
    )
    end

    def self.literal?(node : SyntaxNode) : Bool
      node.kind.array_literal? || node.kind.nonempty_array_literal? ||
        node.kind.bool_literal? || node.kind.number_literal?
    end

    def self.fixed_scalar(node : SyntaxNode) : ProjectHirPrimitiveType?
      return ProjectHirPrimitiveType::Bool if node.kind.bool_literal?
      return nil unless node.kind.number_literal? && (payload = node.integer_literal)
      ProjectHirPrimitiveType::Int32 if payload.int32_value && payload.raw_spelling.ends_with?("_i32")
    end

    def self.deferred_integer(source : ProjectHirNodeHandle, node : SyntaxNode) : Term?
      return nil unless node.kind.number_literal? && (payload = node.integer_literal)
      return nil unless payload.kind.decimal? || payload.kind.hex_int32? || payload.kind.hex_int64? || payload.kind.hex_u_int64?
      return nil if payload.raw_spelling.ends_with?("_i32") || payload.raw_spelling.ends_with?("_i64")
      new(source, nil, ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Int32), payload.value)
    end

    def self.capture(
      source : ProjectHirNodeHandle, sources : ProjectHirSourceSnapshot, types : ProjectHirLocalTypes, depth = 0,
    ) : Term?
      return nil if depth > ProjectHirLocalTypes::MAX_TYPE_DEPTH
      node = sources.resolve(source)
      case node.kind
      when .bool_literal?
        new(source, ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Bool))
      when .number_literal?
        payload = node.integer_literal
        return nil unless payload
        if payload.kind.decimal_u_int8? || payload.kind.hex_u_int8?
          return new(source, ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::UInt8))
        end
        if deferred = deferred_integer(source, node)
          return deferred
        end
        new(source, ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Int32)) if payload.int32_value
      when .array_literal?, .nonempty_array_literal?
        return nil if depth >= ProjectHirLocalTypes::MAX_TYPE_DEPTH || !types.unshadowed_array?
        unit = source.source_ref.unit_key
        tree = sources.tree_for(unit)
        refs = node.children
        # Typed arrays own a final type child. Bare [] has no children.
        if node.kind.array_literal? && !refs.empty?
          annotated_type = types.resolve_root_annotation(sources.handle(unit, tree, refs.pop))
          return nil unless annotated_type
        end
        elements = [] of Term
        independent = annotated_type
        conflict = nil
        fallback = nil
        refs.each do |ref|
          element = capture(sources.handle(unit, tree, ref), sources, types, depth + 1)
          return nil unless element
          elements << element
          conflict ||= element.conflict
          if !annotated_type && (type = element.known)
            if independent && independent != type
              conflict ||= Failure.new(Reason::LiteralTypeMismatch, element.source, independent)
            end
            independent ||= type
          end
          if type = element.fallback
            if fallback && fallback != type
              conflict ||= Failure.new(Reason::LiteralTypeMismatch, element.source, fallback)
            end
            fallback ||= type
          end
        end
        # An inconsistent subtree supplies a diagnostic, never a new binding.
        known_array = independent.try { |key| array_of(key) } if annotated_type || !conflict
        default_array = fallback.try { |key| array_of(key) } unless independent || conflict
        new(source, known_array, default_array, elements: elements, conflict: conflict)
      end
    end

    private def self.array_of(element : ProjectHirTypeKey) : ProjectHirApplicationTypeKey
      ProjectHirApplicationTypeKey.new(ProjectHirBuiltinTypeConstructor::Array, element)
    end

    def annotation_site : ProjectHirNodeHandle
      @elements.try(&.first?).try(&.annotation_site) || @source
    end

    def check(target : ProjectHirTypeKey, evidence : Array(ProjectHirLiteralEvidence)) : Failure?
      if @known && @known != target
        return Failure.new(Reason::LiteralTypeMismatch, @source, target)
      end
      evidence << ProjectHirLiteralEvidence.new(@source, target, @known.nil?)
      if elements = @elements
        unless target.is_a?(ProjectHirApplicationTypeKey) && target.constructor == ProjectHirBuiltinTypeConstructor::Array
          return Failure.new(Reason::LiteralTypeMismatch, @source, target)
        end
        elements.each do |element|
          if failure = element.check(target.argument, evidence)
            return failure
          end
        end
      elsif value = @integer
        unless target.is_a?(ProjectHirPrimitiveTypeKey) && (target.kind.u_int8? || target.kind.int32?)
          return Failure.new(Reason::LiteralTypeMismatch, @source, target)
        end
        fits = target.kind.u_int8? ? (value >= 0 && value <= 255) : (value >= Int32::MIN && value <= Int32::MAX)
        return Failure.new(Reason::LiteralOutOfRange, @source, target) unless fits
      end
      nil
    end
  end
end
