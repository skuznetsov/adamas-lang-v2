module AdamasV2
  # The authored grouping, range and array nodes keep their usual source
  # ownership. Membership admits just the constant forms of those nodes.
  private module MembershipSyntax
    NEGATED = "not in"

    def self.constants(rhs : SyntaxNode, &resolve : NodeRef -> SyntaxNode) : Array(NodeRef)?
      refs = rhs.children
      if rhs.kind.expressions_paren? && refs.size == 1
        range = yield refs.first
        return unless range.kind.range_literal? && range.value == "..."

        refs = range.children
        return unless refs.size == 2
      elsif !rhs.kind.nonempty_array_literal? || refs.empty?
        return
      end

      refs.each do |ref|
        constant = yield ref
        return unless constant.kind.number_literal? && !constant.integer_literal.try(&.int32_value).nil?
      end
      refs
    end

    # Scalar IR omits the grouping and collection nodes but still authenticates
    # their separators against the exact source spans of the constant children.
    def self.constant_spans_match?(
      layout : SyntaxSourceLayout,
      span : SourceSpan,
      left : SourceSpan,
      constants : Array(SourceSpan),
      half_open : Bool,
      negated : Bool = false,
    ) : Bool
      opening = rhs_start(layout, left.end_byte, span.end_byte, negated)
      closing = span.end_byte - 1
      return false unless opening && opening < closing &&
                          layout.span_matches_at?(opening, half_open ? "(" : "[") &&
                          layout.span_matches_at?(closing, half_open ? ")" : "]")

      cursor = opening + 1
      constants.each_with_index do |constant, index|
        if index > 0
          separator = half_open ? "..." : ","
          marker = layout.skip_horizontal_only(cursor, constant.start_byte)
          return false unless marker && marker + separator.bytesize <= constant.start_byte && layout.span_matches_at?(marker, separator)

          cursor = marker + separator.bytesize
        end
        return false if constant.end_byte > closing || layout.skip_complete_syntax_trivia(cursor, constant.start_byte) != constant.start_byte

        cursor = constant.end_byte
      end
      unless half_open
        trailing = layout.skip_horizontal_only(cursor, closing)
        cursor = trailing + 1 if trailing && trailing < closing && layout.span_matches_at?(trailing, ",")
      end
      layout.skip_complete_syntax_trivia(cursor, closing) == closing
    end

    def self.rhs_start(layout : SyntaxSourceLayout, left_end : Int64, limit : Int64, negated : Bool = false) : Int64?
      marker = layout.skip_horizontal_only(left_end, limit)
      return unless marker
      if negated
        not_end = marker + 3
        return unless marker > left_end && not_end < limit
        in_start = layout.skip_horizontal_only(not_end, limit)
        return unless in_start && in_start > not_end && layout.identifier_token_at?(marker, not_end, "not")
        marker = in_start
      end

      return unless marker + 2 < limit && layout.keyword_matches_at?(marker, "in")
      return if negated && !layout.operator_token_at?(marker, marker + 2, "in")

      layout.skip_horizontal_only(marker + 2, limit)
    end
  end
end
