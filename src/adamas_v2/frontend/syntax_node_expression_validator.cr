module AdamasV2
  # Logical operators consume the parser's precedence tiers, not the wider set
  # of contexts that happen to accept a value. Keep the four tier/side rules
  # together; source and wrapper authentication remains with the validator.
  private class LogicalExpressionOperandGrammar
    def self.and_left?(kind : SyntaxNodeKind, ordinary : Bool, call_block_owned : Bool) : Bool
      ordinary_operand?(kind, ordinary, call_block_owned) && !kind.or?
    end

    def self.and_right?(kind : SyntaxNodeKind, ordinary : Bool, call_block_owned : Bool, receiver_property_compound : Bool = false) : Bool
      return true if kind.control_transfer?
      ordinary_operand?(kind, ordinary, call_block_owned, receiver_property_compound) && !kind.and? && !kind.or?
    end

    def self.or_left?(kind : SyntaxNodeKind, ordinary : Bool, call_block_owned : Bool) : Bool
      ordinary_operand?(kind, ordinary, call_block_owned)
    end

    def self.or_right?(kind : SyntaxNodeKind, ordinary : Bool, call_block_owned : Bool, receiver_property_compound : Bool = false) : Bool
      return true if kind.control_transfer?
      ordinary_operand?(kind, ordinary, call_block_owned, receiver_property_compound) && !kind.or?
    end

    private def self.ordinary_operand?(
      kind : SyntaxNodeKind,
      ordinary : Bool,
      call_block_owned : Bool,
      receiver_property_compound : Bool = false,
    ) : Bool
      ordinary && (!kind.call_with_block? || call_block_owned) &&
        !kind.in?(SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::Ternary, SyntaxNodeKind::Assign) &&
        (!kind.op_assign? || receiver_property_compound)
    end
  end

  private class SyntaxNodeExpressionValidator
    @call_block_source_shape_validator : CallBlockSourceShapeValidator
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator
    @not_validator : NotNodeShapeValidator
    @property_write_source_layout_validator : PropertyWriteSourceLayoutValidator
    @command_interpolation_text_refs : Set(NodeRef)
    @regex_interpolation_text_refs : Set(NodeRef)
    @parent_index : Array(Int32)?

    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
      call_block_source_shape_validator : CallBlockSourceShapeValidator? = nil,
      prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator? = nil,
      *,
      @parent_index : Array(Int32)? = nil,
    )
      @call_block_source_shape_validator = call_block_source_shape_validator ||
                                           CallBlockSourceShapeValidator.new(@revision, @layout, @nodes)
      @prefix_loop_source_shape_validator = prefix_loop_source_shape_validator ||
                                            PrefixLoopSourceShapeValidator.new(@revision, @layout, @nodes,
                                              IfChainSourceIndex.new(@revision, @nodes, @layout.logical_word_starts, experimental_adamas: @layout.experimental_adamas?))
      @not_validator = NotNodeShapeValidator.new(@revision, @layout)
      @property_write_source_layout_validator = PropertyWriteSourceLayoutValidator.new(@revision, @layout, @nodes)
      @command_interpolation_text_refs = Set(NodeRef).new
      @regex_interpolation_text_refs = Set(NodeRef).new
      @nodes.each do |candidate|
        next unless candidate.kind.command_literal? || candidate.kind.regex_literal?
        candidate.children.each do |child_ref|
          child = @nodes[child_ref.index.to_i32]?
          if child.try(&.kind.string_interpolation_text?) == true
            if candidate.kind.command_literal?
              @command_interpolation_text_refs << child_ref
            else
              @regex_interpolation_text_refs << child_ref
            end
          end
        end
      end
    end

    def self.postfix_control_node?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless (node.kind.if? || node.kind.unless?) && node.end_span.nil? && children.size == 3

      condition = children[0]
      then_body = children[1]
      then_body.span.start_byte == node.span.start_byte && condition.span.start_byte > then_body.span.start_byte
    end

    def self.ordinary_expression_kind?(kind : SyntaxNodeKind) : Bool
      ExpressionGrammar.ordinary_expression_kind?(kind)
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
      (ordinary_expression_kind?(kind) && !kind.array_literal?) || kind.implicit_block_receiver? || kind.when_implicit_receiver?
    end

    def validate!(input : SyntaxNodeShapeInput, facts : SyntaxNodeShapeFacts) : Nil
      node = input.node
      children = input.children
      no_payload = facts.no_payload
      no_declaration_metadata = facts.no_declaration_metadata
      no_call_metadata = facts.no_call_metadata
      case node.kind
      when .annotation?
        unless facts.no_payload && facts.no_declaration_metadata && facts.no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               @layout.annotation_node_matches?(node, children)
          raise ArgumentError.new("Annotation requires an exact source-owned @[...] frame, one Path child, and ordered annotation arguments")
        end
      when .pointer_of?
        operand = children.first?
        unless children.size == 1 && operand && no_payload && no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               (SyntaxNodeExpressionValidator.ordinary_expression_kind?(operand.kind) ||
               operand.kind.assign? || operand.kind.control_transfer?) &&
               @layout.valid_pointer_of_layout?(node, operand.not_nil!, @nodes)
          raise ArgumentError.new("PointerOf requires one source-authenticated expression operand and no metadata")
        end
      when .not?
        @not_validator.validate!(node, children)
      when .try_propagation?
        validate_try_propagation_shape!(node, children, facts)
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
               (SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.first.kind) || children.first.kind.assign? ||
               children.first.kind.control_transfer?) &&
               no_payload && no_call_metadata &&
               valid_parenthesized_expression_layout?(node.span, children.first)
          raise ArgumentError.new("parenthesized Expressions nodes require one expression child and no payload")
        end
      when .number_literal?
        payload = node.integer_literal
        float_payload = node.float_literal
        float_spelling = float_payload.try(&.raw_spelling)
        valid_float = if float_payload && float_spelling
                        decoded = DecimalFloatLiteral.inspect(float_spelling)
                        decoded.status.valid? && decoded.finish_byte == float_spelling.bytesize &&
                          decoded.kind == float_payload.kind && node.value == decoded.normalized_value &&
                          @layout.span_matches?(node.span, float_spelling)
                      else
                        false
                      end
        spelling = payload.try(&.raw_spelling)
        valid_integer = if payload && spelling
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
                          when IntegerLiteralKind::HexInt32, IntegerLiteralKind::HexInt64,
                               IntegerLiteralKind::HexUInt64, IntegerLiteralKind::HexUInt32,
                               IntegerLiteralKind::DecimalInt32, IntegerLiteralKind::DecimalUInt32
                            decoded = BaseAwareIntegerLiteral.inspect(spelling)
                            payload_value_matches_kind = if payload.kind.in?(
                                                              IntegerLiteralKind::HexUInt64,
                                                              IntegerLiteralKind::HexUInt32,
                                                              IntegerLiteralKind::DecimalUInt32
                                                            )
                                                           payload.value.is_a?(UInt64)
                                                         else
                                                           payload.value.is_a?(Int64)
                                                         end
                            decoded.status.valid? && decoded.kind == payload.kind && payload_value_matches_kind &&
                              decoded.value == payload.value &&
                              node.value == decoded.normalized_value && @layout.span_matches?(node.span, spelling)
                          else
                            typed = TypedIntegerLiteral.inspect(spelling)
                            !typed.nil? && typed.kind == payload.kind &&
                              typed.value.class == payload.value.class && typed.value == payload.value &&
                              node.value == typed.normalized_value && @layout.span_matches?(node.span, spelling)
                          end
                        else
                          false
                        end
        valid_literal = if payload
                          float_payload.nil? && valid_integer
                        else
                          valid_float
                        end
        unless children.empty? && node.name.nil? && no_call_metadata && valid_literal
          raise ArgumentError.new("NumberLiteral nodes require exactly one typed source-matching integer or float payload and no children/name")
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
        receiver_is_expression = receiver.try { |candidate| (postfix_receiver_operand?(candidate) || candidate.kind.is_a_predicate?) && candidate.span.start_byte < candidate.span.end_byte } == true
        unless children.size == 1 && receiver && (receiver_is_expression || receiver_is_point) && no_payload && no_call_metadata &&
               node.span.start_byte == receiver.span.start_byte &&
               @layout.valid_nil_predicate_layout?(receiver.span, node.span)
          raise ArgumentError.new("NilPredicate requires one source-owned expression receiver and exact nil? suffix with no metadata")
        end
      when .nilable_cast?
        receiver = children[0]?
        target = children[1]?
        receiver_is_point = receiver.try(&.kind.implicit_block_receiver?) == true && valid_implicit_block_receiver?(receiver.not_nil!)
        receiver_is_expression = receiver.try { |candidate| postfix_receiver_operand?(candidate) && candidate.span.start_byte < candidate.span.end_byte } == true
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
        receiver_is_expression = receiver.try { |candidate| (postfix_receiver_operand?(candidate) || candidate.kind.is_a_predicate?) && candidate.span.start_byte < candidate.span.end_byte } == true
        unless children.size == 2 && receiver && target && (receiver_is_expression || receiver_is_point) &&
               target.kind.common_type_root? && !target.kind.wildcard_type? &&
               target.span.start_byte < target.span.end_byte && no_payload && no_call_metadata &&
               node.span.start_byte == receiver.span.start_byte &&
               @layout.valid_type_cast_layout?(receiver.span, target.span, node.span, "as")
          raise ArgumentError.new("Cast requires one expression receiver, one common TYPE target, exact as delimiters, and no metadata")
        end
      when .var?
        name = node.name
        if @layout.experimental_adamas? && name == "try" && !try_variable_target_or_binder?(node)
          raise ArgumentError.new("receiver-free try is a propagation prefix in Experimental Adamas expression position")
        end
        unless children.empty? && node.value.nil? && no_call_metadata && name && !name.empty? && name != "_" &&
               !name.in?("$~", "$?") &&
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
               @layout.valid_range_literal_layout?(node, lower, upper, operator.not_nil!, @nodes)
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
               children.first.kind.in?(SyntaxNodeKind::Call, SyntaxNodeKind::IsAPredicate,
                 SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast,
                 SyntaxNodeKind::CallWithBlock)
          raise ArgumentError.new("ShorthandBlock requires one source-owned receiver suffix body and no metadata")
        end
      when .block_argument?
        operand = children.first?
        unless children.size == 1 && operand && no_payload && no_call_metadata &&
               node.span.start_byte + 1 == operand.span.start_byte && node.span.end_byte == operand.span.end_byte &&
               @revision.byte_at(node.span.start_byte) == '&'.ord.to_u8 &&
               operand.span.start_byte < operand.span.end_byte &&
               (ExpressionGrammar.ordinary_expression_kind?(operand.kind) || operand.kind.assign?) &&
               @layout.skip_complete_syntax_trivia(node.span.start_byte + 1, operand.span.start_byte) == operand.span.start_byte
          raise ArgumentError.new("BlockArgument requires one adjacent source-owned expression operand and no metadata")
        end
      when .call_argument_splat?
        operand = children.first?
        unless children.size == 1 && operand && no_payload && no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               node.span.start_byte + 1 == operand.span.start_byte && node.span.end_byte == operand.span.end_byte &&
               @revision.byte_at(node.span.start_byte) == '*'.ord.to_u8 &&
               operand.span.start_byte < operand.span.end_byte &&
               (ExpressionGrammar.ordinary_expression_kind?(operand.kind) || operand.kind.assign?)
          raise ArgumentError.new("CallArgumentSplat requires one adjacent source-owned expression operand and no metadata")
        end
      when .out_argument?
        operand = children.first?
        unless children.size == 1 && operand && no_payload && no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               operand.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::DiscardTarget) &&
               operand.name != "self" && node.span.end_byte == operand.span.end_byte &&
               @layout.keyword_matches_at?(node.span.start_byte, "out") &&
               operand.span.start_byte > node.span.start_byte + 3 &&
               @layout.skip_complete_syntax_trivia(node.span.start_byte + 3, operand.span.start_byte) == operand.span.start_byte
          raise ArgumentError.new("OutArgument requires the out marker, one separated source-owned target, and no metadata")
        end
      when .uninitialized_value?
        type = children.first?
        unless children.size == 1 && type && no_payload && no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               type.kind.common_type_root? && node.span.end_byte == type.span.end_byte &&
               @layout.keyword_matches_at?(node.span.start_byte, UninitializedValueParser::WORD) &&
               type.span.start_byte >= node.span.start_byte + UninitializedValueParser::WORD.bytesize &&
               @layout.skip_same_line_trivia(node.span.start_byte + UninitializedValueParser::WORD.bytesize, type.span.start_byte) == type.span.start_byte
          raise ArgumentError.new("UninitializedValue requires the uninitialized word, one source-owned type on its line, and no metadata")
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
        path_assignment = target.try(&.kind.path?) == true
        valid_target = target && (target.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable,
          SyntaxNodeKind::ClassVariable, SyntaxNodeKind::SpecialVariable, SyntaxNodeKind::DiscardTarget) || path_assignment)
        valid_layout = if target && value && path_assignment
                         @layout.valid_path_assignment_layout?(node.span, target.span, value.span)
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
        valid_target = target && valid_compound_assignment_target?(target)
        valid_shape = children.size == 2 && operator && CompoundAssignmentGrammar.valid_stem?(operator) && operator_span &&
                      node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
                      !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
                      valid_target && value && !value.kind.nop? && value.span.start_byte < value.span.end_byte &&
                      node.span.start_byte == target.not_nil!.span.start_byte && node.span.end_byte == value.not_nil!.span.end_byte &&
                      valid_compound_assignment_layout?(node.span, target.not_nil!.span, operator_span.not_nil!, value.not_nil!.span, operator.not_nil!)
        unless valid_shape
          if target.try(&.kind.class_variable?)
            raise ArgumentError.new("OpAssign requires a ClassVariable target, nonempty value, exact operator anchor, and no unrelated metadata")
          end
          raise ArgumentError.new("OpAssign requires a source-owned local, instance/class variable, ordinary index-read, or bare receiver-read target, nonempty value, exact operator anchor, and no unrelated metadata")
        end
      when .if?
        validate_control_shape!(node, children, "if", input.if_chain_source_member)
      when .while?, .until?
        unless no_payload && no_call_metadata && @prefix_loop_source_shape_validator.valid_loop?(node)
          spelling = node.kind.while? ? "While" : "Until"
          raise ArgumentError.new("#{spelling} nodes require an authenticated source frame, ordered condition/body children, and matching end")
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
      when .command_literal?
        unless facts.no_payload && facts.no_call_metadata && node.header_span.nil? &&
               node.multi_assignment_layout.nil? && node.external_parameter_name.nil? && node.block_parameters.empty? &&
               @layout.valid_command_literal_layout?(node.span, children)
          raise ArgumentError.new("CommandLiteral requires an exact backtick source atom and ordered interpolation pieces")
        end
      when .regex_literal?
        unless facts.no_payload && facts.no_call_metadata && node.regex_options && node.header_span.nil? &&
               node.multi_assignment_layout.nil? && node.external_parameter_name.nil? && node.block_parameters.empty? &&
               @layout.valid_regex_literal_layout?(node, children, @nodes)
          raise ArgumentError.new("RegexLiteral requires an exact source atom, authored options, and ordered interpolation pieces")
        end
      when .string_interpolation_text?
        value = node.value
        valid_source = if value
                         @layout.valid_string_interpolation_text_source?(node.span, value) ||
                           (@command_interpolation_text_refs.includes?(node.ref) && @layout.valid_command_literal_text_source?(node.span, value)) ||
                           (@regex_interpolation_text_refs.includes?(node.ref) && @layout.valid_regex_literal_text_source?(node.span, value))
                       else
                         false
                       end
        unless children.empty? && node.name.nil? && value && node.call_form.nil? && node.name_span.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               node.end_span.nil? && node.header_span.nil? && node.integer_literal.nil? &&
               valid_source
          raise ArgumentError.new("StringInterpolationText requires one decoded value and a raw source span")
        end
      when .string_interpolation_expression?
        expression = children.first?
        unless expression && (SyntaxNodeExpressionValidator.ordinary_expression_kind?(expression.kind) || expression.kind.assign? ||
               expression.kind.control_transfer?) &&
               @layout.valid_string_interpolation_expression_layout?(node, children, @nodes)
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
        unless children.size == 1 && name && name_span && receiver && postfix_receiver_operand?(receiver) &&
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
      when .special_variable?
        name = node.name
        unless children.empty? && node.value.nil? && node.integer_literal.nil? && node.float_literal.nil? && no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               name && name.in?("$~", "$?") && @layout.special_variable_token_at?(node.span, name)
          raise ArgumentError.new("SpecialVariable requires one exact source-owned $~ or $? leaf and no children or metadata")
        end
      when .unless?
        validate_control_shape!(node, children, "unless", input.if_chain_source_member)
      when .or?
        unless children.size == 2 && no_payload && no_call_metadata &&
               children.none?(&.kind.range_literal?) &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               LogicalExpressionOperandGrammar.or_left?(
                 children.first.kind,
                 SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.first.kind),
                 call_block_expression?(children.first)
               ) &&
               LogicalExpressionOperandGrammar.or_right?(
                 children.last.kind,
                 SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.last.kind),
                 call_block_expression?(children.last),
                 receiver_property_compound_assignment?(children.last)
               ) &&
               valid_logical_layout?("||", children.first, children.last, word: "or")
          raise ArgumentError.new("Or requires two source-ordered operands and an exact || operator")
        end
      when .and?
        unless children.size == 2 && no_payload && no_call_metadata &&
               LogicalExpressionOperandGrammar.and_left?(
                 children.first.kind,
                 SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.first.kind),
                 call_block_expression?(children.first)
               ) &&
               LogicalExpressionOperandGrammar.and_right?(
                 children.last.kind,
                 SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.last.kind),
                 call_block_expression?(children.last),
                 receiver_property_compound_assignment?(children.last)
               ) &&
               children.first.span.start_byte < children.first.span.end_byte &&
               children.last.span.start_byte < children.last.span.end_byte &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_logical_layout?("&&", children.first, children.last, word: "and")
          raise ArgumentError.new("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")
        end
      when .return?, .break?, .next?
        keyword = node.kind.control_transfer_keyword.not_nil!
        unless (children.empty? || children.size == 1) && no_payload && no_call_metadata &&
               @layout.keyword_matches_at?(node.span.start_byte, keyword) && valid_transfer_layout?(node, children, keyword)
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
        unless valid_postfix_control_layout?(node, condition, then_body, else_body, keyword) ||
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
      condition_end = @layout.expression_consumed_end(condition, @nodes)
      then_end = @layout.expression_consumed_end(then_body, @nodes)
      else_end = @layout.expression_consumed_end(else_body, @nodes)
      return false unless condition_end && then_end && else_end
      return false unless @layout.span_matches_at?(ending.start_byte, "end")
      return false unless @layout.keyword_span_matches?(ending, "end")
      return false unless @layout.keyword_span_matches?(SourceSpan.new(@revision, span.start_byte, span.start_byte + keyword.bytesize.to_i64), keyword)
      return false unless @layout.skip_complete_syntax_trivia(span.start_byte + keyword.bytesize.to_i64, condition_span.start_byte) == condition_span.start_byte
      return false unless @layout.skip_complete_control_separators(condition_end, then_span.start_byte) == then_span.start_byte
      return false unless has_actual_control_separator?(condition_end, then_span.start_byte)

      marker = @layout.skip_complete_control_separators(then_end, ending.start_byte)
      has_else = !!(marker && marker < ending.start_byte && @layout.keyword_matches_at?(marker, "else"))
      if has_else
        else_start = marker.not_nil!
        if then_body.kind.nop?
          return false unless then_body.children.empty? && then_span.start_byte == else_start && then_span.end_byte == else_start
        else
          # The exact `else` marker and complete trivia gap authenticate this
          # structural boundary; Crystal permits it without a line break.
          return false unless then_end <= else_start &&
                              @layout.skip_complete_control_separators(then_end, else_start) == else_start
        end

        after_else = else_start + "else".bytesize.to_i64
        if else_body.kind.nop?
          return false unless else_body.children.empty? && else_span.start_byte == ending.start_byte &&
                              else_span.end_byte == ending.start_byte &&
                              @layout.skip_complete_control_separators(after_else, ending.start_byte) == ending.start_byte
        else
          return false unless else_span.start_byte >= after_else && else_span.end_byte < ending.start_byte &&
                              @layout.skip_complete_control_separators(after_else, else_span.start_byte) == else_span.start_byte &&
                              @layout.skip_complete_control_separators(else_end, ending.start_byte) == ending.start_byte &&
                              has_actual_control_separator?(else_end, ending.start_byte)
        end
      else
        return false unless else_body.kind.nop? && else_body.children.empty? &&
                            else_span.start_byte == ending.start_byte && else_span.end_byte == ending.start_byte
        if then_body.kind.nop?
          return false unless then_body.children.empty? && then_span.start_byte == ending.start_byte &&
                              then_span.end_byte == ending.start_byte &&
                              @layout.skip_complete_control_separators(condition_end, ending.start_byte) == ending.start_byte &&
                              has_actual_control_separator?(condition_end, ending.start_byte)
        else
          return false unless then_end <= ending.start_byte &&
                              @layout.skip_complete_control_separators(then_end, ending.start_byte) == ending.start_byte &&
                              has_actual_control_separator?(then_end, ending.start_byte)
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
      node : SyntaxNode,
      condition : SyntaxNode,
      then_body : SyntaxNode,
      else_body : SyntaxNode,
      keyword : String,
    ) : Bool
      return false unless else_body.span.start_byte == condition.span.end_byte && else_body.span.end_byte == condition.span.end_byte
      return false unless then_body.span.start_byte == node.span.start_byte && condition.span.end_byte == node.span.end_byte

      then_end = @layout.expression_consumed_end(then_body, @nodes)
      return false unless then_end
      return false unless @layout.line_terminator_free?(then_end, condition.span.start_byte)
      marker = @layout.skip_complete_syntax_trivia(then_end, condition.span.start_byte)
      return false unless marker && marker > then_end && @layout.keyword_matches_at?(marker, keyword)
      marker_end = marker + keyword.bytesize.to_i64
      @layout.skip_complete_syntax_trivia(marker_end, condition.span.start_byte) == condition.span.start_byte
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
      return false unless @layout.line_terminator_free?(target.end_byte, operator_span.start_byte)

      operator_start = @layout.skip_syntax_trivia(target.end_byte, operator_span.start_byte)
      return false unless operator_start == operator_span.start_byte
      @layout.skip_syntax_trivia(operator_span.end_byte, value.start_byte) == value.start_byte
    end

    private def valid_compound_assignment_target?(target : SyntaxNode) : Bool
      case target.kind
      when .var?, .instance_variable?, .class_variable?
        target.integer_literal.nil? && target.children.empty? && !target.name.nil?
      when .call?
        target.call_form.try(&.index_read?) == true ||
          (target.call_form.try(&.receiver?) == true && target.children.size == 1)
      else
        false
      end
    end

    private def receiver_property_compound_assignment?(node : SyntaxNode) : Bool
      return false unless node.kind.op_assign? && node.children.size == 2

      target_ref = node.children.first?
      return false unless target_ref

      target = endpoint_node_for(target_ref)
      target.try { |candidate| candidate.kind.call? && candidate.call_form.try(&.receiver?) == true && candidate.children.size == 1 } == true
    end

    private def valid_transfer_layout?(node : SyntaxNode, children : Array(SyntaxNode), keyword : String) : Bool
      node.kind.control_transfer_keyword == keyword &&
        !!@layout.transfer_consumed_end(node, children, @nodes)
    end

    private def validate_try_propagation_shape!(node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      operand = children.first?
      keyword_end = node.span.start_byte + "try".bytesize.to_i64
      consumed_end = operand.try { |candidate| @layout.expression_consumed_end(candidate, @nodes) }
      if @layout.experimental_adamas? && children.size == 1 && operand && facts.no_payload && facts.no_call_metadata &&
         node.header_span.nil? && node.multi_assignment_layout.nil? && node.external_parameter_name.nil? &&
         node.block_parameters.empty? && node.regex_options.nil? && consumed_end == operand.span.end_byte
        if node.span.start_byte == operand.span.start_byte
          return if node.span.end_byte == operand.span.end_byte + 1 && AdamasFailureSyntax.propagating_receiver?(@revision, operand)
        elsif valid_try_operand?(operand) && node.span.start_byte < operand.span.start_byte && node.span.end_byte == operand.span.end_byte &&
              @layout.receiver_free_identifier_token_at?(node.span.start_byte, keyword_end, "try") &&
              @layout.skip_horizontal_only(keyword_end, operand.span.start_byte) == operand.span.start_byte
          return
        end
      end
      raise ArgumentError.new("TryPropagation requires an exact prefix or an adjacent call()?.member marker and no metadata")
    end

    private def valid_try_operand?(operand : SyntaxNode) : Bool
      kind = operand.kind
      return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind)
      return false if !kind.expressions_paren? && operand.span.start_byte < operand.span.end_byte &&
                      @revision.byte_at(operand.span.start_byte) == '('.ord.to_u8
      return false if kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::Or, SyntaxNodeKind::And,
                        SyntaxNodeKind::Membership, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::Ternary,
                        SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign)
      return false if kind.control_transfer?

      if kind.if? || kind.unless?
        operand_children = operand.children.compact_map { |ref| endpoint_node_for(ref) }
        return false if operand_children.size != operand.children.size
        return false if SyntaxNodeExpressionValidator.postfix_control_node?(operand, operand_children)
      end

      if kind.call?
        form = operand.call_form
        return false if form.try(&.in?(CallForm::IndexWrite, CallForm::PropertyWrite))
        return false if form.try(&.operator?) && operand.children.size != 1
      end
      true
    end

    private def try_variable_target_or_binder?(node : SyntaxNode) : Bool
      parent_index = @parent_index || return false
      index = node.ref.index
      return false unless index >= 0 && index < parent_index.size
      parent_slot = parent_index[index.to_i32]?
      return false unless parent_slot && parent_slot >= 0

      parent = @nodes[parent_slot]?
      return false unless parent
      slot = parent.children.index(node.ref)
      return false unless slot

      case parent.kind
      when .assign?, .op_assign?, .type_declaration?, .typed_local_declaration?
        slot == 0
      when .multi_assign?
        target_count = parent.multi_assignment_layout.try(&.target_count)
        target_count.try { |count| slot < count } == true
      when .lib_aggregate_field?
        slot < parent.children.size - 1
      else
        false
      end
    end

    private def validate_call_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      form = node.call_form
      name_span = node.name_span
      unless name && !name.empty? && node.value.nil? && form
        raise ArgumentError.new("Call nodes require a name, form, and exact name span")
      end
      if @layout.experimental_adamas? && name == "try" && node.receiver_argument_children.nil?
        raise ArgumentError.new("receiver-free try calls are represented by TryPropagation in Experimental Adamas expression position")
      end
      if name == RespondsToPredicateSyntax::KEYWORD
        raise ArgumentError.new("responds_to? requires a dedicated predicate node")
      end
      raise ArgumentError.new("Call nodes cannot carry declaration metadata") unless !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      if form.receiver? || form.receiver_parenthesized? || form.receiver_command_arguments? ||
         form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments?
        # A missing receiver is an arity failure handled by the bounded-form
        # check below. This guard only classifies a receiver edge that exists.
        if receiver_arguments = node.receiver_argument_children
          receiver_ref, _argument_refs = receiver_arguments
          if receiver_ref
            receiver = endpoint_node_for(receiver_ref)
            unless receiver && SyntaxNodeExpressionValidator.receiver_expression_kind?(receiver.kind)
              raise ArgumentError.new("Receiver call child must be an expression or authenticated receiver sentinel")
            end
          end
        end
      end

      wrapping_operator = name.in?("&+", "&-", "&*")
      operator = name.in?("+", "-", "*", "/", "%", "&", "|", "^", "<", "<=", ">", ">=", "==", "!=", "===", "<<", ">>") ||
                 name.in?("~", "&+", "&-", "&*")
      operator_form = operator && form.operator?
      tilde_receiver_shorthand_form = name == "~" &&
                                      (form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments?)
      receiver_operator_form = operator &&
                               (form.receiver? || form.receiver_parenthesized? || form.receiver_command_arguments? ||
                                tilde_receiver_shorthand_form)
      when_operator_receiver_form = ContextualNameGrammar.when_receiver_operator_spelling?(name) &&
                                    form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) &&
                                    children.first?.try(&.kind.when_implicit_receiver?) == true
      receiver_operator_form ||= when_operator_receiver_form
      ordinary_call_form = !operator || receiver_operator_form
      unary = name.in?("+", "-", "~", "&-") && children.size == 1
      valid_binary = operator_form && !name.in?("<<", ">>", "&", "|", "^", "~", "&+", "&-", "&*") && children.size == 2 &&
                     (valid_operator_span?(name, name_span, children.first, children.last) &&
                      node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
                      valid_binary_call_layout?(name, children.first, children.last) ||
                      @layout.valid_signed_transfer_binary_call?(node, children, @nodes))
      valid_wrapping_add = operator_form && valid_wrapping_add_call?(node, children)
      valid_wrapping_minus = operator_form && valid_wrapping_minus_call?(node, children)
      valid_wrapping_star = operator_form && valid_wrapping_binary_call?(node, children, "&*")
      valid_bitwise = valid_bitwise_call?(node, children)
      valid_shift = valid_shift_call?(node, children)
      valid_floor_division = valid_floor_division_call?(node, children)
      valid_unary_token = if name == "&-"
                            @layout.operator_token_at?(node.span.start_byte, node.span.start_byte + 2, "&-")
                          else
                            @layout.span_matches_at?(node.span.start_byte, name)
                          end
      valid_unary = unary && form.operator? && name_span.nil? && node.span.start_byte < children.first.span.start_byte &&
                    node.span.end_byte == children.first.span.end_byte && valid_unary_token &&
                    @layout.skip_complete_syntax_trivia(node.span.start_byte + name.bytesize, children.first.span.start_byte) == children.first.span.start_byte
      valid_named = if name_span
                      name_span.validate_for!(@revision)
                      @layout.span_matches?(name_span, name)
                    else
                      false
                    end
      has_block_argument = children.any?(&.kind.block_argument?)
      valid_explicit_block_argument_slot = !has_block_argument ||
                                           (children.count(&.kind.block_argument?) == 1 &&
                                            children.last.kind.block_argument? &&
                                            !children.any?(&.kind.shorthand_block?) &&
                                            form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized,
                                              CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments))
      valid_implicit = ordinary_call_form && valid_named && form.implicit? && children.empty? &&
                       node.span.start_byte == name_span.not_nil!.start_byte && node.span.end_byte == name_span.not_nil!.end_byte
      valid_direct = ordinary_call_form && valid_named && form.parenthesized_direct? && valid_explicit_block_argument_slot &&
                     valid_direct_call_span?(node.span, name_span.not_nil!, children,
                       allow_trailing_comma: !has_block_argument,
                       require_adjacent_opening: name != "super")
      valid_direct_shorthand = ordinary_call_form && valid_named && form.parenthesized_direct_shorthand? &&
                               children.any? && children.last.kind.shorthand_block? &&
                               valid_shorthand_call_argument_prefix?(children, 0, children.size - 1) &&
                               valid_direct_call_span?(node.span, name_span.not_nil!, children,
                                 allow_trailing_comma: false, require_adjacent_opening: true)
      valid_implicit_arguments = ordinary_call_form && valid_named && form.implicit_arguments? && !children.empty? &&
                                 valid_explicit_block_argument_slot &&
                                 node.span.start_byte == name_span.not_nil!.start_byte &&
                                 @call_block_source_shape_validator.valid_implicit_arguments_layout?(
                                   node.span, name_span, children
                                 )
      valid_nominal_property = ordinary_call_form && name == "property" && valid_named && form.nominal_property? &&
                               node.span.start_byte == name_span.not_nil!.start_byte &&
                               valid_nominal_property_layout?(node.span, name_span.not_nil!, children)
      valid_receiver = ordinary_call_form && valid_named && form.receiver? && children.size == 1 &&
                       node.span.start_byte == children.first.span.start_byte && node.span.end_byte == name_span.not_nil!.end_byte &&
                       valid_receiver_call_layout?(node, children, name, name_span.not_nil!)
      valid_receiver_parenthesized = ordinary_call_form && valid_named && form.receiver_parenthesized? && children.size >= 1 &&
                                     valid_explicit_block_argument_slot &&
                                     node.span.start_byte == children.first.span.start_byte &&
                                     valid_receiver_call_layout?(node, children, name, name_span.not_nil!) &&
                                     valid_direct_call_tail?(node.span, name_span.not_nil!, children[1..],
                                       allow_trailing_comma: !has_block_argument)
      valid_receiver_parenthesized_shorthand = ordinary_call_form && valid_named && form.receiver_parenthesized_shorthand? &&
                                               children.size == 2 && children.last.kind.shorthand_block? &&
                                               node.span.start_byte == children.first.span.start_byte &&
                                               valid_receiver_name_layout?(children.first.span, name_span.not_nil!) &&
                                               valid_direct_call_tail?(node.span, name_span.not_nil!, [children.last], allow_trailing_comma: false)
      valid_receiver_parenthesized_shorthand_with_arguments = ordinary_call_form && valid_named && form.receiver_parenthesized_shorthand_with_arguments? &&
                                                              children.size >= 3 && children.last.kind.shorthand_block? &&
                                                              node.span.start_byte == children.first.span.start_byte &&
                                                              valid_receiver_name_layout?(children.first.span, name_span.not_nil!) &&
                                                              valid_shorthand_call_argument_prefix?(children, 1, children.size - 1) &&
                                                              valid_direct_call_tail?(node.span, name_span.not_nil!, children[1..], allow_trailing_comma: false)
      valid_receiver_command_arguments = if ordinary_call_form && valid_named && form.receiver_command_arguments? &&
                                            valid_explicit_block_argument_slot
                                           if roles = node.receiver_argument_children
                                             receiver_ref, argument_refs = roles
                                             receiver = receiver_ref.try { |ref| endpoint_node_for(ref) }
                                             arguments = argument_refs.compact_map { |ref| endpoint_node_for(ref) }
                                             role_children = receiver.try { |candidate| [candidate] + arguments }
                                             !!(receiver && role_children &&
                                               arguments.size == argument_refs.size && !arguments.empty? &&
                                               node.span.start_byte == receiver.span.start_byte &&
                                               valid_receiver_call_layout?(node, role_children, name, name_span.not_nil!) &&
                                               @call_block_source_shape_validator.valid_receiver_command_arguments_layout?(
                                                 node.span, receiver.span, name_span, arguments
                                               ))
                                           else
                                             false
                                           end
                                         else
                                           false
                                         end
      index_read = form.index_read? || form.index_read_safe?
      safe_index_read = form.index_read_safe?
      valid_index_read = if index_read && children.size >= 1 && ordinary_call_form
                           receiver = children[0]
                           arguments = children[1..]
                           valid_index_arguments = arguments.all? do |argument|
                             ExpressionGrammar.call_argument_wrapper_kind?(argument.kind) || assignment_value_operand?(argument)
                           end
                           marker_receiver = receiver.kind.implicit_block_receiver? && valid_implicit_block_receiver?(receiver)
                           name == (safe_index_read ? "[]?" : "[]") &&
                             name_span && name_span.start_byte == name_span.end_byte &&
                             (postfix_receiver_operand?(receiver) || marker_receiver) && valid_index_arguments &&
                             (marker_receiver || receiver.span.start_byte < receiver.span.end_byte) &&
                             @layout.valid_index_read_layout?(receiver, arguments, name_span, node.span, safe_index_read, @nodes)
                         else
                           false
                         end
      valid_index_write = if form.index_write? && children.size == 3 && ordinary_call_form
                            receiver = children[0]
                            index = children[1]
                            value = children[2]
                            name == "[]=" && name_span && name_span.start_byte == name_span.end_byte &&
                              node.integer_literal.nil? && postfix_receiver_operand?(receiver) &&
                              (ExpressionGrammar.call_argument_wrapper_kind?(index.kind) || assignment_value_operand?(index)) && assignment_value_operand?(value) &&
                              @layout.valid_index_write_layout?(receiver.span, index.span, name_span, node.span, value.span, index, @nodes)
                          else
                            false
                          end
      valid_property_write = if form.property_write? && children.size == 2
                               receiver = children[0]
                               value = children[1]
                               postfix_receiver_operand?(receiver) && assignment_value_operand?(value) &&
                                 @property_write_source_layout_validator.valid?(node, receiver, value)
                             else
                               false
                             end
      unless valid_binary || valid_wrapping_add || valid_wrapping_minus || valid_wrapping_star || valid_bitwise || valid_shift || valid_floor_division || valid_unary || valid_implicit || valid_direct || valid_direct_shorthand || valid_implicit_arguments || valid_nominal_property || valid_receiver || valid_receiver_parenthesized || valid_receiver_parenthesized_shorthand || valid_receiver_parenthesized_shorthand_with_arguments || valid_receiver_command_arguments || valid_index_read || valid_index_write || valid_property_write
        raise ArgumentError.new("Call form or arity does not match the bounded grammar")
      end
    end

    private def valid_wrapping_add_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      valid_wrapping_binary_call?(node, children, "&+")
    end

    private def valid_wrapping_minus_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      valid_wrapping_binary_call?(node, children, "&-")
    end

    private def valid_wrapping_binary_call?(node : SyntaxNode, children : Array(SyntaxNode), operator : String) : Bool
      return false unless node.name == operator && node.call_form == CallForm::Operator && children.size == 2
      return false unless node.value.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          node.receiver_argument_children.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
                          node.visibility.nil? && node.end_span.nil?

      left, right = children
      left_end = @layout.expression_consumed_end(left, @nodes)
      name_span = node.name_span
      return false unless left_end && name_span
      return false unless left.span.start_byte < left.span.end_byte && right.span.start_byte < right.span.end_byte &&
                          node.span.start_byte == left.span.start_byte && node.span.end_byte == right.span.end_byte

      name_span.validate_for!(@revision)
      return false unless name_span.end_byte == name_span.start_byte + operator.bytesize.to_i64 &&
                          name_span.start_byte >= left_end && name_span.end_byte <= right.span.start_byte &&
                          @layout.operator_token_at?(name_span.start_byte, name_span.end_byte, operator)
      return false unless @layout.skip_horizontal_only(left_end, name_span.start_byte) == name_span.start_byte &&
                          @layout.skip_complete_syntax_trivia(name_span.end_byte, right.span.start_byte) == right.span.start_byte

      valid_operator_token_boundary?(operator, name_span)
    end

    private def valid_bitwise_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      operator = node.name
      return false unless operator && operator.in?("&", "|", "^") && node.call_form == CallForm::Operator && children.size == 2
      return false unless node.value.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      name_span = node.name_span
      return false unless name_span
      left, right = children
      left_end = @layout.expression_consumed_end(left, @nodes)
      return false unless left_end && node.span.start_byte == left.span.start_byte && node.span.end_byte == right.span.end_byte

      name_span.validate_for!(@revision)
      operator_start = @layout.skip_horizontal_only(left_end, name_span.start_byte)
      operator_start == name_span.start_byte &&
        @layout.span_matches?(name_span, operator) &&
        name_span.end_byte <= right.span.start_byte &&
        valid_operator_token_boundary?(operator, name_span) &&
        valid_logical_layout?(operator, left, right)
    end

    private def valid_shift_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      operator = node.name
      name_span = node.name_span
      return false unless operator && operator.in?("<<", ">>") && node.call_form == CallForm::Operator && children.size == 2 && name_span
      return false unless node.value.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      left_node = children[0]
      left = left_node.span
      right = children[1].span
      left_end = @layout.expression_consumed_end(left_node, @nodes)
      return false unless left_end
      return false unless left.start_byte < left.end_byte && right.start_byte < right.end_byte &&
                          node.span.start_byte == left.start_byte && node.span.end_byte == right.end_byte

      name_span.validate_for!(@revision)
      return false unless name_span.end_byte == name_span.start_byte + operator.bytesize.to_i64 &&
                          name_span.start_byte >= left_end && name_span.end_byte <= right.start_byte &&
                          @layout.span_matches?(name_span, operator)
      return false unless @layout.skip_horizontal_only(left_end, name_span.start_byte) == name_span.start_byte &&
                          @layout.skip_complete_syntax_trivia(name_span.end_byte, right.start_byte) == right.start_byte

      # A forged two-byte name span must not hide a longer or compound token.
      valid_operator_token_boundary?(operator, name_span)
    end

    private def valid_operator_token_boundary?(operator : String, span : SourceSpan) : Bool
      before = span.start_byte > 0 ? @revision.byte_at(span.start_byte - 1) : nil
      after = span.end_byte < @revision.byte_size ? @revision.byte_at(span.end_byte) : nil
      case operator
      when "|"
        (before.nil? || before.not_nil! != '|'.ord.to_u8) && (after.nil? || !after.not_nil!.in?('|'.ord.to_u8, '='.ord.to_u8))
      when "^"
        (before.nil? || before.not_nil! != '^'.ord.to_u8) && (after.nil? || !after.not_nil!.in?('^'.ord.to_u8, '='.ord.to_u8))
      when "&"
        (before.nil? || before.not_nil! != '&'.ord.to_u8) &&
          (after.nil? || !after.not_nil!.in?('&'.ord.to_u8, '='.ord.to_u8, '.'.ord.to_u8, '+'.ord.to_u8, '-'.ord.to_u8, '*'.ord.to_u8))
      when "&+"
        (before.nil? || before.not_nil! != '&'.ord.to_u8) && (after.nil? || after.not_nil! != '='.ord.to_u8)
      when "&-"
        (before.nil? || before.not_nil! != '&'.ord.to_u8) &&
          (after.nil? || !after.not_nil!.in?('='.ord.to_u8, '>'.ord.to_u8))
      when "&*"
        (before.nil? || before.not_nil! != '&'.ord.to_u8) &&
          (after.nil? || !after.not_nil!.in?('='.ord.to_u8, '*'.ord.to_u8))
      when "<<"
        (before.nil? || before.not_nil! != '<'.ord.to_u8) && (after.nil? || !after.not_nil!.in?('<'.ord.to_u8, '='.ord.to_u8, '-'.ord.to_u8))
      when ">>"
        (before.nil? || before.not_nil! != '>'.ord.to_u8) && (after.nil? || !after.not_nil!.in?('>'.ord.to_u8, '='.ord.to_u8))
      else
        false
      end
    end

    private def valid_floor_division_call?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      name_span = node.name_span
      return false unless node.name == "//" && node.call_form == CallForm::Operator && children.size == 2 && name_span
      return false unless node.value.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      left_node = children[0]
      left = left_node.span
      right = children[1].span
      left_end = @layout.expression_consumed_end(left_node, @nodes)
      return false unless left_end
      name_span.validate_for!(@revision)
      return false unless name_span.end_byte == name_span.start_byte + 2 &&
                          @layout.span_matches?(name_span, "//") &&
                          name_span.start_byte >= left_end && name_span.end_byte <= right.start_byte
      return false unless @layout.operator_token_at?(name_span.start_byte, name_span.end_byte, "//")
      return false unless @layout.skip_horizontal_only(left_end, name_span.start_byte) == name_span.start_byte &&
                          @layout.skip_complete_syntax_trivia(name_span.end_byte, right.start_byte) == right.start_byte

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
        previous_end = @layout.expression_consumed_end(previous, @nodes)
        return false unless previous_end && @layout.complete_statement_separator_gap?(previous_end, current.span.start_byte)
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
      operator_name = ContextualNameGrammar.when_receiver_operator_spelling?(name)
      valid_name_source = if operator_name
                            @layout.operator_token_at?(name_span.start_byte, name_span.end_byte, name)
                          else
                            @layout.valid_method_selector_spelling?(name)
                          end
      return false unless receiver && receiver.kind.when_implicit_receiver? &&
                          !name.in?("as", "as?", "is_a?", "responds_to?", "nil?") &&
                          valid_name_source &&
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
      unless children.size == 2 && call && block &&
             @call_block_source_shape_validator.valid_wrapper?(node, call, block)
        raise ArgumentError.new("CallWithBlock requires one source-owned Call and Block with exact delimiter spans and no metadata")
      end
    end

    private def validate_call_block_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless @call_block_source_shape_validator.valid_block?(node)
        raise ArgumentError.new("Block requires ordered body statements and exact source-owned delimiter spans")
      end
    end

    private def valid_operator_span?(operator : String, name_span : SourceSpan?, left : SyntaxNode, right : SyntaxNode) : Bool
      return true unless name_span
      left_end = @layout.expression_consumed_end(left, @nodes)
      return false unless left_end
      operator_start = @layout.skip_syntax_trivia(left_end, right.span.start_byte)
      operator_start == name_span.start_byte && @layout.span_matches?(name_span, operator) && name_span.end_byte <= right.span.start_byte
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

    private def valid_parenthesized_expression_layout?(span : SourceSpan, child : SyntaxNode) : Bool
      child_end = @layout.expression_consumed_end(child, @nodes)
      return false unless child_end
      closing_start = span.end_byte - 1
      return false unless span.end_byte - span.start_byte >= 3 &&
                          span.start_byte < child.span.start_byte && child_end <= closing_start &&
                          @revision.byte_at(span.start_byte) == '('.ord.to_u8 &&
                          @revision.byte_at(closing_start) == ')'.ord.to_u8

      @layout.skip_complete_syntax_trivia(span.start_byte + 1, child.span.start_byte) == child.span.start_byte &&
        @layout.skip_complete_syntax_trivia(child_end, closing_start) == closing_start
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
      require_adjacent_opening : Bool = false,
    ) : Bool
      return false unless span.start_byte == name_span.start_byte && name_span.end_byte <= span.end_byte - 2
      return false unless @revision.byte_at(span.end_byte - 1) == ')'.ord.to_u8

      opening = if require_adjacent_opening
                  name_span.end_byte
                else
                  cursor = name_span.end_byte
                  found = nil.as(Int64?)
                  while cursor < span.end_byte - 1
                    next_nontrivia = @layout.skip_syntax_trivia(cursor, span.end_byte - 1)
                    return false unless next_nontrivia
                    cursor = next_nontrivia
                    if cursor < span.end_byte - 1 && @revision.byte_at(cursor) == '('.ord.to_u8
                      found = cursor
                      break
                    else
                      return false
                    end
                  end
                  found
                end
      return false unless opening && opening < span.end_byte - 1 && @revision.byte_at(opening) == '('.ord.to_u8
      open_byte = opening.not_nil!
      close_byte = span.end_byte - 1
      cursor = open_byte + 1
      if children.empty?
        return @layout.skip_complete_syntax_trivia(cursor, close_byte) == close_byte
      end

      children.each_with_index do |child, index|
        next_cursor = @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte)
        return false unless next_cursor == child.span.start_byte && child.span.start_byte < child.span.end_byte && child.span.end_byte <= close_byte
        child_end = @layout.expression_consumed_end(child, @nodes)
        return false unless child_end && child.span.end_byte <= child_end && child_end <= close_byte
        cursor = child_end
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
        return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) || kind.named_argument? || ExpressionGrammar.call_argument_wrapper_kind?(kind)
        index += 1
      end
      true
    end

    private def valid_binary_call_layout?(operator : String, left : SyntaxNode, right : SyntaxNode) : Bool
      left_end = @layout.expression_consumed_end(left, @nodes)
      return false unless left_end
      operator_start = @layout.skip_horizontal_only(left_end, right.span.start_byte)
      return false unless operator_start
      operator_end = operator_start + operator.bytesize.to_i64
      return false unless operator_end <= right.span.start_byte
      return false unless @layout.operator_token_at?(operator_start, operator_end, operator)

      # Percent literal openers have priority over modulo in Pin even when the
      # shared lexical inventory classifies the leading percent as an operator.
      return false if operator == "%" && PercentLiteralSourceShape.candidate?(@revision.bytes, operator_start.to_i32)

      right_start = if operator.in?("+", "-", "==", "!=", "===", "<", "<=", ">", ">=", "*", "/", "%")
                      @layout.skip_complete_syntax_trivia(operator_end, right.span.start_byte)
                    else
                      @layout.skip_horizontal_only(operator_end, right.span.start_byte)
                    end
      right_start == right.span.start_byte
    end

    private def valid_logical_layout?(operator : String, left : SyntaxNode, right : SyntaxNode, *, word : String? = nil) : Bool
      left_end = @layout.expression_consumed_end(left, @nodes)
      return false unless left_end && left_end <= right.span.start_byte
      operator_start = @layout.skip_horizontal_only(left_end, right.span.start_byte)
      return false unless operator_start
      unless @layout.span_matches_at?(operator_start, operator)
        return !!(word && @layout.logical_word_start(word, left_end, right.span.start_byte))
      end

      operator_end = operator_start + operator.bytesize
      @layout.skip_complete_syntax_trivia(operator_end, right.span.start_byte) == right.span.start_byte
    end

    private def and_expression_operand?(node : SyntaxNode) : Bool
      node.kind.control_transfer? || node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::Var, SyntaxNodeKind::Path, SyntaxNodeKind::Call, SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::If, SyntaxNodeKind::While, SyntaxNodeKind::Until,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::Require, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Unless, SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary, SyntaxNodeKind::Not,
        SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::NonemptyArrayLiteral, SyntaxNodeKind::NonemptyHashLiteral,
        SyntaxNodeKind::TypedHashLiteral,
        SyntaxNodeKind::CustomCollectionLiteral,
        SyntaxNodeKind::MacroExpression, SyntaxNodeKind::MacroOutputExpression,
        SyntaxNodeKind::GenericApplication, SyntaxNodeKind::TypedLocalDeclaration,
        SyntaxNodeKind::Yield, SyntaxNodeKind::Membership, SyntaxNodeKind::RespondsToPredicate) || call_block_expression?(node)
    end

    private def postfix_receiver_operand?(node : SyntaxNode) : Bool
      return true if node.kind.try_propagation? && @layout.experimental_adamas? &&
                     @revision.byte_at(node.span.end_byte - 1) == '?'.ord.to_u8
      assignment_value_operand?(node) && !node.kind.array_literal?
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

    # Assignment RHS slots admit the shared ordinary-expression family and the
    # legacy bounded operands; receiver and operator roles stay narrower.
    private def assignment_value_operand?(node : SyntaxNode) : Bool
      ExpressionGrammar.ordinary_expression_kind?(node.kind) || and_expression_operand?(node)
    end

    # Source-authenticated CallWithBlock is an ordinary expression operand.
    # The owner validator separately derives any narrower method/proc
    # projection masks without restricting common syntax ancestry.
    private def call_block_expression?(node : SyntaxNode) : Bool
      return false unless node.kind.call_with_block? && node.children.size == 2
      call = endpoint_node_for(node.children.first)
      block = endpoint_node_for(node.children.last)
      if call && block
        @call_block_source_shape_validator.valid_wrapper?(node, call, block)
      else
        false
      end
    end
  end
end
