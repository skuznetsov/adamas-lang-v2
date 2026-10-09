module AdamasV2
  # Source-owned metadata for one simple name in a call-attached do header.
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
  end

  # Source geometry for the deliberately bounded do/brace-header metadata.
  # Revision ownership is checked by SyntaxTreeValidator before this helper is
  # asked to inspect source bytes.
  private class BlockParameterMetadataValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(@revision)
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
                          @layout.line_terminator_free?(header.start_byte, header.end_byte) &&
                          @revision.byte_at(header.start_byte) == '|'.ord.to_u8 &&
                          @revision.byte_at(header.end_byte - 1) == '|'.ord.to_u8

      names = Set(String).new
      cursor = header.start_byte + 1
      parameters.each_with_index do |parameter, index|
        name = parameter.name
        name_span = parameter.name_span
        return false unless block_parameter_name_valid?(name) && !names.includes?(name) &&
                            name_span.start_byte >= cursor && name_span.end_byte > name_span.start_byte &&
                            name_span.end_byte <= header.end_byte - 1 &&
                            @layout.skip_horizontal_only(cursor, name_span.start_byte) == name_span.start_byte &&
                            @layout.span_matches?(name_span, name)
        names << name
        cursor = name_span.end_byte

        if index < parameters.size - 1
          comma = @layout.skip_horizontal_only(cursor, header.end_byte - 1)
          return false unless comma && comma < header.end_byte - 1 && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        else
          return false unless @layout.skip_horizontal_only(cursor, header.end_byte - 1) == header.end_byte - 1
        end
      end
      true
    end

    private def block_parameter_name_valid?(name : String) : Bool
      name != "_" && !Lexer::KEYWORDS.includes?(name) && !name.ends_with?('?') && !name.ends_with?('!') &&
        @layout.valid_identifier_spelling?(name, allow_suffix: false)
    end
  end
end
