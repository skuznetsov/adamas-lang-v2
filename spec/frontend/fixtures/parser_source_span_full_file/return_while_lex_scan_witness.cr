class ReturnWhileLexScanWitness
    def self.malformed_finish_byte(bytes : Bytes, start_byte : Int32) : Int32
      cursor = start_byte + 1
      while cursor < bytes.size
        if bytes[cursor] == 0x5c_u8
          cursor += 1
          cursor += scalar_width(bytes[cursor]) if cursor < bytes.size
        elsif bytes[cursor] == 0x27_u8
          return cursor + 1
        else
          cursor += scalar_width(bytes[cursor])
        end
      end
      bytes.size
    end

end
