class IfChainSingleElsePin
  def classify(flag : Bool) : Int32
    if flag
      1
    elsif !flag
      2
    else
      3
    end
  end
end
