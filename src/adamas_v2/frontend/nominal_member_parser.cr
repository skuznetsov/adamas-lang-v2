module AdamasV2
  # Keeps nominal member dispatch and visibility ownership separate from the
  # declaration headers and from ParserRun's legacy expression grammar.
  private class NominalMemberParser
    @session : ParseSession
    @expressions : ExpressionParser
    @op_assignments : OpAssignmentParser
    @methods : MethodParser
    @properties : PropertyMemberParser
    @constants : ConstantMemberParser

    def initialize(@session : ParseSession, proc_body_statements : StatementContinuation)
      @expressions = ExpressionParser.new(@session, proc_body_statements)
      @op_assignments = OpAssignmentParser.new(@session)
      @methods = MethodParser.new(@session, @expressions)
      @properties = PropertyMemberParser.new(@session, proc_body_statements)
      @constants = ConstantMemberParser.new(@session, proc_body_statements)
    end

    def parse_statement(
      token : ParseToken,
      statements : StatementContinuation,
      owner_kind : NominalBodyOwnerKind,
    ) : NodeRef
      if token.kind.keyword? && token.value == "alias"
        return parse_type_alias(token, owner_kind)
      end

      if token.kind.keyword? && token.value == "include"
        return parse_include(token)
      end

      if token.kind.keyword? && token.value == "def"
        return @methods.parse_definition(
          token,
          statements,
          allow_self_receiver: true,
          allow_self_parameter: true,
          parameter_type_position: TypeParsePosition::NominalMethodParameter,
          instance_variable_parameter_type_position: TypeParsePosition::NominalInstanceVariableParameter,
          result_type_position: TypeParsePosition::NominalMethodResult,
          receiver_parameter_type_position: TypeParsePosition::ReceiverMethodParameter,
          receiver_result_type_position: TypeParsePosition::ReceiverMethodResult,
          allow_multiline_typed_header: true,
          allow_direct_self_case: true
        )
      end

      if token.kind.underscore? && local_assignment_ahead?
        @session.unsupported(token.span, "underscore assignment is outside the ordinary local-statement slice")
      end
      if token.kind.underscore?
        @session.unsupported(token.span, "underscore expressions are outside the ordinary local-statement slice")
      end

      if token.kind.identifier? && @op_assignments.operator_after_ignored(1)
        @session.unsupported(token.span, "local OpAssign is outside the ordinary local-statement slice")
      end

      if token.kind.identifier? && local_assignment_ahead?
        return parse_local_assignment(token)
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
        return parse_visibility_modifier(token, statements, statements)
      end

      if token.kind.instance_variable?
        return parse_instance_variable_declaration(token)
      end

      if token.kind.class_variable?
        return parse_class_variable_assignment(token)
      end

      if token.kind.identifier? && token.value == "getter"
        return parse_getter(token)
      end

      if token.kind.keyword? && token.value.in?("if", "unless", "while", "return", "break", "next")
        @session.unsupported(token.span, "nominal control-flow statements are outside the ordinary local-statement slice")
      end

      parse_ordinary_expression_statement(statements)
    end

    private def local_assignment_ahead? : Bool
      following = @session.peek_after_ignored(1).as?(ParseToken)
      following.try(&.kind.assign?) == true
    end

    private def declaration_identifier_ahead? : Bool
      following = @session.peek_after_ignored(1).as?(ParseToken)
      following.try(&.kind.identifier?) == true
    end

    private def parenthesized_call_ahead? : Bool
      following = @session.peek_after_ignored(1).as?(ParseToken)
      following.try(&.kind.left_paren?) == true
    end

    private def parse_local_assignment(target : ParseToken) : NodeRef
      if target.value.ends_with?('?') || target.value.ends_with?('!')
        assign = @session.peek_after_ignored(1).as?(ParseToken)
        @session.reject(assign ? assign.span : target.span, ParseIssueCode::InvalidAssignmentTarget, "suffix method names cannot be assignment targets")
      end

      @session.consume_item
      @session.skip_horizontal_and_comments
      assign = @session.current_token
      unless assign && assign.kind.assign?
        @session.reject(target.span, ParseIssueCode::UnexpectedToken, "expected '='")
      end
      @session.consume_item

      previous = @session.binding_state(target.value)
      if previous.nil?
        @session.begin_binding(target.value)
      elsif previous.initializing?
        @session.reject(target.span, ParseIssueCode::SelfInitialization, "#{target.value} is still initializing")
      end

      @session.skip_horizontal_and_comments
      if item = @session.current_item
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, "line continuation after '=' is outside the ordinary local-statement slice")
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end

      value = @expressions.parse(StatementContext::NominalBody)
      ensure_admitted_nominal_expression!(value, allow_root_path_receiver_call: true)
      @session.bind(target.value)
      target_ref = @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
      @session.append(
        SyntaxNodeKind::Assign,
        @session.source_span(target.span.start_byte, @session.span_for(value).end_byte),
        children: [target_ref, value]
      )
    end

    private def parse_ordinary_expression_statement(statements : StatementContinuation) : NodeRef
      expression = @expressions.parse_statement(
        StatementContext::NominalBody,
        statements,
        allow_specialized_assignments: false,
        allow_call_block: false
      )
      ensure_admitted_nominal_expression!(expression, allow_root_proc_literal: true)
      expression
    end

    private def ensure_admitted_nominal_expression!(
      root : NodeRef,
      allow_root_proc_literal : Bool = false,
      allow_root_path_receiver_call : Bool = false,
    ) : Nil
      root_node = @session.node_for(root)
      if allow_root_proc_literal && root_node.kind.proc_literal?
        return
      end
      if allow_root_path_receiver_call && admitted_root_path_receiver_call?(root_node)
        return
      end

      pending = [root]
      until pending.empty?
        node = @session.node_for(pending.pop)
        accepted = if node.kind.call?
                     node.call_form.try do |form|
                       form.in?(
                         CallForm::Implicit,
                         CallForm::ParenthesizedDirect,
                         CallForm::ReceiverParenthesized,
                         CallForm::Operator
                       )
                     end == true
                   elsif node.kind.path?
                     !node.path_is_absolute
                   else
                     node.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral,
                       SyntaxNodeKind::NilLiteral, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral,
                       SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::Not)
                   end
        unless accepted
          @session.unsupported(node.span, "nominal expression form is outside the ordinary local-statement slice")
        end
        pending.concat(node.children) unless node.kind.path?
      end
    end

    private def admitted_root_path_receiver_call?(node : SyntaxNode) : Bool
      return false unless node.kind.call? && node.call_form.try(&.receiver_parenthesized?) == true
      receiver_ref = node.children.first?
      return false unless receiver_ref
      receiver = @session.node_for(receiver_ref)
      receiver.kind.path? && !receiver.path_is_absolute && !receiver.children.empty?
    end

    def parse_visibility_modifier(
      keyword : ParseToken,
      statements : StatementContinuation,
      receiver_statements : StatementContinuation,
    ) : NodeRef
      next_member = @session.peek_after_ignored(1).as?(ParseToken)
      if next_member && @constants.handles?(next_member)
        return @constants.parse_visibility_modifier(keyword)
      end

      visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
      @session.consume_item
      @session.skip_horizontal_and_comments
      declaration = @session.current_token
      if declaration && @properties.handles?(declaration)
        property = @properties.parse(declaration)
        return @session.append(
          SyntaxNodeKind::VisibilityModifier,
          @session.source_span(keyword.span.start_byte, @session.span_for(property).end_byte),
          children: [property],
          visibility: visibility
        )
      end
      unless declaration && declaration.kind.keyword? && declaration.value == "def"
        @session.unsupported(keyword.span, "member visibility wrapper requires a method definition")
      end
      receiver_header = visibility_self_receiver_header?(declaration)
      selected_statements = receiver_header ? receiver_statements : statements
      method = if receiver_header
                 @methods.parse_definition(
                   declaration,
                   selected_statements,
                   allow_self_receiver: true,
                   allow_multiline_typed_header: true,
                   allow_visibility_self_case: true
                 )
               else
                 @methods.parse_definition(
                   declaration,
                   visibility_method_body_statements(selected_statements),
                   parameter_type_position: TypeParsePosition::NominalMethodParameter,
                   instance_variable_parameter_type_position: TypeParsePosition::NominalInstanceVariableParameter,
                   result_type_position: TypeParsePosition::VisibilityNominalMethodResult,
                   allow_multiline_typed_header: true
                 )
               end
      @session.append(
        SyntaxNodeKind::VisibilityModifier,
        @session.source_span(keyword.span.start_byte, @session.span_for(method).end_byte),
        children: [method],
        visibility: visibility
      )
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

    private def parse_type_alias(keyword : ParseToken, owner_kind : NominalBodyOwnerKind) : NodeRef
      unless owner_kind.module?
        @session.unsupported(keyword.span, "type aliases are supported only as direct ModuleDef members")
      end

      @session.consume_item
      @session.skip_horizontal_space
      name = @expressions.parse_path("type alias name")
      name_node = @session.node_for(name)
      unless !name_node.path_is_absolute && name_node.children.size == 1
        @session.unsupported(name_node.span, "type-alias names must be one unqualified Path segment")
      end

      @session.skip_horizontal_space
      equals = @session.current_token
      unless equals && equals.kind.assign?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "type alias requires an exact equals sign")
      end
      @session.consume_item
      @session.skip_horizontal_space
      value = @expressions.parse_type("module type-alias RHS", TypeParsePosition::ModuleAlias)
      value_node = @session.node_for(value)
      valid_value = value_node.kind.path? ||
                    value_node.kind.union_type? && value_node.children.size >= 2 &&
                    value_node.children.all? { |arm| @session.node_for(arm).kind.path? }
      unless valid_value
        @session.unsupported(value_node.span, "module type-alias RHS must be a Path or flat Path union")
      end

      @session.append(
        SyntaxNodeKind::TypeAlias,
        @session.source_span(keyword.span.start_byte, value_node.span.end_byte),
        children: [name, value]
      )
    end

    private def parse_include(keyword : ParseToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_space
      item = @session.current_item
      target_token = item.as?(ParseToken)
      unless target_token && (target_token.kind.constant? || target_token.kind.double_colon?)
        @session.unsupported(item ? item.span : @session.eof_span, "include requires one direct constant Path target")
      end

      target = @expressions.parse_path("include target")
      target_node = @session.node_for(target)
      @session.append(
        SyntaxNodeKind::Include,
        @session.source_span(keyword.span.start_byte, target_node.span.end_byte),
        children: [target]
      )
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
      end
      path = @expressions.parse_type("instance-variable", TypeParsePosition::NominalStoredField)
      target = @session.append(SyntaxNodeKind::InstanceVariable, variable.span, name: variable.value)
      @session.append(
        SyntaxNodeKind::TypeDeclaration,
        @session.source_span(variable.span.start_byte, @session.span_for(path).end_byte),
        children: [target, path]
      )
    end

    private def parse_class_variable_assignment(variable : ParseToken) : NodeRef
      name = @expressions.validated_class_variable_name(variable)
      following = @session.peek_after_ignored(1).as?(ParseToken)
      unless following && (following.kind.assign? || following.kind.in?(LexTokenKind::PlusAssign, LexTokenKind::MinusAssign, LexTokenKind::StarAssign))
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

      @session.consume_item
      assign = @session.current_token || @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected '=' after class variable")
      unless assign.kind.assign? || assign.kind.in?(LexTokenKind::PlusAssign, LexTokenKind::MinusAssign, LexTokenKind::StarAssign)
        @session.reject(assign.span, ParseIssueCode::UnexpectedToken, "expected an assignment operator after class variable")
      end

      if @op_assignments.operator_name(assign)
        target = @session.append(SyntaxNodeKind::ClassVariable, variable.span, name: name)
        return @op_assignments.parse(
          target,
          assign,
          OpAssignmentTargetPolicy::ClassVariable,
          StatementContext::NominalBody,
          ->(context : StatementContext) { @expressions.parse(context) },
          ->(operator : ParseToken) do
            skip_class_variable_initializer_trivia
            if item = @session.current_item
              if token = item.as?(ParseToken)
                if token.kind.keyword? && token.value == "end"
                  @session.reject(operator.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
                end
              end
            else
              @session.reject(operator.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
            end
          end,
          ->(value : NodeRef) do
            if @session.empty_typed_hash_expression?(value)
              @session.unsupported(@session.span_for(value), "empty typed hashes are outside nominal class-variable initializer slots")
            end
            if @session.empty_typed_array_expression?(value)
              @session.unsupported(@session.span_for(value), "empty typed arrays are outside nominal class-variable initializer slots")
            end
          end
        )
      end

      @session.consume_item
      skip_class_variable_initializer_trivia
      if item = @session.current_item
        if token = item.as?(ParseToken)
          if token.kind.keyword? && token.value == "end"
            @session.reject(assign.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
          end
        end
      else
        @session.reject(assign.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end

      value = @session.with_bindings(Set(String).new) do
        @expressions.parse(StatementContext::NominalBody)
      end
      if @session.empty_typed_hash_expression?(value)
        @session.unsupported(@session.span_for(value), "empty typed hashes are outside nominal class-variable initializer slots")
      end
      if @session.empty_typed_array_expression?(value)
        @session.unsupported(@session.span_for(value), "empty typed arrays are outside nominal class-variable initializer slots")
      end
      target = @session.append(SyntaxNodeKind::ClassVariable, variable.span, name: name)
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::Assign,
        @session.source_span(variable.span.start_byte, value_span.end_byte),
        children: [target, value]
      )
    end

    private def skip_class_variable_initializer_trivia : Nil
      loop do
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.advance_raw(1)
      end
    end

    private def parse_getter(keyword : ParseToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      name = @session.current_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a getter name")
      end
      unless name.kind.identifier?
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
      type = @expressions.parse_type("getter", TypeParsePosition::NominalGetter)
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
