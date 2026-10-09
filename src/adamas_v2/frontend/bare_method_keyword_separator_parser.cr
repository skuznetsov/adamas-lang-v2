module AdamasV2
  # Parses only the punctuation pair for a bare keyword-only separator. The
  # method parser retains ownership of parameter ordering and header policy.
  private class BareMethodKeywordSeparatorParser
    def initialize(@session : ParseSession)
    end

    def parse!(star : ParseToken) : {NodeRef, ParseToken}
      unless star.kind.star?
        raise ArgumentError.new("method keyword separator parser requires a star token")
      end

      @session.consume_item
      trivia_count = 0
      comma : ParseToken? = nil
      while item = @session.raw_item_at(trivia_count)
        case item
        when ParseTrivia
          trivia_count += 1
        when ParseToken
          comma = item
          break
        else
          break
        end
      end
      layout = SyntaxSourceLayout.new(@session.revision)
      unless comma && comma.kind.comma? &&
             layout.skip_horizontal_only(star.span.end_byte, comma.span.start_byte) == comma.span.start_byte
        @session.unsupported(star.span, "bare method keyword-only separator must be followed by ','")
      end

      marker = @session.append(SyntaxNodeKind::MethodKeywordSeparator, star.span)
      @session.advance_raw(trivia_count) if trivia_count > 0
      @session.consume_item
      {marker, comma}
    end
  end
end
