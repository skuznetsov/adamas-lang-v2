class NominalNestedExplicit
  def recover
    begin
      work
    rescue Error
      fallback
    end
    after
  end
end
