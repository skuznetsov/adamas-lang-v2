module AdamasV2
  private class SchedulerProgram
    @parse_float = false
    @parse_string = false
    @parse_slice = false

    private def parser_call?(node : SyntaxNode) : Bool
      node.name.in?("parse_int", "parse_float") && !callable_named?(node.name.not_nil!)
    end

    private def parse_number(node : SyntaxNode, args : Array(SyntaxNode), allow_outcome : Bool) : Value
      reject(node, "#{node.name} requires one input") unless args.size == 1
      reject(node, "#{node.name} requires match or try") unless allow_outcome
      unless @types[type_key(node, Kind::ParseError.name)]? == Kind::ParseError
        reject(node, "#{node.name} requires the built-in ParseError")
      end
      operand = args.first
      floating = node.name == "parse_float"
      @parse_float ||= floating
      kind = outcome_type(Kind::ParseError, floating ? @types["Float64"] : Kind::Int)
      if slice_operand?(operand)
        view = byte_slice(operand)
        @parse_slice = true
        output(node, kind) do |dst|
          "#{select_owner(view.backing)}ad_parse_slice(r, t, #{view.code}, #{view.words[1]}, #{floating ? 1 : 0}, #{dst});"
        end
      else
        value = expression(operand)
        reject(operand, "#{node.name} requires String or Slice(UInt8)") unless value.kind == @types["String"]
        @parse_string = true
        output(node, kind) do |dst|
          "ad_parse_string(r, t, #{value.code}, #{floating ? 1 : 0}, #{dst});"
        end
      end
    end

    private def emit_parsers(io : IO) : Nil
      return unless @parse_slice || @parse_string
      if @parse_float
        io << "#define AD_PARSE_FLOAT 1\n"
        io << {{ read_file("#{__DIR__}/float_math.c") }} << "\n"
      end
      io << {{ read_file("#{__DIR__}/parse.c") }} << "\n"
      return unless @parse_string
      # String values are interned IDs. Keep the byte extent explicit,
      # including embedded zeroes, and never materialize a task buffer.
      # The x86 ELF proof requires PC-relative references to the start
      # of a read-only section. Preserve that shape for every literal.
      io << <<-C
        #if (defined(__linux__) || AD_FREESTANDING) && defined(__x86_64__)
        #define AD_PARSE_TEXT(id) __attribute__((aligned(1), section(".rodata.ad_parse_text_" #id)))
        #else
        #define AD_PARSE_TEXT(id) __attribute__((aligned(1)))
        #endif

        C
      @strings.each do |value, id|
        next if value.empty?
        io << "static const uint8_t ad_parse_text_#{id}[] AD_PARSE_TEXT(#{id}) = {"
        value.to_slice.each { |byte| io << byte.to_i << ',' }
        io << "};\n"
      end
      io << "AD_PARSE_DISPATCH static void ad_parse_string(ad_run *r, ad_task *t, int id, int floating, int dst) {\n"
      io << "  if (!ad_local(dst) || dst > AD_LOCALS - 3) { ad_fail(r, AD_INVALID, dst); return; }\n"
      io << "  const uint8_t *p; int n;\n  switch (id) {\n"
      @strings.each do |value, id|
        symbol = value.empty? ? "NULL" : "ad_parse_text_#{id}"
        io << "  case #{id}: p = #{symbol}; n = #{value.bytesize}; break;\n"
      end
      io << "  default: ad_fail(r, AD_INVALID, id); return;\n  }\n"
      io << "  ad_parse_number(p, n, floating, &t->v[dst]);\n}\n"
    end
  end
end
