module AdamasV2
  # Per-invocation boundary state for ambiguous trailing `do` blocks. Command
  # arguments defer attachment to their enclosing command call; explicit
  # grouping and block bodies start a fresh expression boundary.
  private enum DoAttachmentBoundary
    AttachHere
    DeferToEnclosingCall
  end

  # Macro names are classified as locals within one expression invocation.
  # This mode travels with immutable recursive context instead of living on
  # ParseSession, so the closing marker naturally restores ordinary parsing.
  private enum MacroNameMode
    Ordinary
    MacroExpression
  end

  private struct ExpressionParseContext
    @boundary : DoAttachmentBoundary
    @attach_call_block : Proc(NodeRef, ExpressionParseContext, NodeRef)?
    @macro_name_mode : MacroNameMode
    @macro_statement_continuation : ContextualStatementContinuation?
    @ternary_arm : Bool
    @argument_root_byte : Int64?
    @defer_noncall_brace_to_enclosing_call : Bool

    def initialize(
      @boundary : DoAttachmentBoundary = DoAttachmentBoundary::AttachHere,
      @attach_call_block : Proc(NodeRef, ExpressionParseContext, NodeRef)? = nil,
      @macro_name_mode : MacroNameMode = MacroNameMode::Ordinary,
      @macro_statement_continuation : ContextualStatementContinuation? = nil,
      @ternary_arm : Bool = false,
      @argument_root_byte : Int64? = nil,
      @defer_noncall_brace_to_enclosing_call : Bool = false,
    )
    end

    def defer_to_enclosing_call : self
      self.class.new(DoAttachmentBoundary::DeferToEnclosingCall, @attach_call_block, @macro_name_mode, @macro_statement_continuation, @ternary_arm, @argument_root_byte, @defer_noncall_brace_to_enclosing_call)
    end

    def fresh_expression_boundary : self
      self.class.new(DoAttachmentBoundary::AttachHere, @attach_call_block, @macro_name_mode, @macro_statement_continuation, @ternary_arm, @argument_root_byte)
    end

    # A named value in a command call may leave a following brace block for
    # that command when the value itself is not a callable expression. A bare
    # call still gets the brace in ExpressionParser before this fallback runs.
    def for_command_named_argument_value : self
      self.class.new(DoAttachmentBoundary::DeferToEnclosingCall, @attach_call_block, @macro_name_mode,
        @macro_statement_continuation, @ternary_arm, @argument_root_byte, true)
    end

    def defers_do_blocks? : Bool
      @boundary.defer_to_enclosing_call?
    end

    def defer_noncall_brace_to_enclosing_call? : Bool
      @defer_noncall_brace_to_enclosing_call
    end

    def with_argument_root_byte(root_byte : Int64) : self
      self.class.new(@boundary, @attach_call_block, @macro_name_mode, @macro_statement_continuation, @ternary_arm, root_byte, @defer_noncall_brace_to_enclosing_call)
    end

    # Pin suppresses keyword-as-type-declaration classification across the
    # complete recursive parse of both ternary arms. Carry that boundary as
    # immutable expression context so nested operators inherit it; named-call
    # labels continue through their dedicated argument-key parser.
    def for_ternary_arm : self
      self.class.new(@boundary, @attach_call_block, @macro_name_mode, @macro_statement_continuation, true, @argument_root_byte, @defer_noncall_brace_to_enclosing_call)
    end

    def ternary_arm? : Bool
      @ternary_arm
    end

    def argument_root_byte : Int64?
      @argument_root_byte
    end

    def macro_names? : Bool
      @macro_name_mode.macro_expression?
    end

    def for_macro_expression(statements : ContextualStatementContinuation) : self
      self.class.new(@boundary, @attach_call_block, MacroNameMode::MacroExpression, statements, @ternary_arm, @argument_root_byte, @defer_noncall_brace_to_enclosing_call)
    end

    def with_call_block_attachment(attachment : Proc(NodeRef, ExpressionParseContext, NodeRef)?) : self
      self.class.new(@boundary, attachment, @macro_name_mode, @macro_statement_continuation, @ternary_arm, @argument_root_byte, @defer_noncall_brace_to_enclosing_call)
    end

    # Condition parsers may inherit macro name classification and statement
    # routing without inheriting the enclosing statement's call-block grant.
    def without_call_block_attachment : self
      with_call_block_attachment(nil)
    end

    def statement_continuation_or(fallback : StatementContinuation) : StatementContinuation
      if continuation = @macro_statement_continuation
        ->(context : StatementContext, slot : StatementSlot) { continuation.call(context, slot, self) }
      else
        fallback
      end
    end

    def attach_call_block(expression : NodeRef) : NodeRef
      return expression if @boundary == DoAttachmentBoundary::DeferToEnclosingCall
      return expression unless attachment = @attach_call_block

      attachment.call(expression, self)
    end
  end

  private alias ContextualStatementContinuation = Proc(StatementContext, StatementSlot, ExpressionParseContext, NodeRef)
  private alias NotOperandFinisher = Proc(NodeRef, ExpressionParseContext, NodeRef)
end
