module AdamasV2
  # Authenticates the common ArrayLiteral contract: ordered expression
  # children, then one recursive element type, all tied to source delimiters.
  private class TypedArrayLiteralValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @literal_source_index : TypedLiteralSourceIndex,
      @delimited_source_index : DelimitedListSourceIndex,
      @element_validator : NonemptyArrayLiteralValidator,
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.array_literal? &&
             valid_metadata_absence?(node) && !children.empty? && children.size == refs.size &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] }
        raise ArgumentError.new("ArrayLiteral requires ordered element children followed by one recursive type child")
      end

      element_count = children.size - 1
      elements = children[0, element_count]
      type_node = children.last
      unless elements.all? { |child| DelimitedExpressionGrammar.value_kind?(child.kind) } && valid_type_child?(type_node)
        raise ArgumentError.new("ArrayLiteral children must be expression elements followed by one recursive element type")
      end

      type_node.span.validate_for!(@revision)
      unless type_node.span.start_byte >= node.span.start_byte && type_node.span.end_byte == node.span.end_byte &&
             valid_type_source_span?(type_node)
        raise ArgumentError.new("ArrayLiteral type must be a source-owned recursive type ending the literal")
      end

      opening = node.span.start_byte
      closing = if elements.empty?
                  opening + 1
                else
                  @delimited_source_index.matching_bracket_close_before?(opening, type_node.span.start_byte)
                end
      unless closing && @literal_source_index.authored_open_bracket?(opening) &&
             @delimited_source_index.valid_bracket_pair?(opening, closing)
        raise ArgumentError.new("ArrayLiteral requires one scanner-authenticated source bracket pair")
      end

      if elements.empty?
        unless @layout.span_matches_at?(opening, "[]")
          raise ArgumentError.new("empty ArrayLiteral requires adjacent brackets")
        end
      else
        @element_validator.validate_elements!(node, elements, closing)
      end

      unless valid_typed_suffix_layout?(node, closing, type_node)
        raise ArgumentError.new("ArrayLiteral requires a source-owned of marker and typed suffix corridor")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def valid_type_child?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType, SyntaxNodeKind::TypeOf)
    end

    private def valid_type_source_span?(type_node : SyntaxNode) : Bool
      spelling = String.new(@revision.bytes[type_node.span.start_byte.to_i...type_node.span.end_byte.to_i])
      @layout.keyword_span_matches?(type_node.span, spelling)
    end

    private def valid_typed_suffix_layout?(node : SyntaxNode, closing : Int64, type_node : SyntaxNode) : Bool
      opening = node.span.start_byte
      type_start = type_node.span.start_byte
      return false unless opening < closing && closing < type_start && type_node.span.end_byte == node.span.end_byte

      marker = next_horizontal_marker(closing + 1, type_start, "of")
      return false unless marker && @delimited_source_index.keyword_at?(marker, "of")

      after_marker = marker + 2
      horizontal_only?(closing + 1, marker) && after_marker < type_start && horizontal_only?(after_marker, type_start)
    end

    private def next_horizontal_marker(start_byte : Int64, finish_byte : Int64, spelling : String) : Int64?
      return nil if start_byte > finish_byte
      marker = @layout.skip_horizontal_only(start_byte, finish_byte)
      return nil unless marker && marker + spelling.bytesize.to_i64 <= finish_byte &&
                        @layout.span_matches_at?(marker, spelling)
      marker
    end

    private def horizontal_only?(start_byte : Int64, finish_byte : Int64) : Bool
      @layout.skip_horizontal_only(start_byte, finish_byte) == finish_byte
    end
  end
end
