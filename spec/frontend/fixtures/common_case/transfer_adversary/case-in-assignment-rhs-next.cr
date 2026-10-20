class CaseAssignmentTransferUnsupportedProbe
  def run(flag : Bool) : Int32
    while flag
      result = case flag
        when true
          next
        else
          1
        end
      result
    end
    0
  end
end
