module AdamasV2
  # Recursive, source-owned metadata for a do/brace block formal. A named or
  # discard leaf keeps the original flat accessors; tuple groups own only their
  # delimiters and ordered child metadata. Strings are copied on ingress and
  # egress because Crystal String#dup is self.
  class BlockParameterMetadata
    @name : String?
    @name_span : SourceSpan?
    @source_span : SourceSpan?
    @children : Array(BlockParameterMetadata)

    def initialize(name : String, @name_span : SourceSpan)
      @name = String.new(name.to_slice)
      @source_span = nil
      @children = [] of BlockParameterMetadata
    end

    private def initialize(@source_span : SourceSpan, children : Array(BlockParameterMetadata))
      @name = nil
      @name_span = nil
      @children = children.dup
    end

    def self.tuple(source_span : SourceSpan, children : Array(BlockParameterMetadata)) : BlockParameterMetadata
      new(source_span, children)
    end

    def name : String
      value = @name || raise ArgumentError.new("tuple block parameter has no leaf name")
      String.new(value.to_slice)
    end

    def name_span : SourceSpan
      @name_span || raise ArgumentError.new("tuple block parameter has no leaf name span")
    end

    def tuple? : Bool
      @source_span != nil
    end

    def source_span : SourceSpan
      @source_span || name_span
    end

    def children : Array(BlockParameterMetadata)
      @children.dup
    end

    def discard? : Bool
      !tuple? && @name == "_"
    end

    # A derived traversal keeps recursive metadata as the only binding source.
    # Discards remain leaves but never appear in the returned binding list.
    def named_leaves : Array(BlockParameterMetadata)
      result = [] of BlockParameterMetadata
      pending = [self]
      until pending.empty?
        parameter = pending.pop
        if parameter.tuple?
          children = parameter.children
          index = children.size - 1
          while index >= 0
            pending << children[index]
            index -= 1
          end
        elsif !parameter.discard?
          result << parameter
        end
      end
      result
    end

    def contains_tuple? : Bool
      tuple? || @children.any?(&.contains_tuple?)
    end

    def deep_copy : BlockParameterMetadata
      if tuple?
        BlockParameterMetadata.tuple(source_span, @children)
      else
        BlockParameterMetadata.new(name, name_span)
      end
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
      valid_parameter_list?(parameters, header.start_byte + 1, header.end_byte - 1, names, initial_gap_allows_comments: false)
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

    # Pin admits repeated comment/newline trivia after a block-header comma,
    # and after a tuple opener or comma. Keep it scoped to delimiter gaps so
    # comment text cannot supply a parameter token.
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

    private def valid_parameter_list?(
      parameters : Array(BlockParameterMetadata),
      list_start : Int64,
      list_end : Int64,
      names : Set(String),
      initial_gap_allows_comments : Bool,
    ) : Bool
      return false if parameters.empty?
      cursor = list_start

      parameters.each_with_index do |parameter, index|
        span = parameter.source_span
        gap = if index == 0 && !initial_gap_allows_comments
                skip_header_whitespace(cursor, span.start_byte)
              else
                skip_header_gap_after_comma(cursor, span.start_byte)
              end
        return false unless gap == span.start_byte && span.start_byte >= cursor && span.end_byte > span.start_byte && span.end_byte <= list_end
        return false unless valid_parameter?(parameter, names)
        cursor = span.end_byte

        separator = skip_header_whitespace(cursor, list_end)
        has_more = index < parameters.size - 1
        comma = separator && separator < list_end && code_token_matches?(separator, separator + 1, ",")
        if has_more
          return false unless comma
          cursor = separator.not_nil! + 1
        elsif comma
          cursor = separator.not_nil! + 1
          trailing_gap = skip_header_gap_after_comma(cursor, list_end)
          return false unless trailing_gap == list_end
        else
          return false unless separator == list_end
        end
      end
      true
    end

    private def valid_parameter?(parameter : BlockParameterMetadata, names : Set(String)) : Bool
      if parameter.tuple?
        span = parameter.source_span
        close_start = span.end_byte - 1
        return false unless span.end_byte - span.start_byte >= 2 &&
                            code_token_matches?(span.start_byte, span.start_byte + 1, "(") &&
                            code_token_matches?(close_start, close_start + 1, ")")
        return valid_parameter_list?(parameter.children, span.start_byte + 1, close_start, names, initial_gap_allows_comments: true)
      end

      name = parameter.name
      name_span = parameter.name_span
      return false unless parameter.children.empty? && block_parameter_name_valid?(parameter) &&
                          (parameter.discard? || !names.includes?(name)) &&
                          name_span.end_byte > name_span.start_byte &&
                          code_token_matches?(name_span.start_byte, name_span.end_byte, name) &&
                          @lexical_facts.code_token_at(name_span.start_byte, name_span.end_byte).try(&.identifier) == true &&
                          @layout.span_matches?(name_span, name)
      names << name unless parameter.discard?
      true
    end

    private def block_parameter_name_valid?(parameter : BlockParameterMetadata) : Bool
      name = parameter.name
      (parameter.discard? || ContextualNameGrammar.simple_local_block_parameter_name?(name)) &&
        !name.ends_with?('?') && !name.ends_with?('!') &&
        @layout.valid_identifier_spelling?(name, allow_suffix: false)
    end
  end
end
