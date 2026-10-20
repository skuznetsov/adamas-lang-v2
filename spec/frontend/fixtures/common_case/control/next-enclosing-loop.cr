class CaseArmControlLoopProbe
  def run(flag : Bool) : Int32
    while flag
      case flag
      when true
          next
      else
        0
      end
      break
    end
    0
  end
end
