class DirectSelfCaseProbe
  def self.route(value : Int32) : Int32
    if value == 1
      case value
      when 1
        1
      else
        0
      end
    end
  end
end
