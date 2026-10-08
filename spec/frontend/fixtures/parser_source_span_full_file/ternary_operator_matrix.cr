class TernaryOperatorMatrix
  def or_condition(left : Bool, right : Bool, limit : Int32) : Bool
    left || right ? limit > 0 : false
  end

  def false_arm_association(first : Bool, second : Bool) : Bool
    first ? true : second ? false : true
  end

  def true_arm_association(first : Bool, second : Bool) : Bool
    first ? second ? true : false : true
  end

  def grouped_nested(first : Bool, second : Bool) : Bool
    first ? (second ? true : false) : false
  end

  def newline_after_question(flag : Bool) : Bool
    flag ?
      true : false
  end

  def newline_before_colon(flag : Bool) : Bool
    flag ? true
    : false
  end

  def newline_after_colon(flag : Bool) : Bool
    flag ? true :
      false
  end
end
