module AdamasV2
  # Exact lexer-backed operator spellings allowed in MethodDef and
  # AbstractMethodDef names. This is intentionally separate from expression
  # and named-call operator policies.
  module MethodDefinitionNameGrammar
    OPERATOR_TOKENS = [
      {"===", LexTokenKind::TripleEqual},
      {"==", LexTokenKind::EqualEqual},
      {"!=", LexTokenKind::NotEqual},
      {"<", LexTokenKind::Less},
      {"<=", LexTokenKind::LessEqual},
      {">", LexTokenKind::Greater},
      {">=", LexTokenKind::GreaterEqual},
      {"<<", LexTokenKind::ShiftLeft},
      {">>", LexTokenKind::ShiftRight},
      {"+", LexTokenKind::Plus},
      {"-", LexTokenKind::Minus},
      {"*", LexTokenKind::Star},
      {"&", LexTokenKind::BitwiseAnd},
      {"|", LexTokenKind::Pipe},
      {"^", LexTokenKind::BitwiseXor},
      {"~", LexTokenKind::Tilde},
      {"//", LexTokenKind::FloorDivision},
      {"&+", LexTokenKind::WrappingPlus},
      {"&-", LexTokenKind::WrappingMinus},
      {"&*", LexTokenKind::WrappingStar},
    ] of Tuple(String, LexTokenKind)

    COMPOSITE_SPELLINGS = {"[]", "[]=", "[]?"}

    def self.token_kind_for(spelling : String) : LexTokenKind?
      OPERATOR_TOKENS.each do |entry|
        return entry[1] if entry[0] == spelling
      end
      nil
    end

    def self.spelling_for(kind : LexTokenKind) : String?
      OPERATOR_TOKENS.each do |entry|
        return entry[0] if entry[1] == kind
      end
      nil
    end

    def self.matches_token?(kind : LexTokenKind, spelling : String) : Bool
      token_kind_for(spelling) == kind && spelling_for(kind) == spelling
    end

    def self.operator_token?(kind : LexTokenKind) : Bool
      !spelling_for(kind).nil?
    end

    def self.valid_operator_spelling?(spelling : String) : Bool
      !token_kind_for(spelling).nil?
    end

    def self.valid_composite_spelling?(spelling : String) : Bool
      COMPOSITE_SPELLINGS.includes?(spelling)
    end

    def self.setter_base_name_token?(kind : LexTokenKind, spelling : String) : Bool
      if kind.identifier?
        !spelling.ends_with?('?') && !spelling.ends_with?('!')
      else
        ContextualNameGrammar.definition_keyword_name?(kind, spelling)
      end
    end

    def self.setter_spelling?(kind : LexTokenKind, spelling : String) : Bool
      return false unless spelling.ends_with?('=') && spelling.bytesize > 1

      setter_base_name_token?(kind, spelling.byte_slice(0, spelling.bytesize - 1))
    end
  end
end
