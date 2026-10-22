class NominalExplicitThenOuterRescue
  def recover
    begin
      work
    rescue InnerError
      inside
    end
  rescue OuterError
    outside
  end
end
