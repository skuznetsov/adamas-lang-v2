module AdamasV2
  # Mutable services with one parse-call lifetime. Grammar collaborators share
  # this session instead of owning cursors, arenas, bindings, or budgets.
  private class ParseSession
    getter revision : SourceRevision
    getter budget : ParseBudget
    getter language_profile : SourceLanguageProfile

    @declared_enums = Set(String).new
    @forward_enums : Set(String)?
    @in_match_pattern = false

    def register_enum(name : String) : Nil
      @declared_enums << name
    end

    def declared_enum?(path : SyntaxNode) : Bool
      return false unless @language_profile.experimental_adamas? && path.kind.path? && !path.path_is_absolute && path.children.size >= 2
      owner = path.children[0...-1].map { |ref| node_for(ref).name }.join("::")
      return true if @declared_enums.includes?(owner)
      return false unless path.child_count == 2
      forward = @forward_enums ||= @source_layout.named_call_arguments_source_index.simple_enum_names
      forward.includes?(owner)
    end

    def with_match_arm_bindings(names : Array(String), &block : -> T) : T forall T
      return yield if names.empty?
      with_proc_literal_binding_scope(names) { yield }
    end

    def in_match_pattern? : Bool
      @in_match_pattern
    end

    def with_match_pattern(&block : -> T) : T forall T
      previous = @in_match_pattern
      @in_match_pattern = true
      begin
        yield
      ensure
        @in_match_pattern = previous
      end
    end

    @cursor : TokenCursor
    @arena : SyntaxArenaBuilder
    @bindings : Hash(String, ParseBindingState)
    @nesting : Int32
    @in_case_subject = false
    @call_block_depth : Int32
    @call_block_body_opening_starts : Array(Int64?)
    @receiver_shorthand_body_depth : Int32
    @empty_typed_hash_preflight_depth : Int32
    @definition_scope_depth : Int32
    @callable_definition_scope_depth : Int32
    @constant_assignment_rhs_scope_depth : Int32
    @multi_assignment_statement_routes : Array(Bool)
    @source_layout : SyntaxSourceLayout
    @has_is_a_predicate : Bool
    @has_proc_literal_node : Bool
    @proc_literal_body_depth : Int32
    @loop_transfer_method_host : Bool
    @loop_transfer_direct_root : Bool
    @loop_transfer_owner_static_candidate : Bool
    @loop_transfer_self_case_candidate : Bool
    @loop_transfer_body_depth : Int32
    @loop_transfer_callback_depth : Int32
    @loop_transfer_case_arm_authorized : Array(Bool)
    @is_a_predicate_shape_validator : IsAPredicateShapeValidator?

    def initialize(
      @revision : SourceRevision,
      @budget : ParseBudget,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @cursor = TokenCursor.new(@revision)
      @arena = SyntaxArenaBuilder.new(@revision, @budget)
      @bindings = {} of String => ParseBindingState
      @nesting = 0
      @call_block_depth = 0
      @call_block_body_opening_starts = [] of Int64?
      @receiver_shorthand_body_depth = 0
      @empty_typed_hash_preflight_depth = 0
      @definition_scope_depth = 0
      @callable_definition_scope_depth = 0
      @constant_assignment_rhs_scope_depth = 0
      @multi_assignment_statement_routes = [] of Bool
      @source_layout = SyntaxSourceLayout.new(@revision)
      @has_is_a_predicate = false
      @has_proc_literal_node = false
      @proc_literal_body_depth = 0
      @loop_transfer_method_host = false
      @loop_transfer_direct_root = false
      @loop_transfer_owner_static_candidate = false
      @loop_transfer_self_case_candidate = false
      @loop_transfer_body_depth = 0
      @loop_transfer_callback_depth = 0
      @loop_transfer_case_arm_authorized = [] of Bool
      @is_a_predicate_shape_validator = nil
    end

    def current_item : ParseEvent?
      if @empty_typed_hash_preflight_depth > 0
        if unsupported = @cursor.peek_after_ignored(0).as?(ParseUnsupported)
          if unsupported.span.start_byte < @revision.byte_size
            byte = @revision.byte_at(unsupported.span.start_byte)
            if byte == '{'.ord.to_u8
              @cursor.select_decision(LexScanDecision::EmptyTypedHash)
            elsif byte == '['.ord.to_u8 && unsupported.span.start_byte + 1 < @revision.byte_size &&
                  @revision.byte_at(unsupported.span.start_byte + 1) == ']'.ord.to_u8
              @cursor.select_decision(LexScanDecision::EmptyTypedArray)
            elsif byte == '['.ord.to_u8
              @cursor.select_decision(LexScanDecision::NonemptyArray)
            end
          end
        end
      end
      demand(@cursor.current_item)
    end

    # Observe committed source progress without demanding a scanner lookahead.
    # In particular, a provisional `//` suffix must remain available to the
    # expression tier that decides whether it is floor division.
    def committed_cursor_position : Int32
      @cursor.committed_checkpoint.position
    end

    def current_token : ParseToken?
      current_item.as?(ParseToken)
    end

    # Inspect the first token of an expression without consuming it. Nominal
    # and method expressions may start with a bare SymbolLiteral; callers use
    # this only at expression-entry points, so delimiter and label peeks keep
    # their ordinary scan context. A leading slash is classified in operand
    # position here, before the default scanner can reject it as unsupported.
    def expression_start_item(context : StatementContext, allow_symbol_literals : Bool = true) : ParseEvent?
      with_regex_operand do
        if allow_symbol_literals && context.in?(StatementContext::NominalBody, StatementContext::MethodBody)
          with_symbol_literals { current_item }
        else
          current_item
        end
      end
    end

    def expression_start_token(context : StatementContext) : ParseToken?
      expression_start_item(context).as?(ParseToken)
    end

    def consume_item : ParseEvent
      item = current_item || raise ArgumentError.new("cannot consume at end of input")
      @cursor.advance_raw(1)
      item
    end

    def raw_item_at(offset : Int32) : ParseEvent?
      @cursor.raw_item_at(offset)
    end

    # Type-colon scanning separates a spelling that Crystal reads as a symbol.
    # Keep the spacing error at the colon in both def and Proc result positions.
    def reject_compact_crystal_type_symbol!(colon : ParseToken, subject : String, following_offset : Int32 = 0) : Nil
      return unless @language_profile.crystal?

      following = @cursor.raw_item_at(following_offset)
      return unless following && following.span.start_byte == colon.span.end_byte

      # The bounded scanner can surface a percent-prefixed spelling as an
      # unsupported event, so use only the adjacent source byte. Guard EOF in
      # case the cursor exposes a zero-width event there.
      percent_prefix = colon.span.end_byte < @revision.byte_size &&
                       @revision.byte_at(colon.span.end_byte) == '%'.ord.to_u8

      if following.is_a?(ParseToken)
        kind = following.kind
        return unless kind.identifier? || kind.constant? || kind.keyword? || kind.string_literal? ||
                      kind.instance_variable? || kind.class_variable? || kind.underscore? ||
                      kind.proc_arrow? || MethodDefinitionNameGrammar.operator_token?(kind) || percent_prefix
      else
        return unless percent_prefix ||
                      following.is_a?(ParseStringOpen) && @revision.byte_at(following.span.start_byte) == '"'.ord.to_u8
      end

      reject(colon.span, ParseIssueCode::UnexpectedToken, "a space is mandatory between ':' and #{subject}")
    end

    def peek_after_ignored(offset : Int32) : ParseEvent?
      @cursor.peek_after_ignored(offset)
    end

    # Recognize Crystal's keyword/label boundary without switching lexer
    # modes. Only whitespace and newlines may separate the keyword from the
    # colon, and the colon must be followed immediately by whitespace. A
    # comment between the keyword and colon stops the lookahead.
    def keyword_colon_space_follows?(keyword : ParseToken) : Bool
      offset = 0
      while item = @cursor.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.comment?
            offset += 1
            next
          end
        end
        break
      end

      actual = @cursor.raw_item_at(offset).try(&.as?(ParseToken))
      return false unless actual && actual.same_occurrence?(keyword)

      # Crystal's keyword/label check is character-based. A colon after a
      # keyword is not necessarily emitted as a Colon token by the current
      # lexical context, so authenticate the bounded source bytes after the
      # already-authenticated current keyword instead of requiring that token.
      byte = keyword.span.end_byte
      while byte < @revision.byte_size
        current = @revision.byte_at(byte)
        if current.in?(0x20_u8, 0x09_u8, 0x0a_u8)
          byte += 1
        elsif current == 0x0d_u8 && byte + 1 < @revision.byte_size && @revision.byte_at(byte + 1) == 0x0a_u8
          byte += 2
        else
          break
        end
      end
      return false if byte >= @revision.byte_size || @revision.byte_at(byte) != 0x3a_u8

      after_colon = byte + 1
      return false if after_colon >= @revision.byte_size

      following = @revision.byte_at(after_colon)
      following.in?(0x20_u8, 0x09_u8, 0x0a_u8) ||
        (following == 0x0d_u8 && after_colon + 1 < @revision.byte_size && @revision.byte_at(after_colon + 1) == 0x0a_u8)
    end

    # Observe, without demanding, a source-authentic binary // immediately
    # after a completed expression operand. The scanner's default slash event
    # extends to EOF, so its range is used only to locate the first slash byte;
    # the operator spelling and both boundaries come from the revision.
    def floor_division_candidate_after?(left_end_byte : Int64) : Bool
      unsupported = @cursor.peek_after_ignored(0).as?(ParseUnsupported)
      return false unless unsupported && unsupported.kind.context?

      operator_start = unsupported.span.start_byte
      return false unless @source_layout.skip_horizontal_only(left_end_byte, operator_start) == operator_start
      return false if operator_start < 0 || operator_start + 1 >= @revision.byte_size
      return false unless @revision.byte_at(operator_start) == 0x2f_u8 && @revision.byte_at(operator_start + 1) == 0x2f_u8
      return true if operator_start + 2 >= @revision.byte_size

      !@revision.byte_at(operator_start + 2).in?(0x2f_u8, 0x3d_u8)
    end

    # Observe a source-authentic product-tier operator or literal boundary
    # without demanding it. The expression parser uses this before asking for
    # a token so the scoped operator context can reclassify its scanner event.
    def multiplicative_operator_source_candidate_after?(left_end_byte : Int64) : Bool
      return true if floor_division_candidate_after?(left_end_byte)

      unsupported = @cursor.peek_after_ignored(0).as?(ParseUnsupported)
      return false unless unsupported
      reject_double_star_after!(left_end_byte, unsupported)

      operator_start = unsupported.span.start_byte
      return false unless @source_layout.skip_horizontal_only(left_end_byte, operator_start) == operator_start
      return false if operator_start < 0 || operator_start >= @revision.byte_size

      case @revision.byte_at(operator_start)
      when 0x2f_u8
        return false unless unsupported.kind.context?
        return false if operator_start + 1 < @revision.byte_size &&
                        @revision.byte_at(operator_start + 1).in?(0x2f_u8, 0x3d_u8)
        true
      when 0x25_u8
        return false unless unsupported.kind.context? || unsupported.kind.syntax?
        !PercentLiteralSourceShape.candidate?(@revision.bytes, operator_start.to_i32)
      else
        false
      end
    end

    private def reject_double_star_after!(left_end_byte : Int64, unsupported : ParseUnsupported) : Nil
      return unless unsupported.kind.syntax?

      operator_start = unsupported.span.start_byte
      return unless @source_layout.skip_horizontal_only(left_end_byte, operator_start) == operator_start
      return if operator_start < 0 || operator_start + 1 >= @revision.byte_size
      return unless @revision.byte_at(operator_start) == 0x2a_u8 &&
                    @revision.byte_at(operator_start + 1) == 0x2a_u8

      operand_start = operator_start + 2
      return if operand_start >= @revision.byte_size
      operand = @revision.byte_at(operand_start)
      return if operand.in?(0x2a_u8, 0x3d_u8) # Keep other unsupported operators distinct.

      right_gap = @source_layout.skip_horizontal_only(operand_start, operand_start + 1) == operand_start + 1
      right_line_continuation = left_end_byte != operator_start && !right_gap &&
                                operand.in?(0x0a_u8, 0x0d_u8) &&
                                exponentiation_right_operand_follows_newline?(operand_start)

      if left_end_byte == operator_start || right_gap || right_line_continuation
        unsupported(
          source_span(operator_start, operator_start + 2),
          "exponentiation is outside the expression slice"
        )
      end

      # Pin parses spaced-left, attached-right `**arg` as a command-call
      # double-splat. Bound that measured generic refusal at the operator.
      return if operand.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8, 0x23_u8)

      unsupported(
        source_span(operator_start, operator_start + 2),
        "source suffix is outside the parser slice"
      )
    end

    private def exponentiation_right_operand_follows_newline?(operator_end : Int64) : Bool
      operand_start = @source_layout.skip_syntax_trivia(operator_end, @revision.byte_size)
      return false unless operand_start && operand_start < @revision.byte_size
      return false if @revision.byte_at(operand_start).in?(0x2a_u8, 0x3d_u8)

      true
    end

    # Resolve the left call form only when Pin's slash lookahead could be a
    # command Regex. Pending assignment targets are materialized lazily through
    # the caller so ordinary writes do not publish speculative reads.
    def multiplicative_operator_candidate_after?(
      left_end_byte : Int64,
      left : NodeRef?,
      &materialize_left : -> NodeRef
    ) : Bool
      return false unless multiplicative_operator_source_candidate_after?(left_end_byte)

      unsupported = @cursor.peek_after_ignored(0).as?(ParseUnsupported)
      return true unless unsupported && unsupported.span.start_byte < @revision.byte_size &&
                         @revision.byte_at(unsupported.span.start_byte) == 0x2f_u8

      slash_start = unsupported.span.start_byte
      return true if slash_start + 1 < @revision.byte_size && @revision.byte_at(slash_start + 1) == 0x2f_u8
      return true unless command_regex_argument_shape_after?(left_end_byte, slash_start)

      left_ref = left || yield
      !unparenthesized_command_call?(left_ref)
    end

    private def command_regex_argument_shape_after?(left_end_byte : Int64, slash_start : Int64) : Bool
      return false unless slash_start > left_end_byte

      following_byte = slash_start + 1
      return false if following_byte >= @revision.byte_size

      byte = @revision.byte_at(following_byte)
      !byte.in?(0x00_u8, 0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8)
    end

    def nominal_constant_compound_assignment_ahead?(after_byte : Int64) : ParseToken?
      token = @cursor.peek_after_ignored(0).as?(ParseToken)
      return nil unless token && token.kind.compound_assignment?
      return nil unless SyntaxSourceLayout.new(@revision).skip_horizontal_only(after_byte, token.span.start_byte) == token.span.start_byte

      token
    end

    def skip_horizontal_and_comments : Nil
      @cursor.skip_horizontal_and_comments
    end

    # Header gaps are authenticated later as spaces, line breaks and comments;
    # a backslash before a line break is none of these.
    def refuse_line_continuation!(trivia : ParseTrivia, owner : String) : Nil
      return unless trivia.kind.line_continuation?
      unsupported(trivia.span, "line continuations inside #{owner} are outside the parser slice")
    end

    # Look for a continuation among the trivia that starts at `offset`.
    def refuse_line_continuation_after!(offset : Int32, owner : String) : Nil
      while trivia = raw_item_at(offset).as?(ParseTrivia)
        refuse_line_continuation!(trivia, owner)
        offset += 1
      end
    end

    # Crystal goes on to the next line for a path that has not started yet or
    # that stops after '::'.
    def refuse_line_break_before_path! : Nil
      return unless trivia = current_item.as?(ParseTrivia)

      following = first_token_after_trivia
      return unless following && (following.kind.constant? || following.kind.double_colon?)
      unsupported(trivia.span, "a line break before a path is outside the parser slice")
    end

    def refuse_line_break_before_condition!(item : ParseEvent?) : Nil
      return unless trivia = item.as?(ParseTrivia)
      return unless trivia.kind.newline?

      following = first_token_after_trivia
      return if following.nil? || (following.kind.keyword? && following.value == "end")
      unsupported(trivia.span, "a line break between a keyword and its condition is outside the parser slice")
    end

    def first_token_after_trivia : ParseToken?
      offset = 0
      while item = raw_item_at(offset)
        return item.as?(ParseToken) unless item.is_a?(ParseTrivia)
        offset += 1
      end
    end

    # The lexer keeps a `?` or `!` suffix with the name; C declarations are
    # validated without one.
    def refuse_suffixed_name!(name : ParseToken, owner : String) : Nil
      return unless name.value.ends_with?('?') || name.value.ends_with?('!')
      unsupported(name.span, "#{owner} with a '?' or '!' suffix are outside the parser slice")
    end

    # `a ? f nil : 1` and `a[f nil]` pass an argument to `f`. A value that
    # follows a name on its line is such an argument, whether or not commands
    # with it are read already.
    def refuse_further_argument!(item : ParseEvent?) : Nil
      return unless token = item.as?(ParseToken)
      cursor = start = token.span.start_byte
      while cursor > 0 && revision.byte_at(cursor - 1).in?(0x20_u8, 0x09_u8)
        cursor -= 1
      end
      return if cursor == start || cursor == 0 || revision.byte_at(cursor - 1) == 0x0a_u8
      return if token.value.in?("if", "unless", "while", "until", "rescue", "ensure", "then", "do", "else", "elsif", "when", "in", "end")
      return unless token.kind.in?(LexTokenKind::DoubleColon, LexTokenKind::ClassVariable, LexTokenKind::CharLiteral,
                      LexTokenKind::ProcArrow, LexTokenKind::Bang, LexTokenKind::Tilde, LexTokenKind::LeftBracket,
                      LexTokenKind::SpecialVariable, LexTokenKind::Keyword)
      unsupported(token.span, "a command argument of this form is outside the parser slice")
    end

    # `T.class` is a valid type that the parser does not carry yet.
    def refuse_metaclass_type!(dot : ParseToken?) : Nil
      return unless dot && dot.kind.dot? && peek_after_ignored(1).as?(ParseToken).try(&.value) == "class"
      unsupported(dot.span, "metaclass types are outside the parser slice")
    end

    def skip_horizontal_space : Nil
      while trivia = @cursor.raw_item_at(0).as?(ParseTrivia)
        break unless trivia.kind.horizontal_space?
        advance_raw(1)
      end
    end

    def with_scan_decision(decision : LexScanDecision, &block : -> T) : T forall T
      @cursor.with_decision(decision) do
        yield
      end
    end

    def with_ternary_delimiters(&block : -> T) : T forall T
      @cursor.with_ternary_delimiters do
        yield
      end
    end

    def with_brace_call_block_tokens(&block : -> T) : T forall T
      @cursor.with_brace_call_block_tokens do
        yield
      end
    end

    def with_floor_division_tokens(&block : -> T) : T forall T
      @cursor.with_floor_division_tokens do
        yield
      end
    end

    def with_multiplicative_tokens(&block : -> T) : T forall T
      @cursor.with_multiplicative_tokens do
        yield
      end
    end

    def with_symbol_literals(&block : -> T) : T forall T
      @cursor.with_symbol_literals do
        yield
      end
    end

    def with_common_brace_fat_arrow_tokens(&block : -> T) : T forall T
      @cursor.with_common_brace_fat_arrow_tokens do
        yield
      end
    end

    def with_regex_operand(&block : -> T) : T forall T
      @cursor.with_regex_operand do
        yield
      end
    end

    def enter_macro_template(
      expected_end_end_byte : Int32? = nil,
      scan_limit_end_byte : Int32? = nil,
    ) : Nil
      @cursor.enter_macro_template(expected_end_end_byte, scan_limit_end_byte)
    end

    def push_macro_template_control(kind : LexMacroTemplateControlKind) : Nil
      @cursor.push_macro_template_control(kind)
    end

    def next_macro_template_arm(kind : LexMacroTemplateControlKind) : Nil
      @cursor.next_macro_template_arm(kind)
    end

    def pop_macro_template_control(kind : LexMacroTemplateControlKind) : Nil
      @cursor.pop_macro_template_control(kind)
    end

    def push_macro_template_variable(open_byte : Int32) : Nil
      @cursor.push_macro_template_variable(open_byte)
    end

    def leave_macro_template : Nil
      @cursor.leave_macro_template
    end

    def leave_macro_template_control(close_span : SourceSpan) : Nil
      @cursor.leave_macro_template_control(close_span)
    end

    def abort_macro_template : Nil
      @cursor.abort_macro_template
    end

    def with_empty_typed_hash_preflight(&block : -> T) : T forall T
      previous = @cursor.context
      @empty_typed_hash_preflight_depth += 1
      begin
        yield
      ensure
        @empty_typed_hash_preflight_depth -= 1
        @cursor.select_context(previous)
      end
    end

    # Tracks admitted Crystal `def` syntax while parsing its complete
    # signature and body. This is lexical parser state, independent of
    # statement ownership and local bindings.
    def definition_scope? : Bool
      @definition_scope_depth > 0
    end

    # Ordinary method/function definitions prohibit nested annotation
    # declarations even while parsing a macro expression. MacroDef headers
    # also need the broader definition scope for assignment grammar, but are
    # not callable scopes and may contain AnnotationDef expressions.
    def callable_definition_scope? : Bool
      @callable_definition_scope_depth > 0
    end

    def with_definition_scope(callable : Bool = true, &block : -> T) : T forall T
      @definition_scope_depth += 1
      @callable_definition_scope_depth += 1 if callable
      begin
        yield
      ensure
        @definition_scope_depth -= 1
        @callable_definition_scope_depth -= 1 if callable
      end
    end

    # Constant initializer expressions have a separate lexical restriction:
    # a nested Path assignment is rejected even outside a method definition.
    def constant_assignment_rhs? : Bool
      @constant_assignment_rhs_scope_depth > 0
    end

    def with_constant_assignment_rhs_scope(&block : -> T) : T forall T
      @constant_assignment_rhs_scope_depth += 1
      begin
        yield
      ensure
        @constant_assignment_rhs_scope_depth -= 1
      end
    end

    def advance_raw(count : Int32) : Nil
      raise ArgumentError.new("raw cursor advancement must be nonnegative") if count < 0
      count.times do |offset|
        if item = @cursor.raw_item_at(offset.to_i32)
          demand(item)
        else
          break
        end
      end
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
      block_parameters : Array(BlockParameterMetadata) = [] of BlockParameterMetadata,
      header_span : SourceSpan? = nil,
      multi_assignment_layout : MultiAssignmentLayout? = nil,
      external_parameter_name : ExternalParameterNameMetadata? = nil,
      float_literal : FloatLiteralPayload? = nil,
      regex_options : String? = nil,
    ) : NodeRef
      ref = @arena.append(kind, span, name, value, children, call_form, name_span, path_is_absolute, is_struct, is_abstract, visibility, end_span, integer_literal, block_parameters, header_span, multi_assignment_layout, external_parameter_name, float_literal, regex_options)
      @has_is_a_predicate = true if kind.is_a_predicate?
      @has_proc_literal_node = true if kind.in?(SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
                                         SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody)
      ref
    end

    def multi_assignment_allowed?(context : StatementContext, slot : StatementSlot?) : Bool
      return false unless @multi_assignment_statement_routes.last? == true
      return false if @proc_literal_body_depth > 0
      return false unless context.top_level? || context.method_body? || context.control_body?

      slot.try do |value|
        if context.top_level?
          value.in?(StatementSlot::TopLevel, StatementSlot::ControlBody, StatementSlot::WhileBody,
            StatementSlot::CallBlockBody, StatementSlot::ExceptionBody)
        elsif context.method_body?
          if value.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody)
            loop_transfer_direct_root?
          elsif value == StatementSlot::DirectReceiverMethodBody
            loop_transfer_method_host?
          else
            value.in?(StatementSlot::ControlBody, StatementSlot::WhileBody,
              StatementSlot::CallBlockBody, StatementSlot::ExceptionBody)
          end
        else
          value.in?(StatementSlot::ControlBody, StatementSlot::WhileBody,
            StatementSlot::CallBlockBody, StatementSlot::ExceptionBody)
        end
      end || false
    end

    # Preserve the active statement route independently of loop-transfer
    # authority. Direct receiver methods can admit MultiAssign while retaining
    # their existing narrower transfer permissions.
    def with_multi_assignment_statement_route(
      context : StatementContext,
      slot : StatementSlot?,
      &block : -> T
    ) : T forall T
      inherited = @multi_assignment_statement_routes.last? == true
      direct_root = !in_call_block_scope? && context.top_level? && slot == StatementSlot::TopLevel
      direct_method = !in_call_block_scope? && context.method_body? &&
                      slot.try(&.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody)) == true &&
                      loop_transfer_direct_root?
      direct_receiver_method = !in_call_block_scope? && context.method_body? &&
                               slot == StatementSlot::DirectReceiverMethodBody &&
                               loop_transfer_method_host?
      nested_route = inherited &&
                     (context.top_level? || context.method_body? || context.control_body?) &&
                     slot.try(&.in?(StatementSlot::ControlBody, StatementSlot::WhileBody,
                       StatementSlot::CallBlockBody, StatementSlot::ExceptionBody)) == true
      route = (direct_root || direct_method || direct_receiver_method || nested_route) &&
              @proc_literal_body_depth == 0
      @multi_assignment_statement_routes << route
      begin
        yield
      ensure
        @multi_assignment_statement_routes.pop
      end
    end

    def span_for(ref : NodeRef) : SourceSpan
      @arena.span_for(ref)
    end

    # Resolve one immutable syntax node through the active arena. Keep this
    # bounded to a single validated handle; callers must not copy the arena.
    def node_for(ref : NodeRef) : SyntaxNode
      @arena.node_for(ref)
    end

    def is_a_predicate_shape_validator : IsAPredicateShapeValidator
      if validator = @is_a_predicate_shape_validator
        validator
      else
        validator = IsAPredicateShapeValidator.new(
          @revision,
          SyntaxSourceLayout.new(@revision, language_profile: @language_profile)
        )
        @is_a_predicate_shape_validator = validator
        validator
      end
    end

    def nodes_snapshot : Array(SyntaxNode)
      @arena.nodes_snapshot
    end

    def bare_call?(ref : NodeRef) : Bool
      @arena.bare_call?(ref)
    end

    def call_expression?(ref : NodeRef) : Bool
      @arena.call_expression?(ref)
    end

    def unparenthesized_command_call?(ref : NodeRef) : Bool
      @arena.unparenthesized_command_call?(ref)
    end

    def valid_constant_path?(ref : NodeRef) : Bool
      @arena.valid_constant_path?(ref)
    end

    def path_node?(ref : NodeRef) : Bool
      @arena.path_node?(ref)
    end

    def path_or_one_nilable_path?(ref : NodeRef) : Bool
      @arena.path_or_one_nilable_path?(ref)
    end

    def local_variable?(ref : NodeRef) : Bool
      @arena.local_variable?(ref)
    end

    def number_literal?(ref : NodeRef) : Bool
      @arena.number_literal?(ref)
    end

    def receiver_call?(ref : NodeRef) : Bool
      @arena.receiver_call?(ref)
    end

    def implicit_call_without_arguments?(ref : NodeRef) : Bool
      @arena.implicit_call_without_arguments?(ref)
    end

    def parenthesized_direct_call_with_one_argument?(ref : NodeRef) : Bool
      @arena.parenthesized_direct_call_with_one_argument?(ref)
    end

    def current_call_block_body_opening_start? : Int64?
      @call_block_body_opening_starts.last?
    end

    def index_write_call?(ref : NodeRef) : Bool
      @arena.index_write_call?(ref)
    end

    def call_with_block?(ref : NodeRef) : Bool
      @arena.call_with_block?(ref)
    end

    def contains_receiver_shorthand_marker?(ref : NodeRef) : Bool
      @arena.contains_receiver_shorthand_marker?(ref)
    end

    def in_call_block_scope? : Bool
      @call_block_depth > 0
    end

    def with_proc_literal_body_scope(&block : -> T) : T forall T
      @proc_literal_body_depth += 1
      begin
        yield
      ensure
        @proc_literal_body_depth -= 1
      end
    end

    def in_receiver_shorthand_body? : Bool
      @receiver_shorthand_body_depth > 0
    end

    def with_receiver_shorthand_body(&block : -> T) : T forall T
      @receiver_shorthand_body_depth += 1
      begin
        yield
      ensure
        @receiver_shorthand_body_depth -= 1
      end
    end

    def parenthesized_expression?(ref : NodeRef) : Bool
      @arena.parenthesized_expression?(ref)
    end

    def empty_typed_hash_expression?(ref : NodeRef) : Bool
      @arena.empty_typed_hash_expression?(ref)
    end

    def empty_typed_hash_case_subject?(ref : NodeRef) : Bool
      @arena.empty_typed_hash_case_subject?(ref)
    end

    def simple_relative_path?(ref : NodeRef) : Bool
      @arena.simple_relative_path?(ref)
    end

    def typed_array_literal_expression?(ref : NodeRef) : Bool
      @arena.typed_array_literal_expression?(ref)
    end

    def with_loop_transfer_method_scope(direct_root : Bool, owner_static_candidate : Bool, self_case_candidate : Bool, &block : -> T) : T forall T
      previous = {@loop_transfer_method_host, @loop_transfer_direct_root, @loop_transfer_owner_static_candidate, @loop_transfer_self_case_candidate}
      @loop_transfer_method_host = true
      @loop_transfer_direct_root = direct_root
      @loop_transfer_owner_static_candidate = owner_static_candidate
      @loop_transfer_self_case_candidate = self_case_candidate
      begin
        yield
      ensure
        @loop_transfer_method_host, @loop_transfer_direct_root, @loop_transfer_owner_static_candidate, @loop_transfer_self_case_candidate = previous
      end
    end

    def with_loop_transfer_body_scope(&block : -> T) : T forall T
      @loop_transfer_body_depth += 1
      begin
        yield
      ensure
        @loop_transfer_body_depth -= 1
      end
    end

    def with_loop_transfer_callback_scope(&block : -> T) : T forall T
      @loop_transfer_callback_depth += 1
      begin
        yield
      ensure
        @loop_transfer_callback_depth -= 1
      end
    end

    def with_loop_transfer_case_arm_scope(authorized : Bool, &block : -> T) : T forall T
      @loop_transfer_case_arm_authorized << authorized
      begin
        yield
      ensure
        @loop_transfer_case_arm_authorized.pop
      end
    end

    def loop_transfer_method_host? : Bool
      @loop_transfer_method_host
    end

    def loop_transfer_direct_root? : Bool
      @loop_transfer_method_host && @loop_transfer_direct_root
    end

    def loop_transfer_owner_static_candidate? : Bool
      @loop_transfer_method_host && @loop_transfer_owner_static_candidate
    end

    def loop_transfer_body_authorized? : Bool
      @loop_transfer_method_host && (@loop_transfer_direct_root || @loop_transfer_body_depth > 0 || @loop_transfer_callback_depth > 0)
    end

    # Expression-position Case has no statement slot to carry the active
    # method/body facts needed to parse its arms.
    def loop_transfer_case_expression_authorized? : Bool
      loop_transfer_body_authorized? || (@loop_transfer_method_host && @loop_transfer_self_case_candidate)
    end

    def loop_transfer_statement_authorized?(slot : StatementSlot) : Bool
      return false unless @loop_transfer_method_host
      return true if @loop_transfer_callback_depth > 0 && slot == StatementSlot::CallBlockBody
      return true if loop_transfer_case_arm_currently_authorized?
      return true if @loop_transfer_body_depth > 0 && slot.in?(StatementSlot::ControlBody, StatementSlot::WhileBody, StatementSlot::CallBlockBody)
      return true if @loop_transfer_direct_root && slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody)
      false
    end

    private def loop_transfer_case_arm_currently_authorized? : Bool
      @loop_transfer_case_arm_authorized.last? == true
    end

    def finish(root : NodeRef) : SyntaxTree
      nodes = nodes_snapshot
      source_layout = SyntaxSourceLayout.new(@revision, nodes, language_profile: @language_profile)
      named_call_source_index = source_layout.named_call_arguments_source_index
      exception_handler_source_index = ExceptionHandlerSourceIndex.new(@revision, named_call_source_index)
      exception_handler_owner = ExceptionHandlerOwnershipValidator.new(
        @revision,
        nodes,
        root,
        exception_handler_source_index
      )
      if offender_span = exception_handler_owner.first_unadmitted_span?
        unsupported(offender_span, "exception-handler source occurrence is outside the admitted syntax slice")
      elsif offender = exception_handler_owner.first_unadmitted
        unsupported(offender.span, "exception handler is outside an admitted source-owned owner")
      end

      yield_owner = YieldOwnershipValidator.new(
        @revision,
        nodes,
        root,
        exception_handler_source_index
      )
      if offender_span = yield_owner.first_unadmitted_span?
        unsupported(
          offender_span,
          YieldOwnershipValidator::SOURCE_REFUSAL
        )
      end

      call_block_source_shape_validator = CallBlockSourceShapeValidator.new(@revision, @source_layout, nodes)
      call_block_owner = CallBlockOwnerValidator.new(
        @revision, nodes, root, call_block_source_shape_validator, source_layout: source_layout
      )
      if offender = call_block_owner.first_unadmitted
        unsupported(offender.span, CallBlockOwnerValidator::OWNER_REFUSAL)
      end
      authenticated_brace_call_block_routes = call_block_owner.admitted_route_mask
      authenticated_common_call_block_routes = call_block_owner.common_owner_route_mask

      if @has_proc_literal_node
        if offender = ProcLiteralOwnershipValidator.new(
             @revision,
             nodes,
             root,
             exception_handler_owner,
             authenticated_brace_call_block_routes,
             call_block_source_shape_validator,
             authenticated_common_call_block_routes,
             language_profile: @language_profile,
             source_layout: source_layout,
           ).first_unadmitted
          unsupported(offender.span, "ProcLiteral is outside an admitted expression owner")
        end
      end
      if @has_is_a_predicate
        predicate_nodes = nodes_snapshot
        if offender = is_a_predicate_shape_validator.first_unshaped(predicate_nodes)
          unsupported(offender.span, "IsAPredicate receiver or type is outside the measured syntax shape")
        end
      end
      if offender = RespondsToPredicateSyntax.first_unowned(@revision, nodes)
        unsupported(offender.span, "responds_to? is outside the authored receiver and selector operand layout")
      end
      if offender = ClassVariableOpAssignmentOwnershipValidator.first_unadmitted_for_parser(nodes, @source_layout)
        unsupported(offender.span, ClassVariableOpAssignmentOwnershipValidator::FAILURE_MESSAGE)
      end
      @arena.finish(root, language_profile: @language_profile)
    end

    def source_span(start_byte : Int64, end_byte : Int64) : SourceSpan
      SourceSpan.new(@revision, start_byte, end_byte)
    end

    def eof_span : SourceSpan
      source_span(@revision.byte_size, @revision.byte_size)
    end

    # `line_bound` marks a rule that forbids another line by itself.
    def reject(range : SourceSpan | RawByteRange, code : ParseIssueCode, message : String,
               *, line_bound : Bool = false) : NoReturn
      # Crystal reads a backslash before a line break as a space, so it is never
      # itself the wrong token.
      if !line_bound && (trivia = @cursor.raw_item_at(0).as?(ParseTrivia)) && trivia.kind.line_continuation? &&
         trivia.span.start_byte == range.start_byte
        unsupported(range, "a line continuation at this position is outside the parser slice")
      end
      raise ParserAbort.new(ParseStatus::Rejected, ParseIssue.new(code, message, range))
    end

    private def demand(item : ParseEvent?) : ParseEvent?
      return nil unless item
      if (item.is_a?(ParseUnsupported) || item.is_a?(ParseRegexOpen)) && @cursor.context.type_syntax?
        reject_type_literal_opener!(item.span)
      end
      if error = item.as?(ParseLexError)
        code = case error.diagnostic.code
               when .leading_zero_integer?       then ParseIssueCode::LeadingZeroInteger
               when .integer_out_of_range?       then ParseIssueCode::IntegerOutOfRange
               when .decimal_int64_out_of_range? then ParseIssueCode::IntegerOutOfRange
               else                                   ParseIssueCode::LexicalError
               end
        raise ParserAbort.new(ParseStatus::Rejected, ParseIssue.new(code, error.diagnostic.message, parse_diagnostic_range(error)))
      end
      if unsupported = item.as?(ParseUnsupported)
        if operator = invalid_increment_decrement_prefix(unsupported.span)
          byte_offset = unsupported.span.start_byte + 1
          message = operator == "--" ? "postfix decrement is not supported, use `exp -= 1`" : "postfix increment is not supported, use `exp += 1`"
          reject(source_span(byte_offset, byte_offset), ParseIssueCode::UnexpectedToken, message)
        end
        if unsupported.kind.syntax? && leading_dot_number?(unsupported.span)
          reject(
            source_span(unsupported.span.start_byte, unsupported.span.start_byte + 1),
            ParseIssueCode::UnexpectedToken,
            ".1 style number literal is not supported, put 0 before dot",
          )
        end
        raise ParserAbort.new(
          ParseStatus::Unsupported,
          ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "source suffix is outside the parser slice", unsupported.span)
        )
      end
      item
    end

    # A literal opener can be a regex event or an unsupported suffix. In
    # type syntax its opener alone is enough to explain the refusal.
    private def reject_type_literal_opener!(span : SourceSpan) : Nil
      start_byte = span.start_byte
      return if start_byte >= span.end_byte

      width = case @revision.byte_at(start_byte)
              when 0x25_u8 # %
                PercentLiteralSourceShape.opener_width(start_byte, span.end_byte) do |offset|
                  @revision.byte_at(offset)
                end || 1
              when 0x2f_u8 # /
                if start_byte + 1 < span.end_byte && @revision.byte_at(start_byte + 1) == 0x2f_u8
                  unsupported(source_span(start_byte, start_byte + 2), "'//' is outside the parser slice in this type position")
                end
                1
              else
                return
              end
      reject(source_span(start_byte, start_byte + width), ParseIssueCode::UnexpectedToken, "expected a type at this literal opener")
    end

    private def parse_diagnostic_range(error : ParseLexError) : RawByteRange
      range = error.diagnostic.offending_range
      return range unless error.diagnostic.code.leading_zero_integer?
      return range unless range.start_byte == error.span.start_byte + 1 && range.end_byte == range.start_byte + 1

      sign = @revision.byte_at(error.span.start_byte)
      return range unless sign.in?(0x2b_u8, 0x2d_u8) && @revision.byte_at(range.start_byte) == 0x30_u8

      RawByteRange.new(@revision, error.span.start_byte, range.end_byte)
    end

    private def invalid_increment_decrement_prefix(span : SourceSpan) : String?
      return nil if span.end_byte - span.start_byte < 2

      first = @revision.byte_at(span.start_byte)
      second = @revision.byte_at(span.start_byte + 1)
      return "--" if first == 0x2d_u8 && second == 0x2d_u8
      return "++" if first == 0x2b_u8 && second == 0x2b_u8

      nil
    end

    private def leading_dot_number?(span : SourceSpan) : Bool
      return false if span.start_byte < 0 || span.start_byte + 1 >= @revision.byte_size
      return false unless @revision.byte_at(span.start_byte) == 0x2e_u8

      digit = @revision.byte_at(span.start_byte + 1)
      digit >= 0x30_u8 && digit <= 0x39_u8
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

    # An ordinary instance-variable assignment outside a def evaluates its
    # RHS without ambient locals, but an enclosing local assignment remains
    # initializing until its RHS completes. Keep only those barriers while
    # parsing the nested RHS, then restore the complete outer scope.
    def with_isolated_instance_variable_assignment_rhs(&block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = {} of String => ParseBindingState
      outer_bindings.each do |name, state|
        @bindings[name] = state if state == ParseBindingState::Initializing
      end
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    def with_proc_literal_binding_scope(parameter_names : Array(String), &block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = @bindings.dup
      parameter_names.each { |name| @bindings[name] = ParseBindingState::Bound }
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    # typeof operands share a copied local scope: assignments in one operand
    # affect later operands, while no binding escapes the typeof expression.
    def with_typeof_binding_scope(&block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = @bindings.dup
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    def with_call_block_binding_scope(
      parameters : Array(BlockParameterMetadata) = [] of BlockParameterMetadata,
      body_opening_start_byte : Int64? = nil,
      &block : -> T
    ) : T forall T
      outer_bindings = @bindings
      @bindings = @bindings.dup
      parameters.each do |parameter|
        parameter.named_leaves.each do |leaf|
          @bindings[leaf.name] = ParseBindingState::Bound
        end
      end
      @call_block_depth += 1
      @call_block_body_opening_starts << body_opening_start_byte
      begin
        yield
      ensure
        @bindings = outer_bindings
        @call_block_body_opening_starts.pop
        @call_block_depth -= 1
      end
    end

    # The case grammar reserves `in` during parsing of its subject.
    def with_case_subject(&) : NodeRef
      previous = @in_case_subject
      @in_case_subject = true
      begin
        yield
      ensure
        @in_case_subject = previous
      end
    end

    # Keep `match` a normal identifier unless a same-line subject is followed
    # by a When header. Inspect only this line and the immediately following
    # blank/comment lines, so ordinary command calls retain their spelling.
    def contextual_match_ahead?(token : ParseToken) : Bool
      return false unless @language_profile.experimental_adamas? &&
                          token.kind.identifier? && token.value == "match"
      cursor = token.span.end_byte
      return false if cursor >= @revision.byte_size || !@revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)

      while cursor < @revision.byte_size && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return false if cursor >= @revision.byte_size
      # An ordinary expression can itself end an enclosing when arm. Do
      # not borrow the next arm from it, even if it starts on the next line.
      first = @revision.byte_at(cursor)
      return false if "\n\r#=.,;*/<>%&|^)]}".to_slice.includes?(first)
      if first.in?('+'.ord.to_u8, '-'.ord.to_u8, '!'.ord.to_u8)
        return false if binding_state(token.value).try(&.bound?)
        return false if cursor + 1 >= @revision.byte_size || " \t=".to_slice.includes?(@revision.byte_at(cursor + 1))
      end
      layout = SyntaxSourceLayout.new(@revision, language_profile: @language_profile)
      return false if {"in", "and", "or", "as", "is_a?"}.any? { |word| layout.keyword_matches_at?(cursor, word) }

      # The subject must start on this line. The parser owns its grammar.
      while cursor < @revision.byte_size && @revision.byte_at(cursor) != 0x0a_u8
        cursor += 1
      end
      return false if cursor >= @revision.byte_size
      cursor += 1
      loop do
        while cursor < @revision.byte_size && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8, 0x0d_u8)
          cursor += 1
        end
        return false if cursor >= @revision.byte_size
        if @revision.byte_at(cursor) == 0x23_u8
          while cursor < @revision.byte_size && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
        elsif @revision.byte_at(cursor) != 0x0a_u8
          return layout.keyword_matches_at?(cursor, "when")
        end
        cursor += 1
      end
    end

    def scalar_membership_enabled? : Bool
      @language_profile.experimental_adamas? && !@in_case_subject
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
