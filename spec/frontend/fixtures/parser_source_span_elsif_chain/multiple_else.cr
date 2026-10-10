class IfChainMultipleElsePin
  def classify(first : Bool, second : Bool) : Int32
    if first
      1
    elsif second
      2
    elsif !first
      3
    else
      4
    end
  end
end
