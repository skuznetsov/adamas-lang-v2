module AdamasV2
  # Validates the immutable representation of the bounded Begin/rescue family.
  # Source ownership is checked separately after generic tree topology exists.
  private class BeginRescueShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      case node.kind
      when .begin_rescue?
        validate_begin_rescue!(node, children)
      when .rescue_arm?
        validate_rescue_arm!(node, children)
      when .rescue_type_list?
        validate_type_list!(node, children)
      else
        raise ArgumentError.new("BeginRescueShapeValidator received a different syntax kind")
      end
    end

    private def validate_begin_rescue!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      ending = node.end_span
      header = node.header_span
      protected_node = children.first?
      unless children.size >= 2 && protected_node && children[1..].all?(&.kind.rescue_arm?) &&
             protected_expression?(protected_node) && !protected_node.kind.begin_rescue? &&
             node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.integer_literal.nil? && header && ending &&
             @layout.keyword_span_matches?(header, "begin") && @layout.span_matches?(ending, "end") &&
             node.span.start_byte == header.start_byte && node.span.end_byte == ending.end_byte &&
             children.last.span.end_byte <= ending.start_byte
        raise ArgumentError.new("BeginRescue requires one protected expression, ordered RescueArm children, and exact begin/end spans")
      end
    end

    private def validate_rescue_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      name_span = node.name_span
      header = node.header_span
      type_list = children[0]?
      body = children[1]?
      unless children.size == 2 && type_list && type_list.kind.rescue_type_list? && body && rescue_body_expression?(body) &&
             name && @layout.valid_identifier_spelling?(name, allow_suffix: false) && name_span &&
             @layout.span_matches?(name_span, name) && header &&
             @layout.keyword_matches_at?(header.start_byte, "rescue") &&
             header.end_byte == type_list.span.end_byte &&
             node.span.start_byte == header.start_byte && node.span.end_byte == body.span.end_byte &&
             type_list.span.start_byte > name_span.end_byte &&
             type_list.span.end_byte <= body.span.start_byte &&
             valid_rescue_name_gap?(header, name_span) && valid_rescue_header_gap?(name_span, type_list.span) &&
             node.value.nil? && node.call_form.nil? && !node.path_is_absolute && !node.is_struct &&
             !node.is_abstract && node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil?
        raise ArgumentError.new("RescueArm requires an exact named binder, typed Path list, admitted body, and source spans")
      end
    end

    private def validate_type_list!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless children.size >= 1 && children.all?(&.kind.path?) &&
             node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? &&
             node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
             valid_type_separators?(children)
        raise ArgumentError.new("RescueTypeList requires one or more ordered direct Path children and no payload")
      end
    end

    private def protected_expression?(node : SyntaxNode) : Bool
      return valid_unless_return_shape?(node) if node.kind.unless?

      node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::NilLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast,
        SyntaxNodeKind::StringLiteral, SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary,
        SyntaxNodeKind::Not, SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::GenericApplication)
    end

    private def rescue_body_expression?(node : SyntaxNode) : Bool
      return true if node.kind.return?

      node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::NilLiteral, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast,
        SyntaxNodeKind::StringLiteral, SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary,
        SyntaxNodeKind::Not, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::IsAPredicate,
        SyntaxNodeKind::GenericApplication)
    end

    private def valid_unless_return_shape?(node : SyntaxNode) : Bool
      # The complete child and postfix geometry check belongs to the ownership
      # validator, which has the arena's resolved child nodes. This local shape
      # gate only admits the measured Return-first postfix candidate.
      node.kind.unless? && node.end_span.nil? &&
        @layout.keyword_matches_at?(node.span.start_byte, "return")
    end

    private def valid_rescue_name_gap?(header : SourceSpan, name_span : SourceSpan) : Bool
      rescue_end = header.start_byte + "rescue".bytesize.to_i64
      rescue_end < name_span.start_byte &&
        @layout.skip_horizontal_only(rescue_end, name_span.start_byte) == name_span.start_byte
    end

    private def valid_rescue_header_gap?(name_span : SourceSpan, type_span : SourceSpan) : Bool
      colon = @layout.skip_horizontal_only(name_span.end_byte, type_span.start_byte)
      return false unless colon && colon < type_span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      @layout.skip_horizontal_only(colon + 1, type_span.start_byte) == type_span.start_byte
    end

    private def valid_type_separators?(children : Array(SyntaxNode)) : Bool
      children.each_cons(2).all? do |pair|
        left = pair[0]
        right = pair[1]
        pipe = @layout.skip_horizontal_only(left.span.end_byte, right.span.start_byte)
        pipe && pipe < right.span.start_byte && @revision.byte_at(pipe) == '|'.ord.to_u8 &&
          @layout.skip_horizontal_only(pipe + 1, right.span.start_byte) == right.span.start_byte
      end
    end
  end
end
