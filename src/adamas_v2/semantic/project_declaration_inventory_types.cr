module AdamasV2
  enum ProjectDeclarationCoverageState
    Complete
    Partial
  end

  enum ProjectDeclarationUnknownReason
    UnexpandedMacro
    UnexpandedHook
    ConditionalDeclarationScope
    UnsupportedDeclarationSyntax
    UnvisitedDeclarationSyntax
  end

  enum ProjectDeclarationKind
    Module
    Class
    Struct
    Enum
    Function
    Method
  end

  enum ProjectDeclarationCallableOwnerCategory
    NotCallable
    Root
    Nominal
    Unknown
  end

  enum ProjectDeclarationReceiverCategory
    None
    ImplicitSelf
    ExplicitSelf
    Unknown
  end

  enum ProjectDeclarationVisibility
    Public
    Private
    Protected
    Unknown
  end

  # Project-qualified source facts sealed by the nominal-index snapshot.
  # Syntax references remain inert until wrapped by the owning HIR snapshot.
  class ProjectNominalSourceDeclarationEvent
    getter source_ref : ProjectNominalNodeRef
    getter lexical_owner_ref : ProjectNominalNodeRef?
    getter lexical_owner_namespace_ref : ProjectNominalNamespaceRef
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter full_source_event_ordinal : Int32
    getter project_full_source_event_ordinal : Int64
    getter syntax_kind : SyntaxNodeKind
    getter declaration_kind : ProjectDeclarationKind
    getter callable_owner_category : ProjectDeclarationCallableOwnerCategory
    getter receiver_category : ProjectDeclarationReceiverCategory
    getter span : SourceSpan
    getter name_span : SourceSpan?
    getter visibility : ProjectDeclarationVisibility
    getter name_path_ref : ProjectNominalNodeRef?
    getter signature_ref : ProjectNominalNodeRef?
    getter receiver_ref : ProjectNominalNodeRef?
    getter generic_parameter_list_ref : ProjectNominalNodeRef?
    getter callable_forall_list_ref : ProjectNominalNodeRef?

    @name : String

    def initialize(
      @source_ref : ProjectNominalNodeRef,
      @lexical_owner_ref : ProjectNominalNodeRef?,
      @lexical_owner_namespace_ref : ProjectNominalNamespaceRef,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
      @full_source_event_ordinal : Int32,
      @project_full_source_event_ordinal : Int64,
      @syntax_kind : SyntaxNodeKind,
      @declaration_kind : ProjectDeclarationKind,
      @callable_owner_category : ProjectDeclarationCallableOwnerCategory,
      @receiver_category : ProjectDeclarationReceiverCategory,
      name : String,
      @span : SourceSpan,
      @name_span : SourceSpan?,
      @visibility : ProjectDeclarationVisibility,
      @name_path_ref : ProjectNominalNodeRef?,
      @signature_ref : ProjectNominalNodeRef?,
      @receiver_ref : ProjectNominalNodeRef?,
      @generic_parameter_list_ref : ProjectNominalNodeRef?,
      @callable_forall_list_ref : ProjectNominalNodeRef?,
    )
      @name = String.new(name.to_slice)
    end

    def name : String
      String.new(@name.to_slice)
    end
  end

  class ProjectNominalSourceDeclarationUnknown
    getter source_ref : ProjectNominalNodeRef
    getter lexical_owner_ref : ProjectNominalNodeRef?
    getter lexical_owner_namespace_ref : ProjectNominalNamespaceRef
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    getter reason : ProjectDeclarationUnknownReason

    def initialize(
      @source_ref : ProjectNominalNodeRef,
      @lexical_owner_ref : ProjectNominalNodeRef?,
      @lexical_owner_namespace_ref : ProjectNominalNamespaceRef,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
      @reason : ProjectDeclarationUnknownReason,
    )
    end
  end
end
