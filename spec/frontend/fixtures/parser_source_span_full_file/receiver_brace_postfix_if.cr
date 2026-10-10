class PostfixIfReceiverBrace
  def matches?(items : String) : Bool
    return true if items.any? { |byte| byte.zero? }
    false
  end
end
