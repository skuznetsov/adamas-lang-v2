module AdamasV2
  # Validates the local immutable shape shared by explicit and implicit
  # exception handlers. Source-scope and owner authority is checked once by
  # ExceptionHandlerOwnershipValidator after generic tree topology exists.
  private class ExceptionHandlerShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      case node.kind
      when .begin_expression?
        validate_begin_expression!(node, children)
      when .exception_handler?
        validate_exception_handler!(node, children)
      when .rescue_arm?
        validate_rescue_arm!(node, children)
      when .rescue_type_list?
        validate_type_list!(node, children)
      when .exception_else_arm?
        validate_clause_arm!(node, children, "else")
      when .exception_ensure_arm?
        validate_clause_arm!(node, children, "ensure")
      else
        raise ArgumentError.new("ExceptionHandlerShapeValidator received a different syntax kind")
      end
    end

    private def validate_begin_expression!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      header = node.header_span
      ending = node.end_span
      body = children.first?
      unless plain_container?(node) && children.size == 1 && body && handler_body_root?(body) &&
             header && ending && node.span.start_byte == header.start_byte &&
             node.span.end_byte == ending.end_byte &&
             @layout.keyword_span_matches?(header, "begin") &&
             @layout.keyword_span_matches?(ending, "end") &&
             header.end_byte <= body.span.start_byte && body.span.end_byte <= ending.start_byte
        raise ArgumentError.new("BeginExpression requires one body and exact begin/end delimiters")
      end
    end

    private def validate_exception_handler!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless plain_container?(node) && children.size >= 2 && handler_body_root?(children.first) && handler_children?(children)
        raise ArgumentError.new("ExceptionHandler requires a protected body and ordered rescue/else/ensure arms")
      end

      header = node.header_span
      ending = node.end_span
      if header && ending
        unless @layout.keyword_span_matches?(header, "begin") && @layout.keyword_span_matches?(ending, "end") &&
               node.span.start_byte == header.start_byte && node.span.end_byte == ending.end_byte &&
               header.end_byte <= children.first.span.start_byte && children.last.span.end_byte <= ending.start_byte
          raise ArgumentError.new("explicit ExceptionHandler requires its exact begin/end delimiters")
        end
      elsif header || ending
        raise ArgumentError.new("implicit ExceptionHandler cannot carry one explicit delimiter")
      else
        unless node.span.start_byte == children.first.span.start_byte && node.span.end_byte >= children.last.span.end_byte
          raise ArgumentError.new("implicit ExceptionHandler must cover its source-ordered body")
        end
      end
    end

    private def handler_children?(children : Array(SyntaxNode)) : Bool
      rescue_count = 0
      seen_else = false
      seen_ensure = false

      ordered_clauses = children[1..].all? do |child|
        case child.kind
        when .rescue_arm?
          next false if seen_else || seen_ensure
          rescue_count += 1
          true
        when .exception_else_arm?
          next false if seen_else || seen_ensure || rescue_count == 0
          seen_else = true
          true
        when .exception_ensure_arm?
          next false if seen_ensure
          seen_ensure = true
          true
        else
          false
        end
      end
      ordered_clauses && (rescue_count > 0 || seen_ensure)
    end

    private def validate_rescue_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      header = node.header_span
      unless header
        raise ArgumentError.new("RescueArm requires an exact rescue header, optional binder/type list, and one body")
      end
      rescue_end = header.start_byte + "rescue".bytesize.to_i64
      type_list = children.first?.try { |child| child.kind.rescue_type_list? ? child : nil }
      body_index = type_list ? 1 : 0
      body = children[body_index]?
      name = node.name
      name_span = node.name_span

      unless plain_arm?(node) && node.end_span.nil? && node.integer_literal.nil? &&
             children.size == body_index + 1 && body && handler_body_root?(body) &&
             header.start_byte == node.span.start_byte && @layout.keyword_matches_at?(header.start_byte, "rescue") &&
             header.end_byte <= body.span.start_byte && node.span.end_byte == body.span.end_byte &&
             ((name.nil? && name_span.nil?) || (name && name_span &&
             @layout.valid_identifier_spelling?(name, allow_suffix: false) && @layout.span_matches?(name_span, name) &&
             rescue_end < name_span.start_byte && name_span.end_byte <= header.end_byte)) &&
             valid_rescue_header_tail?(header, rescue_end, name_span, type_list) &&
             (type_list.nil? || type_list.span.end_byte == header.end_byte)
        raise ArgumentError.new("RescueArm requires an exact rescue header, optional binder/type list, and one body")
      end
    end

    private def valid_rescue_header_tail?(
      header : SourceSpan,
      rescue_end : Int64,
      name_span : SourceSpan?,
      type_list : SyntaxNode?,
    ) : Bool
      return false if header.end_byte < rescue_end
      return header.end_byte == rescue_end if name_span.nil? && type_list.nil?

      if name_span
        return false unless @layout.skip_horizontal_only(rescue_end, name_span.start_byte) == name_span.start_byte
        return header.end_byte == name_span.end_byte if type_list.nil?

        colon = @layout.skip_horizontal_only(name_span.end_byte, type_list.span.start_byte)
        return false unless colon && colon < type_list.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
        return @layout.skip_horizontal_only(colon + 1, type_list.span.start_byte) == type_list.span.start_byte
      end

      type_span = type_list.try(&.span)
      !!(type_span && @layout.skip_horizontal_only(rescue_end, type_span.start_byte) == type_span.start_byte)
    end

    private def validate_clause_arm!(node : SyntaxNode, children : Array(SyntaxNode), spelling : String) : Nil
      header = node.header_span
      body = children.first?
      unless plain_container?(node) && children.size == 1 && body && header &&
             @layout.keyword_span_matches?(header, spelling) && node.span.start_byte == header.start_byte &&
             node.end_span.nil? && node.integer_literal.nil? && handler_body_root?(body) &&
             node.span.end_byte == body.span.end_byte && header.end_byte <= body.span.start_byte
        raise ArgumentError.new("#{spelling.capitalize} arm requires one body and its exact keyword header")
      end
    end

    private def validate_type_list!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless children.size >= 1 && children.all?(&.kind.path?) &&
             node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
             node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
             valid_type_separators?(children)
        raise ArgumentError.new("RescueTypeList requires ordered direct Path children and no payload")
      end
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

    private def plain_container?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.integer_literal.nil? && node.block_parameters.empty?
    end

    private def plain_arm?(node : SyntaxNode) : Bool
      node.value.nil? && node.call_form.nil? && !node.path_is_absolute && !node.is_struct &&
        !node.is_abstract && node.visibility.nil? && node.block_parameters.empty?
    end

    private def handler_body_root?(node : SyntaxNode) : Bool
      !node.kind.in?(SyntaxNodeKind::RescueArm, SyntaxNodeKind::RescueTypeList,
        SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm)
    end
  end
end
