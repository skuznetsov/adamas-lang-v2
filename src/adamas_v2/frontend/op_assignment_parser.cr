module AdamasV2
  private enum OpAssignmentTargetPolicy
    LocalVariable
    ClassVariable
  end

  private alias OpAssignmentRhsPreparation = Proc(ParseToken, Nil)
  private alias OpAssignmentValueValidation = Proc(NodeRef, Nil)

  # Shares the source-owned OpAssign boundary across the two expression
  # grammars and the existing ClassVariable entry points. Target and placement
  # policy remain with each caller; local binding state is never mutated here.
  private class OpAssignmentParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def operator_after_ignored(offset : Int32 = 0) : ParseToken?
      token = @session.peek_after_ignored(offset).as?(ParseToken)
      return nil unless token
      return nil unless operator_name(token)

      token
    end

    def operator_name(token : ParseToken) : String?
      case token.kind
      when .plus_assign?  then "+"
      when .minus_assign? then "-"
      when .star_assign?  then "*"
      else                     nil
      end
    end

    def parse(
      target : NodeRef,
      operator : ParseToken,
      policy : OpAssignmentTargetPolicy,
      context : StatementContext,
      rhs_parser : ExpressionContinuation,
      prepare_rhs : OpAssignmentRhsPreparation? = nil,
      validate_value : OpAssignmentValueValidation? = nil,
    ) : NodeRef
      stem = operator_name(operator)
      unless stem
        @session.reject(operator.span, ParseIssueCode::UnexpectedToken, "expected a compound assignment operator")
      end

      target_node = @session.node_for(target)
      case policy
      when .local_variable?
        unless target_node.kind.var? && target_node.children.empty? && !target_node.name.nil?
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment requires an existing local variable")
        end
      when .class_variable?
        unless target_node.kind.class_variable? && target_node.children.empty? && !target_node.name.nil?
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment requires a class-variable target")
        end
      end

      @session.skip_horizontal_and_comments
      actual = @session.current_token
      unless actual && actual.same_occurrence?(operator)
        @session.unsupported(operator.span, "expected a compound assignment operator")
      end
      @session.consume_item

      if prepare = prepare_rhs
        prepare.call(operator)
      else
        @session.skip_horizontal_and_comments
      end

      value = rhs_parser.call(context)
      validate_value.try(&.call(value))
      target_span = @session.span_for(target)
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::OpAssign,
        @session.source_span(target_span.start_byte, value_span.end_byte),
        name: stem.not_nil!,
        children: [target, value],
        name_span: operator.span
      )
    end
  end
end
