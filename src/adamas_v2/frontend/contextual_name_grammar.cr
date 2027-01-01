module AdamasV2
  # Shared, role-specific admission for lexical keywords that the parser may
  # treat as names in a small number of measured positions. Structural keyword
  # productions keep their owners in the surrounding parsers.
  private module ContextualNameGrammar
    # These are the exact single-token operators which Pin parses as ordinary
    # receiver Calls in a When condition. Keep this role list explicit instead
    # of inheriting future MethodDef-name additions automatically.
    WHEN_RECEIVER_OPERATOR_NAMES = {
      "===", "==", "!=", "<", "<=", ">", ">=", "<<", ">>", "+", "-", "*", "&", "|", "^", "~",
      "//", "&+", "&-", "&*",
    }

    def self.method_operator_name?(name : String) : Bool
      name.in?("==", "!=", "<", "<=", ">", ">=")
    end

    def self.when_receiver_operator_name?(kind : LexTokenKind, name : String) : Bool
      WHEN_RECEIVER_OPERATOR_NAMES.includes?(name) && MethodDefinitionNameGrammar.matches_token?(kind, name)
    end

    def self.when_receiver_operator_spelling?(name : String) : Bool
      WHEN_RECEIVER_OPERATOR_NAMES.includes?(name)
    end

    def self.ordinary_local_keyword?(kind : LexTokenKind, name : String) : Bool
      kind.keyword? && ordinary_local_keyword_spelling?(name)
    end

    def self.ordinary_local_keyword_spelling?(name : String) : Bool
      name.in?("for", "of", "out", "type", "uninitialized", "union", "verbatim")
    end

    # `foo type`: a word that is a name in expressions also starts the first
    # argument of a command call. `foo out x` passes a C output argument.
    def self.command_argument_keyword?(kind : LexTokenKind, name : String) : Bool
      kind.keyword? && command_argument_keyword_spelling?(name)
    end

    def self.command_argument_keyword_spelling?(name : String) : Bool
      ordinary_local_keyword_spelling?(name) && name != "out"
    end

    # Keywords that start a value, and so the first argument of `f self`.
    def self.command_argument_value_keyword?(name : String) : Bool
      name.in?("nil", "true", "false", "self", "super", "yield", "typeof", "sizeof", "instance_sizeof",
        "alignof", "instance_alignof", "offsetof")
    end

    def self.typed_local_target?(kind : LexTokenKind, name : String) : Bool
      kind.identifier? || ordinary_local_keyword?(kind, name)
    end

    def self.local_assignment_target?(kind : LexTokenKind, name : String) : Bool
      kind.identifier? || kind.underscore? || ordinary_local_keyword?(kind, name)
    end

    def self.local_binding_name?(name : String) : Bool
      !Lexer::KEYWORDS.includes?(name) || ordinary_local_keyword_spelling?(name)
    end

    def self.simple_local_block_parameter_name?(name : String) : Bool
      local_binding_name?(name) && name != "out"
    end

    def self.simple_local_block_parameter_token?(kind : LexTokenKind, name : String) : Bool
      typed_local_target?(kind, name) && simple_local_block_parameter_name?(name)
    end

    def self.definition_keyword_name?(kind : LexTokenKind, name : String) : Bool
      kind.keyword? && definition_keyword_spelling?(name)
    end

    def self.definition_keyword_spelling?(name : String) : Bool
      Lexer::KEYWORDS.includes?(name) && !name.in?("as", "as?", "is_a?", "responds_to?", "nil?")
    end

    def self.function_name?(kind : LexTokenKind, name : String) : Bool
      kind.identifier? && !name.ends_with?('?') && !name.ends_with?('!') || definition_keyword_name?(kind, name)
    end

    def self.parameter_name?(kind : LexTokenKind, name : String) : Bool
      kind.identifier? || internal_parameter_keyword?(kind, name)
    end

    def self.internal_parameter_keyword?(kind : LexTokenKind, name : String) : Bool
      kind.keyword? && internal_parameter_spelling?(name)
    end

    def self.internal_parameter_spelling?(name : String) : Bool
      name.in?(
        "annotation", "as", "as?", "do", "else", "elsif", "ensure", "for", "is_a?", "nil?",
        "of", "rescue", "responds_to?", "super", "then", "type", "uninitialized", "union", "verbatim", "when"
      )
    end
  end
end
