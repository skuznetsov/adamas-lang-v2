module AdamasV2
  private alias PlainAssignmentRhs = Proc(PlainAssignmentTarget, ParseToken, StatementContext, NodeRef)

  # The source target and its first RHS remain unpublished until a statement
  # owner chooses scalar Assign or a wider flat assignment node.
  private struct PlainAssignmentParts
    getter target : PlainAssignmentTarget
    getter assignment : ParseToken
    getter value : NodeRef

    def initialize(@target : PlainAssignmentTarget, @assignment : ParseToken, @value : NodeRef)
    end
  end

  # Owns the one low-precedence assignment production shared by statements and
  # ordinary expression slots. Callers choose an RHS adapter when a legacy
  # control form needs a distinct continuation; target consumption, binding,
  # and AST publication stay here.
  private class PlainAssignmentParser
    @session : ParseSession
    @index_writes : IndexWriteParser
    @property_writes : PropertyWriteParser
    @index_reads : IndexReadParser
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession)
      @index_writes = IndexWriteParser.new(@session)
      @property_writes = PropertyWriteParser.new(@session)
      @index_reads = IndexReadParser.new(@session)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      target : PlainAssignmentTarget,
      context : StatementContext,
      &parse_rhs : PlainAssignmentRhs
    ) : NodeRef
      publish_scalar(parse_parts(target, context) do |selected_target, assignment, rhs_context|
        yield selected_target, assignment, rhs_context
      end)
    end

    def parse_parts(
      target : PlainAssignmentTarget,
      context : StatementContext,
      &parse_rhs : PlainAssignmentRhs
    ) : PlainAssignmentParts
      target_token = target.token
      unless target.prefix_consumed
        token = @session.current_token
        unless target_token && token && token.same_occurrence?(target_token)
          @session.reject(target.span, ParseIssueCode::InvalidAssignmentTarget, "assignment target is not at the current source position")
        end
        @session.consume_item
      end

      @session.skip_horizontal_and_comments
      assignment = @session.current_token
      unless assignment && assignment.kind.assign?
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::InvalidAssignmentTarget, "expected '=' after assignment target")
      end
      validate_target!(target, assignment)
      @session.consume_item

      begin_local_binding!(target, assignment)
      skip_rhs_layout
      reject_untyped_uninitialized!(target)
      # This checks only whether any source event exists. Do not demand it in
      # the default lexical context: an expression entry may reclassify a
      # context-dependent token such as a bare symbol literal.
      unless @session.raw_item_at(0)
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "assignment RHS")

      value = @session.with_nesting(assignment.span, "assignment RHS") do
        if target.kind.instance_variable? && !@session.definition_scope?
          @session.with_isolated_instance_variable_assignment_rhs do
            yield target, assignment, context
          end
        else
          yield target, assignment, context
        end
      end
      bind_local!(target)

      PlainAssignmentParts.new(target, assignment, value)
    end

    # After `name =` Crystal reads `uninitialized` as a keyword that needs a type
    # on its line, even when a method or a local has that name.
    private def reject_untyped_uninitialized!(target : PlainAssignmentTarget) : Nil
      return if target.kind.property_write? || target.index_access
      return unless word = @session.raw_item_at(0).as?(ParseToken)
      return unless word.kind.keyword? && word.value == "uninitialized"

      offset = 1
      while trivia = @session.raw_item_at(offset).as?(ParseTrivia)
        break if trivia.kind.newline? || trivia.kind.comment?
        offset += 1
      end
      following = @session.raw_item_at(offset)
      return if following.is_a?(ParseToken) && uninitialized_type_start?(following)

      @session.reject(word.span, ParseIssueCode::ExpectedExpression, "expected a type after 'uninitialized'")
    end

    private def uninitialized_type_start?(token : ParseToken) : Bool
      return token.value.in?("typeof", "self") if token.kind.keyword? || token.kind.identifier?

      token.kind.in?(LexTokenKind::Constant, LexTokenKind::DoubleColon, LexTokenKind::LeftParen, LexTokenKind::LeftBrace,
        LexTokenKind::ProcArrow, LexTokenKind::Underscore)
    end

    def publish_scalar(parts : PlainAssignmentParts) : NodeRef
      target = parts.target
      assignment = parts.assignment
      value = parts.value
      if target.kind.property_write?
        property = target.receiver_property || raise ArgumentError.new("property write target has no source metadata")
        @property_writes.publish(property, assignment, value)
      elsif access = target.index_access
        @index_writes.publish(access, assignment, value)
      else
        target_ref = publish_target(target)
        value_span = @session.span_for(value)
        @session.append(
          SyntaxNodeKind::Assign,
          @session.source_span(target.span.start_byte, value_span.end_byte),
          children: [target_ref, value]
        )
      end
    end

    def bind_local_target!(target : PlainAssignmentTarget) : Nil
      bind_local!(target)
    end

    private def validate_local_target!(target : PlainAssignmentTarget) : Nil
      token = target.token || raise ArgumentError.new("local assignment target has no source token")
      unless target.kind.local? && ContextualNameGrammar.local_assignment_target?(token.kind, token.value)
        @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "multi-assignment target is not a local name")
      end
      validate_local_name!(token, token.span)
    end

    def validate_multi_assignment_target!(target : PlainAssignmentTarget) : Nil
      case target.kind
      when .local?
        validate_local_target!(target)
      when .discard?
        token = target.token || raise ArgumentError.new("discard assignment target has no source token")
        unless token.kind.underscore? && token.value == "_"
          @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "invalid discard assignment target")
        end
      when .instance_variable?
        token = target.token || raise ArgumentError.new("instance-variable assignment target has no source token")
        unless token.kind.instance_variable? && SyntaxSourceLayout.new(@session.revision).valid_instance_variable_spelling?(token.value)
          @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "invalid instance-variable multi-assignment target")
        end
      else
        @session.unsupported(target.span, "multi-assignment target is outside the local and instance-variable slice")
      end
    end

    def publish_multi_assignment_target!(target : PlainAssignmentTarget) : NodeRef
      validate_multi_assignment_target!(target)
      publish_target(target)
    end

    # Compound assignment may mutate an already-bound local or one of the
    # existing source-owned nonlocal target forms. It never creates a binding.
    def validate_op_assignment_target!(target : PlainAssignmentTarget, operator : ParseToken) : Nil
      token = target.token
      case target.kind
      when .local?
        unless token && ContextualNameGrammar.local_assignment_target?(token.kind, token.value)
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment requires an existing local variable")
        end
        validate_local_name!(token, operator.span)
        case @session.binding_state(token.value)
        when ParseBindingState::Bound
        when ParseBindingState::Initializing
          @session.reject(operator.span, ParseIssueCode::SelfInitialization, "#{token.value} is still initializing")
        else
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment requires an existing local variable")
        end
      when .discard?
        @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "discard targets cannot be used with compound assignment")
      when .instance_variable?
        unless token && token.kind.instance_variable? && SyntaxSourceLayout.new(@session.revision).valid_instance_variable_spelling?(token.value)
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "invalid instance-variable compound assignment target")
        end
      when .class_variable?
        unless token && token.kind.class_variable? && SyntaxSourceLayout.new(@session.revision).valid_class_variable_spelling?(token.value)
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "invalid class-variable compound assignment target")
        end
      when .index?
        access = target.index_access || raise ArgumentError.new("indexed compound target has no access metadata")
        if access.safe?
          @session.unsupported(operator.span, "safe index access cannot be a compound assignment target")
        end
      when .property_write?
        @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "property writes cannot be used with compound assignment")
      when .property_read?
        property = target.receiver_property || @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "receiver property compound target is missing source metadata")
        token = target.token
        unless token && token.same_occurrence?(property.name) &&
               target.span.start_byte == property.span.start_byte && target.span.end_byte == property.span.end_byte
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "receiver property compound target is not source-owned")
        end
      end
    end

    def publish_op_assignment_target!(target : PlainAssignmentTarget) : NodeRef
      if access = target.index_access
        return @index_reads.publish(access)
      end
      if target.kind.property_read?
        property = target.receiver_property || raise ArgumentError.new("receiver property compound target has no source metadata")
        return @session.append(
          SyntaxNodeKind::Call,
          property.span,
          name: property.name.value,
          children: [property.receiver],
          call_form: CallForm::Receiver,
          name_span: property.name.span
        )
      end
      publish_target(target)
    end

    def skip_rhs_layout : Nil
      skip_assignment_rhs_layout
    end

    private def validate_target!(target : PlainAssignmentTarget, assignment : ParseToken) : Nil
      token = target.token
      case target.kind
      when .local?
        unless token
          @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "local assignment target is missing")
        end
        validate_local_name!(token, assignment.span)
      when .discard?
        unless token && token.kind.underscore? && token.value == "_"
          @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "invalid discard assignment target")
        end
      when .instance_variable?
        unless token && token.kind.instance_variable? && SyntaxSourceLayout.new(@session.revision).valid_instance_variable_spelling?(token.value)
          @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "invalid instance-variable assignment target")
        end
      when .class_variable?
        unless token && token.kind.class_variable? && SyntaxSourceLayout.new(@session.revision).valid_class_variable_spelling?(token.value)
          @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "invalid class-variable assignment target")
        end
      when .special_variable?
        unless token && token.kind.special_variable? && token.value.in?("$~", "$?")
          @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "invalid special-variable assignment target")
        end
      when .index?
        access = target.index_access || raise ArgumentError.new("indexed assignment target is missing access metadata")
        if access.safe?
          @session.unsupported(assignment.span, "safe index access cannot be an assignment target")
        end
      when .property_write?
        property = target.receiver_property || @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "property assignment target is missing source metadata")
        token = target.token
        unless token && token.same_occurrence?(property.name) && assignment.kind.assign?
          @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "property assignment target is not source-owned")
        end
      end
    end

    private def validate_local_name!(token : ParseToken, failure_span : SourceSpan) : Nil
      if token.kind.underscore?
        @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "discard target is not a local binding")
      end
      unless ContextualNameGrammar.local_binding_name?(token.value) &&
             (token.kind.identifier? || ContextualNameGrammar.ordinary_local_keyword?(token.kind, token.value)) &&
             !token.value.ends_with?('?') && !token.value.ends_with?('!')
        @session.reject(failure_span, ParseIssueCode::InvalidAssignmentTarget, "suffix method names cannot be assignment targets")
      end
    end

    private def begin_local_binding!(target : PlainAssignmentTarget, assignment : ParseToken) : Nil
      return unless target.kind.local?
      name = target.token.try(&.value) || raise ArgumentError.new("local assignment target has no name")
      if previous = @session.binding_state(name)
        if previous.initializing?
          @session.reject(target.span, ParseIssueCode::SelfInitialization, "#{name} is still initializing")
        end
      else
        @session.begin_binding(name)
      end
    end

    private def bind_local!(target : PlainAssignmentTarget) : Nil
      return unless target.kind.local?
      @session.bind(target.token.try(&.value) || raise ArgumentError.new("local assignment target has no name"))
    end

    private def skip_assignment_rhs_layout : Nil
      # Pin admits a newline after '='. Keep this exact ordinary trivia
      # corridor in the shared production; the expression parser still owns
      # comments and token authentication at the RHS entry.
      loop do
        @session.skip_horizontal_and_comments
        # The pending RHS may be context-sensitive (for example `:rescue`).
        # Only newline layout is needed here, so inspect the raw event and let
        # the expression entry own token classification.
        item = @session.raw_item_at(0)
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def publish_target(target : PlainAssignmentTarget) : NodeRef
      token = target.token || raise ArgumentError.new("token assignment target has no source token")
      case target.kind
      when .local?
        @session.append(SyntaxNodeKind::Var, token.span, name: token.value)
      when .discard?
        @session.append(SyntaxNodeKind::DiscardTarget, token.span)
      when .instance_variable?
        @session.append(SyntaxNodeKind::InstanceVariable, token.span, name: token.value)
      when .class_variable?
        @session.append(SyntaxNodeKind::ClassVariable, token.span, name: token.value)
      when .special_variable?
        @session.append(SyntaxNodeKind::SpecialVariable, token.span, name: token.value)
      else
        raise ArgumentError.new("non-token assignment target must use its dedicated publisher")
      end
    end
  end
end
