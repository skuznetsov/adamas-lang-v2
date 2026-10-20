class LeadingCaseProbe
  def value : Int32
    case 1
    when 1
      2
    else
      3
    end + 1
  end
end
