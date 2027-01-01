require "set"
require "./kernel"
require "./parse_literals"

module AdamasV2
  # Check Clang's unoptimized IR before kernel calls lose their source names.
  # The object proof checks the corresponding machine instructions separately.
  class LinuxSchedulerHostEffects
    def initialize(@io : Bool, @timer : Bool, @read : Bool, @write : Bool, @target : String, @watch : Bool = false, @admission_fds : Int32 = 1,
                   @literals : Hash(String, Int32)? = nil)
    end

    def failure(ir : String, traps = Set(String).new) : String?
      return "unsupported Linux scheduler kernel ABI" unless SchedulerKernel.elf?(@target)
      free = SchedulerKernel.freestanding?(@target)
      return "freestanding forbids host effects" if free && (@io || @timer || watches?)
      admitted_groups = Set(String).new
      functions = Set(String).new
      helpers = Set(String).new
      expected = Set(String).new
      if @io
        expected << "ad_sys_flags"
        expected << "ad_sys_read" if @read
        expected << "ad_sys_write" if @write
      end
      expected << "ad_sys_close" if @io || watches?
      expected << "ad_sys_poll" if @io || @timer
      expected << "ad_sys_clock" if @timer
      if watches?
        expected << "ad_sys_epoll_create" << "ad_sys_epoll_ctl" << "ad_sys_epoll_wait"
      end
      ir.each_line do |line|
        if group = line.match(/\Aattributes (#\d+) = \{ (.*) \}\z/)
          admitted = free ? freestanding_group?(group[2]) : group[2].matches?(/\bsspreq\b/)
          admitted_groups << group[1] if admitted
        elsif line.starts_with?("define ")
          definition = line.match(/@(\w+)\(.*\) (#\d+) \{\z/)
          return "unsupported scheduler definition" unless definition && functions.add?(definition[1])
          name = definition[1]
          if name.starts_with?("ad_sys_")
            return "unexpected kernel helper #{name}" unless line.starts_with?("define internal ") && expected.includes?(name)
            return "invalid epoll helper signature in #{name}" unless epoll_signature?(name, line)
            helpers << name
          end
        end
      end
      return "missing protected scheduler definitions" if functions.empty? || helpers != expected

      called = Set(String).new
      transitions = Set(String).new
      data = SchedulerParseLiterals.new(@literals, SchedulerKernel.x86?(@target))
      caller = ""
      ir.each_line do |line|
        if line.starts_with?("define ")
          definition = line.match(/@(\w+)\(.*\) (#\d+) \{\z/).not_nil!
          unless admitted_groups.includes?(definition[2])
            return free ? "missing freestanding function attributes" : "missing stack protection"
          end
          caller = definition[1]
        elsif line == "}"
          caller = ""
        elsif line.starts_with?("declare ")
          name = line.match(/@([^ (]+)\(/).try(&.[1])
          return "unsupported scheduler declaration" unless name && intrinsic?(name)
        elsif line.starts_with?("@ad_parse_text_") || line.starts_with?("  store ptr @ad_parse_text_")
          return "unverified parser literal" unless data.accept?(line, caller)
        elsif line.includes?(" asm ")
          unless helpers.includes?(caller) && template?(caller, line) && transitions.add?(caller)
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
          elsif name == "ad_poll_wait"
            return "unverified poll call in #{caller}" unless poll_wait_call?(caller, call[1], call[3])
          end
        elsif line.includes?('@') && !line.starts_with?(';') && !line.starts_with?("source_filename = ")
          return "unexpected scheduler symbol reference"
        elsif line.includes?(" invoke ") || line.includes?(" callbr ")
          return "unsupported scheduler control transfer"
        end
      end
      return "incomplete parser literals" unless data.complete?
      return "incomplete kernel helper" unless helpers == transitions && helpers == called
      traps.concat(transitions)
      nil
    end

    # The pinned frontend must constrain every definition, including the
    # helpers that are later inlined. Check machine registers independently.
    private def freestanding_group?(attributes : String) : Bool
      flags = attributes.partition('"').first.split
      return false unless flags.includes?("noredzone") && flags.includes?("nounwind")
      return false if flags.any? { |flag| flag.starts_with?("ssp") }
      features = attributes.match(/"target-features"="([^"]+)"/).try(&.[1].split(','))
      return false unless features
      if @target == SchedulerKernel::FREE_AARCH64
        return false unless features.includes?("+strict-align") && !features.includes?("-strict-align")
      end
      disabled = SchedulerKernel.x86?(@target) ? %w(-mmx -sse -sse2 -x87) : %w(-fp-armv8 -neon)
      disabled.all? { |feature| features.includes?(feature) && !features.includes?("+#{feature[1..]}") }
    end

    private def intrinsic?(name : String) : Bool
      name.matches?(/\Allvm\.s(add|sub|mul)\.with\.overflow\.i32\z/)
    end

    private def watches? : Bool
      @read || @write || @watch
    end

    private def epoll_signature?(name : String, line : String) : Bool
      case name
      when "ad_sys_epoll_create"
        !watches? || line.matches?(/\Adefine internal i32 @ad_sys_epoll_create\(\) #\d+ \{\z/)
      when "ad_sys_epoll_ctl"
        !watches? || line.matches?(/\Adefine internal i32 @ad_sys_epoll_ctl\(i32 noundef %\d+, i32 noundef %\d+, i32 noundef %\d+, ptr noundef %\d+\) #\d+ \{\z/)
      when "ad_sys_epoll_wait"
        !watches? || line.matches?(/\Adefine internal i32 @ad_sys_epoll_wait\(i32 noundef %\d+, ptr noundef %\d+, i32 noundef %\d+, i32 noundef %\d+\) #\d+ \{\z/)
      else
        true
      end
    end

    private def template?(name : String, line : String) : Bool
      block = line.match(/\A  %\d+ = call i64 asm sideeffect "([^"]+)", "([^"]+)"\(([^()]*)\) #\d+, !srcloc !\d+\z/)
      return false unless block
      number = SchedulerKernel.linux_selectors(@target)[name]?
      return false unless number
      sequence = [] of String
      if @target == SchedulerKernel::LINUX_X86_64
        case name
        when "ad_sys_flags"
          sequence.concat(["movl $$3, %esi", "xorl %edx, %edx"])
          registers, count = "={ax},{di},~{rsi},~{rdx}", 1
        when "ad_sys_poll"
          sequence.concat(["xorl %r10d, %r10d", "movl $$8, %r8d"])
          registers, count = "={ax},{di},{si},{dx},~{r10},~{r8}", 3
        when "ad_sys_clock"
          sequence << "movl $$7, %edi"
          registers, count = "={ax},{si},~{rdi}", 1
        when "ad_sys_epoll_create"
          sequence << "movl $$524288, %edi"
          registers, count = "={ax},~{rdi}", 0
        when "ad_sys_epoll_ctl"
          registers, count = "={ax},{di},{si},{dx},{r10}", 4
        when "ad_sys_epoll_wait"
          sequence.concat(["xorl %r8d, %r8d", "movl $$8, %r9d"])
          registers, count = "={ax},{di},{si},{dx},{r10},~{r8},~{r9}", 4
        when "ad_sys_close"
          registers, count = "={ax},{di}", 1
        else
          registers, count = "={ax},{di},{si},{dx}", 3
        end
        sequence << "movl $$#{number}, %eax" << "syscall"
        registers += ",~{rcx},~{r11},~{cc},~{memory},~{dirflag},~{fpsr},~{flags}"
      else
        case name
        when "ad_sys_flags"
          sequence.concat(["mov x1, #3", "mov x2, #0"])
          registers, count = "={x0},{x0},~{x1},~{x2}", 1
        when "ad_sys_poll"
          sequence.concat(["mov x3, #0", "mov x4, #8"])
          registers, count = "={x0},{x1},{x2},{x0},~{x3},~{x4}", 3
        when "ad_sys_clock"
          sequence << "mov x0, #7"
          registers, count = "={x0},{x1}", 1
        when "ad_sys_epoll_create"
          sequence << "mov x0, #524288"
          registers, count = "={x0}", 0
        when "ad_sys_epoll_ctl"
          registers, count = "={x0},{x1},{x2},{x3},{x0}", 4
        when "ad_sys_epoll_wait"
          sequence.concat(["mov x4, #0", "mov x5, #8"])
          registers, count = "={x0},{x1},{x2},{x3},{x0},~{x4},~{x5}", 4
        when "ad_sys_close"
          registers, count = "={x0},{x0}", 1
        else
          registers, count = "={x0},{x1},{x2},{x0}", 3
        end
        sequence << "mov x8, ##{number}" << "svc #0"
        registers += ",~{x8},~{cc},~{memory}"
      end
      block[1] == sequence.join(%q(\0A\09)) && block[2] == registers &&
        block[3].gsub(/%\d+/, "%") == Array.new(count, "i64 %").join(", ")
    end

    private def admitted?(caller : String, name : String, result : String, args : String) : Bool
      case name
      when "ad_sys_clock"
        caller == "ad_now" && result == "i32" && args.matches?(/\Aptr noundef %\d+\z/)
      when "ad_sys_poll"
        caller == "ad_poll_wait" && result == "i32" &&
          args.matches?(/\Aptr noundef %\d+, i64 noundef %\d+, ptr noundef %\d+\z/)
      when "ad_sys_read", "ad_sys_write"
        caller == (name == "ad_sys_read" ? "ad_read_progress" : "ad_write_progress") && result == "i64" &&
          args.matches?(/\Ai32 noundef %\d+, ptr noundef %\d+, i64 noundef %\d+\z/)
      when "ad_sys_flags", "ad_sys_close"
        (caller == (name == "ad_sys_flags" ? "ad_execute" : "ad_drop_fd") ||
          name == "ad_sys_close" && watches? && caller == "ad_reactor_close") && result == "i32" &&
          args.matches?(/\Ai32 noundef %\d+\z/)
      when "ad_sys_epoll_create"
        watches? && caller == "ad_reactor_open" && result == "i32" && args.empty?
      when "ad_sys_epoll_ctl"
        watches? && caller == "ad_reactor_update" && result == "i32" &&
          args.matches?(/\Ai32 noundef %\d+, i32 noundef %\d+, i32 noundef %\d+, ptr noundef %\d+\z/)
      when "ad_sys_epoll_wait"
        watches? && caller == "ad_reactor_wait" && result == "i32" &&
          args.matches?(/\Ai32 noundef %\d+, ptr noundef %\d+, i32 noundef %\d+, i32 noundef %\d+\z/)
      else
        false
      end
    end

    private def poll_wait_call?(caller : String, result : String, args : String) : Bool
      return false unless result == "i32"
      if caller != "ad_poll"
        @io && SchedulerKernel.admission_poll?(caller, args, 64, @admission_fds)
      else
        if @read || @write || (@io && @watch)
          args.matches?(/\Aptr noundef %\d+, i64 noundef %\d+, i32 noundef %\d+\z/)
        else
          @timer && args.matches?(/\Aptr noundef null, i64 noundef 0, i32 noundef %\d+\z/)
        end
      end
    end
  end
end
