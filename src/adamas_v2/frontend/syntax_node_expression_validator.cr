module AdamasV2
  private class SyntaxNodeExpressionValidator
    @block_parameter_validator : BlockParameterMetadataValidator
    @not_validator : NotNodeShapeValidator

    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout, @nodes : Array(SyntaxNode))
      @block_parameter_validator = BlockParameterMetadataValidator.new(@revision)
      @not_validator = NotNodeShapeValidator.new(@revision, @layout)
    end

    def self.postfix_control_node?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless (node.kind.if? || node.kind.unless?) && node.end_span.nil? && children.size == 3

      condition = children[0]
      then_body = children[1]
      then_body.span.start_byte == node.span.start_byte && condition.span.start_byte > then_body.span.start_byte
    end

    def self.ordinary_expression_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::OpAssign, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::If, SyntaxNodeKind::Unless, SyntaxNodeKind::While, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::InterpolatedString,
        SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary,
        SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast,
        SyntaxNodeKind::NilLiteral, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::ProcLiteral,
        SyntaxNodeKind::GenericApplication, SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::SymbolLiteral,
        SyntaxNodeKind::Case)
    end

    # Range delimiters surround parse_or expressions. Keep this grammar
    # category narrower than an arbitrary expression slot: ternaries and
    # assignment forms are parsed outside the range operator unless grouped.
    def self.parse_or_endpoint_kind?(kind : SyntaxNodeKind) : Bool
      ordinary_expression_kind?(kind) &&
        !kind.in?(SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::Ternary,
          SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign)
    end

    def self.receiver_expression_kind?(kind : SyntaxNodeKind) : Bool
      ordinary_expression_kind?(kind) || kind.implicit_block_receiver? || kind.when_implicit_receiver?
    end

    def validate!(input : SyntaxNodeShapeInput, facts : SyntaxNodeShapeFacts) : Nil
      node = input.node
      children = input.children
      no_payload = facts.no_payload
      no_declaration_metadata = facts.no_declaration_metadata
      no_call_metadata = facts.no_call_metadata
      case node.kind
      when .not?
        @not_validator.validate!(node, children)
      when .nop?
        unless children.empty? && no_payload && no_call_metadata && node.span.start_byte == node.span.end_byte
          raise ArgumentError.new("Nop nodes must be payload-free and have a zero-width anchor span")
        end
      when .expressions?
        unless children.size >= 2 && no_payload && no_call_metadata &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_expression_statement_separators?(children)
          raise ArgumentError.new("Expressions nodes require multiple source-separated children and no payload")
        end
      when .expressions_paren?
        unless children.size == 1 &&
               (SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.first.kind) || children.first.kind.assign?) &&
               no_payload && no_call_metadata &&
               valid_parenthesized_expression_layout?(node.span, children.first.span)
          raise ArgumentError.new("parenthesized Expressions nodes require one expression child and no payload")
        end
      when .number_literal?
        payload = node.integer_literal
        spelling = payload.try(&.raw_spelling)
        valid_literal = if payload && spelling
                          case payload.kind
                          when IntegerLiteralKind::Decimal
                            if spelling.ends_with?(DecimalInt64Literal::SUFFIX)
                              decoded = DecimalInt64Literal.inspect(spelling)
                              decoded.status.valid? && payload.value.is_a?(Int64) &&
                                decoded.value == payload.value.as(Int64) && node.value == decoded.normalized_value &&
                                @layout.keyword_span_matches?(node.span, spelling)
                            else
                              decoded = DecimalBareInt64Literal.inspect(spelling)
                              decoded.status.valid? && payload.value.is_a?(Int64) &&
                                decoded.value == payload.value.as(Int64) && node.value == decoded.normalized_value &&
                                @layout.bare_decimal_span_matches?(node.span, spelling)
                            end
                          when IntegerLiteralKind::HexUInt8
                            payload.value.is_a?(Int64) && node.value == payload.value.to_s && payload.value.as(Int64).in?(0_i64..255_i64) &&
                              @layout.hex_uint8_value(spelling) == payload.value.as(Int64) && @layout.span_matches?(node.span, spelling)
                          when IntegerLiteralKind::DecimalUInt64
                            decoded = DecimalUInt64Literal.decode(spelling)
                            payload.value.is_a?(UInt64) && decoded == payload.value.as(UInt64) &&
                              node.value == payload.value.to_s && @layout.span_matches?(node.span, spelling)
                          when IntegerLiteralKind::DecimalUInt8
                            decoded = DecimalUInt8Literal.decode(spelling)
                            payload.value.is_a?(Int64) && decoded == payload.value.as(Int64) &&
                              node.value == payload.value.to_s && @layout.bare_decimal_span_matches?(node.span, spelling)
                          else
                            false
                          end
                        else
                          false
                        end
        unless children.empty? && node.name.nil? && no_call_metadata && valid_literal
          raise ArgumentError.new("NumberLiteral nodes require one typed source-matching integer payload and no children/name")
        end
      when .bool_literal?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && value.in?("true", "false") && @layout.span_matches?(node.span, value)
          raise ArgumentError.new("BoolLiteral nodes require a source-matching true/false value and no children/name")
        end
      when .nil_literal?
        unless children.empty? && node.name.nil? && no_call_metadata && node.value.nil? && node.integer_literal.nil? &&
               @layout.keyword_span_matches?(node.span, "nil")
          raise ArgumentError.new("NilLiteral requires one exact source-owned nil keyword and no payload or children")
        end
      when .nil_predicate?
        receiver = children.first?
        receiver_is_point = receiver.try(&.kind.implicit_block_receiver?) == true && valid_implicit_block_receiver?(receiver.not_nil!)
        receiver_is_expression = receiver.try { |candidate| (and_expression_operand?(candidate) || candidate.kind.is_a_predicate?) && candidate.span.start_byte < candidate.span.end_byte } == true
        unless children.size == 1 && receiver && (receiver_is_expression || receiver_is_point) && no_payload && no_call_metadata &&
               node.span.start_byte == receiver.span.start_byte &&
               @layout.valid_nil_predicate_layout?(receiver.span, node.span)
          raise ArgumentError.new("NilPredicate requires one source-owned expression receiver and exact nil? suffix with no metadata")
        end
      when .nilable_cast?
        receiver = children[0]?
        target = children[1]?
        receiver_is_point = receiver.try(&.kind.implicit_block_receiver?) == true && valid_implicit_block_receiver?(receiver.not_nil!)
        receiver_is_expression = receiver.try { |candidate| and_expression_operand?(candidate) && candidate.span.start_byte < candidate.span.end_byte } == true
        unless children.size == 2 && receiver && target && (receiver_is_expression || receiver_is_point) &&
               target.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType) &&
               target.span.start_byte < target.span.end_byte && no_payload && no_call_metadata &&
               node.span.start_byte == receiver.span.start_byte &&
               @layout.valid_type_cast_layout?(receiver.span, target.span, node.span, "as?")
          raise ArgumentError.new("NilableCast requires one expression receiver, one Path/NilableType target, exact source delimiters, and no metadata")
        end
      when .cast?
        receiver = children[0]?
        target = children[1]?
        receiver_is_point = receiver.try(&.kind.implicit_block_receiver?) == true && valid_implicit_block_receiver?(receiver.not_nil!)
        receiver_is_expression = receiver.try { |candidate| (and_expression_operand?(candidate) || candidate.kind.is_a_predicate?) && candidate.span.start_byte < candidate.span.end_byte } == true
        unless children.size == 2 && receiver && target && (receiver_is_expression || receiver_is_point) &&
               target.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
                 SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType) &&
               target.span.start_byte < target.span.end_byte && no_payload && no_call_metadata &&
               node.span.start_byte == receiver.span.start_byte &&
               @layout.valid_type_cast_layout?(receiver.span, target.span, node.span, "as")
          raise ArgumentError.new("Cast requires one expression receiver, one common TYPE target, exact as delimiters, and no metadata")
        end
      when .var?
        name = node.name
        unless children.empty? && node.value.nil? && no_call_metadata && name && !name.empty? &&
               @layout.span_matches?(node.span, name)
          raise ArgumentError.new("Var nodes require a nonempty source-matching name and no children/value")
        end
      when .range_literal?
        lower = children[0]?
        upper = children[1]?
        operator = node.value
        valid_endpoints = !!(lower && upper && valid_range_endpoint?(lower, allow_chained_lower: true) &&
                             valid_range_endpoint?(upper, allow_chained_lower: false))
        unless children.size == 2 && lower && upper && operator && operator.in?("..", "...") && node.name.nil? &&
               node.integer_literal.nil? && node.call_form.nil? && node.name_span.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               node.end_span.nil? && node.header_span.nil? && node.block_parameters.empty? &&
               valid_endpoints &&
               @layout.valid_range_literal_layout?(node, lower, upper, operator.not_nil!)
          raise ArgumentError.new("RangeLiteral requires two ordered parse_or endpoints and one exact source-owned range operator")
        end
      when .call?
        validate_call_shape!(node, children)
      when .shorthand_block?
        unless children.size == 1 && no_payload && no_call_metadata &&
               node.span.start_byte + 1 == children.first.span.start_byte &&
               node.span.end_byte == children.first.span.end_byte &&
               @revision.byte_at(node.span.start_byte) == '&'.ord.to_u8 &&
               @revision.byte_at(node.span.start_byte + 1) == '.'.ord.to_u8 &&
               children.first.span.start_byte < children.first.span.end_byte &&
               children.first.kind.in?(SyntaxNodeKind::Call, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast)
          raise ArgumentError.new("ShorthandBlock requires one source-owned receiver suffix body and no metadata")
        end
      when .implicit_block_receiver?
        unless children.empty? && no_payload && no_call_metadata && valid_implicit_block_receiver?(node)
          raise ArgumentError.new("ImplicitBlockReceiver requires a source-owned dot point and no metadata or children")
        end
      when .when_implicit_receiver?
        unless children.empty? && no_payload && no_call_metadata && valid_when_implicit_receiver?(node)
          raise ArgumentError.new("WhenImplicitReceiver requires one source-owned dot point and no metadata or children")
        end
      when .call_with_block?
        validate_call_with_block_shape!(node, children)
      when .block?
        validate_call_block_shape!(node, children)
      when .assign?
        target = children.first?
        value = children.last?
        if value && value.kind.expressions?
          raise ArgumentError.new("Assign value must be one expression, not a statement list")
        end
        nominal_constant = target.try(&.kind.path?) == true
        valid_target = target && (target.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ClassVariable) || nominal_constant)
        valid_layout = if target && value && nominal_constant
                         @layout.valid_horizontal_assignment_layout?(node.span, target.span, value.span)
                       elsif target && value
                         valid_assignment_layout?(node.span, target.span, value.span)
                       else
                         false
                       end
        unless children.size == 2 && no_payload && no_call_metadata && valid_target && value &&
               valid_layout
          raise ArgumentError.new("Assign nodes require a source-owned variable target, value, and no payload")
        end
      when .op_assign?
        operator = node.name
        operator_span = node.name_span
        target = children.first?
        value = children.last?
        valid_target = target && target.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::ClassVariable) &&
                       target.integer_literal.nil? && target.children.empty? && !target.name.nil?
        valid_shape = children.size == 2 && operator && operator.in?("+", "-", "*") && operator_span &&
                      node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
                      !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
                      valid_target && value && !value.kind.nop? && value.span.start_byte < value.span.end_byte &&
                      node.span.start_byte == target.not_nil!.span.start_byte && node.span.end_byte == value.not_nil!.span.end_byte &&
                      valid_compound_assignment_layout?(node.span, target.not_nil!.span, operator_span.not_nil!, value.not_nil!.span, operator.not_nil!)
        unless valid_shape
          if target.try(&.kind.class_variable?)
            raise ArgumentError.new("OpAssign requires a ClassVariable target, nonempty value, exact operator anchor, and no unrelated metadata")
          end
          raise ArgumentError.new("OpAssign requires a source-owned Var or ClassVariable target, nonempty value, exact operator anchor, and no unrelated metadata")
        end
      when .if?
        validate_control_shape!(node, children, "if", input.if_chain_source_member)
      when .while?
        unless children.size == 2 && no_payload && no_call_metadata && @layout.span_matches_at?(node.span.start_byte, "while") &&
               @layout.span_matches_at?(node.span.end_byte - 3, "end") &&
               children.first.span.start_byte >= node.span.start_byte + 5 &&
               children.last.span.end_byte <= node.span.end_byte - 3
          raise ArgumentError.new("While nodes require condition/body children and complete keyword span")
        end
      when .string_literal?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && @layout.valid_expression_string_span?(node.span, value)
          raise ArgumentError.new("StringLiteral requires a source-matching plain quoted value and no children/name")
        end
      when .interpolated_string?
        unless node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? && node.name_span.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               node.end_span.nil? && node.header_span.nil? &&
               @layout.valid_interpolated_string_layout?(node.span, children)
          raise ArgumentError.new("InterpolatedString requires ordered, source-authentic text and expression pieces")
        end
      when .string_interpolation_text?
        value = node.value
        unless children.empty? && node.name.nil? && value && node.call_form.nil? && node.name_span.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               node.end_span.nil? && node.header_span.nil? && node.integer_literal.nil? &&
               @layout.valid_string_interpolation_text_source?(node.span, value)
          raise ArgumentError.new("StringInterpolationText requires one decoded value and a raw source span")
        end
      when .string_interpolation_expression?
        expression = children.first?
        unless expression && (SyntaxNodeExpressionValidator.ordinary_expression_kind?(expression.kind) || expression.kind.assign?) &&
               @layout.valid_string_interpolation_expression_layout?(node, children)
          raise ArgumentError.new("StringInterpolationExpression requires one common expression and exact marker ownership")
        end
      when .require?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && @layout.valid_require_span?(node.span, value)
          raise ArgumentError.new("Require requires one source-matching plain path and no children/name")
        end
      when .instance_variable?
        name = node.name
        unless children.empty? && node.value.nil? && no_call_metadata && name && @layout.valid_instance_variable_spelling?(name) && @layout.span_matches?(node.span, name)
          raise ArgumentError.new("InstanceVariable requires one exact source-owned @name spelling and no children")
        end
      when .read_instance_var?
        name = node.name
        name_span = node.name_span
        receiver = children.first?
        unless children.size == 1 && name && name_span && receiver && and_expression_operand?(receiver) &&
               receiver.span.start_byte < receiver.span.end_byte &&
               node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
               @layout.valid_instance_variable_spelling?(name) && @layout.span_matches?(name_span, name) &&
               node.span.start_byte == receiver.span.start_byte && node.span.end_byte == name_span.end_byte &&
               @layout.valid_receiver_instance_variable_layout?(receiver.span, name_span)
          raise ArgumentError.new("ReadInstanceVar requires one source-owned expression receiver, exact @name span, and same-line dot corridor")
        end
      when .class_variable?
        name = node.name
        unless children.empty? && node.value.nil? && node.integer_literal.nil? && no_call_metadata &&
               name && @layout.valid_class_variable_spelling?(name) && @layout.span_matches?(node.span, name)
          raise ArgumentError.new("ClassVariable requires one exact source-owned @@name spelling, no children, and no integer spelling metadata")
        end
      when .unless?
        validate_control_shape!(node, children, "unless", input.if_chain_source_member)
      when .or?
        unless children.size == 2 && no_payload && no_call_metadata &&
               children.none?(&.kind.range_literal?) &&
               children.none? { |child| child.kind.call_with_block? && !brace_call_block_expression?(child) } &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_logical_layout?("||", children.first.span, children.last.span)
          raise ArgumentError.new("Or requires two source-ordered operands and an exact || operator")
        end
      when .and?
        unless children.size == 2 && no_payload && no_call_metadata &&
               (and_expression_operand?(children.first) || children.first.kind.is_a_predicate?) && and_expression_operand?(children.last) &&
               children.first.span.start_byte < children.first.span.end_byte &&
               children.last.span.start_byte < children.last.span.end_byte &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_logical_layout?("&&", children.first.span, children.last.span)
          raise ArgumentError.new("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")
        end
      when .return?
        unless (children.empty? || children.size == 1) && no_payload && no_call_metadata &&
               @layout.span_matches_at?(node.span.start_byte, "return") && valid_return_layout?(node.span, children)
          raise ArgumentError.new("Return requires an optional value and exact return keyword span")
        end
      when .break?, .next?
        keyword = node.kind.break? ? "break" : "next"
        unless (children.empty? || children.size == 1) && no_payload && no_call_metadata &&
               @layout.keyword_matches_at?(node.span.start_byte, keyword) && valid_transfer_layout?(node.span, children, keyword)
          raise ArgumentError.new("#{keyword.capitalize} requires an optional value and exact keyword-through-value span")
        end
      end
    end

    private def validate_control_shape!(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      keyword : String,
      source_member : IfChainSourceMember? = nil,
    ) : Nil
      unless children.size == 3 && no_control_metadata?(node) && node.kind.if? == (keyword == "if")
        raise ArgumentError.new("#{keyword.capitalize} requires condition, then, and else slots without unrelated metadata")
      end

      condition, then_body, else_body = children
      if source_member
        expected_keyword = source_member.root? ? "if" : "elsif"
        ending = node.end_span
        unless keyword == "if" && source_member.start_byte == node.span.start_byte && ending &&
               @layout.keyword_matches_at?(source_member.start_byte, expected_keyword) &&
               node.span.end_byte == ending.end_byte && ending.start_byte < ending.end_byte
          raise ArgumentError.new("if/elsif chain end span must match the source-authenticated final end")
        end
        return
      end

      if end_span = node.end_span
        unless node.span.start_byte <= condition.span.start_byte && condition.span.end_byte <= then_body.span.start_byte &&
               then_body.span.end_byte <= else_body.span.start_byte && else_body.span.end_byte <= end_span.start_byte &&
               node.span.end_byte == end_span.end_byte && @layout.span_matches?(end_span, "end") &&
               @layout.span_matches_at?(node.span.start_byte, keyword) &&
               valid_block_control_layout?(node.span, condition, then_body, else_body, end_span, keyword)
          raise ArgumentError.new("block #{keyword} requires ordered branches and its exact owned end; got #{node.span.start_byte}..#{node.span.end_byte}, condition #{condition.span.start_byte}..#{condition.span.end_byte}, then #{then_body.span.start_byte}..#{then_body.span.end_byte}, else #{else_body.span.start_byte}..#{else_body.span.end_byte}, end #{end_span.start_byte}..#{end_span.end_byte}")
        end
      else
        unless valid_postfix_control_layout?(node.span, condition.span, then_body.span, else_body.span, keyword) ||
               valid_legacy_block_control_layout?(node.span, condition.span, then_body.span, else_body.span, keyword)
          raise ArgumentError.new("#{keyword} requires a validated postfix or legacy block layout")
        end
      end
    end

    private def valid_legacy_block_control_layout?(
      span : SourceSpan,
      condition : SourceSpan,
      then_body : SourceSpan,
      else_body : SourceSpan,
      keyword : String,
    ) : Bool
      return false unless span.start_byte < condition.start_byte &&
                          condition.end_byte <= then_body.start_byte &&
                          then_body.end_byte <= else_body.start_byte
      return false unless @layout.span_matches_at?(span.start_byte, keyword)
      return false unless @layout.skip_syntax_trivia(span.start_byte + keyword.bytesize.to_i64, condition.start_byte) == condition.start_byte

      ending_start = span.end_byte - "end".bytesize.to_i64
      return false if ending_start < else_body.end_byte || !@layout.span_matches_at?(ending_start, "end")
      return false unless @layout.skip_control_separators(condition.end_byte, then_body.start_byte) == then_body.start_byte

      else_start = @layout.skip_control_separators(then_body.end_byte, ending_start)
      return false unless else_start && @layout.span_matches_at?(else_start, "else")
      return false unless @layout.skip_control_separators(else_start + "else".bytesize.to_i64, else_body.start_byte) == else_body.start_byte
      @layout.skip_control_separators(else_body.end_byte, ending_start) == ending_start
    end

    private def no_control_metadata?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil?
    end

    private def valid_block_control_layout?(
      span : SourceSpan,
      condition : SyntaxNode,
      then_body : SyntaxNode,
      else_body : SyntaxNode,
      ending : SourceSpan,
      keyword : String,
    ) : Bool
      condition_span = condition.span
      then_span = then_body.span
      else_span = else_body.span
      return false unless @layout.span_matches_at?(ending.start_byte, "end")
      return false unless @layout.keyword_span_matches?(ending, "end")
      return false unless @layout.keyword_span_matches?(SourceSpan.new(@revision, span.start_byte, span.start_byte + keyword.bytesize.to_i64), keyword)
      return false unless @layout.skip_complete_syntax_trivia(span.start_byte + keyword.bytesize.to_i64, condition_span.start_byte) == condition_span.start_byte
      return false unless @layout.skip_complete_control_separators(condition_span.end_byte, then_span.start_byte) == then_span.start_byte
      return false unless has_actual_control_separator?(condition_span.end_byte, then_span.start_byte)

      marker = @layout.skip_complete_control_separators(then_span.end_byte, ending.start_byte)
      has_else = !!(marker && marker < ending.start_byte && @layout.keyword_matches_at?(marker, "else"))
      if has_else
        else_start = marker.not_nil!
        if then_body.kind.nop?
          return false unless then_body.children.empty? && then_span.start_byte == else_start && then_span.end_byte == else_start
        else
          # The exact `else` marker and complete trivia gap authenticate this
          # structural boundary; Crystal permits it without a line break.
          return false unless then_span.end_byte <= else_start &&
                              @layout.skip_complete_control_separators(then_span.end_byte, else_start) == else_start
        end

        after_else = else_start + "else".bytesize.to_i64
        if else_body.kind.nop?
          return false unless else_body.children.empty? && else_span.start_byte == ending.start_byte &&
                              else_span.end_byte == ending.start_byte &&
                              @layout.skip_complete_control_separators(after_else, ending.start_byte) == ending.start_byte
        else
          return false unless else_span.start_byte >= after_else && else_span.end_byte < ending.start_byte &&
                              @layout.skip_complete_control_separators(after_else, else_span.start_byte) == else_span.start_byte &&
                              @layout.skip_complete_control_separators(else_span.end_byte, ending.start_byte) == ending.start_byte &&
                              has_actual_control_separator?(else_span.end_byte, ending.start_byte)
        end
      else
        return false unless else_body.kind.nop? && else_body.children.empty? &&
                            else_span.start_byte == ending.start_byte && else_span.end_byte == ending.start_byte
        if then_body.kind.nop?
          return false unless then_body.children.empty? && then_span.start_byte == ending.start_byte &&
                              then_span.end_byte == ending.start_byte &&
                              @layout.skip_complete_control_separators(condition_span.end_byte, ending.start_byte) == ending.start_byte &&
                              has_actual_control_separator?(condition_span.end_byte, ending.start_byte)
        else
          return false unless then_span.end_byte <= ending.start_byte &&
                              @layout.skip_complete_control_separators(then_span.end_byte, ending.start_byte) == ending.start_byte &&
                              has_actual_control_separator?(then_span.end_byte, ending.start_byte)
        end
      end

      true
    end

    private def has_actual_control_separator?(start : Int64, finish : Int64) : Bool
      return false if start < 0 || start >= finish || finish > @revision.byte_size

      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8, ';'.ord.to_u8
          return true
        when 0x0d_u8
          return cursor + 1 < finish && @revision.byte_at(cursor + 1) == 0x0a_u8
        when '#'.ord.to_u8
          cursor += 1
          while cursor < finish && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return true if cursor < finish
        else
          return false
        end
      end
      false
    end

    private def valid_postfix_control_layout?(
      span : SourceSpan,
      condition : SourceSpan,
      then_body : SourceSpan,
      else_body : SourceSpan,
      keyword : String,
    ) : Bool
      return false unless else_body.start_byte == condition.end_byte && else_body.end_byte == condition.end_byte
      return false unless then_body.start_byte == span.start_byte && condition.end_byte == span.end_byte

      marker = @layout.skip_syntax_trivia(then_body.end_byte, condition.start_byte)
      return false unless marker && marker > then_body.end_byte && @layout.span_matches_at?(marker, keyword)
      marker_end = marker + keyword.bytesize.to_i64
      @layout.skip_syntax_trivia(marker_end, condition.start_byte) == condition.start_byte
    end

    private def valid_assignment_layout?(span : SourceSpan, target : SourceSpan, value : SourceSpan) : Bool
      return false unless span.start_byte == target.start_byte && span.end_byte == value.end_byte

      equals = @layout.skip_syntax_trivia(target.end_byte, value.start_byte)
      return false unless equals && equals < value.start_byte && @revision.byte_at(equals) == '='.ord.to_u8

      @layout.skip_syntax_trivia(equals + 1, value.start_byte) == value.start_byte
    end

    private def endpoint_node_for(ref : NodeRef) : SyntaxNode?
      index = ref.index
      return nil if index < 0 || index >= @nodes.size

      node = @nodes[index.to_i32]?
      node if node && node.ref == ref
    end

    private def valid_compound_assignment_layout?(span : SourceSpan, target : SourceSpan, operator_span : SourceSpan, value : SourceSpan, operator : String) : Bool
      return false unless span.start_byte == target.start_byte && span.end_byte == value.end_byte
      return false unless operator_span.start_byte >= target.end_byte && operator_span.end_byte <= value.start_byte
      return false unless @layout.span_matches?(operator_span, operator + "=")

      operator_start = @layout.skip_syntax_trivia(target.end_byte, operator_span.start_byte)
      return false unless operator_start == operator_span.start_byte
      @layout.skip_syntax_trivia(operator_span.end_byte, value.start_byte) == value.start_byte
    end

    private def valid_return_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      keyword_end = span.start_byte + "return".bytesize
      if children.empty?
        return span.end_byte == keyword_end
      end

      value = children.first.span
      return false unless value.start_byte >= keyword_end && value.end_byte == span.end_byte
      @layout.skip_syntax_trivia(keyword_end, value.start_byte) == value.start_byte
    end

    private def valid_transfer_layout?(span : SourceSpan, children : Array(SyntaxNode), keyword : String) : Bool
      keyword_end = span.start_byte + keyword.bytesize
      if children.empty?
        return span.end_byte == keyword_end
      end

      value = children.first.span
      return false unless value.start_byte > keyword_end && value.end_byte == span.end_byte &&
                          @layout.line_terminator_free?(span.start_byte, value.start_byte)
      return false if children.first.kind.expressions_paren? || @revision.byte_at(value.start_byte) == '('.ord.to_u8
      @layout.skip_horizontal_only(keyword_end, value.start_byte) == value.start_byte
    end

    private def validate_call_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      form = node.call_form
      name_span = node.name_span
      unless name && !name.empty? && node.value.nil? && form
        raise ArgumentError.new("Call nodes require a name, form, and exact name span")
      end
      raise ArgumentError.new("Call nodes cannot carry declaration metadata") unless !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      if form.receiver? || form.receiver_parenthesized? || form.receiver_parenthesized_shorthand? ||
         form.receiver_parenthesized_shorthand_with_arguments?
        # A missing receiver is an arity failure handled by the bounded-form
        # check below. This guard only classifies a receiver edge that exists.
        unless children.empty?
          receiver = children.first
          unless SyntaxNodeExpressionValidator.receiver_expression_kind?(receiver.kind)
            raise ArgumentError.new("Receiver call child must be an expression or authenticated receiver sentinel")
          end
        end
      end

      operator = name.in?("+", "-", "*", "&", "<", "<=", ">", ">=", "==", "!=", "<<")
      unary = name.in?("+", "-") && children.size == 1
      valid_binary = operator && name != "<<" && children.size == 2 && form.operator? && valid_operator_span?(name, name_span, children.first.span, children.last.span) &&
                     node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
                     valid_binary_call_layout?(name, children.first.span, children.last.span)
      valid_shift_left = valid_shift_left_call?(node, children)
      valid_floor_division = valid_floor_division_call?(node, children)
      valid_unary = unary && form.operator? && name_span.nil? && node.span.start_byte < children.first.span.start_byte &&
                    node.span.end_byte == children.first.span.end_byte && @layout.span_matches_at?(node.span.start_byte, name) &&
                    @layout.skip_syntax_trivia(node.span.start_byte + name.bytesize, children.first.span.start_byte) == children.first.span.start_byte
      valid_named = if name_span
                      name_span.validate_for!(@revision)
                      @layout.span_matches?(name_span, name)
                    else
                      false
                    end
      valid_implicit = !operator && valid_named && form.implicit? && children.empty? &&
                       node.span.start_byte == name_span.not_nil!.start_byte && node.span.end_byte == name_span.not_nil!.end_byte
      valid_direct = !operator && valid_named && form.parenthesized_direct? && valid_direct_call_span?(node.span, name_span.not_nil!, children)
      valid_direct_shorthand = !operator && valid_named && form.parenthesized_direct_shorthand? &&
                               children.any? && children.last.kind.shorthand_block? &&
                               valid_shorthand_call_argument_prefix?(children, 0, children.size - 1) &&
                               valid_direct_call_span?(node.span, name_span.not_nil!, children, allow_trailing_comma: false)
      valid_implicit_arguments = !operator && valid_named && form.implicit_arguments? && children.size == 1 &&
                                 node.span.start_byte == name_span.not_nil!.start_byte &&
                                 valid_implicit_arguments_layout?(node.span, name_span.not_nil!, children.first.span)
      valid_nominal_property = !operator && name == "property" && valid_named && form.nominal_property? &&
                               node.span.start_byte == name_span.not_nil!.start_byte &&
                               valid_nominal_property_layout?(node.span, name_span.not_nil!, children)
      valid_receiver = !operator && valid_named && form.receiver? && children.size == 1 &&
                       node.span.start_byte == children.first.span.start_byte && node.span.end_byte == name_span.not_nil!.end_byte &&
                       valid_receiver_call_layout?(node, children, name, name_span.not_nil!)
      valid_receiver_parenthesized = !operator && valid_named && form.receiver_parenthesized? && children.size >= 1 &&
                                     node.span.start_byte == children.first.span.start_byte &&
                                     valid_receiver_call_layout?(node, children, name, name_span.not_nil!) &&
                                     valid_direct_call_tail?(node.span, name_span.not_nil!, children[1..])
      valid_receiver_parenthesized_shorthand = !operator && valid_named && form.receiver_parenthesized_shorthand? &&
                                               children.size == 2 && children.last.kind.shorthand_block? &&
                                               node.span.start_byte == children.first.span.start_byte &&
                                               valid_receiver_name_layout?(children.first.span, name_span.not_nil!) &&
                                               valid_direct_call_tail?(node.span, name_span.not_nil!, [children.last], allow_trailing_comma: false)
      valid_receiver_parenthesized_shorthand_with_arguments = !operator && valid_named && form.receiver_parenthesized_shorthand_with_arguments? &&
                                                              children.size >= 3 && children.last.kind.shorthand_block? &&
                                                              node.span.start_byte == children.first.span.start_byte &&
                                                              valid_receiver_name_layout?(children.first.span, name_span.not_nil!) &&
                                                              valid_shorthand_call_argument_prefix?(children, 1, children.size - 1) &&
                                                              valid_direct_call_tail?(node.span, name_span.not_nil!, children[1..], allow_trailing_comma: false)
      index_read = form.index_read? || form.index_read_safe?
      safe_index_read = form.index_read_safe?
      valid_index_read = if index_read && children.size == 2 && !operator
                           receiver = children[0]
                           index = children[1]
                           valid_index_operand = and_expression_operand?(index) || index.kind.range_literal?
                           name == (safe_index_read ? "[]?" : "[]") &&
                             name_span && name_span.start_byte == name_span.end_byte &&
                             and_expression_operand?(receiver) && valid_index_operand &&
                             receiver.span.start_byte < receiver.span.end_byte &&
                             index.span.start_byte < index.span.end_byte &&
                             @layout.valid_index_read_layout?(receiver.span, index.span, name_span, node.span, safe_index_read)
                         else
                           false
                         end
      valid_index_write = if form.index_write? && children.size == 3 && !operator
                            receiver = children[0]
                            index = children[1]
                            value = children[2]
                            name == "[]=" && name_span && name_span.start_byte == name_span.end_byte &&
                              node.integer_literal.nil? && and_expression_operand?(receiver) &&
                              (and_expression_operand?(index) || index.kind.range_literal?) && assignment_value_operand?(value) &&
                              @layout.valid_index_write_layout?(receiver.span, index.span, name_span, node.span, value.span)
                          else
                            false
                          end
      unless valid_binary || valid_shift_left || valid_floor_division || valid_unary || valid_implicit || valid_direct || valid_direct_shorthand || valid_implicit_arguments || valid_nominal_property || valid_receiver || valid_receiver_parenthesized || valid_receiver_parenthesized_shorthand || valid_receiver_parenthesized_shorthand_with_arguments || valid_index_read || valid_index_write
        raise ArgumentError.new("Call form or arity does not match the bounded grammar")
      end
    end

    private def valid_shift_left_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      name_span = node.name_span
      return false unless node.name == "<<" && node.call_form == CallForm::Operator && children.size == 2 && name_span
      return false unless node.value.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      left = children[0].span
      right = children[1].span
      return false unless left.start_byte < left.end_byte && right.start_byte < right.end_byte &&
                          node.span.start_byte == left.start_byte && node.span.end_byte == right.end_byte

      name_span.validate_for!(@revision)
      return false unless name_span.end_byte == name_span.start_byte + 2 &&
                          name_span.start_byte >= left.end_byte && name_span.end_byte <= right.start_byte &&
                          @layout.span_matches?(name_span, "<<")
      return false unless @layout.skip_horizontal_only(left.end_byte, name_span.start_byte) == name_span.start_byte &&
                          @layout.skip_horizontal_only(name_span.end_byte, right.start_byte) == right.start_byte

      # A forged two-byte name span must not hide a longer or compound token.
      token_continues = name_span.end_byte < @revision.byte_size &&
                        @revision.byte_at(name_span.end_byte).in?('<'.ord.to_u8, '='.ord.to_u8, '-'.ord.to_u8)
      !token_continues
    end

    private def valid_floor_division_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      name_span = node.name_span
      return false unless node.name == "//" && node.call_form == CallForm::Operator && children.size == 2 && name_span
      return false unless node.value.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      left = children[0].span
      right = children[1].span
      name_span.validate_for!(@revision)
      return false unless name_span.end_byte == name_span.start_byte + 2 &&
                          @layout.span_matches?(name_span, "//") &&
                          name_span.start_byte >= left.end_byte && name_span.end_byte <= right.start_byte
      return false unless @layout.skip_horizontal_only(left.end_byte, name_span.start_byte) == name_span.start_byte &&
                          @layout.skip_horizontal_only(name_span.end_byte, right.start_byte) == right.start_byte

      # `//=` and `///` are separate lexer spellings. A forged operand span
      # must not hide the continuation byte outside this two-byte token.
      token_continues = name_span.end_byte < @revision.byte_size &&
                        @revision.byte_at(name_span.end_byte).in?('/'.ord.to_u8, '='.ord.to_u8)
      !token_continues && node.span.start_byte == left.start_byte && node.span.end_byte == right.end_byte
    end

    private def valid_expression_statement_separators?(children : Array(SyntaxNode)) : Bool
      index = 1
      while index < children.size
        previous = children[index - 1]
        current = children[index]
        return false unless @layout.complete_statement_separator_gap?(previous.span.end_byte, current.span.start_byte)
        index += 1
      end
      true
    end

    private def valid_implicit_block_receiver?(node : SyntaxNode) : Bool
      point = node.span.start_byte
      node.span.end_byte == point && point < @revision.byte_size && @revision.byte_at(point) == '.'.ord.to_u8
    end

    private def valid_when_implicit_receiver?(node : SyntaxNode) : Bool
      point = node.span.start_byte
      node.span.end_byte == point && point < @revision.byte_size && @revision.byte_at(point) == '.'.ord.to_u8
    end

    private def valid_when_implicit_receiver_call_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      name : String,
      name_span : SourceSpan,
    ) : Bool
      receiver = children.first?
      return false unless receiver && receiver.kind.when_implicit_receiver? &&
                          !name.in?("as", "as?", "is_a?", "responds_to?", "nil?") &&
                          @layout.valid_identifier_spelling?(name) &&
                          receiver.span.start_byte == node.span.start_byte &&
                          receiver.span.end_byte == receiver.span.start_byte &&
                          name_span.start_byte == receiver.span.start_byte + 1 &&
                          @revision.byte_at(receiver.span.start_byte) == '.'.ord.to_u8

      true
    end

    private def valid_receiver_call_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      name : String,
      name_span : SourceSpan,
    ) : Bool
      receiver = children.first?
      return false unless receiver

      if receiver.kind.when_implicit_receiver?
        valid_when_implicit_receiver_call_layout?(node, children, name, name_span)
      else
        valid_receiver_name_layout?(receiver.span, name_span)
      end
    end

    private def validate_call_with_block_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      call = children[0]?
      block = children[1]?
      brace_block = block.try do |candidate|
        candidate.span.start_byte < @revision.byte_size && @revision.byte_at(candidate.span.start_byte) == '{'.ord.to_u8
      end == true
      call_block_gap_matches = if call && block
                                 if brace_block
                                   @layout.skip_horizontal_only(call.span.end_byte, block.span.start_byte) == block.span.start_byte
                                 else
                                   @layout.skip_complete_syntax_trivia(call.span.end_byte, block.span.start_byte) == block.span.start_byte
                                 end
                               else
                                 false
                               end
      unless children.size == 2 && node.name.nil? && node.value.nil? && node.integer_literal.nil? &&
             node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct &&
             !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             call && call.kind.call? &&
             ((call.receiver_call_block_owner? ||
             (call.call_form == CallForm::Implicit && call.children.empty?)) && !brace_block ||
             (brace_block && call.call_form == CallForm::ParenthesizedDirect && call.children.size == 1) ||
             (brace_block && call.call_form == CallForm::Receiver && call.children.size == 1) ||
             (brace_block && call.call_form == CallForm::ReceiverParenthesized && !call.children.empty?)) &&
             block && block.kind.block? && node.span.start_byte == call.span.start_byte &&
             node.span.end_byte == block.span.end_byte && call.span.end_byte <= block.span.start_byte &&
             call_block_gap_matches
        raise ArgumentError.new("CallWithBlock requires a receiver or childless implicit Call followed by one source-owned Block and no metadata")
      end
    end

    private def validate_call_block_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      ending = node.end_span
      parameters = node.block_parameters
      header = node.header_span
      brace_block = node.span.start_byte < @revision.byte_size && @revision.byte_at(node.span.start_byte) == '{'.ord.to_u8
      opening_end = node.span.start_byte + (brace_block ? 1 : 2)
      opening_matches = if brace_block
                          @revision.byte_at(node.span.start_byte) == '{'.ord.to_u8
                        else
                          @layout.keyword_matches_at?(node.span.start_byte, "do")
                        end
      ending_matches = if ending
                         brace_block ? @layout.span_matches?(ending, "}") : @layout.keyword_span_matches?(ending, "end")
                       else
                         false
                       end
      body_layout = if ending
                      if brace_block
                        valid_brace_call_block_body_layout?(node, children, header, ending)
                      else
                        body_start = header ? header.end_byte : opening_end
                        valid_call_block_body_layout?(children, body_start, ending.start_byte)
                      end
                    else
                      false
                    end
      unless ending && children.all? { |child| child.span.end_byte <= ending.start_byte } &&
             node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
             node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
             node.visibility.nil? && opening_matches && ending_matches && node.span.end_byte == ending.end_byte &&
             ending.start_byte >= opening_end &&
             @block_parameter_validator.valid_for?(node.span, parameters, header) &&
             (!brace_block || parameters.size == 1) && body_layout
        message = if brace_block
                    "Block requires ordered body children and exact source-owned delimiters"
                  else
                    "Block requires ordered body statements and exact source-owned do/end spans"
                  end
        raise ArgumentError.new(message)
      end
    end

    private def valid_brace_call_block_body_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      header : SourceSpan?,
      ending : SourceSpan,
    ) : Bool
      return false unless children.size == 1 && header

      body = children.first
      @layout.skip_horizontal_only(header.end_byte, body.span.start_byte) == body.span.start_byte &&
        @layout.skip_horizontal_only(body.span.end_byte, ending.start_byte) == ending.start_byte &&
        @layout.line_terminator_free?(node.span.start_byte, ending.end_byte)
    end

    private def valid_call_block_body_layout?(children : Array(SyntaxNode), opening_end : Int64, ending_start : Int64) : Bool
      cursor = opening_end
      children.each_with_index do |child, index|
        return false unless child.span.start_byte >= cursor
        if index > 0
          return false unless @layout.complete_statement_separator_gap?(cursor, child.span.start_byte)
        else
          return false unless @layout.skip_complete_control_separators(cursor, child.span.start_byte) == child.span.start_byte
        end
        cursor = child.span.end_byte
      end
      @layout.skip_complete_control_separators(cursor, ending_start) == ending_start
    end

    private def valid_operator_span?(operator : String, name_span : SourceSpan?, left_span : SourceSpan, right_span : SourceSpan) : Bool
      return true unless name_span
      operator_start = @layout.skip_syntax_trivia(left_span.end_byte, right_span.start_byte)
      operator_start == name_span.start_byte && @layout.span_matches?(name_span, operator) && name_span.end_byte <= right_span.start_byte
    end

    private def valid_implicit_arguments_layout?(span : SourceSpan, name_span : SourceSpan, argument_span : SourceSpan) : Bool
      return false unless span.start_byte == name_span.start_byte && span.end_byte == argument_span.end_byte &&
                          argument_span.start_byte > name_span.end_byte

      valid_horizontal_gap?(name_span.end_byte, argument_span.start_byte)
    end

    private def valid_nominal_property_layout?(span : SourceSpan, name_span : SourceSpan, arguments : Array(SyntaxNode)) : Bool
      return span.start_byte == name_span.start_byte && span.end_byte == name_span.end_byte if arguments.empty?
      return false unless span.start_byte == name_span.start_byte && span.end_byte == arguments.last.span.end_byte &&
                          valid_horizontal_gap?(name_span.end_byte, arguments.first.span.start_byte)

      cursor = arguments.first.span.end_byte
      arguments.each_with_index do |argument, index|
        return false if argument.span.start_byte >= argument.span.end_byte
        return false if index > 0 && argument.span.start_byte < cursor
        cursor = argument.span.end_byte
        next if index == arguments.size - 1

        comma = @layout.skip_complete_syntax_trivia(cursor, arguments[index + 1].span.start_byte)
        return false unless comma && comma < arguments[index + 1].span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8
        cursor = comma + 1
        return false unless @layout.skip_complete_syntax_trivia(cursor, arguments[index + 1].span.start_byte) == arguments[index + 1].span.start_byte
      end
      true
    end

    private def valid_horizontal_gap?(start : Int64, finish : Int64) : Bool
      return false if start >= finish
      cursor = start
      while cursor < finish
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def valid_parenthesized_expression_layout?(span : SourceSpan, child : SourceSpan) : Bool
      closing_start = span.end_byte - 1
      return false unless span.end_byte - span.start_byte >= 3 &&
                          span.start_byte < child.start_byte && child.end_byte <= closing_start &&
                          @revision.byte_at(span.start_byte) == '('.ord.to_u8 &&
                          @revision.byte_at(closing_start) == ')'.ord.to_u8

      @layout.skip_complete_syntax_trivia(span.start_byte + 1, child.start_byte) == child.start_byte &&
        @layout.skip_complete_syntax_trivia(child.end_byte, closing_start) == closing_start
    end

    private def valid_receiver_name_layout?(receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return false unless receiver_span.end_byte < name_span.start_byte

      dot = @layout.skip_syntax_trivia(receiver_span.end_byte, name_span.start_byte)
      return false unless dot && @revision.byte_at(dot) == '.'.ord.to_u8
      @layout.skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
    end

    private def valid_direct_call_tail?(
      span : SourceSpan,
      name_span : SourceSpan,
      arguments : Array(SyntaxNode),
      allow_trailing_comma : Bool = true,
    ) : Bool
      call_span = SourceSpan.new(@revision, name_span.start_byte, span.end_byte)
      valid_direct_call_span?(call_span, name_span, arguments, allow_trailing_comma)
    end

    private def valid_direct_call_span?(
      span : SourceSpan,
      name_span : SourceSpan,
      children : Array(SyntaxNode),
      allow_trailing_comma : Bool = true,
    ) : Bool
      return false unless span.start_byte == name_span.start_byte && name_span.end_byte <= span.end_byte - 2
      return false unless @revision.byte_at(span.end_byte - 1) == ')'.ord.to_u8

      cursor = name_span.end_byte
      opening = nil.as(Int64?)
      while cursor < span.end_byte - 1
        next_nontrivia = @layout.skip_syntax_trivia(cursor, span.end_byte - 1)
        return false unless next_nontrivia
        cursor = next_nontrivia
        if cursor < span.end_byte - 1 && @revision.byte_at(cursor) == '('.ord.to_u8
          opening = cursor
          break
        else
          return false
        end
      end
      open_byte = opening
      return false unless open_byte
      close_byte = span.end_byte - 1
      cursor = open_byte + 1
      if children.empty?
        return @layout.skip_complete_syntax_trivia(cursor, close_byte) == close_byte
      end

      children.each_with_index do |child, index|
        next_cursor = @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte)
        return false unless next_cursor == child.span.start_byte && child.span.start_byte < child.span.end_byte && child.span.end_byte <= close_byte
        cursor = child.span.end_byte
        if index < children.size - 1
          # A line break after an argument ends its statement boundary. The
          # following comma cannot retroactively join it to another argument.
          comma = @layout.skip_horizontal_only(cursor, close_byte)
          return false unless comma && comma < close_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        end
      end
      tail = @layout.skip_complete_syntax_trivia(cursor, close_byte)
      return true if tail == close_byte

      # A trailing comma may be followed by complete syntax trivia, including
      # a line break. The comma itself must remain on the argument's line;
      # otherwise a later comma could retroactively join a new statement.
      return false unless allow_trailing_comma
      trailing_comma = @layout.skip_horizontal_only(cursor, close_byte)
      return false unless trailing_comma && trailing_comma < close_byte && @revision.byte_at(trailing_comma) == ','.ord.to_u8

      @layout.skip_complete_syntax_trivia(trailing_comma + 1, close_byte) == close_byte
    end

    private def valid_shorthand_call_argument_prefix?(
      children : Array(SyntaxNode),
      start_index : Int32,
      final_block_index : Int32,
    ) : Bool
      return false unless start_index >= 0 && final_block_index >= start_index && final_block_index < children.size

      index = start_index
      while index < final_block_index
        kind = children[index].kind
        return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) || kind.named_argument?
        index += 1
      end
      true
    end

    private def valid_binary_call_layout?(operator : String, left_span : SourceSpan, right_span : SourceSpan) : Bool
      operator_start = @layout.skip_horizontal_only(left_span.end_byte, right_span.start_byte)
      return false unless operator_start && operator_start + operator.bytesize.to_i64 <= right_span.start_byte
      return false unless @layout.span_matches_at?(operator_start, operator)

      @layout.skip_horizontal_only(operator_start + operator.bytesize.to_i64, right_span.start_byte) == right_span.start_byte
    end

    private def valid_logical_layout?(operator : String, left_span : SourceSpan, right_span : SourceSpan) : Bool
      return false unless left_span.end_byte <= right_span.start_byte
      operator_start = @layout.skip_horizontal_only(left_span.end_byte, right_span.start_byte)
      return false unless operator_start
      operator_end = operator_start + operator.bytesize.to_i64
      return false unless operator_end <= right_span.start_byte
      return false unless @layout.span_matches_at?(operator_start, operator)

      cursor = operator_end
      while cursor < right_span.start_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8
          cursor += 1
        when 0x0d_u8
          return false if cursor + 1 >= right_span.start_byte || @revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < right_span.start_byte && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return false if cursor == right_span.start_byte
          cursor += 1
        else
          return false
        end
      end
      cursor == right_span.start_byte
    end

    private def and_expression_operand?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::Var, SyntaxNodeKind::Path, SyntaxNodeKind::Call, SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::If, SyntaxNodeKind::While,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::Require, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Unless, SyntaxNodeKind::Or, SyntaxNodeKind::Return, SyntaxNodeKind::And, SyntaxNodeKind::Ternary, SyntaxNodeKind::Not,
        SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::NonemptyArrayLiteral, SyntaxNodeKind::NonemptyHashLiteral,
        SyntaxNodeKind::GenericApplication) || brace_call_block_expression?(node)
    end

    # Range grammar wraps parse_or, so a left-associated chain may use the
    # preceding RangeLiteral as its lower edge; an ungrouped RangeLiteral on
    # the upper edge would encode right association that parse_or cannot emit.
    private def valid_range_endpoint?(node : SyntaxNode, allow_chained_lower : Bool) : Bool
      if node.kind.nop?
        facts = SyntaxNodeShapeFacts.new(node)
        return node.children.empty? && facts.no_payload && facts.no_call_metadata &&
          node.span.start_byte == node.span.end_byte
      end

      return false unless node.span.start_byte < node.span.end_byte
      return allow_chained_lower if node.kind.range_literal?

      SyntaxNodeExpressionValidator.parse_or_endpoint_kind?(node.kind)
    end

    # Assignment RHS slots admit the existing typed-empty collection atoms.
    # Keep that extension local: their operator-composition rules remain
    # narrower in receiver, index, and binary-expression positions.
    private def assignment_value_operand?(node : SyntaxNode) : Bool
      and_expression_operand?(node) || node.kind.in?(SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::HashLiteral,
        SyntaxNodeKind::RangeLiteral)
    end

    # Only brace CallWithBlock is an ordinary postfix expression operand here.
    # The owner validator later authenticates its full source and parent route;
    # do/end blocks stay on their existing statement-owner path.
    private def brace_call_block_expression?(node : SyntaxNode) : Bool
      return false unless node.kind.call_with_block? && node.children.size == 2
      block = endpoint_node_for(node.children.last)
      return false unless block && block.kind.block? && block.span.start_byte < @revision.byte_size
      @revision.byte_at(block.span.start_byte) == '{'.ord.to_u8
    end
  end
end
