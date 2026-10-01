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

    def append(
      kind : SyntaxNodeKind,
      span : SourceSpan,
      name : String? = nil,
      value : String? = nil,
      children : Array(NodeRef) = [] of NodeRef,
      call_form : CallForm? = nil,
      name_span : SourceSpan? = nil,
      path_is_absolute : Bool = false,
      is_struct : Bool = false,
      is_abstract : Bool = false,
      visibility : DeclarationVisibility? = nil,
      end_span : SourceSpan? = nil,
    ) : NodeRef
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
      @nodes << SyntaxNode.new(ref, kind, span, name, value, children, call_form, name_span, path_is_absolute, is_struct, is_abstract, visibility, end_span)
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
    @function_depth : Int32

    def initialize(@revision : SourceRevision, @budget : ParseBudget = ParseBudget.new)
      @items = [] of LexItem
      @cursor = 0
      @bindings = {} of String => ParseBindingState
      @arena = nil
      @nesting = 0
      @function_depth = 0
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
        @function_depth = 0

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
        statements << parse_statement(top_level: true)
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

    private def parse_statement(top_level : Bool = false) : NodeRef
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

      if token.kind.keyword? && token.value == "def"
        return parse_function_def(token) if top_level
        unsupported(token.span, "nested function definition is outside the parser slice")
      end

      if token.kind.keyword? && token.value.in?("module", "class", "struct", "enum")
        return parse_nominal_statement(token, top_level)
      end

      if token.kind.keyword? && token.value == "abstract"
        return parse_abstract_class(token, top_level)
      end

      if token.kind.keyword? && token.value.in?("private", "protected")
        return parse_visibility_modifier(token, top_level)
      end

      if token.kind.keyword? && token.value == "require"
        return parse_require(token) if top_level
        unsupported(token.span, "nested require is outside the parser slice")
      end

      if assignment_ahead?(token)
        parse_assignment(token)
      else
        parse_expression
      end
    end

    private def parse_require(keyword : LexToken) : NodeRef
      consume_item
      item = current_item
      unless item
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected a plain string after require")
      end
      string = item.as?(LexToken)
      unless string && string.kind.string_literal?
        reject(item.span, ParseIssueCode::UnexpectedToken, "expected a plain string after require")
      end
      consume_item
      arena.append(
        SyntaxNodeKind::Require,
        source_span(keyword.span.start_byte, string.span.end_byte),
        value: string.value
      )
    end

    private def parse_nominal_statement(open : LexToken, top_level : Bool) : NodeRef
      unless top_level
        if @function_depth > 0
          reject(open.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
        end
        unsupported(open.span, "nominal declarations inside control bodies are outside the parser slice")
      end
      parse_nominal_declaration(open)
    end

    private def parse_abstract_class(abstract_keyword : LexToken, top_level : Bool, in_nominal_body : Bool = false) : NodeRef
      consume_item
      skip_horizontal_and_comments
      declaration = current_token
      unless declaration && declaration.kind.keyword? && declaration.value == "class"
        unsupported(abstract_keyword.span, "abstract declaration form is outside the parser slice")
      end
      unless top_level || in_nominal_body
        if @function_depth > 0
          reject(declaration.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
        end
        unsupported(abstract_keyword.span, "nominal declarations inside control bodies are outside the parser slice")
      end
      parse_nominal_declaration(declaration, abstract_keyword)
    end

    private def parse_visibility_modifier(keyword : LexToken, top_level : Bool, in_nominal_body : Bool = false) : NodeRef
      visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
      consume_item
      skip_horizontal_and_comments
      declaration = current_token
      unless declaration && declaration.kind.keyword? && declaration.value.in?("module", "class", "struct", "enum")
        unsupported(keyword.span, "visibility declaration form is outside the parser slice")
      end
      unless top_level || in_nominal_body
        if @function_depth > 0
          reject(declaration.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
        end
        unsupported(keyword.span, "visibility declarations inside control bodies are outside the parser slice")
      end
      child = parse_nominal_declaration(declaration)
      child_span = arena.span_for(child)
      arena.append(
        SyntaxNodeKind::VisibilityModifier,
        source_span(keyword.span.start_byte, child_span.end_byte),
        children: [child],
        visibility: visibility
      )
    end

    private def parse_nominal_declaration(open : LexToken, abstract_keyword : LexToken? = nil) : NodeRef
      declaration_kind = open.value
      unless open.kind.keyword? && declaration_kind.in?("module", "class", "struct", "enum")
        unsupported(open.span, "nominal declaration form is outside the parser slice")
      end
      enter_control!(abstract_keyword || open, "nominal declaration")
      consume_item
      begin
        start_byte = (abstract_keyword || open).span.start_byte
        name_path = parse_path("#{declaration_kind} name")
        children = [name_path]
        skip_horizontal_and_comments

        if current_token.try(&.kind.left_paren?)
          if declaration_kind == "enum"
            reject(current_token.not_nil!.span, ParseIssueCode::UnexpectedToken, "enum type parameters are not supported by Crystal")
          end
          children << parse_type_parameter_list
          skip_horizontal_and_comments
        end

        is_struct = declaration_kind == "struct"
        is_abstract = !abstract_keyword.nil?
        if is_abstract && declaration_kind != "class"
          unsupported(open.span, "abstract non-class declaration is outside the parser slice")
        end

        if declaration_kind.in?("class", "struct") && current_token.try(&.kind.less?)
          consume_item
          children << parse_path("superclass")
          skip_horizontal_and_comments
          if current_token.try(&.kind.left_paren?)
            unsupported(current_token.not_nil!.span, "generic superclass application is outside the parser slice")
          end
        elsif declaration_kind == "enum" && current_token.try(&.kind.colon?)
          consume_item
          children << parse_path("enum base")
          skip_horizontal_and_comments
          if current_token.try(&.kind.left_paren?)
            reject(current_token.not_nil!.span, ParseIssueCode::UnexpectedToken, "enum base paths cannot have type arguments")
          end
        end

        next_item = current_item
        if next_item.is_a?(LexToken) && next_item.kind.double_colon?
          unsupported(next_item.span, "declaration path trivia form is outside the parser slice")
        end
        if next_item.is_a?(LexToken) && !next_item.kind.in?(LexTokenKind::Keyword, LexTokenKind::Semicolon)
          unless next_item.kind.keyword? && next_item.value == "end"
            unsupported(next_item.span, "same-line declaration header syntax is outside the parser slice")
          end
        end
        if next_item.is_a?(LexToken) && next_item.kind.keyword? && next_item.value.in?("abstract", "module", "class", "struct", "enum", "private", "protected")
          unsupported(next_item.span, "declaration header requires a statement separator")
        end

        separated = consume_declaration_separators
        declaration_ref = if declaration_kind == "enum"
                            body, terminator = parse_enum_body(separated)
                            children << body
                            arena.append(
                              SyntaxNodeKind::EnumDef,
                              source_span(start_byte, terminator.span.end_byte),
                              children: children,
                              end_span: terminator.span
                            )
                          else
                            body, terminator = parse_nominal_body(separated)
                            children << body
                            if declaration_kind == "module"
                              arena.append(
                                SyntaxNodeKind::ModuleDef,
                                source_span(start_byte, terminator.span.end_byte),
                                children: children,
                                end_span: terminator.span
                              )
                            else
                              arena.append(
                                SyntaxNodeKind::ClassDef,
                                source_span(start_byte, terminator.span.end_byte),
                                children: children,
                                is_struct: is_struct,
                                is_abstract: is_abstract,
                                end_span: terminator.span
                              )
                            end
                          end
        declaration_ref
      ensure
        @nesting -= 1
      end
    end

    private def parse_path(context : String) : NodeRef
      skip_horizontal_and_comments
      first = current_item
      unless first
        reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} path")
      end

      absolute = false
      path_start = first.span.start_byte
      if separator = first.as?(LexToken)
        if separator.kind.double_colon?
          absolute = true
          consume_item
          path_start = separator.span.start_byte
          prepare_path_segment_after_separator
        end
      end

      segments = [] of NodeRef
      segment = current_item.as?(LexToken)
      unless segment
        item = current_item
        reject(item ? item.span : eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} path segment")
      end
      unless segment.kind.constant?
        reject(segment.span, ParseIssueCode::UnexpectedToken, "expected a constant path segment for #{context}")
      end
      loop do
        segment = current_item.as?(LexToken)
        unless segment && segment.kind.constant?
          item = current_item
          reject(item ? item.span : eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} path segment")
        end
        consume_item
        segments << arena.append(SyntaxNodeKind::PathSegment, segment.span, name: segment.value)

        next_item = @items[@cursor]?
        separator = next_item.as?(LexToken?)
        break unless separator && separator.kind.double_colon?
        consume_item
        prepare_path_segment_after_separator
      end

      last_span = arena.span_for(segments.last)
      arena.append(
        SyntaxNodeKind::Path,
        source_span(path_start, last_span.end_byte),
        children: segments,
        path_is_absolute: absolute
      )
    end

    private def parse_type_parameter_list : NodeRef
      opening = current_token || reject(eof_span, ParseIssueCode::UnexpectedToken, "expected '(' before type parameters")
      consume_item
      parameters = [] of NodeRef
      names = [] of String
      skip_type_parameter_trivia
      if current_token.try(&.kind.right_paren?)
        reject(current_token.not_nil!.span, ParseIssueCode::UnexpectedToken, "expected a type parameter")
      end

      loop do
        token = current_token
        unless token
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a type parameter or ')'")
        end
        if token.kind.star?
          unsupported(token.span, "splat type parameters are outside the parser slice")
        end
        unless token.kind.constant?
          reject(token.span, ParseIssueCode::UnexpectedToken, "type parameters must be constant identifiers")
        end
        if names.includes?(token.value)
          reject(token.span, ParseIssueCode::UnexpectedToken, "duplicate type parameter #{token.value}")
        end
        consume_item
        names << token.value
        parameters << arena.append(SyntaxNodeKind::TypeParameter, token.span, name: token.value)
        skip_type_parameter_trivia
        case following = current_item
        when LexToken
          if following.kind.comma?
            consume_item
            skip_type_parameter_trivia
            if current_token.try(&.kind.right_paren?)
              consume_item
              break
            end
          elsif following.kind.right_paren?
            consume_item
            break
          else
            reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after type parameter")
          end
        when nil
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected ')' after type parameters")
        else
          reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after type parameter")
        end
      end

      closing = @items[@cursor - 1].as(LexToken)
      arena.append(
        SyntaxNodeKind::TypeParameterList,
        source_span(opening.span.start_byte, closing.span.end_byte),
        children: parameters
      )
    end

    private def skip_type_parameter_trivia : Nil
      while item = @items[@cursor]?
        case item
        when LexTrivia
          if item.kind.horizontal_space?
            @cursor += 1
          elsif item.kind.comment? || item.kind.newline?
            unsupported(item.span, "commented or multiline type-parameter lists are outside the parser slice")
          else
            break
          end
        else
          break
        end
      end
    end

    private def parse_nominal_body(separated : Bool) : Tuple(NodeRef, LexToken)
      declarations = [] of NodeRef
      loop do
        item = current_item
        unless item
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close nominal declaration")
        end
        if token = item.as?(LexToken)
          if token.kind.keyword? && token.value == "end"
            consume_item
            span = if first = declarations.first?
                     source_span(arena.span_for(first).start_byte, arena.span_for(declarations.last).end_byte)
                   else
                     source_span(token.span.start_byte, token.span.start_byte)
                   end
            return {arena.append(SyntaxNodeKind::NominalBody, span, children: declarations), token}
          end
          if token.kind.keyword? && token.value == "require"
            reject(token.span, ParseIssueCode::UnexpectedToken, "require is not allowed in a nominal declaration body")
          end
          unless separated
            unsupported(token.span, "nominal body declarations require a statement separator")
          end
          if token.kind.keyword? && token.value.in?("module", "class", "struct", "enum")
            declarations << parse_nominal_declaration(token)
          elsif token.kind.keyword? && token.value == "abstract"
            declarations << parse_abstract_class(token, false, in_nominal_body: true)
          elsif token.kind.keyword? && token.value.in?("private", "protected")
            declarations << parse_visibility_modifier(token, false, in_nominal_body: true)
          else
            unsupported(token.span, "nominal body member syntax is outside the parser slice")
          end
        else
          unsupported(item.span, "nominal body member syntax is outside the parser slice")
        end
        separated = consume_declaration_separators
      end
    end

    private def parse_enum_body(separated : Bool) : Tuple(NodeRef, LexToken)
      members = [] of NodeRef
      loop do
        item = current_item
        unless item
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close enum declaration")
        end
        if token = item.as?(LexToken)
          if token.kind.keyword? && token.value == "end"
            consume_item
            span = if first = members.first?
                     source_span(arena.span_for(first).start_byte, arena.span_for(members.last).end_byte)
                   else
                     source_span(token.span.start_byte, token.span.start_byte)
                   end
            return {arena.append(SyntaxNodeKind::EnumBody, span, children: members), token}
          end
          if token.kind.keyword? && token.value == "require"
            reject(token.span, ParseIssueCode::UnexpectedToken, "require is not allowed in an enum body")
          end
          unless separated
            unsupported(token.span, "enum members require a statement separator")
          end
          unless token.kind.constant?
            unsupported(token.span, "enum member syntax is outside the parser slice")
          end
          consume_item
          members << arena.append(SyntaxNodeKind::EnumMember, token.span, name: token.value)
          next_item = current_item
          if next_item.is_a?(LexToken) && next_item.kind.assign?
            unsupported(next_item.span, "assigned enum members are outside the parser slice")
          end
        else
          unsupported(item.span, "enum member syntax is outside the parser slice")
        end
        separated = consume_declaration_separators
      end
    end

    private def consume_declaration_separators : Bool
      separated = false
      loop do
        skip_horizontal_and_comments
        case item = current_item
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
      separated
    end

    private def prepare_path_segment_after_separator : Nil
      position = @cursor
      first_deferred_trivia : LexTrivia? = nil
      while item = @items[position]?
        trivia = item.as?(LexTrivia)
        break unless trivia

        if trivia.kind.horizontal_space?
          position += 1
        else
          first_deferred_trivia ||= trivia
          position += 1
        end
      end

      following = @items[position]?
      following_token = following.as?(LexToken?)
      unless following_token && following_token.kind.constant?
        reject(following ? following.span : eof_span, ParseIssueCode::UnexpectedToken, "expected a path segment after '::'")
      end

      if deferred_trivia = first_deferred_trivia
        unsupported(deferred_trivia.span, "newline or comment trivia after '::' is outside the parser slice")
      end

      @cursor = position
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
          children: [expression, right],
          call_form: CallForm::Operator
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
          children: [expression, right],
          call_form: CallForm::Operator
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
          children: [expression, right],
          call_form: CallForm::Operator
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
      when .string_literal?
        consume_item
        arena.append(SyntaxNodeKind::StringLiteral, token.span, value: token.value)
      when .identifier?
        if parenthesized_call_ahead?
          parse_direct_call(token)
        else
          consume_item
          parse_name(token)
        end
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
          children: [operand],
          call_form: CallForm::Operator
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
        children: [left, right],
        call_form: CallForm::Operator
      )
    end

    private def parse_name(token : LexToken) : NodeRef
      state = @bindings[token.value]?
      if state.try(&.initializing?)
        reject(token.span, ParseIssueCode::SelfInitialization, "#{token.value} is read before initialization")
      elsif state.try(&.bound?)
        arena.append(SyntaxNodeKind::Var, token.span, name: token.value)
      else
        arena.append(SyntaxNodeKind::Call, token.span, name: token.value, call_form: CallForm::Implicit, name_span: token.span)
      end
    end

    private def parenthesized_call_ahead? : Bool
      item = peek_after_ignored(@cursor + 1)
      item.is_a?(LexToken) && item.kind.left_paren?
    end

    private def parse_direct_call(name : LexToken) : NodeRef
      if @nesting >= @budget.max_nesting
        raise ParserAbort.new(
          ParseStatus::BudgetExceeded,
          ParseIssue.new(ParseIssueCode::NestingLimit, "call nesting budget exceeded", name.span)
        )
      end

      consume_item
      skip_horizontal_and_comments
      opening = current_item.as?(LexToken) || reject(name.span, ParseIssueCode::UnexpectedToken, "expected '(' after method name")
      reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '(' after method name") unless opening.kind.left_paren?
      consume_item
      @nesting += 1
      begin
        arguments = [] of NodeRef
        skip_horizontal_and_comments
        if item = current_item
          unsupported(item.span, "multiline parenthesized calls are outside the parser slice") if item.is_a?(LexTrivia) && item.kind.newline?
        end

        unless current_item.as?(LexToken).try(&.kind.right_paren?)
          if current_item.nil?
            reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
          end
          loop do
            argument = parse_expression
            arguments << argument
            skip_horizontal_and_comments
            item = current_item
            case item
            when LexToken
              if item.kind.comma?
                consume_item
                skip_horizontal_and_comments
                if newline = current_item.as?(LexTrivia)
                  unsupported(newline.span, "multiline parenthesized calls are outside the parser slice") if newline.kind.newline?
                end
                break if current_item.as?(LexToken).try(&.kind.right_paren?)
              elsif item.kind.right_paren?
                break
              else
                unsupported(item.span, "direct-call argument syntax is outside the parser slice")
              end
            when LexTrivia
              unsupported(item.span, "multiline parenthesized calls are outside the parser slice") if item.kind.newline?
              unsupported(item.span, "direct-call argument syntax is outside the parser slice")
            when nil
              reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
            else
              unsupported(item.span, "direct-call argument syntax is outside the parser slice")
            end

            break if current_item.as?(LexToken).try(&.kind.right_paren?)
          end
        end

        closing = current_item.as?(LexToken)
        reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call") unless closing
        reject(closing.span, ParseIssueCode::UnexpectedToken, "expected ')' to close call") unless closing.kind.right_paren?
        consume_item
        arena.append(
          SyntaxNodeKind::Call,
          source_span(name.span.start_byte, closing.span.end_byte),
          name: name.value,
          children: arguments,
          call_form: CallForm::ParenthesizedDirect,
          name_span: name.span
        )
      ensure
        @nesting -= 1
      end
    end

    private def parse_function_def(open : LexToken) : NodeRef
      consume_item
      name = current_item.as?(LexToken)
      unless name
        reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a function name after 'def'")
      end
      unless name.kind.identifier?
        unsupported(name.span, "function name form is outside the parser slice")
      end
      if name.value.ends_with?('?') || name.value.ends_with?('!')
        unsupported(name.span, "punctuated function names are outside the parser slice")
      end
      consume_item
      skip_horizontal_and_comments

      opening = current_item.as?(LexToken)
      unless opening
        if current_item.nil?
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a parenthesized function signature")
        end
        unsupported(current_item.not_nil!.span, "function signature form is outside the parser slice")
      end
      unsupported(opening.span, "function signature form is outside the parser slice") unless opening.kind.left_paren?
      consume_item

      parameters = [] of NodeRef
      parameter_names = Set(String).new
      skip_signature_trivia
      unless current_item.as?(LexToken).try(&.kind.right_paren?)
        loop do
          parameter_name = current_item.as?(LexToken)
          unless parameter_name
            if current_item.nil?
              reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a function parameter or ')'")
            end
            unsupported(current_item.not_nil!.span, "function parameter form is outside the parser slice")
          end
          unless parameter_name.kind.identifier? && !parameter_name.value.ends_with?('?') && !parameter_name.value.ends_with?('!')
            unsupported(parameter_name.span, "function parameter form is outside the parser slice")
          end
          if parameter_names.includes?(parameter_name.value)
            reject(parameter_name.span, ParseIssueCode::UnexpectedToken, "duplicate function parameter name #{parameter_name.value}")
          end
          parameter_names << parameter_name.value
          consume_item
          skip_horizontal_and_comments
          colon = current_item.as?(LexToken)
          unless colon
            if current_item.nil?
              reject(eof_span, ParseIssueCode::UnexpectedToken, "expected ':' and a parameter type")
            end
            unsupported(current_item.not_nil!.span, "untyped function parameters are outside the parser slice")
          end
          unsupported(colon.span, "expected ':' before parameter type") unless colon.kind.colon?
          consume_item
          skip_signature_trivia
          parameter_type = parse_type_name("parameter")
          parameter_type_span = arena.span_for(parameter_type)
          parameter_span = source_span(parameter_name.span.start_byte, parameter_type_span.end_byte)
          parameters << arena.append(
            SyntaxNodeKind::Parameter,
            parameter_span,
            name: parameter_name.value,
            children: [parameter_type],
            name_span: parameter_name.span
          )
          skip_signature_trivia
          item = current_item
          case item
          when LexToken
            if item.kind.comma?
              consume_item
              skip_signature_trivia
              break if current_item.as?(LexToken).try(&.kind.right_paren?)
            elsif item.kind.right_paren?
              break
            else
              reject(item.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after parameter")
            end
          when LexTrivia
            reject(item.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after parameter")
          when nil
            reject(eof_span, ParseIssueCode::UnexpectedToken, "expected ')' after function parameters")
          else
            unsupported(item.span, "function parameter list is outside the parser slice")
          end
        end
      end

      closing = current_item.as?(LexToken)
      reject(eof_span, ParseIssueCode::UnexpectedToken, "expected ')' after function parameters") unless closing
      reject(closing.span, ParseIssueCode::UnexpectedToken, "expected ')' after function parameters") unless closing.kind.right_paren?
      consume_item
      skip_horizontal_and_comments
      return_colon = current_item.as?(LexToken)
      unless return_colon
        if current_item.nil?
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a result type after function signature")
        end
        unsupported(current_item.not_nil!.span, "inferred function return types are outside the parser slice")
      end
      unsupported(return_colon.span, "expected ':' before function result type") unless return_colon.kind.colon?
      consume_item
      skip_signature_trivia
      return_type = parse_type_name("result")
      return_span = arena.span_for(return_type)
      signature_span = source_span(opening.span.start_byte, return_span.end_byte)
      signature_children = parameters + [return_type]
      signature = arena.append(SyntaxNodeKind::FunctionSignature, signature_span, children: signature_children)

      outer_bindings = @bindings
      @bindings = {} of String => ParseBindingState
      parameter_names.each { |parameter| @bindings[parameter] = ParseBindingState::Bound }
      @function_depth += 1
      begin
        consume_function_body_separator
        body_statements = parse_control_body(["end"] of String)
        terminator = consume_control_end!("def")
        body_expression = body_node(body_statements)
        body_span = if body_ref = body_expression
                      arena.span_for(body_ref)
                    else
                      source_span(terminator.span.start_byte, terminator.span.start_byte)
                    end
        body_children = body_expression ? [body_expression.not_nil!] : [] of NodeRef
        function_body = arena.append(SyntaxNodeKind::FunctionBody, body_span, children: body_children)
        definition_span = source_span(open.span.start_byte, terminator.span.end_byte)
        arena.append(
          SyntaxNodeKind::FunctionDef,
          definition_span,
          name: name.value,
          children: [signature, function_body],
          name_span: name.span
        )
      ensure
        @function_depth -= 1
        @bindings = outer_bindings
      end
    end

    private def parse_type_name(context : String) : NodeRef
      token = current_item.as?(LexToken)
      unless token
        if current_item.nil?
          reject(eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} type name")
        end
        unsupported(current_item.not_nil!.span, "#{context} type syntax is outside the parser slice")
      end
      unless token.kind.constant?
        unsupported(token.span, "#{context} type syntax is outside the parser slice")
      end
      consume_item
      if following = current_item.as?(LexToken)
        if following.kind.double_colon? || following.kind.left_paren?
          unsupported(following.span, "qualified and generic #{context} types are outside the parser slice")
        end
      end
      arena.append(SyntaxNodeKind::TypeName, token.span, value: token.value)
    end

    private def skip_signature_trivia : Nil
      loop do
        item = @items[@cursor]?
        if item.is_a?(LexTrivia) && (item.kind.horizontal_space? || item.kind.comment? || item.kind.newline?)
          @cursor += 1
        else
          break
        end
      end
    end

    private def consume_function_body_separator : Nil
      loop do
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
        skip_horizontal_and_comments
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
