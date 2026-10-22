class NominalCatchallThenTyped
  def recover
    work
  rescue
    fallback
  rescue Error
    typed_fallback
  end
end
