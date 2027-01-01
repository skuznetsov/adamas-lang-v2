module AdamasV2
  # Parsed bracket syntax shared by read and write publication. This value is
  # deliberately not a syntax node: callers decide the operation before they
  # append anything to the public arena.
  private struct ParsedIndexAccess
    getter receiver : NodeRef
    getter arguments : Array(NodeRef)
    getter opening_span : SourceSpan
    getter closing_span : SourceSpan
    getter safe_suffix_span : SourceSpan?
    getter span : SourceSpan

    def initialize(
      @receiver : NodeRef,
      @arguments : Array(NodeRef),
      @opening_span : SourceSpan,
      @closing_span : SourceSpan,
      @safe_suffix_span : SourceSpan?,
      @span : SourceSpan,
    )
    end

    def safe? : Bool
      !@safe_suffix_span.nil?
    end

    def name : String
      safe? ? "[]?" : "[]"
    end

    def name_span(revision : SourceRevision) : SourceSpan
      SourceSpan.new(revision, @opening_span.start_byte, @opening_span.start_byte)
    end
  end

  # Consumes one receiver[index, ...] or receiver[index, ...]? access without publishing
  # an operation node. The caller selects read versus write only after this
  # complete, source-owned bracket result is available.
  private class IndexAccessParser
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse_after(
      receiver : NodeRef,
      yield_before_multiplicative : Bool = false,
      shorthand_dot_span : SourceSpan? = nil,
      &parse_index : -> NodeRef
    ) : ParsedIndexAccess?
      opening = @session.current_token
      return nil unless opening && opening.kind.left_bracket?

      receiver_span = @session.span_for(receiver)
      if dot_span = shorthand_dot_span
        receiver_node = @session.node_for(receiver)
        unless receiver_node.kind.implicit_block_receiver? &&
               dot_span.start_byte == receiver_span.start_byte &&
               dot_span.end_byte == receiver_span.end_byte + 1 &&
               @layout.valid_shorthand_index_dot_corridor?(receiver_span, opening.span.start_byte)
          @session.unsupported(opening.span, "shorthand index opener must follow its authored dot on the same line")
        end
      elsif receiver_span.end_byte != opening.span.start_byte
        @session.unsupported(opening.span, "index opener must immediately follow its receiver")
      end

      @session.consume_item
      @session.with_nesting(opening.span, "index read") do
        advance_syntax_trivia
        arguments = [] of NodeRef

        unless @session.current_token.try(&.kind.right_bracket?)
          loop do
            if token = @session.current_token
              if token.kind.comma? || token.kind.right_bracket?
                @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an index argument")
              end
            elsif @session.current_item.nil?
              @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an index argument")
            end

            argument = yield
            if @session.empty_typed_hash_expression?(argument)
              @session.unsupported(@session.span_for(argument), "empty typed hash cannot be an index expression")
            end
            arguments << argument

            # A separator must be on the same logical line as its preceding
            # argument. Newlines may still lead to the closing bracket.
            @session.skip_horizontal_and_comments
            if trivia = @session.current_item.as?(ParseTrivia)
              if trivia.kind.newline?
                advance_syntax_trivia
                break if @session.current_token.try(&.kind.right_bracket?)
                item = @session.current_item
                @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ']' after multiline index argument")
              end
            end

            delimiter = @session.current_token
            if delimiter && delimiter.kind.comma?
              @session.consume_item
              advance_syntax_trivia
              if @session.current_token.try(&.kind.right_bracket?)
                break
              end
              if token = @session.current_token
                if token.kind.comma?
                  @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an index argument after ','")
                end
              elsif @session.current_item.nil?
                @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an index argument after ','")
              end
              next
            end

            break if delimiter && delimiter.kind.right_bracket?

            item = @session.current_item
            if item && quoted_label?(argument, item)
              @session.unsupported(@session.span_for(argument), "named index arguments are outside the index access slice")
            end
            @session.refuse_further_argument!(item)
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ']' after index argument")
          end
        end

        closing = @session.current_token
        unless closing && closing.kind.right_bracket?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ']' after index arguments")
        end
        @session.consume_item

        yield_to_multiplicative = yield_before_multiplicative &&
                                  @session.multiplicative_operator_source_candidate_after?(closing.not_nil!.span.end_byte)
        suffix = yield_to_multiplicative ? nil : @session.current_token
        safe = suffix.try { |token| token.kind.question? && token.span.start_byte == closing.not_nil!.span.end_byte } == true
        # Pin lexes contiguous []? as a single operator, not empty safe brackets.
        # Require whitespace or another separator between the bracket tokens.
        if safe && arguments.empty? && opening.span.end_byte == closing.not_nil!.span.start_byte &&
           !@session.node_for(receiver).kind.implicit_block_receiver?
          @session.reject(suffix.not_nil!.span, ParseIssueCode::UnexpectedToken, "unexpected compact '[]?'")
        end
        safe_suffix_span = if safe
                             @session.consume_item.as(ParseToken).span
                           else
                             nil
                           end
        finish = safe_suffix_span.try(&.end_byte) || closing.not_nil!.span.end_byte
        access_span = @session.source_span(receiver_span.start_byte, finish)

        ParsedIndexAccess.new(
          receiver,
          arguments,
          opening.span,
          closing.not_nil!.span,
          safe_suffix_span,
          access_span
        )
      end
    end

    # A string followed by ':' is a label, as in `a["by": 2]`.
    private def quoted_label?(argument : NodeRef, following : ParseEvent) : Bool
      node = @session.node_for(argument)
      (node.kind.string_literal? || node.kind.interpolated_string?) &&
        @session.revision.byte_at(following.span.start_byte) == ':'.ord.to_u8
    end

    private def advance_syntax_trivia : Nil
      count = 0
      while item = @session.raw_item_at(count)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
        count += 1
      end
      @session.advance_raw(count) if count > 0
    end
  end
end
