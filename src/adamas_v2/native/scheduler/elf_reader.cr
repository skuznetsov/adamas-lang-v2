require "set"

module AdamasV2
  class SchedulerElfProof
    class Invalid < Exception
    end

    # The compiler owns the input. Parse its ELF container independently of
    # objdump, then require the disassembler to cover the identical text bytes.
    class Reader
      record Section, index : Int32, name : String, kind : Int64, flags : Int64,
        offset : Int64, size : Int64, link : Int64, info : Int64, align : Int64, entsize : Int64 do
        def code? : Bool
          flags == 6
        end

        def readonly? : Bool
          kind == 1 && (flags & 2) != 0 && (flags & 5) == 0
        end
      end

      record ElfSymbol, name : String, bind : Int32, kind : Int32, section : Int32,
        value : Int64, size : Int64
      record Reloc, section : Int32, offset : Int64, kind : Int64, symbol : Int32, addend : Int64
      record Insn, section : Int32, offset : Int64, size : Int32, op : String, args : String do
        def finish : Int64
          offset + size
        end
      end

      getter sections = [] of Section
      getter symbols = [] of ElfSymbol
      getter relocs = {} of Tuple(Int32, Int64) => Reloc
      getter instructions = {} of Tuple(Int32, Int64) => Insn
      getter functions = {} of Tuple(Int32, Int64) => ElfSymbol
      getter bytes : Bytes
      getter x86 : Bool
      getter freestanding : Bool

      @ranges = [] of Tuple(Int64, Int64)
      @symbol_table : Section? = nil

      def initialize(@bytes : Bytes, @x86 : Bool, @freestanding : Bool = false)
      end

      def fail!(reason : String) : NoReturn
        raise Invalid.new(reason)
      end

      private def bounds(off : Int64, size : Int64) : Nil
        fail!("object range outside file") if off < 0 || size < 0 || off > @bytes.size || size > @bytes.size - off
      end

      private def range!(off : Int64, size : Int64) : Nil
        bounds(off, size)
        return if size == 0
        last = off + size
        fail!("overlapping object ranges") if @ranges.any? { |a, b| off < b && a < last }
        @ranges << {off, last}
      end

      def u8(off : Int64) : Int32
        bounds(off, 1)
        @bytes[off].to_i
      end

      def u16(off : Int64) : Int32
        u8(off) | (u8(off + 1) << 8)
      end

      def u32(off : Int64) : Int64
        u16(off).to_i64 | (u16(off + 2).to_i64 << 16)
      end

      def signed64(off : Int64) : Int64
        (u32(off).to_u64 | (u32(off + 4).to_u64 << 32)).to_i64!
      end

      private def u64(off : Int64) : Int64
        value = signed64(off)
        fail!("oversized object value") if value < 0
        value
      end

      def byte(section : Int32, off : Int64) : Int32
        s = @sections[section]
        fail!("instruction outside section") if off < 0 || off >= s.size
        u8(s.offset + off)
      end

      def word(section : Int32, off : Int64) : Int64
        s = @sections[section]
        fail!("instruction outside section") if off < 0 || off > s.size - 4
        u32(s.offset + off)
      end

      private def string_at(s : Section, index : Int64) : String
        fail!("invalid string index") if index < 0 || index >= s.size
        first = s.offset + index
        pos = first
        while pos < s.offset + s.size && u8(pos) != 0
          c = u8(pos)
          fail!("invalid ELF name") unless (48..57).includes?(c) || (65..90).includes?(c) ||
                                           (97..122).includes?(c) || [36, 46, 95, 45].includes?(c)
          pos += 1
        end
        fail!("unterminated ELF string") if pos == s.offset + s.size
        String.new(@bytes[first, pos - first])
      end

      def parse! : Nil
        bounds(0, 64)
        osabi_ok = @freestanding ? u8(7) == 0 : {0, 3}.includes?(u8(7))
        fail!("expected ELF64 little-endian relocatable object") unless u32(0) == 0x464c457f && u8(4) == 2 && u8(5) == 1 && u8(6) == 1 &&
                                                                        osabi_ok && u8(8) == 0 && u16(16) == 1 &&
                                                                        u16(18) == (@x86 ? 62 : 183) && u32(20) == 1
        (9...16).each { |i| fail!("unsupported ELF identification") unless u8(i.to_i64) == 0 }
        fail!("unsupported ELF header") unless u64(24) == 0 && u64(32) == 0 && u32(48) == 0 &&
                                               u16(52) == 64 && u16(54) == 0 && u16(56) == 0 && u16(58) == 64
        shoff, count, names = u64(40), u16(60), u16(62)
        fail!("invalid section table") if count < 2 || names == 0 || names >= count || shoff % 8 != 0
        range!(0, 64)
        range!(shoff, count.to_i64 * 64)
        raw = [] of Section
        name_indices = [] of Int64
        count.times do |i|
          p = shoff + i * 64_i64
          name_indices << u32(p)
          kind, flags, address = u32(p + 4), u64(p + 8), u64(p + 16)
          off, size = u64(p + 24), u64(p + 32)
          link, info, align, entsize = u32(p + 40), u32(p + 44), u64(p + 48), u64(p + 56)
          fail!("nonzero section address") unless address == 0
          fail!("invalid section alignment") unless align == 0 || (align & (align - 1)) == 0
          if i == 0
            fail!("invalid null section") unless name_indices.last == 0 && kind == 0 && flags == 0 &&
                                                 off == 0 && size == 0 && link == 0 && info == 0 && align == 0 && entsize == 0
          elsif kind == 8
            fail!("unproved writable storage") unless size == 0
          else
            range!(off, size)
          end
          raw << Section.new(i, "", kind, flags, off, size, link, info, align, entsize)
        end
        strings = raw[names]
        fail!("invalid section names") unless strings.kind == 3 && strings.flags == 0 && strings.size > 0 &&
                                              u8(strings.offset) == 0
        raw.each_with_index do |s, i|
          name = string_at(strings, name_indices[i])
          @sections << Section.new(i, name, s.kind, s.flags, s.offset, s.size, s.link, s.info, s.align, s.entsize)
        end
        fail!("duplicate section name") unless @sections.map(&.name).uniq.size == @sections.size
        @sections.each do |s|
          next if s.index == 0
          case s.kind
          when 1
            if s.code?
              fail!("unsupported executable section") unless s.name.matches?(/\A\.text(?:\.[A-Za-z0-9_.]+)?\z/) && s.size > 0
              fail!("invalid instruction alignment") if !@x86 && s.size % 4 != 0
            elsif s.readonly?
              fail!("unsupported read-only section") unless s.name.matches?(/\A\.rodata(?:\.[A-Za-z0-9_.]+)?\z/) &&
                                                            {2_i64, 0x12_i64, 0x22_i64, 0x32_i64}.includes?(s.flags)
            else
              fail!("unsupported data section") unless (s.name == ".note.GNU-stack" && s.flags == 0 && s.size == 0) ||
                                                       (s.name == ".comment" && s.flags == 0x30) ||
                                                       (s.name == ".data" && s.flags == 3 && s.size == 0)
            end
          when 2
            fail!("invalid symbol table") unless s.name == ".symtab" && s.flags == 0 && !@symbol_table &&
                                                 s.entsize == 24 && s.size % 24 == 0
            @symbol_table = s
          when 3
            fail!("invalid string table") unless s.flags == 0 && [".strtab", ".shstrtab"].includes?(s.name)
          when 4
            fail!("invalid relocation section") unless s.flags == 0x40 && s.entsize == 24 && s.size % 24 == 0 &&
                                                       s.info > 0 && s.info < @sections.size && @sections[s.info].code? && s.name.starts_with?(".rela.")
          when 8
            fail!("unsupported zero storage") unless s.size == 0 && s.name == ".bss" && s.flags == 3
          else
            fail!("unsupported ELF section #{s.name}")
          end
        end
        parse_symbols!
        parse_relocs!
      end

      private def parse_symbols! : Nil
        table = @symbol_table || fail!("missing symbol table")
        fail!("invalid symbol table link") unless table.link > 0 && table.link < @sections.size &&
                                                  @sections[table.link].kind == 3
        strings = @sections[table.link]
        fail!("invalid symbol strings") unless strings.size > 0 && u8(strings.offset) == 0
        n = table.size // 24
        fail!("invalid symbol partitions") if n < 2 || table.info < 1 || table.info > n
        names = Set(String).new
        n.times do |i|
          p = table.offset + i * 24
          name_index, info, other, section = u32(p), u8(p + 4), u8(p + 5), u16(p + 6)
          value, size = u64(p + 8), u64(p + 16)
          name = string_at(strings, name_index)
          bind, kind = info >> 4, info & 15
          fail!("unsupported symbol visibility") unless other == 0
          if i == 0
            fail!("invalid null symbol") unless name == "" && info == 0 && section == 0 && value == 0 && size == 0
          elsif i < table.info
            fail!("invalid local symbol") unless bind == 0
            if kind == 4
              fail!("invalid file symbol") unless section == 0xfff1 && value == 0 && size == 0
            elsif kind == 3
              fail!("invalid section symbol") unless section > 0 && section < @sections.size && value == 0 && size == 0
            else
              validate_defined!(name, kind, section, value, size)
            end
          elsif section == 0
            fail!("stack protector import in freestanding object") if @freestanding && name == "__stack_chk_guard"
            fail!("unproved import #{name}") unless !@x86 && name == "__stack_chk_guard" && bind == 1 &&
                                                    kind == 0 && value == 0 && size == 0 && names.add?(name)
          else
            fail!("unexpected global symbol #{name}") unless bind == 1 && kind == 2 && names.add?(name)
            validate_defined!(name, kind, section, value, size)
          end
          if kind == 2 && section > 0 && section < @sections.size
            key = {section, value}
            fail!("aliased function") if @functions.has_key?(key)
            @functions[key] = ElfSymbol.new(name, bind, kind, section, value, size)
          end
          @symbols << ElfSymbol.new(name, bind, kind, section, value, size)
        end
        @functions.values.group_by(&.section).each do |section, funcs|
          ordered = funcs.sort_by(&.value)
          ordered.each_with_index do |f, i|
            fail!("overlapping functions") if i > 0 && ordered[i - 1].value + ordered[i - 1].size > f.value
          end
        end
      end

      private def validate_defined!(name : String, kind : Int32, section : Int32, value : Int64, size : Int64) : Nil
        fail!("invalid symbol section") unless section > 0 && section < @sections.size
        s = @sections[section]
        fail!("symbol outside section") if value > s.size || size > s.size - value
        if kind == 2
          fail!("invalid function symbol") unless s.code? && size > 0 && value < s.size && !name.empty?
          fail!("unaligned function") if !@x86 && (value % 4 != 0 || size % 4 != 0)
        else
          # LLVM emits local constant-pool labels and AArch64 mapping symbols.
          fail!("unsupported local symbol #{name}") unless (kind == 0 || kind == 1) &&
                                                           (s.readonly? || (kind == 0 && s.code? && {"$x", "$d"}.includes?(name)) ||
                                                           (kind == 0 && s.name == ".comment" && name == "$d"))
        end
      end

      private def parse_relocs! : Nil
        table = @symbol_table.not_nil!
        @sections.select { |s| s.kind == 4 }.each do |s|
          fail!("invalid relocation symbol table") unless s.link == table.index
          target = @sections[s.info]
          (s.size // 24).times do |i|
            p = s.offset + i * 24
            off, info, addend = u64(p), signed64(p + 8), signed64(p + 16)
            symbol = (info.to_u64! >> 32).to_i64
            kind = info & 0xffffffff
            fail!("invalid relocation target") if symbol >= @symbols.size || off >= target.size
            key = {target.index, off}
            fail!("duplicate relocation") if @relocs.has_key?(key)
            @relocs[key] = Reloc.new(target.index, off, kind, symbol.to_i, addend)
          end
        end
      end

      def disassemble!(path : String, objdump : String) : Nil
        output = IO::Memory.new
        errors = IO::Memory.new
        status = Process.run(objdump, ["-d", "--disassemble-zeroes", File.expand_path(path)],
          env: {"LC_ALL" => "C"}, clear_env: true, output: output, error: errors)
        fail!("cannot disassemble object") unless status.success?
        # Bind the tool output to the same object bytes that were parsed.
        fail!("object changed during disassembly") unless File.read(path).to_slice == @bytes
        code = @sections.select(&.code?).to_h { |s| {s.name, s} }
        seen = Set(String).new
        cursors = {} of Int32 => Int64
        current = nil.as(Section?)
        output.to_s.each_line do |line|
          if heading = line.match(/\ADisassembly of section (.+):\z/)
            name = heading[1]
            fail!("unexpected disassembly section") unless code.has_key?(name) && seen.add?(name)
            current = code[name]
            cursors[current.index] = 0_i64
            next
          end
          next unless s = current
          next if line.strip.empty? || line.matches?(/\A[0-9a-f]+ <[^>]+>:\z/)
          m = line.match(/\A\s*([0-9a-f]+):\s+([^\t]+)\t([^\t ]+)(?:\t(.*))?\z/)
          fail!("unrecognized disassembly") unless m
          off = m[1].to_i64(16)
          fail!("incomplete disassembly coverage") unless off == cursors[s.index]
          raw = m[2].strip.split
          size = 0
          if @x86
            fail!("invalid instruction bytes") unless raw.size <= 15 && raw.all? { |b| b.matches?(/\A[0-9a-f]{2}\z/) }
            raw.each_with_index do |b, i|
              fail!("disassembly bytes differ") unless byte(s.index, off + i) == b.to_i(16)
            end
            size = raw.size
          else
            fail!("invalid instruction bytes") unless raw.size == 1 && raw.first.matches?(/\A[0-9a-f]{8}\z/)
            fail!("disassembly bytes differ") unless word(s.index, off) == raw.first.to_i64(16)
            size = 4
          end
          fail!("invalid instruction") if size == 0 || m[3].starts_with?(".") || m[3].includes?("unknown")
          insn = Insn.new(s.index, off, size, m[3], (m[4]? || "").strip)
          @instructions[{s.index, off}] = insn
          cursors[s.index] = insn.finish
        end
        fail!("missing executable section disassembly") unless seen.size == code.size &&
                                                               code.values.all? { |s| cursors[s.index]? == s.size }
      end
    end
  end
end
