module AdamasV2
  # Mutable services with one parse-call lifetime. Grammar collaborators share
  # this session instead of owning cursors, arenas, bindings, or budgets.
  private class ParseSession
    getter revision : SourceRevision
    getter budget : ParseBudget

    @cursor : TokenCursor
    @arena : SyntaxArenaBuilder
    @bindings : Hash(String, ParseBindingState)
    @nesting : Int32

    def initialize(@revision : SourceRevision, @budget : ParseBudget, items : Array(LexItem))
      @cursor = TokenCursor.new(items)
      @arena = SyntaxArenaBuilder.new(@revision, @budget)
      @bindings = {} of String => ParseBindingState
      @nesting = 0
    end

    def current_item : LexItem?
      @cursor.current_item
    end

    def current_token : LexToken?
      @cursor.current_token
    end

    def consume_item : LexItem
      @cursor.consume_item
    end

    def raw_item_at(offset : Int32) : LexItem?
      @cursor.raw_item_at(offset)
    end

    def peek_after_ignored(offset : Int32) : LexItem?
      @cursor.peek_after_ignored(offset)
    end

    def skip_horizontal_and_comments : Nil
      @cursor.skip_horizontal_and_comments
    end

    def advance_raw(count : Int32) : Nil
      @cursor.advance_raw(count)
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
      integer_literal : IntegerLiteralPayload? = nil,
    ) : NodeRef
      @arena.append(kind, span, name, value, children, call_form, name_span, path_is_absolute, is_struct, is_abstract, visibility, end_span, integer_literal)
    end

    def span_for(ref : NodeRef) : SourceSpan
      @arena.span_for(ref)
    end

    def bare_call?(ref : NodeRef) : Bool
      @arena.bare_call?(ref)
    end

    def local_variable?(ref : NodeRef) : Bool
      @arena.local_variable?(ref)
    end

    def parenthesized_expression?(ref : NodeRef) : Bool
      @arena.parenthesized_expression?(ref)
    end

    def finish(root : NodeRef) : SyntaxTree
      @arena.finish(root)
    end

    def source_span(start_byte : Int64, end_byte : Int64) : SourceSpan
      SourceSpan.new(@revision, start_byte, end_byte)
    end

    def eof_span : SourceSpan
      source_span(@revision.byte_size, @revision.byte_size)
    end

    def reject(range : SourceSpan | RawByteRange, code : ParseIssueCode, message : String) : NoReturn
      raise ParserAbort.new(ParseStatus::Rejected, ParseIssue.new(code, message, range))
    end

    def unsupported(range : SourceSpan | RawByteRange, message : String) : NoReturn
      raise ParserAbort.new(ParseStatus::Unsupported, ParseIssue.new(ParseIssueCode::UnsupportedSyntax, message, range))
    end

    def binding_state(name : String) : ParseBindingState?
      @bindings[name]?
    end

    def begin_binding(name : String) : Nil
      @bindings[name] = ParseBindingState::Initializing
    end

    def bind(name : String) : Nil
      @bindings[name] = ParseBindingState::Bound
    end

    def with_bindings(names : Set(String), &block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = {} of String => ParseBindingState
      names.each { |name| @bindings[name] = ParseBindingState::Bound }
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    def with_nesting(range : SourceSpan | RawByteRange, name : String, &block : -> T) : T forall T
      if @nesting >= @budget.max_nesting
        raise ParserAbort.new(
          ParseStatus::BudgetExceeded,
          ParseIssue.new(ParseIssueCode::NestingLimit, "#{name} nesting budget exceeded", range)
        )
      end
      @nesting += 1
      begin
        yield
      ensure
        @nesting -= 1
      end
    end
  end
end
