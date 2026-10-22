class NominalTypedUnbound
  def recover
    work
  rescue Error
    fallback
  end
end
