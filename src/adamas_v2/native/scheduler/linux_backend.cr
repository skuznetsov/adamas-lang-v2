require "./linux_toolchain"
require "./elf_proof"
require "./linux_start"

module AdamasV2
  private class LLVMScalarBackend
    private def elf_run!(tool : String, args : Array(String), span : SourceSpan,
                         code = NativeDiagnosticCode::BackendFailure) : Nil
      log = IO::Memory.new
      status = Process.run(@toolchain.tool_path(tool), args, output: log, error: log,
        env: NativeToolchain::ELF_ENV, clear_env: true)
      unless status.success?
        raise NativeBackendAbort.new(code, "ELF scheduler #{tool} failed: #{log.to_s.strip}", span)
      end
    end

    private def elf_header!(program : SchedulerProgram, name : String, stage : String, work : String, flags : Array(String)) : Nil
      # No target libc is installed or linked by this profile. Reserve the
      # common hosted entry points and POSIX access macros explicitly.
      reserved = %w(read write close open openat poll ppoll select pselect fcntl errno clock_gettime
        malloc free calloc realloc aligned_alloc posix_memalign memcpy memmove memset memcmp strlen
        exit abort printf puts putchar fprintf sprintf snprintf stdin stdout stderr time sleep usleep
        nanosleep syscall fork execve wait signal raise pthread_create pthread_exit mmap munmap brk sbrk)
      if reserved.includes?(name) || name.upcase.in?("F", "R", "W", "X")
        raise NativeBackendAbort.new(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduled export '#{name}' conflicts with a reserved C ABI name", program.span)
      end
      header = program.export_header(name)
      File.write(File.join(stage, "scalar_export.h"), header.declaration)
      probe = File.join(work, "client.c")
      File.write(probe, header.syntax_probe)
      {"c11", "c23", "c++20"}.each do |standard|
        language = standard.starts_with?("c++") ? "c++" : "c"
        elf_run!("clang", flags + ["-x", language, "-std=#{standard}", "-fsyntax-only", probe],
          program.span, NativeDiagnosticCode::UnsupportedSyntax)
      end
    end

    private def compile_elf_scheduler(program : SchedulerProgram, stage : String, destination : String,
                                      mode : String, harness : Bool) : NativeCompileResult
      span = program.span
      unless program.no_alloc?
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven, "ELF requires scheduler no alloc", span)
      end
      target = @toolchain.target
      free = SchedulerKernel.freestanding?(target)
      if free && (!program.name || program.host_effects.requires_host?)
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
          "freestanding requires a named export without I/O, descriptors or timers", span)
      end
      work = File.join(stage, "build")
      Dir.mkdir(work)
      File.copy(@toolchain.elf_stdint, File.join(work, "stdint.h"))
      flags = ["--no-default-config", "-target", target, "-isystem", work, "-I", stage] +
              %w(-ffreestanding -nostdinc -fno-builtin -fno-ident -Werror -fno-color-diagnostics
                -fno-unwind-tables -fno-asynchronous-unwind-tables)
      # The caller supplies the stack. No process TLS, canary, red zone,
      # vector register state or host headers are available on this path.
      flags += %w(-DAD_FREESTANDING=1 -fno-stack-protector -mgeneral-regs-only -mno-red-zone) if free
      # With the EL1 MMU off, even an unaligned integer store to the
      # guest stack can fault. Preserve the IR alignment of each access.
      flags << "-mstrict-align" if target == SchedulerKernel::FREE_AARCH64
      if name = program.name
        elf_header!(program, name, stage, work, flags)
      end

      source = File.join(work, "scheduled.c")
      ir = File.join(work, "scheduled.ll")
      bitcode = File.join(work, "scheduled.bc")
      verified = File.join(work, "verified.bc")
      object = File.join(work, "scheduled.o")
      File.write(source, program.source(harness))
      ir_flags = flags + %w(-std=c11 -Wno-tautological-compare -fPIC
        -fno-jump-tables -Xclang -disable-O0-optnone -S -emit-llvm)
      ir_flags << "-fstack-protector-all" unless free
      elf_run!("clang", ir_flags + [source, "-o", ir], span)
      module_ir = File.read(ir)
      unless module_ir.lines.select(&.starts_with?("target triple = ")) == [%Q(target triple = "#{target}")]
        raise NativeBackendAbort.new(NativeDiagnosticCode::TargetMismatch, "ELF scheduler LLVM target differs", span)
      end
      helpers = program.host_effects.verify!(module_ir, span, target)
      program.verified_ir!(helpers)
      layout = nil.as(SchedulerMemoryLayout?)
      layout = elf_memory_layout!(program, work, ir_flags, module_ir) if program.explain?
      File.open(ir, "a") { |file| file << SchedulerKernel::STACK_FAILURE } unless free
      elf_run!("llvm_as", [ir, "-o", bitcode], span)
      pipeline = mode == "release" ? "default<O2>,verify" : "verify"
      elf_run!("opt", ["-passes=#{pipeline}", bitcode, "-o", verified], span)
      # Preserve distinct canary loads and their operand order. In particular,
      # machine CSE can reuse the original AArch64 guard for the exit check.
      machine = %w(-relocation-model=pic -filetype=obj -O2)
      machine += %w(-disable-machine-cse -enable-misched=false -enable-post-misched=false -disable-post-ra) unless free
      elf_run!("llc", machine + ["-mtriple=#{target}", verified, "-o", object], span)
      entry = program.name || (harness ? "ad_schedule" : "main")
      SchedulerElfProof.verify!(object, entry, span, helpers, target, @toolchain.tool_path("llvm_objdump"))
      program.verified_object!
      program.memory_layout = layout if layout
      if program.name
        File.rename(object, File.join(stage, "scalar_export.o"))
        result = NativeCompileResult.new(nil, nil, export_paths: {
          object_path: File.join(destination, "scalar_export.o"),
          header_path: File.join(destination, "scalar_export.h"),
        })
      else
        linux_link!(object, stage, work, flags, span, harness)
        result = NativeCompileResult.new(File.join(destination, "program"), nil)
      end
      FileUtils.rm_r(work)
      result
    end

    private def elf_memory_layout!(program : SchedulerProgram, work : String,
                                   flags : Array(String), source_llvm : String) : SchedulerMemoryLayout
      witness = File.join(work, "memory_layout.c")
      output = File.join(work, "memory_layout.ll")
      File.write(witness, SchedulerMemoryLayout::WITNESS_SOURCE)
      elf_run!("clang", flags + [witness, "-o", output], program.span)
      SchedulerMemoryLayout.from_llvm!(File.read(output), source_llvm, program.span)
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : IO::Error
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure,
        "cannot inspect scheduler memory layout: #{error.message}", program.span)
    end
  end
end
