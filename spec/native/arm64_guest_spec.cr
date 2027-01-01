require "spec"
require "../../tools/native/arm64_guest/host"
require "../support/native_instance_bridge"

private alias Guest = AdamasV2::Arm64Guest

describe "ARM64 kernel link" do
  it "binds the load segment to all three checked exports, the bridge and all 16 vectors" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guest-link") do |work|
      image = Guest.build(work)
      # The instructions after both SVCs are observable host checkpoints.
      rx = image.verified_code(image.elf)
      rx[0x190, 8].should eq(Bytes[0x81, 0x46, 0x02, 0xd4, 0xa2, 0x5b, 0x01, 0xd4])
      rx[0x19c, 8].should eq(Bytes[0x81, 0x46, 0x12, 0xd4, 0xc2, 0x5b, 0x01, 0xd4])
      # VBAR_EL1 + 0x200 must route EL1h sync to the dispatcher at +0x200.
      image.verified_code(image.elf)[0xa00, 4].should eq(Bytes[0x00, 0xfe, 0xff, 0x17])
      image.svc_proof.entry.should eq("svc_main")
      image.svc_proof.no_alloc?.should be_true
      image.svc_proof.heap.not_nil!.peak_bytes.should eq(0)
      image.svc_proof.ir_kernel_helpers.should be_empty
      image.svc_proof.memory.task_capacity.should eq(1)
      image.fault_proof.entry.should eq("fault_main")
      image.fault_proof.no_alloc?.should be_true
      image.fault_proof.heap.not_nil!.peak_bytes.should eq(0)
      image.fault_proof.ir_kernel_helpers.should be_empty
      image.fault_proof.memory.task_capacity.should eq(1)
      image.proof.no_alloc?.should be_true
      image.proof.memory.run_bytes.should be > 0
      image.proof.memory.task_capacity.should eq(2)
      image.proof.heap.not_nil!.peak_bytes.should eq(0)
      image.proof.awaits.size.should eq(1)
      observation = image.proof.awaits.first
      observation.decision.should eq("retained")
      observation.error_type.should eq("BootFault")
      observation.separate_observation?.should be_true
      image.verified_code(image.elf).size.should eq(image.elf.size - Guest::PAGE)
      # Change one field at a time, including cases still accepted by ELF readers.
      {
        "ELF header"      => [0, 4, 5, 16, 18, 24, 32, 40, 48, 54, 56, 60],
        "load segment"    => [64, 68, 72, 80, 88, 96, 104, 112],
        "padding"         => [120, Guest::PAGE - 1],
        "startup"         => (0...0x350).map { |i| Guest::PAGE + i } + [Guest::PAGE + 0x7ff],
        "vector table"    => (0...16).flat_map { |i| [0, 3, 4, 127].map { |b| Guest::PAGE + 0x800 + 128 * i + b } },
        "Adamas text"     => [Guest::PAGE + Guest::BOOT_BYTES, Guest::PAGE + image.fault_offset - 1],
        "fault_main text" => [Guest::PAGE + image.fault_offset, Guest::PAGE + image.svc_offset - 1],
        "svc_main text"   => [Guest::PAGE + image.svc_offset, image.elf.size - 1],
      }.each do |reason, offsets|
        offsets.each do |offset|
          bytes = image.elf.dup
          bytes[offset] ^= offset == 68 ? 2_u8 : 1_u8
          expect_raises(ArgumentError, reason) { image.verified_code(bytes) }
        end
      end
      expect_raises(ArgumentError, "ELF size") { image.verified_code(image.elf[0, image.elf.size - 1]) }
      expect_raises(ArgumentError, "ELF size") { image.verified_code(Bytes.new(image.elf.size + 1)) }
    end
  end
end

