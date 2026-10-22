class NominalAllClauses
  def recover
    before
    work
  rescue exception : Socket::Error | IO::Error
    first = exception
    second = exception
  else
    success_one
    success_two
  ensure
    cleanup_one
    cleanup_two
  end
end
