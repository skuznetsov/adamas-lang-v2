class NominalIfThenOuterClauses
  def recover
    if condition
      work
    else
      alternate
    end
  rescue Error
    fallback
  else
    success
  ensure
    cleanup
  end
end
