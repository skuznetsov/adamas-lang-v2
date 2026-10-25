require "set"

module AdamasV2
  # Source-authenticated geometry for one parenthesized method call. Calls are
  # discovered from source delimiters and local spelling, independently of
  # their enclosing tree owner. Tree validators authenticate the resulting
  # source facts against each immutable edge.
  private struct NamedCallArgumentsCallFact
    getter call_span : SourceSpan
    getter call_form : CallForm
    getter receiver_span : SourceSpan?
    getter name_span : SourceSpan
    getter opening_paren_span : SourceSpan
    getter closing_paren_span : SourceSpan
    getter parentheses_span : SourceSpan
    getter trailing_comma : Bool
    getter argument_count : Int32
    getter final_shorthand_marker_span : SourceSpan?

    def initialize(
      @call_span : SourceSpan,
      @call_form : CallForm,
      @receiver_span : SourceSpan?,
      @name_span : SourceSpan,
      @opening_paren_span : SourceSpan,
      @closing_paren_span : SourceSpan,
      @parentheses_span : SourceSpan,
      @trailing_comma : Bool,
      @argument_count : Int32,
      @final_shorthand_marker_span : SourceSpan?,
    )
    end
  end

  # One identifier-key entry in a parenthesized call. argument_index counts
  # positional and named entries; call_child_index additionally accounts for
  # a receiver child; order_index counts named entries in this call.
  private struct NamedCallArgumentsOccurrenceFact
    getter name : String
    getter call_span : SourceSpan
    getter call_form : CallForm
    getter name_span : SourceSpan
    getter colon_span : SourceSpan
    getter argument_span : SourceSpan
    getter value_span : SourceSpan
    getter argument_index : Int32
    getter call_child_index : Int32
    getter order_index : Int32
    getter trailing_comma_after : Bool

    def initialize(
      @name : String,
      @call_span : SourceSpan,
      @call_form : CallForm,
      @name_span : SourceSpan,
      @colon_span : SourceSpan,
      @argument_span : SourceSpan,
      @value_span : SourceSpan,
      @argument_index : Int32,
      @call_child_index : Int32,
      @order_index : Int32,
      @trailing_comma_after : Bool,
    )
    end
  end

  private struct NamedCallArgumentsToken
    getter text : String
    getter start_byte : Int64
    getter end_byte : Int64
    getter identifier : Bool
    getter line_before : Bool

    def initialize(@text : String, @start_byte : Int64, @end_byte : Int64, @identifier : Bool, @line_before : Bool)
    end
  end

  # One keyword token tied to the code scope that authenticated it. The bounds
  # form an opaque identity within a single source-index instance; callers must
  # compare this identity instead of treating the flattened byte inventory as
  # one shared lexical stack.
  private struct NamedCallArgumentsScopedKeywordFact
    getter text : String
    getter span : SourceSpan
    getter code_scope_id : Tuple(Int64, Int64)
    getter scope_start_byte : Int64
    getter scope_end_byte : Int64

    def initialize(
      @text : String,
      @span : SourceSpan,
      @scope_start_byte : Int64,
      @scope_end_byte : Int64,
    )
      @code_scope_id = {@scope_start_byte, @scope_end_byte}
    end
  end

  private struct NamedCallArgumentsDoBodyRange
    getter block_start_byte : Int64
    getter body_start_byte : Int64
    getter body_end_byte : Int64
    getter block_end_byte : Int64

    def initialize(
      @block_start_byte : Int64,
      @body_start_byte : Int64,
      @body_end_byte : Int64,
      @block_end_byte : Int64,
    )
    end

    def contains_body_span?(span : SourceSpan) : Bool
      @body_start_byte <= span.start_byte && span.end_byte <= @body_end_byte
    end

    def owns_block_and_body?(block_span : SourceSpan, body_span : SourceSpan) : Bool
      @block_start_byte == block_span.start_byte && @block_end_byte == block_span.end_byte &&
        contains_body_span?(body_span)
    end
  end

  # Shared source roles for contextual keyword spellings used as method
  # parameter names. Both call-block discovery and control-word ownership use
  # these exact spans, so a formal named `do` or `elsif` cannot become a
  # structural token while nested expressions in its default remain visible.
  private class ContextualDeclarationParameterNameSourceIndex
    CLOSING = {")" => "(", "]" => "[", "}" => "{",
    }

    @spans : Set(Tuple(Int64, Int64))
    @complete : Bool

    def initialize(revision : SourceRevision, macro_nodes : Array(SyntaxNode)? = nil)
      @spans = Set(Tuple(Int64, Int64)).new
      @complete = revision.valid_utf8?
      return unless @complete

      facts = RevisionLexicalFacts.new(revision, include_code_tokens: true, macro_nodes: macro_nodes)
      unless facts.complete
        @complete = false
        return
      end

      facts.scopes.each do |scope|
        unless index_scope(scope.tokens, revision)
          @spans.clear
          @complete = false
          return
        end
      end
    end

    def complete? : Bool
      @complete
    end

    def includes?(start_byte : Int64, end_byte : Int64) : Bool
      @complete && @spans.includes?({start_byte, end_byte})
    end

    private def index_scope(tokens : Array(NamedCallArgumentsInterpolationToken), revision : SourceRevision) : Bool
      matching = {} of Int32 => Int32
      stack = [] of Tuple(String, Int32)
      tokens.each_with_index do |token, index|
        if token.text.in?("(", "[", "{")
          stack << {token.text, index.to_i32}
        elsif expected_open = CLOSING[token.text]?
          opening = stack.pop?
          return false unless opening && opening[0] == expected_open
          matching[opening[1]] = index.to_i32
          matching[index.to_i32] = opening[1]
        end
      end
      return false unless stack.empty?

      tokens.each_with_index do |token, index|
        next unless token.text.in?("def", "fun", "macro")
        next if member_token?(tokens, index.to_i32)

        name_index = index + 1
        if tokens[name_index]?.try(&.text) == "self" && tokens[name_index + 1]?.try(&.text) == "." &&
           declaration_method_name?(tokens, name_index + 2)
          name_index += 2
        end
        name = tokens[name_index]?
        next unless name && declaration_method_name?(tokens, name_index)
        opening_index = name_index + 1
        opening = tokens[opening_index]?
        next unless opening && opening.text == "(" && horizontal_source_gap?(revision, name.end_byte, opening.start_byte)

        closing = matching[opening_index.to_i32]?
        return false unless closing
        index_parameter_names(tokens, opening_index.to_i32, closing, matching)
      end
      true
    end

    private def declaration_method_name?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      index : Int32,
    ) : Bool
      token = tokens[index]?
      return false unless token
      return true if token.identifier
      return false unless ContextualNameGrammar.method_operator_name?(token.text)

      index > 0 && tokens[index - 1].text == "def" ||
        index >= 3 && tokens[index - 1].text == "." && tokens[index - 2].text == "self" &&
          tokens[index - 3].text == "def"
    end

    private def index_parameter_names(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      opening : Int32,
      closing : Int32,
      matching : Hash(Int32, Int32),
    ) : Nil
      cursor = opening + 1
      while cursor < closing
        while cursor < closing && tokens[cursor].text.in?("*", "**", "&")
          cursor += 1
        end
        token = tokens[cursor]?
        if token && token.identifier && ContextualNameGrammar.internal_parameter_spelling?(token.text)
          @spans << {token.start_byte, token.end_byte}
        end

        while cursor < closing
          current = tokens[cursor]
          if current.text.in?("(", "[", "{")
            nested_close = matching[cursor]?
            return unless nested_close
            cursor = nested_close + 1
          elsif current.text == ","
            cursor += 1
            break
          else
            cursor += 1
          end
        end
      end
    end

    private def member_token?(tokens : Array(NamedCallArgumentsInterpolationToken), index : Int32) : Bool
      index > 0 && tokens[index - 1].text.in?(".", "&.", "::")
    end

    private def horizontal_source_gap?(revision : SourceRevision, start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end
  end

  # This source scanner indexes NamedArgument occurrences from bytes and tokens
  # throughout the source. Declaration parameter-list delimiters are classified
  # by their local `def`/`fun`/`macro` spelling; expression calls are not gated
  # by an enclosing owner kind. Exact call geometry and downstream shape and
  # binding validators remain authoritative. Delimiter and literal nesting use
  # explicit arrays rather than a fixed nesting cutoff.
  private class NamedCallArgumentsSourceIndex
    KEYWORDS = {
      "abstract", "alias", "as", "asm", "begin", "break", "case", "class",
      "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "then", "true", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    OPENERS        = {"begin", "case", "class", "def", "enum", "if", "lib", "macro", "module", "select", "struct", "unless", "until", "while"}
    ALWAYS_OPENERS = {"begin", "case", "class", "def", "enum", "lib", "macro", "module", "select", "struct"}
    CLOSING        = {")" => "(", "]" => "[", "}" => "{",
    }
    PAIRS         = {"&&=", "||=", "//=", "<<=", ">>=", "...", "::", "&.", "=>", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."}
    CONTROL_WORDS = {"begin", "break", "case", "def", "do", "else", "elsif", "end", "ensure", "for", "if", "macro", "next", "rescue", "return", "select", "then", "unless", "until", "when", "while", "yield"}
    @revision : SourceRevision
    @tokens : Array(NamedCallArgumentsToken)
    @matching_delimiter : Hash(Int32, Int32)
    @declaration_parameter_openings : Set(Int32)
    @calls : Array(NamedCallArgumentsCallFact)
    @occurrences : Array(NamedCallArgumentsOccurrenceFact)
    @calls_by_span : Hash(Tuple(Int64, Int64), NamedCallArgumentsCallFact)
    @occurrences_by_key : Hash(Int64, NamedCallArgumentsOccurrenceFact)
    @do_body_ranges : Array(NamedCallArgumentsDoBodyRange)
    @expression_start_cache : Hash(Int32, Int32?)
    @root_tokens : Array(NamedCallArgumentsToken)
    @keyword_spans_by_spelling : Hash(String, Array(SourceSpan))
    @keyword_facts_by_spelling : Hash(String, Array(NamedCallArgumentsScopedKeywordFact))
    @declaration_parameter_names : ContextualDeclarationParameterNameSourceIndex
    @macro_marker_source_index : MacroMarkerSourceIndex?
    @keyword_inventory_complete : Bool
    @complete : Bool

    def initialize(@revision : SourceRevision, candidate_nodes : Array(SyntaxNode)? = nil)
      @tokens = [] of NamedCallArgumentsToken
      @matching_delimiter = {} of Int32 => Int32
      @declaration_parameter_openings = Set(Int32).new
      @calls = [] of NamedCallArgumentsCallFact
      @occurrences = [] of NamedCallArgumentsOccurrenceFact
      @calls_by_span = {} of Tuple(Int64, Int64) => NamedCallArgumentsCallFact
      @occurrences_by_key = {} of Int64 => NamedCallArgumentsOccurrenceFact
      @do_body_ranges = [] of NamedCallArgumentsDoBodyRange
      @expression_start_cache = {} of Int32 => Int32?
      @root_tokens = [] of NamedCallArgumentsToken
      @keyword_spans_by_spelling = {} of String => Array(SourceSpan)
      @keyword_facts_by_spelling = {} of String => Array(NamedCallArgumentsScopedKeywordFact)
      @declaration_parameter_names = ContextualDeclarationParameterNameSourceIndex.new(@revision, candidate_nodes)
      @macro_marker_source_index = nil
      @keyword_inventory_complete = @revision.valid_utf8?
      @complete = @revision.valid_utf8?
      return unless @complete
      unless @declaration_parameter_names.complete?
        @complete = false
      end

      # Formal-name role discovery may be incomplete when a declaration or
      # call delimiter is left open. Keep the overall source index fail-closed,
      # but continue building the separately framed keyword inventory so
      # consumers can still use complete lexical facts such as an earlier
      # `begin` token while call/ownership indexing reports incompleteness.
      facts = RevisionLexicalFacts.new(@revision, macro_nodes: candidate_nodes)
      unless facts.complete
        @complete = false
        @keyword_inventory_complete = false
        return
      end

      tokens_by_scope = [] of Array(NamedCallArgumentsToken)
      facts.scopes.each do |scope|
        unless lex_scope(scope)
          @complete = false
          @keyword_inventory_complete = false
          return
        end

        tokens = @tokens.dup
        @root_tokens = tokens.dup if scope.root
        tokens.each_with_index do |token, index|
          next unless token.identifier && KEYWORDS.includes?(token.text)
          next unless keyword_token?(tokens, index.to_i32, token.text)
          next if @declaration_parameter_names.includes?(token.start_byte, token.end_byte)
          span = SourceSpan.new(@revision, token.start_byte, token.end_byte)
          @keyword_spans_by_spelling[token.text] ||= [] of SourceSpan
          @keyword_spans_by_spelling[token.text] << span
          @keyword_facts_by_spelling[token.text] ||= [] of NamedCallArgumentsScopedKeywordFact
          @keyword_facts_by_spelling[token.text] << NamedCallArgumentsScopedKeywordFact.new(
            token.text,
            span,
            scope.start_byte,
            scope.end_byte,
          )
        end
        tokens_by_scope << tokens
      end
      @keyword_spans_by_spelling.each_value { |spans| spans.sort_by!(&.start_byte) }
      @keyword_facts_by_spelling.each_value { |facts| facts.sort_by!(&.span.start_byte) }
      @keyword_inventory_complete = true

      tokens_by_scope.each do |tokens|
        @tokens = tokens
        reset_scope_indexes
        pair_delimiters
        break unless @complete
        discover_declaration_parameter_openings
        discover_do_body_ranges
        break unless @complete
        discover_calls
        break unless @complete
      end

      unless @complete
        @calls.clear
        @occurrences.clear
        @calls_by_span.clear
        @occurrences_by_key.clear
        @do_body_ranges.clear
      end
      @tokens = @root_tokens.dup
      @calls.sort_by!(&.call_span.start_byte)
      @occurrences.sort_by!(&.name_span.start_byte)
    end

    def complete? : Bool
      @complete
    end

    # Returns source spans for the requested context keyword from independently
    # authenticated code scopes. An incomplete lexical inventory is represented
    # by nil so callers cannot confuse unfinished coverage with an empty set.
    # Completeness covers lexical framing only; later delimiter/call discovery
    # may remain incomplete without invalidating these source facts.
    def keyword_spans(spelling : String) : Array(SourceSpan)?
      return nil unless @keyword_inventory_complete && KEYWORDS.includes?(spelling)
      (@keyword_spans_by_spelling[spelling]? || [] of SourceSpan).dup
    end

    # Returns complete scope-preserving keyword facts for one spelling. Unlike
    # keyword_spans, these facts retain the independently framed code-scope
    # identity needed when several interpolation bodies occur in one source.
    def keyword_facts(spelling : String) : Array(NamedCallArgumentsScopedKeywordFact)?
      return nil unless @keyword_inventory_complete && KEYWORDS.includes?(spelling)
      (@keyword_facts_by_spelling[spelling]? || [] of NamedCallArgumentsScopedKeywordFact).dup
    end

    def keyword_fact_at?(span : SourceSpan, spelling : String) : NamedCallArgumentsScopedKeywordFact?
      span.validate_for!(@revision)
      return nil unless @keyword_inventory_complete && KEYWORDS.includes?(spelling)
      facts = @keyword_facts_by_spelling[spelling]?
      return nil unless facts
      facts.find do |fact|
        fact.span.start_byte == span.start_byte && fact.span.end_byte == span.end_byte
      end
    rescue ArgumentError
      nil
    end

    def calls : Array(NamedCallArgumentsCallFact)
      @calls.dup
    end

    def occurrences : Array(NamedCallArgumentsOccurrenceFact)
      @occurrences.dup
    end

    def call_at(call_start_byte : Int64, call_end_byte : Int64) : NamedCallArgumentsCallFact?
      @calls_by_span[{call_start_byte, call_end_byte}]?
    end

    def occurrence_at(name_start_byte : Int64) : NamedCallArgumentsOccurrenceFact?
      @occurrences_by_key[name_start_byte]?
    end

    def do_block_owns_body_span?(block_span : SourceSpan, body_span : SourceSpan) : Bool
      @do_body_ranges.any? { |range| range.owns_block_and_body?(block_span, body_span) }
    end

    # This extent check prevents a source-authentic call subtree from being
    # rerooted while significant source remains outside it. It is deliberately
    # not a completeness proof or a grammar/owner admission rule; individual
    # validators continue to authenticate represented nodes and edges.
    def covers_significant_source_extent?(span : SourceSpan) : Bool
      span.validate_for!(@revision)
      first = @root_tokens.find { |token| token.text != ";" }
      last = @root_tokens.reverse_each.find { |token| token.text != ";" }
      return true unless first && last

      first.start_byte >= span.start_byte && last.end_byte <= span.end_byte
    end

    private def reset_scope_indexes : Nil
      @matching_delimiter.clear
      @declaration_parameter_openings.clear
      @expression_start_cache.clear
    end

    private def lex_scope(scope : RevisionLexicalScope) : Bool
      bytes = @revision.bytes
      cursor = scope.start_byte
      line_before = scope.root
      atoms_by_start = {} of Int64 => NamedCallArgumentsLexicalAtomFact
      scope.atoms.each { |atom| atoms_by_start[atom.start_byte] = atom }
      @tokens = [] of NamedCallArgumentsToken

      while cursor < scope.end_byte
        if atom = atoms_by_start[cursor]?
          return false unless atom.finish_byte > cursor && atom.finish_byte <= scope.end_byte
          @tokens << NamedCallArgumentsToken.new("<literal>", cursor, atom.finish_byte, false, line_before)
          cursor = atom.finish_byte
          line_before = false
          next
        end

        if macro_control_marker_kind_at(cursor, scope.end_byte)
          marker_end = cursor + 2
          marker_text = String.new(bytes[cursor.to_i32...marker_end.to_i32])
          @tokens << NamedCallArgumentsToken.new(marker_text, cursor, marker_end, false, line_before)
          cursor = marker_end
          line_before = false
          next
        end

        byte = bytes[cursor.to_i32]
        if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8)
          cursor += 1
          next
        elsif byte.in?(0x0a_u8, 0x0d_u8)
          cursor = consume_newline(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          line_before = true
          next
        elsif byte == 0x23_u8
          cursor = skip_comment(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          next
        end

        start = cursor
        text = ""
        identifier = false
        if byte == 0x22_u8 || byte == 0x27_u8
          # Every source-authenticated literal is represented by an atom.
          # An unindexed delimiter makes the bounded lexical scan incomplete.
          return false
        elsif byte == 0x25_u8 || byte == 0x2f_u8
          if pair = pair_token(bytes, cursor, scope.end_byte)
            text = pair
            cursor += pair.bytesize
          elsif can_end_expression?(@tokens.last?)
            # The shared inventory already consumed a percent/regex literal
            # as one opaque atom. An unpaired operator here is modulo or
            # division after an expression-ending token.
            text = byte == 0x25_u8 ? "%" : "/"
            cursor += 1
          else
            return false
          end
        elsif byte == 0x40_u8 || byte == 0x24_u8
          cursor = skip_variable(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          text = "<literal>"
        elsif identifier_start_byte?(byte)
          cursor = skip_identifier(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          text = String.new(bytes[start.to_i32...cursor.to_i32])
          identifier = true
        elsif byte.in?(0x30_u8..0x39_u8)
          cursor = skip_number(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          text = "<literal>"
        else
          if pair = pair_token(bytes, cursor, scope.end_byte)
            return false if cursor + pair.bytesize > scope.end_byte
            text = pair
            cursor += pair.bytesize
          else
            width = codepoint_width(bytes, cursor.to_i32)
            return false if cursor + width > scope.end_byte
            text = String.new(bytes[cursor.to_i32...(cursor + width).to_i32])
            cursor += width
          end
        end

        @tokens << NamedCallArgumentsToken.new(text, start, cursor, identifier, line_before)
        # A valid UTF-8 source has at least one byte per emitted token.
        return false if cursor <= start || @tokens.size.to_i64 > scope.end_byte - scope.start_byte
        line_before = false
      end
      cursor == scope.end_byte
    end

    private def macro_control_marker_kind_at(start_byte : Int64, scope_end_byte : Int64) : LexTokenKind?
      end_byte = start_byte + 2
      return nil if end_byte > scope_end_byte || end_byte > @revision.byte_size
      first = @revision.byte_at(start_byte)
      second = @revision.byte_at(start_byte + 1)
      return nil unless (first == 0x7b_u8 && second == 0x25_u8) ||
                        (first == 0x25_u8 && second == 0x7d_u8)

      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision)
      kind = index.token_at(start_byte, end_byte)
      kind if kind.try(&.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose))
    end

    private def pair_delimiters : Nil
      stack = [] of Tuple(String, Int32)
      @tokens.each_with_index do |token, index|
        if token.text.in?("(", "[", "{")
          stack << {token.text, index.to_i32}
        elsif expected_open = CLOSING[token.text]?
          opening = stack.pop?
          unless opening && opening[0] == expected_open
            @complete = false
            return
          end
          @matching_delimiter[opening[1]] = index.to_i32
          @matching_delimiter[index.to_i32] = opening[1]
        end
      end
      @complete = false unless stack.empty?
    end

    private def discover_do_body_ranges : Nil
      scopes = [] of Tuple(String, Int32)
      @tokens.each_with_index do |token, index|
        token_index = index.to_i32
        next unless scope_keyword_at?(token_index)

        if token.text == "end"
          scope = scopes.pop?
          unless scope
            @complete = false
            return
          end
          next unless scope[0] == "do"

          opening = @tokens[scope[1]]
          @do_body_ranges << NamedCallArgumentsDoBodyRange.new(
            opening.start_byte,
            opening.end_byte,
            token.start_byte,
            token.end_byte
          )
        elsif token.text == "do"
          scopes << {token.text, token_index}
        elsif token.text == "fun"
          # A top-level `fun` has a body closed by `end`. A `fun` nested in a
          # `lib` is only a declaration and does not add another block scope.
          scopes << {token.text, token_index} unless scopes.any? { |scope| scope[0] == "lib" }
        elsif token.text.in?(OPENERS) && !abstract_method_declaration?(token_index) &&
              (ALWAYS_OPENERS.includes?(token.text) || control_opener?(token_index))
          scopes << {token.text, token_index}
        end
      end
      @complete = false unless scopes.empty?
    end

    private def scope_keyword_at?(index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && token.identifier && KEYWORDS.includes?(token.text)
      return false unless keyword_token?(@tokens, index, token.text)
      return false if @declaration_parameter_names.includes?(token.start_byte, token.end_byte)
      following = @tokens[index + 1]?
      !(following && following.text == ":" && token.end_byte == following.start_byte)
    end

    private def abstract_method_declaration?(index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && token.text == "def"
      return false if index == 0

      previous = @tokens[index - 1]?
      return false unless previous

      previous.text == "abstract"
    end

    private def control_opener?(index : Int32) : Bool
      return true if index == 0

      previous = @tokens[index - 1]?.try(&.text)
      return true unless previous
      return true if @tokens[index].line_before || previous.in?(";", "then", "else", "elsif", "begin", "do", "(", "[", "{", ",", "=", "=>", "&&", "||", "?")
      # A same-line value-less return before `if` or `unless` is a postfix
      # modifier, not a new block opener. A line break or explicit separator
      # still takes the opener path above.
      return false if @tokens[index].text.in?("if", "unless") && previous.in?("break", "next", "true", "false", "nil", "self", "return", "yield")
      !token_can_end_expression?(@tokens[index - 1])
    end

    private def discover_declaration_parameter_openings : Nil
      @tokens.each_with_index do |token, index|
        next unless token.text.in?("def", "fun", "macro")
        next if member_token?(index.to_i32)

        name_index = index + 1
        if @tokens[name_index]?.try(&.identifier) && @tokens[name_index + 1]?.try(&.text) == "." &&
           @tokens[name_index + 2]?.try(&.identifier)
          name_index += 2
        end
        name = @tokens[name_index]?
        next unless name && name.identifier
        opening_index = name_index + 1
        opening = @tokens[opening_index]?
        next unless opening && opening.text == "(" &&
                    horizontal_source_gap?(name.end_byte, opening.start_byte)

        @declaration_parameter_openings << opening_index.to_i32
      end
    end

    private def horizontal_source_gap?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def discover_calls : Nil
      @tokens.each_with_index do |token, index|
        next unless token.text == "("
        next if @declaration_parameter_openings.includes?(index.to_i32)
        close_index = @matching_delimiter[index.to_i32]?
        next unless close_index
        name_index = index - 1
        next unless name_index >= 0 && call_name_token?(name_index.to_i32)

        receiver_dot_index = name_index - 1
        receiver = nil.as(SourceSpan?)
        call_form = CallForm::ParenthesizedDirect
        call_start = @tokens[name_index].start_byte
        if receiver_dot_index >= 0 && @tokens[receiver_dot_index].text.in?(".", "&.")
          if @tokens[receiver_dot_index].text == "&." && !can_be_receiver_expression_end?(@tokens[receiver_dot_index - 1]?)
            dot_start = @tokens[receiver_dot_index].start_byte + 1
            receiver = SourceSpan.new(@revision, dot_start, dot_start)
            call_start = dot_start
          else
            receiver_start_index = expression_start_at(receiver_dot_index - 1)
            next unless receiver_start_index
            receiver_start_token = @tokens[receiver_start_index.not_nil!]
            receiver_start = receiver_start_token.start_byte
            receiver_start += 1 if receiver_start_token.text == "&."
            receiver_end = @tokens[receiver_dot_index - 1].end_byte
            next unless receiver_start <= receiver_end
            receiver = SourceSpan.new(@revision, receiver_start, receiver_end)
            call_start = receiver_start
          end
          call_form = CallForm::ReceiverParenthesized
        end

        opening_span = token_span(index.to_i32)
        closing_span = token_span(close_index.not_nil!)
        call_end = closing_span.end_byte
        call_span = SourceSpan.new(@revision, call_start, call_end)
        name_span = token_span(name_index.to_i32)
        trailing_comma = trailing_comma_before?(close_index.not_nil!, index.to_i32)
        argument_count = count_call_arguments(index.to_i32, close_index.not_nil!)
        next unless @complete
        call_fact = NamedCallArgumentsCallFact.new(
          call_span,
          call_form,
          receiver,
          name_span,
          opening_span,
          closing_span,
          SourceSpan.new(@revision, opening_span.start_byte, closing_span.end_byte),
          trailing_comma,
          argument_count,
          final_shorthand_marker_span(index.to_i32, close_index.not_nil!)
        )
        argument_facts = scan_call_arguments(index.to_i32, close_index.not_nil!, call_span, call_form, receiver.nil? ? 0 : 1)
        @calls << call_fact
        @calls_by_span[{call_start, call_end}] = call_fact
        argument_facts.each { |fact| add_occurrence(fact) }
      end
    end

    private def scan_call_arguments(
      opening_index : Int32,
      closing_index : Int32,
      call_span : SourceSpan,
      call_form : CallForm,
      receiver_child_offset : Int32,
    ) : Array(NamedCallArgumentsOccurrenceFact)
      result = [] of NamedCallArgumentsOccurrenceFact
      return result if opening_index + 1 >= closing_index

      segment_start = opening_index + 1
      argument_index = 0_i32
      named_order = 0_i32
      cursor = segment_start
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return result
          end
          cursor = nested_close.not_nil! + 1
          next
        end
        if token.text == ","
          append_named_segment(
            result,
            segment_start,
            cursor.to_i32,
            argument_index,
            named_order,
            call_span,
            call_form,
            receiver_child_offset,
            cursor + 1 == closing_index
          )
          if result.size > named_order
            named_order += 1
          end
          argument_index += 1
          segment_start = cursor + 1
        end
        cursor += 1
      end

      if segment_start < closing_index
        append_named_segment(result, segment_start, closing_index, argument_index, named_order, call_span, call_form, receiver_child_offset, false)
      end
      result
    end

    private def count_call_arguments(opening_index : Int32, closing_index : Int32) : Int32
      return 0 if opening_index + 1 >= closing_index

      count = 0_i32
      segment_start = opening_index + 1
      cursor = segment_start
      last_was_comma = false
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return count
          end
          cursor = nested_close.not_nil! + 1
          next
        end
        if token.text == ","
          if segment_start == cursor
            @complete = false
            return count
          end
          count += 1
          segment_start = cursor + 1
          last_was_comma = true
        else
          last_was_comma = false
        end
        cursor += 1
      end

      if segment_start < closing_index
        count += 1
      elsif !last_was_comma
        @complete = false
      end
      count
    end

    # A named-argument call may have one final shorthand block after its
    # contiguous named suffix. Record only a top-level final segment whose
    # first token is the lexed adjacent `&.` pair. The ShorthandBlock owner
    # validator independently checks the block body and placeholder edge.
    private def final_shorthand_marker_span(opening_index : Int32, closing_index : Int32) : SourceSpan?
      return nil if opening_index + 1 >= closing_index

      segment_start = opening_index + 1
      cursor = segment_start
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[cursor.to_i32]?
          return nil unless nested_close
          cursor = nested_close.not_nil! + 1
          next
        elsif token.text == ","
          return nil if cursor == segment_start
          segment_start = cursor + 1
        end
        cursor += 1
      end

      while segment_start < closing_index && @tokens[segment_start].text == "<newline>"
        segment_start += 1
      end
      return nil unless segment_start + 1 < closing_index
      marker = @tokens[segment_start]?
      return nil unless marker && marker.text == "&."

      token_span(segment_start.to_i32)
    end

    private def append_named_segment(
      result : Array(NamedCallArgumentsOccurrenceFact),
      segment_start : Int32,
      segment_end : Int32,
      argument_index : Int32,
      named_order : Int32,
      call_span : SourceSpan,
      call_form : CallForm,
      receiver_child_offset : Int32,
      trailing_comma_after : Bool,
    ) : Nil
      return if segment_start >= segment_end
      key = @tokens[segment_start]?
      colon = @tokens[segment_start + 1]?
      # A typed local can put a colon after an identifier inside a call
      # argument (`consume(value : Int32 = 1)`). It is positional syntax, not
      # a named label. Crystal's named-label spelling binds the colon directly
      # to its identifier; keep that source distinction instead of treating
      # every identifier-colon pair as a label.
      return unless key && key.identifier && colon && colon.text == ":" && key.end_byte == colon.start_byte

      value_start_index = segment_start + 2
      value_start = value_start_index < segment_end ? @tokens[value_start_index].start_byte : colon.end_byte
      value_end = segment_end > value_start_index ? @tokens[segment_end - 1].end_byte : value_start
      argument_end = segment_end > value_start_index ? value_end : colon.end_byte
      argument_span = SourceSpan.new(@revision, key.start_byte, argument_end)
      result << NamedCallArgumentsOccurrenceFact.new(
        key.text,
        call_span,
        call_form,
        token_span(segment_start),
        token_span(segment_start + 1),
        argument_span,
        SourceSpan.new(@revision, value_start, value_end),
        argument_index,
        argument_index + receiver_child_offset,
        named_order,
        trailing_comma_after
      )
    end

    private def add_occurrence(fact : NamedCallArgumentsOccurrenceFact) : Nil
      @occurrences << fact
      @occurrences_by_key[fact.name_span.start_byte] = fact
    end

    private def trailing_comma_before?(closing_index : Int32, opening_index : Int32) : Bool
      previous = closing_index - 1
      while previous > opening_index && @tokens[previous].text.in?("<newline>")
        previous -= 1
      end
      previous > opening_index && @tokens[previous].text == ","
    end

    private def call_name_token?(index : Int32) : Bool
      token = @tokens[index]
      return false unless token.identifier || token.text == "~"
      # `::` is a constant/path separator, not an implicit-call boundary.
      # In particular, do not manufacture a direct `run(...)` call from the
      # suffix of `receiver::run(...)` in this source-only index.
      return false if index > 0 && @tokens[index - 1].text == "::"
      # Tilde is a receiver method spelling as well as a prefix operator.
      # Its source-index exception is receiver-only; other operator tokens
      # remain outside named-call ownership.
      return true if index > 0 && @tokens[index - 1].text.in?(".", "&.")
      return false unless token.identifier
      return true if ContextualNameGrammar.ordinary_local_keyword?(LexTokenKind::Keyword, token.text)
      !CONTROL_WORDS.includes?(token.text)
    end

    private def member_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text.in?(".", "&.", "::")
    end

    private def definition_name_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text == "def"
    end

    private def expression_start_at(index : Int32) : Int32?
      return nil if index < 0 || index >= @tokens.size
      cursor = index
      path = [] of Int32
      loop do
        if @expression_start_cache.has_key?(cursor)
          return remember_expression_start(path, @expression_start_cache[cursor])
        end
        path << cursor

        token = @tokens[cursor]
        if token.text.in?(")", "]", "}")
          opening = @matching_delimiter[cursor]?
          return remember_expression_start(path, nil) unless opening
          opening_index = opening.not_nil!
          if token.text == ")" && opening_index > 0 && @tokens[opening_index - 1].identifier
            cursor = opening_index - 1
            next
          elsif token.text == "]" && opening_index > 0 && expression_atom_or_close?(@tokens[opening_index - 1])
            cursor = opening_index - 1
            next
          end
          return remember_expression_start(path, opening_index)
        end

        return remember_expression_start(path, nil) if token.text.in?(",", ";", "=", "=>", "+", "-", "*", "/", "//", "&&", "||")
        if cursor >= 1 && @tokens[cursor - 1].text == "&." &&
           !can_be_receiver_expression_end?(@tokens[cursor - 2]?)
          return remember_expression_start(path, cursor - 1)
        end
        if cursor >= 2 && @tokens[cursor - 1].text.in?(".", "&.", "::")
          cursor -= 2
          return remember_expression_start(path, nil) if cursor < 0
          next
        end
        return remember_expression_start(path, cursor) if token.identifier || token.text == "<literal>"
        return remember_expression_start(path, cursor) if token.text == "!" || token.text == "?"
        return remember_expression_start(path, nil)
      end
    end

    private def can_be_receiver_expression_end?(token : NamedCallArgumentsToken?) : Bool
      return false unless token
      token.text == "<literal>" || token.text.in?(")", "]", "}", "self", "true", "false", "nil") ||
        (token.identifier && !CONTROL_WORDS.includes?(token.text))
    end

    private def remember_expression_start(path : Array(Int32), result : Int32?) : Int32?
      path.each { |index| @expression_start_cache[index] = result }
      result
    end

    private def expression_atom_or_close?(token : NamedCallArgumentsToken) : Bool
      token.identifier || token.text == "<literal>" || token.text.in?(")", "]", "}")
    end

    private def token_span(index : Int32) : SourceSpan
      token = @tokens[index]
      SourceSpan.new(@revision, token.start_byte, token.end_byte)
    end

    private def token_can_end_expression?(token : NamedCallArgumentsToken) : Bool
      return true if token.text == "<literal>" || token.text.in?(")", "]", "}", "end")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def can_end_expression?(token : NamedCallArgumentsToken?) : Bool
      return false unless token
      token_can_end_expression?(token)
    end

    private def skip_comment(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start
      # Match LexScanEngine: CR is comment content; only LF ends a comment.
      # NUL returns to the token loop so its lexical invalidity is not hidden.
      while cursor < limit && !bytes[cursor.to_i32].in?(0x0a_u8, 0x00_u8)
        cursor += codepoint_width(bytes, cursor.to_i32)
        return limit + 1 if cursor > limit
      end
      cursor
    end

    private def keyword_token?(tokens : Array(NamedCallArgumentsToken), index : Int32, spelling : String) : Bool
      token = tokens[index]?
      return false unless token && token.identifier && token.text == spelling
      following = tokens[index + 1]?
      return false if following && following.text == ":" && token.end_byte == following.start_byte
      return false if index > 0 && tokens[index - 1].text.in?(".", "&.", "::")
      if index > 0 && tokens[index - 1].text == "def"
        def_index = index - 1
        # The spelling `def` can itself be a contextual receiver member or
        # symbol name. Only suppress the following identifier when this token
        # was a declaration keyword, not when it is selected by `receiver.def`
        # or immediately follows a symbol colon as in `:def`.
        declaration_keyword = def_index == 0
        if def_index > 0
          previous = tokens[def_index - 1]
          symbol_name = previous.text == ":" && previous.end_byte == tokens[def_index].start_byte
          declaration_keyword = !previous.text.in?(".", "&.", "::") && !symbol_name
        end
        return false if declaration_keyword
      end
      return false if index > 0 && tokens[index - 1].text == ":" && tokens[index - 1].end_byte == token.start_byte
      true
    end

    private def skip_variable(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start + 1
      cursor += 1 if bytes[start.to_i32] == 0x40_u8 && cursor < limit && bytes[cursor.to_i32] == 0x40_u8
      return cursor unless cursor < limit && identifier_start_byte?(bytes[cursor.to_i32])
      skip_identifier(bytes, cursor, limit)
    end

    private def skip_identifier(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start + codepoint_width(bytes, start.to_i32)
      return limit + 1 if cursor > limit
      while cursor < limit && identifier_part_byte?(bytes[cursor.to_i32])
        cursor += codepoint_width(bytes, cursor.to_i32)
        return limit + 1 if cursor > limit
      end
      if cursor < limit && bytes[cursor.to_i32].in?(0x3f_u8, 0x21_u8) &&
         !(cursor + 1 < limit && bytes[(cursor + 1).to_i32] == 0x3d_u8)
        cursor += 1
      end
      cursor
    end

    private def skip_number(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start
      while cursor < limit
        byte = bytes[cursor.to_i32]
        # Integer suffixes and radix spellings are contiguous identifier-part
        # bytes. A dot starts a member access; consuming it here hides numeric
        # receivers such as `1.configure(key: 1)` from the independent index.
        break unless identifier_part_byte?(byte)
        cursor += byte >= 0x80_u8 ? codepoint_width(bytes, cursor.to_i32) : 1_i64
        return limit + 1 if cursor > limit
      end
      cursor
    end

    private def consume_newline(bytes : Bytes, start : Int64, limit : Int64) : Int64
      bytes[start.to_i32] == 0x0d_u8 && start + 1 < limit && bytes[(start + 1).to_i32] == 0x0a_u8 ? start + 2 : start + 1
    end

    private def pair_token(bytes : Bytes, start : Int64, limit : Int64) : String?
      PAIRS.each do |candidate|
        return candidate if pair_at?(bytes, start, candidate, limit)
      end
      nil
    end

    private def pair_at?(bytes : Bytes, start : Int64, value : String, limit : Int64) : Bool
      return false if start + value.bytesize > limit
      value.bytes.each_with_index.all? { |byte, offset| bytes[(start + offset).to_i32] == byte }
    end

    private def identifier_start_byte?(byte : UInt8) : Bool
      byte == 0x5f_u8 || byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte >= 0x80_u8
    end

    private def identifier_part_byte?(byte : UInt8) : Bool
      identifier_start_byte?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def codepoint_width(bytes : Bytes, offset : Int32) : Int64
      first = bytes[offset]
      first < 0x80_u8 ? 1_i64 : first < 0xe0_u8 ? 2_i64 : first < 0xf0_u8 ? 3_i64 : 4_i64
    end
  end
end
