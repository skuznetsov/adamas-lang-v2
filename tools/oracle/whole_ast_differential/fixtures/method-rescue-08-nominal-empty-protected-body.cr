class NominalEmptyProtected
  def recover
  rescue Error
    fallback
  end
end
