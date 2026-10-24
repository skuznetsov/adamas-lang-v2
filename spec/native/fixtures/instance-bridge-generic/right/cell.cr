module Right
  class Cell
    def initialize(@value : ::Int32)
    end

    def shift(delta : ::Int32) : ::Int32
      @value + delta
    end
  end
end
