class PostfixUnlessReceiverBrace
  def matches?(items : String) : Bool
    return false unless items.any? { |byte| byte.zero? }
    true
  end
end
