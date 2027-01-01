module AdamasV2
  # Parses the shared rescue/else/ensure suffix after a protected statement
  # sequence. The caller owns the enclosing `end` token.
  private class ExceptionClauseParser
    @session : ParseSession
    @bodies : StatementBodyParser
    @paths : PathParser

    def initialize(@session : ParseSession)
      @bodies = StatementBodyParser.new(@session)
      @paths = PathParser.new(@session)
    end

    def clause_starts?(sequence : StatementSequence) : Bool
      token = sequence.boundary.as?(ParseToken)
      !!(token && token.kind.keyword? && token.value.in?("rescue", "else", "ensure"))
    end

    def parse_explicit(
      keyword : ParseToken,
      protected_sequence : StatementSequence,
      statements : StatementContinuation,
      context : StatementContext,
    ) : NodeRef
      protected_anchor = boundary_start(protected_sequence.boundary)
      protected_body = sequence_body(protected_sequence, protected_anchor)
      arms = parse_suffix(statements, context)
      ending = current_end!("begin handler")
      @session.consume_item
      unless arms.any? { |arm| @session.node_for(arm).kind.in?(SyntaxNodeKind::RescueArm, SyntaxNodeKind::ExceptionEnsureArm) }
        unless arms.empty?
          @session.reject(ending.span, ParseIssueCode::UnexpectedToken, "begin expression cannot have else without rescue")
        end
        return @session.append(
          SyntaxNodeKind::BeginExpression,
          @session.source_span(keyword.span.start_byte, ending.span.end_byte),
          children: [protected_body],
          end_span: ending.span,
          header_span: keyword.span
        )
      end

      @session.append(
        SyntaxNodeKind::ExceptionHandler,
        @session.source_span(keyword.span.start_byte, ending.span.end_byte),
        children: [protected_body] + arms,
        end_span: ending.span,
        header_span: keyword.span
      )
    end

    def parse_implicit(
      protected_sequence : StatementSequence,
      statements : StatementContinuation,
      context : StatementContext,
    ) : NodeRef
      anchor = boundary_start(protected_sequence.boundary)
      protected_body = sequence_body(protected_sequence, anchor)
      arms = parse_suffix(statements, context)
      unless arms.size > 0 && arms.any? { |arm| @session.node_for(arm).kind.in?(SyntaxNodeKind::RescueArm, SyntaxNodeKind::ExceptionEnsureArm) }
        @session.unsupported(@session.current_item.try(&.span) || @session.eof_span, "method-tail handler requires a rescue or ensure clause")
      end

      ending = current_end!("definition handler")
      @session.append(
        SyntaxNodeKind::ExceptionHandler,
        @session.source_span(@session.span_for(protected_body).start_byte, ending.span.start_byte),
        children: [protected_body] + arms
      )
    end

    private def parse_suffix(statements : StatementContinuation, context : StatementContext) : Array(NodeRef)
      arms = [] of NodeRef
      rescue_count = 0
      catch_all_seen = false
      else_seen = false
      ensure_seen = false

      while token = @session.current_token
        break unless token.kind.keyword? && token.value.in?("rescue", "else", "ensure")

        case token.value
        when "rescue"
          if else_seen || ensure_seen
            reject_clause!(token, "rescue cannot follow else or ensure")
          end
          if catch_all_seen
            reject_clause!(token, "a catch-all rescue must be the final rescue arm")
          end
          arm, catch_all = parse_rescue_arm(token, statements, context)
          arms << arm
          rescue_count += 1
          catch_all_seen = catch_all
        when "else"
          if else_seen || ensure_seen || rescue_count == 0
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "else requires rescue and may appear only once before ensure")
          end
          arms << parse_clause_arm(token, "else", statements, context)
          else_seen = true
        when "ensure"
          if ensure_seen
            reject_clause!(token, "ensure may appear only once")
          end
          arms << parse_clause_arm(token, "ensure", statements, context)
          ensure_seen = true
        end
      end

      arms
    end

    # A `rescue` or `ensure` behind a statement on the same line belongs to that
    # statement: `a rescue nil` is valid in any body, also in an `ensure` one.
    private def reject_clause!(keyword : ParseToken, message : String) : NoReturn
      cursor = keyword.span.start_byte - 1
      while cursor >= 0 && @session.revision.byte_at(cursor).unsafe_chr.in?(' ', '\t')
        cursor -= 1
      end
      if cursor >= 0 && !@session.revision.byte_at(cursor).unsafe_chr.in?('\n', '\r', ';')
        @session.unsupported(keyword.span, "a suffix #{keyword.value} is outside the parser slice")
      end
      @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, message)
    end

    private def parse_rescue_arm(
      keyword : ParseToken,
      statements : StatementContinuation,
      context : StatementContext,
    ) : Tuple(NodeRef, Bool)
      @session.consume_item
      @session.skip_horizontal_space

      binder : ParseToken? = nil
      types : Array(NodeRef) = [] of NodeRef
      item = @session.current_item
      if token = item.as?(ParseToken)
        if token.kind.constant? || token.kind.double_colon?
          types = parse_type_list(keyword)
        elsif token.kind.identifier? && !token.value.ends_with?('?') && !token.value.ends_with?('!')
          binder = token
          @session.consume_item
          @session.skip_horizontal_space
          colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
            current = @session.current_token
            current if current && current.kind.colon?
          end
          if colon
            @session.consume_item
            @session.reject_compact_crystal_type_symbol!(colon, "a rescue type")
            @session.skip_horizontal_space
            first_type = @session.current_item.as?(ParseToken)
            unless first_type && (first_type.kind.constant? || first_type.kind.double_colon?)
              if trivia = @session.current_item.as?(ParseTrivia)
                @session.refuse_line_continuation!(trivia, "a rescue type header")
                if trivia.kind.newline?
                  @session.unsupported(trivia.span, "multiline rescue type headers are outside the measured parser slice")
                end
              end
              span = first_type.try(&.span) || @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a rescue type after ':'")
            end
            types = parse_type_list(keyword)
          end
        elsif token.kind.colon?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "rescue type requires a binder before ':'")
        end
      end

      @session.bind(binder.value) if binder
      type_list : NodeRef? = nil
      unless types.empty?
        first_span = @session.span_for(types.first)
        last_span = @session.span_for(types.last)
        type_list = @session.append(
          SyntaxNodeKind::RescueTypeList,
          @session.source_span(first_span.start_byte, last_span.end_byte),
          children: types
        )
      end

      header_end = if type_list
                     @session.span_for(type_list.not_nil!).end_byte
                   elsif binder
                     binder.not_nil!.span.end_byte
                   else
                     keyword.span.end_byte
                   end
      header = @session.source_span(keyword.span.start_byte, header_end)
      consume_clause_separator!(context, "rescue header must be separated from its body")
      body_sequence = parse_clause_body(statements, context)
      body = sequence_body(body_sequence, boundary_start(body_sequence.boundary))
      children = [] of NodeRef
      children << type_list.not_nil! if type_list
      children << body
      arm = @session.append(
        SyntaxNodeKind::RescueArm,
        @session.source_span(keyword.span.start_byte, @session.span_for(body).end_byte),
        name: binder.try(&.value),
        children: children,
        name_span: binder.try(&.span),
        header_span: header
      )
      {arm, types.empty?}
    end

    private def parse_type_list(keyword : ParseToken) : Array(NodeRef)
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        types = [] of NodeRef
        loop do
          token = @session.current_token
          unless token && (token.kind.constant? || token.kind.double_colon?)
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a constant Path in rescue type list")
          end
          types << @paths.parse("rescue type")
          @session.skip_horizontal_space
          pipe = @session.current_token
          break unless pipe && pipe.kind.pipe?
          @session.consume_item
          @session.skip_horizontal_space
          following = @session.current_token
          unless following && (following.kind.constant? || following.kind.double_colon?)
            if trivia = @session.current_item.as?(ParseTrivia)
              if trivia.kind.newline?
                @session.unsupported(trivia.span, "multiline rescue type unions are outside the measured parser slice")
              end
            end
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a rescue type after '|'")
          end
        end
        types
      end
    end

    private def parse_clause_arm(
      keyword : ParseToken,
      spelling : String,
      statements : StatementContinuation,
      context : StatementContext,
    ) : NodeRef
      @session.consume_item
      consume_clause_separator!(context, "#{spelling} must be separated from its body")
      body_sequence = parse_clause_body(statements, context)
      body = sequence_body(body_sequence, boundary_start(body_sequence.boundary))
      kind = spelling == "else" ? SyntaxNodeKind::ExceptionElseArm : SyntaxNodeKind::ExceptionEnsureArm
      @session.append(
        kind,
        @session.source_span(keyword.span.start_byte, @session.span_for(body).end_byte),
        children: [body],
        header_span: keyword.span
      )
    end

    private def parse_clause_body(statements : StatementContinuation, context : StatementContext) : StatementSequence
      @bodies.parse_control_sequence_result(
        ["rescue", "else", "ensure", "end"],
        statements,
        context,
        StatementSlot::ExceptionBody,
        "unexpected trivia in exception clause body",
        "same-line exception clause body syntax is outside the SourceSpan slice",
        "exception clause body syntax is outside the SourceSpan slice"
      ) do
        consume_clause_separators(context)
      end
    end

    private def consume_clause_separator!(context : StatementContext, message : String) : Nil
      return if consume_clause_separators(context)

      @session.unsupported(@session.current_item.try(&.span) || @session.eof_span, message)
    end

    private def consume_clause_separators(context : StatementContext) : Bool
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        item = @session.expression_start_item(context)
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
      separated
    end

    private def sequence_body(sequence : StatementSequence, empty_anchor : Int64) : NodeRef
      return @session.append(SyntaxNodeKind::Nop, @session.source_span(empty_anchor, empty_anchor)) if sequence.statements.empty?
      return sequence.statements.first if sequence.statements.size == 1

      first = @session.span_for(sequence.statements.first)
      last = @session.span_for(sequence.statements.last)
      @session.append(
        SyntaxNodeKind::Expressions,
        @session.source_span(first.start_byte, last.end_byte),
        children: sequence.statements
      )
    end

    private def boundary_start(boundary : ParseEvent?) : Int64
      boundary.try(&.span.start_byte) || @session.revision.byte_size
    end

    private def current_end!(construct : String) : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        token
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end
  end
end
