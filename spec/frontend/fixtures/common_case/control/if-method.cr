class CaseArmControlProbe
  def run(flag : Bool) : Int32
    case flag
    when true
        if flag
          1
        else
          2
        end
    else
      0
    end
  end
end
