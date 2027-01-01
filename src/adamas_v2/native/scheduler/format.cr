module AdamasV2
  private class SchedulerProgram
    # These are the only widths in the scheduled numeric ABI. A literal
    # has its exact decimal length, a runtime integer has a width bound.
    private DECIMAL_BYTES = {"UInt8" => 3, "UInt32" => 10, "Int32" => 11, "Int64" => 20, "UInt64" => 20}

    protected getter float_spellings = {"Float32" => {} of UInt64 => String, "Float64" => {} of UInt64 => String}
    @float_formats = Set(String).new
    @float_lengths = {} of NodeRef => Int32

    private def format_call(node : SyntaxNode, args : Array(SyntaxNode), allow_outcome : Bool, refill : Int32?) : Value
      if node.name == "format_into"
        reject(node, "format_into requires a destination and one value") unless args.size == 2
      else
        reject(node, "format requires one value") unless args.size == 1
      end
      operand = args.pop
      source = expression(operand)
      return encode_text(node, operand, source, args, allow_outcome, refill) if source.kind == @types["String"]

      name = source.kind.name
      if limit = DECIMAL_BYTES[name]?
        size = operand.integer_literal.try(&.value.to_s.bytesize) || limit
        signed = source.kind.int? || source.kind == @types["Int64"]
        return buffer_result(node, args, allow_outcome, size, refill) do |owned, dst|
          "ad_decimal(r, t, #{numeric_bits(source)}, #{signed ? 1 : 0}, #{owned}, #{dst});"
        end
      end
      if @float_spellings.has_key?(name)
        @float_formats << name
        bound = @float_lengths[operand.ref]? || name
        return buffer_result(node, args, allow_outcome, bound, refill) do |owned, dst|
          "ad_format_#{name}(r, t, #{numeric_bits(source)}, #{owned}, #{dst});"
        end
      end
      reject(operand, "#{node.name} requires a number or String")
    end

    # Words are stored low first. Cast before shifting or widening so
    # the sign bit of a low word cannot overwrite the upper half.
    private def numeric_bits(source : Value) : String
      low = source.code
      return "(uint64_t)(int32_t)(#{low})" if source.kind.int?
      return "(uint8_t)(#{low})" if source.kind == @types["UInt8"]
      return "(uint32_t)(#{low})" if source.words.size == 1
      "(((uint64_t)(uint32_t)(#{source.words[1]}) << 32) | (uint32_t)(#{low}))"
    end

    # A sign, 17 significant digits, a point and an exponent such as e-324.
    private FLOAT64_BYTES = 24

    # Only parsed Float64 values can escape the closed literal domain.
    # The formatter then has to handle every finite binary64 value.
    private def emit_float_formatter(io : IO, name : String) : Nil
      if @parse_float && name == "Float64"
        io << {{ read_file("#{__DIR__}/float_output.c") }} << "\n"
        io << <<-C
          static void ad_format_Float64(ad_run *r, ad_task *t, uint64_t bits, int owned, int dst) {
              uint8_t text[#{FLOAT64_BYTES}];
              int n = ad_float_text(bits, text);
              if (n <= 0 || n > #{FLOAT64_BYTES}) { ad_fail(r, AD_INVALID, n); return; }
              volatile uint8_t *p = ad_buffer_begin(r, t, n, owned, dst);
              if (!p) return;
              for (int i = 0; i < n; ++i) p[i] = text[i];
              t->read_count = n;
          }

          C
        return
      end
      io << "static void ad_format_#{name}(ad_run *r, ad_task *t, uint64_t bits, int owned, int dst) {\n  switch (bits) {\n"
      @float_spellings[name].each do |bits, text|
        io << "  case UINT64_C(#{bits}): "
        emit_spelling(io, text)
        io << " return;\n"
      end
      io << "  default: ad_fail(r, AD_INVALID, 0);\n  }\n}\n"
    end
  end
end
