module AdamasV2
  # Shared construction and source-payload validation for numeric literals.
  # Both expression atoms and positional generic arguments use the same
  # decoders so their admitted spellings and diagnostics cannot drift.
  private class NumericLiteralParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_integer(token : ParseToken) : NodeRef
      parse_integer(token.value, token.span)
    end

    def parse_integer(spelling : String, span : SourceSpan) : NodeRef
      value, payload = decode_integer(spelling, span)
      @session.append(SyntaxNodeKind::NumberLiteral, span, value: value, integer_literal: payload)
    end

    # Returns the normalized text and the payload, or aborts the parse.
    def decode_integer(spelling : String, span : SourceSpan) : {String, IntegerLiteralPayload}
      if typed = TypedIntegerLiteral.inspect(spelling)
        return {typed.normalized_value, IntegerLiteralPayload.new(spelling, typed.value, typed.kind)}
      end

      base_aware = BaseAwareIntegerLiteral.inspect(spelling)
      case base_aware.status
      when .valid?
        kind = base_aware.kind || raise ArgumentError.new("valid base-aware integer requires a kind")
        value = base_aware.value || raise ArgumentError.new("valid base-aware integer requires a value")
        normalized = base_aware.normalized_value || raise ArgumentError.new("valid base-aware integer requires normalized text")
        payload = IntegerLiteralPayload.new(spelling, value, kind)
        return {normalized, payload}
      when .out_of_range?
        @session.unsupported(span, "integer literal is outside the admitted range")
      when .leading_zero?
        raise ParserAbort.new(
          ParseStatus::Rejected,
          ParseIssue.new(ParseIssueCode::LeadingZeroInteger, "octal constants should be prefixed with 0o", span)
        )
      else
      end

      int64_result = DecimalInt64Literal.inspect(spelling)
      if int64_result.status.valid?
        value = int64_result.value || raise ArgumentError.new("valid decimal Int64 result requires a value")
        normalized = int64_result.normalized_value || raise ArgumentError.new("valid decimal Int64 result requires normalized text")
        payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
        {normalized, payload}
      elsif int64_result.status.out_of_range?
        @session.unsupported(span, "integer is outside the admitted Int64 range")
      elsif uint64 = DecimalUInt64Literal.decode(spelling)
        payload = IntegerLiteralPayload.new(spelling, uint64, IntegerLiteralKind::DecimalUInt64)
        {uint64.to_s, payload}
      elsif spelling.ends_with?(DecimalUInt64Literal::SUFFIX)
        @session.unsupported(span, "malformed decimal UInt64 literal")
      elsif spelling.starts_with?("0x") && spelling.ends_with?("_u8")
        digits = spelling.byte_slice(2, spelling.bytesize - 5).delete('_').lstrip('0')
        digits = "0" if digits.empty?
        value = digits.to_i64?(16)
        @session.unsupported(span, "hexadecimal integer is outside the admitted UInt8 range") unless value && value <= 255
        payload = IntegerLiteralPayload.new(spelling, value.not_nil!, IntegerLiteralKind::HexUInt8)
        {value.not_nil!.to_s, payload}
      elsif uint8 = DecimalUInt8Literal.decode(spelling)
        payload = IntegerLiteralPayload.new(spelling, uint8, IntegerLiteralKind::DecimalUInt8)
        {uint8.to_s, payload}
      else
        bare_result = DecimalBareInt64Literal.inspect(spelling)
        if bare_result.status.valid?
          value = bare_result.value || raise ArgumentError.new("valid bare decimal Int64 result requires a value")
          normalized = bare_result.normalized_value || raise ArgumentError.new("valid bare decimal Int64 result requires normalized text")
          payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
          {normalized, payload}
        elsif bare_result.status.out_of_range?
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range", span)
          )
        else
          @session.unsupported(span, "integer literal is outside the admitted range")
        end
      end
    end

    def parse_float(token : ParseToken) : NodeRef
      parse_float(token.value, token.span)
    end

    def parse_float(spelling : String, span : SourceSpan) : NodeRef
      result = DecimalFloatLiteral.inspect(spelling)
      unless result.status.valid? && result.finish_byte == spelling.bytesize
        raise ParserAbort.new(
          ParseStatus::Rejected,
          ParseIssue.new(ParseIssueCode::LexicalError, "malformed decimal float literal", span)
        )
      end

      normalized = result.normalized_value || raise ArgumentError.new("valid decimal float requires normalized source text")
      kind = result.kind || raise ArgumentError.new("valid decimal float requires a type kind")
      payload = FloatLiteralPayload.new(spelling, kind)
      @session.append(SyntaxNodeKind::NumberLiteral, span, value: normalized, float_literal: payload)
    end
  end
end
