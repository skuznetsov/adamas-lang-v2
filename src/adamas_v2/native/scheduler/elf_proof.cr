require "set"
require "./kernel"
require "./elf_reader"
require "./elf_x86"
require "./elf_arm"

module AdamasV2
  # Checks only the trusted scheduler Clang/LLVM pipeline. The IR check
  # establishes source effects. This gate checks their machine representation
  # and linkage, including every executable byte and each stack failure edge.
  class SchedulerElfProof
    def self.verify!(path : String, entry : String, span : SourceSpan, helpers : Set(String),
                     target : String, objdump : String) : Nil
      if reason = failure(path, entry, helpers, target, objdump)
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
          "cannot prove scheduler no alloc: #{reason}", span)
      end
    end

    def self.failure(path : String, entry : String, helpers : Set(String), target : String,
                     objdump : String) : String?
      return "unsupported ELF scheduler ABI" unless SchedulerKernel.elf?(target)
      return "invalid entry name" unless entry.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      freestanding = SchedulerKernel.freestanding?(target)
      selectors = if freestanding
                    {} of String => Int32
                  else
                    SchedulerKernel.linux_selectors(target)
                  end
      return "unknown kernel helper profile" unless helpers.all? { |h| selectors.has_key?(h) }
      bytes = File.read(path).to_slice
      reader = Reader.new(bytes, SchedulerKernel.x86?(target), freestanding)
      reader.parse!
      reader.disassemble!(path, objdump)
      Machine.new(reader, entry, helpers, selectors).check!
      nil
    rescue error : Invalid
      error.message || "invalid ELF object"
    rescue error : IO::Error
      "cannot inspect object"
    rescue error : OverflowError
      "invalid ELF address"
    end

    class Machine
      alias Key = Tuple(Int32, Int64)
      alias Func = Reader::ElfSymbol
      alias Insn = Reader::Insn
      alias Reloc = Reader::Reloc

      @edges = {} of Key => Array(Int64)
      @exits = Set(Key).new
      @calls = Set(Key).new
      @failure_calls = Set(Key).new
      @failure_edges = Set(Tuple(Int32, Int64, Int64)).new
      @trampoline_edges = Set(Tuple(Int32, Int64, Int64)).new
      @safe_edges = Set(Tuple(Int32, Int64, Int64)).new
      @destinations = Set(Key).new
      @guard_interiors = Set(Key).new
      @templates = Set(Key).new
      @traps = Set(Key).new
      @used_relocs = Set(Key).new
      @handler : Func? = nil

      def initialize(@r : Reader, @entry : String, @helpers : Set(String), @selectors : Hash(String, Int32))
      end

      private def fail!(reason : String) : NoReturn
        @r.fail!(reason)
      end

      private def function_insns(f : Func) : Array(Insn)
        list = [] of Insn
        off = f.value
        while off < f.value + f.size
          insn = @r.instructions[{f.section, off}]? || fail!("function begins inside an instruction")
          fail!("function ends inside an instruction") if insn.finish > f.value + f.size
          list << insn
          off = insn.finish
        end
        list
      end

      def check! : Nil
        functions = @r.functions.values
        entry = functions.select { |f| f.name == @entry && f.bind == 1 }
        fail!("missing or ambiguous entry") unless entry.size == 1
        handlers = functions.select { |f| f.name == "__stack_chk_fail" }
        if @r.freestanding
          fail!("unexpected stack protector handler") unless handlers.empty?
        else
          fail!("missing local stack handler") unless handlers.size == 1 && handlers.first.bind == 0
          @handler = handlers.first
        end
        functions.each do |f|
          fail!("unexpected exported function") if f.bind != 0 && f != entry.first
          if f.name.starts_with?("ad_sys_")
            fail!("unproved kernel helper #{f.name}") unless f.bind == 0 && @helpers.includes?(f.name)
          end
          if {"malloc", "calloc", "realloc", "free", "aligned_alloc", "posix_memalign",
              "mmap", "munmap", "GC_malloc", "_Znwm", "_ZdlPv"}.includes?(f.name)
            fail!("allocator symbol in object")
          end
        end
        actual_helpers = functions.select { |f| f.name.starts_with?("ad_sys_") }.map(&.name).to_set
        fail!("missing kernel helper") unless actual_helpers == @helpers
        if handler = @handler
          hi = function_insns(handler)
          if @r.x86
            fail!("invalid local stack handler") unless hi.size == 1 && hi.first.size == 2 &&
                                                        @r.byte(handler.section, handler.value) == 0x0f && @r.byte(handler.section, handler.value + 1) == 0x0b &&
                                                        hi.first.op == "ud2"
          else
            fail!("invalid local stack handler") unless hi.size == 1 && @r.word(handler.section, handler.value) == 0xd4200020
          end
        end

        # A function symbol cannot hide executable instructions in a gap.
        @r.instructions.each do |(sec, off), insn|
          owner = functions.find { |f| f.section == sec && off >= f.value && off < f.value + f.size }
          unless owner
            fail!("unexpected executable padding") unless insn.op.starts_with?("nop")
          end
        end
        functions.each do |f|
          next if @handler == f
          list = function_insns(f)
          if @r.x86
            x86_template!(f, list)
          else
            arm_template!(f, list)
          end
        end
        functions.each do |f|
          next if @handler == f
          list = function_insns(f)
          list.each do |i|
            if @r.x86
              x86_flow!(f, i)
            else
              arm_flow!(f, i)
            end
          end
        end
        functions.each do |f|
          next if @handler == f
          list = function_insns(f)
          if @r.x86
            x86_guards!(f, list) unless @r.freestanding
          else
            arm_guards!(f, list) unless @r.freestanding
          end
          check_paths!(f, !@r.freestanding)
        end
        fail!("branch into stack check") unless (@destinations & @guard_interiors).empty?
        fail!("unused relocation") unless @used_relocs.size == @r.relocs.size
        @failure_calls.each do |(sec, off)|
          fail!("unguarded stack failure call") unless @failure_edges.any? { |s, _, dest| s == sec && dest == off }
        end
      end

      # Resolve a relocation only at the operand checked by the ISA decoder.
      private def use_reloc!(r : Reloc) : Nil
        fail!("duplicate relocation use") unless @used_relocs.add?({r.section, r.offset})
      end

      private def symbol(r : Reloc) : Reader::ElfSymbol
        @r.symbols[r.symbol]
      end

      private def data_target!(r : Reloc, adjustment : Int64) : Nil
        sym = symbol(r)
        fail!("relocation does not target read-only data") unless sym.section > 0 &&
                                                                  sym.section < @r.sections.size && @r.sections[sym.section].readonly?
        dest = sym.value + r.addend + adjustment
        fail!("data relocation outside section") if dest < 0 || dest >= @r.sections[sym.section].size
        use_reloc!(r)
      end

      private def code_target!(r : Reloc, adjustment : Int64) : Key
        sym = symbol(r)
        fail!("invalid code relocation") unless sym.section > 0 && sym.section < @r.sections.size &&
                                                @r.sections[sym.section].code?
        off = sym.value + r.addend + adjustment
        fail!("code relocation outside section") if off < 0 || off >= @r.sections[sym.section].size
        use_reloc!(r)
        {sym.section, off}
      end

      private def direct!(f : Func, i : Insn, dest : Key, call : Bool, conditional : Bool) : Nil
        key = {i.section, i.offset}
        @destinations << dest
        fail!("branch into kernel template") if @templates.includes?(dest)
        fail!("branch into an instruction interior") unless @r.instructions.has_key?(dest)
        if handler = @handler
          if dest == {handler.section, handler.value}
            fail!("stack handler must be called") unless call
            @failure_calls << key
            return
          end
        end
        if call
          fail!("call does not target a function") unless @r.functions.has_key?(dest)
          @calls << key
          @edges[key] = [i.finish]
          return
        end
        if dest[0] != f.section || dest[1] < f.value || dest[1] >= f.value + f.size
          fail!("branch into function interior") unless !conditional && @r.functions.has_key?(dest)
          @exits << key
        else
          @edges[key] = conditional ? [dest[1], i.finish] : [dest[1]]
        end
      end

      private def fallthrough!(i : Insn) : Nil
        @edges[{i.section, i.offset}] = [i.finish]
      end

      private def protect_check!(f : Func, list : Array(Insn), first : Int32, last : Int32) : Nil
        (first + 1..last).each { |n| @guard_interiors << {f.section, list[n].offset} }
      end

      private def safe_guard_edge!(f : Func, branch : Insn, mismatch : Int64, success : Int64) : Nil
        if @failure_calls.includes?({f.section, mismatch})
          @failure_edges << {f.section, branch.offset, mismatch}
        else
          # LLVM may split the mismatch edge with an unconditional branch.
          jump = @r.instructions[{f.section, mismatch}]?
          targets = @edges[{f.section, mismatch}]?
          fail!("stack check does not call the local handler in #{f.name} at #{branch.offset.to_s(16)} -> #{mismatch.to_s(16)}") unless jump && {"jmp", "jmpq", "b"}.includes?(jump.op) && targets && targets.size == 1 &&
                                                                                                                                        @failure_calls.includes?({f.section, targets.first})
          @trampoline_edges << {f.section, branch.offset, mismatch}
          @failure_edges << {f.section, mismatch, targets.first}
        end
        @safe_edges << {f.section, branch.offset, success}
      end

      private def check_paths!(f : Func, require_stack_guard : Bool) : Nil
        todo = [{f.value, false}]
        seen = Set(Tuple(Int64, Bool)).new
        until todo.empty?
          off, checked = todo.pop
          next unless seen.add?({off, checked})
          key = {f.section, off}
          fail!("control flow leaves function") unless off >= f.value && off < f.value + f.size &&
                                                       @r.instructions.has_key?(key)
          if @failure_calls.includes?(key)
            next
          elsif @exits.includes?(key)
            fail!("return without stack check in #{f.name}") if require_stack_guard && !checked
            next
          end
          edges = @edges[key]? || fail!("missing control flow in #{f.name}")
          edges.each do |dest|
            if @trampoline_edges.any? { |s, _, d| s == f.section && d == dest }
              fail!("unguarded stack failure trampoline in #{f.name}") unless @trampoline_edges.includes?({f.section, off, dest})
            end
            if @failure_calls.includes?({f.section, dest})
              fail!("unguarded stack failure edge in #{f.name} at #{off.to_s(16)} -> #{dest.to_s(16)}") unless @failure_edges.includes?({f.section, off, dest})
            end
            next_checked = @calls.includes?(key) || @traps.includes?(key) ? false : checked
            next_checked = true if @safe_edges.includes?({f.section, off, dest})
            todo << {dest, next_checked}
          end
        end
      end
    end
  end
end
