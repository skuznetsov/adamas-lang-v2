require "../spec_helper"
require "file_utils"
require "../support/toolchain_manifest"

private IS_A_NATIVE_RED_FIXTURE = File.expand_path(
  "../frontend/fixtures/parser_source_span_full_file/is_a_parenthesized_types.cr",
  __DIR__
)
private IS_A_NATIVE_RED_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private IS_A_NATIVE_RED_TARGET = "aarch64-apple-darwin25.6.0"

private def is_a_native_red_output : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "is-a-native-red-#{Process.pid}-predicate")
end

describe "IsA native lowering refusal RED draft" do
  it "keeps a parsed predicate and its containing nominal unit outside scalar lowering" do
    owned_output : String? = nil
    source = File.read(IS_A_NATIVE_RED_FIXTURE)
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("is-a-native-red", "mem://is-a-native-red/parenthesized", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    predicate = tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [predicate.ref], predicate.span)
    lowering.tree.should be_nil
    lowering_diagnostic = lowering.diagnostic.not_nil!
    lowering_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    lowering_diagnostic.range.should eq(predicate.span)

    candidate_output = is_a_native_red_output
    (File.exists?(candidate_output) || File.symlink?(candidate_output)).should be_false
    owned_output = candidate_output
    result = AdamasV2::NativeSliceCompiler.new(IS_A_NATIVE_RED_MANIFEST).compile(
      revision, owned_output.not_nil!, IS_A_NATIVE_RED_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(owned_output.not_nil!).should be_false
    sidecars = File.join(
      File.dirname(owned_output.not_nil!),
      ".#{File.basename(owned_output.not_nil!)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(sidecars).should be_empty
  ensure
    if owned_output && (File.exists?(owned_output) || File.symlink?(owned_output))
      FileUtils.rm_rf(owned_output)
    end
  end
end
