module AdamasV2
  private enum NominalBodyOwnerKind
    Module
    Class
    Struct
  end

  private enum StatementContext
    TopLevel
    NominalBody
    ControlBody
    FunctionBody
    MethodBody
    ProcBody
  end

  # StatementContext controls existing method/function behavior. StatementSlot
  # records scoped statement admission, including Case and implicit-block entry.
  private enum StatementSlot
    Disabled
    TopLevel
    DirectMethodBody
    DirectVisibilityMethodBody
    ControlBody
    WhileBody
    CaseControlThenBody
    CallBlockBody
    CaseArmBody
    DirectSelfCaseMethodBody
    DirectSelfCaseArmBody
    VisibilityCaseArmBody
    VisibilitySelfCaseMethodBody
    VisibilitySelfCaseArmBody
    ProcLiteralBody
    BeginEnsureBody
  end

  private enum StatementBodyTerminator
    EndKeyword
    RightBrace
  end

  # One statement-local permission to select an indexed write instead of an
  # indexed read. It is minted at ParserRun.parse_statement's actual entry,
  # never by a recursive expression callback at its current cursor position.
  private class IndexWriteStatementGrant
    getter origin_start_byte : Int64
    getter allows_call_block_body : Bool

    @consumed : Bool

    def initialize(@origin_start_byte : Int64, @allows_call_block_body : Bool)
      @consumed = false
    end

    def claim!(receiver_start_byte : Int64) : Bool
      return false if @consumed || receiver_start_byte != @origin_start_byte

      @consumed = true
      true
    end

    def consumed? : Bool
      @consumed
    end
  end

  # One statement-local permission for an already-classified implicit call to
  # own a following do block. It is minted only at a direct MethodBody
  # statement and can be consumed only by the call at that statement's start.
  private class DirectMethodBodyCallBlockGrant
    getter origin_start_byte : Int64

    @consumed : Bool

    def initialize(@origin_start_byte : Int64)
      @consumed = false
    end

    def claim!(call_start_byte : Int64) : Bool
      return false if @consumed || call_start_byte != @origin_start_byte

      @consumed = true
      true
    end
  end

  # One-shot permission for a ParenthesizedDirect brace call block used as the
  # complete RHS of a local assignment statement in an existing CallBlockBody.
  # The assignment parser binds the RHS start after '='; the expression parser
  # can claim it only for that root call and the same enclosing do-block.
  private class CallBlockBodyAssignmentBraceGrant
    getter statement_start_byte : Int64
    getter enclosing_block_start_byte : Int64

    @rhs_start_byte : Int64?
    @consumed : Bool

    def initialize(@statement_start_byte : Int64, @enclosing_block_start_byte : Int64)
      @rhs_start_byte = nil
      @consumed = false
    end

    def bind_rhs!(statement_start_byte : Int64, enclosing_block_start_byte : Int64, rhs_start_byte : Int64) : Bool
      return false if @consumed || !@rhs_start_byte.nil?
      return false unless statement_start_byte == @statement_start_byte &&
                          enclosing_block_start_byte == @enclosing_block_start_byte

      @rhs_start_byte = rhs_start_byte
      true
    end

    def claim!(call_start_byte : Int64, enclosing_block_start_byte : Int64) : Bool
      return false if @consumed || @rhs_start_byte != call_start_byte ||
                      enclosing_block_start_byte != @enclosing_block_start_byte

      @consumed = true
      true
    end
  end

  # One-shot permission for a brace CallWithBlock to be attached only to the
  # complete expression selected by a direct ProcLiteralBody statement (or
  # the exact RHS selected by its plain local assignment parser).
  private class ProcBodyBraceCallBlockGrant
    getter expression_start_byte : Int64

    @consumed : Bool

    def initialize(@expression_start_byte : Int64)
      @consumed = false
    end

    def claim!(call_start_byte : Int64) : Bool
      return false if @consumed || call_start_byte != @expression_start_byte

      @consumed = true
      true
    end
  end

  # One-shot permission for a brace CallWithBlock to attach only to the root
  # expression selected by a direct MethodBody statement parser.
  private class MethodBodyBraceCallBlockGrant
    getter expression_start_byte : Int64

    @consumed : Bool

    def initialize(@expression_start_byte : Int64)
      @consumed = false
    end

    def claim!(call_start_byte : Int64) : Bool
      return false if @consumed || call_start_byte != @expression_start_byte

      @consumed = true
      true
    end
  end

  # One-shot permission for a prefix value If as the complete RHS of one
  # simple local assignment in an eligible direct-self nominal method body.
  # The enclosing method identity is installed separately by MethodParser;
  # this grant binds that identity to the exact statement, target, and RHS.
  private class AssignmentRhsIfGrant
    getter method_start_byte : Int64
    getter statement_start_byte : Int64
    getter target_name : String
    getter rhs_if_start_byte : Int64

    @consumed : Bool

    def initialize(
      @method_start_byte : Int64,
      @statement_start_byte : Int64,
      @target_name : String,
      @rhs_if_start_byte : Int64,
    )
      @consumed = false
    end

    def claim!(
      method_start_byte : Int64?,
      statement_start_byte : Int64,
      target_name : String,
      rhs_start_byte : Int64,
    ) : Bool
      return false if @consumed || method_start_byte != @method_start_byte ||
                      statement_start_byte != @statement_start_byte ||
                      target_name != @target_name || rhs_start_byte != @rhs_if_start_byte

      @consumed = true
      true
    end

    def consumed? : Bool
      @consumed
    end
  end

  private alias StatementContinuation = Proc(StatementContext, StatementSlot, NodeRef)
  private alias ExpressionContinuation = Proc(StatementContext, NodeRef)
  private alias CaseSubjectContinuation = Proc(StatementContext, NodeRef)

  private enum BeginRescueEntryKind
    DirectMethodBody
    CallBlockAssignmentRhs
    ProcAssignmentRhs
  end

  # Immutable facts for one parser entry. The entry never flows into recursive
  # expression parsing; BeginRescueParser consumes it only for this construct.
  private struct BeginRescueEntry
    getter kind : BeginRescueEntryKind
    getter begin_start_byte : Int64
    getter statement_start_byte : Int64
    getter statement_slot : StatementSlot
    getter target_name : String?
    getter call_block_start_byte : Int64?

    def initialize(
      @kind : BeginRescueEntryKind,
      @begin_start_byte : Int64,
      @statement_start_byte : Int64,
      @statement_slot : StatementSlot,
      @target_name : String? = nil,
      @call_block_start_byte : Int64? = nil,
    )
    end
  end

  enum ParseStatus
    Complete
    Rejected
    Unsupported
    BudgetExceeded
  end

  enum ParseIssueCode
    InvalidEncoding
    LexicalError
    LeadingZeroInteger
    UnexpectedToken
    ExpectedExpression
    ExpectedRightParen
    SelfInitialization
    InvalidAssignmentTarget
    UnsupportedSyntax
    IntegerOutOfRange
    NestingLimit
    NodeLimit
    AstDepthLimit
  end

  class ParseIssue
    getter code : ParseIssueCode
    getter message : String
    getter range : SourceSpan | RawByteRange

    def initialize(@code : ParseIssueCode, @message : String, @range : SourceSpan | RawByteRange)
    end
  end

  struct ParseBudget
    getter max_nesting : Int32
    getter max_nodes : Int32
    getter max_ast_depth : Int32

    def initialize(@max_nesting : Int32 = 128, @max_nodes : Int32 = 100_000, @max_ast_depth : Int32 = 256)
      raise ArgumentError.new("parse budgets must be positive") if @max_nesting <= 0 || @max_nodes <= 0 || @max_ast_depth <= 0
    end
  end

  class ParseResult
    getter revision : SourceRevision
    getter status : ParseStatus
    getter issue : ParseIssue?
    getter tree : SyntaxTree?

    def initialize(@revision : SourceRevision, @status : ParseStatus, @issue : ParseIssue?, @tree : SyntaxTree?)
      if @status.complete? != !@tree.nil?
        raise ArgumentError.new("only a complete parse result may expose a syntax tree")
      end
      if @status.complete? != @issue.nil?
        raise ArgumentError.new("complete results have no issue and failed results require one")
      end
      if syntax_tree = @tree
        unless syntax_tree.revision.id == @revision.id
          raise ArgumentError.new("parse result and syntax tree revisions must match")
        end
      end
      if parse_issue = @issue
        parse_issue.range.validate_for!(@revision)
      end
    end

    def root : NodeRef?
      @tree.try(&.root)
    end
  end

  enum ParseBindingState
    Initializing
    Bound
  end

  class ParserAbort < Exception
    getter status : ParseStatus
    getter issue : ParseIssue

    def initialize(@status : ParseStatus, @issue : ParseIssue)
      super(@issue.message)
    end
  end

  class SyntaxArenaBuilder
    getter arena_id : ArenaId

    @nodes : Array(SyntaxNode)
    @depths : Array(Int32)
    @contains_receiver_shorthand_marker : Array(Bool)

    def initialize(@revision : SourceRevision, @budget : ParseBudget)
      @arena_id = ArenaId.create(@revision, "syntax")
      @nodes = [] of SyntaxNode
      @depths = [] of Int32
      @contains_receiver_shorthand_marker = [] of Bool
    end

    def append(
      kind : SyntaxNodeKind,
      span : SourceSpan,
      name : String? = nil,
      value : String? = nil,
      children : Array(NodeRef) = [] of NodeRef,
      call_form : CallForm? = nil,
      name_span : SourceSpan? = nil,
      path_is_absolute : Bool = false,
      is_struct : Bool = false,
      is_abstract : Bool = false,
      visibility : DeclarationVisibility? = nil,
      end_span : SourceSpan? = nil,
      integer_literal : IntegerLiteralPayload? = nil,
      block_parameters : Array(BlockParameterMetadata) = [] of BlockParameterMetadata,
      header_span : SourceSpan? = nil,
    ) : NodeRef
      span.validate_for!(@revision)
      if @nodes.size >= @budget.max_nodes
        fail_budget(ParseIssueCode::NodeLimit, "syntax node budget exceeded", span)
      end

      depth = 1
      contains_receiver_shorthand_marker = kind.in?(SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::ImplicitBlockReceiver)
      children.each do |child|
        child.validate_for!(@arena_id, @nodes.size.to_i64)
        depth = Math.max(depth, @depths[child.index.to_i32] + 1)
        contains_receiver_shorthand_marker ||= @contains_receiver_shorthand_marker[child.index.to_i32]
      end
      if depth > @budget.max_ast_depth
        fail_budget(ParseIssueCode::AstDepthLimit, "published AST depth budget exceeded", span)
      end

      ref = NodeRef.new(@arena_id, @nodes.size.to_i64)
      @nodes << SyntaxNode.new(ref, kind, span, name, value, children, call_form, name_span, path_is_absolute, is_struct, is_abstract, visibility, end_span, integer_literal, block_parameters, header_span)
      @depths << depth
      @contains_receiver_shorthand_marker << contains_receiver_shorthand_marker
      ref
    end

    def span_for(ref : NodeRef) : SourceSpan
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].span
    end

    # Return one immutable node through its source-arena handle. Grammar
    # admission must not snapshot the full arena just to inspect a signature.
    def node_for(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    # The pre-publication ownership pass receives a stable view of the arena;
    # callers cannot mutate the builder's append-only node storage.
    def nodes_snapshot : Array(SyntaxNode)
      @nodes.dup
    end

    def bare_call?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      node.kind.call? && node.children.empty?
    end

    def call_expression?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.call?
    end

    # Distinguishes command-call candidates from completed calls. A childless
    # ParenthesizedDirect call is a complete expression, while only a plain
    # implicit call or receiver call can absorb an adjacent signed/splat token.
    def unparenthesized_command_call?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      return false unless node.kind.call?

      case node.call_form
      when CallForm::Implicit
        node.children.empty?
      when CallForm::Receiver
        node.children.size == 1
      else
        false
      end
    end

    def nominal_constant_rhs?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      return true if node.kind.in?(SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::NumberLiteral,
                       SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::Path)

      if node.kind.tuple_literal?
        return !node.children.empty? && node.children.all? { |child| nominal_constant_rhs?(child) }
      end

      node.kind.call? && node.call_form == CallForm::Implicit && node.children.empty?
    end

    def valid_nominal_constant_path?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      return false unless node.kind.path?

      children = node.children.map { |child| @nodes[child.index.to_i32] }
      SyntaxSourceLayout.new(@revision).valid_constant_path_layout?(node, children)
    end

    def path_node?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.path?
    end

    # Read only the selected type root and, for NilableType, its single child.
    # validated_node checks arena/index bounds without exposing mutable storage.
    def path_or_one_nilable_path?(ref : NodeRef) : Bool
      node = validated_node(ref)
      return true if node.kind.path?
      return false unless node.kind.nilable_type? && node.children.size == 1

      validated_node(node.children.first).kind.path?
    end

    def local_variable?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.var?
    end

    def number_literal?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.number_literal?
    end

    def receiver_call?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      node.receiver_call_block_owner?
    end

    def implicit_call_without_arguments?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      node.kind.call? && node.call_form == CallForm::Implicit && node.children.empty?
    end

    def parenthesized_direct_call_with_one_argument?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      node.kind.call? && node.call_form == CallForm::ParenthesizedDirect && node.children.size == 1
    end

    def index_write_call?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      node.kind.call? && node.call_form.try(&.index_write?) == true
    end

    def call_with_block?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.call_with_block?
    end

    def contains_receiver_shorthand_marker?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @contains_receiver_shorthand_marker[ref.index.to_i32]
    end

    def parenthesized_expression?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.expressions_paren?
    end

    # True only for a HashLiteral or the existing one-child grouping wrapper
    # around one. Do not search through calls, returns, assignments, or other
    # expressions: their authored child slots have independent permissions.
    def empty_typed_hash_expression?(ref : NodeRef) : Bool
      node = validated_node(ref)
      while node.kind.expressions_paren?
        return false unless node.children.size == 1
        ref = node.children.first
        node = validated_node(ref)
      end
      node.kind.hash_literal?
    end

    # Case subjects have one additional source slot: a local assignment may
    # wrap the subject expression. Keep this special case separate so an
    # arbitrary assignment/call descendant is never mistaken for the hash.
    def empty_typed_hash_case_subject?(ref : NodeRef) : Bool
      node = validated_node(ref)
      if node.kind.assign? && node.children.size == 2
        ref = node.children[1]
      end
      empty_typed_hash_expression?(ref)
    end

    def simple_relative_path?(ref : NodeRef) : Bool
      node = validated_node(ref)
      return false unless node.kind.path? && !node.path_is_absolute && node.children.size == 1
      segment = validated_node(node.children.first)
      segment.kind.path_segment?
    end

    # Inspect only a top-level operator-expression spine. Recursive expression
    # parses validate their own operands before a Call/Return can contain them,
    # while ordinary calls with a hash argument remain ordinary calls.
    def empty_typed_hash_operator_composition?(ref : NodeRef) : Bool
      pending = [ref]
      until pending.empty?
        current = pending.pop
        node = validated_node(current)
        operator_expression = node.kind.in?(SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not) ||
                              node.kind.call? && node.call_form.try(&.operator?) == true
        next unless operator_expression

        node.children.each do |child|
          return true if empty_typed_hash_expression?(child)
          child_node = validated_node(child)
          if child_node.kind.in?(SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not) ||
             child_node.kind.call? && child_node.call_form.try(&.operator?) == true
            pending << child
          end
        end
      end
      false
    end

    # ArrayLiteral follows the same narrow grouping/assignment recognition as
    # the typed-hash slice, but remains an independent decision and owner fact.
    def empty_typed_array_expression?(ref : NodeRef) : Bool
      node = validated_node(ref)
      while node.kind.expressions_paren?
        return false unless node.children.size == 1
        ref = node.children.first
        node = validated_node(ref)
      end
      node.kind.array_literal?
    end

    def empty_typed_array_case_subject?(ref : NodeRef) : Bool
      node = validated_node(ref)
      if node.kind.assign? && node.children.size == 2
        ref = node.children[1]
      end
      empty_typed_array_expression?(ref)
    end

    def empty_typed_array_operator_composition?(ref : NodeRef) : Bool
      pending = [ref]
      until pending.empty?
        current = pending.pop
        node = validated_node(current)
        operator_expression = node.kind.in?(SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not) ||
                              node.kind.call? && node.call_form.try(&.operator?) == true
        next unless operator_expression

        node.children.each do |child|
          return true if empty_typed_array_expression?(child)
          child_node = validated_node(child)
          if child_node.kind.in?(SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not) ||
             child_node.kind.call? && child_node.call_form.try(&.operator?) == true
            pending << child
          end
        end
      end
      false
    end

    def finish(root : NodeRef) : SyntaxTree
      SyntaxTree.new(@revision, @arena_id, root, @nodes)
    end

    private def fail_budget(code : ParseIssueCode, message : String, span : SourceSpan) : NoReturn
      raise ParserAbort.new(ParseStatus::BudgetExceeded, ParseIssue.new(code, message, span))
    end

    private def validated_node(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end
  end
end
