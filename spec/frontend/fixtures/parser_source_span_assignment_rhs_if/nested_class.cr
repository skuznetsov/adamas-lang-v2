class AssignmentRhsIfProbe
  def self.value_for(flag : Bool, nested : Bool) : Int32
    value = if flag
      if nested
        1
      else
        2
      end
    else
      3
    end
    value
  end
end
