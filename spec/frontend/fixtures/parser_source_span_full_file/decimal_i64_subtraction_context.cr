class DecimalI64SubtractionContextPin
  def subtract_zero
    1 - 0_i64
  end

  def add_zero
    1 + 0_i64
  end

  def subtract_negative_minimum
    1 - -9223372036854775808_i64
  end
end
