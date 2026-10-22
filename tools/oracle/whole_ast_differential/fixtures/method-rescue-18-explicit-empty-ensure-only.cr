class ExplicitEmptyEnsureOnly
  def recover
    begin
      work
    ensure
    end
  end
end
