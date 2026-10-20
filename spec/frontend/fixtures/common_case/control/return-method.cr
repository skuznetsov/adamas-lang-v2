class CaseArmControlProbe
  def run(flag : Bool) : Int32
    case flag
    when true
        return 1
    else
      0
    end
  end
end
