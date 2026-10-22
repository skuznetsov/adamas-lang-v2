require "set"

module AdamasV2
  # Immutable source facts used to authenticate the bounded Begin/rescue
  # syntax family. Keyword discovery is delegated to the shared lexical-scope
  # inventory exposed by the named-call index: root code and each interpolation
  # body are scanned as separate code scopes, with literal text and comments
  # remaining opaque. This class does not introduce another lexer or flatten
  # control-flow state across scopes.
  private class BeginRescueSourceIndex
    @begin_keyword_spans : Array(SourceSpan)?
    @keyword_spans : Hash(String, Array(SourceSpan)?)
    @named_call_spans : Set(Tuple(Int64, Int64))
    @named_call_source_index : NamedCallArgumentsSourceIndex

    def initialize(@revision : SourceRevision)
      initialize(@revision, NamedCallArgumentsSourceIndex.new(@revision))
    end

    def initialize(@revision : SourceRevision, @named_call_source_index : NamedCallArgumentsSourceIndex)
      @keyword_spans = {} of String => Array(SourceSpan)?
      {"begin", "def", "end", "ensure", "rescue", "return", "unless", "yield"}.each do |keyword|
        spans = @named_call_source_index.keyword_spans(keyword)
        @keyword_spans[keyword] = spans.try(&.dup)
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

    def includes_begin_token?(span : SourceSpan) : Bool
      spans = @begin_keyword_spans
      !!(spans && spans.any? { |candidate| same_span?(candidate, span) })
    end

    def keyword_at?(span : SourceSpan, spelling : String) : Bool
      spans = keyword_spans(spelling)
      !!(spans && spans.any? { |candidate| same_span?(candidate, span) })
    end

    def source_inventory_complete? : Bool
      !@begin_keyword_spans.nil? && {"def", "end", "ensure", "rescue", "return", "unless", "yield"}.all? do |keyword|
        spans = @keyword_spans[keyword]?
        spans && !spans.nil?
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
