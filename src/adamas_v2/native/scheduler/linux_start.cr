module AdamasV2
  private class LLVMScalarBackend
    LINUX_START  = {{ read_file("#{__DIR__}/linux_start.S") }}
    LINUX_DRIVER = {{ read_file("#{__DIR__}/linux_driver.c") }}

    private def linux_link!(object : String, stage : String, work : String, flags : Array(String),
                            span : SourceSpan, harness : Bool) : Nil
      source = File.join(work, "start.S")
      start = File.join(work, "start.o")
      exe = File.join(stage, "program")
      File.write(source, LINUX_START)
      args = ["--no-default-config", "-target", @toolchain.target, "-nostdinc", "-c", source, "-o", start]
      args << "-DAD_HARNESS" if harness
      linux_run!("clang", args, span)
      inputs = [start, object]
      if harness
        driver = File.join(work, "driver.c")
        client = File.join(work, "driver.o")
        File.write(driver, LINUX_DRIVER)
        overflow = ScalarCExportHeader::SCHEDULER_STATUSES.index("OVERFLOW").not_nil!
        linux_run!("clang", flags + %w(-std=c11 -O2 -fstack-protector-all -c) +
                            ["-DAD_OVERFLOW=#{overflow}", driver, "-o", client], span)
        inputs << client
      end
      linux_run!("linker", %w(-static --no-undefined -z noexecstack --entry=_start -o) + [exe] + inputs, span)
      unless linux_static_executable?(File.read(exe).to_slice)
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure,
          "invalid static Linux scheduler executable", span)
      end
    end

    # Check the link product separately from the verified scheduler ET_REL.
    private def linux_static_executable?(bytes : Bytes) : Bool
      x86 = @toolchain.target == SchedulerKernel::LINUX_X86_64
      reader = SchedulerElfProof::Reader.new(bytes, x86)
      return false unless bytes.size >= 64 && bytes[0, 7] == "\x7fELF\x02\x01\x01".to_slice &&
                          reader.u16(16_i64) == 2 && reader.u16(18_i64) == (x86 ? 62 : 183) &&
                          reader.u16(54_i64) == 56
      entry = reader.signed64(24_i64)
      ph = reader.signed64(32_i64)
      count = reader.u16(56_i64)
      return false unless entry > 0 && ph >= 64 && ph <= bytes.size - count * 56
      executable = stack = false
      count.times do
        kind = reader.u32(ph)
        flags = reader.u32(ph + 4)
        return false if kind.in?(2, 3) || (flags & 3) == 3 # PT_DYNAMIC, PT_INTERP, W+X
        if kind == 1 && flags == 5
          addr = reader.signed64(ph + 16)
          offset = reader.signed64(ph + 8)
          size = reader.signed64(ph + 32)
          return false unless addr >= 0 && offset >= 0 && size > 0 && size <= bytes.size - offset
          executable ||= entry >= addr && entry - addr < size
        elsif kind == 0x6474e551 # PT_GNU_STACK
          stack = flags == 6
        end
        ph += 56
      end
      executable && stack
    end
  end
end
