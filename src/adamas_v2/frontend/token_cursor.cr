module AdamasV2
  # Per-parse token position. Grammar code can request lookahead or consume
  # items, but cannot replace the backing sequence or set an absolute index.
  private class TokenCursor
    @items : Array(LexItem)
    @position : Int32

    def initialize(items : Array(LexItem))
      @items = items
      @position = 0
    end

    def current_item : LexItem?
      skip_horizontal_and_comments
      raw_item_at(0)
    end

    def current_token : LexToken?
      current_item.as?(LexToken)
    end

    def consume_item : LexItem
      item = current_item || raise ArgumentError.new("cannot consume at end of input")
      advance_raw(1)
      item
    end

    def raw_item_at(offset : Int32) : LexItem?
      return nil if offset < 0
      @items[@position + offset]?
    end

    def peek_after_ignored(offset : Int32) : LexItem?
      position = @position + offset
      while item = @items[position]?
        if ignored_trivia?(item)
          position += 1
        else
          return item
        end
      end
      nil
    end

    def skip_horizontal_and_comments : Nil
      while item = raw_item_at(0)
        if ignored_trivia?(item)
          advance_raw(1)
        else
          break
        end
      end
    end

    def advance_raw(count : Int32) : Nil
      raise ArgumentError.new("raw cursor advancement must be nonnegative") if count < 0
      @position = Math.min(@position + count, @items.size.to_i32)
    end

    private def ignored_trivia?(item : LexItem) : Bool
      if trivia = item.as?(LexTrivia)
        trivia.kind.horizontal_space? || trivia.kind.comment?
      else
        false
      end
    end
  end
end