describe "ARM64 kernel inputs" do
  {
    {"main.adm", " : Int32 no alloc\n  scope", " : Int32\n  scope", "explicit no alloc"},
    {"main.adm", "seed = inbox.receive", "ByteBuffer.new(4)\n  seed = inbox.receive", "alloc"},
    {"main.adm", "yield_now()", "sleep_ms(1)", "timers"},
    {"main.adm", "kernel_main(seed : Int32)", "kernel_main(seed : Int32, extra : Int32)", "kernel_main ABI"},
    {"fault.adm", " : Int32 no alloc", " : Int32", "explicit no alloc"},
    {"fault.adm", "fault = CpuFault::Unclassified", "ByteBuffer.new(4)\n  fault = CpuFault::Unclassified", "alloc"},
    {"fault.adm", "fault = CpuFault::Unclassified", "sleep_ms(1)\n  fault = CpuFault::Unclassified", "timers"},
    {"fault.adm", "dfsc : Int32)", "dfsc : Int32, extra : Int32)", "fault_main ABI"},
    {"svc.adm", " : Int32 no alloc", " : Int32", "explicit no alloc"},
    {"svc.adm", "if number == 4660", "ByteBuffer.new(4)\n  if number == 4660", "alloc"},
    {"svc.adm", "if number == 4660", "sleep_ms(1)\n  if number == 4660", "timers"},
    {"svc.adm", "value : Int32)", "value : Int32, extra : Int32)", "svc_main ABI"},
  }.each do |file, original, replacement, reason|
    it "refuses #{file} #{reason} drift before linking" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guest-input") do |work|
        %w(main.adm fault.adm svc.adm).each do |name|
          File.copy(File.join(Guest::SOURCE, name), File.join(work, name))
        end
        source = File.read(File.join(work, file))
        source.should contain(original)
        File.write(File.join(work, file), source.sub(original, replacement))
        expect_raises(ArgumentError, reason) { Guest.build(work, work) }
        File.exists?(File.join(work, "kernel.elf")).should be_false
      end
    end
  end
end

