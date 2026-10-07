module EmptyTypedArrayConsumerProbe
  class Holder
    def consume(value : Array(Int32)) : Int32
      0
    end

    def defaulted(value : Array(Int32) = [] of Int32) : Array(Int32)
      value
    end

    def call_argument : Int32
      consume([] of Int32)
    end

    def returned : Array(Int32)
      return [] of Int32
    end

    def assigned : Array(Int32)
      values = [] of Int32
      values
    end

    def parenthesized : Array(Int32)
      ([] of Int32)
    end

    def condition : Bool
      if [] of Bool
        true
      else
        false
      end
    end

    def unless_condition : Bool
      unless [] of Bool
        false
      else
        true
      end
    end

    def indexed(values : Array(Int32)) : Int32
      values[0]
    end
  end
end
