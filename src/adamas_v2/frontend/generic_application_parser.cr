module AdamasV2
  # Expression-only seam from an already parsed constant Path into the
  # shared generic delimiter parser. Lowercase direct-call dispatch is kept
  # outside this helper.
  private class GenericApplicationParser
    @session : ParseSession
    @types : TypeParser

    def initialize(@session : ParseSession, @types : TypeParser)
    end

    def after_path(base : NodeRef) : NodeRef
      opener = @session.peek_after_ignored(0).as?(ParseToken)
      return base unless opener && opener.kind.left_paren?

      @types.parse_value_application(base)
    end
  end
end
