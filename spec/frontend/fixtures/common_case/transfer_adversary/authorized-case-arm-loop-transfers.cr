class CaseArmTransferAuthorizedProbe
  def run(flag : Bool) : Int32
    while flag
      case flag
      when true
        break
      else
        next
      end
    end
    0
  end
end
