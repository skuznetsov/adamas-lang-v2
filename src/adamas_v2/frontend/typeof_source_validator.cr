module AdamasV2
  # TypeOf is shared syntax in expression and type positions, but its operands
  # remain ordinary expressions. This validator authenticates the wrapper and
  # operand boundaries without introducing another expression parser.
  private class TypeOfSourceValidator
    @revision : SourceRevision
    @source_index : DelimitedListSourceIndex
    @layout : SyntaxSourceLayout
    @nodes : Array(SyntaxNode)

    def initialize(
      @revision : SourceRevision,
      @source_index : DelimitedListSourceIndex,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      unless facts.no_payload && facts.no_declaration_metadata && facts.no_call_metadata &&
             node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
             valid_source_frame?(node, children)
        raise ArgumentError.new("TypeOf requires an exact source-owned typeof(...) frame and ordered operands")
      end
    end

    private def valid_source_frame?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      start_byte = node.span.start_byte
      return false unless @source_index.keyword_at?(start_byte, "typeof")
      return false if children.empty?

      keyword_end = start_byte + "typeof".bytesize.to_i64
      open_byte = skip_horizontal_only(keyword_end)
      return false unless open_byte < @revision.byte_size && @revision.byte_at(open_byte) == '('.ord.to_u8

      close_byte = @source_index.matching_parenthesis_close_before?(open_byte, @revision.byte_size)
      return false unless close_byte && @source_index.valid_parenthesis_pair?(open_byte, close_byte)
      return false unless node.span.end_byte == close_byte + 1

      first = children.first
      last = children.last
      return false unless first && last && first.span.start_byte > open_byte && last.span.end_byte <= close_byte
      return false unless children.all? { |child| operand_kind?(child.kind) }
      return false unless @source_index.trivia_corridor?(open_byte + 1, first.span.start_byte)

      (1...children.size).each do |index|
        left = children[index - 1]
        right = children[index]
        left_end = consumed_end(left)
        return false unless left_end && left_end <= right.span.start_byte &&
                            @source_index.comma_gap?(left_end, right.span.start_byte, trailing: false)
      end

      last_end = consumed_end(last)
      !!(last_end && last_end <= close_byte &&
        @source_index.comma_gap?(last_end, close_byte, trailing: true))
    end

    private def consumed_end(node : SyntaxNode) : Int64?
      ending = @layout.expression_consumed_end(node, @nodes)
      return nil unless ending && node.span.end_byte <= ending && ending <= @revision.byte_size
      ending
    end

    private def operand_kind?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) || kind.assign? || kind.control_transfer?
    end

    private def skip_horizontal_only(start_byte : Int64) : Int64
      cursor = start_byte
      while cursor < @revision.byte_size && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end
  end
end
