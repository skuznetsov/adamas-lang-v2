class CaseConditionTransferUnsupportedProbe
  def run(flag : Bool) : Int32
    while flag
      if case flag
        when true
          break
        else
          false
        end
        1
      else
        0
      end
    end
    0
  end
end
