require "set"

module AdamasV2
  # Rechecks the exact source-backed ArrayLiteral shape at publication. This
  # is intentionally independent of HashLiteral validation and recognizes no
  # other bracket form.
  private class EmptyTypedArrayValidator
    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout)
      @source_index = EmptyTypedArraySourceIndex.new(@revision)
      @source_text = String.new(@revision.bytes)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.array_literal? &&
             valid_metadata_absence?(node) && children.size == 1 && refs.size == 1 &&
             children.first.ref == refs.first && children.first.kind.path?
        raise ArgumentError.new("ArrayLiteral requires exactly one ordered element Path child and no metadata")
      end

      type_path = children.first
      type_path.span.validate_for!(@revision)
      unless valid_relative_path?(type_path) && type_path.span.start_byte >= node.span.start_byte &&
             type_path.span.end_byte == node.span.end_byte && valid_array_source_layout?(node, type_path)
        raise ArgumentError.new("ArrayLiteral requires source-owned adjacent brackets, of, and one relative Path")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def valid_relative_path?(path : SyntaxNode) : Bool
      return false unless path.kind.path? && path.children.size == 1 && !path.path_is_absolute &&
                          valid_metadata_absence?(path)

      spelling = @source_text.byte_slice(path.span.start_byte.to_i, (path.span.end_byte - path.span.start_byte).to_i)
      @layout.keyword_span_matches?(path.span, spelling)
    end

    private def valid_array_source_layout?(node : SyntaxNode, type_path : SyntaxNode) : Bool
      start_byte = node.span.start_byte
      finish_byte = node.span.end_byte
      return false unless start_byte < finish_byte && @layout.span_matches_at?(start_byte, "[]") &&
                          type_path.span.end_byte == finish_byte && @source_index.authored_open_bracket?(start_byte)

      close = start_byte + 1
      of_start = next_horizontal_marker(close + 1, type_path.span.start_byte, "of")
      return false unless of_start
      after_of = of_start + 2

      horizontal_only?(close + 1, of_start) && after_of < type_path.span.start_byte &&
        horizontal_only?(after_of, type_path.span.start_byte)
    end

    private def next_horizontal_marker(start_byte : Int64, finish_byte : Int64, marker : String) : Int64?
      return nil if start_byte > finish_byte
      marker_start = @layout.skip_horizontal_only(start_byte, finish_byte)
      return nil unless marker_start && marker_start + marker.bytesize.to_i64 <= finish_byte &&
                        @layout.span_matches_at?(marker_start, marker)
      marker_start
    end

    private def horizontal_only?(start_byte : Int64, finish_byte : Int64) : Bool
      @layout.skip_horizontal_only(start_byte, finish_byte) == finish_byte
    end
  end

  # This index authenticates opening brackets outside comments and the plain
  # strings already recognized by the scanner. It stops at syntax whose body
  # can contain arbitrary source-like bytes instead of claiming to lex it.
  private class EmptyTypedArraySourceIndex
    @open_brackets : Set(Int64)
    @cursor : Int64
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @open_brackets = Set(Int64).new
      @cursor = 0_i64
      @stopped = !@revision.valid_utf8?
    end

    def authored_open_bracket?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @open_brackets.includes?(offset)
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
          @stopped = true
        when 0x3c_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x3c_u8
            @stopped = true
          else
            @cursor += 1
          end
        when 0x7b_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x7b_u8
            @stopped = true
          else
            @cursor += 1
          end
        when 0x5b_u8
          @open_brackets << @cursor
          @cursor += 1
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
