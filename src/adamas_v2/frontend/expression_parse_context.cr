module AdamasV2
  # Per-invocation boundary state for ambiguous trailing `do` blocks. Command
  # arguments defer attachment to their enclosing command call; explicit
  # grouping and block bodies start a fresh expression boundary.
  private enum DoAttachmentBoundary
    AttachHere
    DeferToEnclosingCall
  end

  private struct ExpressionParseContext
    @boundary : DoAttachmentBoundary
    @attach_call_block : Proc(NodeRef, NodeRef)?

    def initialize(
      @boundary : DoAttachmentBoundary = DoAttachmentBoundary::AttachHere,
      @attach_call_block : Proc(NodeRef, NodeRef)? = nil,
    )
    end

    def defer_to_enclosing_call : self
      self.class.new(DoAttachmentBoundary::DeferToEnclosingCall, @attach_call_block)
    end

    def fresh_expression_boundary : self
      self.class.new(DoAttachmentBoundary::AttachHere, @attach_call_block)
    end

    def attach_call_block(expression : NodeRef) : NodeRef
      return expression if @boundary == DoAttachmentBoundary::DeferToEnclosingCall
      return expression unless attachment = @attach_call_block

      attachment.call(expression)
    end
  end
end
