module EmptyTypedArrayConsumerProbe
  class Holder
    property values : Array(Int32) = [] of Int32

    def default_value(values : Array(Int32) = [] of Int32) : Array(Int32)
      values
    end

    def call_value : Array(Int32)
      consume([] of Int32)
    end

    def return_value : Array(Int32)
      return [] of Int32
    end

    def condition_value : Int32
      if [] of Bool
        1
      else
        0
      end
    end

    def when_value(flag : Bool) : Int32
      case flag
      when [] of Bool
        1
      else
        0
      end
    end

    def index_read(values : Array(Int32)) : Int32
      values[0]
    end
  end
end
