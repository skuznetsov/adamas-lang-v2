require "set"

module AdamasV2
  # Source-shape validator for the deliberately narrow empty typed-hash atom.
  # Parser admission and this tree validator share the same captured revision;
  # a per-revision lexical index also prevents borrowing the opening brace
  # from a comment or a string literal.
  private class EmptyTypedHashValidator
    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout)
      @source_index = EmptyTypedHashSourceIndex.new(@revision)
      @source_text = String.new(@revision.bytes)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id &&
             node.kind.hash_literal? && valid_metadata_absence?(node) &&
             children.size == 2 && refs.size == 2 &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] && child.kind.path? }
        raise ArgumentError.new("HashLiteral requires exactly ordered key and value Path children with no metadata")
      end

      key = children[0]
      value = children[1]
      key.span.validate_for!(@revision)
      value.span.validate_for!(@revision)
      unless key.span.start_byte >= node.span.start_byte && key.span.end_byte <= value.span.start_byte &&
             value.span.start_byte >= key.span.end_byte && value.span.end_byte == node.span.end_byte &&
             valid_relative_path?(key) && valid_relative_path?(value) &&
             valid_hash_source_layout?(node, key, value)
        raise ArgumentError.new("HashLiteral requires source-owned braces, of/arrow markers, and relative single-segment paths")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def valid_relative_path?(path : SyntaxNode) : Bool
      # Path nodes are earlier arena entries than their HashLiteral parent, so
      # their shape dispatch has already authenticated exactly one source-owned
      # PathSegment and the full path spelling. Recheck the complete source
      # span as one token: a forged Path may otherwise cover only the `Value`
      # prefix of `ValueSuffix`.
      return false unless path.kind.path? && path.children.size == 1 && !path.path_is_absolute &&
                          valid_metadata_absence?(path)

      spelling = @source_text.byte_slice(path.span.start_byte.to_i, (path.span.end_byte - path.span.start_byte).to_i)
      @layout.keyword_span_matches?(path.span, spelling)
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

  # This is a bounded lexical-origin check, not a second parser. It indexes
  # opening braces outside comments and the scanner's admitted plain strings;
  # ambiguous literal forms stop the index so later source cannot borrow a
  # brace through syntax this validator does not understand.
  private class EmptyTypedHashSourceIndex
    @open_braces : Set(Int64)
    @cursor : Int64
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @open_braces = Set(Int64).new
      @cursor = 0_i64
      @stopped = !@revision.valid_utf8?
    end

    def authored_open_brace?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @open_braces.includes?(offset)
    end

    private def index_through(offset : Int64) : Nil
      while !@stopped && @cursor <= offset && @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        case byte
        when 0x23_u8
          if location_directive_at?(@cursor)
            @stopped = true
          else
            skip_comment
          end
        when 0x22_u8
          skip_plain_string
        when 0x27_u8, 0x25_u8, 0x2f_u8, 0x5c_u8, 0x60_u8
          # Character, percent, regex, escaped, and command literals are not
          # part of this captured parser slice; fail closed past their start.
          @stopped = true
        when 0x3c_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x3c_u8
            # Heredoc bodies can contain arbitrary brace bytes.
            @stopped = true
          else
            @cursor += 1
          end
        when 0x7b_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x7b_u8
            # Crystal macro expressions use `{{ ... }}` and may contain bytes
            # that look like ordinary source tokens. This slice does not
            # classify macro bodies, so do not authenticate braces after one.
            @stopped = true
          else
            @open_braces << @cursor
            @cursor += 1
          end
        when 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @cursor += 2
          else
            @stopped = true
          end
        when 0x00_u8
          @stopped = true
        else
          @cursor += codepoint_width_at(@cursor)
        end
      end
    end

    private def skip_comment : Nil
      while @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        if byte == 0x0a_u8
          @cursor += 1
          return
        elsif byte == 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @cursor += 2
            return
          end
          @stopped = true
          return
        elsif byte == 0x00_u8
          @stopped = true
          return
        else
          @cursor += codepoint_width_at(@cursor)
        end
      end
    end

    private def skip_plain_string : Nil
      cursor = @cursor + 1
      while cursor < @revision.byte_size
        byte = @revision.byte_at(cursor)
        if byte == 0x22_u8
          @cursor = cursor + 1
          return
        elsif byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x5c_u8)
          @stopped = true
          return
        elsif byte == 0x23_u8 && cursor + 1 < @revision.byte_size &&
              @revision.byte_at(cursor + 1).in?(0x7b_u8, 0x40_u8, 0x24_u8)
          # Interpolated strings contain another language and are outside the
          # parser slice. Do not scan their contents for source-owned braces.
          @stopped = true
          return
        else
          cursor += codepoint_width_at(cursor)
        end
      end
      @stopped = true
    end

    private def location_directive_at?(offset : Int64) : Bool
      return false if offset + 6 > @revision.byte_size
      @revision.byte_at(offset) == 0x23_u8 && @revision.byte_at(offset + 1) == 0x3c_u8 &&
        @revision.byte_at(offset + 2) == 0x6c_u8 && @revision.byte_at(offset + 3) == 0x6f_u8 &&
        @revision.byte_at(offset + 4) == 0x63_u8 && @revision.byte_at(offset + 5) == 0x3a_u8
    end

    private def codepoint_width_at(offset : Int64) : Int64
      first = @revision.byte_at(offset)
      if first < 0x80_u8
        1_i64
      elsif first < 0xe0_u8
        2_i64
      elsif first < 0xf0_u8
        3_i64
      else
        4_i64
      end
    end
  end
end
