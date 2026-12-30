require "set"
require "./kernel"

module AdamasV2
  # Checks the output of the trusted scheduler and scalar LLVM pipelines. This is not a
  # verifier for arbitrary machine code. The source restriction establishes
  # the semantics, and this check catches code generation and linkage effects.
  class SchedulerObjectProof
    GUARD         = "___stack_chk_guard"
    FAIL_HANDLER  = "___stack_chk_fail"
    EXCEPTION_SVC = 0xd4001001_u32
    FAILURE_TRAP  = 0xd4200020_u32
    BSD_CNEG      = 0xda803400_u32

    def self.verify!(path : String, entry : String, span : SourceSpan, imports : Set(String)) : Nil
      reason = begin
        failure(File.read(path).to_slice, entry, imports)
      rescue error : IO::Error
        "cannot read object"
      end
      if reason
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
          "cannot prove scheduler no alloc: #{reason}", span)
      end
    end

    # Scalar modules have no host calls, kernel helpers or canary handler.
    # The pinned LLVM backend lowers checked overflow to brk #1.
    def self.verify_scalar_module!(path : String, entry : String, span : SourceSpan) : Nil
      Parser.new(File.read(path).to_slice, nil, closed_scalar: true).check(entry)
    rescue error : Invalid | IO::Error
      raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
        "cannot prove module no alloc: #{error.message}", span)
    end

    # A nil scheduler profile is for structural probes only. Production passes the
    # observed kernel helper names, even when the set is empty.
    def self.failure(bytes : Bytes, entry : String, imports : Set(String)? = nil) : String?
      Parser.new(bytes, imports).check(entry)
      nil
    rescue error : Invalid
      error.message || "invalid object"
    end

    private class Invalid < Exception
    end

    private class Parser
      private record Section, name : String, segment : String, address : Int64,
        size : Int64, offset : Int64, reloc : Int64, count : Int64

      @sections = [] of Section
      @ranges = [] of Tuple(Int64, Int64)
      @symbols = [] of Tuple(Int32, Int32, Int64)
      @branch_relocs = Set(Int64).new

      @imports = {} of Int64 => String
      @used = Set(String).new
      @starts = Set(Int64).new
      @function_starts = [] of Int64
      @guard_pages = Set(Int64).new
      @guard_loads = Set(Int64).new
      @failures = Set(Int64).new
      @branch_targets = [] of Tuple(Int64, Int64)
      @handler : Int64? = nil
      @handler_index : Int64? = nil
      @helpers = {} of Int64 => String
      @helper_names = Set(String).new
      @named_starts = {} of Int64 => String
      @svc_sites = Set(Int64).new
      @template_interiors = Set(Int64).new

      def initialize(@bytes : Bytes, @allowed : Set(String)?, *, @closed_scalar : Bool = false)
      end

      private def fail!(reason : String) : NoReturn
        raise Invalid.new(reason)
      end

      private def bounds(off : Int64, size : Int64) : Nil
        fail!("object range outside file") if off < 0 || size < 0 || off > @bytes.size || size > @bytes.size - off
      end

      private def range!(off : Int64, size : Int64) : Nil
        bounds(off, size)
        return if size == 0
        last = off + size
        if @ranges.any? { |a, b| off < b && a < last }
          fail!("overlapping object ranges")
        end
        @ranges << {off, last}
      end

      private def u8(off : Int64) : Int32
        bounds(off, 1)
        @bytes[off].to_i
      end

      private def u16(off : Int64) : Int32
        u8(off) | (u8(off + 1) << 8)
      end

      private def u32(off : Int64) : Int64
        u16(off).to_i64 | (u16(off + 2).to_i64 << 16)
      end

      private def u64(off : Int64) : Int64
        lo = u32(off)
        hi = u32(off + 4)
        fail!("oversized object value") if hi > 0x7fffffff
        lo | (hi << 32)
      end

      private def name(off : Int64) : String
        bounds(off, 16)
        length = 0_i64
        while length < 16 && u8(off + length) != 0
          length += 1
        end
        if length < 16
          (length...16_i64).each { |i| fail!("invalid fixed name") if u8(off + i) != 0 }
        end
        String.new(@bytes[off, length])
      end

      private def symbol_name(off : Int64, end_offset : Int64) : String
        fail!("invalid symbol string index") if off >= end_offset
        finish = off
        while finish < end_offset && u8(finish) != 0
          c = u8(finish)
          unless (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || [36, 46, 95].includes?(c)
            fail!("invalid symbol name")
          end
          finish += 1
        end
        fail!("unterminated symbol name") if finish == end_offset || finish == off
        String.new(@bytes[off, finish - off])
      end

      def check(entry : String) : Nil
        fail!("invalid entry name") unless entry.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
        if allowed = @allowed
          fail!("unknown kernel helper profile") unless allowed.all? { |h| SchedulerKernel::SELECTORS.has_key?(h) }
        end
        bounds(0, 32)
        unless u32(0) == 0xfeedfacf && u32(4) == 0x0100000c && u32(8) == 0 && u32(12) == 1
          fail!("expected a thin arm64 Mach-O object")
        end
        fail!("unsupported Mach-O flags") unless {0_i64, 0x2000_i64}.includes?(u32(24)) && u32(28) == 0
        ncmds = u32(16)
        cmdbytes = u32(20)
        range!(0, 32_i64 + cmdbytes)
        fail!("invalid load command count") if ncmds == 0 || ncmds > cmdbytes // 8
        cursor = 32_i64
        limit = 32_i64 + cmdbytes
        segment = false
        build = false
        symtab = nil.as(Tuple(Int64, Int64, Int64, Int64)?)
        dysym = nil.as(Int64?)
        hint = false
        ncmds.times do
          fail!("truncated load command") if cursor > limit - 8
          cmd = u32(cursor)
          size = u32(cursor + 4)
          fail!("invalid load command size") if size < 8 || size % 8 != 0 || size > limit - cursor
          case cmd
          when 0x19
            fail!("duplicate segment") if segment
            segment = true
            fail!("invalid segment") if size < 72 || name(cursor + 8) != ""
            vmaddr, vmsize = u64(cursor + 24), u64(cursor + 32)
            fileoff, filesize = u64(cursor + 40), u64(cursor + 48)
            nsects = u32(cursor + 64)
            fail!("invalid segment size") unless nsects > 0 && nsects <= 255 && size == 72 + nsects * 80
            bounds(fileoff, filesize)
            fail!("invalid segment address") if vmaddr > Int64::MAX - vmsize
            nsects.times do |i|
              p = cursor + 72 + i * 80
              sect, seg = name(p), name(p + 16)
              addr, length = u64(p + 32), u64(p + 40)
              off, align = u32(p + 48), u32(p + 52)
              rel, count, flags = u32(p + 56), u32(p + 60), u32(p + 64)
              text = seg == "__TEXT" && sect == "__text"
              frames = @closed_scalar && seg == "__TEXT" && sect == "__eh_frame"
              allowed_data = (seg == "__TEXT" && {"__const", "__cstring", "__literal4", "__literal8", "__literal16"}.includes?(sect)) ||
                             (seg == "__LD" && sect == "__compact_unwind")
              fail!("unsupported section #{seg},#{sect}") unless text || allowed_data || frames
              fail!("duplicate section") if @sections.any? { |s| s.name == sect && s.segment == seg }
              if text
                fail!("invalid text section flags") unless flags == 0x80000400 || flags == 0x80000000 || flags == 0x00000400
                fail!("invalid text length") if length == 0 || length % 4 != 0
              elsif frames
                fail!("invalid unwind section") unless flags == 0x6800000b && align == 3 && count.even?
              elsif seg == "__LD"
                # Clang emits S_ATTR_DEBUG compact unwind records for
                # hosted arm64 functions, each with one text relocation.
                fail!("invalid compact unwind table") unless flags == 0x02000000 && length == count * 32
              else
                fail!("executable or unsupported data section") unless {0_i64, 2_i64, 3_i64, 4_i64, 14_i64}.includes?(flags)
              end
              # MH_OBJECT aligns a section's virtual address. The data can
              # start at an unaligned file offset after the load commands.
              fail!("invalid section alignment") if align > 30 || addr % (1_i64 << align) != 0 ||
                                                    (text && (align < 2 || off % 4 != 0))
              fail!("section outside segment") if addr < vmaddr || length > vmsize || addr - vmaddr > vmsize - length ||
                                                  off < fileoff || length > filesize || off - fileoff > filesize - length
              if length > 0 && @sections.any? { |other| other.size > 0 && other.address < addr + length && addr < other.address + other.size }
                fail!("overlapping section addresses")
              end
              range!(off, length)
              if count > 0
                fail!("unaligned relocations") if rel % 4 != 0
                range!(rel, count * 8)
              elsif rel != 0
                fail!("invalid empty relocation table")
              end
              @sections << Section.new(sect, seg, addr, length, off, rel, count)
            end
          when 0x32
            fail!("invalid build version") if build || size < 24 || u32(cursor + 8) != 1 ||
                                              size != 24_i64 + u32(cursor + 20) * 8
            build = true
          when 0x2
            fail!("invalid symbol table command") if symtab || size != 24
            symtab = {u32(cursor + 8), u32(cursor + 12), u32(cursor + 16), u32(cursor + 20)}
          when 0xb
            fail!("invalid dynamic symbol command") if dysym || size != 80
            dysym = cursor
          when 0x2e
            fail!("invalid linker hint") if hint || size != 16
            hint = true
            range!(u32(cursor + 8), u32(cursor + 12))
          else
            fail!("unsupported load command")
          end
          cursor += size
        end
        fail!("incomplete object commands") unless cursor == limit && segment && build && symtab && dysym
        symoff, nsyms, stroff, strsize = symtab
        fail!("empty symbol table") if nsyms == 0 || strsize == 0
        range!(symoff, nsyms * 16)
        range!(stroff, strsize)
        d = dysym
        locals, extstart, extcount, undstart, undcount = u32(d + 12), u32(d + 16), u32(d + 20), u32(d + 24), u32(d + 28)
        fail!("invalid dynamic symbol partitions") unless u32(d + 8) == 0 && extstart == locals &&
                                                          extcount == 1 && undstart == locals + extcount && undstart + undcount == nsyms
        (32...80).step(4) { |i| fail!("unsupported dynamic symbol data") unless u32(d + i) == 0 }
        fail!("invalid string table") unless u8(stroff) == 0
        entry_seen = false
        nsyms.times do |i|
          p = symoff + 16 * i
          index, type, sect, value = u32(p), u8(p + 4), u8(p + 5), u64(p + 8)
          fail!("invalid symbol index") if index == 0 || index >= strsize
          sym = symbol_name(stroff + index, stroff + strsize)
          if i >= undstart
            # The guard is the only imported data. The failure handler is
            # defined locally, and kernel helpers must use their fixed SVCs.
            fail!("unproved import #{sym}") if @closed_scalar || sym != GUARD
            unless type == 0x01 && sect == 0 && value == 0 && u16(p + 6) == 0 && !@imports.has_value?(sym)
              fail!("invalid imported symbol")
            end
            @imports[i] = sym
            @symbols << {type, sect, value}
            next
          end
          if sym == GUARD
            fail!("shadowed host symbol")
          end
          # An exported entry may have any valid source name. Known allocator
          # entry points must not be defined as hidden local helpers.
          if i < locals && {"_malloc", "_calloc", "_realloc", "_free", "_aligned_alloc",
                            "_posix_memalign", "_valloc", "_mmap", "_munmap", "_GC_malloc",
                            "_vm_allocate", "__Znwm", "__ZdlPv"}.includes?(sym)
            fail!("allocator symbol in object")
          end
          fail!("undefined, indirect, private or unsupported symbol") unless type == 0x0e || type == 0x0f
          fail!("invalid symbol section") unless sect > 0 && sect <= @sections.size
          s = @sections[sect - 1]
          fail!("symbol outside section") if value < s.address || value - s.address > s.size
          in_text = s.name == "__text" && s.segment == "__TEXT" && value < s.address + s.size
          fail!("unaligned text symbol") if in_text && value % 4 != 0
          @starts << value if in_text
          if in_text && !sym.matches?(/\Altmp[0-9]+\z/)
            fail!("aliased text symbols") if @named_starts.has_key?(value)
            @named_starts[value] = sym
          end
          if sym == FAIL_HANDLER
            fail!("unexpected stack handler in scalar module") if @closed_scalar
            fail!("invalid local stack handler") unless i < locals && type == 0x0e && in_text && value % 4 == 0 && !@handler
            @handler = value
            @handler_index = i
          elsif sym.starts_with?("_ad_sys_") && !@closed_scalar
            helper = sym[1..]
            allowed = @allowed
            unless i < locals && type == 0x0e && in_text && value % 4 == 0 &&
                   allowed && allowed.includes?(helper) && SchedulerKernel::SELECTORS.has_key?(helper) &&
                   @helper_names.add?(helper) && !@helpers.has_key?(value)
              fail!("unproved kernel helper #{helper}")
            end
            @helpers[value] = helper
          end
          if i < locals
            fail!("unexpected external symbol") unless type == 0x0e
          else
            fail!("unexpected external definition") unless type == 0x0f && sym == "_#{entry}" &&
                                                           s.name == "__text" && s.segment == "__TEXT" && value < s.address + s.size && value % 4 == 0 && !entry_seen
            entry_seen = true
          end
          @symbols << {type, sect, value}
        end
        fail!("missing entry") unless entry_seen
        fail!("missing local stack handler") if @allowed && !@handler
        @sections.each { |s| check_relocations(s) }
        fail!("unused import") unless @used.size == @imports.size
        fail!("unpaired stack guard relocation") unless @guard_pages == @guard_loads
        text = @sections.find { |s| s.name == "__text" && s.segment == "__TEXT" }
        fail!("missing text") unless text
        @function_starts = @starts.to_a.sort
        check_templates(text)
        check_instructions(text)
      end

      private def check_import(s : Section, addr : Int64, sym : String, type : Int64, pc : Int64, length : Int64) : Nil
        fail!("import outside text") unless s.name == "__text" && length == 2
        insn = u32(s.offset + addr)
        if sym == GUARD
          # Only a zero-addend GOT address and a 64-bit load may refer to
          # the canary. A store, call or arbitrary page fixup is never safe.
          if type == 5 && pc == 1 && (insn & 0xffffffe0) == 0x90000000 && (insn & 31) != 31
            @guard_pages << s.address + addr
          elsif type == 6 && pc == 0 && (insn & 0xfffffc00) == 0xf9400000 &&
                (insn & 31) != 31 && ((insn >> 5) & 31) != 31
            fail!("incomplete stack guard load") if addr < 4 || addr + 8 > s.size
            page = u32(s.offset + addr - 4)
            load = u32(s.offset + addr + 4)
            unless (page & 31) == ((insn >> 5) & 31) && (insn & 31) == ((load >> 5) & 31) &&
                   (load & 0xfffffc00) == 0xf9400000 && (load & 31) != 31
              fail!("invalid stack guard load")
            end
            @guard_loads << s.address + addr - 4
          else
            fail!("invalid stack guard relocation")
          end
        else
          fail!("unproved import #{sym}")
        end
        @used << sym
      end

      # LLVM records a function offset as a pair of ARM64_RELOC_SUBTRACTOR
      # and ARM64_RELOC_UNSIGNED fixups in non-executable frame metadata.
      # Neither relocation can refer to an import or patch an instruction.
      private def check_frame_relocations(s : Section) : Nil
        limit = s.size
        (s.count // 2).times do |i|
          p = s.reloc + i * 16
          addr, sub, add = u32(p), u32(p + 4), u32(p + 12)
          unless addr % 4 == 0 && addr + 8 <= limit && u32(p + 8) == addr &&
                 sub >> 24 == 0x1e && add >> 24 == 0x0e
            fail!("invalid unwind relocation pair")
          end
          base = @symbols[sub & 0xffffff]?
          target = @symbols[add & 0xffffff]?
          unless base && target && @sections[base[1] - 1] == s && base[2] == s.address &&
                 @sections[target[1] - 1].name == "__text" && @starts.includes?(target[2])
            fail!("invalid unwind relocation target")
          end
          limit = addr
        end
      end

      private def check_relocations(s : Section) : Nil
        return check_frame_relocations(s) if @closed_scalar && s.name == "__eh_frame"
        relocated = Set(Int64).new
        s.count.times do |i|
          p = s.reloc + i * 8
          addr, bits = u32(p), u32(p + 4)
          symbol = bits & 0xffffff
          pc = (bits >> 24) & 1
          length = (bits >> 25) & 3
          external = (bits >> 27) & 1
          type = bits >> 28
          width = 1_i64 << length
          fail!("relocation outside section") if addr > s.size || width > s.size - addr || addr % width != 0
          fail!("duplicate relocation") unless relocated.add?(addr)
          if external == 1 && (host = @imports[symbol]?)
            check_import(s, addr, host, type, pc, length)
            next
          end
          fail!("unsupported relocation") unless {0_i64, 2_i64, 3_i64, 4_i64}.includes?(type)
          target_section = if external == 1
                             fail!("invalid relocation symbol") if symbol >= @symbols.size
                             @symbols[symbol][1]
                           else
                             fail!("invalid relocation section") unless symbol > 0 && symbol <= @sections.size
                             symbol.to_i
                           end
          if s.segment == "__LD"
            unless type == 0 && pc == 0 && length == 3 && external == 0 && addr % 32 == 0 &&
                   @sections[target_section - 1].name == "__text"
              fail!("invalid compact unwind relocation")
            end
          elsif type == 2
            target = @sections[target_section - 1]
            fail!("invalid branch relocation") unless pc == 1 && length == 2 &&
                                                      s.name == "__text" && s.segment == "__TEXT" && target.name == "__text" && target.segment == "__TEXT"
            insn = u32(s.offset + addr)
            fail!("branch relocation on non-branch") unless (insn & 0x7c000000) == 0x14000000
            if external == 1
              if symbol == @handler_index
                fail!("invalid stack handler branch") unless insn == 0x94000000
                @failures << s.address + addr
              end
              imm = insn & 0x03ffffff
              imm -= 0x04000000 if imm >= 0x02000000
              dest = @symbols[symbol][2] + imm * 4
              fail!("branch relocation outside text") if dest < target.address || dest >= target.address + target.size || dest % 4 != 0
              @branch_targets << {s.address + addr, dest}
            else
              fail!("unsupported local branch relocation")
            end
            fail!("duplicate branch relocation") unless @branch_relocs.add?(s.address + addr)
          elsif type == 3 || type == 4
            fail!("invalid page relocation") unless length == 2 && s.name == "__text" &&
                                                    ((type == 3 && pc == 1) || (type == 4 && pc == 0))
            # A link-time page fixup must not rewrite a control instruction.
            insn = u32(s.offset + addr)
            if type == 3
              fail!("expected ADRP for page relocation") unless (insn & 0x9f000000) == 0x90000000
            else
              add = (insn & 0xffc00000) == 0x91000000
              memory = (insn & 0x3b000000) == 0x39000000
              fail!("expected ADD or memory operand for page offset") unless add || memory
            end
          else
            fail!("invalid absolute relocation") unless pc == 0 && s.name != "__text"
          end
        end
      end

      private def instruction(s : Section, address : Int64) : Int64
        fail!("instruction outside text") if address < s.address || address > s.address + s.size - 4 || address % 4 != 0
        u32(s.offset + address - s.address)
      end

      private def function_end(s : Section, start : Int64) : Int64
        @function_starts.bsearch { |p| p > start } || s.address + s.size
      end

      private def selector_instruction(selector : Int32) : Int64
        # The private ABI uses a single 64-bit MOVZ or MOVN to X16.
        if selector >= 0
          fail!("invalid kernel selector") if selector > 0xffff
          0xd2800010_i64 | (selector.to_i64 << 5)
        else
          fail!("invalid kernel selector") if selector < -0x10000
          0x92800010_i64 | ((-selector.to_i64 - 1) << 5)
        end
      end

      private def check_templates(s : Section) : Nil
        if handler = @handler
          fail!("invalid local stack handler") unless instruction(s, handler) == FAILURE_TRAP
          # LLVM may align the next function with NOPs. The handler itself
          # consists of one BRK instruction and has no stack frame.
          pos = handler + 4
          finish = function_end(s, handler)
          while pos < finish
            fail!("invalid local stack handler") unless instruction(s, pos) == 0xd503201f
            pos += 4
          end
        end
        @helpers.each do |start, helper|
          finish = function_end(s, start)
          sites = [] of Int64
          pos = start
          while pos < finish
            sites << pos if instruction(s, pos) == EXCEPTION_SVC
            pos += 4
          end
          fail!("expected one kernel svc in #{helper}") unless sites.size == 1
          site = sites.first
          selector = SchedulerKernel::SELECTORS[helper]
          first = site - (helper == "ad_sys_flags" ? 12 : 4)
          last = site + (selector >= 0 ? 4 : 0)
          fail!("invalid kernel template in #{helper}") if first < start || last >= finish
          fail!("invalid kernel selector in #{helper}") unless instruction(s, site - 4) == selector_instruction(selector)
          if helper == "ad_sys_flags"
            unless instruction(s, first) == 0xd2800061 && instruction(s, first + 4) == 0xd2800002
              fail!("invalid kernel flags template")
            end
          elsif site - 12 >= start && instruction(s, site - 12) == 0xd2800061 &&
                instruction(s, site - 8) == 0xd2800002
            fail!("unexpected kernel flags template in #{helper}")
          end
          if selector >= 0
            fail!("invalid kernel return template in #{helper}") unless instruction(s, last) == BSD_CNEG
          elsif site + 4 < finish && instruction(s, site + 4) == BSD_CNEG
            fail!("invalid kernel return template in #{helper}")
          end
          @svc_sites << site
          # No branch may enter the sequence directly. Even its first
          # instruction bypasses the function's stack-protection prologue.
          pos = first
          while pos <= last
            @template_interiors << pos
            pos += 4
          end
        end
      end

      private def check_target(s : Section, source : Int64, dest : Int64) : Nil
        fail!("branch outside text") if dest < s.address || dest >= s.address + s.size || dest % 4 != 0
        fail!("branch into kernel template") if @template_interiors.includes?(dest)
        if handler = @handler
          if dest >= handler && dest < function_end(s, handler)
            fail!("invalid branch to stack handler") unless dest == handler && @failures.includes?(source)
          end
        end
        index = @function_starts.bsearch_index { |p| p > dest } || @function_starts.size
        if index > 0
          start = @function_starts[index - 1]
          if dest != start && (source < start || source >= function_end(s, start))
            fail!("branch into function interior")
          end
        end
      end

      private def check_instructions(s : Section) : Nil
        # The pinned backend retains a text symbol for each function. Every
        # function except the exact local terminal handler must contain
        # both guard loads and a zero-addend BL to that handler.
        if @allowed
          starts = @function_starts
          fail!("missing text function") if starts.empty? || starts.first != s.address
          starts.each_with_index do |start, index|
            finish = starts[index + 1]? || (s.address + s.size)
            next if start == @handler
            guards = @guard_pages.count { |p| p >= start && p + 8 < finish }
            failure = @failures.any? { |p| p >= start && p < finish }
            fail!("missing stack protector") unless guards >= 2 && failure
          end
        end
        @branch_targets.each { |source, dest| check_target(s, source, dest) }
        (s.size // 4).times do |i|
          address = s.address + i * 4
          insn = instruction(s, address)
          # Only a normal return may use a branch register.
          if (insn & 0xfe000000) == 0xd6000000 && insn != 0xd65f03c0
            fail!("indirect branch in text")
          end
          if (insn & 0xff000000) == 0xd4000000
            unless ((@closed_scalar || address == @handler) && insn == FAILURE_TRAP) || (@svc_sites.includes?(address) && insn == EXCEPTION_SVC)
              fail!("exception instruction in text")
            end
          end
          if (insn & 0xff000000) == 0x54000000 || (insn & 0x7e000000) == 0x34000000
            imm = (insn >> 5) & 0x7ffff
            imm -= 0x80000 if imm >= 0x40000
            dest = address + imm * 4
            fail!("conditional branch outside text") if dest < s.address || dest >= s.address + s.size
            check_target(s, address, dest)
          elsif (insn & 0x7e000000) == 0x36000000
            imm = (insn >> 5) & 0x3fff
            imm -= 0x4000 if imm >= 0x2000
            dest = address + imm * 4
            fail!("test branch outside text") if dest < s.address || dest >= s.address + s.size
            check_target(s, address, dest)
          elsif (insn & 0x7c000000) == 0x14000000 && !@branch_relocs.includes?(address)
            imm = insn & 0x03ffffff
            imm -= 0x04000000 if imm >= 0x02000000
            dest = address + imm * 4
            fail!("direct branch outside text") if dest < s.address || dest >= s.address + s.size
            check_target(s, address, dest)
          end
        end
      end
    end
  end
end
