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
    TypedLocalDeclaration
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
    Ternary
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
    Not
    HashLiteral
    ArrayLiteral
    IsAPredicate
    CharLiteral
    MethodKeywordSeparator
    ProcLiteral
    ProcLiteralArrow
    ProcLiteralParameter
    ProcLiteralBody
    Break
    Next
    NamedArgument
    TypeAlias
    BeginRescue
    RescueArm
    RescueTypeList
    RangeLiteral
    TupleLiteral
    GenericApplication
    MethodBlockParameter
    ProcType
    ProcTypeInputs
    NamedTypeArgument
    WhenImplicitReceiver
    Include
    SymbolLiteral
    WildcardType
    Yield
    BeginEnsure
    EnsureArm
    Cast
    NonemptyArrayLiteral
    NonemptyHashLiteral
    InterpolatedString
    StringInterpolationText
    StringInterpolationExpression
    ExceptionHandler
    ExceptionElseArm
    ExceptionEnsureArm
    Until
    MultiAssign
    PointerOf
    MacroExpression
    MacroOutputExpression
    BeginExpression
    AbstractMethodDef
    ForallTypeParameterList
    DiscardTarget
    MacroDef
    MacroSignature
    MacroParameter
    MacroTemplateBody
    MacroTemplateText
    MacroTemplateOutput
    MacroTemplateExpression
    MacroTemplateIf
    MacroTemplateFor
    MacroTemplateElse
    Annotation
    AnnotationDef
    TypeOf
    BlockArgument
    TupleType
    CustomCollectionLiteral
    Extend
    PointerType
    MacroSplatParameter
    MacroVar
    MacroTemplateForVariable
    MacroTemplateBegin
    MacroTemplateUnless
    CommandLiteral
    TuplePattern
    WildcardPattern
    RegexLiteral
    LibDef
    LibBody
    LibFunctionDecl
    LibFunctionParameters
    LibFunctionParameter
    LibFunctionVarargs
    LibFunctionResult
    LibExternalName
    LibTypeDef
    LibAggregateDef
    LibAggregateBody
    LibAggregateField
    # Source-faithful `T[N]` type suffix. Keep this append-only: enum ordinals
    # are part of the frozen syntax representation.
    StaticArrayType
    # Named method `*arg` formal. The wrapper preserves the authored splat
    # token while its sole child retains ordinary or instance-variable binding.
    MethodSplatParameter
    # Call argument `*value`. Preserve the marker as a distinct, source-owned
    # argument role instead of flattening it into one scalar argument.
    CallArgumentSplat
    # The admitted `$~` and `$?` source atoms. Reads and assignment targets
    # share this source kind; Assign child position retains the operation role.
    SpecialVariable
    # A nonempty hash body followed by source-authenticated key/value types.
    # The body remains child 0; recursive type roots occupy children 1 and 2.
    TypedHashLiteral
    Membership
    RespondsToPredicate
    TryPropagation
    FailureRestriction
    FailureReturn
    EnumPayloadField
    VariantApplication
    # Source-owned experimental callable allocation contract. Keep append-only.
    NoAllocRestriction
    # Source-owned experimental callable unwind contract. Keep append-only.
    NoRaiseRestriction
    # `out name` in a call argument slot. Keep append-only.
    OutArgument
    # `uninitialized T` as the value of a variable assignment. Keep append-only.
    UninitializedValue

    def control_transfer? : Bool
      in?(SyntaxNodeKind::Return, SyntaxNodeKind::Break, SyntaxNodeKind::Next)
    end

    def control_transfer_keyword : String?
      return "return" if return?
      return "break" if break?
      return "next" if next?
      nil
    end

    def common_type_root? : Bool
      in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType, SyntaxNodeKind::TypeOf,
        SyntaxNodeKind::TupleType, SyntaxNodeKind::SelfType, SyntaxNodeKind::PointerType,
        SyntaxNodeKind::StaticArrayType, SyntaxNodeKind::WildcardType)
    end

    # Numeric literals are permitted only as positional generic arguments;
    # they are not type roots and named type values remain type-only.
    def generic_argument_root? : Bool
      common_type_root? || number_literal?
    end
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
    IndexWrite
    ParenthesizedDirectShorthand
    ReceiverParenthesizedShorthandWithArguments
    ReceiverCommandArguments
    PropertyWrite
  end

  enum DeclarationVisibility
    Private
    Protected
  end

  # Source-owned spelling for an explicit external method-parameter name.
  # The SyntaxNode's `name` and `name_span` continue to identify the internal
  # binding; this metadata records only the separate external label token.
  class ExternalParameterNameMetadata
    getter span : SourceSpan

    @name : String

    def initialize(name : String, @span : SourceSpan)
      @name = String.new(name.to_slice)
    end

    def name : String
      String.new(@name.to_slice)
    end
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
    getter header_span : SourceSpan?
    getter multi_assignment_layout : MultiAssignmentLayout?
    getter external_parameter_name : ExternalParameterNameMetadata?
    getter float_literal : FloatLiteralPayload?
    @regex_options : String?

    @children : Array(NodeRef)
    @block_parameters : Array(BlockParameterMetadata)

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
      block_parameters : Array(BlockParameterMetadata) = [] of BlockParameterMetadata,
      @header_span : SourceSpan? = nil,
      @multi_assignment_layout : MultiAssignmentLayout? = nil,
      @external_parameter_name : ExternalParameterNameMetadata? = nil,
      @float_literal : FloatLiteralPayload? = nil,
      regex_options : String? = nil,
    )
      @children = children.dup
      @block_parameters = block_parameters.map(&.deep_copy)
      @regex_options = regex_options.try { |options| String.new(options.to_slice) }
    end

    def children : Array(NodeRef)
      @children.dup
    end

    # The authored regex option sequence is immutable source metadata. Return
    # a copy so callers cannot mutate the node's payload through String APIs.
    def regex_options : String?
      @regex_options.try { |options| String.new(options.to_slice) }
    end

    def child_count : Int32
      @children.size
    end

    def block_parameters : Array(BlockParameterMetadata)
      @block_parameters.map(&.deep_copy)
    end

    def receiver_call_block_owner? : Bool
      kind.call? && (call_form == CallForm::Receiver || call_form == CallForm::ReceiverParenthesized)
    end

    # Returns structural receiver and argument children for receiver-bearing
    # calls. This describes child roles only; source validation and semantic
    # capability checks remain form-specific.
    def receiver_argument_children : Tuple(NodeRef?, Array(NodeRef))?
      return nil unless receiver_argument_call?

      {@children.first?, @children.skip(1).to_a}
    end

    # Tests whether an existing child slot has a receiver/argument role without
    # allocating the role slices used by consumers that need the references.
    def receiver_argument_child_role?(index : Int32) : Bool
      index >= 0 && index < @children.size && receiver_argument_call?
    end

    private def receiver_argument_call? : Bool
      kind.call? && call_form.try(&.in?(CallForm::Receiver,
        CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments,
        CallForm::ReceiverParenthesizedShorthand,
        CallForm::ReceiverParenthesizedShorthandWithArguments, CallForm::IndexRead,
        CallForm::IndexReadSafe, CallForm::IndexWrite)) == true
    end
  end
end
