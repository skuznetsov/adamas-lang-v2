class IfChainLexicalLookalikePin
  def classify(flag : Bool)
    marker = "elsif end"
    # The word elsif here is comment text, not a control token.
    if flag
      marker
    else
      "not elsif"
    end
  end
end
