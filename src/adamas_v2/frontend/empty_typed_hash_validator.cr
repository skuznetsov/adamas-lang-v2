module AdamasV2
  # Source-shape validator for the deliberately narrow empty typed-hash atom.
  # Parser admission and this tree validator share the same captured revision;
  # the shared literal source index prevents borrowing its opening brace from
  # an opaque source region.
  private class EmptyTypedHashValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @source_index : TypedLiteralSourceIndex,
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id &&
             node.kind.hash_literal? && valid_metadata_absence?(node) &&
             children.size == 2 && refs.size == 2 &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] && valid_type_child?(child) }
        raise ArgumentError.new("HashLiteral requires exactly ordered recursive key and value type children with no metadata")
      end

      key = children[0]
      value = children[1]
      key.span.validate_for!(@revision)
      value.span.validate_for!(@revision)
      unless key.span.start_byte >= node.span.start_byte && key.span.end_byte <= value.span.start_byte &&
             value.span.start_byte >= key.span.end_byte && value.span.end_byte == node.span.end_byte &&
             valid_type_source_span?(key) && valid_type_source_span?(value) &&
             valid_hash_source_layout?(node, key, value)
        raise ArgumentError.new("HashLiteral requires source-owned braces, of/arrow markers, and ordered type spans")
      end
    end

    private def valid_type_child?(node : SyntaxNode) : Bool
      case node.kind.to_s
      when "Path", "GenericType", "NilableType", "GroupedType", "UnionType", "TypeOf"
        true
      else
        false
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def valid_type_source_span?(type_node : SyntaxNode) : Bool
      spelling = String.new(@revision.bytes[type_node.span.start_byte.to_i...type_node.span.end_byte.to_i])
      @layout.keyword_span_matches?(type_node.span, spelling)
    end

    private def valid_hash_source_layout?(node : SyntaxNode, key : SyntaxNode, value : SyntaxNode) : Bool
      start = node.span.start_byte
      finish = node.span.end_byte
      return false unless start < finish && @layout.span_matches_at?(start, "{") &&
                          value.span.end_byte == finish && @source_index.authored_open_brace?(start)

      close = next_horizontal_marker(start + 1, finish, "}")
      return false unless close
      after_close = close + 1
      of_start = next_horizontal_marker(after_close, key.span.start_byte, "of")
      return false unless of_start

      after_of = of_start + 2
      # `of` is a keyword and must be separated from the following type path.
      return false unless after_of < key.span.start_byte &&
                          horizontal_only?(after_of, key.span.start_byte)

      arrow_start = next_horizontal_marker(key.span.end_byte, value.span.start_byte, "=>")
      return false unless arrow_start
      after_arrow = arrow_start + 2
      horizontal_only?(start + 1, close) &&
        horizontal_only?(after_close, of_start) &&
        horizontal_only?(key.span.end_byte, arrow_start) &&
        horizontal_only?(after_arrow, value.span.start_byte)
    end

    private def next_horizontal_marker(start : Int64, finish : Int64, marker : String) : Int64?
      return nil if start > finish
      marker_start = @layout.skip_horizontal_only(start, finish)
      return nil unless marker_start && marker_start + marker.bytesize.to_i64 <= finish &&
                        @layout.span_matches_at?(marker_start, marker)
      marker_start
    end

    private def horizontal_only?(start : Int64, finish : Int64) : Bool
      cursor = @layout.skip_horizontal_only(start, finish)
      cursor == finish
    end
  end
end
