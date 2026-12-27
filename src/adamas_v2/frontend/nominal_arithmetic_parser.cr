module AdamasV2
  # Shared arithmetic precedence for nominal expression slots. Atoms remain
  # owned by ExpressionParser; the carrier lets a plain assignment target
  # pass through these tiers without publishing an IndexRead prematurely.
  private class NominalArithmeticParser
    @session : ParseSession
    @parse_atom_with_postfix : Proc(StatementContext, ExpressionParseContext, ExpressionValue)
    @parse_receiver_postfix : Proc(NodeRef, StatementContext, ExpressionParseContext, NodeRef)
    @materialize : Proc(ExpressionValue, ExpressionParseContext, NodeRef)
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(
      @session : ParseSession,
      @parse_atom_with_postfix : Proc(StatementContext, ExpressionParseContext, ExpressionValue),
      @parse_receiver_postfix : Proc(NodeRef, StatementContext, ExpressionParseContext, NodeRef),
      @materialize : Proc(ExpressionValue, ExpressionParseContext, NodeRef),
    )
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      parse_sum(context, expression_context, not_operand_finisher)
    end

    private def parse_sum(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_product(context, expression_context, not_operand_finisher)
      loop do
        operator = @session.current_token
        break unless operator

        if operator.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus, LexTokenKind::WrappingPlus, LexTokenKind::WrappingMinus)
          @session.consume_item
          skip_operator_continuation_trivia!(context)
          ensure_operand_after!(operator, context)
          left = @materialize.call(expression, expression_context)
          @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
          right = @materialize.call(parse_product(context, expression_context), expression_context)
          left_span = @session.span_for(left)
          right_span = @session.span_for(right)
          if operator.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus) &&
             @session.unparenthesized_command_call?(left) && left_span.end_byte < operator.span.start_byte &&
             operator.span.end_byte == right_span.start_byte
            @session.unsupported(operator.span, "signed argument call syntax is outside the method expression slice")
          end
          expression = ExpressionValue.node(append_operator_call(operator.value, operator.span, left, right))
          # A lexed signed number follows Pin's distinct signed-number branch;
          # unlike explicit `+`/`-` operators, that branch does not check a
          # direct Break/Next left operand. TokenCursor already stops at newline.
        elsif signed_numeric_token?(operator)
          sign = operator.value.byte_slice(0, 1)
          sign_span = @session.source_span(operator.span.start_byte, operator.span.start_byte + 1)
          left = @materialize.call(expression, expression_context)
          left_span = @session.span_for(left)
          if @session.unparenthesized_command_call?(left) && left_span.end_byte < operator.span.start_byte
            @session.unsupported(sign_span, "signed argument call syntax is outside the method expression slice")
          end

          @session.consume_item
          right = if operator.kind == LexTokenKind::FloatLiteral
                    unsigned_signed_float(operator)
                  else
                    unsigned_signed_integer(operator)
                  end
          right = @session.with_scan_decision(LexScanDecision::IndexRead) do
            @parse_receiver_postfix.call(right, context, expression_context)
          end
          right = @materialize.call(parse_product_tail(ExpressionValue.node(right), context, expression_context), expression_context)
          expression = ExpressionValue.node(append_operator_call(sign, sign_span, left, right))
        else
          break
        end
      end
      expression
    end

    private def parse_product(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      parse_product_tail(parse_unary_or_atom(context, expression_context, not_operand_finisher), context, expression_context)
    end

    private def parse_product_tail(initial : ExpressionValue, context : StatementContext, expression_context : ExpressionParseContext) : ExpressionValue
      expression = initial
      loop do
        operator = if @session.multiplicative_operator_candidate_after?(
                        expression.span(@session).end_byte,
                        expression.materialized_ref
                      ) do
                        @materialize.call(expression, expression_context)
                      end
                     @session.with_multiplicative_tokens do
                       token = @session.current_token
                       unless token && token.kind.in?(LexTokenKind::Division, LexTokenKind::FloorDivision, LexTokenKind::Modulo)
                         @session.unsupported(expression.span(@session), "expected a scoped multiplicative operator token")
                       end
                       @session.consume_item.as(ParseToken)
                     end
                   else
                     token = @session.current_token
                     break unless token && token.kind.in?(LexTokenKind::Star, LexTokenKind::WrappingStar)

                     @session.consume_item.as(ParseToken)
                   end

        skip_operator_continuation_trivia!(context)
        ensure_operand_after!(operator, context)
        left = @materialize.call(expression, expression_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
        right = @materialize.call(parse_unary_or_atom(context, expression_context), expression_context)
        if operator.kind.star?
          left_span = @session.span_for(left)
          right_span = @session.span_for(right)
          splat_call_receiver = @session.unparenthesized_command_call?(left) || @session.local_variable?(left)
          if splat_call_receiver && !@session.parenthesized_expression?(left) &&
             left_span.end_byte < operator.span.start_byte && operator.span.end_byte == right_span.start_byte
            @session.unsupported(operator.span, "splat argument call syntax is outside the method expression slice")
          end
        end
        expression = ExpressionValue.node(append_operator_call(operator.value, operator.span, left, right))
      end
      expression
    end

    private def parse_unary_or_atom(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
      finish_atom_for_not : Bool = false,
    ) : ExpressionValue
      if operator = @session.expression_start_token(context)
        if operator.kind.bang?
          return parse_not(operator, context, expression_context, not_operand_finisher)
        end
        if operator.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus, LexTokenKind::Tilde, LexTokenKind::WrappingMinus)
          return parse_unary(operator, context, expression_context)
        end
        if @session.language_profile.experimental_adamas? && operator.kind.identifier? && operator.value == "try"
          return parse_try(operator, context, expression_context)
        end
      end
      atom = @parse_atom_with_postfix.call(context, expression_context)
      if finish_atom_for_not && not_operand_finisher
        ExpressionValue.node(not_operand_finisher.call(@materialize.call(atom, expression_context), expression_context))
      else
        atom
      end
    end

    private def parse_try(prefix : ParseToken, context : StatementContext, expression_context : ExpressionParseContext) : ExpressionValue
      @session.with_nesting(prefix.span, "try operand") do
        @session.consume_item
        @session.skip_horizontal_space
        item = @session.raw_item_at(0)
        if item.nil? || item.is_a?(ParseTrivia)
          @session.reject(item.try(&.span) || @session.eof_span, ParseIssueCode::ExpectedExpression, "expected a try operand on the same line")
        end
        ensure_operand_after!(prefix, context)
        @transfer_entry_guard.reject_leading_transfer!(context, "try operand")
        operand = @materialize.call(parse_unary_or_atom(context, expression_context), expression_context)
        operand_span = @session.span_for(operand)
        if item.is_a?(ParseToken) && item.kind.left_paren? && !@session.parenthesized_expression?(operand)
          @session.reject(operand_span, ParseIssueCode::UnexpectedToken,
            "group the full try operand or the try result before member access or indexing")
        end
        ExpressionValue.node(@session.append(
          SyntaxNodeKind::TryPropagation,
          @session.source_span(prefix.span.start_byte, operand_span.end_byte),
          children: [operand]
        ))
      end
    end

    private def parse_not(
      operator : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher?,
    ) : ExpressionValue
      @session.with_nesting(operator.span, "unary not") do
        @session.consume_item
        skip_not_operand_gap(context)
        ensure_not_operand_after!(operator, context)
        @transfer_entry_guard.reject_leading_transfer!(context, "unary operand")
        operand_value = parse_unary_or_atom(context, expression_context, not_operand_finisher, true)
        operand = @materialize.call(operand_value, expression_context)
        operand_span = @session.span_for(operand)
        ExpressionValue.node(@session.append(
          SyntaxNodeKind::Not,
          @session.source_span(operator.span.start_byte, operand_span.end_byte),
          children: [operand]
        ))
      end
    end

    private def skip_not_operand_gap(context : StatementContext) : Nil
      loop do
        item = @session.expression_start_item(context)
        break unless item
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.newline? || trivia.kind.comment?
            @session.consume_item
            next
          end
        end
        break
      end
    end

    private def ensure_not_operand_after!(operator : ParseToken, context : StatementContext) : Nil
      if item = @session.expression_start_item(context)
        if token = item.as?(ParseToken)
          if token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen, LexTokenKind::Semicolon,
               LexTokenKind::Or, LexTokenKind::And, LexTokenKind::Pipe, LexTokenKind::BitwiseXor,
               LexTokenKind::BitwiseAnd, LexTokenKind::WrappingPlus, LexTokenKind::WrappingMinus,
               LexTokenKind::WrappingStar, LexTokenKind::ShiftLeft, LexTokenKind::ShiftRight,
               LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::Less,
               LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
          end
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
      end
    end

    # Pin permits continuation trivia after an explicit operator.
    # Semicolons remain statement separators and are deliberately not consumed.
    private def skip_operator_continuation_trivia!(context : StatementContext) : Nil
      loop do
        item = @session.expression_start_item(context)
        break unless item
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.newline? || trivia.kind.comment?
            @session.consume_item
            next
          end
        end
        break
      end
    end

    private def parse_unary(operator : ParseToken, context : StatementContext, expression_context : ExpressionParseContext) : ExpressionValue
      @session.with_nesting(operator.span, "unary") do
        @session.consume_item
        skip_operator_continuation_trivia!(context)
        ensure_operand_after!(operator, context)
        @transfer_entry_guard.reject_leading_transfer!(context, "unary operand")
        operand = @materialize.call(parse_unary_or_atom(context, expression_context), expression_context)
        if @session.contains_receiver_shorthand_marker?(operand)
          @session.unsupported(operator.span, "unary operators with receiver shorthand are outside the method expression slice")
        end
        operand_span = @session.span_for(operand)
        ExpressionValue.node(@session.append(
          SyntaxNodeKind::Call,
          @session.source_span(operator.span.start_byte, operand_span.end_byte),
          name: operator.value,
          children: [operand],
          call_form: CallForm::Operator
        ))
      end
    end

    private def append_operator_call(operator : String, operator_span : SourceSpan, left : NodeRef, right : NodeRef) : NodeRef
      left_span = @session.span_for(left)
      right_span = @session.span_for(right)
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(left_span.start_byte, right_span.end_byte),
        name: operator,
        children: [left, right],
        call_form: CallForm::Operator,
        name_span: operator_span
      )
    end

    private def signed_numeric_token?(token : ParseToken) : Bool
      token.kind.in?(LexTokenKind::IntegerLiteral, LexTokenKind::FloatLiteral) && token.value.bytesize > 1 &&
        token.value.byte_at(0).in?(0x2b_u8, 0x2d_u8)
    end

    private def unsigned_signed_float(token : ParseToken) : NodeRef
      spelling = token.value.byte_slice(1, token.value.bytesize - 1)
      result = DecimalFloatLiteral.inspect(spelling)
      unless result.status.valid? && result.finish_byte == spelling.bytesize
        @session.reject(token.span, ParseIssueCode::LexicalError, "malformed decimal float literal")
      end

      digit_span = @session.source_span(token.span.start_byte + 1, token.span.end_byte)
      normalized = result.normalized_value || raise ArgumentError.new("valid decimal float requires normalized source text")
      kind = result.kind || raise ArgumentError.new("valid decimal float requires a type kind")
      payload = FloatLiteralPayload.new(spelling, kind)
      @session.append(SyntaxNodeKind::NumberLiteral, digit_span, value: normalized, float_literal: payload)
    end

    private def unsigned_signed_integer(token : ParseToken) : NodeRef
      spelling = token.value.byte_slice(1, token.value.bytesize - 1)
      int64_result = DecimalInt64Literal.inspect(spelling)
      if int64_result.status.valid?
        digit_span = @session.source_span(token.span.start_byte + 1, token.span.end_byte)
        value = int64_result.value || raise ArgumentError.new("valid decimal Int64 result requires a value")
        normalized = int64_result.normalized_value || raise ArgumentError.new("valid decimal Int64 result requires normalized text")
        payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
        return @session.append(SyntaxNodeKind::NumberLiteral, digit_span, value: normalized, integer_literal: payload)
      elsif int64_result.status.out_of_range?
        digit_span = @session.source_span(token.span.start_byte + 1, token.span.end_byte)
        @session.reject(digit_span, ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range")
      end

      bare_result = DecimalBareInt64Literal.inspect(spelling)
      if bare_result.status.valid?
        digit_span = @session.source_span(token.span.start_byte + 1, token.span.end_byte)
        value = bare_result.value || raise ArgumentError.new("valid bare decimal Int64 result requires a value")
        normalized = bare_result.normalized_value || raise ArgumentError.new("valid bare decimal Int64 result requires normalized text")
        payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
        return @session.append(SyntaxNodeKind::NumberLiteral, digit_span, value: normalized, integer_literal: payload)
      elsif bare_result.status.out_of_range?
        digit_span = @session.source_span(token.span.start_byte + 1, token.span.end_byte)
        @session.reject(digit_span, ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range")
      end

      value = spelling.to_i64?
      @session.unsupported(token.span, "integer is outside the admitted Int64 range") unless value
      digit_span = @session.source_span(token.span.start_byte + 1, token.span.end_byte)
      payload = IntegerLiteralPayload.new(spelling, value.not_nil!, IntegerLiteralKind::Decimal)
      @session.append(SyntaxNodeKind::NumberLiteral, digit_span, value: spelling, integer_literal: payload)
    end

    private def ensure_operand_after!(operator : ParseToken, context : StatementContext) : Nil
      if item = @session.expression_start_item(context)
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, "line continuation after #{operator.value} is outside the SourceSpan slice")
        end
        if token = item.as?(ParseToken)
          if token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen, LexTokenKind::Semicolon,
               LexTokenKind::Or, LexTokenKind::And, LexTokenKind::Pipe, LexTokenKind::BitwiseXor,
               LexTokenKind::BitwiseAnd, LexTokenKind::WrappingPlus, LexTokenKind::WrappingMinus,
               LexTokenKind::WrappingStar, LexTokenKind::ShiftLeft, LexTokenKind::ShiftRight, LexTokenKind::EqualEqual,
               LexTokenKind::NotEqual, LexTokenKind::Less, LexTokenKind::LessEqual,
               LexTokenKind::Greater, LexTokenKind::GreaterEqual)
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
          end
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
      end
    end
  end
end
