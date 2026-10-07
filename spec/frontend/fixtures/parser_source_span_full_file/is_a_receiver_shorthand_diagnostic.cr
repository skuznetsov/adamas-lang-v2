class IsAReceiverShorthandDiagnostic
  def matches(values)
    values.select(&.is_a?(Item))
  end
end
