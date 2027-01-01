module AdamasV2
  # Keeps nominal member dispatch and visibility ownership separate from the
  # declaration headers and from ParserRun's legacy expression grammar.
  private class NominalMemberParser
    ACCESSORS = %w(getter getter? getter! setter class_getter class_getter? class_getter! class_setter
      class_property class_property? class_property! property? property!)

    @session : ParseSession
    @expressions : ExpressionParser
    @macro_declarations : MacroDeclarationParser
    @postfix_controls : PostfixControlParser
    @type_aliases : TypeAliasParser
    @methods : MethodParser
    @properties : PropertyMemberParser
    @constants : ConstantMemberParser
    @includes : IncludeParser

    def initialize(@session : ParseSession, proc_body_statements : StatementContinuation)
      @expressions = ExpressionParser.new(@session, proc_body_statements)
      macro_templates = MacroTemplateParser.new(@session, @expressions, proc_body_statements)
      @expressions.macro_template_control_parser = ->(opening : ParseToken, context : StatementContext, expression_context : ExpressionParseContext) do
        macro_templates.parse_standalone_control(opening, context, expression_context)
      end
      @macro_declarations = MacroDeclarationParser.new(@session, @expressions, macro_templates)
      @postfix_controls = PostfixControlParser.new(@session)
      @type_aliases = TypeAliasParser.new(@session, @expressions)
      @methods = MethodParser.new(@session, @expressions)
      @properties = PropertyMemberParser.new(@session, proc_body_statements)
      @constants = ConstantMemberParser.new(@session, proc_body_statements)
      @includes = IncludeParser.new(@session, @expressions)
    end

    def parse_statement(
      token : ParseToken,
      statements : StatementContinuation,
      owner_kind : NominalBodyOwnerKind,
    ) : NodeRef
      if token.kind.keyword? && token.value == "alias"
        return parse_type_alias(token, StatementContext::NominalBody)
      end

      if token.kind.keyword? && token.value == "macro"
        return @macro_declarations.parse(token, StatementContext::NominalBody)
      end

      if token.kind.keyword? && token.value.in?("include", "extend")
        return parse_nominal_mixin(token)
      end

      if token.kind.keyword? && token.value == "def"
        return @methods.parse_definition(token, statements, StatementContext::NominalBody,
          concrete_class_instance: owner_kind.class?)
      end

      if (token.kind.identifier? || ContextualNameGrammar.ordinary_local_keyword?(token.kind, token.value)) &&
         @expressions.compound_assignment_operator_after(token)
        @session.unsupported(token.span, "local OpAssign is outside the ordinary local-statement slice")
      end

      if ContextualNameGrammar.local_assignment_target?(token.kind, token.value) && plain_assignment_ahead?
        return parse_nominal_plain_assignment(token)
      end

      if token.kind.identifier? && token.value.in?("property", "getter")
        if parenthesized_call_ahead? || !declaration_identifier_ahead?
          return parse_ordinary_expression_statement(statements)
        end
      end

      if @properties.handles?(token)
        return @properties.parse(token)
      end

      if @constants.handles?(token)
        return @constants.parse(token)
      end

      if token.kind.keyword? && token.value.in?("private", "protected")
        return parse_visibility_modifier(token, statements, statements, StatementContext::NominalBody)
      end

      if token.kind.instance_variable?
        return parse_nominal_plain_assignment(token) if plain_assignment_ahead?
        return parse_instance_variable_declaration(token)
      end

      if token.kind.class_variable?
        return parse_class_variable_assignment(token)
      end

      if token.kind.identifier? && token.value == "getter" && single_typed_getter_ahead?
        return parse_getter(token)
      end

      if token.kind.keyword? && token.value.in?("if", "unless", "while", "return", "break", "next")
        @session.unsupported(token.span, "nominal control-flow statements are outside the ordinary local-statement slice")
      end

      parse_ordinary_expression_statement(statements)
    end

    def parse_method_definition(token : ParseToken, statements : StatementContinuation) : NodeRef
      @methods.parse_definition(token, statements, StatementContext::NominalBody)
    end

    def parse_abstract_method_definition(
      abstract_keyword : ParseToken,
      token : ParseToken,
      context : StatementContext,
      visibility_wrapped : Bool = false,
    ) : NodeRef
      @methods.parse_abstract_definition(abstract_keyword, token, context, visibility_wrapped)
    end

    private def plain_assignment_ahead? : Bool
      following = @session.peek_after_ignored(1).as?(ParseToken)
      following.try(&.kind.assign?) == true
    end

    private def declaration_identifier_ahead? : Bool
      following = @session.peek_after_ignored(1).as?(ParseToken)
      following ? accessor_name?(following) && !accessor_label_ahead? : false
    end

    # `property name: value` passes a named argument; a declared name is
    # separated from the colon before its type.
    private def accessor_label_ahead? : Bool
      @session.with_scan_decision(LexScanDecision::DelimitedListIndex) do
        name = visibility_expression_token_offset(1)
        next false unless name

        @session.raw_item_at(name + 1).as?(ParseToken).try(&.kind.colon?) == true
      end
    end

    private def accessor_name?(token : ParseToken) : Bool
      token.kind.identifier? || ContextualNameGrammar.command_argument_keyword?(token.kind, token.value)
    end

    # `getter name : Type` has its own shape. A default value, a second name
    # or a block makes the line an ordinary accessor command.
    private def single_typed_getter_ahead? : Bool
      # The type of a declaration is scanned here only for its end, so the
      # delimiters of types, defaults and blocks are all tokens.
      @session.with_scan_decision(LexScanDecision::DelimitedListIndex) do
        @session.with_brace_call_block_tokens do
          name = visibility_expression_token_offset(1)
          colon = visibility_expression_token_offset(name + 1) if name
          # `getter name: value` passes a named argument.
          next false unless name && colon && colon > name + 1

          @session.raw_item_at(colon).as?(ParseToken).try(&.kind.colon?) == true && type_ends_statement?(colon)
        end
      end
    end

    private def type_ends_statement?(offset : Int32) : Bool
      depth = 0
      type_expected = true
      loop do
        offset += 1
        item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          return true if depth == 0 && !type_expected && trivia.kind.newline?
          next
        end
        return true unless following = item.as?(ParseToken)

        case following.kind
        when .left_paren?, .left_bracket?
          depth += 1
        when .left_brace?
          return false if depth == 0 && !type_expected
          depth += 1
        when .right_paren?, .right_bracket?, .right_brace?
          depth -= 1
          return true if depth < 0
        else
          if depth == 0
            return false if following.kind.assign? || following.kind.keyword? && following.value == "do"
            return true if following.kind.semicolon?
            # `getter x : A, B -> C` is one Proc type.
            return false if following.kind.comma? && second_accessor_after?(offset)
          end
        end
        type_expected = following.kind.in?(LexTokenKind::Pipe, LexTokenKind::ProcArrow, LexTokenKind::Comma)
      end
    end

    private def second_accessor_after?(comma_offset : Int32) : Bool
      offset = comma_offset
      loop do
        offset += 1
        item = @session.raw_item_at(offset)
        next if item.is_a?(ParseTrivia)
        following = item.as?(ParseToken)
        return !!(following && (following.kind.identifier? || following.kind.keyword?))
      end
    end

    private def parenthesized_call_ahead? : Bool
      following = @session.peek_after_ignored(1).as?(ParseToken)
      following.try(&.kind.left_paren?) == true
    end

    private def parse_nominal_plain_assignment(target : ParseToken) : NodeRef
      @expressions.parse_plain_assignment(target, StatementContext::NominalBody) do |_assignment_target, _assignment, rhs_context|
        @expressions.parse(rhs_context)
      end
    end

    private def parse_ordinary_expression_statement(statements : StatementContinuation) : NodeRef
      expression = @expressions.parse_statement(
        StatementContext::NominalBody,
        statements,
        allow_specialized_assignments: false,
        allow_call_block: false
      )
      if @session.node_for(expression).kind.typed_local_declaration?
        expression = @postfix_controls.parse(
          expression,
          StatementContext::NominalBody,
          ->(condition_context : StatementContext) do
            @expressions.parse_condition_with_call_block(condition_context, statements, false)
          end
        )
      end
      ensure_admitted_nominal_expression!(expression, allow_root_proc_literal: true)
      expression
    end

    private def ensure_admitted_nominal_expression!(
      root : NodeRef,
      allow_root_proc_literal : Bool = false,
    ) : Nil
      root_node = @session.node_for(root)
      if allow_root_proc_literal && root_node.kind.proc_literal?
        return
      end

      pending = accessor_command?(root_node) ? accessor_arguments_without_defaults(root_node) : [root]
      until pending.empty?
        node = @session.node_for(pending.pop)
        # Annotation applications and complete template controls have their
        # own bounded grammars and source checks. Their children are validated
        # there, not reclassified as ordinary nominal expression nodes.
        if node.kind.annotation? || node.kind.in?(
             SyntaxNodeKind::MacroTemplateBegin,
             SyntaxNodeKind::MacroTemplateIf,
             SyntaxNodeKind::MacroTemplateUnless
           )
          next
        end

        if node.kind.typed_local_declaration?
          unless node.children.size.in?(2, 3)
            @session.unsupported(node.span, "nominal typed-local declaration has an invalid shape")
          end
          if initializer = node.children[2]?
            pending << initializer
          end
          next
        end

        if nominal_typed_local_postfix_control?(node)
          pending << node.children[0]
          pending << node.children[1]
          next
        end

        accepted = if node.kind.call?
                     node.call_form.try do |form|
                       form.in?(
                         CallForm::Implicit,
                         CallForm::ImplicitArguments,
                         CallForm::ParenthesizedDirect,
                         CallForm::ReceiverParenthesized,
                         CallForm::Operator
                       )
                     end == true
                   elsif node.kind.path?
                     !node.path_is_absolute
                   else
                     node.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable,
                       SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral,
                       SyntaxNodeKind::NilLiteral, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral,
                       SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::NamedArgument,
                       SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::ImplicitBlockReceiver,
                       SyntaxNodeKind::AnnotationDef,
                       SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::Not)
                   end
        unless accepted
          @session.unsupported(node.span, "nominal expression form is outside the ordinary local-statement slice")
        end
        pending.concat(node.children) unless node.kind.path?
      end
    end

    # `getter a = 1, b : Int32 = 2`: each argument names an accessor, and its
    # value is an ordinary assignment operand.
    private def accessor_command?(node : SyntaxNode) : Bool
      node.kind.call? && node.call_form.try(&.implicit_arguments?) == true && ACCESSORS.includes?(node.name)
    end

    private def accessor_arguments_without_defaults(call : SyntaxNode) : Array(NodeRef)
      call.children.reject do |argument|
        @session.node_for(argument).kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::TypedLocalDeclaration)
      end
    end

    private def nominal_typed_local_postfix_control?(node : SyntaxNode) : Bool
      return false unless (node.kind.if? || node.kind.unless?) && node.end_span.nil? && node.children.size == 3

      children = node.children.map { |child| @session.node_for(child) }
      body = children[1]
      empty_else = children[2]
      SyntaxNodeExpressionValidator.postfix_control_node?(node, children) &&
        body.kind.typed_local_declaration? &&
        empty_else.kind.nop? && empty_else.children.empty? &&
        empty_else.span.start_byte == children[0].span.end_byte &&
        empty_else.span.end_byte == children[0].span.end_byte
    end

    def parse_visibility_modifier(
      keyword : ParseToken,
      statements : StatementContinuation,
      receiver_statements : StatementContinuation,
      context : StatementContext,
    ) : NodeRef
      next_member = @session.peek_after_ignored(1).as?(ParseToken)
      if next_member && @constants.handles?(next_member)
        return @constants.parse_visibility_modifier(keyword)
      end

      visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
      @session.consume_item
      @session.skip_horizontal_and_comments
      declaration = @session.current_token
      if declaration && declaration.kind.keyword? && declaration.value == "alias"
        unless context.top_level? || context.nominal_body?
          @session.unsupported(keyword.span, "visible type aliases are supported only at the root or in nominal bodies")
        end
        alias_node = parse_type_alias(declaration, context)
        return @session.append(
          SyntaxNodeKind::VisibilityModifier,
          @session.source_span(keyword.span.start_byte, @session.span_for(alias_node).end_byte),
          children: [alias_node],
          visibility: visibility
        )
      end
      if declaration && context.nominal_body? && @properties.handles?(declaration) &&
         !parenthesized_call_ahead? && (declaration_identifier_ahead? || @properties.zero_argument_command_ahead?)
        property = @properties.parse(declaration)
        return @session.append(
          SyntaxNodeKind::VisibilityModifier,
          @session.source_span(keyword.span.start_byte, @session.span_for(property).end_byte),
          children: [property],
          visibility: visibility
        )
      end
      if declaration && declaration.kind.keyword? && declaration.value == "macro"
        macro_definition = @macro_declarations.parse(declaration, context)
        return @session.append(
          SyntaxNodeKind::VisibilityModifier,
          @session.source_span(keyword.span.start_byte, @session.span_for(macro_definition).end_byte),
          children: [macro_definition],
          visibility: visibility
        )
      end
      unless declaration && declaration.kind.keyword? && declaration.value == "def"
        return parse_visibility_expression_after_prefix(keyword, visibility, statements, context)
      end
      if receiver = receiver_after_line_break(declaration)
        @session.unsupported(receiver.span, "a visible receiver method requires 'self' on the line of its 'def'")
      end
      receiver_header = visibility_self_receiver_header?(declaration)
      selected_statements = receiver_header ? receiver_statements : statements
      method = if receiver_header
                 @methods.parse_definition(declaration, selected_statements, context, visibility_wrapped: true)
               else
                 @methods.parse_definition(
                   declaration,
                   visibility_method_body_statements(selected_statements),
                   context,
                   visibility_wrapped: true
                 )
               end
      @session.append(
        SyntaxNodeKind::VisibilityModifier,
        @session.source_span(keyword.span.start_byte, @session.span_for(method).end_byte),
        children: [method],
        visibility: visibility
      )
    end

    private def parse_visibility_expression_after_prefix(
      keyword : ParseToken,
      visibility : DeclarationVisibility,
      statements : StatementContinuation,
      context : StatementContext,
    ) : NodeRef
      expression = if typed_visibility_getter_ahead? && single_typed_getter_ahead?
                     getter = @session.current_token.not_nil!
                     parse_getter(getter, context)
                   else
                     @expressions.parse(context)
                   end
      expression_span = @session.span_for(expression)
      wrapper = @session.append(
        SyntaxNodeKind::VisibilityModifier,
        @session.source_span(keyword.span.start_byte, expression_span.end_byte),
        children: [expression],
        visibility: visibility
      )
      @postfix_controls.parse(
        wrapper,
        context,
        ->(condition_context : StatementContext) do
          @expressions.parse_condition_with_call_block(condition_context, statements, false)
        end
      )
    end

    private def typed_visibility_getter_ahead? : Bool
      getter = @session.current_token
      return false unless getter && getter.kind.identifier? && getter.value == "getter"

      @session.with_scan_decision(LexScanDecision::TypeColon) do
        offset = visibility_expression_token_offset(1)
        next false unless offset
        name = @session.raw_item_at(offset).as?(ParseToken)
        next false unless name && accessor_name?(name)

        colon_offset = visibility_expression_token_offset(offset + 1)
        colon_offset ? @session.raw_item_at(colon_offset).as?(ParseToken).try(&.kind.colon?) == true : false
      end
    end

    private def visibility_expression_token_offset(start_offset : Int32) : Int32?
      offset = start_offset
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.comment?
            offset += 1
            next
          end
        end
        return offset
      end
      nil
    end

    private def visibility_method_body_statements(statements : StatementContinuation) : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) do
        visibility_slot = if slot.direct_method_body?
                            StatementSlot::DirectVisibilityMethodBody
                          else
                            StatementSlot::Disabled
                          end
        statements.call(context, visibility_slot)
      end
    end

    # The wrapper of a receiver method authenticates a horizontal gap after
    # `def`, while an ordinary method header may continue on the next line.
    private def receiver_after_line_break(declaration : ParseToken) : ParseToken?
      first = @session.raw_item_at(0).as?(ParseToken)
      return nil unless first && first.same_occurrence?(declaration)

      offset = 1
      line_break = false
      while trivia = @session.raw_item_at(offset).as?(ParseTrivia)
        line_break ||= trivia.kind.newline?
        offset += 1
      end
      return nil unless line_break

      receiver = @session.raw_item_at(offset).as?(ParseToken)
      receiver if receiver && receiver.kind.keyword? && receiver.value == "self"
    end

    private def visibility_self_receiver_header?(declaration : ParseToken) : Bool
      first = @session.raw_item_at(0).as?(ParseToken)
      return false unless first && first.same_occurrence?(declaration) && first.kind.keyword? && first.value == "def"

      receiver_event = next_visibility_header_token(1)
      return false unless receiver_event
      self_token, offset = receiver_event
      return false unless self_token && self_token.kind.keyword? && self_token.value == "self"

      dot_event = next_visibility_header_token(offset)
      return false unless dot_event
      dot, _ = dot_event
      dot.kind.dot?
    end

    private def next_visibility_header_token(offset : Int32) : {ParseToken, Int32}?
      loop do
        item = @session.raw_item_at(offset)
        return nil unless item

        if trivia = item.as?(ParseTrivia)
          return nil if trivia.kind.newline?
          offset += 1
        elsif token = item.as?(ParseToken)
          return {token, offset + 1}
        else
          return nil
        end
      end
    end

    def parse_type_alias(keyword : ParseToken, context : StatementContext = StatementContext::TopLevel) : NodeRef
      @type_aliases.parse(keyword, context)
    end

    private def parse_nominal_mixin(keyword : ParseToken) : NodeRef
      @includes.parse(keyword, StatementContext::NominalBody)
    end

    private def parse_instance_variable_declaration(variable : ParseToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        colon = @session.current_token
        unless colon && colon.kind.colon?
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "typed instance-variable declaration requires ':'")
        end
        @session.consume_item
        @session.reject_compact_crystal_type_symbol!(colon, "an instance variable type")
      end
      path = @expressions.parse_type("instance-variable", StatementContext::NominalBody)
      target = @session.append(SyntaxNodeKind::InstanceVariable, variable.span, name: variable.value)
      initializer = if assignment = @session.current_token
                      if assignment.kind.assign?
                        @session.consume_item
                        skip_instance_variable_initializer_trivia
                        item = @session.expression_start_item(StatementContext::NominalBody)
                        if item.nil? || (token = item.as?(ParseToken)) && token.kind.keyword? && token.value == "end"
                          @session.reject(assignment.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
                        end
                        @expressions.parse(StatementContext::NominalBody)
                      end
                    end
      children = [target, path]
      if value = initializer
        children << value
      end
      end_byte = initializer ? @session.span_for(initializer).end_byte : @session.span_for(path).end_byte
      @session.append(
        SyntaxNodeKind::TypeDeclaration,
        @session.source_span(variable.span.start_byte, end_byte),
        children: children
      )
    end

    private def skip_instance_variable_initializer_trivia : Nil
      loop do
        @session.skip_horizontal_and_comments
        trivia = @session.raw_item_at(0).as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.advance_raw(1)
      end
    end

    private def parse_class_variable_assignment(variable : ParseToken) : NodeRef
      @expressions.validated_class_variable_name(variable)
      following = @session.peek_after_ignored(1).as?(ParseToken)
      compound_operator = @expressions.compound_assignment_operator_after(variable)
      unless following && (following.kind.assign? || compound_operator != nil)
        if following && following.kind.colon?
          @session.unsupported(following.span, "typed nominal class-variable members are outside the parser slice")
        end
        boundary = @session.peek_after_ignored(1)
        if boundary.nil? || boundary.is_a?(ParseTrivia) && boundary.kind.newline? ||
           boundary.is_a?(ParseToken) && (boundary.kind.semicolon? || boundary.kind.keyword? && boundary.value == "end")
          # The accepted nominal pin witness ends with a bare ClassVariable
          # expression. Admit only this leaf at a statement boundary.
          return @expressions.parse(StatementContext::NominalBody)
        end
        @session.unsupported(variable.span, "nominal ClassVariable continuations are outside the parser slice")
      end

      if operator = compound_operator
        return @expressions.parse_class_variable_op_assignment(variable, operator, StatementContext::NominalBody)
      end

      @expressions.parse_plain_assignment(variable, StatementContext::NominalBody) do |_target, assignment, rhs_context|
        skip_class_variable_initializer_trivia
        if item = @session.current_item
          if token = item.as?(ParseToken)
            if token.kind.keyword? && token.value == "end"
              @session.reject(assignment.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
            end
          end
        else
          @session.reject(assignment.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
        end

        value = @session.with_bindings(Set(String).new) do
          @expressions.parse(rhs_context)
        end
        if @session.empty_typed_hash_expression?(value)
          @session.unsupported(@session.span_for(value), "empty typed hashes are outside nominal class-variable initializer slots")
        end
        if @session.typed_array_literal_expression?(value)
          @session.unsupported(@session.span_for(value), "typed array literals are outside nominal class-variable initializer slots")
        end
        value
      end
    end

    private def skip_class_variable_initializer_trivia : Nil
      loop do
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.advance_raw(1)
      end
    end

    private def parse_getter(keyword : ParseToken, context : StatementContext = StatementContext::NominalBody) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      name = @session.current_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a getter name")
      end
      unless accessor_name?(name)
        @session.unsupported(name.span, "getter name form is outside the SourceSpan slice")
      end
      @session.consume_item
      @session.skip_horizontal_and_comments
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        colon = @session.current_token
        unless colon && colon.kind.colon?
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "typed getter requires ':'")
        end
        @session.consume_item
      end
      type = @expressions.parse_type("getter", context)
      type_span = @session.span_for(type)
      target = @session.append(SyntaxNodeKind::Var, name.span, name: name.value)
      declaration = @session.append(
        SyntaxNodeKind::TypeDeclaration,
        @session.source_span(name.span.start_byte, type_span.end_byte),
        children: [target, type]
      )
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(keyword.span.start_byte, type_span.end_byte),
        name: keyword.value,
        children: [declaration],
        call_form: CallForm::ImplicitArguments,
        name_span: keyword.span
      )
    end
  end
end
