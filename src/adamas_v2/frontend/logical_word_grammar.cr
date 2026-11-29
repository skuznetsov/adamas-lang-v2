module AdamasV2
  # Shared byte boundary for a contextual word between two operands.
  private module LogicalWordGrammar
    def self.separated?(revision : SourceRevision, start_byte : Int64, end_byte : Int64) : Bool
      return false unless start_byte > 0 && end_byte < revision.byte_size
      return false unless revision.byte_at(start_byte - 1).in?(0x20_u8, 0x09_u8)

      case revision.byte_at(end_byte)
      when 0x20_u8, 0x09_u8, 0x0a_u8
        true
      when 0x0d_u8
        end_byte + 1 < revision.byte_size && revision.byte_at(end_byte + 1) == 0x0a_u8
      else
        false
      end
    end

    # Source indexes need the operand-slot role of each word while scanning
    # unrelated names in the same file. Derive the role from the exact
    # source gap of each logical node and authenticate it as a code token.
    def self.source_starts(layout : SyntaxSourceLayout, nodes : Array(SyntaxNode)) : Set(Int64)
      starts = Set(Int64).new
      nodes.each do |node|
        word = case node.kind
               when .and? then "and"
               when .or?  then "or"
               else            next
               end
        next unless node.children.size == 2
        left = nodes[node.children[0].index.to_i32]
        right = nodes[node.children[1].index.to_i32]
        if (left_end = layout.expression_consumed_end(left, nodes)) &&
           (start = layout.logical_word_start(word, left_end, right.span.start_byte))
          starts << start
        end
      end
      starts
    end
  end
end
