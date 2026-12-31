module AdamasV2
  # Authenticates the four Proc-literal node shapes against one source
  # revision. Tree ownership and expression owner routes remain separate.
  private class ProcLiteralShapeValidator
    @layout : SyntaxSourceLayout
    @nodes : Array(SyntaxNode)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      source_layout : SyntaxSourceLayout? = nil,
    )
      @layout = source_layout || SyntaxSourceLayout.new(@revision, @nodes)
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
      unless empty_metadata?(node) && children.size >= 2 && children.first.kind.proc_literal_arrow? &&
             children[1...-1].all?(&.kind.proc_literal_parameter?) && children.last.kind.proc_literal_body? &&
             node.span.start_byte == children.first.span.start_byte &&
             node.span.end_byte == children.last.span.end_byte &&
             child_spans_ordered?(children) &&
             valid_parameter_list_layout?(children)
        raise ArgumentError.new("ProcLiteral requires an exact arrow, optional typed parameters, and an ordered delimited body")
      end

      names = [] of String
      inferred_parameter = false
      children[1...-1].each do |parameter|
        name = parameter.name
        unless name && parameter_name_valid?(name) && !names.includes?(name)
          raise ArgumentError.new("ProcLiteral parameter names must be unique ordinary identifiers")
        end
        names << name
        inferred_parameter = true if parameter.children.empty?
      end
      unless names.size == children.size - 2
        raise ArgumentError.new("ProcLiteral parameter names must be unique ordinary identifiers")
      end
      if inferred_parameter && (!@layout.experimental_adamas? || children.size != 3)
        raise ArgumentError.new("inferred ProcLiteralParameter requires one unary parameter in the experimental Adamas profile")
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

      if parameters.empty?
        empty_close_end = empty_parameter_close_end(arrow.span.end_byte, body.span.start_byte)
        separator_start = empty_close_end || arrow.span.end_byte
        return valid_header_separator_gap?(separator_start, body.span.start_byte)
      end

      first_parameter = parameters.first?
      last_parameter = parameters.last?
      return false unless first_parameter && last_parameter

      return false unless gap_has_exact_delimiter?(arrow.span.end_byte, first_parameter.span.start_byte, '('.ord.to_u8)

      index = 1
      while index < parameters.size
        previous = parameters[index - 1]
        current = parameters[index]
        return false unless gap_has_exact_delimiter?(previous.span.end_byte, current.span.start_byte, ','.ord.to_u8)
        index += 1
      end

      closing_end = closing_parenthesis_end(last_parameter.span.end_byte, body.span.start_byte)
      !!(closing_end && valid_header_separator_gap?(closing_end, body.span.start_byte))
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
      if children.empty?
        unless @layout.experimental_adamas? && empty_parameter_metadata?(node) && name &&
               parameter_name_valid?(name) && name_span && @layout.span_matches?(name_span, name) &&
               node.span.start_byte == name_span.start_byte && node.span.end_byte == name_span.end_byte
          raise ArgumentError.new("inferred ProcLiteralParameter requires one exact ordinary name in the experimental Adamas profile")
        end
        return
      end

      restriction = children.first?
      unless empty_parameter_metadata?(node) && children.size == 1 && restriction &&
             name && parameter_name_valid?(name) && name_span && @layout.span_matches?(name_span, name) &&
             node.span.start_byte == name_span.start_byte && node.span.end_byte == restriction.span.end_byte &&
             valid_proc_parameter_type?(restriction) && valid_parameter_type_gap?(name_span, restriction.span)
        raise ArgumentError.new("ProcLiteralParameter requires one exact ordinary name and recursive type restriction")
      end
    end

    private def empty_parameter_metadata?(node : SyntaxNode) : Bool
      node.value.nil? && node.integer_literal.nil? && node.call_form.nil? && !node.path_is_absolute &&
        !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
        node.header_span.nil? && node.block_parameters.empty?
    end

    private def validate_body!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      bounds = proc_body_content_bounds(node)
      unless empty_metadata?(node) && bounds && valid_body_children_layout?(node, children, bounds[0], bounds[1])
        raise ArgumentError.new("ProcLiteralBody requires ordered source-owned statements inside exact delimiters")
      end
    end

    private def proc_body_content_bounds(body : SyntaxNode) : Tuple(Int64, Int64)?
      return nil if body.span.end_byte <= body.span.start_byte

      if @revision.byte_at(body.span.start_byte) == '{'.ord.to_u8
        return nil if body.span.end_byte < body.span.start_byte + 2
        return nil unless @revision.byte_at(body.span.end_byte - 1) == '}'.ord.to_u8
        return {body.span.start_byte + 1, body.span.end_byte - 1}
      end

      return nil if body.span.end_byte < body.span.start_byte + 5
      return nil unless exact_keyword_span?(body.span.start_byte, "do")
      closing_start = body.span.end_byte - "end".bytesize
      return nil unless exact_keyword_span?(closing_start, "end")

      {body.span.start_byte + "do".bytesize, closing_start}
    end

    private def exact_keyword_span?(start_byte : Int64, spelling : String) : Bool
      end_byte = start_byte + spelling.bytesize
      span = SourceSpan.new(@revision, start_byte, end_byte)
      @layout.span_matches?(span, spelling) && @layout.keyword_matches_at?(start_byte, spelling)
    end

    private def empty_parameter_close_end(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte > end_byte

      cursor = start_byte
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return nil unless cursor < end_byte && @revision.byte_at(cursor) == '('.ord.to_u8
      cursor += 1
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return nil unless cursor < end_byte && @revision.byte_at(cursor) == ')'.ord.to_u8

      cursor + 1
    end

    private def closing_parenthesis_end(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte > end_byte

      cursor = start_byte
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return nil unless cursor < end_byte && @revision.byte_at(cursor) == ')'.ord.to_u8

      cursor + 1
    end

    private def valid_header_separator_gap?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte

      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        if byte.in?(0x20_u8, 0x09_u8, '\n'.ord.to_u8)
          cursor += 1
        elsif byte == '\r'.ord.to_u8
          return false unless cursor + 1 < end_byte && @revision.byte_at(cursor + 1) == '\n'.ord.to_u8
          cursor += 2
        elsif byte == '#'.ord.to_u8
          cursor += 1
          while cursor < end_byte && !@revision.byte_at(cursor).in?('\r'.ord.to_u8, '\n'.ord.to_u8)
            cursor += 1
          end
          return false if cursor == end_byte
        else
          return false
        end
      end
      true
    end

    private def valid_body_children_layout?(body : SyntaxNode, children : Array(SyntaxNode), content_start : Int64, content_end : Int64) : Bool
      cursor = content_start
      children.each_with_index do |child, index|
        return false unless child.span.start_byte >= cursor && child.span.end_byte <= content_end
        return false unless valid_body_gap?(cursor, child.span.start_byte, index > 0)
        # Adjacent Break/Next call-style payloads own their closing `)` in
        # the cursor but intentionally omit it from the transfer node span.
        consumed_end = @layout.expression_consumed_end(child, @nodes)
        return false unless consumed_end && consumed_end >= child.span.end_byte && consumed_end <= content_end
        cursor = consumed_end
      end
      valid_body_gap?(cursor, content_end, false)
    end

    private def valid_body_gap?(start_byte : Int64, end_byte : Int64, require_separator : Bool) : Bool
      return false if start_byte > end_byte
      separator = false
      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        if byte.in?(0x20_u8, 0x09_u8)
          cursor += 1
        elsif byte == ';'.ord.to_u8
          separator = true
          cursor += 1
        elsif byte == '\n'.ord.to_u8
          separator = true
          cursor += 1
        elsif byte == '\r'.ord.to_u8
          return false unless cursor + 1 < end_byte && @revision.byte_at(cursor + 1) == '\n'.ord.to_u8
          separator = true
          cursor += 2
        elsif byte == '#'.ord.to_u8
          cursor += 1
          while cursor < end_byte && !@revision.byte_at(cursor).in?('\r'.ord.to_u8, '\n'.ord.to_u8)
            cursor += 1
          end
          return false if cursor == end_byte
        else
          return false
        end
      end
      !require_separator || separator
    end

    private def valid_proc_parameter_type?(node : SyntaxNode) : Bool
      node.kind.common_type_root?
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
