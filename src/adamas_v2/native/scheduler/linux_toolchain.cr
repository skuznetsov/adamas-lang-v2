require "./kernel"

module AdamasV2
  private class NativeToolchain
    ELF_ENV = {"LC_ALL" => "C", "PATH" => "/usr/bin:/bin"}

    # Cross compilation needs neither a target sysroot nor a host SDK.
    # Arguments are compiler-owned, including version probes and link flags.
    def verify_elf_scheduler! : Nil
      free = SchedulerKernel.freestanding?(@target)
      profile = free ? "freestanding-scheduler-no-alloc-v1" : "linux-scheduler-no-alloc-v1"
      unless SchedulerKernel.elf?(@target) && @document["schema"].as_i == 1 &&
             @document["profile"].as_s == profile && @document["llvm_version"].as_s == "22.1.8" &&
             (free || @document["lld_version"].as_s == "23.1.8")
        mismatch("unsupported ELF scheduler toolchain profile")
      end
      verify_oracle_manifest!
      header = @document["stdint"]
      mismatch("expected a freestanding stdint.h") unless File.basename(header["path"].as_s) == "stdint.h"
      verify_hash!(header["path"].as_s, header["sha256"].as_s, "freestanding stdint.h")
      mismatch("missing ELF toolchain inputs") if @document["link_inputs"].as_a.empty?
      verify_link_inputs!
      tools = %w(clang llvm_as opt llc llvm_objdump)
      tools << "linker" unless free
      tools.each do |name|
        path = tool_path(name)
        verify_hash!(path, @document["tools"][name]["sha256"].as_s, "#{name} executable")
        output = IO::Memory.new
        status = Process.run(path, ["--version"], env: ELF_ENV, clear_env: true, output: output, error: output)
        version = name == "linker" ? "LLD 23.1.8" : "22.1.8"
        mismatch("#{name} version differs from the ELF manifest") unless status.success? && output.to_s.includes?(version)
      end
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      mismatch("ELF scheduler toolchain verification failed: #{error.message}")
    end

    def elf_stdint : String
      @document["stdint"]["path"].as_s
    end
  end
end
