module AdamasV2
  enum SyntaxNodeKind
    Nop
    Expressions
    ExpressionsParen
    NumberLiteral
    Var
    Call
    CallWithBlock
    Block
    Assign
    OpAssign
    ClassVariable
    BoolLiteral
    If
    While
    FunctionDef
    FunctionSignature
    Parameter
    TypeName
    FunctionBody
    StringLiteral
    Require
    Path
    PathSegment
    TypeParameterList
    TypeParameter
    NominalBody
    EnumBody
    EnumMember
    ModuleDef
    ClassDef
    EnumDef
    VisibilityModifier
    InstanceVariable
    ReadInstanceVar
    TypeDeclaration
    MethodDef
    MethodSignature
    MethodParameter
    InstanceVariableParameter
    MethodBody
    Unless
    Or
    Return
    MethodSelfReceiver
    SelfType
    And
    NilableType
    NilLiteral
    ParameterDefault
    NilPredicate
    NilableCast
    ShorthandBlock
    ImplicitBlockReceiver
    GenericType
    Case
    WhenArm
    WhenHeader
    WhenBody
    ElseArm
    UnionType
    GroupedType
  end

  enum CallForm
    Operator
    Implicit
    ParenthesizedDirect
    ImplicitArguments
    NominalProperty
    Receiver
    ReceiverParenthesized
    ReceiverParenthesizedShorthand
    IndexRead
    IndexReadSafe
  end

  enum DeclarationVisibility
    Private
    Protected
  end

  # Immutable syntax payload. The tree validates the owner and all child slots
  # before exposing a node through resolve.
  class SyntaxNode
    getter ref : NodeRef
    getter kind : SyntaxNodeKind
    getter span : SourceSpan
    getter name : String?
    getter value : String?
    getter call_form : CallForm?
    getter name_span : SourceSpan?
    getter path_is_absolute : Bool
    getter is_struct : Bool
    getter is_abstract : Bool
    getter visibility : DeclarationVisibility?
    getter end_span : SourceSpan?
    getter integer_literal : IntegerLiteralPayload?

    @children : Array(NodeRef)

    def initialize(
      @ref : NodeRef,
      @kind : SyntaxNodeKind,
      @span : SourceSpan,
      @name : String?,
      @value : String?,
      children : Array(NodeRef),
      @call_form : CallForm? = nil,
      @name_span : SourceSpan? = nil,
      @path_is_absolute : Bool = false,
      @is_struct : Bool = false,
      @is_abstract : Bool = false,
      @visibility : DeclarationVisibility? = nil,
      @end_span : SourceSpan? = nil,
      @integer_literal : IntegerLiteralPayload? = nil,
    )
      @children = children.dup
    end

    def children : Array(NodeRef)
      @children.dup
    end
  end
end
