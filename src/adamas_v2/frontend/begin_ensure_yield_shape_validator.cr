module AdamasV2
  # Authenticates the source-owned keyword and positional arguments carried
  # by a Yield expression.
  private class YieldShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout
    @nodes : Array(SyntaxNode)

    def initialize(
      revision : SourceRevision,
      source_layout : SyntaxSourceLayout? = nil,
      nodes : Array(SyntaxNode) = [] of SyntaxNode,
    )
      @revision = revision
      @layout = source_layout || SyntaxSourceLayout.new(revision)
      @nodes = nodes
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      unless node.kind.yield? && plain_payload?(node)
        raise ArgumentError.new("Yield carries invalid declaration or call metadata")
      end

      header = node.header_span
      ending = node.end_span
      if header.nil? && ending.nil?
        validate_bare!(node, input.children)
      elsif header && ending
        validate_parenthesized!(node, input.children, header, ending)
      elsif header && ending.nil?
        validate_command!(node, input.children, header)
      else
        raise ArgumentError.new("Yield requires both its keyword and closing delimiter spans")
      end
    end

    private def validate_bare!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless children.empty? && @layout.keyword_span_matches?(node.span, "yield")
        raise ArgumentError.new("bare Yield requires one exact source keyword and no arguments")
      end
    end

    private def validate_parenthesized!(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      header : SourceSpan,
      ending : SourceSpan,
    ) : Nil
      unless @layout.keyword_span_matches?(header, "yield") &&
             node.span.start_byte == header.start_byte && node.span.end_byte == ending.end_byte &&
             ending.end_byte == ending.start_byte + 1 &&
             @revision.byte_at(header.end_byte) == '('.ord.to_u8 &&
             @revision.byte_at(ending.start_byte) == ')'.ord.to_u8
        raise ArgumentError.new("Yield requires its exact keyword, parentheses, and full source extent")
      end

      unless children.all? { |child| SyntaxNodeExpressionValidator.ordinary_expression_kind?(child.kind) }
        raise ArgumentError.new("Yield arguments must be ordinary expression children")
      end

      cursor = header.end_byte + 1
      close = ending.start_byte
      children.each_with_index do |child, index|
        unless child.span.start_byte >= cursor && child.span.end_byte <= close &&
               @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte) == child.span.start_byte
          raise ArgumentError.new("Yield argument order or leading delimiter gap is invalid")
        end
        cursor = child.span.end_byte

        if index + 1 < children.size
          cursor = require_comma!(cursor, close)
        end
      end

      if children.empty?
        unless @layout.skip_complete_syntax_trivia(cursor, close) == close
          raise ArgumentError.new("empty Yield argument list contains unrepresented source")
        end
      else
        after_children = @layout.skip_complete_syntax_trivia(cursor, close)
        if after_children == close
          # No trailing comma.
        elsif after_children && after_children < close && @revision.byte_at(after_children) == ','.ord.to_u8
          unless @layout.skip_complete_syntax_trivia(after_children + 1, close) == close
            raise ArgumentError.new("Yield trailing comma is not followed only by delimiter trivia")
          end
        else
          raise ArgumentError.new("Yield contains unrepresented source after its final argument")
        end
      end
    end

    private def validate_command!(node : SyntaxNode, children : Array(SyntaxNode), header : SourceSpan) : Nil
      refusal = "command Yield requires an exact source-owned keyword and ordered same-line positional arguments"
      argument_kinds_valid = children.all? do |child|
        child.kind.assign? || SyntaxNodeExpressionValidator.ordinary_expression_kind?(child.kind)
      end
      unless !children.empty? && @layout.keyword_span_matches?(header, "yield") &&
             node.span.start_byte == header.start_byte && argument_kinds_valid
        raise ArgumentError.new(refusal)
      end

      first = children.first
      first_gap_end = @layout.skip_horizontal_only(header.end_byte, first.span.start_byte)
      unless first.span.start_byte > header.end_byte && first_gap_end == first.span.start_byte
        raise ArgumentError.new(refusal)
      end

      cursor = header.end_byte
      last_consumed_end = header.end_byte
      children.each_with_index do |child, index|
        unless child.span.start_byte >= cursor &&
               @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte) == child.span.start_byte
          raise ArgumentError.new(refusal)
        end

        consumed_end = @layout.expression_consumed_end(child, @nodes)
        unless consumed_end && consumed_end >= child.span.end_byte && consumed_end <= node.span.end_byte
          raise ArgumentError.new(refusal)
        end
        last_consumed_end = consumed_end

        if index + 1 < children.size
          cursor = require_command_comma!(consumed_end, node.span.end_byte, refusal)
        end
      end

      unless node.span.end_byte == last_consumed_end
        raise ArgumentError.new(refusal)
      end
    end

    private def require_command_comma!(start : Int64, close : Int64, refusal : String) : Int64
      comma = @layout.skip_horizontal_only(start, close)
      unless comma && comma < close && @revision.byte_at(comma) == ','.ord.to_u8
        raise ArgumentError.new(refusal)
      end
      comma + 1
    end

    private def require_comma!(start : Int64, close : Int64) : Int64
      comma = @layout.skip_complete_syntax_trivia(start, close)
      unless comma && comma < close && @revision.byte_at(comma) == ','.ord.to_u8
        raise ArgumentError.new("Yield arguments require exact comma separators")
      end
      comma + 1
    end

    private def plain_payload?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.integer_literal.nil? && node.block_parameters.empty?
    end
  end
end
