class CaseArmControlLoopProbe
  def run(flag : Bool) : Int32
    while flag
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
      break
    end
    0
  end
end
