class NominalMalformedRescueColon
  def recover
    work
  rescue :
    fallback
  end
end
