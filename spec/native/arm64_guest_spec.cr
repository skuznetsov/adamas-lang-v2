require "spec"
require "../../tools/native/arm64_guest/host"
require "../support/native_instance_bridge"

private alias Guest = AdamasV2::Arm64Guest

describe "ARM64 kernel link" do
  it "binds the only load segment to the checked object, entry and completion stub" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guest-link") do |work|
      image = Guest.build(work)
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
        "ELF header"   => [0, 4, 5, 16, 18, 24, 32, 40, 48, 54, 56, 60],
        "load segment" => [64, 68, 72, 80, 88, 96, 104, 112],
        "padding"      => [120, Guest::PAGE - 1],
        "startup"      => (0...40).map { |i| Guest::PAGE + i },
        "Adamas text"  => [Guest::PAGE + 40, image.elf.size - 1],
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
    {" : Int32 no alloc\n  scope", " : Int32\n  scope", "explicit no alloc"},
    {"seed = inbox.receive", "ByteBuffer.new(4)\n  seed = inbox.receive", "alloc"},
    {"yield_now()", "sleep_ms(1)", "timers"},
    {"kernel_main(seed : Int32)", "kernel_main(seed : Int32, extra : Int32)", "kernel_main ABI"},
  }.each do |original, replacement, reason|
    it "refuses #{reason} drift before linking" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guest-input") do |work|
        source = File.read(File.join(Guest::SOURCE, "main.adm"))
        source.should contain(original)
        File.write(File.join(work, "main.adm"), source.sub(original, replacement))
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
        image.boot(work, image.elf).size.should eq(7)
        # Exercise the lower-level host independently of the ELF gate.
        # The normal boot path rejects every one of these edits before VM creation.
        {
          {0, 0xd4015b42_u32, "completion state mismatch"},     # right HVC at wrong PC
          {0, 0xd4000002_u32, "unexpected exception syndrome"}, # HVC #0
          {8, 0xb90003ff_u32, "unexpected exception syndrome"}, # str wzr, [sp] above stack
          {20, 0xaa1f03f3_u32, "clobbered x19"},                # mov x19, xzr
          {8, 0xd10023ff_u32, "ESR_EL1=0x9a"},                  # misalign SP by eight
          {0, 0x1e2703e0_u32, "ELR_EL1=0x40000"},               # fmov s0, wzr
          {40, 0xb90003df_u32, "PC=0x40028"},                   # str wzr, [x30] into RX
          {16, 0xd61f0020_u32, "PC=0x7fff0"},                   # br x1 into NX stack
          {28, 0xd503201f_u32, "completion state mismatch"},    # skip restoring SP
          {36, 0xd503201f_u32, "expected HVC"},                 # no completion
          {0, 0x14000000_u32, "5-second limit"},                # b .
        }.each do |offset, word, reason|
          payload = image.verified_code(image.elf).dup
          IO::ByteFormat::LittleEndian.encode(word, payload[offset, 4])
          output, error = IO::Memory.new, IO::Memory.new
          result = Process.run(File.join(work, "hypervisor"), ["20"], input: IO::Memory.new(payload),
            output: output, error: error)
          result.exit_code.should eq(word == 0x14000000_u32 ? 124 : 1)
          output.to_s.should be_empty
          error.to_s.should contain(reason)
        end
        code = image.verified_code(image.elf)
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
