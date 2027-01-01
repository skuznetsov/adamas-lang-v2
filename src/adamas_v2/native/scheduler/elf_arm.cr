module AdamasV2
  class SchedulerElfProof
    class Machine
      private def arm_template!(f : Func, list : Array(Insn)) : Nil
        sites = list.each_index.to_a.select { |n| list[n].op == "svc" }
        if selector = @selectors[f.name]?
          fail!("expected one svc in #{f.name}") unless sites.size == 1
          n = sites.first
          site = list[n]
          fail!("invalid svc in #{f.name}") unless @r.word(f.section, site.offset) == 0xd4000001
          fail!("missing kernel selector") if n < 1
          fail!("invalid kernel selector in #{f.name}") unless @r.word(f.section, list[n - 1].offset) == (0xd2800008_i64 | (selector.to_i64 << 5))
          first = n - 1
          case f.name
          when "ad_sys_flags"
            fail!("invalid flags arguments") if n < 3 ||
                                                @r.word(f.section, list[n - 3].offset) != 0xd2800061 ||
                                                @r.word(f.section, list[n - 2].offset) != 0xd2800002
            first = n - 3
          when "ad_sys_poll"
            fail!("invalid poll arguments") if n < 3 ||
                                               @r.word(f.section, list[n - 3].offset) != 0xd2800003 ||
                                               @r.word(f.section, list[n - 2].offset) != 0xd2800104
            first = n - 3
          when "ad_sys_clock"
            fail!("invalid clock arguments") if n < 2 || @r.word(f.section, list[n - 2].offset) != 0xd28000e0
            first = n - 2
          when "ad_sys_epoll_create"
            fail!("invalid epoll create arguments") if n < 2 ||
                                                       @r.word(f.section, list[n - 2].offset) != 0xd2a00100
            first = n - 2
          when "ad_sys_epoll_wait"
            fail!("invalid epoll wait arguments") if n < 3 ||
                                                     @r.word(f.section, list[n - 3].offset) != 0xd2800004 ||
                                                     @r.word(f.section, list[n - 2].offset) != 0xd2800105
            first = n - 3
          end
          (first..n).each { |index| @templates << {f.section, list[index].offset} }
          @traps << {f.section, site.offset}
        else
          fail!("unexpected svc in #{f.name}") unless sites.empty?
        end
      end

      private def arm_reg_mentioned?(i : Insn, reg : Int32) : Bool
        i.args.matches?(/\b[wx]#{reg}\b/)
      end

      private def arm_fp_or_simd?(i : Insn) : Bool
        # Objdump appends symbolic branch destinations, e.g. <d1+0x10>.
        operands = i.args.partition('<').first
        i.op.starts_with?("f") ||
          operands.matches?(/\b(?:v|q|d|s|h|b)\d+(?:\.|,|\b)/) ||
          %w(dup ext ins ld1 ld1r movi shl smov sshl sshr st1 tbl umov ushl ushr uzp1 uzp2 xtn xtn2 zip1 zip2).includes?(i.op)
      end

      private def arm_guards!(f : Func, list : Array(Insn)) : Nil
        sec = f.section
        pages = [] of Int32
        loads = [] of Int32
        list.each_with_index do |i, n|
          if r = @r.relocs[{sec, i.offset}]?
            pages << n if r.kind == 311
            loads << n if r.kind == 312
          end
        end
        fail!("missing stack protector in #{f.name}") unless pages.size >= 2 && pages.size == loads.size
        paired = Set(Int32).new
        derefs = [] of Tuple(Int32, Int32, Int32)
        loads.each do |low|
          w = @r.word(sec, list[low].offset)
          base, dest = ((w >> 5) & 31).to_i, (w & 31).to_i
          fail!("invalid guard load") if base == 31 || dest == 31
          page = pages.reverse.find do |p|
            p < low && low - p <= 16 && (@r.word(sec, list[p].offset) & 31) == base &&
              (p + 1...low).none? { |k| arm_reg_mentioned?(list[k], base) || @calls.includes?({sec, list[k].offset}) || !@edges.has_key?({sec, list[k].offset}) || @edges[{sec, list[k].offset}] != [list[k].finish] }
          end
          fail!("unpaired stack guard page") unless page && paired.add?(page)
          deref = (low + 1...Math.min(low + 4, list.size)).find do |n|
            word = @r.word(sec, list[n].offset)
            (word & 0xfffffc00) == 0xf9400000 && ((word >> 5) & 31) == dest &&
              (word & 31) != 31 && (low + 1...n).none? { |k| arm_reg_mentioned?(list[k], dest) }
          end
          fail!("missing stack guard dereference") unless deref
          derefs << {deref, (@r.word(sec, list[deref].offset) & 31).to_i, page}
        end
        fail!("unpaired stack guard relocation") unless paired.size == pages.size
        derefs.sort_by!(&.[0])
        first, guard_reg, page = derefs.first
        protect_check!(f, list, page, first + 1)
        fail!("late stack protector in #{f.name}") if first + 1 >= list.size ||
                                                      list[0...first].any? { |i| %w(b cb tb ret).any? { |p| i.op.starts_with?(p) } }
        store = list[first + 1]
        parts = store.args.match(/\A(x\d+), (\[(?:sp|x29)(?:, #-?0x[0-9a-f]+)?\])\z/)
        fail!("invalid stack protector store in #{f.name}") unless {"str", "stur"}.includes?(store.op) && parts && parts[1] == "x#{guard_reg}"
        slot = parts[2]
        list.each_with_index do |i, n|
          if i.op.starts_with?("st")
            fail!("stack protector slot overwritten in #{f.name}") if n != first + 1 && i.args.ends_with?(slot)
          end
        end

        derefs.skip(1).each do |(index, reg, page)|
          guard = "x#{reg}"
          cmp_index = (index + 1...Math.min(index + 4, list.size)).find do |n|
            {"cmp", "subs"}.includes?(list[n].op) &&
              list[n].args.split(", ").includes?(guard) &&
              (index + 1...n).none? { |k| arm_reg_mentioned?(list[k], reg) }
          end
          fail!("invalid stack comparison in #{f.name}") unless cmp_index
          cmp = list[cmp_index]
          operands = cmp.args.split(", ")
          operands = operands.skip(1) if cmp.op == "subs"
          fail!("invalid stack comparison in #{f.name}") unless operands.size == 2 &&
                                                                operands.count(guard) == 1
          saved = (operands - [guard]).first
          saved_reg = saved.match(/\Ax(\d+)\z/).try(&.[1].to_i)
          fail!("invalid saved stack guard in #{f.name}") unless saved_reg
          load = (Math.max(0, cmp_index - 10)...cmp_index).to_a.reverse.find do |n|
            i = list[n]
            {"ldr", "ldur"}.includes?(i.op) && i.args == "#{saved}, #{slot}" &&
              (n + 1...cmp_index).none? { |k| arm_reg_mentioned?(list[k], saved_reg) }
          end
          fail!("missing saved stack guard in #{f.name}") unless load
          n = cmp_index + 1
          fail!("missing stack check branch") if n >= list.size
          branch = list[n]
          protect_check!(f, list, Math.min(page, load), n)
          edges = @edges[{sec, branch.offset}]? || fail!("invalid stack check branch in #{f.name} at #{branch.offset.to_s(16)} #{branch.op}")
          fail!("invalid stack check edges in #{f.name} at #{branch.offset.to_s(16)}") unless edges.size == 2
          case branch.op
          when "b.ne"
            safe_guard_edge!(f, branch, edges[0], edges[1])
          when "b.eq"
            safe_guard_edge!(f, branch, edges[1], edges[0])
          else
            fail!("invalid stack check branch in #{f.name} at #{branch.offset.to_s(16)} #{branch.op}")
          end
        end
      end

      private def arm_signed(value : Int64, bits : Int32) : Int64
        sign = 1_i64 << (bits - 1)
        value >= sign ? value - (1_i64 << bits) : value
      end

      # All branches, returns and kernel entries are classified separately.
      ARM_DATA = %w(
        adc adcs add adds adr adrp and ands asr bfi bfxil bic bics ccmn ccmp cinc cinv
        clz cmn cmp cneg csel cset csetm csinc csinv csneg dup eon eor ext extr ins
        ld1 ld1r ldp ldpsw ldr ldrb ldrh ldrsb ldrsh ldrsw ldur ldurb ldurh ldursb
        ldursh ldursw lsl lsr madd mov movi movk movn movz msub mul mvn neg negs
        nop orn orr rbit rev rev16 rev32 rev64 ror sbc sbcs sbfiz sbfx sdiv shl
        smaddl smull smulh smov sshl sshr st1 stp str strb strh stur sturb sturh sub
        subs sxtb sxth sxtw tbl tst ubfiz ubfx udiv umaddl umov umulh umull ushl
        ushr uxtb uxth uxtw uzp1 uzp2 xtn xtn2 zip1 zip2
      ).to_set

      private def arm_flow!(f : Func, i : Insn) : Nil
        sec, off = i.section, i.offset
        key = {sec, off}
        word = @r.word(sec, off)
        op = i.op
        fail!("floating-point or SIMD instruction") if @r.freestanding && arm_fp_or_simd?(i)
        if op == "svc"
          fail!("unexpected svc") unless @traps.includes?(key)
          fallthrough!(i)
        elsif (word & 0xfe000000) == 0xd6000000
          fail!("indirect branch or return") unless word == 0xd65f03c0 && op == "ret"
          @exits << key
        elsif (word & 0xff000000) == 0xd4000000 || %w(udf hlt brk hvc smc dcps msr mrs sys).any? { |p| op.starts_with?(p) }
          fail!("unexpected machine transition #{op}")
        elsif (word & 0x7c000000) == 0x14000000
          call = (word & 0xfc000000) == 0x94000000
          rel = @r.relocs[key]?
          if rel
            fail!("invalid branch relocation") unless rel.kind == (call ? 283 : 282) &&
                                                      (word & 0x03ffffff) == 0
            dest = code_target!(rel, 0)
          else
            dest = {sec, off + arm_signed(word & 0x03ffffff, 26) * 4}
          end
          direct!(f, i, dest, call, false)
        elsif (word & 0xff000010) == 0x54000000 || (word & 0x7e000000) == 0x34000000
          dest = off + arm_signed((word >> 5) & 0x7ffff, 19) * 4
          direct!(f, i, {sec, dest}, false, true)
        elsif (word & 0x7e000000) == 0x36000000
          dest = off + arm_signed((word >> 5) & 0x3fff, 14) * 4
          direct!(f, i, {sec, dest}, false, true)
        else
          fail!("unsupported AArch64 instruction #{op}") unless ARM_DATA.includes?(op)
          fallthrough!(i)
        end

        if rel = @r.relocs[key]?
          return if @used_relocs.includes?(key)
          case rel.kind
          when 311, 312
            sym = symbol(rel)
            fail!("invalid stack guard relocation") unless sym.name == "__stack_chk_guard" &&
                                                           sym.section == 0 && rel.addend == 0
            if rel.kind == 311
              fail!("invalid stack guard page") unless (word & 0x9f000000) == 0x90000000 &&
                                                       (word & 0x60ffffe0) == 0 && (word & 31) != 31
            else
              fail!("invalid stack guard load") unless (word & 0xffc00000) == 0xf9400000 &&
                                                       (word & 0x003ffc00) == 0 && ((word >> 5) & 31) != 31 && (word & 31) != 31
            end
            use_reloc!(rel)
          when 275
            fail!("invalid data page relocation") unless (word & 0x9f000000) == 0x90000000 &&
                                                         (word & 0x60ffffe0) == 0
            data_target!(rel, 0)
          when 277, 278, 284, 285, 286, 299
            fail!("invalid data offset relocation") unless op == "add" || op == "ldr" || op == "ldrb" ||
                                                           op == "ldrh" || op == "ldrsw"
            data_target!(rel, 0)
          else
            fail!("unsupported AArch64 relocation #{rel.kind}")
          end
        end
      end
    end
  end
end
