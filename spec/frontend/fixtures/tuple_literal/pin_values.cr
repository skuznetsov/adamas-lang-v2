module TupleLiteralPinValues
  PAIR = {1, 2}

  class Box
    def ordinary
      {3, 4}
    end

    def nested
      {5, {6, 7}}
    end

    def singleton
      {8}
    end

    def trailing
      {9}
    end

    def multiline
      {
        10,
        11,
      }
    end
  end
end
