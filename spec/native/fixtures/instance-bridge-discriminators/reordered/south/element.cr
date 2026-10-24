module South
  class Element
    def initialize(@payload : ::Int32)
    end

    def slide(distance : ::Int32) : ::Int32
      @payload + distance
    end
  end
end
