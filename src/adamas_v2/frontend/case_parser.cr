module AdamasV2
  # Match constructors declare their payload names for the guard and body.
  # The same traversal is used when parsing and when replaying lexical scopes.
  private module MatchPatternBindings
    private def each_match_pattern_leaf(
      node : SyntaxNode,
      argument : Bool = false,
      &block : SyntaxNode, String? ->
    ) : Nil
      if node.kind.variant_application?
        node.children.skip(1).each do |child|
          each_match_pattern_leaf(node_for(child), true, &block)
        end
      elsif node.kind.call? && node.name == "ok" && node.children.size == 1
        each_match_pattern_leaf(node_for(node.children.first), true, &block)
      else
        name = node.name
        binding = node.kind.var? || (argument && node.kind.call? && node.call_form == CallForm::Implicit)
        if binding && node.children.empty? && name && name != "self" && name != "_" &&
           ContextualNameGrammar.local_binding_name?(name)
          yield node, name
        else
          yield node, nil
        end
      end
    end

    private def walk_match_case(match : SyntaxNode, &walk : SyntaxNode ->) : Nil
      walk.call(node_for(match.children.first))
      match.children.skip(1).each do |arm_ref|
        arm = node_for(arm_ref)
        unless arm.kind.when_arm?
          walk.call(arm)
          next
        end
        header = node_for(arm.children[0])
        patterns = header.value == "guard" ? header.children[0...-1] : header.children
        names = [] of String
        patterns.each do |pattern|
          each_match_pattern_leaf(node_for(pattern)) do |leaf, name|
            if name
              names << name
            else
              walk.call(leaf)
            end
          end
        end
        with_match_pattern_bindings(names) do
          walk.call(node_for(header.children.last)) if header.value == "guard"
          walk.call(node_for(arm.children[1]))
        end
      end
    end
  end

  # Owns the bounded statement-form Case grammar. Statement dispatch supplies
  # the existing expression/assignment routes and a Case-arm continuation.
  private class CaseParser
    include MatchPatternBindings
    @session : ParseSession
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      statements : StatementContinuation,
      expressions : ExpressionContinuation,
      subject_parser : CaseSubjectContinuation,
      loop_transfers_authorized : Bool,
    ) : NodeRef
      spelling = keyword.kind.identifier? ? "match" : "case"
      @session.with_nesting(keyword.span, spelling) do
        @session.consume_item
        @session.skip_horizontal_and_comments
        reject_subjectless_case!(context)
        @transfer_entry_guard.reject_leading_transfer!(context, "case subject")
        subject = @session.with_case_subject { subject_parser.call(context) }
        if @session.empty_typed_hash_case_subject?(subject)
          @session.unsupported(@session.span_for(subject), "empty typed hashes are outside Case subject slots")
        end
        reject_suffix_condition!(subject)
        consume_required_line_breaks!(context, "case subject requires a line break before its when arms")

        arms = [] of NodeRef
        else_arm : NodeRef? = nil
        while token = @session.current_token
          break unless token.kind.keyword? && token.value == "when"
          arms << parse_when_arm(token, subject, context, statements, expressions, loop_transfers_authorized, spelling == "match")
        end

        if token = @session.current_token
          if token.kind.keyword? && token.value == "else"
            else_arm = parse_else_arm(token, context, statements, loop_transfers_authorized)
          end
        end

        if arms.empty?
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "ordinary case requires at least one when arm")
        end

        if token = @session.current_token
          if token.kind.keyword? && token.value == "in"
            @session.unsupported(token.span, "pattern-matching case is outside the ordinary case slice")
          end
        end

        ending = consume_end!
        children = [subject]
        children.concat(arms)
        children << else_arm.not_nil! if else_arm
        @session.append(
          SyntaxNodeKind::Case,
          @session.source_span(keyword.span.start_byte, ending.span.end_byte),
          value: spelling == "match" ? spelling : nil,
          children: children,
          end_span: ending.span
        )
      end
    end

    # `case a if b` and `case x = a if b` are errors, `case (a if b)` is not.
    private def reject_suffix_condition!(subject : NodeRef) : Nil
      node = node_for(subject)
      while node.kind.assign? || node.kind.op_assign?
        node = node_for(node.children.last)
      end
      return unless node.kind.if? || node.kind.unless?

      condition = node_for(node.children[0]).span
      return if condition.start_byte < node_for(node.children[1]).span.end_byte
      @session.reject(condition, ParseIssueCode::UnexpectedToken, "a case subject takes no suffix condition")
    end

    private def reject_subjectless_case!(context : StatementContext) : Nil
      item = @session.expression_start_item(context)
      if token = item.as?(ParseToken)
        if token.kind.keyword? && token.value == "when"
          @session.unsupported(token.span, "subjectless case is outside the ordinary case slice")
        end
      elsif item.is_a?(ParseTrivia) && item.kind.newline?
        offset = 1
        while following = @session.raw_item_at(offset)
          case following
          when ParseTrivia
            offset += 1
          when ParseToken
            if following.kind.keyword? && following.value == "when"
              @session.unsupported(following.span, "subjectless case is outside the ordinary case slice")
            end
            @session.refuse_line_break_before_condition!(item)
            break
          else
            break
          end
        end
      end
    end

    private def parse_when_arm(
      keyword : ParseToken,
      subject : NodeRef,
      context : StatementContext,
      statements : StatementContinuation,
      expressions : ExpressionContinuation,
      loop_transfers_authorized : Bool,
      match_syntax : Bool,
    ) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      conditions = if match_syntax
                     @session.with_match_pattern { parse_conditions(subject, context, expressions) }
                   else
                     parse_conditions(subject, context, expressions)
                   end
      names = [] of String
      if match_syntax
        conditions.each do |condition|
          each_match_pattern_leaf(node_for(condition)) do |_leaf, name|
            names << name if name
          end
        end
      end
      @session.with_match_arm_bindings(names) do
        guarded = false
        @session.skip_horizontal_and_comments
        if match_syntax && (guard = @session.current_token) && guard.kind.keyword? && guard.value == "if"
          @session.consume_item
          @session.skip_horizontal_and_comments
          guard_start = @session.current_item
          if guard_start.nil? || (guard_start.is_a?(ParseTrivia) && guard_start.kind.newline?) ||
             (guard_start.is_a?(ParseToken) && guard_start.kind.keyword? && guard_start.value.in?("then", "else", "end", "when"))
            @session.reject(guard_start.try(&.span) || guard.span, ParseIssueCode::ExpectedExpression, "expected a guard expression on the same line as 'if'")
          end
          conditions << expressions.call(context)
          guarded = true
        end
        header = @session.append(
          SyntaxNodeKind::WhenHeader,
          @session.source_span(keyword.span.start_byte, @session.span_for(conditions.last).end_byte),
          value: guarded ? "guard" : nil,
          children: conditions
        )
        then_keyword = @session.current_token
        if then_keyword && then_keyword.kind.keyword? && then_keyword.value == "then"
          @session.consume_item
          if consume_optional_line_breaks(
               context,
               symbol_expression_entry: true,
               initial_symbol_expression_entry: true,
             )
            body_statements = parse_arm_body(context, statements, loop_transfers_authorized)
          else
            body_statements = parse_inline_case_body(
              context,
              statements,
              loop_transfers_authorized,
              ["when", "else", "end"],
              "when arm",
              "then requires one same-line statement or a line break"
            )
          end
        else
          consume_required_line_breaks!(context, "when header requires a line break before its body", symbol_expression_entry: true)
          body_statements = parse_arm_body(context, statements, loop_transfers_authorized)
        end
        body = if body_statements.empty?
                 empty_statement_body_node(SyntaxNodeKind::WhenBody)
               else
                 statement_body_node(SyntaxNodeKind::WhenBody, body_statements)
               end
        @session.append(
          SyntaxNodeKind::WhenArm,
          @session.source_span(keyword.span.start_byte, @session.span_for(body).end_byte),
          children: [header, body]
        )
      end
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @session.node_for(ref)
    end

    private def parse_conditions(
      subject : NodeRef,
      context : StatementContext,
      expressions : ExpressionContinuation,
    ) : Array(NodeRef)
      conditions = [] of NodeRef
      loop do
        item = @session.expression_start_item(context)
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, "when requires a condition before its line break")
        end
        if token = item.as?(ParseToken)
          if token.kind.keyword? && token.value.in?("then", "else", "end")
            @session.unsupported(token.span, "when requires at least one condition")
          end
        end

        @transfer_entry_guard.reject_leading_transfer!(context, "when condition")
        condition = if tuple_case_subject?(subject) &&
                       (opening = item.as?(ParseToken)) && opening.kind.left_brace?
                      parse_tuple_condition(opening, subject, context, expressions)
                    else
                      expressions.call(context)
                    end
        conditions << condition
        @session.skip_horizontal_and_comments
        token = @session.current_token
        break unless token && token.kind.comma?

        @session.consume_item
        @session.skip_horizontal_and_comments
        consume_optional_line_breaks(context, symbol_expression_entry: true, initial_symbol_expression_entry: true)
      end
      conditions
    end

    private def tuple_case_subject?(subject : NodeRef) : Bool
      @session.node_for(subject).kind.tuple_literal?
    end

    # Crystal parses every direct brace condition against a tuple subject with
    # the tuple-specific `when` grammar. `_` receives a distinct pattern kind
    # only in a direct slot; all other slots stay ordinary expressions.
    private def parse_tuple_condition(
      opening : ParseToken,
      subject : NodeRef,
      context : StatementContext,
      expressions : ExpressionContinuation,
    ) : NodeRef
      @session.with_nesting(opening.span, "tuple condition") do
        @session.consume_item
        skip_tuple_condition_gap(allow_newlines: true)

        children = [] of NodeRef
        has_wildcard = false
        loop do
          item = @session.raw_item_at(0)
          if item.nil?
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "unterminated tuple condition")
          elsif token = item.as?(ParseToken)
            if token.kind.right_brace?
              @session.reject(token.span, ParseIssueCode::UnexpectedToken, "tuple condition requires a slot after its comma")
            elsif token.kind.underscore?
              wildcard = @session.consume_item.as(ParseToken)
              children << @session.append(SyntaxNodeKind::WildcardPattern, wildcard.span)
              has_wildcard = true
            else
              @transfer_entry_guard.reject_leading_transfer!(context, "tuple condition slot")
              children << expressions.call(context)
            end
          else
            @transfer_entry_guard.reject_leading_transfer!(context, "tuple condition slot")
            children << expressions.call(context)
          end

          skip_tuple_condition_horizontal_space
          separator = @session.raw_item_at(0)
          case separator
          when ParseToken
            if separator.kind.comma?
              @session.consume_item
              skip_tuple_condition_gap(allow_newlines: true)
              next
            elsif separator.kind.right_brace?
              closing = @session.consume_item.as(ParseToken)
              expected_arity = @session.node_for(subject).children.size
              if children.size != expected_arity
                @session.reject(closing.span, ParseIssueCode::UnexpectedToken, "tuple condition arity must match its tuple case subject")
              end
              kind = has_wildcard ? SyntaxNodeKind::TuplePattern : SyntaxNodeKind::TupleLiteral
              break @session.append(
                kind,
                @session.source_span(opening.span.start_byte, closing.span.end_byte),
                children: children
              )
            else
              @session.reject(separator.span, ParseIssueCode::UnexpectedToken, "expected ',' or '}' in tuple condition")
            end
          when ParseTrivia
            @session.reject(separator.span, ParseIssueCode::UnexpectedToken, "tuple condition separator must follow a horizontal gap")
          else
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "unterminated tuple condition")
          end
        end
      end
    end

    private def skip_tuple_condition_gap(allow_newlines : Bool) : Nil
      while item = @session.raw_item_at(0).as?(ParseTrivia)
        break unless item.kind.horizontal_space? ||
                     (allow_newlines && (item.kind.newline? || item.kind.comment?))
        @session.advance_raw(1)
      end
    end

    private def skip_tuple_condition_horizontal_space : Nil
      while item = @session.raw_item_at(0).as?(ParseTrivia)
        break unless item.kind.horizontal_space?
        @session.advance_raw(1)
      end
    end

    private def parse_else_arm(
      keyword : ParseToken,
      context : StatementContext,
      statements : StatementContinuation,
      loop_transfers_authorized : Bool,
    ) : NodeRef
      @session.consume_item
      if consume_optional_line_breaks(context, symbol_expression_entry: true, initial_symbol_expression_entry: true)
        body_statements = parse_else_body(context, statements, loop_transfers_authorized)
      else
        body_statements = parse_inline_case_body(
          context,
          statements,
          loop_transfers_authorized,
          ["end"],
          "else arm",
          "else requires one same-line statement or a line break"
        )
      end
      body = body_statements
      @session.append(
        SyntaxNodeKind::ElseArm,
        @session.source_span(
          keyword.span.start_byte,
          body.empty? ? keyword.span.end_byte : @session.span_for(body.last).end_byte
        ),
        children: body,
        name_span: keyword.span
      )
    end

    private def parse_arm_body(
      context : StatementContext,
      statements : StatementContinuation,
      loop_transfers_authorized : Bool,
    ) : Array(NodeRef)
      parse_body_until(context, statements, ["when", "else", "end"] of String, "when arm", loop_transfers_authorized)
    end

    private def parse_else_body(
      context : StatementContext,
      statements : StatementContinuation,
      loop_transfers_authorized : Bool,
    ) : Array(NodeRef)
      parse_body_until(context, statements, ["end"] of String, "else arm", loop_transfers_authorized)
    end

    private def parse_body_until(
      context : StatementContext,
      statements : StatementContinuation,
      stop_words : Array(String),
      construct : String,
      loop_transfers_authorized : Bool,
    ) : Array(NodeRef)
      result = [] of NodeRef
      loop do
        @session.skip_horizontal_and_comments
        item = @session.expression_start_item(context)
        break unless item
        if token = item.as?(ParseToken)
          break if token.kind.keyword? && stop_words.includes?(token.value)
          if token.kind.keyword? && token.value.in?("then", "else", "elsif", "end", "when")
            @session.unsupported(token.span, "unexpected keyword #{token.value} in #{construct}")
          end
        end

        statement = parse_case_arm_statement(context, statements, loop_transfers_authorized)
        result << statement
        consume_case_body_separators!(construct, context)
      end
      result
    end

    private def parse_inline_case_body(
      context : StatementContext,
      statements : StatementContinuation,
      loop_transfers_authorized : Bool,
      stop_words : Array(String),
      construct : String,
      empty_message : String,
    ) : Array(NodeRef)
      @session.skip_horizontal_and_comments
      if item = @session.expression_start_item(context)
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, empty_message)
        end
      else
        @session.unsupported(@session.eof_span, empty_message)
      end

      statement = parse_case_arm_statement(context, statements, loop_transfers_authorized)
      consume_case_body_separators!(construct, context)
      [statement].concat(parse_body_until(context, statements, stop_words, construct, loop_transfers_authorized))
    end

    private def parse_case_arm_statement(
      context : StatementContext,
      statements : StatementContinuation,
      loop_transfers_authorized : Bool,
    ) : NodeRef
      @session.with_loop_transfer_case_arm_scope(loop_transfers_authorized) do
        statement = statements.call(context, StatementSlot::ControlBody)
        if @session.empty_typed_hash_expression?(statement)
          @session.unsupported(@session.span_for(statement), "empty typed hashes are outside Case arm statement slots")
        end
        unless CaseWhenOwnershipValidator.statement_kind?(@session.node_for(statement).kind)
          @session.unsupported(@session.span_for(statement), "this statement is outside Case arm statement slots")
        end
        statement
      end
    end

    private def consume_case_body_separators!(construct : String, context : StatementContext) : Nil
      @session.skip_horizontal_and_comments
      separated = false
      loop do
        item = if separated
                 @session.expression_start_item(context)
               else
                 @session.current_item
               end
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
            @session.skip_horizontal_and_comments
          else
            @session.unsupported(item.span, "unexpected trivia after #{construct} statement")
          end
        when ParseToken
          if item.kind.semicolon?
            @session.unsupported(item.span, "same-line #{construct} separators are outside the case slice")
          end
          break
        else
          break
        end
      end

      unless separated
        if item = @session.current_item
          if token = item.as?(ParseToken)
            if token.kind.keyword? && (construct == "when arm" ? token.value.in?("when", "else", "end") : token.value == "end")
              @session.unsupported(token.span, "#{construct} statements require a line break")
            end
          end
          @session.unsupported(item.span, "#{construct} statements require a line break")
        end
      end
    end

    private def statement_body_node(kind : SyntaxNodeKind, statements : Array(NodeRef)) : NodeRef
      @session.append(
        kind,
        @session.source_span(@session.span_for(statements.first).start_byte, @session.span_for(statements.last).end_byte),
        children: statements
      )
    end

    private def empty_statement_body_node(kind : SyntaxNodeKind) : NodeRef
      item = @session.current_item
      anchor = item ? item.span.start_byte : @session.eof_span.start_byte
      @session.append(kind, @session.source_span(anchor, anchor), children: [] of NodeRef)
    end

    private def consume_required_line_breaks!(
      context : StatementContext,
      message : String,
      symbol_expression_entry : Bool = false,
    ) : Nil
      return if consume_optional_line_breaks(context, symbol_expression_entry)

      item = @session.current_item
      @session.unsupported(item ? item.span : @session.eof_span, message)
    end

    private def consume_optional_line_breaks(
      context : StatementContext,
      symbol_expression_entry : Bool = false,
      initial_symbol_expression_entry : Bool = false,
    ) : Bool
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        item = if symbol_expression_entry && (separated || initial_symbol_expression_entry)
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
            @session.unsupported(item.span, "same-line case separators are outside the case slice")
          end
          break
        else
          break
        end
      end
      separated
    end

    private def consume_end! : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close case")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close case")
      end
    end
  end
end
