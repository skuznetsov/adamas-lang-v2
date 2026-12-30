module AdamasV2
  private class NominalDeclarationParser
    @session : ParseSession
    @expressions : ExpressionParser
    @members : NominalMemberParser
    @visibility_method_statements : StatementContinuation
    @visibility_receiver_method_statements : StatementContinuation
    @proc_body_statements : StatementContinuation

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @visibility_method_statements : StatementContinuation,
      @visibility_receiver_method_statements : StatementContinuation,
      @proc_body_statements : StatementContinuation,
    )
      @members = NominalMemberParser.new(@session, @proc_body_statements)
    end

    def parse_statement(open : ParseToken, context : StatementContext, statements : StatementContinuation) : NodeRef
      unless context.top_level? || context.nominal_body?
        if nested_nominal_declaration_in_callable?(context)
          @session.reject(open.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
        end
        @session.unsupported(open.span, "nominal declarations inside control bodies are outside the parser slice")
      end
      parse_nominal_declaration(open, nil, statements, context)
    end

    def parse_lib_enum(open : ParseToken, context : StatementContext, statements : StatementContinuation) : NodeRef
      parse_nominal_declaration(open, nil, statements, context)
    end

    def parse_type_alias(keyword : ParseToken, context : StatementContext, prefix_start : Int64? = nil) : NodeRef
      unless context.top_level?
        @session.unsupported(keyword.span, "root type aliases are supported only as direct source declarations")
      end
      @members.parse_type_alias(keyword, context, prefix_start: prefix_start)
    end

    def parse_export_statement(
      prefix : ParseToken,
      keyword : ParseToken,
      context : StatementContext,
      statements : StatementContinuation,
    ) : NodeRef
      unless context.top_level?
        @session.unsupported(prefix.span, "export declarations are admitted only as direct root statements")
      end

      if keyword.value == "alias"
        return parse_type_alias(keyword, context, prefix.span.start_byte)
      end
      unless keyword.value.in?("struct", "enum")
        @session.unsupported(keyword.span, "export declaration form is outside the parser slice")
      end

      parse_nominal_declaration(keyword, nil, statements, context, prefix.span.start_byte)
    end

    def parse_abstract_declaration(abstract_keyword : ParseToken, context : StatementContext, statements : StatementContinuation) : NodeRef
      @session.consume_item
      skip_abstract_class_gap(abstract_keyword)
      declaration = @session.current_token
      unless declaration && declaration.kind.keyword? && declaration.value.in?("class", "def")
        @session.unsupported(abstract_keyword.span, "abstract declaration form is outside the parser slice")
      end
      unless context.top_level? || context.nominal_body?
        if declaration.value == "class" && nested_nominal_declaration_in_callable?(context)
          @session.reject(declaration.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
        end
        @session.unsupported(abstract_keyword.span, "abstract declarations inside control bodies are outside the parser slice")
      end
      if declaration.value == "class"
        parse_nominal_declaration(declaration, abstract_keyword, statements, context)
      else
        @members.parse_abstract_method_definition(abstract_keyword, declaration, context)
      end
    end

    def parse_visibility_modifier(keyword : ParseToken, context : StatementContext, statements : StatementContinuation) : NodeRef
      declaration = @session.peek_after_ignored(1).as?(ParseToken)
      unless declaration
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a declaration after visibility modifier")
      end

      if declaration.kind.keyword? && declaration.value == "alias"
        unless context.top_level? || context.nominal_body?
          @session.unsupported(keyword.span, "visible type aliases are supported only at the root or in nominal bodies")
        end
        return @members.parse_visibility_modifier(
          keyword,
          @visibility_method_statements,
          @visibility_receiver_method_statements,
          context
        )
      end

      if declaration.kind.identifier? && declaration.value == "property"
        if context.nominal_body?
          return @members.parse_visibility_modifier(
            keyword,
            @visibility_method_statements,
            @visibility_receiver_method_statements,
            context
          )
        end
      end

      if declaration.kind.keyword? && declaration.value.in?("def", "macro")
        unless context.top_level? || context.nominal_body?
          reason = declaration.value == "def" ? "visible method wrappers are supported only at the root or in nominal bodies" : "visible macro declarations are supported only at the root or in nominal bodies"
          @session.unsupported(keyword.span, reason)
        end
        return @members.parse_visibility_modifier(
          keyword,
          @visibility_method_statements,
          @visibility_receiver_method_statements,
          context
        )
      end

      if declaration.kind.keyword? && declaration.value == "abstract" && abstract_declaration_follows?(declaration)
        visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
        layout = SyntaxSourceLayout.new(@session.revision)
        unless layout.skip_horizontal_only(keyword.span.end_byte, declaration.span.start_byte) == declaration.span.start_byte
          @session.unsupported(keyword.span, "visibility before abstract declaration requires a horizontal-only gap")
        end
        unless context.top_level? || context.nominal_body?
          if nested_nominal_declaration_in_callable?(context)
            @session.reject(declaration.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
          end
          @session.unsupported(keyword.span, "visibility declarations inside control bodies are outside the parser slice")
        end
        @session.consume_item
        current = @session.current_token
        unless current && current.same_occurrence?(declaration)
          @session.unsupported(keyword.span, "visibility abstract prefix is outside the parser slice")
        end
        child = parse_abstract_declaration(current, context, statements)
        child_span = @session.span_for(child)
        return @session.append(
          SyntaxNodeKind::VisibilityModifier,
          @session.source_span(keyword.span.start_byte, child_span.end_byte),
          children: [child],
          visibility: visibility
        )
      end

      if declaration.kind.constant? || declaration.kind.double_colon?
        unless context.nominal_body?
          @session.unsupported(keyword.span, "visible nominal constants are supported only in nominal bodies")
        end
        return @members.parse_visibility_modifier(
          keyword,
          @visibility_method_statements,
          @visibility_receiver_method_statements,
          context
        )
      end

      if declaration.kind.keyword? && declaration.value.in?("module", "class", "struct", "enum")
        unless context.top_level? || context.nominal_body?
          if nested_nominal_declaration_in_callable?(context)
            @session.reject(declaration.span, ParseIssueCode::UnexpectedToken, "nominal declarations are not allowed inside a function")
          end
          @session.unsupported(keyword.span, "visibility declarations inside control bodies are outside the parser slice")
        end
        visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
        @session.consume_item
        @session.skip_horizontal_and_comments
        current_declaration = @session.current_token
        unless current_declaration && current_declaration.same_occurrence?(declaration)
          @session.unsupported(keyword.span, "visibility declaration prefix is outside the parser slice")
        end
        child = parse_nominal_declaration(current_declaration, nil, statements, context)
        child_span = @session.span_for(child)
        return @session.append(
          SyntaxNodeKind::VisibilityModifier,
          @session.source_span(keyword.span.start_byte, child_span.end_byte),
          children: [child],
          visibility: visibility
        )
      end

      @members.parse_visibility_modifier(
        keyword,
        statements,
        statements,
        context
      )
    end

    private def nested_nominal_declaration_in_callable?(context : StatementContext) : Bool
      context.function_body? ||
        ((context.method_body? || context.control_body?) && @session.loop_transfer_method_host?)
    end

    private def skip_abstract_class_gap(abstract_keyword : ParseToken) : Nil
      layout = SyntaxSourceLayout.new(@session.revision)
      next_start = layout.skip_complete_syntax_trivia(abstract_keyword.span.end_byte, @session.revision.byte_size)
      unless next_start
        @session.unsupported(abstract_keyword.span, "abstract class separator must contain complete syntax trivia")
      end

      while item = @session.raw_item_at(0)
        break if item.span.start_byte >= next_start
        unless item.is_a?(ParseTrivia) && item.span.end_byte <= next_start
          @session.unsupported(item.span, "abstract class separator contains an unsupported token")
        end
        @session.advance_raw(1)
      end

      declaration = @session.current_token
      unless declaration && declaration.span.start_byte == next_start
        @session.unsupported(abstract_keyword.span, "abstract declaration form is outside the parser slice")
      end
    end

    private def abstract_declaration_follows?(abstract_keyword : ParseToken) : Bool
      layout = SyntaxSourceLayout.new(@session.revision)
      class_start = layout.skip_complete_syntax_trivia(abstract_keyword.span.end_byte, @session.revision.byte_size)
      return false unless class_start

      offset = 0
      while item = @session.raw_item_at(offset)
        return false if item.span.start_byte > class_start
        if item.span.start_byte == class_start
          token = item.as?(ParseToken)
          if token
            return token.kind.keyword? && token.value.in?("class", "def")
          end
          return false
        end
        offset += 1
      end
      false
    end

    private def parse_nominal_declaration(
      open : ParseToken,
      abstract_keyword : ParseToken?,
      statements : StatementContinuation,
      context : StatementContext,
      prefix_start : Int64? = nil,
    ) : NodeRef
      declaration_kind = open.value
      unless open.kind.keyword? && declaration_kind.in?("module", "class", "struct", "enum")
        @session.unsupported(open.span, "nominal declaration form is outside the parser slice")
      end
      @session.with_nesting((abstract_keyword || open).span, "nominal declaration") do
        @session.consume_item
        start_byte = prefix_start || (abstract_keyword || open).span.start_byte
        name_path = parse_path("#{declaration_kind} name")
        children = [name_path]
        if declaration_kind == "enum" && @session.language_profile.experimental_adamas?
          enum_name = @session.node_for(name_path).children.map { |ref| @session.node_for(ref).name }.join("::")
          @session.register_enum(enum_name)
        end
        @session.skip_horizontal_and_comments

        if @session.current_token.try(&.kind.left_paren?)
          if declaration_kind == "enum"
            @session.reject(@session.current_token.not_nil!.span, ParseIssueCode::UnexpectedToken, "enum type parameters are not supported by Crystal")
          end
          children << parse_type_parameter_list
          @session.skip_horizontal_and_comments
        end

        is_struct = declaration_kind == "struct"
        is_abstract = !abstract_keyword.nil?
        if is_abstract && declaration_kind != "class"
          @session.unsupported(open.span, "abstract non-class declaration is outside the parser slice")
        end

        if declaration_kind.in?("class", "struct") && @session.current_token.try(&.kind.less?)
          @session.consume_item
          children << parse_path("superclass")
          @session.skip_horizontal_and_comments
          if @session.current_token.try(&.kind.left_paren?)
            @session.unsupported(@session.current_token.not_nil!.span, "generic superclass application is outside the parser slice")
          end
        elsif declaration_kind == "enum" && @session.current_token.try(&.kind.colon?)
          @session.consume_item
          children << parse_path("enum base")
          @session.skip_horizontal_and_comments
          if @session.current_token.try(&.kind.left_paren?)
            @session.reject(@session.current_token.not_nil!.span, ParseIssueCode::UnexpectedToken, "enum base paths cannot have type arguments")
          end
        end

        next_item = @session.current_item
        if next_item.is_a?(ParseToken) && next_item.kind.double_colon?
          @session.unsupported(next_item.span, "declaration path trivia form is outside the parser slice")
        end
        if next_item.is_a?(ParseToken) && !next_item.kind.in?(LexTokenKind::Keyword, LexTokenKind::Semicolon)
          unless next_item.kind.keyword? && next_item.value == "end"
            @session.unsupported(next_item.span, "same-line declaration header syntax is outside the parser slice")
          end
        end
        if next_item.is_a?(ParseToken) && next_item.kind.keyword? && next_item.value.in?("abstract", "module", "class", "struct", "enum", "private", "protected")
          @session.unsupported(next_item.span, "declaration header requires a statement separator")
        end

        separated = consume_declaration_separators
        declaration_ref = if declaration_kind == "enum"
                            body, terminator = parse_enum_body(separated, statements, context)
                            children << body
                            @session.append(
                              SyntaxNodeKind::EnumDef,
                              @session.source_span(start_byte, terminator.span.end_byte),
                              children: children,
                              end_span: terminator.span
                            )
                          else
                            body_owner_kind = case declaration_kind
                                              when "module" then NominalBodyOwnerKind::Module
                                              when "struct" then NominalBodyOwnerKind::Struct
                                              when "class"  then is_abstract ? NominalBodyOwnerKind::AbstractClass : NominalBodyOwnerKind::Class
                                              else               NominalBodyOwnerKind::Class
                                              end
                            body, terminator = parse_nominal_body(separated, statements, body_owner_kind)
                            children << body
                            if declaration_kind == "module"
                              @session.append(
                                SyntaxNodeKind::ModuleDef,
                                @session.source_span(start_byte, terminator.span.end_byte),
                                children: children,
                                end_span: terminator.span
                              )
                            else
                              @session.append(
                                SyntaxNodeKind::ClassDef,
                                @session.source_span(start_byte, terminator.span.end_byte),
                                children: children,
                                is_struct: is_struct,
                                is_abstract: is_abstract,
                                end_span: terminator.span
                              )
                            end
                          end
        declaration_ref
      end
    end

    private def parse_path(context : String) : NodeRef
      @session.skip_horizontal_and_comments
      first = @session.current_item
      unless first
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} path")
      end

      absolute = false
      path_start = first.span.start_byte
      if separator = first.as?(ParseToken)
        if separator.kind.double_colon?
          absolute = true
          @session.consume_item
          path_start = separator.span.start_byte
          prepare_path_segment_after_separator
        end
      end

      segments = [] of NodeRef
      segment = @session.current_item.as?(ParseToken)
      unless segment
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} path segment")
      end
      unless segment.kind.constant?
        @session.reject(segment.span, ParseIssueCode::UnexpectedToken, "expected a constant path segment for #{context}")
      end
      loop do
        segment = @session.current_item.as?(ParseToken)
        unless segment && segment.kind.constant?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{context} path segment")
        end
        @session.consume_item
        segments << @session.append(SyntaxNodeKind::PathSegment, segment.span, name: segment.value)

        next_item = @session.raw_item_at(0)
        separator = next_item.as?(ParseToken?)
        break unless separator && separator.kind.double_colon?
        @session.consume_item
        prepare_path_segment_after_separator
      end

      last_span = @session.span_for(segments.last)
      @session.append(
        SyntaxNodeKind::Path,
        @session.source_span(path_start, last_span.end_byte),
        children: segments,
        path_is_absolute: absolute
      )
    end

    private def parse_type_parameter_list : NodeRef
      opening = @session.current_token || @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '(' before type parameters")
      @session.consume_item
      parameters = [] of NodeRef
      names = [] of String
      skip_type_parameter_trivia
      if @session.current_token.try(&.kind.right_paren?)
        @session.reject(@session.current_token.not_nil!.span, ParseIssueCode::UnexpectedToken, "expected a type parameter")
      end

      closing : ParseToken? = nil
      loop do
        token = @session.current_token
        unless token
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a type parameter or ')'")
        end
        if token.kind.star?
          @session.unsupported(token.span, "splat type parameters are outside the parser slice")
        end
        unless token.kind.constant?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "type parameters must be constant identifiers")
        end
        if names.includes?(token.value)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "duplicate type parameter #{token.value}")
        end
        @session.consume_item
        names << token.value
        parameters << @session.append(SyntaxNodeKind::TypeParameter, token.span, name: token.value)
        skip_type_parameter_trivia
        case following = @session.current_item
        when ParseToken
          if following.kind.comma?
            @session.consume_item
            skip_type_parameter_trivia
            if closing_token = @session.current_token
              if closing_token.kind.right_paren?
                closing = closing_token
                @session.consume_item
                break
              end
            end
          elsif following.kind.right_paren?
            closing = following
            @session.consume_item
            break
          else
            @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after type parameter")
          end
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ')' after type parameters")
        else
          @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after type parameter")
        end
      end

      closing_token = closing || raise ArgumentError.new("type parameter list closed without a token")
      @session.append(
        SyntaxNodeKind::TypeParameterList,
        @session.source_span(opening.span.start_byte, closing_token.span.end_byte),
        children: parameters
      )
    end

    private def skip_type_parameter_trivia : Nil
      while item = @session.raw_item_at(0)
        case item
        when ParseTrivia
          if item.kind.horizontal_space?
            @session.advance_raw(1)
          elsif item.kind.comment? || item.kind.newline?
            @session.unsupported(item.span, "commented or multiline type-parameter lists are outside the parser slice")
          else
            break
          end
        else
          break
        end
      end
    end

    private def parse_nominal_body(
      separated : Bool,
      statements : StatementContinuation,
      owner_kind : NominalBodyOwnerKind,
    ) : Tuple(NodeRef, ParseToken)
      declarations = [] of NodeRef
      loop do
        item = @session.current_item
        unless item
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close nominal declaration")
        end
        if token = item.as?(ParseToken)
          if token.kind.keyword? && token.value == "end"
            @session.consume_item
            span = if first = declarations.first?
                     @session.source_span(@session.span_for(first).start_byte, @session.span_for(declarations.last).end_byte)
                   else
                     @session.source_span(token.span.start_byte, token.span.start_byte)
                   end
            return {@session.append(SyntaxNodeKind::NominalBody, span, children: declarations), token}
          end
          if token.kind.keyword? && token.value == "require"
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "require is not allowed in a nominal declaration body")
          end
          unless separated
            @session.unsupported(token.span, "nominal body declarations require a statement separator")
          end
          if token.kind.keyword? && token.value.in?("module", "class", "struct", "enum")
            declarations << parse_nominal_declaration(token, nil, statements, StatementContext::NominalBody)
          elsif token.kind.keyword? && token.value == "abstract"
            declarations << parse_abstract_declaration(token, StatementContext::NominalBody, statements)
          elsif token.kind.keyword? && token.value.in?("private", "protected")
            declarations << parse_visibility_modifier(token, StatementContext::NominalBody, statements)
          elsif token.kind.keyword? && token.value == "lib"
            declarations << statements.call(StatementContext::NominalBody, StatementSlot::Disabled)
          else
            declarations << @members.parse_statement(token, statements, owner_kind)
          end
        else
          @session.unsupported(item.span, "nominal body member syntax is outside the parser slice")
        end
        separated = consume_declaration_separators
      end
    end

    private def parse_enum_body(
      separated : Bool,
      statements : StatementContinuation,
      context : StatementContext,
    ) : Tuple(NodeRef, ParseToken)
      members = [] of NodeRef
      previous_allows_adjacent = false
      loop do
        item = @session.current_item
        unless item
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close enum declaration")
        end
        if token = item.as?(ParseToken)
          if token.kind.keyword? && token.value == "end"
            @session.consume_item
            span = if first = members.first?
                     @session.source_span(@session.span_for(first).start_byte, @session.span_for(members.last).end_byte)
                   else
                     @session.source_span(token.span.start_byte, token.span.start_byte)
                   end
            return {@session.append(SyntaxNodeKind::EnumBody, span, children: members), token}
          end
          if token.kind.keyword? && token.value == "require"
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "require is not allowed in an enum body")
          end
          unless separated || (!members.empty? && previous_allows_adjacent)
            @session.unsupported(token.span, "enum members require a statement separator")
          end
          if token.kind.annotation_open?
            members << @expressions.parse_annotation_application(
              token,
              context,
              StatementSlot::Disabled,
              statements
            )
          elsif token.kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroOutputOpen)
            macro_member = @expressions.parse_statement(
              context,
              statements,
              allow_specialized_assignments: false,
              statement_slot: StatementSlot::Disabled
            )
            kind = @session.node_for(macro_member).kind
            unless kind.in?(
                     SyntaxNodeKind::MacroExpression,
                     SyntaxNodeKind::MacroOutputExpression,
                     SyntaxNodeKind::MacroTemplateIf,
                     SyntaxNodeKind::MacroTemplateUnless,
                     SyntaxNodeKind::MacroTemplateFor,
                     SyntaxNodeKind::MacroTemplateBegin
                   )
              @session.unsupported(@session.span_for(macro_member), "enum macro member form is outside the parser slice")
            end
            members << macro_member
          elsif token.kind.keyword? && token.value == "def"
            method = @members.parse_method_definition(token, statements)
            method_node = @session.node_for(method)
            if receiver_ref = method_node.children.first?
              if @session.node_for(receiver_ref).kind.method_self_receiver?
                @session.unsupported(@session.span_for(receiver_ref), "receiver-qualified methods are outside the enum method slice")
              end
            end
            members << method
          elsif token.kind.constant?
            @session.consume_item
            @session.skip_horizontal_space
            if @session.language_profile.experimental_adamas? && (opening = @session.current_token) && opening.kind.left_paren? &&
               token.span.end_byte == opening.span.start_byte
              members << parse_payload_member(token, opening, context)
              ensure_enum_member_terminator!
            elsif assignment = @session.current_token
              if assignment.kind.assign?
                @session.consume_item
                skip_enum_value_prefix_trivia
                value_start = @session.current_item
                if value_start.nil?
                  @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an enum member value after '='")
                elsif value_token = value_start.as?(ParseToken)
                  if value_token.kind.semicolon? || (value_token.kind.keyword? && value_token.value == "end")
                    @session.reject(value_token.span, ParseIssueCode::ExpectedExpression, "expected an enum member value after '='")
                  end
                end
                value = @expressions.parse_enum_member_value(context, statements)
                ensure_enum_member_terminator!
                members << @session.append(
                  SyntaxNodeKind::EnumMember,
                  @session.source_span(token.span.start_byte, @session.span_for(value).end_byte),
                  name: token.value,
                  name_span: token.span,
                  children: [value]
                )
              else
                reject_separated_enum_assignment!
                ensure_enum_member_terminator!
                members << @session.append(SyntaxNodeKind::EnumMember, token.span, name: token.value)
              end
            else
              reject_separated_enum_assignment!
              ensure_enum_member_terminator!
              members << @session.append(SyntaxNodeKind::EnumMember, token.span, name: token.value)
            end
          else
            @session.unsupported(token.span, "enum member syntax is outside the parser slice")
          end
          previous_allows_adjacent = token.kind.annotation_open?
        else
          @session.unsupported(item.span, "enum member syntax is outside the parser slice")
        end
        separated = consume_declaration_separators
      end
    end

    private def parse_payload_member(name : ParseToken, opening : ParseToken, context : StatementContext) : NodeRef
      @session.with_nesting(opening.span, "enum payload") do
        @session.consume_item
        fields = [] of NodeRef
        loop do
          @session.skip_horizontal_and_comments
          field = @session.current_token
          unless field && field.kind.identifier?
            @session.reject(field.try(&.span) || @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a payload field name")
          end
          @session.consume_item
          @session.skip_horizontal_and_comments
          @session.with_scan_decision(LexScanDecision::TypeColon) do
            colon = @session.current_token
            unless colon && colon.kind.colon?
              @session.reject(colon.try(&.span) || @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ':' after payload field")
            end
            @session.consume_item
          end
          type = @expressions.parse_type("enum payload", context)
          fields << @session.append(SyntaxNodeKind::EnumPayloadField,
            @session.source_span(field.span.start_byte, @session.span_for(type).end_byte),
            name: field.value, name_span: field.span, children: [type])
          @session.skip_horizontal_and_comments
          delimiter = @session.current_token
          unless delimiter
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after payload field")
          end
          if delimiter.kind.right_paren?
            @session.consume_item
            return @session.append(SyntaxNodeKind::EnumMember,
              @session.source_span(name.span.start_byte, delimiter.span.end_byte),
              name: name.value, value: "payload", name_span: name.span, children: fields)
          end
          unless delimiter.kind.comma?
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after payload field")
          end
          @session.consume_item
        end
      end
    end

    private def skip_enum_value_prefix_trivia : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
      @session.skip_horizontal_and_comments
    end

    private def ensure_enum_member_terminator! : Nil
      @session.skip_horizontal_and_comments
      item = @session.current_item
      return unless token = item.as?(ParseToken)
      return if token.kind.semicolon? || (token.kind.keyword? && token.value == "end")

      @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected an enum member separator")
    end

    private def reject_separated_enum_assignment! : Nil
      offset = 0
      while item = @session.raw_item_at(offset)
        break unless item.is_a?(ParseTrivia)
        offset += 1
      end
      if token = @session.raw_item_at(offset).as?(ParseToken)
        if token.kind.assign?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "enum member '=' must follow its name on the same line")
        end
      end
    end

    private def consume_declaration_separators : Bool
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        case item = @session.current_item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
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
      position = 0
      first_deferred_trivia : ParseTrivia? = nil
      while item = @session.raw_item_at(position)
        trivia = item.as?(ParseTrivia)
        break unless trivia

        if trivia.kind.horizontal_space?
          position += 1
        else
          first_deferred_trivia ||= trivia
          position += 1
        end
      end

      following = @session.raw_item_at(position)
      following_token = following.as?(ParseToken?)
      unless following_token && following_token.kind.constant?
        @session.reject(following ? following.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a path segment after '::'")
      end

      if deferred_trivia = first_deferred_trivia
        @session.unsupported(deferred_trivia.span, "newline or comment trivia after '::' is outside the parser slice")
      end

      @session.advance_raw(position)
    end
  end
end
