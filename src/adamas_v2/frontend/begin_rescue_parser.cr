module AdamasV2
  # Keeps explicit-begin entry authorization separate from the shared
  # exception-clause grammar. Once admitted, all body and suffix forms flow
  # through the common statement and clause parsers.
  private class BeginRescueParser
    @session : ParseSession
    @bodies : StatementBodyParser
    @clauses : ExceptionClauseParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @bodies = StatementBodyParser.new(@session)
      @clauses = ExceptionClauseParser.new(@session)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(
      keyword : ParseToken,
      entry : BeginRescueEntry,
      statements : StatementContinuation,
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "begin" && keyword.span.start_byte == entry.begin_start_byte
        @session.unsupported(keyword.span, "Begin/rescue requires its source-owned entry token")
      end
      validate_entry!(keyword, entry)

      @session.consume_item
      @session.with_nesting(keyword.span, "begin handler") do
        context = entry.kind.proc_assignment_rhs? ? StatementContext::ProcBody : StatementContext::MethodBody
        protected_sequence = @bodies.parse_until_exception_boundary(
          statements,
          "begin",
          context,
          StatementSlot::ExceptionBody
        )
        @clauses.parse_explicit(keyword, protected_sequence, statements, context)
      end
    end

    private def validate_entry!(keyword : ParseToken, entry : BeginRescueEntry) : Nil
      valid = case entry.kind
              when .direct_method_body?
                entry.statement_slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody) &&
                  entry.statement_start_byte == entry.begin_start_byte &&
                  entry.target_name.nil? && entry.call_block_start_byte.nil?
              when .call_block_assignment_rhs?
                if target = entry.target_name
                  if opening = entry.call_block_start_byte
                    entry.statement_slot == StatementSlot::CallBlockBody &&
                      @layout.valid_identifier_spelling?(target, allow_suffix: false) &&
                      entry.statement_start_byte < keyword.span.start_byte &&
                      opening < entry.statement_start_byte
                  else
                    false
                  end
                else
                  false
                end
              when .proc_assignment_rhs?
                target = entry.target_name
                entry.statement_slot == StatementSlot::ProcLiteralBody && target &&
                  @layout.valid_identifier_spelling?(target, allow_suffix: false) &&
                  entry.statement_start_byte < keyword.span.start_byte && entry.call_block_start_byte.nil?
              else
                false
              end
      @session.unsupported(keyword.span, "Begin/rescue entry facts do not match an admitted parser slot") unless valid
    end
  end
end
