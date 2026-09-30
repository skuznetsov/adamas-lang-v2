module AdamasV2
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

    def initialize(@revision : SourceRevision, @budget : ParseBudget)
      @arena_id = ArenaId.create(@revision, "syntax")
      @nodes = [] of SyntaxNode
      @depths = [] of Int32
    end

    def append(kind : SyntaxNodeKind, span : SourceSpan, name : String? = nil, value : String? = nil, children : Array(NodeRef) = [] of NodeRef) : NodeRef
      span.validate_for!(@revision)
      if @nodes.size >= @budget.max_nodes
        fail_budget(ParseIssueCode::NodeLimit, "syntax node budget exceeded", span)
      end

      depth = 1
      children.each do |child|
        child.validate_for!(@arena_id, @nodes.size.to_i64)
        depth = Math.max(depth, @depths[child.index.to_i32] + 1)
      end
      if depth > @budget.max_ast_depth
        fail_budget(ParseIssueCode::AstDepthLimit, "published AST depth budget exceeded", span)
      end

      ref = NodeRef.new(@arena_id, @nodes.size.to_i64)
      @nodes << SyntaxNode.new(ref, kind, span, name, value, children)
      @depths << depth
      ref
    end

    def span_for(ref : NodeRef) : SourceSpan
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].span
    end

    def bare_call?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      node = @nodes[ref.index.to_i32]
      node.kind.call? && node.children.empty?
    end

    def local_variable?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.var?
    end

    def parenthesized_expression?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32].kind.expressions_paren?
    end

    def finish(root : NodeRef) : SyntaxTree
      SyntaxTree.new(@revision, @arena_id, root, @nodes)
    end

    private def fail_budget(code : ParseIssueCode, message : String, span : SourceSpan) : NoReturn
      raise ParserAbort.new(ParseStatus::BudgetExceeded, ParseIssue.new(code, message, span))
    end
  end

  # Full-file parser for the deliberately small first expression slice.
  class Parser
    @items : Array(LexItem)
    @cursor : Int32
    @bindings : Hash(String, ParseBindingState)
    @arena : SyntaxArenaBuilder?
    @nesting : Int32

    def initialize(@revision : SourceRevision, @budget : ParseBudget = ParseBudget.new)
      @items = [] of LexItem
      @cursor = 0
      @bindings = {} of String => ParseBindingState
      @arena = nil
      @nesting = 0
    end

    def parse : ParseResult
      begin
        lexed = Lexer.new(@revision).lex
        if invalid = lexed.invalid_encoding
          raise ParserAbort.new(
            ParseStatus::Rejected,
            ParseIssue.new(ParseIssueCode::InvalidEncoding, invalid.diagnostic.message, invalid.diagnostic.offending_range)
          )
        end

        @items = lexed.items
        @cursor = 0
        @bindings.clear
        @nesting = 0

        if error = @items.find(&.is_a?(LexError)).as?(LexError)
          code = error.diagnostic.code.leading_zero_integer? ? ParseIssueCode::LeadingZeroInteger : ParseIssueCode::LexicalError
          range = parse_diagnostic_range(error)
          raise ParserAbort.new(ParseStatus::Rejected, ParseIssue.new(code, error.diagnostic.message, range))
        end
        if unsupported = @items.find(&.is_a?(LexUnsupported)).as?(LexUnsupported)
          if operator = invalid_increment_decrement_prefix(unsupported.span)
            byte_offset = unsupported.span.start_byte + 1
            message = operator == "--" ? "postfix decrement is not supported, use `exp -= 1`" : "postfix increment is not supported, use `exp += 1`"
            reject(source_span(byte_offset, byte_offset), ParseIssueCode::UnexpectedToken, message)
          end
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "source suffix is outside the parser slice", unsupported.span)
          )
        end

        unless @revision.valid_utf8?
          raise ParserAbort.new(
            ParseStatus::Rejected,
            ParseIssue.new(ParseIssueCode::InvalidEncoding, "source is not valid UTF-8", RawByteRange.new(@revision, 0_i64, @revision.byte_size))
          )
        end

        @arena = SyntaxArenaBuilder.new(@revision, @budget)
        root = parse_file
        tree = arena.finish(root)
        ParseResult.new(@revision, ParseStatus::Complete, nil, tree)
      rescue abort : ParserAbort
        ParseResult.new(@revision, abort.status, abort.issue, nil)
      end
    end

    private def arena : SyntaxArenaBuilder
      @arena || raise ArgumentError.new("syntax arena is unavailable")
    end

    private def parse_diagnostic_range(error : LexError) : RawByteRange
      range = error.diagnostic.offending_range
      return range unless error.diagnostic.code.leading_zero_integer?
      return range unless range.start_byte == error.span.start_byte + 1 && range.end_byte == range.start_byte + 1

      sign = @revision.byte_at(error.span.start_byte)
      return range unless sign.in?(0x2b_u8, 0x2d_u8) && @revision.byte_at(range.start_byte) == 0x30_u8

      RawByteRange.new(@revision, error.span.start_byte, range.end_byte)
    end

    private def parse_file : NodeRef
      statements = [] of NodeRef
      skip_separators

      while current_item
        statements << parse_statement
        skip_horizontal_and_comments
        case item = current_item
        when nil
          break
        when LexTrivia
          if item.kind.newline?
            skip_separators
          else
            unsupported(item.span, "unexpected trivia after expression")
          end
        when LexToken
          if item.kind.semicolon?
            consume_item
            skip_separators
          elsif item.kind.right_paren?
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected ')' outside a grouped expression")
          elsif item.kind.keyword? && item.value.in?("end", "then", "else", "elsif")
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
          else
            unsupported(item.span, "valid same-line syntax is outside the parser slice")
          end
        else
          unsupported(item.span, "source item is outside the parser slice")
        end
      end

      if statements.empty?
        zero = SourceSpan.new(@revision, 0_i64, 0_i64)
        arena.append(SyntaxNodeKind::Nop, zero)
      elsif statements.size == 1
        statements.first
      else
        first_span = arena.span_for(statements.first)
        last_span = arena.span_for(statements.last)
        span = source_span(first_span.start_byte, last_span.end_byte)
        arena.append(SyntaxNodeKind::Expressions, span, children: statements)
      end
    end

    private def parse_statement : NodeRef
      skip_horizontal_and_comments
      item = current_item
      unless token = item.as?(LexToken)
        if item
          if item.is_a?(LexTrivia) && item.kind.newline?
            reject(item.span, ParseIssueCode::ExpectedExpression, "expected an expression")
          else
            unsupported(item.span, "statement form is outside the parser slice")
          end
        end
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression")
      end

      if token.kind.right_paren? || (token.kind.keyword? && token.value.in?("end", "then", "else", "elsif"))
        reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected token #{token.value}")
      end

      if assignment_ahead?(token)
        parse_assignment(token)
      else
        parse_expression
      end
    end

    private def assignment_ahead?(target : LexToken) : Bool
      return false unless target.kind.in?(LexTokenKind::Identifier, LexTokenKind::Underscore)

      following_item = peek_after_ignored(@cursor + 1)
      following_item.is_a?(LexToken) && following_item.kind.assign?
    end

    private def parse_assignment(target : LexToken) : NodeRef
      assign = peek_after_ignored(@cursor + 1).as?(LexToken) || reject(target.span, ParseIssueCode::UnexpectedToken, "expected '='")
      unless assign.kind.assign?
        reject(target.span, ParseIssueCode::UnexpectedToken, "expected '='")
      end

      if target.kind.underscore?
        unsupported(target.span, "discard assignment is outside the parser slice")
      end
      if target.value.ends_with?('?') || target.value.ends_with?('!')
        reject(assign.span, ParseIssueCode::InvalidAssignmentTarget, "suffix method names cannot be assignment targets")
      end

      consume_item # assignment target
      skip_horizontal_and_comments
      consume_item # '='

      previous = @bindings[target.value]?
      if previous.nil?
        @bindings[target.value] = ParseBindingState::Initializing
      elsif previous.initializing?
        reject(target.span, ParseIssueCode::SelfInitialization, "#{target.value} is still initializing")
      end

      skip_horizontal_and_comments
      if current_item.as?(LexTrivia).try(&.kind.newline?)
        item = current_item.as(LexTrivia)
        unsupported(item.span, "line continuation after '=' is outside the parser slice")
      end
      if current_item.nil?
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end

      value = parse_expression
      @bindings[target.value] = ParseBindingState::Bound
      target_ref = arena.append(SyntaxNodeKind::Var, target.span, name: target.value)
      value_span = arena.span_for(value)
      span = source_span(target.span.start_byte, value_span.end_byte)
      arena.append(SyntaxNodeKind::Assign, span, children: [target_ref, value])
    end

    private def parse_expression : NodeRef
      parse_relational
    end

    private def parse_equality : NodeRef
      expression = parse_sum
      while token = current_token
        break unless token.kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual)

        operator = token
        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator(operator.value)
        right = parse_sum
        left_span = arena.span_for(expression)
        right_span = arena.span_for(right)
        expression = arena.append(
          SyntaxNodeKind::Call,
          source_span(left_span.start_byte, right_span.end_byte),
          name: operator.value,
          children: [expression, right]
        )
      end
      expression
    end

    private def parse_relational : NodeRef
      expression = parse_equality
      while token = current_token
        break unless token.kind.in?(LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)

        operator = token
        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator(operator.value)
        right = parse_equality
        left_span = arena.span_for(expression)
        right_span = arena.span_for(right)
        expression = arena.append(
          SyntaxNodeKind::Call,
          source_span(left_span.start_byte, right_span.end_byte),
          name: operator.value,
          children: [expression, right]
        )
      end
      expression
    end

    private def parse_sum : NodeRef
      expression = parse_product
      loop do
        token = current_token
        break unless token

        if token.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus)
          operator = token.value
          consume_item
          skip_horizontal_and_comments
          ensure_operand_after_operator(operator)
          right = parse_product
          left_span = arena.span_for(expression)
          right_span = arena.span_for(right)
          if arena.bare_call?(expression) && left_span.end_byte < token.span.start_byte && token.span.end_byte == right_span.start_byte
            unsupported(token.span, "signed argument call syntax is outside the parser slice")
          end
          expression = append_binary_call(operator, expression, right, left_span, right_span)
        elsif signed_integer_token?(token)
          sign = token.value.byte_slice(0, 1)
          sign_span = source_span(token.span.start_byte, token.span.start_byte + 1)
          left_span = arena.span_for(expression)
          if arena.bare_call?(expression) && left_span.end_byte < token.span.start_byte
            unsupported(sign_span, "signed argument call syntax is outside the parser slice")
          end
          consume_item
          right = parse_product_tail(unsigned_signed_integer(token))
          right_span = arena.span_for(right)
          expression = append_binary_call(sign, expression, right, left_span, right_span)
        else
          break
        end
      end
      expression
    end

    private def parse_product : NodeRef
      parse_product_tail(parse_atom)
    end

    private def parse_product_tail(initial : NodeRef) : NodeRef
      expression = initial
      while token = current_token
        break unless token.kind.star?

        operator = token

        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator("*")
        right = parse_atom
        left_span = arena.span_for(expression)
        right_span = arena.span_for(right)
        splat_call_receiver = arena.bare_call?(expression) || arena.local_variable?(expression)
        if splat_call_receiver && !arena.parenthesized_expression?(expression) &&
           left_span.end_byte < operator.span.start_byte && operator.span.end_byte == right_span.start_byte
          unsupported(operator.span, "splat argument call syntax is outside the parser slice")
        end
        expression = arena.append(
          SyntaxNodeKind::Call,
          source_span(left_span.start_byte, right_span.end_byte),
          name: "*",
          children: [expression, right]
        )
      end
      expression
    end

    private def ensure_operand_after_operator(operator : String) : Nil
      if item = current_item
        if item.is_a?(LexTrivia) && item.kind.newline?
          unsupported(item.span, "valid line continuation after #{operator} is outside the parser slice")
        end
        if token = item.as?(LexToken)
          if token.kind.in?(LexTokenKind::Star,
               LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater,
               LexTokenKind::GreaterEqual, LexTokenKind::EqualEqual, LexTokenKind::NotEqual)
            unsupported(token.span, "unary or repeated operator syntax is outside the parser slice")
          end
        end
      else
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator}")
      end
    end

    private def parse_atom : NodeRef
      skip_horizontal_and_comments
      item = current_item
      unless token = item.as?(LexToken)
        if item
          if item.is_a?(LexTrivia) && item.kind.newline?
            reject(item.span, ParseIssueCode::ExpectedExpression, "expected an expression before newline")
          end
          unsupported(item.span, "expression form is outside the parser slice")
        end
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression")
      end

      case token.kind
      when .integer_literal?
        consume_item
        parse_integer(token)
      when .identifier?
        consume_item
        parse_name(token)
      when .left_paren?
        parse_parenthesized(token)
      when .keyword?
        case token.value
        when "true", "false"
          consume_item
          arena.append(SyntaxNodeKind::BoolLiteral, token.span, value: token.value)
        when "if"
          parse_if(token)
        when "while"
          parse_while(token)
        when "end", "then", "else", "elsif"
          reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
        else
          unsupported(token.span, "keyword expression is outside the parser slice")
        end
      when .plus?
        parse_unary(token)
      when .minus?
        parse_unary(token)
      when .right_paren?
        reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression before ')'")
      else
        unsupported(token.span, "expression token is outside the parser slice")
      end
    end

    private def parse_integer(token : LexToken) : NodeRef
      spelling = token.value
      unsupported(token.span, "integer is outside the admitted Int64 range") unless spelling.to_i64?
      arena.append(SyntaxNodeKind::NumberLiteral, token.span, value: spelling)
    end

    private def parse_unary(operator : LexToken) : NodeRef
      if @nesting >= @budget.max_nesting
        raise ParserAbort.new(
          ParseStatus::BudgetExceeded,
          ParseIssue.new(ParseIssueCode::NestingLimit, "unary nesting budget exceeded", operator.span)
        )
      end

      @nesting += 1
      begin
        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator(operator.value)
        operand = parse_atom
        operand_span = arena.span_for(operand)
        arena.append(
          SyntaxNodeKind::Call,
          source_span(operator.span.start_byte, operand_span.end_byte),
          name: operator.value,
          children: [operand]
        )
      ensure
        @nesting -= 1
      end
    end

    private def signed_integer_token?(token : LexToken) : Bool
      token.kind.integer_literal? && token.value.bytesize > 1 &&
        token.value.byte_at(0).in?(0x2b_u8, 0x2d_u8)
    end

    private def unsigned_signed_integer(token : LexToken) : NodeRef
      digits = token.value.byte_slice(1, token.value.bytesize - 1)
      span = source_span(token.span.start_byte + 1, token.span.end_byte)
      unsupported(span, "integer is outside the admitted Int64 range") unless digits.to_i64?
      arena.append(SyntaxNodeKind::NumberLiteral, span, value: digits)
    end

    private def append_binary_call(operator : String, left : NodeRef, right : NodeRef, left_span : SourceSpan, right_span : SourceSpan) : NodeRef
      arena.append(
        SyntaxNodeKind::Call,
        source_span(left_span.start_byte, right_span.end_byte),
        name: operator,
        children: [left, right]
      )
    end

    private def parse_name(token : LexToken) : NodeRef
      state = @bindings[token.value]?
      if state.try(&.initializing?)
        reject(token.span, ParseIssueCode::SelfInitialization, "#{token.value} is read before initialization")
      elsif state.try(&.bound?)
        arena.append(SyntaxNodeKind::Var, token.span, name: token.value)
      else
        arena.append(SyntaxNodeKind::Call, token.span, name: token.value)
      end
    end

    private def parse_parenthesized(open : LexToken) : NodeRef
      if @nesting >= @budget.max_nesting
        raise ParserAbort.new(
          ParseStatus::BudgetExceeded,
          ParseIssue.new(ParseIssueCode::NestingLimit, "parenthesis nesting budget exceeded", open.span)
        )
      end

      consume_item
      @nesting += 1
      begin
        skip_horizontal_and_comments
        if item = current_item
          if item.is_a?(LexTrivia) && item.kind.newline?
            unsupported(item.span, "multiline parentheses are outside the parser slice")
          end
        end
        inner = parse_expression
        skip_horizontal_and_comments
        case item = current_item
        when LexToken
          if item.kind.right_paren?
            consume_item
            inner_span = arena.span_for(inner)
            arena.append(
              SyntaxNodeKind::ExpressionsParen,
              source_span(open.span.start_byte, item.span.end_byte),
              children: [inner]
            )
          elsif item.kind.semicolon?
            unsupported(item.span, "grouped statement sequences are outside the parser slice")
          else
            unsupported(item.span, "parenthesized expression form is outside the parser slice")
          end
        when LexTrivia
          if item.kind.newline?
            unsupported(item.span, "multiline parentheses are outside the parser slice")
          else
            unsupported(item.span, "parenthesized expression form is outside the parser slice")
          end
        when nil
          reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close group")
        else
          unsupported(item.span, "parenthesized expression form is outside the parser slice")
        end
      ensure
        @nesting -= 1
      end
    end

    private def parse_if(open : LexToken) : NodeRef
      enter_control!(open, "if")
      consume_item
      begin
        condition = parse_expression
        unsupported_separator = !consume_control_separators
        then_statements = parse_control_body(["elsif", "else", "end"] of String)
        unsupported_body = then_statements.empty?
        saw_elsif = false

        while control_keyword?("elsif")
          saw_elsif = true
          consume_item
          elsif_condition = parse_expression
          unsupported_separator ||= !consume_control_separators
          elsif_body = parse_control_body(["elsif", "else", "end"] of String)
          unsupported_body ||= elsif_body.empty?
          # Keep parsing every arm so a missing matching `end` is still a syntax
          # error instead of being hidden by this increment's Unsupported edge.
          elsif_condition
        end

        else_statements = [] of NodeRef
        saw_else = false
        if control_keyword?("else")
          saw_else = true
          consume_item
          unsupported_separator ||= !consume_control_separators
          else_statements = parse_control_body(["end"] of String)
          unsupported_body ||= else_statements.empty?
        end

        terminator = consume_control_end!("if")
        complete_span = source_span(open.span.start_byte, terminator.span.end_byte)
        if !saw_else || saw_elsif || unsupported_body || unsupported_separator
          unsupported(complete_span, "this valid if form is outside the bounded control slice")
        end

        then_body = body_node(then_statements)
        else_body = body_node(else_statements)
        arena.append(
          SyntaxNodeKind::If,
          complete_span,
          children: [condition, then_body.not_nil!, else_body.not_nil!]
        )
      ensure
        @nesting -= 1
      end
    end

    private def parse_while(open : LexToken) : NodeRef
      enter_control!(open, "while")
      consume_item
      begin
        condition = parse_expression
        unsupported_separator = !consume_control_separators
        statements = parse_control_body(["end"] of String)
        terminator = consume_control_end!("while")
        complete_span = source_span(open.span.start_byte, terminator.span.end_byte)
        if statements.empty? || unsupported_separator
          unsupported(complete_span, "this valid while form is outside the bounded control slice")
        end

        body = body_node(statements)
        arena.append(SyntaxNodeKind::While, complete_span, children: [condition, body.not_nil!])
      ensure
        @nesting -= 1
      end
    end

    private def enter_control!(open : LexToken, name : String) : Nil
      if @nesting >= @budget.max_nesting
        raise ParserAbort.new(
          ParseStatus::BudgetExceeded,
          ParseIssue.new(ParseIssueCode::NestingLimit, "#{name} nesting budget exceeded", open.span)
        )
      end
      @nesting += 1
    end

    private def consume_control_separators : Bool
      separated = false
      loop do
        skip_horizontal_and_comments
        item = current_item
        case item
        when LexTrivia
          if item.kind.newline?
            consume_item
            separated = true
          else
            break
          end
        when LexToken
          if item.kind.semicolon?
            consume_item
            separated = true
          else
            break
          end
        else
          break
        end
      end

      if token = current_token
        if token.kind.keyword? && token.value == "then"
          reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword then")
        end
      end
      separated
    end

    private def parse_control_body(stop_words : Array(String)) : Array(NodeRef)
      statements = [] of NodeRef
      skip_separators
      loop do
        item = current_item
        break unless item

        if token = item.as?(LexToken)
          break if token.kind.keyword? && stop_words.includes?(token.value)
          if token.kind.keyword? && token.value.in?("else", "elsif", "end", "then")
            reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
          end
        end

        statements << parse_statement
        skip_horizontal_and_comments
        case item = current_item
        when nil
          break
        when LexTrivia
          if item.kind.newline?
            skip_separators
          else
            unsupported(item.span, "unexpected trivia after control expression")
          end
        when LexToken
          if item.kind.semicolon?
            consume_item
            skip_separators
          elsif item.kind.keyword? && stop_words.includes?(item.value)
            break
          elsif item.kind.keyword? && item.value.in?("else", "elsif", "end", "then")
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
          else
            unsupported(item.span, "valid same-line control-body syntax is outside the parser slice")
          end
        else
          unsupported(item.span, "control-body syntax is outside the parser slice")
        end
      end
      statements
    end

    private def control_keyword?(word : String) : Bool
      if token = current_token
        token.kind.keyword? && token.value == word
      else
        false
      end
    end

    private def consume_control_end!(construct : String) : LexToken
      token = current_token
      if token && token.kind.keyword? && token.value == "end"
        consume_item.as(LexToken)
      elsif token
        reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        reject(eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end

    private def body_node(statements : Array(NodeRef)) : NodeRef?
      return nil if statements.empty?
      return statements.first if statements.size == 1

      first_span = arena.span_for(statements.first)
      last_span = arena.span_for(statements.last)
      arena.append(
        SyntaxNodeKind::Expressions,
        source_span(first_span.start_byte, last_span.end_byte),
        children: statements
      )
    end

    private def skip_separators : Nil
      loop do
        skip_horizontal_and_comments
        item = current_item
        case item
        when LexTrivia
          if item.kind.newline?
            consume_item
          else
            break
          end
        when LexToken
          if item.kind.semicolon?
            consume_item
          else
            break
          end
        else
          break
        end
      end
      skip_horizontal_and_comments
    end

    private def skip_horizontal_and_comments : Nil
      while item = @items[@cursor]?
        if item.is_a?(LexTrivia) && (item.kind.horizontal_space? || item.kind.comment?)
          @cursor += 1
        else
          break
        end
      end
    end

    private def current_item : LexItem?
      skip_horizontal_and_comments
      @items[@cursor]?
    end

    private def current_token : LexToken?
      current_item.as?(LexToken)
    end

    private def consume_item : LexItem
      item = current_item || raise ArgumentError.new("cannot consume at end of input")
      @cursor += 1
      item
    end

    private def peek_after_ignored(position : Int32) : LexItem?
      while item = @items[position]?
        if item.is_a?(LexTrivia) && (item.kind.horizontal_space? || item.kind.comment?)
          position += 1
        else
          return item
        end
      end
      nil
    end

    private def source_span(start_byte : Int64, end_byte : Int64) : SourceSpan
      SourceSpan.new(@revision, start_byte, end_byte)
    end

    private def eof_span : SourceSpan
      SourceSpan.new(@revision, @revision.byte_size, @revision.byte_size)
    end

    private def reject(range : SourceSpan | RawByteRange, code : ParseIssueCode, message : String) : NoReturn
      raise ParserAbort.new(ParseStatus::Rejected, ParseIssue.new(code, message, range))
    end

    private def unsupported(range : SourceSpan | RawByteRange, message : String) : NoReturn
      raise ParserAbort.new(ParseStatus::Unsupported, ParseIssue.new(ParseIssueCode::UnsupportedSyntax, message, range))
    end

    private def invalid_increment_decrement_prefix(span : SourceSpan) : String?
      return nil if span.end_byte - span.start_byte < 2

      first = @revision.byte_at(span.start_byte)
      second = @revision.byte_at(span.start_byte + 1)
      return "--" if first == 0x2d_u8 && second == 0x2d_u8
      return "++" if first == 0x2b_u8 && second == 0x2b_u8

      nil
    end
  end
end
