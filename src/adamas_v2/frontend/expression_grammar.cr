module AdamasV2
  # Shared structural category for values admitted by ordinary expression
  # positions. Context-specific source and ownership validators remain in
  # charge of proving where each node may appear.
  private class ExpressionGrammar
    def self.ordinary_expression_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::OpAssign, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::SpecialVariable,
        SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::If, SyntaxNodeKind::Unless, SyntaxNodeKind::While, SyntaxNodeKind::Until,
        SyntaxNodeKind::StringLiteral, SyntaxNodeKind::InterpolatedString, SyntaxNodeKind::CommandLiteral,
        SyntaxNodeKind::RegexLiteral,
        SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary, SyntaxNodeKind::Membership,
        SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast,
        SyntaxNodeKind::NilLiteral, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::TypedHashLiteral,
        SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::CustomCollectionLiteral, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::ProcLiteral,
        SyntaxNodeKind::PointerOf, SyntaxNodeKind::MacroExpression, SyntaxNodeKind::MacroOutputExpression,
        SyntaxNodeKind::MacroTemplateBegin, SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless,
        SyntaxNodeKind::GenericApplication, SyntaxNodeKind::VariantApplication, SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::RespondsToPredicate,
        SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::TryPropagation,
        SyntaxNodeKind::Case, SyntaxNodeKind::BeginExpression, SyntaxNodeKind::ExceptionHandler,
        SyntaxNodeKind::TypedLocalDeclaration, SyntaxNodeKind::Yield,
        SyntaxNodeKind::Annotation, SyntaxNodeKind::AnnotationDef, SyntaxNodeKind::TypeOf)
    end

    # Template control headers use the language's conditional expression
    # grammar, which admits assignment conditions without making Assign an
    # ordinary value in other expression slots.
    def self.macro_template_condition_kind?(kind : SyntaxNodeKind) : Bool
      ordinary_expression_kind?(kind) || kind.assign?
    end

    def self.call_argument_kind?(kind : SyntaxNodeKind) : Bool
      ordinary_expression_kind?(kind) || kind.assign? || kind.control_transfer? || kind.named_argument? || call_argument_wrapper_kind?(kind)
    end

    # Wrappers that mark one call argument slot and are no values themselves.
    def self.call_argument_wrapper_kind?(kind : SyntaxNodeKind) : Bool
      kind.call_argument_splat? || kind.out_argument?
    end
  end

  # Delimited values share the ordinary expression family while retaining
  # legacy wrapper forms accepted by the literal validators. Output macro
  # wrappers are expression values; control-mode wrappers remain outside this
  # literal value grammar. Their marker and body ownership checks stay in the
  # macro validators.
  private class DelimitedExpressionGrammar
    def self.value_kind?(kind : SyntaxNodeKind) : Bool
      return true if kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ShorthandBlock,
                       SyntaxNodeKind::ImplicitBlockReceiver, SyntaxNodeKind::ProcLiteralArrow)

      ExpressionGrammar.ordinary_expression_kind?(kind) &&
        !kind.macro_expression?
    end

    # An element slot of an array, a tuple or a hash also takes an assignment:
    # `{x = a, b}` binds `x` and stores its value.
    def self.element_kind?(kind : SyntaxNodeKind) : Bool
      value_kind?(kind) || kind.assign?
    end
  end
end
