module AdamasV2
  private alias BinaryOperatorOperation = Tuple(ParseToken, NodeRef)

  private enum BinaryOperatorTier
    Equality
    Relational
  end

  # Shares only the left-associative scan/fold. Each caller keeps its operand
  # continuations, diagnostics, and Call metadata in the block.
  private class BinaryOperatorTierParser
    def initialize(@session : ParseSession)
    end

    def parse(
      initial : NodeRef,
      tier : BinaryOperatorTier,
      &complete_operator : BinaryOperatorOperation -> NodeRef
    ) : NodeRef
      expression = initial
      while operator = @session.current_token
        break unless admitted_operator?(operator, tier)

        @session.consume_item
        expression = yield({operator, expression})
      end
      expression
    end

    private def admitted_operator?(operator : ParseToken, tier : BinaryOperatorTier) : Bool
      case tier
      when .equality?
        operator.kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual)
      when .relational?
        operator.kind.in?(LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
      else
        false
      end
    end

    @session : ParseSession
  end
end
