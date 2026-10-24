module Cabinet
  class Parcel
    def initialize(@contents : ::Int32)
    end

    def offset(step : ::Int32) : ::Int32
      @contents + step
    end
  end
end
