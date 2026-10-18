module AdamasV2
  # Owns the direct method-body Begin family. It parses a protected body once,
  # then dispatches on the source token after a real statement separator to
  # the existing rescue suffix or the bounded ensure form.
  private class BeginBodyFamilyParser
    @session : ParseSession
    @begin_rescue : BeginRescueParser
    @begin_rescue_body : BeginRescueBodyParser

    def initialize(
      @session : ParseSession,
      @begin_rescue : BeginRescueParser,
      @begin_rescue_body : BeginRescueBodyParser,
    )
    end

    def parse(
      keyword : ParseToken,
      entry : BeginRescueEntry,
      statements : StatementContinuation,
      protected_expression : ExpressionContinuation,
      rescue_return : Proc(ParseToken, NodeRef),
    ) : NodeRef
      validate_entry!(keyword, entry)
      @session.consume_item

      @session.with_nesting(keyword.span, "begin family") do
        require_separators!("begin must be followed by a separated protected statement")
        protected_nodes, clause = parse_protected_body(statements, protected_expression)

        case clause.value
        when "rescue"
          validate_rescue_protected_body!(protected_nodes)
          @begin_rescue.parse_rescue_suffix(keyword, entry, protected_nodes.first, rescue_return)
        when "ensure"
          validate_ensure_protected_body!(protected_nodes)
          ensure_keyword = consume_clause!(clause, "ensure")
          protected_body = body_node(protected_nodes)
          cleanup_body, ending = parse_ensure_body(statements)
          ensure_arm = @session.append(
            SyntaxNodeKind::EnsureArm,
            @session.source_span(ensure_keyword.span.start_byte, @session.span_for(cleanup_body).end_byte),
            children: [cleanup_body],
            header_span: ensure_keyword.span
          )
          @session.append(
            SyntaxNodeKind::BeginEnsure,
            @session.source_span(keyword.span.start_byte, ending.span.end_byte),
            children: [protected_body, ensure_arm],
            end_span: ending.span,
            header_span: keyword.span
          )
        when "end"
          if protected_nodes.size == 1 && rescue_protected_shape?(protected_nodes.first)
            @begin_rescue.parse_rescue_suffix(keyword, entry, protected_nodes.first, rescue_return)
          else
            @session.unsupported(clause.span, "direct Begin requires an admitted ensure clause")
          end
        else
          @session.unsupported(clause.span, "direct Begin requires rescue or ensure")
        end
      end
    end

    private def parse_protected_body(
      statements : StatementContinuation,
      protected_expression : ExpressionContinuation,
    ) : Tuple(Array(NodeRef), ParseToken)
      nodes = [] of NodeRef
      first = true

      loop do
        item = @session.expression_start_item(StatementContext::MethodBody)
        token = item.as?(ParseToken)
        unless token
          span = item.try(&.span) || @session.eof_span
          @session.unsupported(span, "Begin protected body requires a statement")
        end
        if token.kind.keyword? && token.value.in?("rescue", "ensure", "end")
          @session.unsupported(token.span, "Begin protected body cannot be empty")
        end

        node = if first && token.kind.keyword? && token.value == "return"
                 protected_expression.call(StatementContext::MethodBody)
               else
                 statements.call(StatementContext::MethodBody, StatementSlot::BeginEnsureBody)
               end
        nodes << node
        first = false

        require_separators!("Begin protected statement must be separated from its clause or next statement")
        following = @session.expression_start_item(StatementContext::MethodBody)
        next_token = following.as?(ParseToken)
        unless next_token
          span = following.try(&.span) || @session.eof_span
          @session.unsupported(span, "Begin requires a separated rescue, ensure, or end")
        end

        if next_token.kind.keyword? && next_token.value.in?("rescue", "ensure", "end")
          return {nodes, next_token}
        end
      end
    end

    private def parse_ensure_body(statements : StatementContinuation) : Tuple(NodeRef, ParseToken)
      require_separators!("ensure must be followed by a separated cleanup statement")
      cleanup = [] of NodeRef

      loop do
        item = @session.expression_start_item(StatementContext::MethodBody)
        token = item.as?(ParseToken)
        unless token
          span = item.try(&.span) || @session.eof_span
          @session.unsupported(span, "ensure body requires a statement and matching end")
        end
        if token.kind.keyword? && token.value.in?("rescue", "ensure", "end")
          @session.unsupported(token.span, "ensure body cannot be empty or contain another Begin clause")
        end
        cleanup << statements.call(StatementContext::MethodBody, StatementSlot::BeginEnsureBody)

        require_separators!("ensure cleanup statement must be separated from its matching end")
        following = @session.expression_start_item(StatementContext::MethodBody)
        next_token = following.as?(ParseToken)
        unless next_token
          span = following.try(&.span) || @session.eof_span
          @session.unsupported(span, "ensure requires its matching end")
        end
        if next_token.kind.keyword? && next_token.value == "end"
          ending = @session.consume_item.as(ParseToken)
          return {body_node(cleanup), ending}
        end
        if next_token.kind.keyword? && next_token.value.in?("rescue", "ensure")
          @session.unsupported(next_token.span, "ensure body cannot contain another Begin clause")
        end
      end
    end

    private def validate_rescue_protected_body!(nodes : Array(NodeRef)) : Nil
      unless nodes.size == 1 && rescue_protected_shape?(nodes.first)
        span = nodes.first?.try { |node| @session.span_for(node) } || @session.eof_span
        @session.unsupported(span, "rescue requires one existing protected expression")
      end
      @begin_rescue_body.validate_rescue_protected_expression_node!(nodes.first)
    end

    private def validate_ensure_protected_body!(nodes : Array(NodeRef)) : Nil
      nodes.each do |reference|
        node = @session.node_for(reference)
        if node.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless, SyntaxNodeKind::While,
             SyntaxNodeKind::Case, SyntaxNodeKind::Break, SyntaxNodeKind::Next,
             SyntaxNodeKind::Return, SyntaxNodeKind::BeginRescue, SyntaxNodeKind::BeginEnsure)
          @session.unsupported(node.span, "control statements are outside the direct Begin/ensure body slice")
        end
      end
    end

    private def rescue_protected_shape?(reference : NodeRef) : Bool
      kind = @session.node_for(reference).kind
      !kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::Yield, SyntaxNodeKind::BeginEnsure)
    end

    private def body_node(statements : Array(NodeRef)) : NodeRef
      if statements.size == 1
        return statements.first
      end

      first_span = @session.span_for(statements.first)
      last_span = @session.span_for(statements.last)
      @session.append(
        SyntaxNodeKind::Expressions,
        @session.source_span(first_span.start_byte, last_span.end_byte),
        children: statements
      )
    end

    private def require_separators!(message : String) : Nil
      separated = false
      last_item = nil.as(ParseEvent?)
      loop do
        @session.skip_horizontal_and_comments
        # A statement/clause after a real separator may itself start with a
        # contextual SymbolLiteral. Peek in the same MethodBody expression
        # context as the eventual parser, without consuming the item here.
        item = @session.expression_start_item(StatementContext::MethodBody)
        last_item = item
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
            separated = true
          else
            break
          end
        else
          break
        end
      end
      return if separated

      span = last_item.try(&.span) || @session.eof_span
      @session.unsupported(span, message)
    end

    private def consume_clause!(expected : ParseToken, value : String) : ParseToken
      current = @session.current_token
      unless current && current.same_occurrence?(expected) && current.kind.keyword? && current.value == value
        @session.unsupported(expected.span, "Begin clause token changed before it was consumed")
      end
      consumed = @session.consume_item.as?(ParseToken)
      unless consumed && consumed.same_occurrence?(expected) && consumed.kind.keyword? && consumed.value == value
        @session.unsupported(expected.span, "Begin clause token changed while it was consumed")
      end
      consumed
    end

    private def validate_entry!(keyword : ParseToken, entry : BeginRescueEntry) : Nil
      valid_keyword = keyword.kind.keyword? && keyword.value == "begin" && keyword.span.start_byte == entry.begin_start_byte
      valid_entry = entry.kind.direct_method_body? &&
                    entry.statement_slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody) &&
                    entry.statement_start_byte == entry.begin_start_byte &&
                    entry.target_name.nil? && entry.call_block_start_byte.nil? &&
                    @session.loop_transfer_method_host? &&
                    @session.loop_transfer_statement_authorized?(entry.statement_slot)
      unless valid_keyword && valid_entry
        @session.unsupported(keyword.span, "Begin ensure/rescue requires its direct method-body source owner")
      end
    end
  end
end
