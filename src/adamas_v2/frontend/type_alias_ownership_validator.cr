module AdamasV2
  # Every TypeAlias is rechecked against its complete-tree owner, regardless
  # of whether its value is a single Path or a Path-arm UnionType.
  private class TypeAliasOwnershipValidator
    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("TypeAlias parent index must cover the syntax arena")
      end

      @nodes.each_with_index do |node, index|
        next unless node.kind.type_alias?

        node.span.validate_for!(@revision)
        validate_type_alias_shape!(node)

        body_index = parent_index[index]?
        unless body_index && body_index >= 0
          raise ArgumentError.new("TypeAlias must be a direct ModuleDef NominalBody member")
        end
        body = @nodes[body_index]?
        unless body && body.kind.nominal_body? && body.children.includes?(node.ref)
          raise ArgumentError.new("TypeAlias must be a direct NominalBody member")
        end

        owner_index = parent_index[body_index]?
        owner = owner_index && owner_index >= 0 ? @nodes[owner_index]? : nil
        unless owner && owner.kind.module_def? && owner.children.last? == body.ref
          raise ArgumentError.new("TypeAlias requires the final NominalBody of a direct ModuleDef owner")
        end
      end
    end

    private def validate_type_alias_shape!(node : SyntaxNode) : Nil
      children = node.children.map do |ref|
        child = node_for_ref(ref)
        child || raise ArgumentError.new("TypeAlias child is outside the syntax arena")
      end
      unless neutral_type_alias_node?(node) && children.size == 2 &&
             valid_name_path?(children.first) && valid_alias_value?(children.last) &&
             @layout.valid_type_alias_layout?(node, children)
        raise ArgumentError.new("TypeAlias source roles must be [one unqualified Path, Path-or-flat-Path-Union]")
      end
    end

    private def valid_name_path?(node : SyntaxNode) : Bool
      return false unless neutral_path_node?(node) && !node.path_is_absolute && node.children.size == 1
      valid_path_node?(node)
    end

    private def valid_alias_value?(node : SyntaxNode) : Bool
      return valid_path_node?(node) if node.kind.path?
      return false unless neutral_type_node?(node) && node.kind.union_type? && node.children.size >= 2

      arms = node.children.map do |ref|
        child = node_for_ref(ref)
        return false unless child && child.kind.path? && valid_path_node?(child)
        child
      end
      @layout.valid_union_type_layout?(arms, node.span)
    end

    private def valid_path_node?(node : SyntaxNode) : Bool
      return false unless neutral_path_node?(node) && node.children.size >= 1

      segments = node.children.map do |ref|
        child = node_for_ref(ref)
        return false unless child && child.kind.path_segment? && child.children.empty?
        name = child.name
        return false unless name
        return false unless @layout.span_matches?(child.span, name)
        child
      end
      @layout.valid_constant_path_layout?(node, segments)
    end

    private def neutral_type_alias_node?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    end

    private def neutral_type_node?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    end

    private def neutral_path_node?(node : SyntaxNode) : Bool
      node.kind.path? && node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
        node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    end

    private def node_for_ref(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
