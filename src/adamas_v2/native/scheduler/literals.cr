module AdamasV2
  private class SchedulerProgram
    private def signed_word(bits : UInt64) : String
      value = bits.to_i32!
      value == Int32::MIN ? "INT32_MIN" : value.to_s
    end

    private def number_value(node : SyntaxNode) : Value
      if literal = node.integer_literal
        if value = literal.int32_value
          return Value.new(signed_word(value.to_u64!), Kind::Int)
        end
        name = case literal.kind
               when .hex_u_int8?, .decimal_u_int8?   then "UInt8"
               when .hex_u_int32?, .decimal_u_int32? then "UInt32"
               when .hex_u_int64?, .decimal_u_int64? then "UInt64"
               when .hex_int64?, .decimal?           then "Int64"
               else                                       reject(node, "invalid scheduled integer")
               end
        bits = literal.value.to_u64!
      elsif literal = node.float_literal
        # No arithmetic or external input can introduce new float bits.
        # Equality and formatting share one representation for both zeroes.
        raw = literal.raw_spelling.sub(/_?f(32|64)\z/, "").delete('_')
        if literal.kind.float32?
          name = "Float32"
          f = raw.to_f32?
          reject(node, "expected a finite Float32") unless f && f.finite?
          bits = f.zero? ? 0_u64 : f.unsafe_as(UInt32).to_u64
        else
          name = "Float64"
          f = raw.to_f64?
          reject(node, "expected a finite Float64") unless f && f.finite?
          bits = f.zero? ? 0_u64 : f.unsafe_as(UInt64)
        end
        spelling = @float_spellings[name][bits] ||= bits.zero? ? "0.0" : f.to_s
        @float_lengths[node.ref] = spelling.bytesize
      else
        reject(node, "invalid scheduled number")
      end
      kind = @types[name]
      Value.new(Array.new(kind.width) { |i| signed_word(bits >> (i * 32)) }, kind)
    end

    private def text_value(node : SyntaxNode) : Value
      if node.kind.char_literal?
        char = node.value.not_nil!
        reject(node, "expected one decoded character") unless char.size == 1
        return Value.new(char[0].ord.to_s, @types["Char"])
      end
      # Strings are closed literal values. Distinct decoded contents get
      # distinct integer identities. No program pointer enters a channel.
      id = @strings[decoded_string(node)] ||= @strings.size + 1
      Value.new(id.to_s, @types["String"])
    end

    private def decoded_string(node : SyntaxNode) : String
      span = SourceSpan.new(@tree.revision, node.span.start_byte + 1, node.span.end_byte - 1)
      value = LexStringInterpolationKernel.decode_string_text(@tree.revision, span).value
      reject(node, "expected a plain string literal") unless value
      value
    end
  end
end
