require "set"
require "./kernel"
require "./linux_host_effects"

module AdamasV2
  # Inspect the pinned Clang IR before optimization erases call arguments
  # and caller names. A generated helper is the only place a transition to
  # the kernel may occur. There are no approved external function calls.
  class SchedulerHostEffects
    def initialize(@io : Bool, @timer : Bool, @read : Bool, @write : Bool, @watch : Bool = false, @admission_fds : Int32 = 1,
                   @literals : Hash(String, Int32)? = nil)
    end

    def requires_host? : Bool
      @io || @timer || @read || @write || @watch
    end

    def verify!(ir : String, span : SourceSpan, target : String) : Set(String)
      traps = Set(String).new
      if reason = failure(ir, traps, target)
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
          "cannot prove scheduler no alloc: #{reason}", span)
      end
      traps
    end

    def failure(ir : String, traps = Set(String).new, target = SchedulerKernel::TARGET) : String?
      if SchedulerKernel.elf?(target)
        return LinuxSchedulerHostEffects.new(@io, @timer, @read, @write, target, @watch, @admission_fds, @literals).failure(ir, traps)
      end
      return "unsupported scheduler kernel ABI" unless target == SchedulerKernel::TARGET
      protected_groups = Set(String).new
      functions = Set(String).new
      helpers = Set(String).new
      ir.each_line do |line|
        if group = line.match(/\Aattributes (#\d+) = \{ .*?\bsspreq\b/)
          protected_groups << group[1]
        elsif line.starts_with?("define ")
          definition = line.match(/@(\w+)\(.*\) (#\d+) \{\z/)
          return "unsupported scheduler definition" unless definition && functions.add?(definition[1])
          name = definition[1]
          if name.starts_with?("ad_sys_")
            return "unexpected kernel helper #{name}" unless line.starts_with?("define internal ") && available?(name)
            if name == "ad_sys_kevent64" && !kevent64_setup?(ir, line)
              return "unverified kevent64 argument setup"
            end
            helpers << name
          end
        end
      end
      return "missing protected scheduler definitions" if functions.empty?

      called = Set(String).new
      data = SchedulerParseLiterals.new(@literals)
      caller = ""
      ir.each_line do |line|
        if line.starts_with?("define ")
          definition = line.match(/@(\w+)\(.*\) (#\d+) \{\z/).not_nil!
          return "missing stack protection" unless protected_groups.includes?(definition[2])
          caller = definition[1]
        elsif line == "}"
          caller = ""
        elsif line.starts_with?("declare ")
          name = line.match(/@([^ (]+)\(/).try(&.[1])
          return "unsupported scheduler declaration" unless name && intrinsic?(name)
        elsif line.starts_with?("@ad_parse_text_") || line.starts_with?("  store ptr @ad_parse_text_")
          return "unverified parser literal" unless data.accept?(line, caller)
        elsif line.includes?(" asm ")
          unless helpers.includes?(caller) && template?(caller, line) && traps.add?(caller)
            return "unverified kernel transition in #{caller}"
          end
        elsif line.includes?(" call ")
          call = line.match(/ call (.+?) @([^ (]+)\(([^@()]*)\)(?: #\d+)?\z/)
          return "indirect or unsupported scheduler call" unless call
          name = call[2]
          next if intrinsic?(name)
          return "unverified call #{name} in #{caller}" unless functions.includes?(name)
          if helpers.includes?(name)
            return "unverified kernel call #{name} in #{caller}" unless admitted?(caller, name, call[1], call[3])
            called << name
          end
        elsif line.includes?('@') && !line.starts_with?(';') && !line.starts_with?("source_filename = ")
          return "unexpected scheduler symbol reference"
        elsif line.includes?(" invoke ") || line.includes?(" callbr ")
          return "unsupported scheduler control transfer"
        end
      end
      return "incomplete parser literals" unless data.complete?
      return "incomplete kernel helper" unless helpers == traps && helpers == called
      nil
    end

    private def intrinsic?(name : String) : Bool
      name.matches?(/\Allvm\.s(add|sub|mul)\.with\.overflow\.i32\z/)
    end

    private def available?(name : String) : Bool
      case name
      when "ad_sys_read"                      then @io && @read
      when "ad_sys_write"                     then @io && @write
      when "ad_sys_close", "ad_sys_flags"     then @io
      when "ad_sys_kqueue", "ad_sys_kevent64" then @read || @write || @watch
      when "ad_sys_ticks", "ad_sys_timebase"  then @timer
      when "ad_sys_poll"                      then @io || @timer
      else                                         false
      end
    end

    # The pinned unoptimized Clang entry spills seven arguments, widens
    # them to long and reloads the register variables before the trap.
    # Checking just the constraints would allow flags and timeout to trade
    # places. Require the complete straight-line setup with no extra stores.
    private def kevent64_setup?(ir : String, definition : String) : Bool
      types = %w(i32 ptr i32 ptr i32 i32 ptr)
      args = types.map_with_index { |type, i| "#{type} noundef %#{i}" }.join(", ")
      return false unless definition.starts_with?("define internal i32 @ad_sys_kevent64(#{args}) #")
      setup = String.build do |io|
        io.puts definition
        types.each_with_index do |type, i|
          io.puts "  %#{8 + i} = alloca #{type}, align #{type == "ptr" ? 8 : 4}"
        end
        7.times { |i| io.puts "  %#{15 + i} = alloca i64, align 8" }
        types.each_with_index do |type, i|
          io.puts "  store #{type} %#{i}, ptr %#{8 + i}, align #{type == "ptr" ? 8 : 4}"
        end
        types.each_with_index do |type, i|
          op = type == "ptr" ? "ptrtoint" : (i == 5 ? "zext" : "sext")
          value = 22 + 2 * i
          io.puts "  %#{value} = load #{type}, ptr %#{8 + i}, align #{type == "ptr" ? 8 : 4}"
          io.puts "  %#{value + 1} = #{op} #{type} %#{value} to i64"
          io.puts "  store i64 %#{value + 1}, ptr %#{15 + i}, align 8"
        end
        7.times { |i| io.puts "  %#{36 + i} = load i64, ptr %#{15 + i}, align 8" }
        io << "  %43 = call { i64, i64, i64, i64, i64, i64, i64 } asm sideeffect "
      end
      ir.includes?(setup)
    end

    # Match the whole instruction block, result type, fixed registers,
    # clobbers and SSA inputs. Do not admit other inline or module assembly.
    private def template?(name : String, line : String) : Bool
      block = line.match(/\A  %\d+ = call (.+?) asm sideeffect "([^"]+)", "([^"]+)"\(([^()]*)\) #\d+, !srcloc !\d+\z/)
      return false unless block
      number = SchedulerKernel::SELECTORS[name]
      sequence = [] of String
      sequence.concat(["mov x1, #3", "mov x2, #0"]) if name == "ad_sys_flags"
      sequence << "mov x16, ##{number}" << "svc #0x80"
      sequence << "cneg x0, x0, cs" if number > 0
      return false unless block[2] == sequence.join(%q(\0A\09))
      result, registers, inputs = case name
                                  when "ad_sys_ticks", "ad_sys_kqueue"
                                    {"i64", "={x0},~{x1}", 0}
                                  when "ad_sys_close", "ad_sys_timebase"
                                    {"i64", "={x0},{x0},~{x1}", 1}
                                  when "ad_sys_flags"
                                    {"i64", "={x0},{x0},~{x1},~{x2}", 1}
                                  when "ad_sys_kevent64"
                                    {"{ i64, i64, i64, i64, i64, i64, i64 }",
                                     "={x0},={x1},={x2},={x3},={x4},={x5},={x6},{x0},{x1},{x2},{x3},{x4},{x5},{x6}", 7}
                                  else
                                    {"{ i64, i64, i64 }", "={x0},={x1},={x2},{x0},{x1},{x2}", 3}
                                  end
      if name == "ad_sys_kevent64"
        return false unless block[4] == "i64 %36, i64 %37, i64 %38, i64 %39, i64 %40, i64 %41, i64 %42"
      end
      block[1] == result && block[3] == "#{registers},~{x16},~{x17},~{cc},~{memory}" &&
        block[4].gsub(/%\d+/, "%") == Array.new(inputs, "i64 %").join(", ")
    end

    private def admitted?(caller : String, name : String, result : String, args : String) : Bool
      case name
      when "ad_sys_ticks"
        caller == "ad_now" && result == "i64" && args.empty?
      when "ad_sys_timebase"
        caller == "ad_now" && result == "i32" && args.matches?(/\Aptr noundef %\d+\z/)
      when "ad_sys_read", "ad_sys_write"
        caller == (name == "ad_sys_read" ? "ad_read_progress" : "ad_write_progress") && result == "i64" &&
          args.matches?(/\Ai32 noundef %\d+, ptr noundef %\d+, i64 noundef %\d+\z/)
      when "ad_sys_flags", "ad_sys_close"
        (caller == (name == "ad_sys_flags" ? "ad_execute" : "ad_drop_fd") ||
          name == "ad_sys_close" && (@read || @write || @watch) && caller == "ad_reactor_close") && result == "i32" &&
          args.matches?(/\Ai32 noundef %\d+\z/)
      when "ad_sys_kqueue"
        caller == "ad_reactor_open" && result == "i32" && args.empty?
      when "ad_sys_kevent64"
        return false unless result == "i32"
        if caller == "ad_reactor_update"
          args.matches?(/\Ai32 noundef %\d+, ptr noundef %\d+, i32 noundef 1, ptr noundef null, i32 noundef 0, i32 noundef 0, ptr noundef null\z/)
        elsif caller == "ad_reactor_wait"
          args.matches?(/\Ai32 noundef %\d+, ptr noundef null, i32 noundef 0, ptr noundef %\d+, i32 noundef %\d+, (?:i32 noundef 1, ptr noundef null|i32 noundef 0, ptr noundef %\d+)\z/)
        else
          false
        end
      when "ad_sys_poll"
        return false unless result == "i32"
        if caller != "ad_poll"
          @io && SchedulerKernel.admission_poll?(caller, args, 32, @admission_fds)
        else
          if @read || @write || (@io && @watch)
            args.matches?(/\Aptr noundef %\d+, i32 noundef %\d+, i32 noundef %\d+\z/)
          else
            @timer && args.matches?(/\Aptr noundef null, i32 noundef 0, i32 noundef %\d+\z/)
          end
        end
      else
        false
      end
    end
  end
end
