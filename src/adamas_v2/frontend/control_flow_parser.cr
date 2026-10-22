module AdamasV2
  # Method-local control grammar. Expression and statement recursion is passed
  # only for the duration of the current parse call.
  private class ControlFlowParser
    @session : ParseSession
    @statement_body_parser : StatementBodyParser
    @prefix_conditionals : PrefixConditionalParser
    @prefix_loops : PrefixLoopParser

    def initialize(@session : ParseSession, @prefix_conditionals : PrefixConditionalParser, @prefix_loops : PrefixLoopParser)
      @statement_body_parser = StatementBodyParser.new(@session)
    end

    def parse_statement(
      keyword : ParseToken,
      context : StatementContext,
      slot : StatementSlot,
      expressions : ExpressionContinuation,
      statements : StatementContinuation,
      postfix_conditions : ExpressionContinuation,
      if_conditions : ExpressionContinuation,
      prefix_loop_conditions : ExpressionContinuation,
    ) : NodeRef
      unless context.method_body?
        @session.unsupported(keyword.span, "method control form is outside its admitted context")
      end
      if keyword.kind.keyword?
        case keyword.value
        when "if"
          return parse_prefix_conditional(keyword, context, slot, if_conditions, statements)
        when "unless"
          return parse_prefix_conditional(keyword, context, slot, if_conditions, statements)
        when "while", "until"
          return parse_while(keyword, slot, prefix_loop_conditions, statements)
        when "return"
          return parse_return(keyword, context, expressions, postfix_conditions)
        when "break", "next"
          return parse_loop_transfer(keyword, slot, context, expressions, postfix_conditions)
        when "elsif"
          @session.unsupported(keyword.span, "elsif is outside the SourceSpan control slice")
        end
      end

      @session.unsupported(keyword.span, "method control form is outside the SourceSpan slice")
    end

    private def parse_prefix_conditional(
      keyword : ParseToken,
      context : StatementContext,
      slot : StatementSlot,
      conditions : ExpressionContinuation,
      statements : StatementContinuation,
    ) : NodeRef
      @prefix_conditionals.parse(
        keyword,
        context,
        @session.loop_transfer_statement_authorized?(slot),
        conditions,
        statements,
        context,
        StatementSlot::ControlBody,
        ->(stop_words : Array(String), body_statements : StatementContinuation, body_context : StatementContext, body_slot : StatementSlot) do
          parse_body(stop_words, body_statements, body_slot, body_context)
        end,
        -> { consume_separators }
      )
    end

    def parse_expression(
      context : StatementContext,
      statement_expression : ExpressionContinuation,
      expressions : ExpressionContinuation,
      postfix_conditions : ExpressionContinuation,
      suppress_postfix_for_root_local_assignment : Bool = false,
    ) : NodeRef
      first = @session.expression_start_item(context).as?(ParseToken)
      following = first && first.kind.class_variable? ? @session.peek_after_ignored(1).as?(ParseToken) : nil
      compound_statement = following && following.kind.in?(LexTokenKind::PlusAssign, LexTokenKind::MinusAssign, LexTokenKind::StarAssign)
      expression = statement_expression.call(context)
      finish_expression(
        expression,
        context,
        postfix_conditions,
        first,
        compound_statement,
        suppress_postfix_for_root_local_assignment
      )
    end

    private def finish_expression(
      expression : NodeRef,
      context : StatementContext,
      postfix_conditions : ExpressionContinuation,
      root_token : ParseToken?,
      compound_statement : Bool?,
      suppress_postfix_for_root_local_assignment : Bool,
    ) : NodeRef
      if compound_statement && @session.current_token.try(&.kind.keyword?) && @session.current_token.try(&.value.in?("if", "unless"))
        @session.unsupported(@session.current_token.not_nil!.span, "postfix control cannot wrap a ClassVariable OpAssign")
      end
      if @session.call_with_block?(expression)
        if keyword = @session.current_token
          if keyword.kind.keyword? && keyword.value.in?("if", "unless")
            @session.unsupported(keyword.span, "postfix control after a call-attached block is outside the SourceSpan slice")
          end
        end
      end
      if suppress_postfix_for_root_local_assignment && root_local_assignment?(expression, root_token)
        return expression
      end
      parse_postfix(expression, context, postfix_conditions)
    end

    private def root_local_assignment?(expression : NodeRef, root_token : ParseToken?) : Bool
      return false unless root_token
      node = @session.node_for(expression)
      return false unless node.kind.assign?
      target_ref = node.children.first?
      return false unless target_ref
      target = @session.node_for(target_ref)
      target.kind.var? && target.span.start_byte == root_token.span.start_byte
    end

    private def parse_return(
      keyword : ParseToken,
      context : StatementContext,
      expressions : ExpressionContinuation,
      postfix_conditions : ExpressionContinuation,
    ) : NodeRef
      @session.consume_item
      value = if return_has_value?
                expressions.call(context)
              else
                nil
              end
      finish = value ? @session.span_for(value.not_nil!).end_byte : keyword.span.end_byte
      result = @session.append(
        SyntaxNodeKind::Return,
        @session.source_span(keyword.span.start_byte, finish),
        children: value ? [value.not_nil!] : [] of NodeRef
      )
      parse_postfix(result, context, postfix_conditions)
    end

    private def return_has_value? : Bool
      item = @session.current_item
      return false unless item
      return false if item.is_a?(ParseTrivia) && item.kind.newline?
      return false if item.is_a?(ParseToken) && item.kind.semicolon?
      return false if item.is_a?(ParseToken) && item.kind.keyword? && item.value.in?("if", "unless", "else", "elsif", "end")

      true
    end

    private def parse_while(
      keyword : ParseToken,
      slot : StatementSlot,
      expressions : ExpressionContinuation,
      statements : StatementContinuation,
    ) : NodeRef
      body_slot = if slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody) &&
                     @session.loop_transfer_method_host?
                    StatementSlot::WhileBody
                  else
                    StatementSlot::ControlBody
                  end
      @prefix_loops.parse(
        keyword,
        StatementContext::MethodBody,
        StatementContext::MethodBody,
        body_slot,
        expressions,
        -> { consume_separators },
        ->(body_context : StatementContext, parsed_slot : StatementSlot) do
          @session.with_loop_transfer_body_scope do
            parse_body(["end"], statements, parsed_slot, body_context)
          end
        end
      )
    end

    private def parse_loop_transfer(
      keyword : ParseToken,
      slot : StatementSlot,
      context : StatementContext,
      expressions : ExpressionContinuation,
      postfix_conditions : ExpressionContinuation,
    ) : NodeRef
      unless @session.loop_transfer_statement_authorized?(slot)
        @session.unsupported(keyword.span, "Break/Next is outside an admitted method statement or callback body")
      end

      @session.consume_item
      reject_unrepresented_transfer_argument_shape!(keyword)
      value = if return_has_value?
                expressions.call(context)
              else
                nil
              end
      finish = value ? @session.span_for(value.not_nil!).end_byte : keyword.span.end_byte
      kind = keyword.value == "break" ? SyntaxNodeKind::Break : SyntaxNodeKind::Next
      result = @session.append(
        kind,
        @session.source_span(keyword.span.start_byte, finish),
        children: value ? [value.not_nil!] : [] of NodeRef
      )
      parse_postfix(result, context, postfix_conditions)
    end

    private def reject_unrepresented_transfer_argument_shape!(keyword : ParseToken) : Nil
      first = @session.peek_after_ignored(0).as?(ParseToken)
      return unless first

      if first.kind.left_paren?
        @session.unsupported(first.span, "parenthesized Break/Next values are outside the current SourceSpan transfer slice")
      end

      signed_integer = first.kind.integer_literal? && first.value.bytesize > 1 &&
                       first.value.byte_at(0).in?(0x2b_u8, 0x2d_u8)
      if first.span.start_byte == keyword.span.end_byte && !first.kind.semicolon?
        adjacent_span = signed_integer ? @session.source_span(first.span.start_byte, first.span.start_byte + 1) : first.span
        @session.unsupported(adjacent_span, "adjacent Break/Next payloads are outside the current transfer slice")
      end

      return unless first.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus)
      following = next_token_after(first)
      if following && following.kind.integer_literal? && following.span.start_byte > first.span.end_byte
        @session.unsupported(first.span, "whitespace after a Break/Next sign is outside the current transfer slice")
      end
    end

    private def next_token_after(token : ParseToken) : ParseToken?
      raw_offset = 0
      while item = @session.raw_item_at(raw_offset)
        if current = item.as?(ParseToken)
          if current.same_occurrence?(token)
            following_offset = raw_offset + 1
            while following = @session.raw_item_at(following_offset)
              if trivia = following.as?(ParseTrivia)
                if trivia.kind.horizontal_space? || trivia.kind.comment?
                  following_offset += 1
                  next
                end
              end
              return following.as?(ParseToken)
            end
            return nil
          end
        end
        raw_offset += 1
      end
      nil
    end

    private def parse_postfix(
      expression : NodeRef,
      context : StatementContext,
      condition_expression : ExpressionContinuation,
    ) : NodeRef
      keyword = @session.current_token
      return expression unless keyword && keyword.kind.keyword? && keyword.value.in?("if", "unless")
      if @session.node_for(expression).kind.multi_assign?
        @session.unsupported(keyword.span, "postfix control on MultiAssign is outside the admitted statement-owner slice")
      end

      @session.consume_item
      condition = condition_expression.call(context)
      expression_span = @session.span_for(expression)
      condition_span = @session.span_for(condition)
      nop = @session.append(SyntaxNodeKind::Nop, @session.source_span(condition_span.end_byte, condition_span.end_byte))
      kind = keyword.value == "unless" ? SyntaxNodeKind::Unless : SyntaxNodeKind::If
      @session.append(
        kind,
        @session.source_span(expression_span.start_byte, condition_span.end_byte),
        children: [condition, expression, nop]
      )
    end

    private def parse_body(
      stop_words : Array(String),
      statements : StatementContinuation,
      slot_override : StatementSlot? = nil,
      context : StatementContext = StatementContext::MethodBody,
    ) : Array(NodeRef)
      body_slot = slot_override || StatementSlot::ControlBody
      @statement_body_parser.parse_control_sequence(
        stop_words,
        statements,
        context,
        body_slot,
        "unexpected trivia after method control statement",
        "same-line method control body is outside the SourceSpan slice",
        "method control body form is outside the SourceSpan slice"
      ) do
        consume_separators
      end
    end

    private def consume_separators : Bool
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        case item = @session.current_item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
            separated = true
          else
            break
          end
        else
          break
        end
      end
      separated
    end
  end
end
