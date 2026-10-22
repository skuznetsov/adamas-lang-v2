class NominalOrderedCatchall
  def recover
    work
  rescue ArgumentError
    first
  rescue IO::Error | Net::Error
    second
  rescue
    fallback
  end
end
