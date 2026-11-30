require "spec"
require "file_utils"
require "../spec_helper"
require "../support/toolchain_manifest"

private POINTEROF_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private POINTEROF_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class PointerOfNativeResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(String)

  def initialize
    @calls = [] of String
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << name
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "PointerOf guard must precede operand resolution",
      span
    ))
  end
end

private def pointerof_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-pointerof-#{Process.pid}-#{label}"
  )
end

describe "PointerOf native fail-closed guard" do
  it "refuses the whole PointerOf node before resolving its operand or creating output" do
    source = "pointerof(missing_pointer)\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("pointerof-native-guard", "mem://pointerof-native-guard/unresolved-operand", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    pointer = tree.resolve(tree.root)
    pointer.kind.to_s.should eq("PointerOf")
    pointer.children.size.should eq(1)
    operand = tree.resolve(pointer.children.first)
    operand.kind.call?.should be_true
    operand.name.should eq("missing_pointer")
    pointer_text = String.new(revision.bytes[pointer.span.start_byte.to_i...pointer.span.end_byte.to_i])
    pointer_text.should eq("pointerof(missing_pointer)")

    resolver = PointerOfNativeResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [pointer.ref],
      pointer.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(pointer.span.start_byte)
    range.end_byte.should eq(pointer.span.end_byte)
    resolver.calls.should be_empty

    output = pointerof_native_output("whole-wrapper")
    owns_output = false
    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    owns_output = true
    result = AdamasV2::NativeSliceCompiler.new(POINTEROF_NATIVE_MANIFEST).compile(
      revision,
      output,
      POINTEROF_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    compile_diagnostic = result.diagnostic.not_nil!
    compile_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    compile_range = compile_diagnostic.range.as(AdamasV2::SourceSpan)
    compile_range.start_byte.should eq(pointer.span.start_byte)
    compile_range.end_byte.should eq(pointer.span.end_byte)
    File.exists?(output).should be_false
    Dir.glob(
      File.join(
        File.dirname(output),
        ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
      )
    ).should be_empty
    resolver.calls.should be_empty
  ensure
    FileUtils.rm_f(output) if owns_output && output
  end
end
