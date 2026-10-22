class NominalBinderOnly
  def recover
    work
  rescue exception
    exception
  end
end
