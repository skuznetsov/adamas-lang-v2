class MixedAssignmentIfProbe
  def self.first(flag : Bool, nested : Bool) : Int32
    value = if flag
      if nested
        1
      else
        2
      end
    else
      3
    end
    if flag
      value
    elsif nested
      4
    else
      5
    end
    value
  end

  def self.second(flag : Bool) : Int32
    if flag
      6
    elsif !flag
      7
    else
      8
    end
  end
end
