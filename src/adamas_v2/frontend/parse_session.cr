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
    @call_block_depth : Int32
    @call_block_body_opening_starts : Array(Int64?)
    @receiver_shorthand_context_depth : Int32
    @receiver_shorthand_suppression_depth : Int32
    @receiver_shorthand_body_depth : Int32
    @empty_typed_hash_preflight_depth : Int32
    @exclusive_index_range_method_scopes : Array(Bool)
    @exclusive_index_range_bound_names : Array(Set(String))
    @exclusive_index_range_statement_depth : Int32
    @source_layout : SyntaxSourceLayout
    @has_is_a_predicate : Bool
    @has_generic_application_node : Bool
    @has_proc_literal_node : Bool
    @has_loop_transfer_node : Bool
    @has_return_node : Bool
    @has_named_argument : Bool
    @receiver_bearing_method_body_scopes : Array(Bool)
    @proc_literal_body_depth : Int32
    @loop_transfer_method_host : Bool
    @loop_transfer_direct_root : Bool
    @loop_transfer_owner_static_candidate : Bool
    @loop_transfer_self_case_candidate : Bool
    @loop_transfer_body_depth : Int32
    @loop_transfer_callback_depth : Int32
    @is_a_predicate_shape_validator : IsAPredicateShapeValidator?
    @assignment_rhs_if_method_start_byte : Int64?

    def initialize(@revision : SourceRevision, @budget : ParseBudget)
      @cursor = TokenCursor.new(@revision)
      @arena = SyntaxArenaBuilder.new(@revision, @budget)
      @bindings = {} of String => ParseBindingState
      @nesting = 0
      @call_block_depth = 0
      @call_block_body_opening_starts = [] of Int64?
      @receiver_shorthand_context_depth = 0
      @receiver_shorthand_suppression_depth = 0
      @receiver_shorthand_body_depth = 0
      @empty_typed_hash_preflight_depth = 0
      @exclusive_index_range_method_scopes = [] of Bool
      @exclusive_index_range_bound_names = [] of Set(String)
      @exclusive_index_range_statement_depth = 0
      @source_layout = SyntaxSourceLayout.new(@revision)
      @has_is_a_predicate = false
      @has_generic_application_node = false
      @has_proc_literal_node = false
      @has_loop_transfer_node = false
      @has_return_node = false
      @has_named_argument = false
      @receiver_bearing_method_body_scopes = [] of Bool
      @proc_literal_body_depth = 0
      @loop_transfer_method_host = false
      @loop_transfer_direct_root = false
      @loop_transfer_owner_static_candidate = false
      @loop_transfer_self_case_candidate = false
      @loop_transfer_body_depth = 0
      @loop_transfer_callback_depth = 0
      @is_a_predicate_shape_validator = nil
      @assignment_rhs_if_method_start_byte = nil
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
            end
          end
        end
      end
      demand(@cursor.current_item)
    end

    def current_token : ParseToken?
      current_item.as?(ParseToken)
    end

    # Inspect the first token of an expression without consuming it. Nominal
    # and method expressions may start with a bare SymbolLiteral; callers use
    # this only at expression-entry points, so delimiter and label peeks keep
    # their ordinary scan context.
    def expression_start_item(context : StatementContext) : ParseEvent?
      if context.in?(StatementContext::NominalBody, StatementContext::MethodBody)
        with_symbol_literals { current_item }
      else
        current_item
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

    def peek_after_ignored(offset : Int32) : ParseEvent?
      @cursor.peek_after_ignored(offset)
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

    def nominal_constant_compound_assignment_ahead?(after_byte : Int64) : ParseUnsupported?
      item = @cursor.peek_after_ignored(0).as?(ParseUnsupported)
      return nil unless item

      operator_start = item.span.start_byte
      return nil unless SyntaxSourceLayout.new(@revision).skip_horizontal_only(after_byte, operator_start) == operator_start
      return nil if operator_start + 1 >= @revision.byte_size

      first = @revision.byte_at(operator_start)
      second = @revision.byte_at(operator_start + 1)
      return nil unless first.in?(0x2b_u8, 0x2d_u8, 0x2a_u8) && second == 0x3d_u8

      item
    end

    def skip_horizontal_and_comments : Nil
      @cursor.skip_horizontal_and_comments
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

    def with_brace_call_block_tokens(&block : -> NodeRef) : NodeRef
      @cursor.with_brace_call_block_tokens do
        yield.as(NodeRef)
      end
    end

    def with_floor_division_tokens(&block : -> T) : T forall T
      @cursor.with_floor_division_tokens do
        yield
      end
    end

    def with_exclusive_index_range_delimiter_tokens(&block : -> T) : T forall T
      @cursor.with_exclusive_index_range_delimiter_tokens do
        yield
      end
    end

    def with_symbol_literals(&block : -> T) : T forall T
      @cursor.with_symbol_literals do
        yield
      end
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
    ) : NodeRef
      ref = @arena.append(kind, span, name, value, children, call_form, name_span, path_is_absolute, is_struct, is_abstract, visibility, end_span, integer_literal, block_parameters, header_span)
      @has_is_a_predicate = true if kind.is_a_predicate?
      @has_generic_application_node = true if kind.generic_application?
      @has_proc_literal_node = true if kind.in?(SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
                                         SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody)
      @has_loop_transfer_node = true if kind.in?(SyntaxNodeKind::Break, SyntaxNodeKind::Next)
      @has_return_node = true if kind.return?
      @has_named_argument = true if kind.named_argument?
      ref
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
          SyntaxSourceLayout.new(@revision)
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

    def nominal_constant_rhs?(ref : NodeRef) : Bool
      @arena.nominal_constant_rhs?(ref)
    end

    def valid_nominal_constant_path?(ref : NodeRef) : Bool
      @arena.valid_nominal_constant_path?(ref)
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

    def exclusive_index_range_method_scope? : Bool
      @exclusive_index_range_method_scopes.last? == true
    end

    def exclusive_index_range_direct_statement? : Bool
      exclusive_index_range_method_scope? && @exclusive_index_range_statement_depth == 0
    end

    def exclusive_index_range_local_bound?(name : String) : Bool
      @exclusive_index_range_bound_names.last?.try(&.includes?(name)) == true
    end

    def bind_exclusive_index_range_direct_local(name : String) : Nil
      if names = @exclusive_index_range_bound_names.last?
        names.add(name)
      end
    end

    def with_exclusive_index_range_method_scope(enabled : Bool, parameter_names : Set(String), &block : -> T) : T forall T
      @exclusive_index_range_method_scopes << enabled
      @exclusive_index_range_bound_names << (enabled ? parameter_names.dup : Set(String).new)
      begin
        yield
      ensure
        @exclusive_index_range_bound_names.pop
        @exclusive_index_range_method_scopes.pop
      end
    end

    def with_exclusive_index_range_direct_statement(&block : -> T) : T forall T
      @exclusive_index_range_statement_depth += 1
      begin
        yield
      ensure
        @exclusive_index_range_statement_depth -= 1
      end
    end

    def assignment_rhs_if_method_start_byte : Int64?
      @assignment_rhs_if_method_start_byte
    end

    def receiver_method_named_arguments_forbidden? : Bool
      @receiver_bearing_method_body_scopes.last? == true &&
        (@call_block_depth > 0 || @proc_literal_body_depth > 0)
    end

    def with_receiver_bearing_method_body_scope(receiver_bearing : Bool, &block : -> T) : T forall T
      @receiver_bearing_method_body_scopes << receiver_bearing
      begin
        yield
      ensure
        @receiver_bearing_method_body_scopes.pop
      end
    end

    def with_proc_literal_body_scope(&block : -> T) : T forall T
      @proc_literal_body_depth += 1
      begin
        yield
      ensure
        @proc_literal_body_depth -= 1
      end
    end

    def with_assignment_rhs_if_method_scope(method_start_byte : Int64, &block : -> T) : T forall T
      previous = @assignment_rhs_if_method_start_byte
      @assignment_rhs_if_method_start_byte = method_start_byte
      begin
        yield
      ensure
        @assignment_rhs_if_method_start_byte = previous
      end
    end

    def receiver_shorthand_context_active? : Bool
      @receiver_shorthand_context_depth > 0 && @receiver_shorthand_suppression_depth == 0 && @call_block_depth == 0
    end

    def in_receiver_shorthand_body? : Bool
      @receiver_shorthand_body_depth > 0
    end

    def with_receiver_shorthand_context(&block : -> T) : T forall T
      @receiver_shorthand_context_depth += 1
      begin
        yield
      ensure
        @receiver_shorthand_context_depth -= 1
      end
    end

    def with_receiver_shorthand_suppressed(&block : -> T) : T forall T
      @receiver_shorthand_suppression_depth += 1
      begin
        yield
      ensure
        @receiver_shorthand_suppression_depth -= 1
      end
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

    def empty_typed_hash_operator_composition?(ref : NodeRef) : Bool
      @arena.empty_typed_hash_operator_composition?(ref)
    end

    def empty_typed_array_expression?(ref : NodeRef) : Bool
      @arena.empty_typed_array_expression?(ref)
    end

    def empty_typed_array_case_subject?(ref : NodeRef) : Bool
      @arena.empty_typed_array_case_subject?(ref)
    end

    def empty_typed_array_operator_composition?(ref : NodeRef) : Bool
      @arena.empty_typed_array_operator_composition?(ref)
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

    def loop_transfer_method_host? : Bool
      @loop_transfer_method_host
    end

    def loop_transfer_owner_static_candidate? : Bool
      @loop_transfer_method_host && @loop_transfer_owner_static_candidate
    end

    def loop_transfer_body_authorized? : Bool
      @loop_transfer_method_host && (@loop_transfer_direct_root || @loop_transfer_body_depth > 0 || @loop_transfer_callback_depth > 0)
    end

    def loop_transfer_case_authorized? : Bool
      loop_transfer_body_authorized? || (@loop_transfer_method_host && @loop_transfer_self_case_candidate)
    end

    def loop_transfer_statement_authorized?(slot : StatementSlot) : Bool
      return false unless @loop_transfer_method_host
      return true if @loop_transfer_callback_depth > 0 && slot == StatementSlot::CallBlockBody
      return true if @loop_transfer_body_depth > 0 && slot.in?(StatementSlot::ControlBody, StatementSlot::WhileBody, StatementSlot::CaseControlThenBody, StatementSlot::CallBlockBody, StatementSlot::CaseArmBody, StatementSlot::DirectSelfCaseArmBody)
      return true if @loop_transfer_direct_root && slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody)
      @loop_transfer_self_case_candidate && slot == StatementSlot::DirectSelfCaseArmBody
    end

    def finish(root : NodeRef) : SyntaxTree
      nodes = nodes_snapshot
      named_call_source_index = NamedCallArgumentsSourceIndex.new(@revision, nodes)
      begin_rescue_source_index = BeginRescueSourceIndex.new(@revision, named_call_source_index)
      begin_rescue_owner = BeginRescueOwnershipValidator.new(
        @revision,
        nodes,
        root,
        begin_rescue_source_index
      )
      if offender_span = begin_rescue_owner.first_unadmitted_span?
        unsupported(offender_span, "Begin/rescue source occurrence is outside the admitted syntax slice")
      elsif offender = begin_rescue_owner.first_unadmitted
        unsupported(offender.span, "Begin/rescue is outside an admitted source-owned owner")
      end

      begin_ensure_yield_owner = BeginEnsureYieldOwnershipValidator.new(
        @revision,
        nodes,
        root,
        begin_rescue_source_index,
        begin_rescue_owner
      )
      if offender_span = begin_ensure_yield_owner.first_unadmitted_span?
        unsupported(
          offender_span,
          BeginEnsureYieldOwnershipValidator::SOURCE_REFUSAL
        )
      elsif offender = begin_ensure_yield_owner.first_unadmitted
        unsupported(
          offender.span,
          BeginEnsureYieldOwnershipValidator::OWNER_REFUSAL
        )
      end

      if @has_proc_literal_node
        if offender = ProcLiteralOwnershipValidator.new(@revision, nodes, root, begin_rescue_owner).first_unadmitted
          unsupported(offender.span, "ProcLiteral is outside an admitted expression owner")
        end
      end
      proc_body_brace_call_block_owner = ProcBodyBraceCallBlockOwnerValidator.new(@revision, nodes, root)
      if offender = proc_body_brace_call_block_owner.first_unadmitted
        unsupported(
          offender.span,
          ProcBodyBraceCallBlockOwnerValidator::OWNER_REFUSAL
        )
      end
      proc_body_brace_call_block_routes = proc_body_brace_call_block_owner.admitted_route_mask
      method_body_brace_call_block_owner = MethodBodyBraceCallBlockOwnerValidator.new(@revision, nodes, root)
      if offender = method_body_brace_call_block_owner.first_unadmitted
        unsupported(
          offender.span,
          MethodBodyBraceCallBlockOwnerValidator::OWNER_REFUSAL
        )
      end
      method_body_brace_call_block_routes = method_body_brace_call_block_owner.admitted_route_mask
      authenticated_brace_call_block_routes = Array(Bool).new(nodes.size) do |index|
        proc_body_brace_call_block_routes[index] || method_body_brace_call_block_routes[index]
      end
      if @has_is_a_predicate
        if offender = IsAPredicateOwnershipValidator.new(
             @revision,
             nodes_snapshot,
             root,
             authenticated_brace_call_block_routes,
             begin_rescue_owner
           ).first_unadmitted
          unsupported(offender.span, "IsAPredicate is outside an admitted expression/type owner")
        end
      end
      if @has_loop_transfer_node
        if offender = LoopTransferOwnershipValidator.new(@revision, nodes_snapshot, root).first_unadmitted
          unsupported(offender.span, "Break/Next is outside an admitted method body or callback body")
        end
      end
      if @has_return_node
        if offender = ReturnWhileOwnershipValidator.new(
             @revision,
             nodes,
             root,
             IfChainSourceIndex.new(@revision)
           ).first_unadmitted
          unsupported(offender.span, "Return inside While requires an ordinary nominal method statement owner")
        end
      end
      if @has_named_argument
        owner_validator = NamedCallArgumentsCallBlockOwnerValidator.new(
          nodes,
          named_call_source_index,
          SyntaxSourceLayout.new(@revision),
          @revision,
          begin_rescue_owner
        )
        if offender = owner_validator.first_unadmitted
          unsupported(offender.span, "named call arguments require one direct nominal do-block owner")
        end
      end
      if @has_generic_application_node
        if failure = GenericApplicationOwnershipValidator.new(
             nodes,
             authenticated_brace_call_block_routes,
             begin_rescue_owner
           )
             .first_unadmitted_with_error(root)
          offender, reason = failure
          unsupported(offender.span, reason)
        end
      end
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

    private def demand(item : ParseEvent?) : ParseEvent?
      return nil unless item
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
        raise ParserAbort.new(
          ParseStatus::Unsupported,
          ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "source suffix is outside the parser slice", unsupported.span)
        )
      end
      item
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

    def with_call_block_binding_scope(
      parameters : Array(BlockParameterMetadata) = [] of BlockParameterMetadata,
      body_opening_start_byte : Int64? = nil,
      &block : -> T
    ) : T forall T
      outer_bindings = @bindings
      @bindings = @bindings.dup
      parameters.each { |parameter| @bindings[parameter.name] = ParseBindingState::Bound }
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
