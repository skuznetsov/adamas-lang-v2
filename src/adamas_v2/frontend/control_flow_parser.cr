module AdamasV2
  # Method-local control grammar. Expression and statement recursion is passed
  # only for the duration of the current parse call.
  private class ControlFlowParser
    private struct IfChainArm
      getter keyword : ParseToken
      getter condition : NodeRef
      getter statements : Array(NodeRef)

      def initialize(@keyword : ParseToken, @condition : NodeRef, statements : Array(NodeRef))
        @statements = statements.dup
      end
    end

    private class CaseControlState
      property contains_case = false
      property first_semicolon : SourceSpan?
    end

    @session : ParseSession
    @case_control_states : Array(CaseControlState)

    def initialize(@session : ParseSession)
      @case_control_states = [] of CaseControlState
    end

    def note_case_statement! : Nil
      @case_control_states.each { |state| state.contains_case = true }
    end

    def parse_statement(
      keyword : ParseToken,
      context : StatementContext,
      slot : StatementSlot,
      expressions : ExpressionContinuation,
      statements : StatementContinuation,
      postfix_conditions : ExpressionContinuation,
      if_conditions : ExpressionContinuation,
      while_conditions : ExpressionContinuation,
    ) : NodeRef
      unless context.method_body?
        @session.unsupported(keyword.span, "method control form is outside its admitted context")
      end
      if keyword.value == "while" && @session.in_call_block_scope?
        @session.unsupported(keyword.span, "while is outside the method control slice inside call-block bodies")
      end

      if keyword.kind.keyword?
        case keyword.value
        when "if"
          return parse_block(keyword, slot, if_conditions, statements)
        when "unless"
          return parse_block(keyword, slot, expressions, statements)
        when "while"
          return parse_while(keyword, slot, while_conditions, statements)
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

    def parse_expression(
      context : StatementContext,
      statement_expression : ExpressionContinuation,
      expressions : ExpressionContinuation,
      postfix_conditions : ExpressionContinuation,
    ) : NodeRef
      first = @session.expression_start_item(context).as?(ParseToken)
      following = first && first.kind.class_variable? ? @session.peek_after_ignored(1).as?(ParseToken) : nil
      compound_statement = following && following.kind.in?(LexTokenKind::PlusAssign, LexTokenKind::MinusAssign, LexTokenKind::StarAssign)
      expression = statement_expression.call(context)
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
      parse_postfix(expression, context, postfix_conditions)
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

    private def parse_block(
      keyword : ParseToken,
      slot : StatementSlot,
      condition_expression : ExpressionContinuation,
      statements : StatementContinuation,
    ) : NodeRef
      if keyword.value == "if"
        return parse_if_chain_block(keyword, slot, condition_expression, statements)
      end

      @session.consume_item
      @session.with_nesting(keyword.span, keyword.value) do
        case_state = case_control_slot?(slot) ? CaseControlState.new : nil
        @case_control_states << case_state.not_nil! if case_state
        begin
          condition = condition_expression.call(StatementContext::MethodBody)
          unless consume_separators(case_state)
            item = @session.current_item
            @session.unsupported(item ? item.span : @session.eof_span, "single-line #{keyword.value} bodies are outside the SourceSpan slice")
          end

          then_statements = @session.with_loop_transfer_body_scope do
            parse_body(["else", "elsif", "end"], statements, case_state)
          end
          if control_keyword?("elsif")
            @session.unsupported(@session.current_token.not_nil!.span, "elsif is outside the SourceSpan control slice")
          end

          else_token = @session.current_token if control_keyword?("else")
          else_statements = [] of NodeRef
          if else_token
            unless keyword.value.in?("if", "unless")
              @session.unsupported(else_token.not_nil!.span, "explicit else is outside the admitted block control slice")
            end
            @session.consume_item
            unless consume_separators(case_state)
              item = @session.current_item
              @session.unsupported(item ? item.span : @session.eof_span, "else must be followed by a control separator")
            end
            else_statements = @session.with_loop_transfer_body_scope do
              parse_body(["end"], statements, case_state, StatementSlot::ControlBody)
            end
            if else_statements.empty?
              @session.unsupported(else_token.not_nil!.span, "explicit else body must be nonempty")
            end
          end

          ending = consume_end!(keyword.value)
          if case_state && case_state.contains_case
            if semicolon = case_state.first_semicolon
              @session.unsupported(semicolon, "semicolon-separated Case control bodies are outside the SourceSpan slice")
            end
          end
          then_anchor = else_token.try(&.span.start_byte) || ending.span.start_byte
          then_body = body_node(then_statements, then_anchor)
          else_body = if else_statements.empty?
                        body_node([] of NodeRef, ending.span.start_byte)
                      else
                        body_node(else_statements, ending.span.start_byte)
                      end
          kind = keyword.value == "unless" ? SyntaxNodeKind::Unless : SyntaxNodeKind::If
          @session.append(
            kind,
            @session.source_span(keyword.span.start_byte, ending.span.end_byte),
            children: [condition, then_body, else_body],
            end_span: ending.span
          )
        ensure
          @case_control_states.pop if case_state
        end
      end
    end

    private def parse_if_chain_block(
      keyword : ParseToken,
      slot : StatementSlot,
      condition_expression : ExpressionContinuation,
      statements : StatementContinuation,
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(keyword.span, "if") do
        case_state = case_control_slot?(slot) ? CaseControlState.new : nil
        @case_control_states << case_state.not_nil! if case_state
        begin
          arms = [] of IfChainArm
          current_keyword = keyword
          loop do
            condition = condition_expression.call(StatementContext::MethodBody)
            unless consume_separators(case_state)
              item = @session.current_item
              @session.unsupported(item ? item.span : @session.eof_span, "single-line if bodies are outside the SourceSpan slice")
            end

            arm_statements = @session.with_loop_transfer_body_scope do
              parse_body(["else", "elsif", "end"], statements, case_state)
            end
            arms << IfChainArm.new(current_keyword, condition, arm_statements)

            break unless control_keyword?("elsif")

            marker = @session.current_token
            unless marker && marker.kind.keyword? && marker.value == "elsif"
              @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected elsif marker")
            end
            @session.consume_item
            current_keyword = marker.not_nil!
          end

          else_token = @session.current_token if control_keyword?("else")
          else_statements = [] of NodeRef
          if else_token
            @session.consume_item
            unless consume_separators(case_state)
              item = @session.current_item
              @session.unsupported(item ? item.span : @session.eof_span, "else must be followed by a control separator")
            end
            else_statements = @session.with_loop_transfer_body_scope do
              parse_body(["end"], statements, case_state, StatementSlot::ControlBody)
            end
            if else_statements.empty?
              @session.unsupported(else_token.not_nil!.span, "explicit else body must be nonempty")
            end
          end

          ending = consume_end!("if")
          if case_state && case_state.contains_case
            if semicolon = case_state.first_semicolon
              @session.unsupported(semicolon, "semicolon-separated Case control bodies are outside the SourceSpan slice")
            end
          end

          terminal_else = if else_statements.empty?
                            body_node([] of NodeRef, ending.span.start_byte)
                          else
                            body_node(else_statements, ending.span.start_byte)
                          end
          next_if = nil.as(NodeRef?)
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
            branch = next_if || terminal_else
            next_if = @session.append(
              SyntaxNodeKind::If,
              @session.source_span(arm.keyword.span.start_byte, ending.span.end_byte),
              children: [arm.condition, then_body, branch],
              end_span: ending.span
            )
          end
          next_if.not_nil!
        ensure
          @case_control_states.pop if case_state
        end
      end
    end

    private def parse_while(
      keyword : ParseToken,
      slot : StatementSlot,
      expressions : ExpressionContinuation,
      statements : StatementContinuation,
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(keyword.span, "while") do
        condition = expressions.call(StatementContext::MethodBody)
        unless consume_separators
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "while condition must be followed by a control separator")
        end

        body_slot = if slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody) &&
                       @session.loop_transfer_method_host?
                      StatementSlot::WhileBody
                    else
                      StatementSlot::ControlBody
                    end
        body = begin
          @session.with_loop_transfer_body_scope do
            parse_body(["end"], statements, nil, body_slot)
          end
        end
        ending = consume_end!("while")
        complete_span = @session.source_span(keyword.span.start_byte, ending.span.end_byte)
        if body.empty?
          @session.unsupported(complete_span, "empty while bodies are outside the method control slice")
        end

        body_ref = body_node(body, ending.span.start_byte)
        @session.append(
          SyntaxNodeKind::While,
          complete_span,
          children: [condition, body_ref]
        )
      end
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

      if @session.contains_receiver_shorthand_marker?(expression)
        @session.unsupported(keyword.span, "postfix control around receiver shorthand is outside the method expression slice")
      end

      @session.consume_item
      condition = @session.with_receiver_shorthand_suppressed { condition_expression.call(context) }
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
      case_state : CaseControlState?,
      slot_override : StatementSlot? = nil,
    ) : Array(NodeRef)
      result = [] of NodeRef
      loop do
        item = @session.current_item
        break unless item
        if token = item.as?(ParseToken)
          break if token.kind.keyword? && stop_words.includes?(token.value)
          if token.kind.keyword? && token.value.in?("then", "else", "elsif", "end")
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
          end
        end

        body_slot = slot_override || (case_state ? StatementSlot::CaseControlThenBody : StatementSlot::ControlBody)
        result << statements.call(StatementContext::MethodBody, body_slot)
        @session.skip_horizontal_and_comments
        case item = @session.current_item
        when nil
          break
        when ParseTrivia
          if item.kind.newline?
            consume_separators(case_state)
          else
            @session.unsupported(item.span, "unexpected trivia after method control statement")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_separators(case_state)
          elsif item.kind.keyword? && stop_words.includes?(item.value)
            break
          elsif item.kind.keyword? && item.value.in?("else", "elsif", "end", "then")
            @session.reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
          else
            @session.unsupported(item.span, "same-line method control body is outside the SourceSpan slice")
          end
        else
          @session.unsupported(item.span, "method control body form is outside the SourceSpan slice")
        end
      end
      result
    end

    private def consume_separators(case_state : CaseControlState? = nil) : Bool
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
            case_state.try { |state| state.first_semicolon ||= item.span }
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

    private def case_control_slot?(slot : StatementSlot) : Bool
      slot.in?(StatementSlot::DirectMethodBody, StatementSlot::CaseArmBody, StatementSlot::CaseControlThenBody)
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
