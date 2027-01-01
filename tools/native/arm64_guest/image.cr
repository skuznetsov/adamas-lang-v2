require "../../../src/adamas_v2"
require "digest/sha256"

module AdamasV2
  # A single image profile. The Adamas part is position independent and
  # needs no relocation. Only the audited stub's BL changes at link time.
  class Arm64Guest
    SOURCE   = __DIR__
    PAGE     =  0x4000
    BASE     = 0x40000
    TARGET   = SchedulerKernel::FREE_AARCH64
    MANIFEST = File.expand_path("../freestanding-aarch64.json", __DIR__)
    START    = {
      0xd2a00109_u32, 0x9100013f_u32, # mov x9, #0x80000; mov sp, x9
      0xd10043ff_u32, 0x910003e1_u32, # sub sp, sp, #16; mov x1, sp
      0x94000006_u32,                 # bl +24 to kernel_main at text offset 0
      0x29400be1_u32, 0xb9400be3_u32, # ldp w1, w2, [sp]; ldr w3, [sp, #8]
      0x910043ff_u32, 0xd5384244_u32, # add sp, sp, #16; mrs x4, CurrentEL
      0xd4015b42_u32,                 # hvc #0xada
    }
    BOOT_BYTES = START.size * 4

    getter elf : Bytes
    getter proof : SchedulerExplanation

    private def initialize(@elf, @text : Bytes, @proof)
      verified_code(@elf)
    end

    def self.build(work : String, source = SOURCE) : self
      provider = FileSourceProvider.new(project_root: source, workspace_id: "guest", resolution_root_id: "guest")
      session = CompileSession.new(source_provider: provider, unit_parser: FrontendSingleUnitParserPort.new,
        experimental_adamas: true, budget: CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1, max_file_bytes: 16_384_i64,
        max_aggregate_bytes: 16_384_i64, parse_budget: ParseBudget.new))
      snapshot = session.run(root_path: File.join(source, "main.adm"), target: TARGET)
      unless snapshot.readiness.ready_for_semantic_phase?
        raise ArgumentError.new(snapshot.diagnostics.first?.try(&.message) || "invalid guest source")
      end

      # Explain and publish from the same captured revision. Publication
      # separately runs the compiler's IR and machine gates on its own object.
      out_dir = File.join(work, "export")
      check = NativeSliceCompiler.new(MANIFEST, scheduler_explain: true).compile(snapshot, out_dir, TARGET, "release")
      if error = check.diagnostic
        raise ArgumentError.new(error.message)
      end
      proof = check.explanation.not_nil!
      unless proof.entry == "kernel_main" && proof.no_alloc? && proof.ir_kernel_helpers.empty? && proof.heap.try(&.peak_bytes) == 0
        raise ArgumentError.new("expected a closed no alloc kernel_main with zero heap")
      end
      result = NativeSliceCompiler.new(MANIFEST).compile(snapshot, out_dir, TARGET, "release")
      if error = result.diagnostic
        raise ArgumentError.new(error.message)
      end
      paths = result.export_paths.not_nil!
      header = File.read(paths[:header_path])
      unless header.includes?("struct kernel_main_result { int32_t value, detail, cleanup; };") &&
             header.includes?("int32_t kernel_main(int32_t, struct kernel_main_result *out);") &&
             header.includes?("KERNEL_MAIN_OK = 0,") && header.includes?("KERNEL_MAIN_OVERFLOW = 8,")
        raise ArgumentError.new("unexpected kernel_main ABI")
      end
      tools = NativeToolchain.new(MANIFEST)
      object = paths[:object_path]
      text = checked_text(object, tools.tool_path("llvm_objdump"))
      start = File.join(work, "start.o")
      path = File.join(work, "kernel.elf")
      command(tools.tool_path("clang"), ["--no-default-config", "-target", TARGET, "-nostdinc", "-c",
                                         File.join(__DIR__, "start.S"), "-o", start])
      # Share just the host LLD pin. No Linux startup files or libraries.
      linker = JSON.parse(File.read(File.expand_path("../linux-aarch64.json", __DIR__)))["tools"]["linker"]
      lld = linker["path"].as_s
      raise ArgumentError.new("LLD pin mismatch") unless Digest::SHA256.hexdigest(File.read(lld)) == linker["sha256"].as_s
      command(lld, %w(-m aarch64elf -static -nostdlib --strip-all --no-undefined --no-relax --fatal-warnings
        --orphan-handling=error -z nosectionheader -z max-page-size=0x4000 -z common-page-size=0x4000) +
                   ["-T", File.join(__DIR__, "kernel.ld"), "-o", path, start, object])
      linked = File.read(path).to_slice
      # LLD 23 reserves two aligned, zeroed section header slots even
      # with -z nosectionheader. Check and remove only that unmapped tail.
      finish = PAGE + BOOT_BYTES + text.size
      unless linked.size == ((finish + 7) & ~7) + 2 * 64 && linked[finish..].all?(&.zero?)
        raise ArgumentError.new("unexpected LLD trailer")
      end
      new(linked[0, finish], text, proof)
    end

    private def self.command(tool : String, args : Array(String)) : Nil
      status = Process.run(tool, args, error: Process::Redirect::Inherit, clear_env: true)
      raise ArgumentError.new("#{File.basename(tool)} failed") unless status.success?
    end

    # Keep the bytes consumed by the machine checker, never an extraction
    # from the linked file or a second read of the input after running LLD.
    private def self.checked_text(path : String, objdump : String) : Bytes
      reader = SchedulerElfProof::Reader.new(File.read(path).to_slice, false, true)
      reader.parse!
      reader.disassemble!(path, objdump)
      SchedulerElfProof::Machine.new(reader, "kernel_main", Set(String).new, {} of String => Int32).check!
      loaded = reader.sections.select { |s| s.flags & 2 != 0 }
      text = loaded.first
      entry = reader.functions[{text.index, 0_i64}]?
      unless loaded.size == 1 && text.code? && text.name == ".text" && reader.relocs.empty? &&
             entry.try(&.name) == "kernel_main" && text.size <= PAGE - BOOT_BYTES
        raise ArgumentError.new("expected a single relocation-free code page starting at kernel_main")
      end
      reader.bytes[text.offset, text.size]
    end

    # LLD emits a sectionless ELF. Check every byte, then hand exactly the
    # verified PT_LOAD slice to the host. No file is reopened by the loader.
    def verified_code(bytes : Bytes) : Bytes
      size = BOOT_BYTES + @text.size
      raise ArgumentError.new("unexpected ELF size") unless bytes.size == PAGE + size
      r = SchedulerElfProof::Reader.new(bytes, false, true)
      unless bytes[0, 16] == "\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0".to_slice &&
             r.u16(16) == 2 && r.u16(18) == 183 && r.u32(20) == 1 && r.signed64(24) == BASE &&
             r.signed64(32) == 64 && r.signed64(40) == 0 && r.u32(48) == 0 &&
             r.u16(52) == 64 && r.u16(54) == 56 && r.u16(56) == 1 && r.u16(58) == 64 &&
             r.u16(60) == 0 && r.u16(62) == 0
        raise ArgumentError.new("unexpected ARM64 ELF header")
      end
      unless r.u32(64) == 1 && r.u32(68) == 5 && r.signed64(72) == PAGE &&
             r.signed64(80) == BASE && r.signed64(88) == BASE && r.signed64(96) == size &&
             r.signed64(104) == size && r.signed64(112) == PAGE
        raise ArgumentError.new("expected one fixed RX load segment")
      end
      raise ArgumentError.new("nonzero ELF padding") unless bytes[120...PAGE].all?(&.zero?)
      START.each_with_index do |word, i|
        raise ArgumentError.new("changed startup word #{i}") unless r.u32(PAGE + 4_i64 * i) == word
      end
      raise ArgumentError.new("changed Adamas text") unless bytes[PAGE + BOOT_BYTES, @text.size] == @text
      bytes[PAGE, size]
    end
  end
end
