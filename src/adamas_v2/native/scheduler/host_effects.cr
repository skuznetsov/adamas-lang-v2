require "set"

module AdamasV2
  # Audit the pinned Clang spelling before optimization erases arguments
  # and caller names. Accept only calls from the generated runtime. The
  # final Mach-O may use a subset when optimization removes dead paths.
  class SchedulerHostEffects
    def initialize(@io : Bool, @timer : Bool, @read : Bool, @write : Bool)
    end

    def verify!(ir : String, span : SourceSpan) : Set(String)
      imports = Set(String).new
      if reason = failure(ir, imports)
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
          "cannot prove scheduler no alloc: #{reason}", span)
      end
      imports
    end

    def failure(ir : String, imports = Set(String).new) : String?
      protected_groups = Set(String).new
      functions = Set(String).new
      ir.each_line do |line|
        if group = line.match(/\Aattributes (#\d+) = \{ .*?\bsspreq\b/)
          protected_groups << group[1]
        elsif line.starts_with?("define ")
          definition = line.match(/@(\w+)\(.*\) (#\d+) \{\z/)
          return "unsupported scheduler definition" unless definition
          functions << definition[1]
        end
      end
      return "missing protected scheduler definitions" if functions.empty?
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
          return "unsupported scheduler declaration" unless name && (intrinsic?(name) || available?(symbol(name)))
        elsif line.includes?(" call ")
          call = line.match(/ call (.+?) @([^ (]+)\(([^@()]*)\)(?: #\d+)?\z/)
          return "indirect or unsupported scheduler call" unless call
          name = call[2]
          next if functions.includes?(name) || intrinsic?(name)
          host = symbol(name)
          unless available?(host) && admitted?(caller, host, call[1], call[3])
            return "unverified host call #{host} in #{caller}"
          end
          imports << host
        elsif line.includes?('@') && !line.starts_with?(';') && !line.starts_with?("source_filename = ")
          return "unexpected scheduler symbol reference"
        elsif line.includes?(" asm ") || line.includes?(" invoke ") || line.includes?(" callbr ")
          return "unsupported scheduler control transfer"
        end
      end
      nil
    end

    private def intrinsic?(name : String) : Bool
      name.matches?(/\Allvm\.s(add|sub|mul)\.with\.overflow\.i32\z/)
    end

    # Darwin SDK declarations may explicitly supply the Mach-O spelling.
    private def symbol(name : String) : String
      name.starts_with?("\"\\01_") && name.ends_with?('"') ? name[4...-1] : "_#{name}"
    end

    private def available?(host : String) : Bool
      case host
      when "_read"                  then @io && @read
      when "_write"                 then @io && @write
      when "_close", "_fcntl"       then @io
      when "_clock_gettime_nsec_np" then @timer
      when "_poll", "___error"      then @io || @timer
      else                               false
      end
    end

    private def admitted?(caller : String, host : String, result : String, args : String) : Bool
      case host
      when "_fcntl"
        # F_GETFL is 3. The explicit zero supplies the Darwin wrapper's vararg.
        caller == "ad_execute" && result == "i32 (i32, i32, ...)" &&
          args.matches?(/\Ai32 noundef %\d+, i32 noundef 3, i32 noundef 0\z/)
      when "_clock_gettime_nsec_np"
        caller == "ad_now" && result == "i64" && args == "i32 noundef 4" # CLOCK_MONOTONIC_RAW
      when "_read", "_write"
        caller == (host == "_read" ? "ad_read_progress" : "ad_write_progress") && result == "i64" &&
          args.matches?(/\Ai32 noundef %\d+, ptr noundef %\d+, i64 noundef %\d+\z/)
      when "_close"
        caller == "ad_drop_fd" && result == "i32" && args.matches?(/\Ai32 noundef %\d+\z/)
      when "_poll"
        return false unless result == "i32"
        if caller == "ad_execute"
          @io && args.matches?(/\Aptr noundef %\d+, i32 noundef 1, i32 noundef 0\z/)
        elsif caller == "ad_poll"
          if @read || @write
            args.matches?(/\Aptr noundef %\d+, i32 noundef %\d+, i32 noundef %\d+\z/)
          else
            @timer && args.matches?(/\Aptr noundef null, i32 noundef 0, i32 noundef %\d+\z/)
          end
        else
          false
        end
      when "___error"
        result == "ptr" && args.empty? && caller.in?("ad_now", "ad_poll", "ad_execute", "ad_drop_fd", "ad_read_progress", "ad_write_progress")
      else
        false
      end
    end
  end
end
