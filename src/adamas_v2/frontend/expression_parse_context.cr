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

    def initialize(
      @boundary : DoAttachmentBoundary = DoAttachmentBoundary::AttachHere,
      @attach_call_block : Proc(NodeRef, ExpressionParseContext, NodeRef)? = nil,
      @macro_name_mode : MacroNameMode = MacroNameMode::Ordinary,
      @macro_statement_continuation : ContextualStatementContinuation? = nil,
    )
    end

    def defer_to_enclosing_call : self
      self.class.new(DoAttachmentBoundary::DeferToEnclosingCall, @attach_call_block, @macro_name_mode, @macro_statement_continuation)
    end

    def fresh_expression_boundary : self
      self.class.new(DoAttachmentBoundary::AttachHere, @attach_call_block, @macro_name_mode, @macro_statement_continuation)
    end

    def macro_names? : Bool
      @macro_name_mode.macro_expression?
    end

    def for_macro_expression(statements : ContextualStatementContinuation) : self
      self.class.new(@boundary, @attach_call_block, MacroNameMode::MacroExpression, statements)
    end

    def with_call_block_attachment(attachment : Proc(NodeRef, ExpressionParseContext, NodeRef)?) : self
      self.class.new(@boundary, attachment, @macro_name_mode, @macro_statement_continuation)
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
