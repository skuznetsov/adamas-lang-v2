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

  it "refuses a different entry signature" do
    diagnostic = freestanding_kernel_ir(<<-ADM).as(AdamasV2::NativeDiagnostic)
      def kernel_main(challenge : Bool) : Int32
        1
      end
      ADM
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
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
