class AssignmentRhsIfPostfixCompatibility
  def self.value_for(flag : Bool) : Bool?
    value = flag if flag
    value = flag unless flag
    value
  end
end
