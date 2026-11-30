require "spec"
require "file_utils"
require "../spec_helper"
require "../support/toolchain_manifest"

private MACRO_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private MACRO_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class MacroNativeResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(String)

  def initialize
    @calls = [] of String
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << name
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "resolver must not observe a child below a macro wrapper refusal",
      span
    ))
  end
end

private def macro_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-native-guard", "mem://macro-native-guard/#{label}", "root"),
    source.to_slice
  )
end

private def macro_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-macro-native-#{Process.pid}-#{label}"
  )
end

private def macro_native_assert_whole_wrapper_refused(
  source : String,
  label : String,
  wrapper_kind : String,
  child_kind : String,
  nested_call_name : String? = nil,
) : Nil
  output = macro_native_output(label)
  owns_output = false
  revision = macro_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  tree = parsed.tree.not_nil!
  wrappers = tree.nodes.select { |node| node.kind.to_s == wrapper_kind }
  wrappers.size.should eq(1), label
  wrapper = wrappers.first
  wrapper.children.size.should eq(1), label
  child = tree.resolve(wrapper.children.first)
  child.kind.to_s.should eq(child_kind), label
  if nested_call_name
    nested_calls = tree.nodes.select do |node|
      node.kind.call? && node.name == nested_call_name &&
        node.span.start_byte >= wrapper.span.start_byte && node.span.end_byte <= wrapper.span.end_byte
    end
    nested_calls.size.should eq(1), label
  end

  resolver = MacroNativeResolverSpy.new
  lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
    tree,
    [wrapper.ref],
    wrapper.span,
    call_resolver: resolver
  )
  lowered.success?.should be_false, label
  lowered.tree.should be_nil, label
  lower_diagnostic = lowered.diagnostic.not_nil!
  lower_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
  lower_range = lower_diagnostic.range.as(AdamasV2::SourceSpan)
  lower_range.start_byte.should eq(wrapper.span.start_byte), label
  lower_range.end_byte.should eq(wrapper.span.end_byte), label
  resolver.calls.should be_empty, label

  File.symlink?(output).should be_false, label
  File.exists?(output).should be_false, label
  owns_output = true
  compiled = AdamasV2::NativeSliceCompiler.new(MACRO_NATIVE_MANIFEST).compile(
    revision,
    output,
    MACRO_NATIVE_TARGET,
    "debug",
    true
  )
  compiled.success?.should be_false, label
  compiled.executable_path.should be_nil, label
  compile_diagnostic = compiled.diagnostic.not_nil!
  compile_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
  compile_range = compile_diagnostic.range.as(AdamasV2::SourceSpan)
  compile_range.start_byte.should eq(wrapper.span.start_byte), label
  compile_range.end_byte.should eq(wrapper.span.end_byte), label
  File.exists?(output).should be_false, label
  Dir.glob(
    File.join(
      File.dirname(output),
      ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
    )
  ).should be_empty, label
  resolver.calls.should be_empty, label
ensure
  FileUtils.rm_f(output) if owns_output && output
end

describe "macro expression native fail-closed guard" do
  it "refuses each whole wrapper before lowering its child or producing an artifact" do
    macro_native_assert_whole_wrapper_refused(
      "{% 1 %}\n",
      "control-number-wrapper",
      "MacroExpression",
      "NumberLiteral"
    )
    macro_native_assert_whole_wrapper_refused(
      "{{ observe(1) }}\n",
      "output-call-wrapper",
      "MacroOutputExpression",
      "Call"
    )
    macro_native_assert_whole_wrapper_refused(
      "`\#{nested_call()}`\n",
      "command-literal-interpolation",
      "CommandLiteral",
      "StringInterpolationExpression",
      "nested_call"
    )
  end
end