if ENV["ADAMAS_TEST_HYPERVISOR"]? == "1"
  describe "Apple Silicon EL1 guest" do
    it "boots the checked image and rejects false completions in the host itself" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guest-hv") do |work|
        image = Guest.build(work)
        report = image.boot(work, image.elf)
        report.exits.size.should eq(7)
        report.faults.map { |fault| fault["fault"].as_s }.should eq(
          %w(UndefinedInstruction FloatingPointTrap StackAlignment DataAlignment))
        report.faults.map { |fault| fault["far_valid"].as_bool }.should eq([false, false, false, true])
        report.services.map { |data| {data["seed"].as_i, data["first"].as_i, data["value"].as_i} }.should eq(
          [{20, 21, 42}, {-7, -6, -12}, {-1, 0, 0}, {-1_073_741_825, -1_073_741_824, Int32::MIN},
           {1_073_741_822, 1_073_741_823, 2_147_483_646}])
        # Exercise the lower-level host independently of the ELF gate.
        # The normal boot path rejects every one of these edits before VM creation.
        code = image.verified_code(image.elf)
        reject_input = ->(seed : Int32, mode : Int32, offset : Int32, word : UInt32, reason : String) do
          payload = code.dup
          IO::ByteFormat::LittleEndian.encode(word, payload[offset, 4])
          output, error = IO::Memory.new, IO::Memory.new
          args = [seed.to_s]
          args << mode.to_s unless mode.zero?
          result = Process.run(File.join(work, "hypervisor"), args, input: IO::Memory.new(payload),
            output: output, error: error)
          result.exit_code.should eq(word == 0x14000000_u32 ? 124 : 1), "mode #{mode} offset #{offset}: #{error}"
          output.to_s.should be_empty
          error.to_s.should contain(reason)
        end
        reject = ->(mode : Int32, offset : Int32, word : UInt32, reason : String) do
          reject_input.call(20, mode, offset, word, reason)
        end
        stop = "0x5a000adf PC=0x4034c"
        {
          {0, 0, 0xd4015b42_u32, "completion state mismatch"},       # right HVC at wrong PC
          {0, 0, 0xd4000002_u32, "ESR_EL1=<initial>"},               # HVC #0, no EL1 fault
          {0, 0, 0_u32, "stage-2 abort IPA=0x200"},                  # UDF before VBAR installation
          {0, 0x0c, 0xd503201f_u32, "vbar=0x0"},                     # missing guest installation
          {0, 0x1c, 0xd518521f_u32, "change to exception register"}, # clobbered ESR
          {0, 0x1c, 0xaa1f03f3_u32, "clobbered x19"},
          {0, 0x20, 0xb90003ff_u32, "stage-2 abort IPA=0x80000"},              # guard above SP
          {0, 0x20, 0xd10023ff_u32, "guest_kind=0x3 ESR_EL1=0x9a"},            # unexpected SP fault
          {0, 0x20, 0x1e2703e0_u32, "ELR_EL1=0x40020"},                        # unexpected FP
          {0, Guest::BOOT_BYTES, 0xb90003df_u32, "stage-2 abort IPA=0x4002c"}, # write RX
          {0, 0x28, 0xd61f0020_u32, "stage-2 abort IPA=0x7fff0"},              # execute main stack
          {0, 0x34, 0xd503201f_u32, "completion state mismatch"},              # unrestored SP
          {0, 0x3c, 0xd503201f_u32, "expected HVC"},
          {1, 0x1c, 0xd503201f_u32, "reached normal HVC"}, # missing self-test
          # Removing a selector branch or a fault must stop at its own HVC #0xadc.
          {4, 0x64, 0xd503201f_u32, "0x5a000adc PC=0x40074"},
          {5, 0x6c, 0xd503201f_u32, "0x5a000adc PC=0x40074"},
          {1, 0x80, 0xd503201f_u32, "0x5a000adc PC=0x40088"},
          {2, 0x88, 0xd503201f_u32, "0x5a000adc PC=0x40090"},
          {3, 0x94, 0xd503201f_u32, "0x5a000adc PC=0x4009c"},
          {4, 0xa4, 0xd503201f_u32, "0x5a000adc PC=0x400ac"},
          {1, 0x130, 0xd4015b62_u32, "completion state mismatch"}, # premature fault HVC
          {1, 0x144, 0xd503201f_u32, "expected HVC"},
          {2, 0x130, 0xd61f0040_u32, "stage-2 abort IPA=0x5fff0"}, # execute emergency stack
          {1, 0x10c, 0x2a0003f8_u32, "fault capture mismatch"},    # truncate saved x0
          {4, 0x100, 0xaa1f03f7_u32, "fault capture mismatch"},    # lose interrupted SP
          {4, 0x118, 0xaa1f03f5_u32, "fault capture mismatch"},    # lose FAR, correct kind
          {4, 0x128, 0x52800081_u32, "kind=0x0"},                  # non-alignment DFSC
          {1, 0x134, 0x52800100_u32, "x0=0x8"},                    # non-OK handler status
          {1, image.fault_offset, 0_u32, "0x5a000b00 PC=0x40804"}, # nested UDF takes slot 0
          {3, 0, 0xd2800109_u32, "0x5a000b00 PC=0x40804"},         # both stacks misaligned
          # A real SVC can resume only from its own site, with the right
          # immediate, flags and result. A nested service is terminal too.
          {5, 0x180, 0xd503201f_u32, "register drift checkpoint=1 x9 "},
          {5, 0x188, 0xd503201f_u32, "stack canary drift"},
          {5, 0x198, 0xd4015bc2_u32, "checkpoint state drift checkpoint=2"},
          {5, 0x190, 0xd4015ba2_u32, "checkpoint state drift"}, # early HVC
          {5, 0x190, 0xd503201f_u32, "register drift checkpoint=1 x0 "},
          {5, 0x268, 0xf90083fe_u32, "SVC context drift"}, # missing saved ESR
          {5, 0x33c, 0xd503201f_u32, "register drift checkpoint=1 x30 "},
          {5, 0x340, 0xd503201f_u32, "checkpoint state drift"},                              # leaked handler frame
          {5, 0x18c, 0xd4024681_u32, "#{stop} x0=0x56001234 x1=0x40190"},                    # valid immediate at wrong PC
          {5, 0x18c, 0x710011ff_u32, "#{stop} x0=0x56001234 x1=0x40194 x2=0x200003c5"},      # wrong flags
          {5, 0x190, 0xd4124681_u32, "#{stop} x0=0x56009234 x1=0x40194"},                    # other service at first PC
          {5, 0x19c, 0xd4024681_u32, "#{stop} x0=0x56001234 x1=0x401a0"},                    # lost high immediate bit
          {5, 0x190, 0xd4000001_u32, "#{stop} x0=0x56000000 x1=0x40194"},                    # unknown service
          {5, 0x2cc, 0x52800100_u32, "#{stop} x0=0x8 "},                                     # failed status
          {5, 0x2d4, 0x52800021_u32, "#{stop} x0=0x0 x1=0x1 "},                              # nonzero detail
          {5, 0x2d8, 0x52800022_u32, "#{stop} x0=0x0 x1=0x0 x2=0x1 "},                       # nonzero cleanup
          {5, 0x2e4, 0xaa1f03e3_u32, "#{stop} x0=0x0 x1=0x40194 x2=0x600003c5 x3=0x0 "},     # changed return PC
          {5, 0x2f0, 0xaa0103e3_u32, "#{stop} x0=0x0 x1=0x40194 x2=0x600003c5 x3=0x40194 "}, # changed saved state
          {5, 0x344, 0xd503201f_u32, "#{stop} x0=0x15 x1=0xa5a5a5a5a5a5a501"},               # removed ERET
          {5, image.svc_offset, 0xd4024681_u32, "0x5a000b00 PC=0x40804"},
          {1, image.fault_offset, 0xd4024681_u32, "0x5a000b00 PC=0x40804"},
          {0, 0, 0x14000000_u32, "5-second limit"},
        }.each { |mode, offset, word, reason| reject.call(mode, offset, word, reason) }
        # Restore LR but load the saved ESR into exactly one other register.
        1.upto(29) do |reg|
          ldp = 0xa95003fe_u32 | (reg.to_u32 << 10)
          reject.call(5, 0x33c, ldp, "register drift checkpoint=1 x#{reg} ")
        end
        # LDR W0 leaves the right low word but loses sign extension.
        reject_input.call(-7, 5, 0x2fc, 0xb94003e0_u32, "register drift checkpoint=1 x0 ")
        # For -1 both results are zero. Skipping the second SVC reuses a stale frame.
        reject_input.call(-1, 5, 0x19c, 0xd503201f_u32, "context drift checkpoint=2 saved_x0")
        # Use the unmodified image. Overflow must stop at the failing call,
        # with no success report even if the first checkpoint passed.
        {
          {Int32::MAX, "0x56001234", "0x40194"},
          {1_073_741_823, "0x56009234", "0x401a0"},
          {-1_073_741_826, "0x56009234", "0x401a0"},
          {Int32::MIN, "0x56009234", "0x401a0"},
        }.each do |seed, esr, elr|
          output, error = IO::Memory.new, IO::Memory.new
          result = Process.run(File.join(work, "hypervisor"), [seed.to_s, "5"],
            input: IO::Memory.new(code), output: output, error: error)
          result.exit_code.should eq(1)
          output.to_s.should be_empty
          error.to_s.should contain("#{stop} x0=0x8 ")
          error.to_s.should contain("ESR_EL1=#{esr} ELR_EL1=#{elr} ")
        end
        # Branch directly to each refusal slot. This checks the code at
        # the slots, not hardware delivery of interrupts or lower-EL events.
        16.times do |slot|
          next if slot == 4
          target = 0x800 + 128 * slot
          branch = 0x14000000_u32 | ((target - 0x1c) // 4).to_u32
          reject.call(0, 0x1c, branch, "0x#{(0x5a000b00 + slot).to_s(16)} PC=0x#{(Guest::BASE + target + 4).to_s(16)}")
        end
        {code[0, code.size - 1], code + Bytes[0]}.each do |short_or_long|
          error = IO::Memory.new
          result = Process.run(File.join(work, "hypervisor"), ["20"], input: IO::Memory.new(short_or_long), error: error)
          result.exit_code.should eq(1)
          error.to_s.should contain("expected exactly")
        end
      end
    end
  end
end
