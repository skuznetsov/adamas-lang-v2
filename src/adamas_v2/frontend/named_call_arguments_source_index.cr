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
    getter final_block_argument_marker_span : SourceSpan?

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
      @final_block_argument_marker_span : SourceSpan?,
    )
    end
  end

  # Source geometry for a command-style call that owns one or more named
  # arguments. Parentheses are absent in this form; the call extent and child
  # roles are still checked against source-derived token facts.
  private struct CommandNamedCallFact
    getter call_span : SourceSpan
    getter call_form : CallForm
    getter receiver_span : SourceSpan?
    getter name_span : SourceSpan
    getter trailing_comma : Bool
    getter argument_count : Int32
    getter final_shorthand_marker_span : SourceSpan?
    getter final_block_argument_marker_span : SourceSpan?

    def initialize(
      @call_span : SourceSpan,
      @call_form : CallForm,
      @receiver_span : SourceSpan?,
      @name_span : SourceSpan,
      @trailing_comma : Bool,
      @argument_count : Int32,
      @final_shorthand_marker_span : SourceSpan?,
      @final_block_argument_marker_span : SourceSpan?,
    )
    end
  end

  private struct CommandNamedCallHead
    getter token_index : Int32
    getter argument_start_index : Int32
    getter call_start_byte : Int64
    getter call_form : CallForm
    getter receiver_span : SourceSpan?
    getter name_span : SourceSpan
    getter delimiter_depth : Int32
    getter do_context : Array(Int64)

    def initialize(
      @token_index : Int32,
      @argument_start_index : Int32,
      @call_start_byte : Int64,
      @call_form : CallForm,
      @receiver_span : SourceSpan?,
      @name_span : SourceSpan,
      @delimiter_depth : Int32,
      @do_context : Array(Int64),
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

  private struct NamedCallArgumentsAnnotationFact
    getter span : SourceSpan
    getter path_span : SourceSpan
    getter opening_span : SourceSpan
    getter closing_span : SourceSpan
    getter argument_parens_span : SourceSpan?
    getter argument_opening_span : SourceSpan?
    getter argument_closing_span : SourceSpan?

    def initialize(
      @span : SourceSpan,
      @path_span : SourceSpan,
      @opening_span : SourceSpan,
      @closing_span : SourceSpan,
      @argument_parens_span : SourceSpan?,
      @argument_opening_span : SourceSpan?,
      @argument_closing_span : SourceSpan?,
    )
    end
  end

  private struct NamedCallArgumentsAnnotationNamedArgumentFact
    getter annotation_span : SourceSpan
    getter name : String
    getter name_span : SourceSpan
    getter colon_span : SourceSpan

    def initialize(
      @annotation_span : SourceSpan,
      @name : String,
      @name_span : SourceSpan,
      @colon_span : SourceSpan,
    )
    end
  end

  private struct NamedCallArgumentsToken
    getter text : String
    getter start_byte : Int64
    getter end_byte : Int64
    getter identifier : Bool
    getter line_before : Bool

    def initialize(
      @text : String,
      @start_byte : Int64,
      @end_byte : Int64,
      @identifier : Bool,
      @line_before : Bool,
      @word_operator : Bool = false,
    )
    end

    def logical_operator? : Bool
      @word_operator || @text.in?("&&", "||")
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
        if token.text.in?("(", "[", "{", "@[")
          stack << {token.text == "@[" ? "[" : token.text, index.to_i32}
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
        # `fun name = RealName(...)` keeps its parameters behind the real name.
        name_index += 2 if token.text == "fun" && tokens[name_index + 1]?.try(&.text) == "="
        name = tokens[name_index]?
        next unless name && (declaration_method_name?(tokens, name_index) || token.text == "fun" && name.text == "<literal>")
        opening_index = name_index + 1
        opening = tokens[opening_index]?
        next unless opening && opening.text == "(" && horizontal_source_gap?(revision, name.end_byte, opening.start_byte)

        closing = matching[opening_index.to_i32]?
        return false unless closing
        index_parameter_names(tokens, opening_index.to_i32, closing, matching, token.text == "fun")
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
      external : Bool,
    ) : Nil
      cursor = opening + 1
      while cursor < closing
        while cursor < closing && tokens[cursor].text.in?("*", "**", "&")
          cursor += 1
        end
        token = tokens[cursor]?
        # The internal name after an external one, as in `def add(to do : T)`.
        internal = tokens[cursor + 1]?
        if token && internal && (token.identifier || token.text == "<literal>") && internal.identifier &&
           cursor + 1 < closing && ContextualNameGrammar.internal_parameter_spelling?(internal.text)
          @spans << {internal.start_byte, internal.end_byte}
        end
        # `fun` also accepts every keyword as a parameter name. The colon
        # separates `if : T` from an unnamed type.
        if token && token.identifier && (ContextualNameGrammar.internal_parameter_spelling?(token.text) ||
           external && tokens[cursor + 1]?.try(&.text) == ":")
          @spans << {token.start_byte, token.end_byte}
        end

        while cursor < closing
          current = tokens[cursor]
          if current.text.in?("(", "[", "{", "@[")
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
      "annotation", "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "then", "true", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    OPENERS        = {"annotation", "begin", "case", "class", "def", "enum", "if", "lib", "macro", "module", "select", "struct", "unless", "until", "while"}
    ALWAYS_OPENERS = {"annotation", "begin", "case", "class", "def", "enum", "lib", "macro", "module", "select", "struct"}
    CLOSING        = {")" => "(", "]" => "[", "}" => "{",
    }
    PAIRS         = {"&&=", "||=", "//=", "<<=", ">>=", "...", "::", "&.", "&-=", "&+=", "&*=", "&-", "&+", "&*", "=>", "->", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."}
    CONTROL_WORDS = {"begin", "break", "case", "def", "do", "else", "elsif", "end", "ensure", "for", "if", "macro", "next", "rescue", "return", "select", "then", "unless", "until", "when", "while", "yield"}
    @revision : SourceRevision
    @source_bytes : Bytes
    @tokens : Array(NamedCallArgumentsToken)
    @matching_delimiter : Hash(Int32, Int32)
    @declaration_parameter_openings : Set(Int32)
    @calls : Array(NamedCallArgumentsCallFact)
    @command_calls : Array(CommandNamedCallFact)
    @occurrences : Array(NamedCallArgumentsOccurrenceFact)
    @annotations : Array(NamedCallArgumentsAnnotationFact)
    @annotation_named_arguments : Array(NamedCallArgumentsAnnotationNamedArgumentFact)
    @annotation_by_argument_opening : Hash(Int32, NamedCallArgumentsAnnotationFact)
    @body_end_by_opener : Hash(Int32, Int32)
    @annotation_definition_ends : Hash(Tuple(Int64, Int64), SourceSpan)
    @calls_by_span : Hash(Tuple(Int64, Int64), NamedCallArgumentsCallFact)
    @command_calls_by_span : Hash(Tuple(Int64, Int64), CommandNamedCallFact)
    # Commas that separate the arguments of a command call in the current scope.
    @command_commas : Set(Int32)
    # Names the parser read as command calls. Whether `x -1` subtracts or calls
    # depends on the locals in scope, which the source alone does not show.
    @uninitialized_value_starts : Set(Int64)
    @type_value_ends : Set(Int64)
    @command_name_starts : Set(Int64)
    # The colon of `f x : Int32` declares a local, while the one of
    # `a ? f x : 2` ends the arguments of `f`.
    @typed_local_starts : Set(Int64)
    @occurrences_by_key : Hash(Int64, NamedCallArgumentsOccurrenceFact)
    @do_body_ranges : Array(NamedCallArgumentsDoBodyRange)
    @expression_start_cache : Hash(Int32, Int32?)
    @root_tokens : Array(NamedCallArgumentsToken)
    @keyword_spans_by_spelling : Hash(String, Array(SourceSpan))
    @keyword_facts_by_spelling : Hash(String, Array(NamedCallArgumentsScopedKeywordFact))
    @aggregate_field_name_spans : Set(Tuple(Int64, Int64, String))
    @aggregate_union_header_spans : Set(Tuple(Int64, Int64))
    @match_openers : Set(Int64)
    @declaration_parameter_names : ContextualDeclarationParameterNameSourceIndex
    @macro_marker_source_index : MacroMarkerSourceIndex?
    @candidate_nodes : Array(SyntaxNode)?
    @candidate_receivers : Hash(Tuple(Int64, Int64), Tuple(Int64, Int64))?
    @layout : SyntaxSourceLayout
    @keyword_inventory_complete : Bool
    @complete : Bool

    def initialize(
      @revision : SourceRevision,
      candidate_nodes : Array(SyntaxNode)? = nil,
      layout : SyntaxSourceLayout? = nil,
    )
      # SourceRevision#bytes returns a defensive copy. Keep one snapshot for
      # tokenization and exact symbol-shape checks instead of copying the
      # entire revision again for each command-call head.
      @source_bytes = @revision.bytes
      @tokens = [] of NamedCallArgumentsToken
      @matching_delimiter = {} of Int32 => Int32
      @declaration_parameter_openings = Set(Int32).new
      @calls = [] of NamedCallArgumentsCallFact
      @command_calls = [] of CommandNamedCallFact
      @occurrences = [] of NamedCallArgumentsOccurrenceFact
      @annotations = [] of NamedCallArgumentsAnnotationFact
      @annotation_named_arguments = [] of NamedCallArgumentsAnnotationNamedArgumentFact
      @annotation_by_argument_opening = {} of Int32 => NamedCallArgumentsAnnotationFact
      @body_end_by_opener = {} of Int32 => Int32
      @annotation_definition_ends = {} of Tuple(Int64, Int64) => SourceSpan
      @calls_by_span = {} of Tuple(Int64, Int64) => NamedCallArgumentsCallFact
      @command_calls_by_span = {} of Tuple(Int64, Int64) => CommandNamedCallFact
      @command_commas = Set(Int32).new
      @occurrences_by_key = {} of Int64 => NamedCallArgumentsOccurrenceFact
      @do_body_ranges = [] of NamedCallArgumentsDoBodyRange
      @expression_start_cache = {} of Int32 => Int32?
      @root_tokens = [] of NamedCallArgumentsToken
      @keyword_spans_by_spelling = {} of String => Array(SourceSpan)
      @keyword_facts_by_spelling = {} of String => Array(NamedCallArgumentsScopedKeywordFact)
      @candidate_nodes = candidate_nodes.try(&.dup)
      @aggregate_field_name_spans = Set(Tuple(Int64, Int64, String)).new
      @aggregate_union_header_spans = Set(Tuple(Int64, Int64)).new
      @out_argument_starts = candidate_nodes.try(&.select(&.kind.out_argument?).map(&.span.start_byte).to_set) || Set(Int64).new
      @uninitialized_value_starts = Set(Int64).new
      @type_value_ends = Set(Int64).new
      @command_name_starts = Set(Int64).new
      @typed_local_starts = candidate_nodes.try(&.select(&.kind.typed_local_declaration?).map(&.span.start_byte).to_set) || Set(Int64).new
      if nodes = candidate_nodes
        index_command_name_starts(nodes)
        index_values_ending_with_a_type(nodes)
        index_aggregate_field_name_spans(nodes)
        index_aggregate_union_header_spans(nodes)
      end
      @declaration_parameter_names = ContextualDeclarationParameterNameSourceIndex.new(@revision, candidate_nodes)
      @layout = layout || SyntaxSourceLayout.new(@revision, candidate_nodes)
      @match_openers = SyntaxSourceLayout.match_opener_starts(candidate_nodes, @layout.experimental_adamas?)
      @adamas_type_syntax_starts = @layout.adamas_type_syntax_marker_starts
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
        discover_annotations
        break unless @complete
        discover_declaration_parameter_openings
        discover_do_body_ranges
        break unless @complete
        # A parenthesized call can contain a command call whose own named
        # arguments are comma-separated. Discover those spans first so the
        # parent scan does not claim the nested commas.
        discover_command_calls(candidate_nodes)
        discover_annotation_named_arguments
        break unless @complete
        discover_calls
        break unless @complete
      end

      unless @complete
        @calls.clear
        @command_calls.clear
        @occurrences.clear
        @annotations.clear
        @annotation_named_arguments.clear
        @annotation_by_argument_opening.clear
        @annotation_definition_ends.clear
        @calls_by_span.clear
        @command_calls_by_span.clear
        @occurrences_by_key.clear
        @do_body_ranges.clear
      end
      @tokens = @root_tokens.dup
      @calls.sort_by!(&.call_span.start_byte)
      @command_calls.sort_by!(&.call_span.start_byte)
      @occurrences.sort_by!(&.name_span.start_byte)
    end

    def complete? : Bool
      @complete
    end

    # Resolve the syntax ambiguity between Foo::Bar(Type) and a variant
    # constructor before its declaration. Only code tokens can introduce
    # an owner here. The native inventory still authenticates declarations.
    def simple_enum_names : Set(String)
      names = Set(String).new
      return names unless @keyword_inventory_complete
      @root_tokens.each_with_index do |token, i|
        next unless token.text == "enum" && keyword_token?(@root_tokens, i, "enum")
        next if @declaration_parameter_names.includes?(token.start_byte, token.end_byte)
        name = @root_tokens[i + 1]?
        next unless name && name.identifier && !name.line_before
        next if @root_tokens[i + 2]?.try(&.text) == "::"
        names << name.text
      end
      names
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

    def command_calls : Array(CommandNamedCallFact)
      @command_calls.dup
    end

    def occurrences : Array(NamedCallArgumentsOccurrenceFact)
      @occurrences.dup
    end

    def annotation_at(start_byte : Int64, end_byte : Int64) : NamedCallArgumentsAnnotationFact?
      @annotations.find do |fact|
        fact.span.start_byte == start_byte && fact.span.end_byte == end_byte
      end
    end

    def annotation_named_arguments : Array(NamedCallArgumentsAnnotationNamedArgumentFact)
      @annotation_named_arguments.dup
    end

    def annotation_definition_end_at(start_byte : Int64, end_byte : Int64) : SourceSpan?
      @annotation_definition_ends[{start_byte, end_byte}]?
    end

    def annotation_node_matches?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless node.kind.annotation? && node.name.nil? && node.value.nil? && node.name_span.nil? &&
                          node.call_form.nil? && node.end_span.nil? && !node.path_is_absolute &&
                          !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty?

      fact = annotation_at(node.span.start_byte, node.span.end_byte)
      return false unless fact && children.size >= 1 && children.first.kind.path? &&
                          same_source_span?(children.first.span, fact.path_span) &&
                          annotation_trivia_only?(fact.opening_span.end_byte, fact.path_span.start_byte) &&
                          fact.opening_span.start_byte == node.span.start_byte &&
                          fact.closing_span.end_byte == node.span.end_byte

      if opening = fact.argument_opening_span
        closing = fact.argument_closing_span || return false
        parens = fact.argument_parens_span || return false
        argument_close = fact.argument_closing_span || return false
        return false unless annotation_trivia_only?(fact.path_span.end_byte, parens.start_byte) &&
                            annotation_trivia_only?(argument_close.end_byte, fact.closing_span.start_byte)
        arguments = children[1...children.size]
        return false unless annotation_argument_children_match?(arguments, opening, closing)
      else
        return false unless children.size == 1 && annotation_trivia_only?(fact.path_span.end_byte, fact.closing_span.start_byte)
      end
      true
    end

    def annotation_definition_node_matches?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless node.kind.annotation_def? && node.name.nil? && node.value.nil? && node.name_span.nil? &&
                          node.call_form.nil? && node.end_span && !node.path_is_absolute &&
                          !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
                          children.size == 1 && children.first.kind.path?

      ending = node.end_span.not_nil!
      annotation_keywords = keyword_spans("annotation")
      keyword = annotation_keywords.try do |spans|
        spans.find { |span| span.start_byte == node.span.start_byte }
      end
      return false unless keyword && annotation_definition_end_at(keyword.start_byte, keyword.end_byte).try { |span| same_source_span?(span, ending) }
      return false unless node.span.end_byte == ending.end_byte && ending.start_byte >= children.first.span.end_byte &&
                          children.first.span.start_byte >= keyword.end_byte &&
                          annotation_trivia_only?(keyword.end_byte, children.first.span.start_byte) &&
                          @layout.complete_statement_separator_gap?(children.first.span.end_byte, ending.start_byte)
      true
    end

    private def annotation_argument_children_match?(arguments : Array(SyntaxNode), opening : SourceSpan, closing : SourceSpan) : Bool
      return false unless arguments.all? { |argument| ExpressionGrammar.call_argument_kind?(argument.kind) }
      return annotation_trivia_only?(opening.end_byte, closing.start_byte) if arguments.empty?
      cursor = opening.end_byte
      arguments.each_with_index do |argument, index|
        return false unless argument.span.start_byte >= cursor && argument.span.end_byte <= closing.start_byte
        previous_is_named = index > 0 && arguments[index - 1].kind.named_argument?
        return false unless annotation_argument_gap?(cursor, argument.span.start_byte, comma_allowed: index > 0,
                              comma_required: previous_is_named, separator_required: index > 0)
        cursor = argument.span.end_byte
      end
      annotation_argument_gap?(cursor, closing.start_byte, comma_allowed: true, comma_required: false)
    end

    private def annotation_argument_gap?(
      start_byte : Int64,
      end_byte : Int64,
      comma_allowed : Bool,
      comma_required : Bool,
      separator_required : Bool = false,
    ) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      commas = 0
      separator = false
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        if byte.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8, 0x0c_u8)
          separator = true
          cursor += 1
        elsif byte == 0x23_u8
          separator = true
          cursor = skip_comment(@source_bytes, cursor, end_byte)
          return false if cursor > end_byte
        elsif byte == 0x2c_u8 && comma_allowed && commas == 0
          commas += 1
          separator = true
          cursor += 1
        else
          return false
        end
      end
      (comma_required ? commas == 1 : commas <= 1) && (!separator_required || separator)
    end

    private def annotation_trivia_only?(start_byte : Int64, end_byte : Int64) : Bool
      annotation_argument_gap?(start_byte, end_byte, comma_allowed: false, comma_required: false)
    end

    private def same_source_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    def call_at(call_start_byte : Int64, call_end_byte : Int64) : NamedCallArgumentsCallFact?
      @calls_by_span[{call_start_byte, call_end_byte}]?
    end

    def command_call_at(call_start_byte : Int64, call_end_byte : Int64) : CommandNamedCallFact?
      @command_calls_by_span[{call_start_byte, call_end_byte}]?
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
      @command_commas.clear
      @matching_delimiter.clear
      @declaration_parameter_openings.clear
      @expression_start_cache.clear
      @annotation_by_argument_opening.clear
      @body_end_by_opener.clear
    end

    private def lex_scope(scope : RevisionLexicalScope) : Bool
      bytes = @source_bytes
      cursor = scope.start_byte
      line_before = scope.root
      atoms_by_start = {} of Int64 => NamedCallArgumentsLexicalAtomFact
      scope.atoms.each { |atom| atoms_by_start[atom.start_byte] = atom }
      logical_word_starts = @layout.logical_word_starts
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
          elsif command_token_can_end_expression?(@tokens.last?) || (@tokens.size > 0 && member_token?(@tokens.size - 1))
            # The shared inventory already consumed a percent/regex literal
            # as one opaque atom. An unpaired operator here is modulo or
            # division after an expression-ending token.
            text = byte == 0x25_u8 ? "%" : "/"
            cursor += 1
          else
            return false
          end
        elsif byte == 0x40_u8 && cursor + 1 < scope.end_byte && bytes[(cursor + 1).to_i32] == 0x5b_u8
          cursor += 2
          text = "@["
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
          if symbol_setter_suffix?(bytes, cursor)
            text = "="
            cursor += 1
          elsif pair = pair_token(bytes, cursor, scope.end_byte)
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

        word_operator = identifier && logical_word_starts.try(&.includes?(start)) == true
        @tokens << NamedCallArgumentsToken.new(text, start, cursor, identifier && !word_operator, line_before, word_operator)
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

      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @candidate_nodes)
      kind = index.token_at(start_byte, end_byte)
      kind if kind.try(&.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose))
    end

    private def pair_delimiters : Nil
      stack = [] of Tuple(String, Int32)
      @tokens.each_with_index do |token, index|
        if token.text.in?("(", "[", "{", "@[")
          stack << {token.text == "@[" ? "[" : token.text, index.to_i32}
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

    private def discover_annotations : Nil
      @tokens.each_with_index do |token, index|
        next unless token.text == "@["
        closing_index = @matching_delimiter[index.to_i32]?
        unless closing_index
          @complete = false
          return
        end

        first_path_index = index + 1
        if first_path_index >= closing_index.not_nil!
          @complete = false
          return
        end

        argument_opening_index = nil.as(Int32?)
        cursor = first_path_index
        while cursor < closing_index.not_nil!
          if @tokens[cursor].text == "("
            argument_opening_index = cursor.to_i32
            break
          end
          cursor += 1
        end

        path_last_index = (argument_opening_index || closing_index.not_nil!) - 1
        if path_last_index < first_path_index
          @complete = false
          return
        end
        path_span = SourceSpan.new(
          @revision,
          @tokens[first_path_index].start_byte,
          @tokens[path_last_index].end_byte,
        )
        opening_span = SourceSpan.new(@revision, token.start_byte, token.end_byte)
        closing_token = @tokens[closing_index.not_nil!]
        closing_span = SourceSpan.new(@revision, closing_token.start_byte, closing_token.end_byte)
        argument_parens = nil.as(SourceSpan?)
        argument_opening = nil.as(SourceSpan?)
        argument_closing = nil.as(SourceSpan?)

        if argument_opening_index
          inner_opening = argument_opening_index.not_nil!
          inner_closing = @matching_delimiter[inner_opening]?
          unless inner_closing && inner_closing.not_nil! < closing_index.not_nil! && inner_closing.not_nil! + 1 == closing_index.not_nil!
            @complete = false
            return
          end
          opening_token = @tokens[inner_opening]
          closing_argument_token = @tokens[inner_closing.not_nil!]
          argument_opening = SourceSpan.new(@revision, opening_token.start_byte, opening_token.end_byte)
          argument_closing = SourceSpan.new(@revision, closing_argument_token.start_byte, closing_argument_token.end_byte)
          argument_parens = SourceSpan.new(@revision, opening_token.start_byte, closing_argument_token.end_byte)
        end

        fact = NamedCallArgumentsAnnotationFact.new(
          SourceSpan.new(@revision, token.start_byte, closing_token.end_byte),
          path_span,
          opening_span,
          closing_span,
          argument_parens,
          argument_opening,
          argument_closing,
        )
        @annotations << fact
        @annotation_by_argument_opening[argument_opening_index.not_nil!] = fact if argument_opening_index
      end
    end

    private def discover_annotation_named_arguments : Nil
      @annotation_by_argument_opening.each do |opening_index, fact|
        discover_annotation_named_arguments(fact, opening_index, @matching_delimiter[opening_index]?)
        return unless @complete
      end
    end

    # An annotation may leave out the commas after its values, so a label names
    # an argument of `@[A(1 b: 2)]` too. In `@[A(b 1, c: 2)]` and `@[A(b c: 2)]`
    # it belongs to the command call `b`, which has recorded it already.
    private def discover_annotation_named_arguments(
      annotation_fact : NamedCallArgumentsAnnotationFact,
      opening_index : Int32,
      closing_index : Int32?,
    ) : Nil
      unless closing_index
        @complete = false
        return
      end
      cursor = opening_index + 1
      while cursor < closing_index.not_nil!
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{", "@[")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return
          end
          cursor = nested_close.not_nil! + 1
          next
        end

        colon = @tokens[cursor + 1]?
        if token.identifier && colon && colon.text == ":" && token.end_byte == colon.start_byte &&
           (@tokens[cursor - 1].text.in?("(", ",") || command_value_ends_at?(cursor.to_i32 - 1)) &&
           !@occurrences_by_key.has_key?(token.start_byte)
          @annotation_named_arguments << NamedCallArgumentsAnnotationNamedArgumentFact.new(
            annotation_fact.span,
            token.text,
            token_span(cursor.to_i32),
            token_span(cursor.to_i32 + 1),
          )
        end
        cursor += 1
      end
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
          @body_end_by_opener[scope[1]] = token_index
          if scope[0] == "annotation"
            opening = @tokens[scope[1]]
            @annotation_definition_ends[{opening.start_byte, opening.end_byte}] =
              SourceSpan.new(@revision, token.start_byte, token.end_byte)
          end
          next unless scope[0] == "do"

          opening = @tokens[scope[1]]
          @do_body_ranges << NamedCallArgumentsDoBodyRange.new(
            opening.start_byte,
            opening.end_byte,
            token.start_byte,
            token.end_byte
          )
        elsif token.text == "match" && @match_openers.includes?(token.start_byte)
          # Only a source-validated experimental Case may introduce this
          # contextual scope. An ordinary identifier or method stays a name.
          scopes << {token.text, token_index}
        elsif token.text == "do"
          scopes << {token.text, token_index}
        elsif token.text == "fun"
          # A top-level `fun` has a body closed by `end`. A `fun` nested in a
          # `lib` is only a declaration and does not add another block scope.
          scopes << {token.text, token_index} unless scopes.any? { |scope| scope[0] == "lib" }
        elsif aggregate_union_header_token?(token)
          # `union` is contextual outside a source-owned Lib aggregate header.
          # Keep this opener tied to the exact candidate node span rather than
          # treating ordinary local uses of the word as block structure.
          scopes << {token.text, token_index}
        elsif token.text.in?(OPENERS) && !abstract_method_declaration?(token_index) &&
              (ALWAYS_OPENERS.includes?(token.text) || control_opener?(token_index))
          scopes << {token.text, token_index}
        end
      end
      @complete = false unless scopes.empty?
    end

    private def scope_keyword_at?(index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && token.identifier
      return true if token.text == "match" && @match_openers.includes?(token.start_byte)
      return true if aggregate_union_header_token?(token)
      return false unless KEYWORDS.includes?(token.text)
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

      previous_token = @tokens[index - 1]
      previous = previous_token.text
      # `a[0]? if b` is a complete read with a postfix condition.
      return false if nilable_index_mark?(index - 1) && !@tokens[index].line_before
      # So are `a.class if b`, `f :def if b` and the local `type if b`.
      return false if keyword_spelled_value?(index - 1) && !@tokens[index].line_before
      # And `x = uninitialized A* if b` and `x.is_a? A* if b`, whose type ends
      # with an operator sign.
      return false if @type_value_ends.includes?(previous_token.end_byte) && !@tokens[index].line_before
      return true if @tokens[index].line_before || previous_token.logical_operator? ||
                     previous.in?(";", "then", "else", "elsif", "begin", "do", "(", "[", "{", ",", "=", "=>", "?") ||
                     propagation_prefix_token?(index - 1)
      # A same-line value-less return before `if` or `unless` is a postfix
      # modifier, not a new block opener. A line break or explicit separator
      # still takes the opener path above.
      return false if @tokens[index].text.in?("if", "unless") && previous.in?("break", "next", "true", "false", "nil", "self", "return", "yield")
      !token_can_end_expression?(previous_token)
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
        name_index += 2 if token.text == "fun" && @tokens[name_index + 1]?.try(&.text) == "="
        name = @tokens[name_index]?
        next unless name && (name.identifier || token.text == "fun" && name.text == "<literal>")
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
        next if @annotation_by_argument_opening.has_key?(index.to_i32)
        close_index = @matching_delimiter[index.to_i32]?
        next unless close_index
        name_index = index - 1
        next unless name_index >= 0 && call_name_token?(name_index.to_i32)
        # A group on the next line, as in `a` followed by `(x: Int32)`, is a
        # statement of its own.
        next unless horizontal_source_gap?(@tokens[name_index].end_byte, token.start_byte)

        receiver_dot_index = name_index - 1
        receiver = nil.as(SourceSpan?)
        call_form = CallForm::ParenthesizedDirect
        call_start = @tokens[name_index].start_byte
        name_span = token_span(name_index.to_i32)
        if receiver_dot_index >= 0 && @tokens[receiver_dot_index].text.in?(".", "&.")
          receiver = receiver_span_before(receiver_dot_index.to_i32, name_span)
          next unless receiver
          call_start = receiver.start_byte
          call_form = CallForm::ReceiverParenthesized
        end

        opening_span = token_span(index.to_i32)
        closing_span = token_span(close_index.not_nil!)
        call_end = closing_span.end_byte
        call_span = SourceSpan.new(@revision, call_start, call_end)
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
          final_shorthand_marker_span(index.to_i32, close_index.not_nil!),
          final_block_argument_marker_span(index.to_i32, close_index.not_nil!)
        )
        argument_facts = scan_call_arguments(index.to_i32, close_index.not_nil!, call_span, call_form, receiver.nil? ? 0 : 1)
        @calls << call_fact
        @calls_by_span[{call_start, call_end}] = call_fact
        argument_facts.each { |fact| add_occurrence(fact) }
      end
    end

    private def discover_command_calls(_candidate_nodes : Array(SyntaxNode)?) : Nil
      depths = command_delimiter_depths
      heads = [] of CommandNamedCallHead
      annotation_end = -1
      @tokens.each_with_index do |token, index|
        if @annotation_by_argument_opening.has_key?(index)
          annotation_end = {annotation_end, @matching_delimiter[index]? || -1}.max
        end
        next unless head = command_named_head_at(index.to_i32, depths)
        # In `@[A(B c: 1)]` the value `B` is no command: the label names an argument of the annotation.
        next if index < annotation_end && !@command_name_starts.includes?(token.start_byte)
        heads << head
      end
      return if heads.empty?

      # Inner calls come first: a comma or a block belongs to the nearest command
      # call, and the arguments of the outer call go on after that block.
      raw_ends = {} of Int32 => Int32
      comma_owners = {} of Int32 => Int32
      block_owners = {} of Int32 => CommandNamedCallHead
      heads.reverse_each do |head|
        raw_ends[head.token_index] = command_arguments_end(head, depths, comma_owners, block_owners)
      end
      comma_owners.each do |comma_index, owner|
        @command_commas << comma_index if @command_name_starts.includes?(@tokens[owner].start_byte)
      end

      heads.each do |head|
        own_commas = comma_owners.select { |_, owner| owner == head.token_index }.keys.sort
        raw_end = raw_ends[head.token_index]
        trailing_comma = !own_commas.empty? && own_commas.last == raw_end - 1
        raw_end = own_commas.last if trailing_comma
        segment_starts = [head.argument_start_index]
        segment_ends = [] of Int32
        own_commas.each do |comma_index|
          break if comma_index >= raw_end
          segment_ends << comma_index
          segment_starts << comma_index + 1
        end
        segment_ends << raw_end if segment_starts.size > segment_ends.size
        next if segment_ends.empty?

        final_end = segment_ends.last
        argument_count = segment_ends.size.to_i32
        call_end_byte = if final_end > head.token_index + 1
                          @tokens[final_end - 1].end_byte
                        else
                          @tokens[head.token_index].end_byte
                        end
        call_span = SourceSpan.new(@revision, head.call_start_byte, call_end_byte)
        final_shorthand = command_final_shorthand_marker(segment_starts.last, final_end)
        final_block_argument = command_final_block_argument_marker(segment_starts.last, final_end)
        fact = CommandNamedCallFact.new(
          call_span,
          head.call_form,
          head.receiver_span,
          head.name_span,
          trailing_comma,
          argument_count,
          final_shorthand,
          final_block_argument,
        )

        named_facts = [] of NamedCallArgumentsOccurrenceFact
        named_order = 0_i32
        segment_starts.each_with_index do |segment_start, argument_index|
          segment_end = segment_ends[argument_index]?
          next unless segment_end
          before = named_facts.size
          append_named_segment(
            named_facts,
            segment_start,
            segment_end,
            argument_index.to_i32,
            named_order,
            call_span,
            head.call_form,
            head.receiver_span.nil? ? 0 : 1,
            trailing_comma && argument_index == segment_starts.size - 1,
          )
          named_order += 1 if named_facts.size > before
        end
        next if named_facts.empty?

        @command_calls << fact
        @command_calls_by_span[{call_span.start_byte, call_span.end_byte}] = fact
        named_facts.each { |occurrence| add_occurrence(occurrence) }
      end
    end

    private def command_named_head_at(index : Int32, depths : Array(Int32)) : CommandNamedCallHead?
      token = @tokens[index]?
      return nil unless token && command_expression_call_name_at(index)
      return nil if definition_name_token?(index) || token.text.in?("def", "fun", "macro") && !member_token?(index)
      # Exact input-type markers can precede another parameter and its colon.
      return nil if adamas_type_marker?(token)
      # `f(out x, b: 1)`: the marker starts an argument and calls nothing.
      return nil if out_argument_marker?(token)
      # `f(x = uninitialized A, b: 1)`: the word takes a type and calls nothing.
      return nil if @uninitialized_value_starts.includes?(token.start_byte)
      # `[] of T` and `{} of K => V` name element types.
      return nil if token.text == "of" && index > 0 && !token.line_before && @tokens[index - 1].text.in?("]", "}")

      following = @tokens[index + 1]?
      return nil unless following
      return nil if following.text == "(" && token.end_byte == following.start_byte
      return nil if following.text.in?("{", "do", ")", "]", "}", ",", ";", ".", "&.")
      return nil unless !following.line_before && horizontal_source_gap?(token.end_byte, following.start_byte)
      return nil if following.text == ":" && token.end_byte == following.start_byte
      return nil if adamas_type_marker?(following) || !command_argument_start_after?(index, following)

      receiver = nil.as(SourceSpan?)
      call_form = CallForm::ImplicitArguments
      call_start_byte = token.start_byte
      receiver_dot_index = index - 1
      if receiver_dot_index >= 0 && @tokens[receiver_dot_index].text.in?(".", "&.")
        receiver = receiver_span_before(receiver_dot_index.to_i32, token_span(index))
        return nil unless receiver
        call_start_byte = receiver.start_byte
        call_form = CallForm::ReceiverCommandArguments
      elsif index > 0 && @tokens[index - 1].text.in?(".", "&.", "::")
        return nil
      end

      CommandNamedCallHead.new(
        index,
        index + 1,
        call_start_byte,
        call_form,
        receiver,
        token_span(index),
        depths[index],
        command_do_context_at(token.start_byte),
      )
    end

    private def index_command_name_starts(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |node|
        next unless node.kind.call? && (name_span = node.name_span)
        next unless node.call_form.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments)
        @command_name_starts << name_span.start_byte
      end
    end

    private def index_values_ending_with_a_type(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |node|
        next unless node.kind.uninitialized_value? || node.kind.is_a_predicate? ||
                    node.kind.array_literal? || node.kind.hash_literal? || node.kind.typed_hash_literal?
        @uninitialized_value_starts << node.span.start_byte if node.kind.uninitialized_value?
        @type_value_ends << node.span.end_byte
      end
    end

    private def adamas_type_marker?(token : NamedCallArgumentsToken) : Bool
      token.text.in?("type", "of") && @adamas_type_syntax_starts.try(&.includes?(token.start_byte)) == true
    end

    private def out_argument_marker?(token : NamedCallArgumentsToken) : Bool
      token.text == "out" && @out_argument_starts.includes?(token.start_byte)
    end

    private def command_argument_start_after?(index : Int32, following : NamedCallArgumentsToken) : Bool
      return true if following.text == "<literal>" || following.text == "(" || out_argument_marker?(following)
      return command_symbol_argument_after?(index, following) if following.text == ":"

      if following.identifier && following.text == "pointerof"
        opening = @tokens[index + 2]?
        return false unless opening && opening.text == "("
        return horizontal_source_gap?(following.end_byte, opening.start_byte)
      end

      return true if following.identifier && (!KEYWORDS.includes?(following.text) ||
                     ContextualNameGrammar.command_argument_keyword_spelling?(following.text))
      return true if following.text == "&."
      if following.text.in?("!", "~", "[", "->", "::", "@@") ||
         (following.identifier && ContextualNameGrammar.command_argument_value_keyword?(following.text))
        return @command_name_starts.includes?(@tokens[index].start_byte)
      end

      if following.text.in?("-", "+", "*")
        operand = @tokens[index + 2]?
        return operand != nil && following.end_byte == operand.not_nil!.start_byte &&
          @command_name_starts.includes?(@tokens[index].start_byte)
      end

      if following.text == "&"
        operand = @tokens[index + 2]?
        return false unless operand && following.end_byte == operand.start_byte && following.end_byte < @revision.byte_size
        return false if @revision.byte_at(following.end_byte).in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)
        return !(operand.text == "." && @revision.byte_at(operand.start_byte) == '.'.ord.to_u8)
      end

      false
    end

    private def command_symbol_argument_after?(index : Int32, colon : NamedCallArgumentsToken) : Bool
      return false unless colon.end_byte == colon.start_byte + 1
      name = @tokens[index + 2]?
      return false unless name && name.identifier && colon.end_byte == name.start_byte
      return false if colon.start_byte < 0 || colon.start_byte > Int32::MAX.to_i64
      return false if colon.end_byte > Int32::MAX.to_i64

      symbol = SymbolLiteralSourceShape.read(@source_bytes, colon.start_byte.to_i32)
      return false unless symbol
      symbol_end = symbol[1].to_i64
      return false unless name.end_byte >= name.start_byte && symbol_end >= name.end_byte && symbol_end - name.end_byte <= 1
      return false if symbol_end > @source_bytes.size.to_i64 || symbol_end > Int32::MAX.to_i64

      source_name = String.new(@source_bytes[colon.end_byte.to_i32...name.end_byte.to_i32])
      source_symbol = String.new(@source_bytes[colon.end_byte.to_i32...symbol_end.to_i32])
      name.text == source_name && symbol[0] == source_symbol
    end

    private def command_delimiter_depths : Array(Int32)
      depths = Array(Int32).new(@tokens.size, 0)
      depth = 0_i32
      @tokens.each_with_index do |token, index|
        if token.text.in?("(", "[", "{", "@[")
          depths[index] = depth
          depth += 1
        elsif CLOSING.has_key?(token.text)
          depth -= 1
          depths[index] = depth
        else
          depths[index] = depth
        end
      end
      depths
    end

    private def command_do_context_at(byte : Int64) : Array(Int64)
      @do_body_ranges
        .select { |range| range.body_start_byte <= byte && byte < range.body_end_byte }
        .map(&.block_start_byte)
        .sort
    end

    private def command_arguments_end(
      head : CommandNamedCallHead,
      depths : Array(Int32),
      comma_owners : Hash(Int32, Int32),
      block_owners : Hash(Int32, CommandNamedCallHead),
    ) : Int32
      cursor = head.argument_start_index
      last = head.token_index
      open_conditionals = 0
      open_hash_types = 0
      shorthand = false
      while cursor < @tokens.size
        token = @tokens[cursor]
        if depths[cursor] < head.delimiter_depth || command_do_context_at(token.start_byte) != head.do_context
          break
        end
        if depths[cursor] == head.delimiter_depth
          if command_boundary?(cursor)
            break unless token.text == "do"
            if proc_body_opening?(cursor.to_i32)
              break unless body_end = @body_end_by_opener[cursor]?
              last = body_end
              cursor = body_end + 1
              next
            end
            # A call with a receiver leaves the block to the call around it,
            # but the body of a shorthand block such as `&.y` keeps it.
            owner = block_owners[cursor.to_i32]?
            if !shorthand && (owner.nil? || owner.call_form.receiver_command_arguments?)
              block_owners[cursor.to_i32] = head
              break
            end
            break unless block_end = command_do_block_end_index(cursor.to_i32)
            last = block_end - 1
            cursor = block_end
            next
          end
          if token.line_before && !line_leading_dot?(cursor.to_i32)
            previous = @tokens[cursor - 1]?
            break unless previous && (previous.logical_operator? || previous.text.in?(",", "+", "-", "*", "/", "//", "&+", "&-", "&*", "=", "=>", "?", ":"))
          end
          break if command_postfix_condition?(head, cursor.to_i32) || annotation_label_after_value?(head, cursor.to_i32)
          # In `a ? f 1 : 2` the colon ends the arguments of `f`.
          if token.text == "?"
            open_conditionals += 1
          elsif conditional_colon?(head, cursor.to_i32)
            break if open_conditionals == 0
            open_conditionals -= 1
          end
          # So does the arrow in `{f a: 1 => 2}`, but not in `f a: {} of K => V`.
          if token.text == "of"
            open_hash_types += 1 if @tokens[cursor - 1].text == "}"
          elsif token.text == "=>"
            break if open_hash_types == 0
            open_hash_types -= 1
          end
          if token.text == "{" && cursor > head.argument_start_index && command_value_ends_at?(cursor.to_i32 - 1) &&
             !command_argument_brace_block?(head, cursor.to_i32)
            unless block_owners.has_key?(cursor.to_i32)
              block_owners[cursor.to_i32] = head
              break
            end
          end
          comma_owners[cursor.to_i32] ||= head.token_index if token.text == ","
          shorthand ||= token.text == "&."
        end

        if token.text.in?("(", "[", "{", "@[")
          closing = @matching_delimiter[cursor.to_i32]?
          break unless closing
          last = closing.not_nil!
          cursor = closing.not_nil! + 1
        elsif body_end = @body_end_by_opener[cursor]?
          last = body_end
          cursor = body_end + 1
        else
          last = cursor.to_i32
          cursor += 1
        end
      end
      last + 1
    end

    # A word that ends the arguments of a command call. `:end`, `x.end` and the
    # label `end:` only spell such a word.
    private def command_boundary?(index : Int32) : Bool
      text = @tokens[index].text
      text.in?(";", "%}") || text.in?("do", "end", "else", "elsif", "rescue", "ensure", "when") && scope_keyword_at?(index)
    end

    # A line that starts with `.name` goes on with the value before it.
    private def line_leading_dot?(index : Int32) : Bool
      following = @tokens[index + 1]?
      @tokens[index].text == "." && following != nil && following.not_nil!.text != "."
    end

    private def conditional_colon?(head : CommandNamedCallHead, index : Int32) : Bool
      return false if @tokens[index].text != ":" || symbol_name_token?(index + 1)
      value = @tokens[index - 1]
      !@typed_local_starts.includes?(value.start_byte) && !command_label_name?(head, index - 1)
    end

    # The word of a label such as `a:` starts an argument of a command call. In
    # `x ? a: b` the word is a value, and so is the constant in `x ? f A: b`.
    private def command_label_name?(head : CommandNamedCallHead, index : Int32) : Bool
      name = @tokens[index]
      return false unless name.identifier && name.end_byte == @tokens[index + 1].start_byte
      return false if name.text[0].ascii_uppercase?
      index == head.argument_start_index || @tokens[index - 1].text == "," || command_value_ends_at?(index - 1)
    end

    # In `@[A(b 1 c: 2)]` the label ends the arguments of `b`.
    private def annotation_label_after_value?(head : CommandNamedCallHead, index : Int32) : Bool
      return false unless index > head.argument_start_index && @tokens[index + 1]?.try(&.text) == ":"
      previous = @tokens[index - 1]
      previous.text != "," && !@command_name_starts.includes?(previous.start_byte) && command_label_name?(head, index)
    end

    # `foo a: 1 if ready` guards the whole call, so its arguments end before `if`.
    private def command_postfix_condition?(head : CommandNamedCallHead, index : Int32) : Bool
      token = @tokens[index]
      token.text.in?("if", "unless") && !token.line_before && index > head.argument_start_index &&
        command_value_ends_at?(index - 1)
    end

    # Crystal attaches a brace block to the call right before it, so the block in
    # `foo a: b + c { 1 }` is part of the argument and not a block of `foo`.
    private def command_argument_brace_block?(head : CommandNamedCallHead, brace_index : Int32) : Bool
      return true if proc_body_opening?(brace_index)
      name_index = brace_index - 1
      if @tokens[name_index]?.try(&.text) == ")"
        opening_index = @matching_delimiter[name_index]?
        return false unless opening_index
        name_index = opening_index - 1
        name = @tokens[name_index]?
        return false unless name && name.end_byte == @tokens[opening_index].start_byte
      end
      return false if name_index < head.argument_start_index || out_argument_name?(name_index)
      return false if symbol_name_token?(name_index) && global_path_prefix?(name_index - 1)
      previous = name_index > 0 ? @tokens[name_index - 1].text : ""
      # `A::B { 1 }` is a collection literal of that type.
      previous.in?(".", "&.") || previous == "::" && name_index == brace_index - 1 || command_expression_call_name_at(name_index)
    end

    # The `{` or `do` of `->{ a }`, `-> do a end` and `->(x : A) { x }` opens the
    # body of a Proc literal and belongs to no call.
    private def proc_body_opening?(index : Int32) : Bool
      arrow_index = index - 1
      if @tokens[arrow_index]?.try(&.text) == ")"
        opening_index = @matching_delimiter[arrow_index]?
        return false unless opening_index
        arrow_index = opening_index - 1
      end
      arrow_index >= 0 && @tokens[arrow_index].text == "->"
    end

    # `type if b` and `x.end if b` end a value with a word that is a keyword
    # elsewhere.
    private def command_value_ends_at?(index : Int32) : Bool
      command_token_can_end_expression?(@tokens[index]?) || keyword_spelled_value?(index) || nilable_index_mark?(index) ||
        @tokens[index]?.try { |token| @type_value_ends.includes?(token.end_byte) } == true
    end

    private def command_token_can_end_expression?(token : NamedCallArgumentsToken?) : Bool
      return false unless token
      return true if token.text == "<literal>" || token.text.in?("true", "false", "nil", "self", "yield", ")", "]", "}", "end")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def command_expression_call_name_at(index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && call_name_token?(index) && (token.identifier || token.text == "~")
      # Any word names a method after a dot, as in `x.end 1`.
      index > 0 && @tokens[index - 1].text.in?(".", "&.") ||
        !KEYWORDS.includes?(token.text) || ContextualNameGrammar.ordinary_local_keyword?(LexTokenKind::Keyword, token.text)
    end

    private def command_do_block_end_index(do_index : Int32) : Int32?
      opening = @tokens[do_index]?
      return nil unless opening
      range = @do_body_ranges.find { |candidate| candidate.block_start_byte == opening.start_byte }
      return nil unless range
      @tokens.index { |token| token.text == "end" && token.end_byte == range.block_end_byte }
        .try { |closing_index| closing_index + 1 }
    end

    private def command_final_shorthand_marker(segment_start : Int32, segment_end : Int32) : SourceSpan?
      return nil if segment_start >= segment_end
      marker = @tokens[segment_start]?
      marker && marker.text == "&." && segment_start + 1 < segment_end ? token_span(segment_start) : nil
    end

    private def command_final_block_argument_marker(segment_start : Int32, segment_end : Int32) : SourceSpan?
      return nil if segment_start + 1 >= segment_end
      marker = @tokens[segment_start]?
      operand = @tokens[segment_start + 1]?
      return nil unless marker && marker.text == "&" && operand && marker.end_byte == operand.start_byte &&
                        marker.end_byte < @revision.byte_size && @revision.byte_at(marker.start_byte) == '&'.ord.to_u8 &&
                        !@revision.byte_at(marker.end_byte).in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)
      token_span(segment_start)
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
        if token.text.in?("(", "[", "{", "@[")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return result
          end
          cursor = nested_close.not_nil! + 1
          next
        end
        if body_end = nested_body_end(cursor.to_i32, closing_index)
          cursor = body_end + 1
          next
        end
        if token.text == "," && !command_call_owns_comma?(cursor.to_i32, opening_index, closing_index)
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
        if token.text.in?("(", "[", "{", "@[")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return count
          end
          cursor = nested_close.not_nil! + 1
          next
        end
        if body_end = nested_body_end(cursor.to_i32, closing_index)
          cursor = body_end + 1
          next
        end
        if token.text == "," && !command_call_owns_comma?(cursor.to_i32, opening_index, closing_index)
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

    # A `do … end` block or a control expression inside an argument keeps its
    # own commas: `f(build do g a, b end, inner: 1)` passes two arguments.
    private def nested_body_end(index : Int32, closing_index : Int32) : Int32?
      body_end = @body_end_by_opener[index]?
      body_end if body_end && body_end < closing_index
    end

    private def command_call_owns_comma?(index : Int32, opening_index : Int32, closing_index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && token.text == ","
      return true if @command_commas.includes?(index)
      opening = @tokens[opening_index]?
      closing = @tokens[closing_index]?
      return false unless opening && opening.text == "(" && closing && closing.text == ")"

      @command_calls.any? do |call|
        opening.end_byte <= call.call_span.start_byte && call.call_span.end_byte <= closing.start_byte &&
          call.call_span.start_byte < token.start_byte && token.end_byte <= call.call_span.end_byte
      end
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
        if token.text.in?("(", "[", "{", "@[")
          nested_close = @matching_delimiter[cursor.to_i32]?
          return nil unless nested_close
          cursor = nested_close.not_nil! + 1
          next
        elsif body_end = nested_body_end(cursor.to_i32, closing_index)
          cursor = body_end + 1
          next
        elsif token.text == "," && !command_call_owns_comma?(cursor.to_i32, opening_index, closing_index)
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

    # An explicit block argument occupies one final parenthesized argument
    # slot. Keep its ampersand marker separate from the operand's ordinary
    # argument root so source ownership can authenticate the wrapper edge.
    private def final_block_argument_marker_span(opening_index : Int32, closing_index : Int32) : SourceSpan?
      return nil if opening_index + 1 >= closing_index

      segment_start = opening_index + 1
      cursor = segment_start
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{", "@[")
          nested_close = @matching_delimiter[cursor.to_i32]?
          return nil unless nested_close
          cursor = nested_close.not_nil! + 1
          next
        elsif body_end = nested_body_end(cursor.to_i32, closing_index)
          cursor = body_end + 1
          next
        elsif token.text == "," && !command_call_owns_comma?(cursor.to_i32, opening_index, closing_index)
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
      operand = @tokens[segment_start + 1]?
      return nil unless marker && marker.text == "&" && operand &&
                        marker.end_byte == operand.start_byte &&
                        marker.end_byte < @revision.byte_size &&
                        @revision.byte_at(marker.start_byte) == '&'.ord.to_u8 &&
                        !@revision.byte_at(marker.end_byte).in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)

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
      return if segment_start + 1 >= segment_end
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
      return false if propagation_prefix_token?(index)
      return true if ContextualNameGrammar.ordinary_local_keyword?(LexTokenKind::Keyword, token.text)
      !CONTROL_WORDS.includes?(token.text)
    end

    private def propagation_prefix_token?(index : Int32) : Bool
      @layout.experimental_adamas? && keyword_token?(@tokens, index, "try")
    end

    private def member_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text.in?(".", "&.", "::")
    end

    private def definition_name_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text == "def"
    end

    # The receiver of the member call whose dot is `dot_index`. `&.` opens a
    # short block, so its receiver is the empty point behind the ampersand.
    # Tokens alone cannot find the start of a receiver that ends with a block,
    # a collection suffix or `end`. There the tree names the start and the
    # tokens only confirm it.
    private def receiver_span_before(dot_index : Int32, name_span : SourceSpan) : SourceSpan?
      if @tokens[dot_index].text == "&."
        point = @tokens[dot_index].start_byte + 1
        return SourceSpan.new(@revision, point, point)
      end
      return nil if dot_index == 0

      receiver_end = @tokens[dot_index - 1].end_byte
      receiver_start = if start_index = expression_start_at(dot_index - 1)
                         start_token = @tokens[start_index]
                         start_token.text == "&." ? start_token.start_byte + 1 : start_token.start_byte
                       else
                         candidate_receiver_start(dot_index, name_span, receiver_end)
                       end
      return nil unless receiver_start && receiver_start <= receiver_end
      SourceSpan.new(@revision, receiver_start, receiver_end)
    end

    private def candidate_receiver_start(dot_index : Int32, name_span : SourceSpan, receiver_end : Int64) : Int64?
      receiver = candidate_receivers[{name_span.start_byte, name_span.end_byte}]?
      return nil unless receiver && receiver[1] == receiver_end

      # A short block's own receiver starts between the bytes of `&.`.
      start_index = @tokens.bsearch_index do |token|
        (token.text == "&." ? token.start_byte + 1 : token.start_byte) >= receiver[0]
      end
      return nil unless start_index && start_index < dot_index
      start_token = @tokens[start_index]
      return nil unless receiver[0] == (start_token.text == "&." ? start_token.start_byte + 1 : start_token.start_byte)

      cursor = start_index.to_i32
      while cursor < dot_index
        if @tokens[cursor].text.in?("(", "[", "{", "@[")
          closing_index = @matching_delimiter[cursor]?
          return nil unless closing_index && closing_index < dot_index
          cursor = closing_index
        elsif @tokens[cursor].text.in?(")", "]", "}")
          return nil
        end
        cursor += 1
      end
      receiver[0]
    end

    private def candidate_receivers : Hash(Tuple(Int64, Int64), Tuple(Int64, Int64))
      @candidate_receivers ||= begin
        receivers = {} of Tuple(Int64, Int64) => Tuple(Int64, Int64)
        if nodes = @candidate_nodes
          nodes.each do |node|
            next unless node.kind.call? && (name_span = node.name_span) && (receiver_ref = node.children.first?)
            next unless receiver = nodes[receiver_ref.index]?
            next unless receiver.span.start_byte == node.span.start_byte && receiver.span.end_byte <= name_span.start_byte
            receivers[{name_span.start_byte, name_span.end_byte}] = {receiver.span.start_byte, receiver.span.end_byte}
          end
        end
        receivers
      end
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
          opening_index = @matching_delimiter[cursor]?
          return remember_expression_start(path, nil) unless opening_index
          head_index = opening_index - 1
          head = head_index >= 0 ? @tokens[head_index] : nil
          if token.text == "}"
            return remember_expression_start(path, brace_suffix_head?(head_index, opening_index) ? nil : opening_index)
          elsif head && token.text == ")" && call_head_before_parentheses?(head_index, opening_index)
            cursor = head_index
            next
          elsif head && token.text == "]" && !separating_keyword?(head_index) &&
                (expression_atom_or_close?(head) || nilable_index_mark?(head_index))
            cursor = head_index
            next
          end
          return remember_expression_start(path, opening_index)
        end

        return remember_expression_start(path, nil) if token.logical_operator? || token.text.in?(",", ";", "=", "=>", "+", "-", "*", "/", "//", "&+", "&-", "&*")
        if nilable_index_mark?(cursor)
          cursor -= 1
          next
        end
        previous = cursor >= 1 ? @tokens[cursor - 1] : nil
        return remember_expression_start(path, cursor - 1) if previous && previous.text == "&."
        if previous && previous.text == "::" && global_path_prefix?(cursor - 1)
          return remember_expression_start(path, cursor - 1)
        end
        if cursor >= 2 && previous && previous.text.in?(".", "::")
          cursor -= 2
          next
        end
        # A block's `end` and a symbol's name are not where an operand starts.
        if token.identifier && (keyword_token?(@tokens, cursor, "end") || symbol_name_token?(cursor))
          return remember_expression_start(path, nil)
        end
        return remember_expression_start(path, cursor) if token.identifier || token.text == "<literal>"
        return remember_expression_start(path, cursor) if token.text == "!" || token.text == "?"
        return remember_expression_start(path, nil)
      end
    end

    # `b(1)` and `x.if(1)` are calls. `b (1)` passes a grouped argument, and
    # `if (1)` or `return(1)` only precede a group.
    private def call_head_before_parentheses?(head_index : Int32, opening_index : Int32) : Bool
      head = @tokens[head_index]
      head.identifier && head.end_byte == @tokens[opening_index].start_byte &&
        !propagation_prefix_token?(head_index) && !separating_keyword?(head_index)
    end

    # Whether a brace belongs to what is in front of it (`b { 1 }`, `T{1}`,
    # `->{ 1 }`) instead of opening a collection of its own.
    private def brace_suffix_head?(head_index : Int32, opening_index : Int32) : Bool
      return false if head_index < 0 || @tokens[opening_index].line_before
      head = @tokens[head_index]
      return false if separating_keyword?(head_index)
      return true if expression_atom_or_close?(head)
      nilable_index_mark?(head_index) || head.text == "->"
    end

    # `a[0]?` ends with a question mark that belongs to the index read.
    private def nilable_index_mark?(index : Int32) : Bool
      index > 0 && @tokens[index].text == "?" && @tokens[index - 1].text == "]" &&
        @tokens[index - 1].end_byte == @tokens[index].start_byte
    end

    # A control word separates operands, except `yield`, which takes them, and
    # `end`, which closes one.
    private def separating_keyword?(index : Int32) : Bool
      token = @tokens[index]
      token.identifier && CONTROL_WORDS.includes?(token.text) && !token.text.in?("yield", "end") && !member_token?(index)
    end

    # A member, a symbol or a local can be spelled like a keyword.
    private def keyword_spelled_value?(index : Int32) : Bool
      token = @tokens[index]
      return false unless token.identifier
      member_token?(index) || symbol_name_token?(index) && global_path_prefix?(index - 1) ||
        ContextualNameGrammar.ordinary_local_keyword_spelling?(token.text)
    end

    private def out_argument_name?(index : Int32) : Bool
      index > 0 && out_argument_marker?(@tokens[index - 1])
    end

    private def symbol_name_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text == ":" && @tokens[index - 1].end_byte == @tokens[index].start_byte
    end

    private def global_path_prefix?(index : Int32) : Bool
      return true if index == 0
      before = @tokens[index - 1]
      before.end_byte != @tokens[index].start_byte || !expression_atom_or_close?(before)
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
      return false if aggregate_field_name_token?(token)
      following = tokens[index + 1]?
      return false if following && following.text == ":" && token.end_byte == following.start_byte
      return false if index > 0 && tokens[index - 1].text.in?(".", "&.", "::")
      if index > 0 && tokens[index - 1].text.in?("def", "fun")
        def_index = index - 1
        # The spelling `def` can itself be a contextual receiver member or
        # symbol name, and so can `fun`. Only suppress the following identifier
        # when this token was a declaration keyword, not when it is selected by
        # `receiver.def` or immediately follows a symbol colon as in `:def`.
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

    private def aggregate_field_name_token?(token : NamedCallArgumentsToken) : Bool
      @aggregate_field_name_spans.includes?({token.start_byte, token.end_byte, token.text})
    end

    private def aggregate_union_header_token?(token : NamedCallArgumentsToken) : Bool
      @aggregate_union_header_spans.includes?({token.start_byte, token.end_byte})
    end

    private def index_aggregate_field_name_spans(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |field|
        next unless field.kind.lib_aggregate_field? && field.children.size >= 2

        first_name = candidate_node(nodes, field.children.first)
        type = candidate_node(nodes, field.children.last)
        next unless first_name && type && field.span.start_byte == first_name.span.start_byte &&
                    field.span.end_byte == type.span.end_byte

        begin
          field.span.validate_for!(@revision)
          type.span.validate_for!(@revision)
        rescue ArgumentError
          next
        end

        field.children[0...-1].each do |reference|
          name = candidate_node(nodes, reference)
          spelling = name.try(&.name)
          next unless name && name.kind.var? && name.children.empty? && spelling && KEYWORDS.includes?(spelling)
          next unless name.span.start_byte >= field.span.start_byte && name.span.end_byte <= type.span.start_byte

          begin
            name.span.validate_for!(@revision)
          rescue ArgumentError
            next
          end

          @aggregate_field_name_spans << {name.span.start_byte, name.span.end_byte, spelling}
        end
      end
    end

    private def index_aggregate_union_header_spans(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |aggregate|
        next unless aggregate.kind.lib_aggregate_def? && !aggregate.is_struct && aggregate.children.size == 2

        name = candidate_node(nodes, aggregate.children[0])
        body = candidate_node(nodes, aggregate.children[1])
        ending = aggregate.end_span
        next unless name && name.kind.path? && !name.path_is_absolute && name.children.size == 1 &&
                    body && body.kind.lib_aggregate_body? && ending

        begin
          aggregate.span.validate_for!(@revision)
          name.span.validate_for!(@revision)
          body.span.validate_for!(@revision)
          ending.not_nil!.validate_for!(@revision)
        rescue ArgumentError
          next
        end

        start_byte = aggregate.span.start_byte
        end_byte = start_byte + "union".bytesize.to_i64
        next unless start_byte >= 0 && end_byte <= aggregate.span.end_byte && end_byte <= @source_bytes.size.to_i64
        next unless @source_bytes[start_byte.to_i32] == 'u'.ord.to_u8 &&
                    @source_bytes[(start_byte + 1).to_i32] == 'n'.ord.to_u8 &&
                    @source_bytes[(start_byte + 2).to_i32] == 'i'.ord.to_u8 &&
                    @source_bytes[(start_byte + 3).to_i32] == 'o'.ord.to_u8 &&
                    @source_bytes[(start_byte + 4).to_i32] == 'n'.ord.to_u8

        @aggregate_union_header_spans << {start_byte, end_byte}
      end
    end

    private def candidate_node(nodes : Array(SyntaxNode), reference : NodeRef) : SyntaxNode?
      return nil if reference.index < 0 || reference.index >= nodes.size.to_i64

      node = nodes[reference.index.to_i32]?
      node if node && node.ref == reference
    end

    private def skip_variable(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start + 1
      cursor += 1 if bytes[start.to_i32] == 0x40_u8 && cursor < limit && bytes[cursor.to_i32] == 0x40_u8
      return cursor + 1 if bytes[start.to_i32] == 0x24_u8 && cursor < limit && bytes[cursor.to_i32].in?(0x7e_u8, 0x3f_u8)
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

    # Crystal reads `:b=>1` as the symbol `:b=` and a comparison.
    private def symbol_setter_suffix?(bytes : Bytes, start : Int64) : Bool
      return false unless bytes[start.to_i32] == 0x3d_u8 && bytes[(start + 1).to_i32]? != 0x3d_u8 && @tokens.size > 1
      name = @tokens.last
      name.identifier && name.end_byte == start && symbol_name_token?(@tokens.size - 1)
    end

    private def pair_token(bytes : Bytes, start : Int64, limit : Int64) : String?
      # Crystal reads `&->` as a block argument followed by an arrow.
      return "&" if pair_at?(bytes, start, "&->", limit)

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
