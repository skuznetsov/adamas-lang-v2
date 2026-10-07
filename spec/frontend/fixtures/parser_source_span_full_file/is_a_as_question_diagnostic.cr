class IsAAsQuestionDiagnostic
  def cast(value)
    value.is_a?(Item).as?(Other)
  end
end
