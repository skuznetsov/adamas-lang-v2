module AdamasV2
  # One source grammar for block-prefix if/unless expressions. Callers supply
  # the expression and statement continuations for their actual parse context;
  # this parser does not infer owner permission from that context.
  private class PrefixConditionalParser
    private struct Arm
      getter keyword : ParseToken
      getter condition : NodeRef
      getter statements : Array(NodeRef)

      def initialize(@keyword : ParseToken, @condition : NodeRef, statements : Array(NodeRef))
        @statements = statements.dup
      end
    end

    @session : ParseSession
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      loop_transfer_body_authorized : Bool,
      condition_expression : ExpressionContinuation,
      statements : StatementContinuation,
      body_context : StatementContext,
      body_slot : StatementSlot,
      body_parser : Proc(Array(String), StatementContinuation, StatementContext, StatementSlot, Array(NodeRef)),
      consume_separators : Proc(Bool),
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value.in?("if", "unless")
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "expected if or unless")
      end

      @session.consume_item
      @session.with_nesting(keyword.span, keyword.value) do
        if_grammar = keyword.value == "if"
        arms = [] of Arm
        current_keyword = keyword

        loop do
          @transfer_entry_guard.reject_leading_transfer!(context, "condition")
          condition = condition_expression.call(context)
          unless consume_separators.call
            item = @session.current_item
            @session.unsupported(
              item ? item.span : @session.eof_span,
              "single-line #{keyword.value} bodies are outside the SourceSpan slice"
            )
          end

          arm_statements = parse_arm_body(
            ["elsif", "else", "end"],
            statements,
            body_context,
            body_slot,
            body_parser,
            loop_transfer_body_authorized
          )
          arms << Arm.new(current_keyword, condition, arm_statements)

          break unless control_keyword?("elsif")
          unless if_grammar
            @session.unsupported(
              @session.current_token.not_nil!.span,
              "elsif is outside the Unless control slice"
            )
          end

          marker = @session.current_token
          unless marker && marker.kind.keyword? && marker.value == "elsif"
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected elsif marker")
          end
          @session.consume_item
          current_keyword = marker.not_nil!
        end

        else_token : ParseToken? = nil
        else_statements = [] of NodeRef
        if control_keyword?("else")
          else_token = @session.current_token
          @session.consume_item
          # ELSE may be followed by an expression token or directly by END.
          # Consume any optional separators, then let the ordinary arm parser
          # decide whether a body expression or an empty arm follows.
          consume_separators.call
          else_statements = parse_arm_body(
            ["end"],
            statements,
            body_context,
            body_slot,
            body_parser,
            loop_transfer_body_authorized
          )
        end

        ending = consume_end!(keyword.value)
        next_body = body_node(else_statements, ending.span.start_byte)
        (arms.size - 1).downto(0) do |index|
          arm = arms[index]
          branch_start = if next_arm = arms[index + 1]?
                           next_arm.keyword.span.start_byte
                         elsif else_token
                           else_token.not_nil!.span.start_byte
                         else
                           ending.span.start_byte
                         end
          then_body = body_node(arm.statements, branch_start)
          kind = arm.keyword.value == "unless" ? SyntaxNodeKind::Unless : SyntaxNodeKind::If
          next_body = @session.append(
            kind,
            @session.source_span(arm.keyword.span.start_byte, ending.span.end_byte),
            children: [arm.condition, then_body, next_body],
            end_span: ending.span
          )
        end
        next_body
      end
    end

    private def parse_arm_body(
      stop_words : Array(String),
      statements : StatementContinuation,
      context : StatementContext,
      slot : StatementSlot,
      body_parser : Proc(Array(String), StatementContinuation, StatementContext, StatementSlot, Array(NodeRef)),
      loop_transfer_body_authorized : Bool,
    ) : Array(NodeRef)
      if loop_transfer_body_authorized
        @session.with_loop_transfer_body_scope do
          body_parser.call(stop_words, statements, context, slot)
        end
      else
        body_parser.call(stop_words, statements, context, slot)
      end
    end

    private def body_node(statements : Array(NodeRef), empty_anchor : Int64) : NodeRef
      return statements.first if statements.size == 1
      if statements.size > 1
        first_span = @session.span_for(statements.first)
        last_span = @session.span_for(statements.last)
        return @session.append(
          SyntaxNodeKind::Expressions,
          @session.source_span(first_span.start_byte, last_span.end_byte),
          children: statements
        )
      end
      @session.append(SyntaxNodeKind::Nop, @session.source_span(empty_anchor, empty_anchor))
    end

    private def consume_end!(construct : String) : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end

    private def control_keyword?(word : String) : Bool
      token = @session.current_token
      !!(token && token.kind.keyword? && token.value == word)
    end
  end
end
