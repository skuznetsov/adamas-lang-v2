class NominalEmptyElse
  def recover
    work
  rescue Error
    fallback
  else
  end
end
