class ProbeLocalPostfixControls
  def if_assignment(value : Int32, ready : Bool) : Int32
    result = value if ready
    result
  end

  def unless_assignment(value : Int32, ready : Bool) : Int32
    result = value unless ready
    result
  end
end
