module AdamasV2
  # Parses the zero-argument Yield statement admitted by the bounded nominal
  # method-body slice. Yield does not declare or bind a local name.
  private class YieldStatementParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(keyword : ParseToken) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "yield"
        @session.unsupported(keyword.span, "yield requires its source keyword")
      end

      @session.consume_item
      @session.append(SyntaxNodeKind::Yield, keyword.span)
    end
  end
end
