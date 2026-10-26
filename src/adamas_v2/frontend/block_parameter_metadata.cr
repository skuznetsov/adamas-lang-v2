module AdamasV2
  # Source-owned metadata for a named or discard formal in a do/brace header.
  # Strings are copied on ingress and egress because Crystal String#dup is self.
  class BlockParameterMetadata
    getter name_span : SourceSpan

    @name : String

    def initialize(name : String, @name_span : SourceSpan)
      @name = String.new(name.to_slice)
    end

    def name : String
      String.new(@name.to_slice)
    end

    def discard? : Bool
      @name == "_"
    end
  end

  # Source geometry for the deliberately bounded do/brace-header metadata.
  # Revision ownership is checked by SyntaxTreeValidator before this helper is
  # asked to inspect source bytes.
  private class BlockParameterMetadataValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout
    @lexical_facts : RevisionLexicalFacts

    def initialize(
      @revision : SourceRevision,
      layout : SyntaxSourceLayout? = nil,
      lexical_facts : RevisionLexicalFacts? = nil,
    )
      @layout = layout || SyntaxSourceLayout.new(@revision)
      @lexical_facts = lexical_facts || RevisionLexicalFacts.new(@revision, include_code_tokens: true)
    end

    def valid_for?(block_span : SourceSpan, parameters : Array(BlockParameterMetadata), header : SourceSpan?) : Bool
      return header.nil? if parameters.empty?
      opening_end = if @layout.keyword_matches_at?(block_span.start_byte, "do")
                      block_span.start_byte + 2
                    elsif block_span.start_byte < @revision.byte_size && @revision.byte_at(block_span.start_byte) == '{'.ord.to_u8
                      block_span.start_byte + 1
                    else
                      return false
                    end
      return false unless header && header.start_byte >= opening_end &&
                          header.end_byte > header.start_byte + 1 &&
                          @layout.skip_horizontal_only(opening_end, header.start_byte) == header.start_byte &&
                          code_token_matches?(header.start_byte, header.start_byte + 1, "|") &&
                          code_token_matches?(header.end_byte - 1, header.end_byte, "|")

      names = Set(String).new
      cursor = header.start_byte + 1
      parameters.each_with_index do |parameter, index|
        name = parameter.name
        name_span = parameter.name_span
        return false unless block_parameter_name_valid?(parameter) &&
                            (parameter.discard? || !names.includes?(name)) &&
                            name_span.start_byte >= cursor && name_span.end_byte > name_span.start_byte &&
                            name_span.end_byte <= header.end_byte - 1 &&
                            (index == 0 ? skip_header_whitespace(cursor, name_span.start_byte) : skip_header_gap_after_comma(cursor, name_span.start_byte)) == name_span.start_byte &&
                            code_token_matches?(name_span.start_byte, name_span.end_byte, name) &&
                            @lexical_facts.code_token_at(name_span.start_byte, name_span.end_byte).try(&.identifier) == true &&
                            @layout.span_matches?(name_span, name)
        names << name unless parameter.discard?
        cursor = name_span.end_byte

        comma = skip_header_whitespace(cursor, header.end_byte - 1)
        next_parameter = index < parameters.size - 1
        trailing_comma = comma && comma < header.end_byte - 1 && code_token_matches?(comma, comma + 1, ",")
        if next_parameter
          return false unless trailing_comma
          cursor = comma.not_nil! + 1
        elsif trailing_comma
          cursor = comma.not_nil! + 1
          return false unless skip_header_gap_after_comma(cursor, header.end_byte - 1) == header.end_byte - 1
        else
          return false unless comma == header.end_byte - 1
        end
      end
      true
    end

    private def code_token_matches?(start_byte : Int64, end_byte : Int64, text : String) : Bool
      return false unless end_byte - start_byte == text.bytesize.to_i64
      @lexical_facts.code_token_at(start_byte, end_byte).try(&.text) == text
    end

    private def skip_header_whitespace(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte > end_byte
      cursor = start_byte
      valid = true
      scanning = true
      while cursor < end_byte && scanning
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8
          cursor += 1
        when 0x0d_u8
          if cursor + 1 < end_byte && @revision.byte_at(cursor + 1) == 0x0a_u8
            cursor += 2
          else
            valid = false
            scanning = false
          end
        else
          scanning = false
        end
      end
      return nil unless valid
      cursor
    end

    # Pin admits repeated comment/newline trivia after a parameter comma.
    # Keep that exception scoped to this delimiter gap so comment text cannot
    # supply a parameter token.
    private def skip_header_gap_after_comma(start_byte : Int64, end_byte : Int64) : Int64?
      cursor = skip_header_whitespace(start_byte, end_byte)
      return nil unless cursor
      valid = true
      finished = false
      while valid && !finished
        if cursor == end_byte || @revision.byte_at(cursor) != '#'.ord.to_u8
          finished = true
        else
          cursor += 1
          while cursor < end_byte && @revision.byte_at(cursor) != 0x0a_u8 && @revision.byte_at(cursor) != 0x0d_u8
            cursor += 1
          end

          if cursor == end_byte
            valid = false
          elsif @revision.byte_at(cursor) == 0x0d_u8
            if cursor + 1 < end_byte && @revision.byte_at(cursor + 1) == 0x0a_u8
              cursor += 2
            else
              valid = false
            end
          else
            cursor += 1
          end

          if valid
            next_cursor = skip_header_whitespace(cursor, end_byte)
            if next_cursor
              cursor = next_cursor
            else
              valid = false
            end
          end
        end
      end
      return nil unless valid
      cursor
    end

    private def block_parameter_name_valid?(parameter : BlockParameterMetadata) : Bool
      name = parameter.name
      (parameter.discard? || ContextualNameGrammar.simple_local_block_parameter_name?(name)) &&
        !name.ends_with?('?') && !name.ends_with?('!') &&
        @layout.valid_identifier_spelling?(name, allow_suffix: false)
    end
  end
end
