module AdamasV2
  # Authenticates the four Proc-literal node shapes against one source
  # revision. Tree ownership and expression owner routes remain separate.
  private class ProcLiteralShapeValidator
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      node.span.validate_for!(@revision)
      unless input.revision.id == @revision.id
        raise ArgumentError.new("Proc literal shape input belongs to another source revision")
      end

      case node.kind
      when .proc_literal?
        validate_proc_literal!(node, input.children)
      when .proc_literal_arrow?
        validate_arrow!(node, input.children)
      when .proc_literal_parameter?
        validate_parameter!(node, input.children)
      when .proc_literal_body?
        validate_body!(node, input.children)
      else
        raise ArgumentError.new("Proc literal shape validator received another node kind")
      end
    end

    private def validate_proc_literal!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless empty_metadata?(node) && children.size >= 3 && children.first.kind.proc_literal_arrow? &&
             children[1...-1].all?(&.kind.proc_literal_parameter?) && children.last.kind.proc_literal_body? &&
             node.span.start_byte == children.first.span.start_byte &&
             node.span.end_byte == children.last.span.end_byte &&
             child_spans_ordered?(children) &&
             valid_parameter_list_layout?(children) &&
             @layout.line_terminator_free?(node.span.start_byte, node.span.end_byte)
        raise ArgumentError.new("ProcLiteral requires an exact arrow, typed parameters, and one same-line body")
      end

      names = [] of String
      children[1...-1].each do |parameter|
        name = parameter.name
        unless name && parameter_name_valid?(name) && !names.includes?(name)
          raise ArgumentError.new("ProcLiteral parameter names must be unique ordinary identifiers")
        end
        names << name
      end
      unless names.size == children.size - 2
        raise ArgumentError.new("ProcLiteral parameter names must be unique ordinary identifiers")
      end
    end

    private def child_spans_ordered?(children : Array(SyntaxNode)) : Bool
      index = 1
      while index < children.size
        return false if children[index - 1].span.end_byte > children[index].span.start_byte
        index += 1
      end
      true
    end

    private def valid_parameter_list_layout?(children : Array(SyntaxNode)) : Bool
      arrow = children.first
      parameters = children[1...-1]
      body = children.last
      first_parameter = parameters.first
      last_parameter = parameters.last
      return false unless first_parameter && last_parameter
      return false unless gap_has_exact_delimiter?(arrow.span.end_byte, first_parameter.span.start_byte, '('.ord.to_u8)

      index = 1
      while index < parameters.size
        previous = parameters[index - 1]
        current = parameters[index]
        return false unless gap_has_exact_delimiter?(previous.span.end_byte, current.span.start_byte, ','.ord.to_u8)
        index += 1
      end

      gap_has_exact_delimiter?(last_parameter.span.end_byte, body.span.start_byte, ')'.ord.to_u8)
    end

    private def validate_arrow!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless empty_metadata?(node) && children.empty? && node.span.end_byte == node.span.start_byte + 2 &&
             @layout.span_matches?(node.span, "->")
        raise ArgumentError.new("ProcLiteralArrow must own one exact adjacent '->' token and no payload")
      end
    end

    private def validate_parameter!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      name_span = node.name_span
      restriction = children.first?
      unless node.value.nil? && node.integer_literal.nil? && node.call_form.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             node.header_span.nil? && node.block_parameters.empty? && children.size == 1 && restriction &&
             name && parameter_name_valid?(name) && name_span && @layout.span_matches?(name_span, name) &&
             node.span.start_byte == name_span.start_byte && node.span.end_byte == restriction.span.end_byte &&
             valid_proc_parameter_type?(restriction) && valid_parameter_type_gap?(name_span, restriction.span)
        raise ArgumentError.new("ProcLiteralParameter requires one exact ordinary name and Path or Nilable(Path) restriction")
      end
    end

    private def validate_body!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      expression = children.first?
      unless empty_metadata?(node) && children.size == 1 && expression && valid_body_expression_root?(expression) &&
             node.span.end_byte >= node.span.start_byte + 2 &&
             @revision.byte_at(node.span.start_byte) == '{'.ord.to_u8 &&
             @revision.byte_at(node.span.end_byte - 1) == '}'.ord.to_u8 &&
             expression.span.start_byte > node.span.start_byte && expression.span.end_byte < node.span.end_byte &&
             horizontal_gap_only?(node.span.start_byte + 1, expression.span.start_byte) &&
             horizontal_gap_only?(expression.span.end_byte, node.span.end_byte - 1) &&
             @layout.line_terminator_free?(node.span.start_byte, node.span.end_byte)
        raise ArgumentError.new("ProcLiteralBody requires one same-line braced expression and no payload")
      end
    end

    private def valid_body_expression_root?(node : SyntaxNode) : Bool
      case node.kind
      when .var?, .number_literal?
        node.children.empty?
      when .call?
        (node.call_form == CallForm::Operator && node.name == "+" && node.children.size == 2) ||
          valid_parenthesized_named_call_root?(node)
      else
        false
      end
    end

    # The ownership pass resolves each argument and proves it forwards the
    # Proc parameters in order. This local shape check admits only the exact
    # ordinary call form needed by the compiler's callback constructors;
    # generic call validation authenticates its name and delimiters.
    private def valid_parenthesized_named_call_root?(node : SyntaxNode) : Bool
      name = node.name
      name_span = node.name_span
      return false unless name && name_span

      node.call_form == CallForm::ParenthesizedDirect && !name.empty? &&
        !Lexer::KEYWORDS.includes?(name) && @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        @layout.span_matches?(name_span, name) && node.children.size > 0
    end

    private def valid_proc_parameter_type?(node : SyntaxNode) : Bool
      case node.kind
      when .path?
        valid_path?(node)
      when .nilable_type?
        # The completed-tree owner validator resolves this one child and
        # narrows it to Path. Here we check the local single-child form only.
        node.children.size == 1
      else
        false
      end
    end

    private def valid_path?(node : SyntaxNode) : Bool
      node.kind.path? && !node.children.empty?
    end

    private def valid_parameter_type_gap?(name_span : SourceSpan, restriction_span : SourceSpan) : Bool
      return false unless name_span.end_byte < restriction_span.start_byte

      cursor = name_span.end_byte
      while cursor < restriction_span.start_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return false unless cursor < restriction_span.start_byte && @revision.byte_at(cursor) == ':'.ord.to_u8

      cursor += 1
      while cursor < restriction_span.start_byte
        byte = @revision.byte_at(cursor)
        return false unless byte.in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def gap_has_exact_delimiter?(start_byte : Int64, end_byte : Int64, delimiter : UInt8) : Bool
      return false if start_byte > end_byte
      found = false
      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        if byte.in?(0x20_u8, 0x09_u8)
          cursor += 1
          next
        end
        return false if found || byte != delimiter
        found = true
        cursor += 1
      end
      found
    end

    private def horizontal_gap_only?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def parameter_name_valid?(name : String) : Bool
      name != "_" && !Lexer::KEYWORDS.includes?(name) && !name.ends_with?('?') && !name.ends_with?('!') &&
        @layout.valid_identifier_spelling?(name, allow_suffix: false)
    end

    private def empty_metadata?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
        node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.header_span.nil? && node.block_parameters.empty?
    end
  end
end
