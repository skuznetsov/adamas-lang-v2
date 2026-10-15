module TupleLiteralFixture
  PAIR = {1, 2}
  TEXT = "literal braces {3, 4}"

  # Comment braces {5, 6} are not syntax.

  class Box
    LABEL = 40

    def ordinary
      {1, 2}
    end

    def nested
      {1, {2, 3}}
    end

    def singleton
      {1}
    end

    def trailing_singleton
      {1}
    end

    def multiline
      {
        1,
        2,
      }
    end

    def trivia_prefix
      text = "string braces {3, 4}"
      # comment braces {5, 6}
      {7, 8}
    end

    def char_prefix
      'a'
      '\n'
      {9, 10}
    end

    def block_control
      consume do
        11
      end
    end
  end
end
