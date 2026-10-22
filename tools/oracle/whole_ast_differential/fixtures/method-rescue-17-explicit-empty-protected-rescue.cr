class ExplicitEmptyProtectedRescue
  def recover
    begin
    rescue Error
      fallback
    end
  end
end
