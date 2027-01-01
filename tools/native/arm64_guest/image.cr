require "../../../src/adamas_v2"
require "digest/sha256"

module AdamasV2
  # A single image profile. All three Adamas exports are relocation free.
  # Only the three audited BL instructions change at link time.
  class Arm64Guest
    SOURCE     = __DIR__
    PAGE       =  0x4000
    BASE       = 0x40000
    TARGET     = SchedulerKernel::FREE_AARCH64
    MANIFEST   = File.expand_path("../freestanding-aarch64.json", __DIR__)
    BOOT_BYTES = 0x1000
    private record Export, path : String, text : Bytes, proof : SchedulerExplanation

    getter elf : Bytes
    getter proof : SchedulerExplanation
    getter fault_proof : SchedulerExplanation
    getter fault_offset : Int32
    getter svc_proof : SchedulerExplanation
    getter svc_offset : Int32

    private def initialize(@elf, kernel : Export, fault : Export, svc : Export)
      @text, @proof = kernel.text, kernel.proof
      @fault_text, @fault_proof = fault.text, fault.proof
      @fault_offset = BOOT_BYTES + @text.size
      @svc_text, @svc_proof = svc.text, svc.proof
      @svc_offset = @fault_offset + @fault_text.size
      verified_code(@elf)
    end

    private def self.export(work : String, source : String, file : String, name : String,
                            parameters : String, tools : NativeToolchain) : Export
      provider = FileSourceProvider.new(project_root: source, workspace_id: "guest", resolution_root_id: "guest")
      session = CompileSession.new(source_provider: provider, unit_parser: FrontendSingleUnitParserPort.new,
        experimental_adamas: true, budget: CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1, max_file_bytes: 16_384_i64,
        max_aggregate_bytes: 16_384_i64, parse_budget: ParseBudget.new))
      snapshot = session.run(root_path: File.join(source, file), target: TARGET)
      unless snapshot.readiness.ready_for_semantic_phase?
        raise ArgumentError.new(snapshot.diagnostics.first?.try(&.message) || "invalid guest source")
      end

      # Explain and publish from the same captured revision. Publication
      # separately runs the compiler's IR and machine gates on its own object.
      out_dir = File.join(work, name)
      check = NativeSliceCompiler.new(MANIFEST, scheduler_explain: true).compile(snapshot, out_dir, TARGET, "release")
      if error = check.diagnostic
        raise ArgumentError.new(error.message)
      end
      proof = check.explanation.not_nil!
      unless proof.entry == name && proof.no_alloc? && proof.ir_kernel_helpers.empty? && proof.heap.try(&.peak_bytes) == 0
        raise ArgumentError.new("expected a closed no alloc #{name} with zero heap")
      end
      result = NativeSliceCompiler.new(MANIFEST).compile(snapshot, out_dir, TARGET, "release")
      if error = result.diagnostic
        raise ArgumentError.new(error.message)
      end
      paths = result.export_paths.not_nil!
      header = File.read(paths[:header_path])
      unless header.includes?("struct #{name}_result { int32_t value, detail, cleanup; };") &&
             header.includes?("int32_t #{name}(#{parameters}, struct #{name}_result *out);") &&
             header.includes?("#{name.upcase}_OK = 0,") && header.includes?("#{name.upcase}_OVERFLOW = 8,")
        raise ArgumentError.new("unexpected #{name} ABI")
      end
      object = paths[:object_path]
      Export.new(object, checked_text(object, name, tools.tool_path("llvm_objdump")), proof)
    end

    def self.build(work : String, source = SOURCE) : self
      tools = NativeToolchain.new(MANIFEST)
      kernel = export(work, source, "main.adm", "kernel_main", "int32_t", tools)
      fault = export(work, source, "fault.adm", "fault_main", "int32_t, int32_t", tools)
      svc = export(work, source, "svc.adm", "svc_main", "int32_t, int32_t", tools)
      rx_size = BOOT_BYTES + kernel.text.size + fault.text.size + svc.text.size
      raise ArgumentError.new("kernel and vectors exceed one RX page") if rx_size > PAGE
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
                   ["-T", File.join(__DIR__, "kernel.ld"), "-o", path, start, kernel.path, fault.path, svc.path])
      linked = File.read(path).to_slice
      # LLD 23 reserves two aligned, zeroed section header slots even
      # with -z nosectionheader. Check and remove only that unmapped tail.
      finish = PAGE + rx_size
      unless linked.size == ((finish + 7) & ~7) + 2 * 64 && linked[finish..].all?(&.zero?)
        raise ArgumentError.new("unexpected LLD trailer")
      end
      new(linked[0, finish], kernel, fault, svc)
    end

    private def self.command(tool : String, args : Array(String)) : Nil
      status = Process.run(tool, args, error: Process::Redirect::Inherit, clear_env: true)
      raise ArgumentError.new("#{File.basename(tool)} failed") unless status.success?
    end

    # Keep the bytes consumed by the machine checker, never an extraction
    # from the linked file or a second read of the input after running LLD.
    private def self.checked_text(path : String, name : String, objdump : String) : Bytes
      reader = SchedulerElfProof::Reader.new(File.read(path).to_slice, false, true)
      reader.parse!
      reader.disassemble!(path, objdump)
      SchedulerElfProof::Machine.new(reader, name, Set(String).new, {} of String => Int32).check!
      loaded = reader.sections.select { |s| s.flags & 2 != 0 }
      text = loaded.first
      entry = reader.functions[{text.index, 0_i64}]?
      unless loaded.size == 1 && text.code? && text.name == ".text" && reader.relocs.empty? &&
             entry.try(&.name) == name && text.size <= PAGE - BOOT_BYTES
        raise ArgumentError.new("expected a single relocation-free code page starting at #{name}")
      end
      reader.bytes[text.offset, text.size]
    end

    # Independent encoding of start.S, including every unused byte. Build
    # all three direct calls from the sizes of the checked inputs, never from ELF.
    private def bridge : Bytes
      bytes = Bytes.new(BOOT_BYTES)
      write = ->(pos : Int32, word : UInt32) { IO::ByteFormat::LittleEndian.encode(word, bytes[pos, 4]) }
      kernel_call = 0x94000000_u32 | ((BOOT_BYTES - 0x28) // 4).to_u32
      fault_call = 0x94000000_u32 | ((@fault_offset - 0x130) // 4).to_u32
      reject = 0xd4015b82_u32 # hvc #0xadc
      stop = 0x14000000_u32   # b .
      # Install VBAR, initialize both stacks, select normal entry or a probe.
      {
        0xd2a000c9_u32, 0xd5184109_u32, 0x10003fc9_u32, 0xd518c009_u32, 0xd5033fdf_u32, 0xd2a00109_u32,
        0x9100013f_u32, 0x3500016f_u32, 0xd10043ff_u32, 0x910003e1_u32,
        kernel_call, 0x29400be1_u32, 0xb9400be3_u32, 0x910043ff_u32,
        0xd5384244_u32, 0xd4015b42_u32, stop,
      }.each_with_index { |word, i| write.call(i * 4, word) }
      {
        0x710005ff_u32, 0x540001a0_u32, 0x710009ff_u32, 0x540001a0_u32,
        0x71000dff_u32, 0x540001a0_u32, 0x710011ff_u32, 0x540001e0_u32,
        0x710015ff_u32, 0x540008a0_u32, reject,
      }.each_with_index { |word, i| write.call(0x48 + i * 4, word) }
      {
        0_u32, reject, 0x1e2703e0_u32, reject, 0xd10023ff_u32, 0xf94003e9_u32,
        reject, 0_u32, 0xd1003fe9_u32, 0xf900013f_u32, reject,
      }.each_with_index { |word, i| write.call(0x80 + i * 4, word) }
      # Save interrupted SP, select SP_EL0, capture state and pass EC and DFSC.
      {
        0x910003f7_u32, 0xd50040bf_u32, 0xd5033fdf_u32, 0xaa0003f8_u32,
        0xd5385213_u32, 0xd5384034_u32, 0xd5386015_u32, 0xd5384016_u32,
        0xd10043ff_u32, 0x531a7e60_u32,
        0x53001661_u32, 0x910003e2_u32, fault_call, 0x29400be1_u32,
        0xb9400be3_u32, 0x910043ff_u32, 0xd5384244_u32, 0xd4015b62_u32, stop,
      }.each_with_index { |word, i| write.call(0x100 + i * 4, word) }
      # Two SVC instructions, each followed immediately by a distinct HVC.
      {
        0xd2e80009_u32, 0xd10043ff_u32, 0xa9007be1_u32, 0xeb1f03ff_u32,
        0xd4024681_u32, 0xd4015ba2_u32, 0xeb01013f_u32, 0xd4124681_u32, 0xd4015bc2_u32, stop,
      }.each_with_index { |word, i| write.call(0x180 + i * 4, word) }
      # Slot 4 selects SP_EL0, saves x0/x1, then separates EC 0x15 from
      # terminal faults. The non-SVC path restores both registers and SP.
      {
        0xd50040bf_u32, 0xd5033fdf_u32, 0xd10483ff_u32, 0xa90107e0_u32,
        0xd5385200_u32, 0x531a7c01_u32, 0x7100543f_u32, 0x540000a0_u32,
        0xa94107e0_u32, 0x910483ff_u32, 0xd50041bf_u32, 0x17ffffb5_u32,
      }.each_with_index { |word, i| write.call(0x200 + i * 4, word) }
      # Paired saves and restores for x2..x29 at byte offset 16 + 8 * reg.
      14.times do |i|
        reg = (2 + 2 * i).to_u32
        pair = ((reg + 2) << 15) | ((reg + 1) << 10) | (31_u32 << 5) | reg
        write.call(0x230 + i * 4, 0xa9000000_u32 | pair)
        write.call(0x304 + i * 4, 0xa9400000_u32 | pair)
      end
      # Save LR and the system registers. Bind the full ESR and SPSR to
      # the expected return PC, then call the separately verified service.
      svc_call = 0x94000000_u32 | ((@svc_offset - 0x2cc) // 4).to_u32
      {
        0xa91003fe_u32, 0xd5384021_u32, 0xd5384002_u32, 0xa9110be1_u32,
        0x10fff8e3_u32, 0xeb03003f_u32, 0x540000a1_u32, 0x52824683_u32, 0x72aac003_u32, 0x52ac0004_u32, 0x14000007_u32,
        0x10fff863_u32, 0xeb03003f_u32, 0x54000561_u32, 0x52924683_u32, 0x72aac003_u32, 0x52b20004_u32,
        0xeb03001f_u32, 0x540004c1_u32, 0x910f1484_u32, 0xeb04005f_u32, 0x54000461_u32,
        0x53003c00_u32, 0xb94013e1_u32, 0x910003e2_u32, svc_call,
        # Refuse nonzero status, detail, cleanup or changed ELR/SPSR.
        0x350003c0_u32, 0x29408be1_u32, 0x35000381_u32, 0x35000362_u32,
        0xa9510be1_u32, 0xd5384023_u32, 0xeb03003f_u32, 0x540002e1_u32,
        0xd5384003_u32, 0xeb03005f_u32, 0x54000281_u32, 0xb98003e0_u32, 0xf9400fe1_u32,
      }.each_with_index { |word, i| write.call(0x268 + i * 4, word) }
      # Restore x30 and SP_EL0, then ERET. Error paths terminate at HVC.
      {0xf94083fe_u32, 0x910483ff_u32, 0xd69f03e0_u32, 0xd4015be2_u32, stop}.each_with_index do |word, i|
        write.call(0x33c + i * 4, word)
      end
      16.times do |slot|
        # Only synchronous EL1h may branch from +0xa00 to +0x200.
        hvc = 0xd4016002_u32 | (slot.to_u32 << 5) # hvc #(0xb00 + slot)
        write.call(0x800 + slot * 128, slot == 4 ? 0x17fffe00_u32 : hvc)
        write.call(0x804 + slot * 128, stop)
      end
      bytes
    end

    # LLD emits a sectionless ELF. Check every byte, then hand exactly the
    # verified PT_LOAD slice to the host. No file is reopened by the loader.
    def verified_code(bytes : Bytes) : Bytes
      size = @svc_offset + @svc_text.size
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
      raise ArgumentError.new("changed startup or vector table") unless bytes[PAGE, BOOT_BYTES] == bridge
      raise ArgumentError.new("changed Adamas text") unless bytes[PAGE + BOOT_BYTES, @text.size] == @text
      raise ArgumentError.new("changed fault_main text") unless bytes[PAGE + @fault_offset, @fault_text.size] == @fault_text
      raise ArgumentError.new("changed svc_main text") unless bytes[PAGE + @svc_offset, @svc_text.size] == @svc_text
      bytes[PAGE, size]
    end
  end
end
