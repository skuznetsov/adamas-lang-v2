module AdamasV2
  # Hosted and freestanding ABIs. The spelling and instruction checks
  # must agree with the generated runtime on each exact target.
  module SchedulerKernel
    TARGET = "aarch64-apple-darwin25.6.0"

    LINUX_X86_64  = "x86_64-unknown-linux-gnu"
    LINUX_AARCH64 = "aarch64-unknown-linux-gnu"

    FREE_X86_64  = "x86_64-unknown-none-elf"
    FREE_AARCH64 = "aarch64-unknown-none-elf"

    def self.freestanding?(target : String) : Bool
      target == FREE_X86_64 || target == FREE_AARCH64
    end

    def self.elf?(target : String) : Bool
      linux?(target) || freestanding?(target)
    end

    def self.x86?(target : String) : Bool
      target == LINUX_X86_64 || target == FREE_X86_64
    end

    def self.linux?(target : String) : Bool
      target == LINUX_X86_64 || target == LINUX_AARCH64
    end

    # Admission and rejection may only probe readiness without waiting.
    # Pin the batch to the export signature and the rejected prefix to one
    # descriptor at a time. The scheduler's blocking wait is a separate site.
    def self.admission_poll?(caller : String, args : String, width : Int32, slots : Int32) : Bool
      return false unless (1..64).includes?(slots)
      count = case caller
              when "ad_execute" then slots
              when "ad_reject_prefix"
                return false if slots == 1
                1
              else
                return false
              end
      args.matches?(/\Aptr noundef %\d+, i#{width} noundef #{count}, i32 noundef 0\z/)
    end

    def self.linux_selectors(target : String) : Hash(String, Int32)
      case target
      when LINUX_X86_64
        {"ad_sys_read" => 0, "ad_sys_write" => 1, "ad_sys_close" => 3,
         "ad_sys_flags" => 72, "ad_sys_poll" => 271, "ad_sys_clock" => 228,
         "ad_sys_epoll_create" => 291, "ad_sys_epoll_ctl" => 233, "ad_sys_epoll_wait" => 281}
      when LINUX_AARCH64
        {"ad_sys_read" => 63, "ad_sys_write" => 64, "ad_sys_close" => 57,
         "ad_sys_flags" => 25, "ad_sys_poll" => 73, "ad_sys_clock" => 113,
         "ad_sys_epoll_create" => 20, "ad_sys_epoll_ctl" => 21, "ad_sys_epoll_wait" => 22}
      else
        raise ArgumentError.new("unsupported Linux scheduler ABI")
      end
    end

    SELECTORS = {
      "ad_sys_read"     => 396,
      "ad_sys_write"    => 397,
      "ad_sys_close"    => 399,
      "ad_sys_flags"    => 406,
      "ad_sys_poll"     => 417,
      "ad_sys_kqueue"   => 362,
      "ad_sys_kevent64" => 369,
      "ad_sys_ticks"    => -4,
      "ad_sys_timebase" => -89,
    }

    # The stack protector pass runs after the optimizer. Retain a private
    # terminal instruction as its failure target even before any calls
    # exist. The object verifier checks its exact local binding and bytes.
    STACK_FAILURE = <<-'LLVM'

      @llvm.compiler.used = appending global [1 x ptr] [ptr @__stack_chk_fail], section "llvm.metadata"
      define internal void @__stack_chk_fail() cold noreturn nounwind {
        call void @llvm.trap()
        unreachable
      }
      declare void @llvm.trap()
      LLVM
  end
end
