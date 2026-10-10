class BreakNextCallbackNotPin
  def inspect(spelling : String)
    !spelling.each_byte do |byte|
      next if byte == 95
    end
    true
  end
end
