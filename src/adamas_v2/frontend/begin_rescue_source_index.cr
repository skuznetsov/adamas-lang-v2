require "set"

module AdamasV2
  # Shared exception-handler facts projected from the named-call source index.
  # Keyword discovery remains in the common framed scanner; these facts retain
  # code-scope identity so every delimiter in one handler can be authenticated
  # against the same independently scanned body.
  private class ExceptionHandlerSourceIndex
    @begin_keyword_spans : Array(SourceSpan)?
    @keyword_spans : Hash(String, Array(SourceSpan)?)
    @keyword_facts : Hash(String, Array(NamedCallArgumentsScopedKeywordFact)?)
    @named_call_spans : Set(Tuple(Int64, Int64))
    @named_call_source_index : NamedCallArgumentsSourceIndex

    def initialize(@revision : SourceRevision)
      initialize(@revision, NamedCallArgumentsSourceIndex.new(@revision))
    end

    def initialize(@revision : SourceRevision, @named_call_source_index : NamedCallArgumentsSourceIndex)
      @keyword_spans = {} of String => Array(SourceSpan)?
      @keyword_facts = {} of String => Array(NamedCallArgumentsScopedKeywordFact)?
      {"begin", "def", "else", "end", "ensure", "rescue", "return", "unless", "yield"}.each do |keyword|
        spans = @named_call_source_index.keyword_spans(keyword)
        @keyword_spans[keyword] = spans.try(&.dup)
        facts = @named_call_source_index.keyword_facts(keyword)
        @keyword_facts[keyword] = facts.try(&.dup)
      end
      spans = @keyword_spans["begin"]?
      @begin_keyword_spans = spans.try(&.dup)
      @named_call_spans = Set(Tuple(Int64, Int64)).new
      @named_call_source_index.occurrences.each do |occurrence|
        span = occurrence.call_span
        @named_call_spans << {span.start_byte, span.end_byte}
      end
    end

    # Nil means the source lexer could not prove complete keyword coverage.
    # Callers must fail closed instead of treating it as an empty Begin set.
    def begin_keyword_spans : Array(SourceSpan)?
      @begin_keyword_spans.try(&.dup)
    end

    def keyword_spans(spelling : String) : Array(SourceSpan)?
      spans = @keyword_spans[spelling]?
      return nil unless spans
      spans.try(&.dup)
    end

    def keyword_facts(spelling : String) : Array(NamedCallArgumentsScopedKeywordFact)?
      facts = @keyword_facts[spelling]?
      return nil unless facts
      facts.try(&.dup)
    end

    def includes_begin_token?(span : SourceSpan) : Bool
      spans = @begin_keyword_spans
      !!(spans && spans.any? { |candidate| same_span?(candidate, span) })
    end

    def keyword_at?(span : SourceSpan, spelling : String) : Bool
      spans = keyword_spans(spelling)
      !!(spans && spans.any? { |candidate| same_span?(candidate, span) })
    end

    def keyword_fact_at?(span : SourceSpan, spelling : String) : NamedCallArgumentsScopedKeywordFact?
      @named_call_source_index.keyword_fact_at?(span, spelling)
    end

    def same_code_scope?(
      left : SourceSpan,
      left_spelling : String,
      right : SourceSpan,
      right_spelling : String,
    ) : Bool
      left_fact = keyword_fact_at?(left, left_spelling)
      return false unless left_fact
      right_fact = keyword_fact_at?(right, right_spelling)
      !!(right_fact && left_fact.code_scope_id == right_fact.code_scope_id)
    end

    def source_inventory_complete? : Bool
      !@begin_keyword_spans.nil? && {"def", "else", "end", "ensure", "rescue", "return", "unless", "yield"}.all? do |keyword|
        spans = @keyword_spans[keyword]?
        facts = @keyword_facts[keyword]?
        spans && !spans.nil? && facts && !facts.nil?
      end
    end

    def has_named_call?(span : SourceSpan) : Bool
      @named_call_spans.includes?({span.start_byte, span.end_byte})
    end

    def call_at(span : SourceSpan) : NamedCallArgumentsCallFact?
      @named_call_source_index.call_at(span.start_byte, span.end_byte)
    end

    def do_block_owns_body_span?(block_span : SourceSpan, body_span : SourceSpan) : Bool
      @named_call_source_index.do_block_owns_body_span?(block_span, body_span)
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end
end
