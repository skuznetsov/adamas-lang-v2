class CaseArmControlLoopProbe
  def run(flag : Bool) : Int32
    while flag
      case flag
      when true
          return 1
      else
        0
      end
      break
    end
    0
  end
end
