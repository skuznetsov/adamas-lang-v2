require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private NOMINAL_METHOD_RESULT_UNION_GUARD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NOMINAL_METHOD_RESULT_UNION_GUARD_TARGET = "aarch64-apple-darwin25.6.0"

private def nominal_method_result_union_guard_revision : AdamasV2::SourceRevision
  source = <<-CR
    class C
      def f() : Int32 | String
      end
    end
    CR
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "nominal-method-result-union-native-guard",
      "mem://nominal-method-result-union-native-guard/direct-result",
      "root"
    ),
    source.to_slice
  )
end

private def nominal_method_result_union_guard_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-nominal-method-result-union-guard-#{Process.pid}-#{label}"
  )
end

private def nominal_method_result_union_guard_source_text(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

describe "nominal receiver-free method Path-union result native guard" do
  it "refuses the parsed direct result union without publishing or replacing output" do
    fresh_output = nil.as(String?)
    existing_output = nil.as(String?)
    owns_fresh_output = false
    owns_existing_output = false

    revision = nominal_method_result_union_guard_revision
    parse = AdamasV2::Parser.new(revision).parse
    parse.status.should eq(AdamasV2::ParseStatus::Complete), parse.issue.try(&.message)

    tree = parse.tree.not_nil!
    methods = tree.nodes.select(&.kind.method_def?)
    methods.size.should eq(1)
    method = methods.first
    method.name.should eq("f")
    method.children.size.should eq(2)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)

    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.to_s.should eq("UnionType")
    nominal_method_result_union_guard_source_text(tree, result_type).should eq("Int32 | String")
    result_type.children.size.should eq(2)
    result_type.children.map { |arm| tree.resolve(arm).kind.to_s }.should eq(["Path", "Path"])
    result_type.children.map do |arm|
      nominal_method_result_union_guard_source_text(tree, tree.resolve(arm))
    end.should eq(["Int32", "String"])

    fresh_output = nominal_method_result_union_guard_output("fresh")
    existing_output = nominal_method_result_union_guard_output("existing")
    File.exists?(fresh_output).should be_false
    owns_fresh_output = true
    compiler = AdamasV2::NativeSliceCompiler.new(NOMINAL_METHOD_RESULT_UNION_GUARD_MANIFEST)
    fresh_staging = File.join(
      File.dirname(fresh_output), ".#{File.basename(fresh_output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(fresh_staging).should be_empty

    fresh = compiler.compile(
      revision, fresh_output, NOMINAL_METHOD_RESULT_UNION_GUARD_TARGET, "debug", true
    )
    fresh.success?.should be_false
    fresh.executable_path.should be_nil
    fresh.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(fresh_output).should be_false
    Dir.glob(fresh_staging).should be_empty

    File.exists?(existing_output).should be_false
    owns_existing_output = true
    FileUtils.mkdir_p(existing_output)
    marker = File.join(existing_output, "preserve.bin")
    File.write(marker, "keep existing bytes\n")
    existing_staging = File.join(
      File.dirname(existing_output), ".#{File.basename(existing_output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(existing_staging).should be_empty
    existing = compiler.compile(revision, existing_output, NOMINAL_METHOD_RESULT_UNION_GUARD_TARGET, "debug", true)
    existing.success?.should be_false
    existing.executable_path.should be_nil
    existing.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::OutputExists)
    File.read(marker).should eq("keep existing bytes\n")
    Dir.glob(existing_staging).should be_empty
  ensure
    FileUtils.rm_rf(fresh_output) if fresh_output && owns_fresh_output
    FileUtils.rm_rf(existing_output) if existing_output && owns_existing_output
  end
end
