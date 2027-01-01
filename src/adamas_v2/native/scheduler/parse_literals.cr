module AdamasV2
  # All scheduler profiles see the same unoptimized Clang constants. Check
  # each definition against the bytes interned by lowering, then admit its
  # single address use in the parser. No general global references.
  private class SchedulerParseLiterals
    @definitions = {} of String => String
    @available = Set(String).new

    def initialize(strings : Hash(String, Int32)?, @separate_sections = false)
      strings.try &.each do |value, id|
        next if value.empty?
        symbol = "@ad_parse_text_#{id}"
        @definitions[definition(symbol, value)] = symbol
      end
    end

    def accept?(line : String, caller : String) : Bool
      if caller.empty?
        symbol = @definitions.delete(line)
        return !!(symbol && @available.add?(symbol))
      end
      return false unless caller == "ad_parse_string"
      use = line.match(/\A  store ptr (@ad_parse_text_\d+), ptr %\d+, align 8\z/)
      !!(use && @available.delete(use[1]))
    end

    def complete? : Bool
      @definitions.empty? && @available.empty?
    end

    private def definition(symbol : String, value : String) : String
      String.build do |io|
        io << symbol << " = internal constant [" << value.bytesize << " x i8] "
        if value.to_slice.all?(&.zero?)
          io << "zeroinitializer"
        else
          io << "c\""
          value.each_byte do |byte|
            if byte == 92
              io << "\\\\"
            elsif 32 <= byte <= 126 && byte != 34
              io.write_byte(byte)
            else
              io << '\\' << byte.to_s(16, upcase: true).rjust(2, '0')
            end
          end
          io << '"'
        end
        io << %Q(, section ".rodata.#{symbol[1..]}") if @separate_sections
        io << ", align 1"
      end
    end
  end
end
