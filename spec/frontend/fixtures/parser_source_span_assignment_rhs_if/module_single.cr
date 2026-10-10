module AssignmentRhsIfModuleProbe
  def self.value_for(flag : Bool) : Int32
    value = if flag
      1
    else
      2
    end
  end
end
