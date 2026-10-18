module AdamasV2
  # A bounded Begin/rescue expression parser. The caller supplies only the
  # already-admitted protected-expression and Return continuations; this
  # parser owns separators and the matching Begin/end boundary.
  private class BeginRescueParser
    @session : ParseSession
    @paths : PathParser

    def initialize(@session : ParseSession)
      @paths = PathParser.new(@session)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(
      keyword : ParseToken,
      entry : BeginRescueEntry,
      protected_expression : ExpressionContinuation,
      rescue_return : Proc(ParseToken, NodeRef),
      proc_expression : ExpressionContinuation? = nil,
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "begin" && keyword.span.start_byte == entry.begin_start_byte
        @session.unsupported(keyword.span, "Begin/rescue requires its source-owned entry token")
      end
      validate_entry!(keyword, entry)

      @session.consume_item
      @session.with_nesting(keyword.span, "begin/rescue") do
        proc_body = entry.kind.proc_assignment_rhs?
        protected_context = StatementContext::MethodBody unless proc_body
        require_separators!(
          "begin must be followed by a separated protected expression",
          expression_start_context: protected_context
        )
        protected_node = if proc_body
                           expression = proc_expression || @session.unsupported(keyword.span, "Proc Begin/rescue requires an ordinary expression continuation")
                           expression.call(StatementContext::ProcBody)
                         else
                           protected_expression.call(StatementContext::MethodBody)
                         end
        require_separators!("protected expression must end before the first rescue arm")
        parse_rescue_suffix(keyword, entry, protected_node, rescue_return, proc_expression)
      end
    end

    # Completes the existing rescue-only grammar at the current rescue token.
    # Direct begin-family parsing calls this after parsing the protected node
    # once, so rescue and ensure share the entry without speculative reparsing.
    def parse_rescue_suffix(
      keyword : ParseToken,
      entry : BeginRescueEntry,
      protected_node : NodeRef,
      rescue_return : Proc(ParseToken, NodeRef),
      proc_expression : ExpressionContinuation? = nil,
    ) : NodeRef
      proc_body = entry.kind.proc_assignment_rhs?
      first = @session.current_token
      unless first && first.kind.keyword? && first.value == "rescue"
        span = first.try(&.span) || @session.eof_span
        @session.unsupported(span, "Begin/rescue requires at least one named rescue arm")
      end

      arms = [] of NodeRef
      while token = @session.current_token
        break unless token.kind.keyword? && token.value == "rescue"
        arms << parse_arm(token, rescue_return, proc_expression, proc_body)
        require_separators!("rescue body must end before the next arm or Begin end")
      end

      ending = @session.current_token
      unless ending && ending.kind.keyword? && ending.value == "end"
        span = ending.try(&.span) || @session.eof_span
        @session.unsupported(span, "Begin/rescue requires admitted rescue bodies and its matching end")
      end
      ending = @session.consume_item.as(ParseToken)

      @session.append(
        SyntaxNodeKind::BeginRescue,
        @session.source_span(keyword.span.start_byte, ending.span.end_byte),
        children: [protected_node] + arms,
        end_span: ending.span,
        header_span: keyword.span
      )
    end

    private def parse_arm(
      rescue_keyword : ParseToken,
      rescue_return : Proc(ParseToken, NodeRef),
      proc_expression : ExpressionContinuation?,
      proc_body : Bool,
    ) : NodeRef
      @session.consume_item
      @session.skip_horizontal_space
      binder = @session.current_token
      unless binder && binder.kind.identifier? && @layout.valid_identifier_spelling?(binder.value, allow_suffix: false)
        span = @session.current_item.try(&.span) || @session.eof_span
        @session.unsupported(span, "rescue arm requires a simple named binder")
      end
      binder = @session.consume_item.as(ParseToken)
      # Crystal's rescue binder enters the current method/callback local map
      # and remains visible to later arms and following statements.
      @session.bind(binder.value)

      @session.skip_horizontal_space
      colon = @session.current_token
      unless colon && colon.kind.colon?
        span = @session.current_item.try(&.span) || @session.eof_span
        @session.unsupported(span, "rescue arm requires a typed Path list")
      end
      @session.consume_item
      @session.skip_horizontal_space

      types = @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parsed_types = [] of NodeRef
        loop do
          first = @session.current_token
          unless first && (first.kind.constant? || first.kind.double_colon?)
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span, "rescue types must be simple constant Paths")
          end
          type = @paths.parse("rescue type")
          parsed_types << type

          @session.skip_horizontal_space
          pipe = @session.current_token
          break unless pipe && pipe.kind.pipe?
          @session.consume_item
          @session.skip_horizontal_space
        end
        parsed_types
      end

      first_type = @session.span_for(types.first)
      last_type = @session.span_for(types.last)
      type_list = @session.append(
        SyntaxNodeKind::RescueTypeList,
        @session.source_span(first_type.start_byte, last_type.end_byte),
        children: types
      )
      header_span = @session.source_span(rescue_keyword.span.start_byte, last_type.end_byte)

      require_separators!("rescue header must be separated from its body")
      body = if proc_body
               expression = proc_expression || @session.unsupported(rescue_keyword.span, "Proc Begin/rescue requires an ordinary expression continuation")
               expression.call(StatementContext::ProcBody)
             else
               body_keyword = @session.current_token
               unless body_keyword && body_keyword.kind.keyword? && body_keyword.value == "return"
                 span = @session.current_item.try(&.span) || @session.eof_span
                 @session.unsupported(span, "rescue arm body must be one Return statement")
               end
               parsed = rescue_return.call(body_keyword)
               unless @session.node_for(parsed).kind.return?
                 @session.unsupported(@session.span_for(parsed), "rescue arm body must be one Return statement without postfix control")
               end
               parsed
             end

      @session.append(
        SyntaxNodeKind::RescueArm,
        @session.source_span(rescue_keyword.span.start_byte, @session.span_for(body).end_byte),
        name: binder.value,
        children: [type_list, body],
        name_span: binder.span,
        header_span: header_span
      )
    end

    private def require_separators!(
      message : String,
      expression_start_context : StatementContext? = nil,
    ) : Nil
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        item = if context = expression_start_context
                 @session.expression_start_item(context)
               else
                 @session.current_item
               end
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

      span = @session.current_item.try(&.span) || @session.eof_span
      @session.unsupported(span, message)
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

    @layout : SyntaxSourceLayout
  end
end
