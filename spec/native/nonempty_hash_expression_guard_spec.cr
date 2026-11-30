require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private NONEMPTY_HASH_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NONEMPTY_HASH_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def nonempty_hash_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-nonempty-hash-native-#{Process.pid}-#{label}"
  )
end

private def nonempty_hash_native_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "nonempty hash native refusal boundary" do
  it "refuses an extracted map root before later supported scalar code" do
    source = "{1 => 2}\n1\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nonempty-hash-native", "mem://nonempty-hash-native/root", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), issue

    tree = parsed.tree.not_nil!
    hashes = tree.nodes.select do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral && nonempty_hash_native_text(revision, node.span) == "{1 => 2}"
    end
    hashes.size.should eq(1)
    hash = hashes.first
    hash.children.size.should eq(2)

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [hash.ref], hash.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
    refused_span.validate_for!(revision)
    refused_span.start_byte.should eq(hash.span.start_byte)
    refused_span.end_byte.should eq(hash.span.end_byte)

    output = nonempty_hash_native_output("root-map-before-scalar")
    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    result = AdamasV2::NativeSliceCompiler.new(NONEMPTY_HASH_NATIVE_MANIFEST).compile(
      revision,
      output,
      NONEMPTY_HASH_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && !File.symlink?(output)
  end

  it "refuses populated typed hash roots without partial IR or native output" do
    source = "{1 => 2} of Int32 => String\n1\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nonempty-hash-native", "mem://nonempty-hash-native/typed-root", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), issue

    tree = parsed.tree.not_nil!
    hashes = tree.nodes.select do |node|
      node.kind.to_s == "TypedHashLiteral" && nonempty_hash_native_text(revision, node.span) == "{1 => 2} of Int32 => String"
    end
    hashes.size.should eq(1)
    hash = hashes.first
    hash.children.size.should eq(3)

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [hash.ref], hash.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
    refused_span.validate_for!(revision)
    refused_span.start_byte.should eq(hash.span.start_byte)
    refused_span.end_byte.should eq(hash.span.end_byte)

    output = nonempty_hash_native_output("typed-map-before-scalar")
    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    result = AdamasV2::NativeSliceCompiler.new(NONEMPTY_HASH_NATIVE_MANIFEST).compile(
      revision,
      output,
      NONEMPTY_HASH_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && !File.symlink?(output)
  end

  it "refuses type-headed collection wrappers as whole native roots" do
    outputs = [] of String
    forms = [
      {"set", "Set{1, 2}\n"},
      {"hash", "Hash{1 => 2}\n"},
    ]

    forms.each do |label, source|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("custom-collection-native", "mem://custom-collection-native/#{label}", "root"),
        source.to_slice
      )
      parsed = AdamasV2::Parser.new(revision).parse
      issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), issue

      tree = parsed.tree.not_nil!
      collections = tree.nodes.select do |node|
        node.kind.to_s == "CustomCollectionLiteral" &&
          nonempty_hash_native_text(revision, node.span) == source.chomp
      end
      collections.size.should eq(1)
      collection = collections.first
      collection.children.size.should eq(2)

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [collection.ref], collection.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(revision)
      refused_span.start_byte.should eq(collection.span.start_byte)
      refused_span.end_byte.should eq(collection.span.end_byte)

      output = nonempty_hash_native_output("custom-#{label}")
      File.symlink?(output).should be_false
      File.exists?(output).should be_false
      outputs << output
      result = AdamasV2::NativeSliceCompiler.new(NONEMPTY_HASH_NATIVE_MANIFEST).compile(
        revision,
        output,
        NONEMPTY_HASH_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      File.exists?(output).should be_false
      Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
    end
  ensure
    if outputs
      outputs.each do |output|
        FileUtils.rm_rf(output) unless File.symlink?(output)
      end
    end
  end
end
