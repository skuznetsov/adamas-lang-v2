class NominalBinderOnlyThenTypedRescue
  def recover
    work
  rescue ex
    handle(ex)
  rescue Error
    fallback
  end
end
