class DirectSelfCaseProbe
  def self.value(value : Int32) : Int32
    case value
    when 0
      case value
      when 1
        42
      else
        43
      end
    else
      case value
      when 2
        44
      else
        0
      end
    end
  end
end
