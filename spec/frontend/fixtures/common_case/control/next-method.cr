class CaseArmControlProbe
  def run(flag : Bool) : Int32
    case flag
    when true
        next
    else
      0
    end
  end
end
