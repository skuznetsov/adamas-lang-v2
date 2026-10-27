module AdamasV2
  # Shared construction and source-payload validation for numeric literals.
  # Both expression atoms and positional generic arguments use the same
  # decoders so their admitted spellings and diagnostics cannot drift.
  private class NumericLiteralParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_integer(token : ParseToken) : NodeRef
      spelling = token.value
      base_aware = BaseAwareIntegerLiteral.inspect(spelling)
      case base_aware.status
      when .valid?
        kind = base_aware.kind || raise ArgumentError.new("valid base-aware integer requires a kind")
        value = base_aware.value || raise ArgumentError.new("valid base-aware integer requires a value")
        normalized = base_aware.normalized_value || raise ArgumentError.new("valid base-aware integer requires normalized text")
        payload = IntegerLiteralPayload.new(spelling, value, kind)
        return @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: normalized, integer_literal: payload)
      when .out_of_range?
        @session.unsupported(token.span, "integer literal is outside the admitted range")
      when .malformed?
        raise ParserAbort.new(
          ParseStatus::Rejected,
          ParseIssue.new(ParseIssueCode::LexicalError, "malformed integer literal", token.span)
        )
      when .leading_zero?
        raise ParserAbort.new(
          ParseStatus::Rejected,
          ParseIssue.new(ParseIssueCode::LeadingZeroInteger, "octal constants should be prefixed with 0o", token.span)
        )
      else
      end

      int64_result = DecimalInt64Literal.inspect(spelling)
      if int64_result.status.valid?
        value = int64_result.value || raise ArgumentError.new("valid decimal Int64 result requires a value")
        normalized = int64_result.normalized_value || raise ArgumentError.new("valid decimal Int64 result requires normalized text")
        payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: normalized, integer_literal: payload)
      elsif int64_result.status.out_of_range?
        @session.unsupported(token.span, "integer is outside the admitted Int64 range")
      elsif uint64 = DecimalUInt64Literal.decode(spelling)
        payload = IntegerLiteralPayload.new(spelling, uint64, IntegerLiteralKind::DecimalUInt64)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: uint64.to_s, integer_literal: payload)
      elsif spelling.ends_with?(DecimalUInt64Literal::SUFFIX)
        @session.unsupported(token.span, "malformed decimal UInt64 literal")
      elsif spelling.starts_with?("0x") || spelling.starts_with?("0X")
        digits = spelling.byte_slice(2, spelling.bytesize - 5).delete('_').lstrip('0')
        digits = "0" if digits.empty?
        value = digits.to_i64?(16)
        @session.unsupported(token.span, "hexadecimal integer is outside the admitted UInt8 range") unless value && value <= 255
        payload = IntegerLiteralPayload.new(spelling, value.not_nil!, IntegerLiteralKind::HexUInt8)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: value.not_nil!.to_s, integer_literal: payload)
      elsif uint8 = DecimalUInt8Literal.decode(spelling)
        payload = IntegerLiteralPayload.new(spelling, uint8, IntegerLiteralKind::DecimalUInt8)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: uint8.to_s, integer_literal: payload)
      else
        bare_result = DecimalBareInt64Literal.inspect(spelling)
        if bare_result.status.valid?
          value = bare_result.value || raise ArgumentError.new("valid bare decimal Int64 result requires a value")
          normalized = bare_result.normalized_value || raise ArgumentError.new("valid bare decimal Int64 result requires normalized text")
          payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
          @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: normalized, integer_literal: payload)
        elsif bare_result.status.out_of_range?
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range", token.span)
          )
        else
          value = spelling.to_i64?
          @session.unsupported(token.span, "integer is outside the admitted Int64 range") unless value
          payload = IntegerLiteralPayload.new(spelling, value.not_nil!, IntegerLiteralKind::Decimal)
          @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: spelling, integer_literal: payload)
        end
      end
    end

    def parse_float(token : ParseToken) : NodeRef
      result = DecimalFloatLiteral.inspect(token.value)
      unless result.status.valid? && result.finish_byte == token.value.bytesize
        raise ParserAbort.new(
          ParseStatus::Rejected,
          ParseIssue.new(ParseIssueCode::LexicalError, "malformed decimal float literal", token.span)
        )
      end

      normalized = result.normalized_value || raise ArgumentError.new("valid decimal float requires normalized source text")
      kind = result.kind || raise ArgumentError.new("valid decimal float requires a type kind")
      payload = FloatLiteralPayload.new(token.value, kind)
      @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: normalized, float_literal: payload)
    end
  end
end
