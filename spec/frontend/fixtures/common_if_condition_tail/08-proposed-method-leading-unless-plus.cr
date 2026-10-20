class CommonIfMethodLeadingUnlessTail
  def run(flag : Bool) : Int32
    unless flag
      2
    else
      1
    end + 1
  end
end
