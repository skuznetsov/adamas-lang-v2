class FloorDivisionCandidateRed
  def run
    left = 60_u64
    right = 2_u64
    divisor = 3_u64
    factor = 4_u64
    result = left * right // divisor * factor
    result
  end
end
