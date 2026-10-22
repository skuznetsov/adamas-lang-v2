class NominalDuplicateElse
  def recover
    work
  rescue Error
    fallback
  else
    success
  else
    duplicate
  end
end
