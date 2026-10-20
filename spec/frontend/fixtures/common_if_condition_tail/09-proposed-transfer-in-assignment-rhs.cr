class CommonIfTransferAssignmentRhs
  def run(flag : Bool) : Int32
    while true
      value = if flag
        break
      else
        0
      end
      value
    end
    0
  end
end
