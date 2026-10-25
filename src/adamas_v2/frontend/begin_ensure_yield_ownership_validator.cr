module AdamasV2
  # Pairs every Yield expression with one exact code-scope source keyword.
  # Callable and control-flow legality belongs to later semantic consumers;
  # syntax ownership here authenticates only the source occurrence.
  private class YieldOwnershipValidator
    SOURCE_REFUSAL = "Yield source occurrence is outside the represented syntax slice"

    @nodes : Array(SyntaxNode)
    @source_index : ExceptionHandlerSourceIndex
    @layout : SyntaxSourceLayout
    @first_unadmitted_span : SourceSpan?

    def initialize(
      revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      root : NodeRef,
      @source_index : ExceptionHandlerSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(revision, @nodes)
      @first_unadmitted_span = nil
      pair_source_occurrences(root)
    end

    def first_unadmitted_span? : SourceSpan?
      @first_unadmitted_span
    end

    def validate_ownership! : Nil
      if span = @first_unadmitted_span
        raise ArgumentError.new("#{SOURCE_REFUSAL}: #{span}")
      end
    end

    private def pair_source_occurrences(root : NodeRef) : Nil
      unless @source_index.source_inventory_complete?
        mark_unadmitted(@nodes[root.index.to_i32]?.try(&.span))
        return
      end

      source_spans = @source_index.keyword_spans("yield")
      unless source_spans
        mark_unadmitted(@nodes[root.index.to_i32]?.try(&.span))
        return
      end
      source = source_spans

      yield_nodes = @nodes.select(&.kind.yield?)
      source_counts = counts(source)
      node_spans = yield_nodes.map { |node| node.header_span || node.span }
      node_counts = counts(node_spans)

      source.each do |span|
        key = span_key(span)
        unless source_counts[key] == 1 && node_counts[key]? == 1 && @layout.keyword_span_matches?(span, "yield")
          mark_unadmitted(span)
        end
      end
      node_spans.each do |span|
        key = span_key(span)
        unless source_counts[key]? == 1 && node_counts[key] == 1 && @layout.keyword_span_matches?(span, "yield")
          mark_unadmitted(span)
        end
      end
    end

    private def counts(spans : Array(SourceSpan)) : Hash(Tuple(Int64, Int64), Int32)
      result = Hash(Tuple(Int64, Int64), Int32).new(0)
      spans.each do |span|
        key = span_key(span)
        result[key] = result[key] + 1
      end
      result
    end

    private def span_key(span : SourceSpan) : Tuple(Int64, Int64)
      {span.start_byte, span.end_byte}
    end

    private def mark_unadmitted(span : SourceSpan?) : Nil
      @first_unadmitted_span ||= span
    end
  end
end
