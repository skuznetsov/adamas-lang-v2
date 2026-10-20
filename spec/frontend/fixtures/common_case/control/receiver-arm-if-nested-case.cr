class DirectSelfCaseProbe
  def self.route(value : Int32) : Int32
    case value
    when 0
      if value == 1
        case value
        when 2
          2
        else
          0
        end
      end
    else
      0
    end
  end
end
