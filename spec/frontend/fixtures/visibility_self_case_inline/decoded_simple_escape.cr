module CharacterLiteralSourceShape
    private def self.decoded_simple_escape(byte : UInt8) : UInt8?
      case byte
      when 0x5c_u8 then 0x5c_u8 # \\
      when 0x27_u8 then 0x27_u8 # \'
      when 0x61_u8 then 0x07_u8 # \a
      when 0x62_u8 then 0x08_u8 # \b
      when 0x65_u8 then 0x1b_u8 # \e
      when 0x66_u8 then 0x0c_u8 # \f
      when 0x6e_u8 then 0x0a_u8 # \n
      when 0x72_u8 then 0x0d_u8 # \r
      when 0x74_u8 then 0x09_u8 # \t
      when 0x76_u8 then 0x0b_u8 # \v
      when 0x30_u8 then 0x00_u8 # \0
      else              nil
      end
    end
end
