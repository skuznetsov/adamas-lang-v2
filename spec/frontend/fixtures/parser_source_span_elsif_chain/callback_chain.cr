class CallbackIfProbe
  def self.run(body : String) : Int32
    total = 0
    body.to_slice.each_with_index do |byte, index|
      if byte == 0x00_u8
        total = index
      elsif byte == 0x01_u8
        total = index + 1
      else
        total = index + 2
      end
    end
    total
  end
end
