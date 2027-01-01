module AdamasV2
  class SchedulerElfProof
    class Machine
      private def bytes_at?(sec : Int32, off : Int64, bytes : Array(Int32)) : Bool
        return false if off < 0 || off + bytes.size > @r.sections[sec].size
        bytes.each_with_index.all? { |b, n| @r.byte(sec, off + n) == b }
      end

      private def x86_template!(f : Func, list : Array(Insn)) : Nil
        sites = list.each_index.to_a.select { |n| list[n].op == "syscall" }
        if selector = @selectors[f.name]?
          fail!("expected one syscall in #{f.name}") unless sites.size == 1
          n = sites.first
          site = list[n]
          fail!("invalid syscall in #{f.name}") unless site.size == 2 && bytes_at?(f.section, site.offset, [0x0f, 0x05])
          fail!("missing kernel selector in #{f.name}") if n < 1
          mov = list[n - 1]
          fail!("invalid kernel selector in #{f.name}") unless mov.size == 5 &&
                                                               @r.byte(f.section, mov.offset) == 0xb8 && @r.word(f.section, mov.offset + 1) == selector
          first = n - 1
          case f.name
          when "ad_sys_flags"
            fail!("invalid flags arguments") if n < 3
            a, b = list[n - 3], list[n - 2]
            fail!("invalid flags arguments") unless a.size == 5 && bytes_at?(f.section, a.offset, [0xbe, 3, 0, 0, 0]) &&
                                                    b.size == 2 && bytes_at?(f.section, b.offset, [0x31, 0xd2])
            first = n - 3
          when "ad_sys_poll"
            fail!("invalid poll arguments") if n < 3
            a, b = list[n - 3], list[n - 2]
            fail!("invalid poll arguments") unless a.size == 3 && bytes_at?(f.section, a.offset, [0x45, 0x31, 0xd2]) &&
                                                   b.size == 6 && bytes_at?(f.section, b.offset, [0x41, 0xb8, 8, 0, 0, 0])
            first = n - 3
          when "ad_sys_clock"
            fail!("invalid clock arguments") if n < 2
            a = list[n - 2]
            fail!("invalid clock arguments") unless a.size == 5 && bytes_at?(f.section, a.offset, [0xbf, 7, 0, 0, 0])
            first = n - 2
          when "ad_sys_epoll_create"
            fail!("invalid epoll create arguments") if n < 2
            a = list[n - 2]
            fail!("invalid epoll create arguments") unless a.size == 5 &&
                                                           bytes_at?(f.section, a.offset, [0xbf, 0, 0, 8, 0])
            first = n - 2
          when "ad_sys_epoll_wait"
            fail!("invalid epoll wait arguments") if n < 3
            a, b = list[n - 3], list[n - 2]
            fail!("invalid epoll wait arguments") unless a.size == 3 &&
                                                         bytes_at?(f.section, a.offset, [0x45, 0x31, 0xc0]) &&
                                                         b.size == 6 && bytes_at?(f.section, b.offset, [0x41, 0xb9, 8, 0, 0, 0])
            first = n - 3
          end
          (first..n).each { |index| @templates << {f.section, list[index].offset} }
          @traps << {f.section, site.offset}
        else
          fail!("unexpected syscall in #{f.name}") unless sites.empty?
        end
      end

      private def x86_tls?(i : Insn) : Bool
        return false unless i.op == "movq" && i.size == 9 && i.args.starts_with?("%fs:0x28, %r")
        sec, off = i.section, i.offset
        rex = @r.byte(sec, off + 1)
        {0x48, 0x4c}.includes?(rex) && @r.byte(sec, off) == 0x64 &&
          @r.byte(sec, off + 2) == 0x8b && (@r.byte(sec, off + 3) & 0xc7) == 0x04 &&
          @r.byte(sec, off + 4) == 0x25 && @r.word(sec, off + 5) == 0x28
      end

      private def x86_fp_or_simd?(i : Insn) : Bool
        i.args.matches?(/%(?:xmm|ymm|zmm|mm)\d+\b|%st(?:\(\d+\))?/) ||
          i.op.starts_with?("v") || i.op.starts_with?("f")
      end

      # The IR contract and compiler flags rule out the red zone. The machine
      # gate also refuses a directly visible negative %rsp-relative operand;
      # it does not infer arbitrary pointers derived from %rsp.
      private def x86_red_zone_access?(i : Insn) : Bool
        i.args.matches?(/-(?:0x[0-9a-f]+|[0-9]+)\([^)]*%(?:rsp|esp)[^)]*\)/i)
      end

      private def x86_guards!(f : Func, list : Array(Insn)) : Nil
        tls = list.each_index.to_a.select { |n| x86_tls?(list[n]) }
        fail!("missing stack protector in #{f.name}") if tls.size < 2
        first = tls.first
        fail!("late stack protector in #{f.name}") if first + 1 >= list.size ||
                                                      list[0...first].any? { |i| i.op.starts_with?("j") || i.op.starts_with?("call") || i.op.starts_with?("ret") }
        reg = list[first].args.split(", ").last
        store = list[first + 1]
        args = store.args.split(", ")
        fail!("invalid stack protector store in #{f.name}") unless store.op == "movq" && args.size == 2 &&
                                                                   args[0] == reg && args[1].matches?(/\A(?:-?0x[0-9a-f]+)?\(%r(?:bp|sp)\)\z/)
        slot = args[1]
        protect_check!(f, list, first, first + 1)
        list.each_with_index do |i, n|
          a = i.args.split(" # ", 2).first.split(", ")
          if !a.empty? && a.last == slot && n != first + 1 &&
             !%w(cmp test lea nop push).any? { |p| i.op.starts_with?(p) }
            fail!("stack protector slot overwritten in #{f.name}")
          end
          if i.args.includes?("%fs:") || i.args.includes?("%gs:")
            fail!("unsupported segment access in #{f.name}") unless x86_tls?(i)
          end
        end
        tls.skip(1).each do |n|
          guard = list[n].args.split(", ").last
          at = n + 1
          fail!("incomplete stack check in #{f.name}") if at >= list.size
          cmp = list[at]
          parts = cmp.args.split(", ")
          saved = slot
          if cmp.op == "movq" && parts.size == 2 && parts[0] == slot && parts[1].starts_with?("%r")
            saved = parts[1]
            fail!("stack guard compared with itself in #{f.name}") if saved == guard
            at += 1
            fail!("incomplete stack check in #{f.name}") if at >= list.size
            cmp = list[at]
            parts = cmp.args.split(", ")
          end
          fail!("invalid stack check in #{f.name}") unless {"cmpq", "subq", "xorq"}.includes?(cmp.op) &&
                                                           parts.size == 2 && ((parts[0] == guard && parts[1] == saved) || (parts[1] == guard && parts[0] == saved))
          at += 1
          # LLVM may schedule a stack reload between the comparison and its
          # branch. MOV preserves the flags consumed by the branch.
          while at < list.size
            reload = list[at]
            args = reload.args.split(", ")
            break unless {"movq", "movl"}.includes?(reload.op) && args.size == 2 &&
                         args[0].matches?(/\A(?:-?0x[0-9a-f]+)?\(%r(?:bp|sp)\)\z/) &&
                         args[1].matches?(/\A%(?:r\d+[dlw]?|r(?:ax|bx|cx|dx|si|di|bp|sp)|e(?:ax|bx|cx|dx|si|di|bp|sp))\z/)
            at += 1
          end
          fail!("incomplete stack check in #{f.name}") if at >= list.size
          branch = list[at]
          protect_check!(f, list, n, at)
          edges = @edges[{f.section, branch.offset}]? || fail!("invalid stack check branch in #{f.name} at #{branch.offset.to_s(16)} #{branch.op}")
          fail!("invalid stack check edges in #{f.name} at #{branch.offset.to_s(16)}") unless edges.size == 2
          case branch.op
          when "jne", "jnz"
            safe_guard_edge!(f, branch, edges[0], edges[1])
          when "je", "jz"
            safe_guard_edge!(f, branch, edges[1], edges[0])
          else
            fail!("invalid stack check branch in #{f.name} at #{branch.offset.to_s(16)} #{branch.op}")
          end
        end
      end

      # A new transfer spelling must never silently inherit fallthrough.
      X86_DATA = %w(
        bswapl bswapq cltd cltq cqto cwtl cbtw cwtd leave leaveq
        leal leaq movabsq movabsl movsbl movsbw movsbq movswl movswq movslq
        movzbl movzbw movzbq movzwl movzwq popq pushq nop nopl nopw
        movaps movups movapd movupd movd movdqa movdqu movss movsd movhlps movlhps
        movhps movlps movhpd movlpd shufps shufpd xorps xorpd andps andpd orps orpd
        packuswb packsswb packssdw pand pandn por pxor pshufd pshuflw pshufhw
        punpckhqdq punpcklqdq punpckhdq punpckldq punpckhwd punpcklwd punpckhbw punpcklbw
        unpckhps unpcklps unpckhpd unpcklpd pmuludq pmullw pmovmskb pinsrw pextrw
      ).to_set

      private def x86_data?(op : String) : Bool
        X86_DATA.includes?(op) ||
          op.matches?(/\A(?:adc|add|and|bsf|bsr|bt|btc|btr|bts|cmp|dec|div|idiv|imul|inc|mov|mul|neg|not|or|rol|ror|sal|sar|sbb|shl|shld|shr|shrd|sub|test|xchg|xor)[bwlq]\z/) ||
          op.matches?(/\A(?:cmov(?:a|ae|b|be|e|ne|g|ge|l|le|o|no|s|ns|p|np)[wlq]|set(?:a|ae|b|be|e|ne|g|ge|l|le|o|no|s|ns|p|np))\z/) ||
          op.matches?(/\Ap(?:add|sub|cmpeq|cmpgt|sll|srl|sra)[bwdq]\z/)
      end

      private def x86_flow!(f : Func, i : Insn) : Nil
        sec, off = i.section, i.offset
        key = {sec, off}
        op = i.op
        first = @r.byte(sec, off)
        if @r.freestanding
          fail!("floating-point or SIMD instruction") if x86_fp_or_simd?(i)
          fail!("TLS or segment access") if i.args.includes?("%fs") || i.args.includes?("%gs")
          fail!("visible red-zone access") if x86_red_zone_access?(i)
        end
        if op == "syscall"
          fail!("unexpected syscall") unless @traps.includes?(key)
          fallthrough!(i)
        elsif op.starts_with?("ret")
          fail!("unsupported return") unless op == "retq" && i.size == 1 && first == 0xc3
          @exits << key
        elsif %w(call j loop).any? { |p| op.starts_with?(p) }
          call = op.starts_with?("call")
          conditional = !call && op != "jmp" && op != "jmpq"
          rel_off = 0_i64
          width = 0
          if (first == 0xe8 && call || first == 0xe9 && !call && !conditional) && i.size == 5
            rel_off, width = off + 1, 4
          elsif first == 0xeb && !call && !conditional && i.size == 2
            rel_off, width = off + 1, 1
          elsif ((first >= 0x70 && first <= 0x7f) || (first >= 0xe0 && first <= 0xe3)) && conditional && i.size == 2
            rel_off, width = off + 1, 1
          elsif first == 0x0f && conditional && i.size == 6 && (@r.byte(sec, off + 1) & 0xf0) == 0x80
            rel_off, width = off + 2, 4
          else
            fail!("indirect or unsupported branch")
          end
          if rel = @r.relocs[{sec, rel_off}]?
            fail!("invalid branch relocation") unless width == 4 && {2_i64, 4_i64}.includes?(rel.kind) &&
                                                      rel.addend == -4 && @r.word(sec, rel_off) == 0
            fail!("PLT relocation in freestanding object") if @r.freestanding && rel.kind == 4
            dest = code_target!(rel, 4)
          else
            delta = if width == 1
                      b = @r.byte(sec, rel_off)
                      b >= 128 ? b - 256 : b
                    else
                      w = @r.word(sec, rel_off)
                      w >= 0x80000000 ? w - 0x100000000 : w
                    end
            dest = {sec, i.finish + delta}
          end
          direct!(f, i, dest, call, conditional)
        else
          fail!("unsupported x86 instruction #{op}") unless x86_data?(op)
          fail!("unsupported special register") if i.args.matches?(/%(?:[cdefgs]s|cr\d+|dr\d+|tr\d+)\b/) &&
                                                   !x86_tls?(i) && !op.starts_with?("nop")
          if i.args.includes?("%fs:") || i.args.includes?("%gs:")
            fail!("unsupported segment access") unless x86_tls?(i)
          end
          fallthrough!(i)
        end
        (off...i.finish).each do |pos|
          if rel = @r.relocs[{sec, pos}]?
            next if @used_relocs.includes?({sec, pos})
            fail!("invalid x86 data relocation") unless rel.kind == 2 && i.args.includes?("(%rip)") &&
                                                        pos > off && pos + 4 <= i.finish && (@r.byte(sec, pos - 1) & 0xc7) == 0x05 &&
                                                        @r.word(sec, pos) == 0 && rel.addend == -(i.finish - pos)
            data_target!(rel, i.finish - pos)
          end
        end
      end
    end
  end
end
