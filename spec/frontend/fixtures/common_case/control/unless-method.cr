class CaseArmControlProbe
  def run(flag : Bool) : Int32
    case flag
    when true
        unless flag
          1
        else
          2
        end
    else
      0
    end
  end
end
