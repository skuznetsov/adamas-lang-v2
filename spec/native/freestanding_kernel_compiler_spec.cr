require "spec"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/freestanding_kernel_compiler"

private def freestanding_kernel_ir(source : String) : String | AdamasV2::NativeDiagnostic
  key = AdamasV2::SourceUnitKey.new("freestanding-spec", "mem://kernel.adm", "root")
  revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
  AdamasV2::FreestandingKernelCompiler.emit(revision)
end

describe AdamasV2::FreestandingKernelCompiler do
  it "emits the checked ARM64 guest entry using the regular scalar body" do
    ir = freestanding_kernel_ir(<<-ADM).as(String)
      def kernel_main(challenge : Int32) : Int32
        stored = challenge * 3
        stored + 1
      end
      ADM
    ir.should contain(%(target triple = "aarch64-none-elf"))
    ir.should contain("i1 @kernel_main(i32 %arg0, ptr %result)")
    ir.should contain("call { i32, i1 } @llvm.smul.with.overflow.i32")
    ir.should contain("ptr %result, align 4")
    ir.should_not contain("@main(")
    ir.should_not contain("@printf")
  end

  it "refuses additional top-level code" do
    diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
      def kernel_main(challenge : Int32) : Int32
        challenge
      end
      1
      ADM
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "emits volatile word accesses from the freestanding body" do
    ir = freestanding_kernel_ir(<<-ADM).as(String)
      def kernel_main(challenge : Int32) : Int32
        mmio_write32(0x09000030, challenge)
        mmio_read32(0x09000030)
      end
      ADM
    ir.should match(/store volatile i32 %[^,]+, ptr inttoptr \(i64 150994992 to ptr\), align 4/)
    ir.should contain("load volatile i32, ptr inttoptr (i64 150994992 to ptr), align 4")
    ir.should_not contain("declare i32 @mmio_read32")
  end

  it "checks freestanding MMIO operand types and arities" do
    {
      "mmio_read32(challenge)"          => "nonnegative, aligned Int32 literal",
      "mmio_read32(-4)"                 => "nonnegative, aligned Int32 literal",
      "mmio_read32(0x09000001)"         => "nonnegative, aligned Int32 literal",
      "mmio_write32(0x09000000, false)" => "requires an Int32 value",
      "mmio_write32(0x09000000)"        => "requires 2 arguments",
      "mmio_read32(0x09000000, 1)"      => "requires 1 argument",
    }.each do |expression, expected|
      diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
        def kernel_main(challenge : Int32) : Int32
          #{expression}
          challenge
        end
        ADM
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      diagnostic.message.should contain(expected)
    end
  end

  it "gives MMIO writes no scalar result" do
    diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
      def kernel_main(challenge : Int32) : Int32
        mmio_write32(0x09000000, challenge)
      end
      ADM
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    diagnostic.message.should contain("kernel_main must return Int32")
  end

  it "leaves those operations outside hosted scalar lowering" do
    key = AdamasV2::SourceUnitKey.new("hosted-spec", "mem://main.cr", "root")
    ["mmio_read32(0x09000000)", "mmio_write32(0x09000000, 1)"].each do |source|
      revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
      tree = AdamasV2::Parser.new(revision).parse.tree.not_nil!
      result = AdamasV2::ScalarLowerer.new(revision).lower(tree)
      result.success?.should be_false
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end
  end

  it "refuses a different entry signature" do
    diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
      def kernel_main(challenge : Bool) : Int32
        1
      end
      ADM
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
  end

  it "masks device bits with freestanding Int32 bitwise AND" do
    ir = freestanding_kernel_ir(<<-ADM).as(String)
      def kernel_main(challenge : Int32) : Int32
        mmio_read32(0x09000018) & 0x10
      end
      ADM
    ir.should match(/and i32 %[^,]+, 16/)
  end

  it "refuses a non-Int32 mask and leaves hosted operator resolution in place" do
    diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
      def kernel_main(challenge : Int32) : Int32
        challenge & false
      end
      ADM
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)

    key = AdamasV2::SourceUnitKey.new("hosted-spec", "mem://main.cr", "root")
    revision = AdamasV2::SourceRevision.capture(key, "1 & 16".to_slice)
    tree = AdamasV2::Parser.new(revision).parse.tree.not_nil!
    result = AdamasV2::ScalarLowerer.new(revision).lower(tree)
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "preserves scalar body diagnostics instead of emitting a hosted call" do
    diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
      def kernel_main(challenge : Int32) : Int32
        puts challenge
        challenge
      end
      ADM
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end
end
