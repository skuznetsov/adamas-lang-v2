module AdamasV2
  # Private XNU calling convention. The spelling and instruction checks
  # must agree with the generated runtime on this exact target.
  module SchedulerKernel
    TARGET = "aarch64-apple-darwin25.6.0"

    SELECTORS = {
      "ad_sys_read"     => 396,
      "ad_sys_write"    => 397,
      "ad_sys_close"    => 399,
      "ad_sys_flags"    => 406,
      "ad_sys_poll"     => 417,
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
