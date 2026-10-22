class NominalSiblingNestedOuterRescue
  def recover
    begin
      work
    rescue InnerError
      inside
    end
    after
  rescue OuterError
    outside
  end
end
