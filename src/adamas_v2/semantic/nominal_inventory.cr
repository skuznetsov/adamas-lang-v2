module AdamasV2
  private class NominalCapturedPath
    getter ref : NodeRef
    getter absolute : Bool
    getter segment_refs : Array(NodeRef)
    getter names : Array(String)

    def initialize(@ref : NodeRef, @absolute : Bool, refs : Array(NodeRef), names : Array(String))
      @segment_refs = refs.dup
      @names = names.dup
    end
  end

  private class NominalDeclarationFact
    getter node_ref : NodeRef
    getter name_path_ref : NodeRef
    getter declaration_span : SourceSpan
    getter kind : NominalKind
    getter is_abstract : Bool
    getter lexical_owner_ref : NodeRef?
    getter event_ordinal : Int32
    getter path : NominalCapturedPath
    getter generic_header : NominalGenericHeader?
    getter has_explicit_superclass : Bool
    getter has_explicit_enum_base : Bool
    getter visibility : DeclarationVisibility?

    def initialize(
      @node_ref : NodeRef,
      @name_path_ref : NodeRef,
      @declaration_span : SourceSpan,
      @kind : NominalKind,
      @is_abstract : Bool,
      @lexical_owner_ref : NodeRef?,
      @event_ordinal : Int32,
      @path : NominalCapturedPath,
      @generic_header : NominalGenericHeader?,
      @has_explicit_superclass : Bool,
      @has_explicit_enum_base : Bool,
      @visibility : DeclarationVisibility?,
    )
    end
  end

  private class NominalCapturedEvent
    getter declaration : NominalDeclarationFact?
    getter require_ref : NodeRef?
    getter source_event_ordinal : Int32

    def initialize(@declaration : NominalDeclarationFact?, @require_ref : NodeRef?, @source_event_ordinal : Int32)
      raise ArgumentError.new("captured event must contain exactly one payload") if @declaration.nil? == @require_ref.nil?
    end
  end

  private class NominalCapturedSourceDeclarationFact
    getter node_ref : NodeRef
    getter syntax_kind : SyntaxNodeKind
    getter declaration_kind : ProjectDeclarationKind
    getter callable_owner_category : ProjectDeclarationCallableOwnerCategory
    getter receiver_category : ProjectDeclarationReceiverCategory
    getter lexical_owner_ref : NodeRef?
    getter span : SourceSpan
    getter name_span : SourceSpan?
    getter visibility : ProjectDeclarationVisibility
    getter name_path_ref : NodeRef?
    getter signature_ref : NodeRef?
    getter receiver_ref : NodeRef?
    getter generic_parameter_list_ref : NodeRef?
    getter nominal_fact : NominalDeclarationFact?

    @name : String

    def initialize(
      @node_ref : NodeRef,
      @syntax_kind : SyntaxNodeKind,
      @declaration_kind : ProjectDeclarationKind,
      @callable_owner_category : ProjectDeclarationCallableOwnerCategory,
      @receiver_category : ProjectDeclarationReceiverCategory,
      @lexical_owner_ref : NodeRef?,
      name : String,
      @span : SourceSpan,
      @name_span : SourceSpan?,
      @visibility : ProjectDeclarationVisibility,
      @name_path_ref : NodeRef?,
      @signature_ref : NodeRef?,
      @receiver_ref : NodeRef?,
      @generic_parameter_list_ref : NodeRef?,
      @nominal_fact : NominalDeclarationFact?,
    )
      @name = String.new(name.to_slice)
    end

    def name : String
      String.new(@name.to_slice)
    end
  end

  private class NominalCapturedSourceUnknownFact
    getter node_ref : NodeRef
    getter reason : ProjectDeclarationUnknownReason
    getter lexical_owner_ref : NodeRef?

    def initialize(@node_ref : NodeRef, @reason : ProjectDeclarationUnknownReason, @lexical_owner_ref : NodeRef?)
    end
  end

  private class NominalCapturedSourceEvent
    getter declaration : NominalCapturedSourceDeclarationFact?
    getter require_ref : NodeRef?
    getter unknown : NominalCapturedSourceUnknownFact?
    getter source_capture_event_ordinal : Int32
    getter full_source_event_ordinal : Int32?
    getter legacy_source_event_ordinal : Int32?

    def initialize(
      @declaration : NominalCapturedSourceDeclarationFact?,
      @require_ref : NodeRef?,
      @unknown : NominalCapturedSourceUnknownFact?,
      @source_capture_event_ordinal : Int32,
      @full_source_event_ordinal : Int32?,
      @legacy_source_event_ordinal : Int32?,
    )
      payload_count = (@declaration.nil? ? 0 : 1) + (@require_ref.nil? ? 0 : 1) + (@unknown.nil? ? 0 : 1)
      raise ArgumentError.new("captured source event must contain exactly one payload") unless payload_count == 1
      raise ArgumentError.new("source-capture ordinal cannot be negative") if @source_capture_event_ordinal < 0
      if @unknown
        raise ArgumentError.new("unknown source event cannot carry legacy/full-source ordinals") if @full_source_event_ordinal || @legacy_source_event_ordinal
      else
        raise ArgumentError.new("declaration or require source event must carry a full-source ordinal") unless @full_source_event_ordinal
      end
    end
  end

  private enum NominalSourceWalkMode
    DeclarationScope
    NonDeclarationScan
  end

  private class NominalCapturedInventory
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter node_count : Int64
    getter declarations : Array(NominalDeclarationFact)
    getter require_refs : Array(NodeRef)
    getter events : Array(NominalCapturedEvent)
    getter source_events : Array(NominalCapturedSourceEvent)
    getter paths : Hash(NodeRef, NominalCapturedPath)

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @node_count : Int64,
      declarations : Array(NominalDeclarationFact),
      requires : Array(NodeRef),
      events : Array(NominalCapturedEvent),
      source_events : Array(NominalCapturedSourceEvent),
      paths : Hash(NodeRef, NominalCapturedPath),
    )
      @declarations = declarations.dup
      @require_refs = requires.dup
      @events = events.dup
      @source_events = source_events.dup
      @paths = paths.dup
    end
  end

  private abstract class NominalInventoryCollectionResult
  end

  private class NominalInventoryCollected < NominalInventoryCollectionResult
    getter inventory : NominalCapturedInventory

    def initialize(@inventory : NominalCapturedInventory)
    end
  end

  private class NominalInventoryMalformed < NominalInventoryCollectionResult
  end

  private class NominalInventoryLimitExceeded < NominalInventoryCollectionResult
  end

  private class NominalInventoryBudgetExceeded < Exception
  end

  private class NominalCapturedUnitInventoryCollector
    @result : ParseResult
    @tree : SyntaxTree
    @nodes : Array(SyntaxNode)
    @paths : Hash(NodeRef, NominalCapturedPath)
    @declarations : Array(NominalDeclarationFact)
    @require_refs : Array(NodeRef)
    @events : Array(NominalCapturedEvent)
    @source_events : Array(NominalCapturedSourceEvent)
    @source_unknown_refs : Set(NodeRef)
    @next_ordinal : Int32
    @next_source_event_ordinal : Int32
    @next_full_source_event_ordinal : Int32
    @max_nodes : Int64?
    @max_require_edges : Int64?
    @max_events : Int64?
    @max_ast_depth : Int32?

    private def initialize(
      @result : ParseResult,
      @tree : SyntaxTree,
      @nodes : Array(SyntaxNode),
      @max_nodes : Int64?,
      @max_require_edges : Int64?,
      @max_events : Int64?,
      @max_ast_depth : Int32?,
    )
      @paths = {} of NodeRef => NominalCapturedPath
      @declarations = [] of NominalDeclarationFact
      @require_refs = [] of NodeRef
      @events = [] of NominalCapturedEvent
      @source_events = [] of NominalCapturedSourceEvent
      @source_unknown_refs = Set(NodeRef).new
      @next_ordinal = 0
      @next_source_event_ordinal = 0
      @next_full_source_event_ordinal = 0
    end

    def self.collect(result : ParseResult) : NominalCapturedInventory?
      outcome = collect_bounded(result, nil, nil, nil, nil)
      outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil
    end

    def self.collect_bounded(
      result : ParseResult,
      max_nodes : Int64?,
      max_require_edges : Int64?,
      max_events : Int64?,
      max_ast_depth : Int32?,
    ) : NominalInventoryCollectionResult
      tree = result.tree
      return NominalInventoryMalformed.new unless result.status.complete? && tree
      # This shared collector deliberately retains the historical one-unit
      # builder's subclass compatibility. Project input validation enforces
      # exact concrete tree/revision types before invoking the bounded path.
      return NominalInventoryMalformed.new unless tree.revision.id == result.revision.id
      return NominalInventoryLimitExceeded.new if max_nodes && tree.node_count > max_nodes

      begin
        tree.arena_id.validate_for!(result.revision)
        nodes = tree.nodes
        collector = new(result, tree, nodes, max_nodes, max_require_edges, max_events, max_ast_depth)
        collector.collect
      rescue ArgumentError | IndexError
        NominalInventoryMalformed.new
      end
    end

    def collect : NominalInventoryCollectionResult
      validate_tree_ownership
      return NominalInventoryLimitExceeded.new unless within_ast_depth?
      index_all_paths
      collect_events
      NominalInventoryCollected.new(
        NominalCapturedInventory.new(
          @result.revision,
          @tree.arena_id,
          @tree.node_count,
          @declarations,
          @require_refs,
          @events,
          @source_events,
          @paths
        )
      )
    rescue NominalInventoryBudgetExceeded
      NominalInventoryLimitExceeded.new
    end

    private def validate_tree_ownership : Nil
      @tree.root.validate_for!(@tree.arena_id, @nodes.size.to_i64)
      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@tree.arena_id, @nodes.size.to_i64)
        raise ArgumentError.new("syntax node ref index mismatch") unless node.ref.index == index.to_i64
        node.span.validate_for!(@result.revision)
        node.end_span.try(&.validate_for!(@result.revision))
        node.children.each do |child_ref|
          child_ref.validate_for!(@tree.arena_id, index.to_i64)
          @tree.resolve(child_ref).span.validate_for!(@result.revision)
        end
      end
    end

    private def within_ast_depth? : Bool
      limit = @max_ast_depth
      return true unless limit

      stack = [{@tree.root, 1_i32}] of Tuple(NodeRef, Int32)
      until stack.empty?
        ref, depth = stack.pop
        return false if depth > limit
        node = @tree.resolve(ref)
        node.children.each do |child|
          return false if depth >= limit
          stack << {child, depth + 1}
        end
      end
      true
    end

    private def index_all_paths : Nil
      @nodes.each do |node|
        next unless node.kind.path?

        refs = node.children
        names = refs.map do |ref|
          segment = @tree.resolve(ref)
          raise ArgumentError.new("path child is not a named segment") unless segment.kind.path_segment? && segment.name
          segment.name.not_nil!
        end
        @paths[node.ref] = NominalCapturedPath.new(node.ref, node.path_is_absolute, refs, names)
      end
    end

    private def collect_events : Nil
      # The old event projection still contains only nominal declarations and
      # requires. The additive source stream also records callable declarations
      # and declaration-bearing Unknown barriers in this one bounded walk.
      stack = [{@tree.root, nil, nil, NominalSourceWalkMode::DeclarationScope}] of Tuple(NodeRef, NodeRef?, DeclarationVisibility?, NominalSourceWalkMode)
      visited = Set(NodeRef).new
      until stack.empty?
        ref, lexical_owner, visibility, mode = stack.pop
        raise ArgumentError.new("syntax tree source walk encountered a shared node reference") if visited.includes?(ref)
        visited.add(ref)
        node = @tree.resolve(ref)
        unless source_inventory_kind_classified?(node.kind)
          record_unknown(node.ref, ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax, lexical_owner)
          push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          next
        end
        if mode.declaration_scope?
          case node.kind
          when .expressions?, .expressions_paren?, .nominal_body?, .enum_body?
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::DeclarationScope)
          when .require?
            append_require_event(node.ref)
          when .visibility_modifier?
            if child = node.children.first?
              stack << {child, lexical_owner, node.visibility, NominalSourceWalkMode::DeclarationScope}
            else
              record_unknown(node.ref, ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax, lexical_owner)
            end
          when .module_def?, .class_def?, .enum_def?
            ensure_capacity!(@max_events, @events.size.to_i64 + 1_i64)
            fact = record_declaration(node, lexical_owner, visibility)
            legacy_ordinal = next_source_event_ordinal
            @events << NominalCapturedEvent.new(fact, nil, legacy_ordinal)
            append_declaration_event(record_source_declaration(node, lexical_owner, visibility, fact), legacy_ordinal)
            body_ref = node.children.last
            header_refs = node.children.reject { |child_ref| child_ref == body_ref }
            stack << {body_ref, node.ref, nil, NominalSourceWalkMode::DeclarationScope}
            push_children(stack, header_refs, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          when .function_def?, .method_def?
            append_declaration_event(record_source_declaration(node, lexical_owner, visibility, nil), nil)
            children = node.children
            body_ref = children.reverse.find do |child_ref|
              child_kind = @tree.resolve(child_ref).kind
              child_kind.function_body? || child_kind.method_body?
            end
            if body_ref
              header_refs = children.reject { |child_ref| child_ref == body_ref }
              stack << {body_ref.not_nil!, lexical_owner, nil, NominalSourceWalkMode::NonDeclarationScan}
              push_children(stack, header_refs, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
            else
              record_unknown(node.ref, ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax, lexical_owner)
              push_children(stack, children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
            end
          when .macro_expression?, .macro_output_expression?
            record_unknown(node.ref, ProjectDeclarationUnknownReason::UnexpandedMacro, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          when .call?, .call_with_block?, .include?
            record_unknown(node.ref, ProjectDeclarationUnknownReason::UnexpandedHook, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          when .if?, .unless?, .case?, .when_arm?, .begin_rescue?, .begin_ensure?, .exception_handler?, .while?, .until?
            record_unknown(node.ref, ProjectDeclarationUnknownReason::ConditionalDeclarationScope, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          when .type_alias?, .assign?, .op_assign?, .multi_assign?, .class_variable?, .instance_variable?, .type_declaration?, .enum_member?
            record_unknown(node.ref, ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          else
            # Unknown nonterminal declaration-scope wrappers may contain
            # declarations; record one barrier before scanning children outside
            # declaration scope. Inert leaves are fully accounted without facts.
            record_unknown(
              node.ref,
              ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax,
              lexical_owner
            ) unless node.children.empty?
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          end
        else
          case node.kind
          when .macro_expression?, .macro_output_expression?
            record_unknown(node.ref, ProjectDeclarationUnknownReason::UnexpandedMacro, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          when .if?, .unless?, .case?, .when_arm?, .begin_rescue?, .begin_ensure?, .exception_handler?, .while?, .until?
            record_unknown(node.ref, ProjectDeclarationUnknownReason::ConditionalDeclarationScope, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          when .module_def?, .class_def?, .enum_def?, .function_def?, .method_def?, .type_alias?, .include?, .require?, .class_variable?, .instance_variable?, .type_declaration?, .enum_member?
            reason = node.kind.include? || node.kind.require? ? ProjectDeclarationUnknownReason::UnexpandedHook : ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax
            record_unknown(node.ref, reason, lexical_owner)
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          else
            # The non-scope scan is solely a declaration/macro barrier scan;
            # nested executable syntax never becomes a lexical owner.
            push_children(stack, node.children, lexical_owner, visibility, NominalSourceWalkMode::NonDeclarationScan)
          end
        end
      end

      # A complete parser tree should be rooted, but an orphaned declaration
      # producer is still an explicit barrier rather than an invisible fact.
      @nodes.each do |node|
        next if visited.includes?(node.ref)
        next unless declaration_bearing_or_hook?(node.kind) || !source_inventory_kind_classified?(node.kind)
        reason = node.kind.macro_expression? || node.kind.macro_output_expression? ? ProjectDeclarationUnknownReason::UnexpandedMacro : ProjectDeclarationUnknownReason::UnvisitedDeclarationSyntax
        record_unknown(node.ref, reason, nil)
      end
    end

    private def append_require_event(ref : NodeRef) : Nil
      ensure_capacity!(@max_require_edges, @require_refs.size.to_i64 + 1_i64)
      ensure_capacity!(@max_events, @events.size.to_i64 + 1_i64)
      @require_refs << ref
      legacy_ordinal = next_source_event_ordinal
      @events << NominalCapturedEvent.new(nil, ref, legacy_ordinal)
      append_source_event(
        NominalCapturedSourceEvent.new(
          nil,
          ref,
          nil,
          next_source_capture_event_ordinal,
          next_full_source_event_ordinal,
          legacy_ordinal
        )
      )
    end

    private def append_declaration_event(fact : NominalCapturedSourceDeclarationFact, legacy_ordinal : Int32?) : Nil
      append_source_event(
        NominalCapturedSourceEvent.new(
          fact,
          nil,
          nil,
          next_source_capture_event_ordinal,
          next_full_source_event_ordinal,
          legacy_ordinal
        )
      )
    end

    private def append_source_event(event : NominalCapturedSourceEvent) : Nil
      node_limit = @max_nodes || @tree.node_count
      raise NominalInventoryBudgetExceeded.new if @source_events.size.to_i64 >= node_limit
      @source_events << event
    end

    private def record_unknown(
      ref : NodeRef,
      reason : ProjectDeclarationUnknownReason,
      lexical_owner_ref : NodeRef?,
    ) : Nil
      return if @source_unknown_refs.includes?(ref)
      node_limit = @max_nodes || @tree.node_count
      raise NominalInventoryBudgetExceeded.new if @source_events.size.to_i64 >= node_limit
      @source_unknown_refs.add(ref)
      unknown = NominalCapturedSourceUnknownFact.new(ref, reason, lexical_owner_ref)
      @source_events << NominalCapturedSourceEvent.new(
        nil,
        nil,
        unknown,
        next_source_capture_event_ordinal,
        nil,
        nil
      )
    end

    private def next_source_capture_event_ordinal : Int32
      raise NominalInventoryBudgetExceeded.new if @source_events.size >= Int32::MAX
      @source_events.size.to_i32
    end

    private def declaration_bearing_or_hook?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::ModuleDef,
        SyntaxNodeKind::ClassDef,
        SyntaxNodeKind::EnumDef,
        SyntaxNodeKind::FunctionDef,
        SyntaxNodeKind::MethodDef,
        SyntaxNodeKind::TypeAlias,
        SyntaxNodeKind::Include,
        SyntaxNodeKind::Require,
        SyntaxNodeKind::MacroExpression,
        SyntaxNodeKind::MacroOutputExpression,
        SyntaxNodeKind::Call,
        SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::If,
        SyntaxNodeKind::Unless,
        SyntaxNodeKind::Case,
        SyntaxNodeKind::WhenArm,
        SyntaxNodeKind::BeginRescue,
        SyntaxNodeKind::BeginEnsure,
        SyntaxNodeKind::ExceptionHandler,
        SyntaxNodeKind::While,
        SyntaxNodeKind::Until,
        SyntaxNodeKind::VisibilityModifier,
        SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::TypeDeclaration,
        SyntaxNodeKind::EnumMember,
        SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::MultiAssign
      )
    end

    # This is an exhaustive accounting list, not a syntax admission list. A
    # future SyntaxNodeKind is unclassified until this collector decides how
    # the source walk accounts for it; the walk then emits Unknown even when
    # that node is a leaf.
    private def source_inventory_kind_classified?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::Nop,
        SyntaxNodeKind::Expressions,
        SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var,
        SyntaxNodeKind::Call,
        SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::Block,
        SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::If,
        SyntaxNodeKind::While,
        SyntaxNodeKind::FunctionDef,
        SyntaxNodeKind::FunctionSignature,
        SyntaxNodeKind::Parameter,
        SyntaxNodeKind::TypeName,
        SyntaxNodeKind::FunctionBody,
        SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Require,
        SyntaxNodeKind::Path,
        SyntaxNodeKind::PathSegment,
        SyntaxNodeKind::TypeParameterList,
        SyntaxNodeKind::TypeParameter,
        SyntaxNodeKind::NominalBody,
        SyntaxNodeKind::EnumBody,
        SyntaxNodeKind::EnumMember,
        SyntaxNodeKind::ModuleDef,
        SyntaxNodeKind::ClassDef,
        SyntaxNodeKind::EnumDef,
        SyntaxNodeKind::VisibilityModifier,
        SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::TypeDeclaration,
        SyntaxNodeKind::TypedLocalDeclaration,
        SyntaxNodeKind::MethodDef,
        SyntaxNodeKind::MethodSignature,
        SyntaxNodeKind::MethodParameter,
        SyntaxNodeKind::InstanceVariableParameter,
        SyntaxNodeKind::MethodBody,
        SyntaxNodeKind::Unless,
        SyntaxNodeKind::Or,
        SyntaxNodeKind::Return,
        SyntaxNodeKind::MethodSelfReceiver,
        SyntaxNodeKind::SelfType,
        SyntaxNodeKind::And,
        SyntaxNodeKind::Ternary,
        SyntaxNodeKind::NilableType,
        SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::ParameterDefault,
        SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast,
        SyntaxNodeKind::ShorthandBlock,
        SyntaxNodeKind::ImplicitBlockReceiver,
        SyntaxNodeKind::GenericType,
        SyntaxNodeKind::Case,
        SyntaxNodeKind::WhenArm,
        SyntaxNodeKind::WhenHeader,
        SyntaxNodeKind::WhenBody,
        SyntaxNodeKind::ElseArm,
        SyntaxNodeKind::UnionType,
        SyntaxNodeKind::GroupedType,
        SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral,
        SyntaxNodeKind::ArrayLiteral,
        SyntaxNodeKind::IsAPredicate,
        SyntaxNodeKind::CharLiteral,
        SyntaxNodeKind::MethodKeywordSeparator,
        SyntaxNodeKind::ProcLiteral,
        SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::ProcLiteralParameter,
        SyntaxNodeKind::ProcLiteralBody,
        SyntaxNodeKind::Break,
        SyntaxNodeKind::Next,
        SyntaxNodeKind::NamedArgument,
        SyntaxNodeKind::TypeAlias,
        SyntaxNodeKind::BeginRescue,
        SyntaxNodeKind::RescueArm,
        SyntaxNodeKind::RescueTypeList,
        SyntaxNodeKind::RangeLiteral,
        SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::GenericApplication,
        SyntaxNodeKind::MethodBlockParameter,
        SyntaxNodeKind::ProcType,
        SyntaxNodeKind::ProcTypeInputs,
        SyntaxNodeKind::NamedTypeArgument,
        SyntaxNodeKind::WhenImplicitReceiver,
        SyntaxNodeKind::Include,
        SyntaxNodeKind::SymbolLiteral,
        SyntaxNodeKind::WildcardType,
        SyntaxNodeKind::Yield,
        SyntaxNodeKind::BeginEnsure,
        SyntaxNodeKind::EnsureArm,
        SyntaxNodeKind::Cast,
        SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::NonemptyHashLiteral,
        SyntaxNodeKind::InterpolatedString,
        SyntaxNodeKind::StringInterpolationText,
        SyntaxNodeKind::StringInterpolationExpression,
        SyntaxNodeKind::ExceptionHandler,
        SyntaxNodeKind::ExceptionElseArm,
        SyntaxNodeKind::ExceptionEnsureArm,
        SyntaxNodeKind::Until,
        SyntaxNodeKind::MultiAssign,
        SyntaxNodeKind::PointerOf,
        SyntaxNodeKind::MacroExpression,
        SyntaxNodeKind::MacroOutputExpression
      )
    end

    private def record_source_declaration(
      node : SyntaxNode,
      lexical_owner_ref : NodeRef?,
      visibility : DeclarationVisibility?,
      nominal_fact : NominalDeclarationFact?,
    ) : NominalCapturedSourceDeclarationFact
      declaration_kind = case node.kind
                         when .module_def? then ProjectDeclarationKind::Module
                         when .enum_def?   then ProjectDeclarationKind::Enum
                         when .class_def?
                           node.is_struct ? ProjectDeclarationKind::Struct : ProjectDeclarationKind::Class
                         when .function_def? then ProjectDeclarationKind::Function
                         when .method_def?   then ProjectDeclarationKind::Method
                         else                     raise ArgumentError.new("source declaration node has an unsupported kind")
                         end

      callable_owner = if node.kind.function_def? || node.kind.method_def?
                         lexical_owner_ref ? ProjectDeclarationCallableOwnerCategory::Nominal : ProjectDeclarationCallableOwnerCategory::Root
                       else
                         ProjectDeclarationCallableOwnerCategory::NotCallable
                       end
      receiver_ref = if node.kind.method_def?
                       node.children.find { |child_ref| @tree.resolve(child_ref).kind.method_self_receiver? }
                     end
      receiver_category = if node.kind.method_def? && lexical_owner_ref
                            receiver_ref ? ProjectDeclarationReceiverCategory::ExplicitSelf : ProjectDeclarationReceiverCategory::ImplicitSelf
                          else
                            ProjectDeclarationReceiverCategory::None
                          end
      signature_ref = node.children.find do |child_ref|
        child_kind = @tree.resolve(child_ref).kind
        child_kind.function_signature? || child_kind.method_signature?
      end
      generic_parameter_list_ref = if fact = nominal_fact
                                     fact.generic_header.try(&.source_ref)
                                   else
                                     node.children.find { |child_ref| @tree.resolve(child_ref).kind.type_parameter_list? }
                                   end
      name_path_ref = nominal_fact.try(&.name_path_ref)
      name = if nominal_fact
               nominal_fact.path.names.join("::")
             else
               node.name || raise ArgumentError.new("callable declaration is missing its name")
             end
      source_visibility = if visibility.nil?
                            ProjectDeclarationVisibility::Public
                          elsif visibility.private?
                            ProjectDeclarationVisibility::Private
                          else
                            ProjectDeclarationVisibility::Protected
                          end

      NominalCapturedSourceDeclarationFact.new(
        node.ref,
        node.kind,
        declaration_kind,
        callable_owner,
        receiver_category,
        lexical_owner_ref,
        name,
        node.span,
        node.name_span,
        source_visibility,
        name_path_ref,
        signature_ref,
        receiver_ref,
        generic_parameter_list_ref,
        nominal_fact
      )
    end

    private def next_source_event_ordinal : Int32
      value = @next_source_event_ordinal
      @next_source_event_ordinal += 1
      value
    end

    private def next_full_source_event_ordinal : Int32
      value = @next_full_source_event_ordinal
      raise NominalInventoryBudgetExceeded.new if value == Int32::MAX
      @next_full_source_event_ordinal += 1
      value
    end

    private def push_children(
      stack : Array(Tuple(NodeRef, NodeRef?, DeclarationVisibility?, NominalSourceWalkMode)),
      children : Array(NodeRef),
      lexical_owner : NodeRef?,
      visibility : DeclarationVisibility?,
      mode : NominalSourceWalkMode,
    ) : Nil
      (children.size - 1).downto(0) do |index|
        stack << {children[index], lexical_owner, visibility, mode}
      end unless children.empty?
    end

    private def ensure_capacity!(limit : Int64?, needed : Int64) : Nil
      raise NominalInventoryBudgetExceeded.new if limit && needed > limit
    end

    private def record_declaration(node : SyntaxNode, lexical_owner_ref : NodeRef?, visibility : DeclarationVisibility?) : NominalDeclarationFact
      name_path_ref = node.children.first
      path = @paths[name_path_ref]?
      raise ArgumentError.new("nominal declaration is missing its indexed name path") unless path

      type_parameters = node.children.find do |child_ref|
        @tree.resolve(child_ref).kind.type_parameter_list?
      end
      generic_header = if type_parameter_ref = type_parameters
                         parameter_list = @tree.resolve(type_parameter_ref)
                         names = parameter_list.children.compact_map { |ref| @tree.resolve(ref).name }
                         raise ArgumentError.new("type parameter list contains an unnamed parameter") unless names.size == parameter_list.children.size
                         NominalGenericHeader.new(type_parameter_ref, names)
                       end

      has_superclass = false
      has_enum_base = false
      node.children[1...-1].each do |child_ref|
        child = @tree.resolve(child_ref)
        next unless child.kind.path?
        if node.kind.class_def?
          has_superclass = true
        elsif node.kind.enum_def?
          has_enum_base = true
        end
      end

      kind = if node.kind.module_def?
               NominalKind::Module
             elsif node.kind.enum_def?
               NominalKind::Enum
             elsif node.is_struct
               NominalKind::Struct
             else
               NominalKind::Class
             end

      fact = NominalDeclarationFact.new(
        node.ref,
        name_path_ref,
        node.span,
        kind,
        node.is_abstract,
        lexical_owner_ref,
        @next_ordinal,
        path,
        generic_header,
        has_superclass,
        has_enum_base,
        visibility
      )
      @next_ordinal += 1
      @declarations << fact
      fact
    end
  end
end
