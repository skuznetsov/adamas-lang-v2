require "spec"
require "file_utils"
require "json"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private SOURCE_SPAN_GUARD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private SOURCE_SPAN_GUARD_TARGET   = "aarch64-apple-darwin25.6.0"

private def source_span_guard_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("source-span-native-guard", "mem://source-span-native-guard/#{label}", "root"),
    source.to_slice
  )
end

private def source_span_guard_output(label : String) : String
  File.join(ENV["TMPDIR"], "source-span-native-guard-#{Process.pid}-#{label}")
end

private def source_span_guard_parse(source : String, label : String)
  revision = source_span_guard_revision(source, label)
  parse = AdamasV2::Parser.new(revision).parse
  parse.status.should eq(AdamasV2::ParseStatus::Complete)
  {revision, parse.tree.not_nil!}
end

private def expect_abstract_nominal_native_fail_closed(source : String, label : String) : Nil
  output = source_span_guard_output("#{label}-fresh")
  existing_output = source_span_guard_output("#{label}-existing")
  FileUtils.rm_rf(output)
  FileUtils.rm_rf(existing_output)
  revision, tree = source_span_guard_parse(source, label)
  owner = tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
  wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children == [owner.ref] }.not_nil!
  wrapper.visibility.should_not be_nil

  compiler = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST)
  fresh = compiler.compile(revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true)
  fresh.success?.should be_false
  fresh.executable_path.should be_nil
  fresh.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  File.exists?(output).should be_false
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty

  FileUtils.mkdir_p(existing_output)
  marker = File.join(existing_output, "preserve.bin")
  File.write(marker, "keep existing bytes\n")
  existing = compiler.compile(revision, existing_output, SOURCE_SPAN_GUARD_TARGET, "debug", true)
  existing.success?.should be_false
  existing.executable_path.should be_nil
  existing.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::OutputExists)
  File.read(marker).should eq("keep existing bytes\n")
  Dir.glob(File.join(File.dirname(existing_output), ".#{File.basename(existing_output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(output) if output
  FileUtils.rm_rf(existing_output) if existing_output
end

describe "SourceSpan lowering and native guard" do
  it "keeps admitted hex UInt8 out of ScalarProgramLowerer with typed UnsupportedSyntax" do
    source = "0xff_u8\n"
    revision, tree = source_span_guard_parse(source, "u8-lowering")
    literal = tree.nodes.find { |node| node.kind.number_literal? }.not_nil!
    literal.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::HexUInt8)
    literal.integer_literal.not_nil!.value.should eq(255_i64)

    lowering = AdamasV2::ScalarProgramLowerer.new(revision, tree).lower
    lowering.success?.should be_false
    lowering.program.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "rejects hex UInt8 before publishing native output or staging artifacts" do
    source = "0xff_u8\n"
    output = source_span_guard_output("u8-native")
    FileUtils.rm_rf(output)
    revision, _tree = source_span_guard_parse(source, "u8-native")

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps decimal UInt64 values unsupported in scalar lowering and native compilation" do
    {
      {"0_u64\n", 0_u64},
      {"1_u64\n", 1_u64},
      {"18_446_744_073_709_551_615_u64\n", 18_446_744_073_709_551_615_u64},
    }.each_with_index do |(source, expected), index|
      revision, tree = source_span_guard_parse(source, "u64-native-#{index}")
      literal = tree.resolve(tree.root)
      literal.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt64)
      literal.integer_literal.not_nil!.value.should eq(expected)

      lowering = AdamasV2::ScalarProgramLowerer.new(revision, tree).lower
      lowering.success?.should be_false
      lowering.program.should be_nil
      lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

      output = source_span_guard_output("u64-native-#{index}")
      FileUtils.rm_rf(output)
      result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
        revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      File.exists?(output).should be_false
      Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
    ensure
      FileUtils.rm_rf(output) if output
    end
  end

  it "keeps tree-extracted decimal UInt64 roots outside ScalarLowerer" do
    revision, tree = source_span_guard_parse("0_u64 + 1_u64 + 18_446_744_073_709_551_615_u64\n", "u64-extracted")
    literals = tree.nodes.select(&.kind.number_literal?)
    literals.map { |node| node.integer_literal.not_nil!.value }.should eq([0_u64, 1_u64, 18_446_744_073_709_551_615_u64])
    literals.each do |literal|
      result = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [literal.ref], literal.span)
      result.tree.should be_nil
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end
  end

  it "continues to lower decimal Int32 through the normal parser and program path" do
    revision, tree = source_span_guard_parse("42\n", "decimal-int32")
    literal = tree.nodes.find { |node| node.kind.number_literal? }.not_nil!
    literal.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)

    lowering = AdamasV2::ScalarProgramLowerer.new(revision, tree).lower
    lowering.success?.should be_true
    lowering.diagnostic.should be_nil
    program = lowering.program.not_nil!
    sequence = program.main.resolve(program.main.root)
    sequence.children.size.should eq(1)
    lowered_literal = program.main.resolve(sequence.children.first)
    lowered_literal.kind.should eq(AdamasV2::ScalarNodeKind::Int32Literal)
    lowered_literal.value.should eq(42)
    program.main.value_type(lowered_literal.ref).should eq(AdamasV2::ScalarValueType::Int32)
  end

  it "keeps complete nominal methods outside the scalar lowering boundary" do
    source = JSON.parse(File.read("#{__DIR__}/../frontend/fixtures/parser_source_span.json"))["source"].as_s
    revision, tree = source_span_guard_parse(source, "method-lowering")
    method = tree.nodes.find(&.kind.method_def?).not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [method.ref], method.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps receiver methods and their completed owner outside native lowering and artifact publication" do
    source = "class ReceiverMethodNativeGuard\n  def self.issue : self\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "receiver-method-native-guard")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)

    [method.ref, owner.ref].each do |root_ref|
      lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [root_ref], tree.resolve(root_ref).span)
      lowering.tree.should be_nil
      lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end

    output = source_span_guard_output("receiver-method-native-guard")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a visibility-wrapped receiver MethodDef outside native lowering and artifact publication" do
    source = "class VisibilityWrappedReceiverNativeGuard\n  private def self.issue : self\n  end\nend\n"
    output = source_span_guard_output("visibility-wrapped-receiver-method-native-guard")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "visibility-wrapped-receiver-method-native-guard")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "issue" }.not_nil!
    wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children == [method.ref] }.not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    source.byte_slice(receiver.span.start_byte.to_i32, (receiver.span.end_byte - receiver.span.start_byte).to_i32).should eq("self")

    [method.ref, wrapper.ref].each do |root_ref|
      root = tree.resolve(root_ref)
      lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [root_ref], root.span)
      lowering.tree.should be_nil
      diagnostic = lowering.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should eq(root.span)
    end

    # The whole-unit compiler rejects this nominal unit before lowering its
    # MethodDef; this assertion records artifact refusal, not a receiver-span diagnostic.
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "fails closed for private and protected abstract classes before native publication" do
    expect_abstract_nominal_native_fail_closed(
      "private abstract class PrivateNativeGuard\nend\n",
      "private-abstract-native-guard"
    )
    expect_abstract_nominal_native_fail_closed(
      "protected abstract class ProtectedNativeGuard\nend\n",
      "protected-abstract-native-guard"
    )
  end

  it "keeps typed getter calls outside the scalar lowering boundary" do
    source = JSON.parse(File.read("#{__DIR__}/../frontend/fixtures/parser_source_span.json"))["source"].as_s
    revision, tree = source_span_guard_parse(source, "getter-lowering")
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    type_declaration = tree.resolve(getter.children.first)
    type_declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [getter.ref], getter.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps valid nilable function types outside scalar lowering and native publication" do
    source = "def maybe(value : Int32?) : Int32?\n  value\nend\nmaybe(1)\n"
    revision, tree = source_span_guard_parse(source, "nilable-function-type")
    nilable_type = tree.nodes.find(&.kind.nilable_type?).not_nil!

    direct = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [nilable_type.ref], nilable_type.span)
    direct.tree.should be_nil
    direct.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("nilable-function-type")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a NilLiteral parameter default outside scalar lowering and native publication" do
    source = "class NilDefaultNativeGuard\n  def initialize(value : Int32 = nil)\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "nil-parameter-default")
    nil_literal = tree.nodes.find(&.kind.nil_literal?).not_nil!
    tree.nodes.find(&.kind.parameter_default?).should_not be_nil

    direct = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [nil_literal.ref], nil_literal.span)
    direct.tree.should be_nil
    direct.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("nil-parameter-default")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps an untyped nominal method parameter outside scalar and native lowering" do
    source = "class UntypedParameterNativeGuard\n  def identity(value)\n    value\n  end\nend\n"
    output = source_span_guard_output("untyped-method-parameter")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "untyped-method-parameter")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "identity" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    parameter.children.should be_empty

    {method, parameter}.each do |node|
      lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [node.ref], node.span)
      lowering.tree.should be_nil
      lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps an untyped nominal method default outside scalar and native lowering" do
    source = "class UntypedDefaultNativeGuard\n  def identity(value = 1)\n    value\n  end\nend\n"
    output = source_span_guard_output("untyped-method-parameter-default")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "untyped-method-parameter-default")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "identity" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    parameter.children.size.should eq(1)
    default = tree.resolve(parameter.children.first)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)

    {method, parameter, default}.each do |node|
      lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [node.ref], node.span)
      lowering.tree.should be_nil
      lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps calls on a Path receiver outside the scalar lowering boundary" do
    source = JSON.parse(File.read("#{__DIR__}/../frontend/fixtures/parser_source_span.json"))["source"].as_s
    revision, tree = source_span_guard_parse(source, "path-receiver-lowering")
    receiver_call = tree.nodes.find do |node|
      next false unless node.kind.call? && node.name == "new" && !node.children.empty?

      tree.resolve(node.children.first).kind.path?
    end.not_nil!
    tree.resolve(receiver_call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [receiver_call.ref], receiver_call.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps a parsed index read outside scalar lowering and native artifact publication" do
    source = "class IndexReadNativeGuard\n  def value(items : Array(Int32)) : Int32\n    items[0]\n  end\nend\n"
    output = source_span_guard_output("index-read-native-guard")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "index-read-native-guard")
    read = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read?) == true
    end.not_nil!
    read.children.size.should eq(2)
    tree.resolve(read.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [read.ref], read.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(read.span)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a parsed safe index read outside scalar lowering and native artifact publication" do
    source = "class SafeIndexReadNativeGuard\n  def value(items : Array(Int32)) : Int32\n    items[0]?\n  end\nend\n"
    output = source_span_guard_output("safe-index-read-native-guard")
    revision, tree = source_span_guard_parse(source, "safe-index-read-native-guard")
    read = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read_safe?) == true
    end.not_nil!
    read.children.size.should eq(2)
    tree.resolve(read.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [read.ref], read.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(read.span)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a parsed exclusive index range outside native lowering and artifact publication" do
    source = "private module CharacterLiteralSourceShape\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : CharacterLiteralLexeme\n    marker = scalar_start\n    CharacterLiteralLexeme.new(String.new(bytes[scalar_start...scalar_end]), scalar_end + 1)\n  end\nend\n"
    output = source_span_guard_output("exclusive-index-range-native-guard")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "exclusive-index-range-native-guard")
    read = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read?) == true
    end.not_nil!
    range = tree.resolve(read.children[1])
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.value.should eq("...")
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["scalar_start", "scalar_end"])

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [range.ref], range.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(range.span)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps receiver-qualified instance-variable reads outside scalar lowering and native artifact publication" do
    source = "class ReceiverIvarNativeGuard\n  def read(receiver : Object)\n    receiver.@field\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "receiver-ivar-native-guard")
    read = tree.nodes.find(&.kind.read_instance_var?).not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [read.ref], read.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("receiver-ivar-native-guard")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a published NilPredicate outside scalar lowering and native artifact publication" do
    source = "class NilPredicateNativeGuard\n  def check(value : Int32)\n    value.nil?\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "nil-predicate-native-guard")
    predicate = tree.nodes.find(&.kind.nil_predicate?).not_nil!
    receiver = tree.resolve(predicate.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [predicate.ref], predicate.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("nil-predicate-native-guard")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a published NilableCast outside scalar lowering and native artifact publication" do
    source = "class NilableCastNativeGuard\n  def value(value : Int32)\n    value.as?(Int32)\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "nilable-cast-native-guard")
    cast = tree.nodes.find { |node| node.kind.to_s == "NilableCast" }.not_nil!
    tree.resolve(cast.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    tree.resolve(cast.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [cast.ref], cast.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("nilable-cast-native-guard")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps a ClassVariable leaf outside ScalarLowerer with typed UnsupportedSyntax" do
    revision, tree = source_span_guard_parse("@@value\n", "class-variable-lowering")
    variable = tree.resolve(tree.root)
    variable.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [variable.ref], variable.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps direct ScalarLowerer ClassVariable Assign roots outside scalar lowering" do
    source = "class A\n  @@value = 1\nend\n"
    revision, tree = source_span_guard_parse(source, "class-variable-assignment-lowering")
    assignment = tree.nodes.find do |node|
      next false unless node.kind.assign?

      tree.resolve(node.children.first).kind.class_variable?
    end.not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps a private InstanceVariable Assign outside scalar and native lowering" do
    source = "class InstanceVariableAssignmentNativeGuard\n  private def set\n    @value = 1\n  end\nend\n"
    output = source_span_guard_output("instance-variable-assignment")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "instance-variable-assignment-lowering")

    assignments = tree.nodes.select do |node|
      next false unless node.kind.assign?

      tree.resolve(node.children.first).kind.instance_variable?
    end
    assignments.size.should eq(1)
    assignment = assignments.first
    target = tree.resolve(assignment.children.first)
    target.name.should eq("@value")
    source.byte_slice(assignment.span.start_byte.to_i32, (assignment.span.end_byte - assignment.span.start_byte).to_i32).should eq("@value = 1")

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = diagnostic.range.not_nil!.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(assignment.span.start_byte)
    range.end_byte.should eq(assignment.span.end_byte)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "keeps an owned ClassVariable OpAssign outside ScalarLowerer with typed UnsupportedSyntax" do
    source = "class A\n  @@value += 1_u64\nend\n"
    revision, tree = source_span_guard_parse(source, "class-variable-opassign-lowering")
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps a ClassVariable OpAssign in a receiver-call block outside scalar and native lowering" do
    source = "class ClassVariableCallBlockNativeGuard\n  def next_ordinal\n    ordinal = @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n"
    output = source_span_guard_output("class-variable-call-block")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "class-variable-call-block")
    assignment = tree.nodes.find do |node|
      next false unless node.kind.op_assign?

      tree.resolve(node.children.first).kind.class_variable?
    end.not_nil!
    tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects parser-produced GenericType roots and nominal owners before native publication" do
    source = "class GenericTypeNativeGuard\n  def take(@items : Array(Int32), values : Array(Int32))\n    values\n  end\nend\n"
    output = source_span_guard_output("generic-type-native-guard")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "generic-type-native-guard")

    generic = tree.nodes.find { |node| node.kind.to_s == "GenericType" }.not_nil!
    generic.children.size.should eq(2)
    tree.resolve(generic.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(generic.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    ivar_parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    ivar_parameter.name.should eq("items")
    name_span = ivar_parameter.name_span.not_nil!
    source.byte_slice(name_span.start_byte.to_i32, (name_span.end_byte - name_span.start_byte).to_i32).should eq("@items")
    tree.resolve(ivar_parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)

    direct = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [generic.ref], generic.span)
    direct.tree.should be_nil
    direct.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    ivar_lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [ivar_parameter.ref], ivar_parameter.span)
    ivar_lowering.tree.should be_nil
    ivar_lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    method_lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [method.ref], method.span)
    method_lowering.tree.should be_nil
    method_lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects parsed generic field and getter roots before native publication" do
    source = "class GenericAnnotationNativeGuard\n  @items : Array(Int32)\n  getter values : Array(Int32)\nend\n"
    output = source_span_guard_output("generic-annotation-owner-native-guard")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "generic-annotation-owner-native-guard")

    generic = tree.nodes.find { |node| node.kind.generic_type? }.not_nil!
    field = tree.nodes.find do |node|
      node.kind.type_declaration? && tree.resolve(node.children.first).kind.instance_variable?
    end.not_nil!
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!

    [generic, field, getter].each do |root|
      lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [root.ref], root.span)
      lowering.tree.should be_nil
      lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects a parsed Case root before scalar or native artifact publication" do
    source = "class CaseNativeGuard\n  def choose(value : Int32) : Int32\n    case value\n    when 1\n      2\n    end\n  end\nend\n"
    output = source_span_guard_output("case-native-guard")
    FileUtils.rm_rf(output)
    revision, tree = source_span_guard_parse(source, "case-native-guard")
    case_node = tree.nodes.find(&.kind.case?).not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [case_node.ref], case_node.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects an extracted Case under an admitted block control at the Case span" do
    source = "class CaseControlNativeGuard\n  def choose(value : Int32) : Int32\n    if value > 0\n      case value\n      when 1\n        2\n      end\n    end\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "case-control-native-guard")
    control = tree.nodes.find(&.kind.if?).not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    control.children[1].should eq(case_node.ref)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [case_node.ref], case_node.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(case_node.span)
  end

  it "rejects an extracted NominalProperty Call at its exact source span" do
    source = "class PropertyNativeGuard\n  property retries = 3\nend\n"
    revision, tree = source_span_guard_parse(source, "property-native-guard")
    property_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "property" && node.call_form.try(&.nominal_property?) == true
    end.not_nil!

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [property_call.ref], property_call.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(property_call.span)
  end

  it "keeps a nominal And tree outside scalar lowering and native artifact publication" do
    source = "class AndNativeGuard\n  def truth : Bool\n    true && false\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "logical-and-native-guard")
    and_node = tree.nodes.find(&.kind.and?).not_nil!
    tree.resolve(and_node.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    tree.resolve(and_node.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [and_node.ref], and_node.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("logical-and-native-guard")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects the complete SourceSpan unit without publishing native artifacts" do
    source = JSON.parse(File.read("#{__DIR__}/../frontend/fixtures/parser_source_span.json"))["source"].as_s
    output = source_span_guard_output("whole-unit")
    FileUtils.rm_rf(output)
    revision, _tree = source_span_guard_parse(source, "whole-unit")

    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end
end

describe "wrapped-self ClassVariable OpAssign native boundary" do
  it "rejects a newly admitted wrapped-self ClassVariable OpAssign at its exact source-owned span" do
    source = "class Box\n  private def self.bump : UInt64\n    @@counter += 1_u64\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "wrapped-self-classvar-opassign-direct-root")
    writes = tree.nodes.select(&.kind.op_assign?)
    writes.size.should eq(1)
    assignment = writes.first
    tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    String.new(revision.bytes[assignment.span.start_byte.to_i...assignment.span.end_byte.to_i]).should eq("@@counter += 1_u64")

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(assignment.span)
  end

  it "rejects the complete wrapped-self source before publishing native or staging artifacts" do
    output = nil.as(String?)
    existed_before = true
    source = "class Box\n  private def self.bump : UInt64\n    @@mutex.synchronize do\n      @@counter += 1_u64\n    end\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "wrapped-self-classvar-opassign-whole-unit")
    tree.nodes.count(&.kind.op_assign?).should eq(1)

    lowering = AdamasV2::ScalarProgramLowerer.new(revision, tree).lower
    lowering.success?.should be_false
    lowering.program.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("wrapped-self-classvar-opassign-whole-unit")
    existed_before = File.exists?(output)
    existed_before.should be_false
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && !existed_before
  end
end

describe "contextual keyword receiver member native guard" do
  it "rejects the source-owned keyword Call at its exact span and publishes no artifacts" do
    source = "class KeywordMemberNativeGuard\n  private def self.probe(receiver : KeywordMemberNativeGuard) : KeywordMemberNativeGuard\n    receiver.select\n  end\nend\n"
    output = nil.as(String?)
    existed_before = true
    revision, tree = source_span_guard_parse(source, "contextual-keyword-member-native-guard")
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "select" }
    calls.size.should eq(1)
    call = calls.first
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    name_span = call.name_span.not_nil!
    String.new(revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("select")
    String.new(revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i]).should eq("receiver.select")

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [call.ref], call.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(call.span)

    output = source_span_guard_output("contextual-keyword-member-native-guard")
    existed_before = File.exists?(output)
    existed_before.should be_false
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && !existed_before
  end
end

describe "receiver shorthand block native boundary" do
  it "rejects a newly admitted shorthand-owned node at its exact authored span" do
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.strip.downcase).size\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "receiver-shorthand-block-direct-root")
    blocks = tree.nodes.select(&.kind.shorthand_block?)
    blocks.size.should eq(1)
    block = blocks.first
    String.new(revision.bytes[block.span.start_byte.to_i...block.span.end_byte.to_i]).should start_with("&.")
    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    block.span.end_byte.should eq(body.span.end_byte)

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [block.ref], block.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(block.span)
  end

  it "rejects the full shorthand source before publishing native or staging artifacts" do
    output = nil.as(String?)
    existed_before = true
    source = "class ShorthandProbe\n  def probe : Int32\n    @values.map(&.strip.downcase).size\n  end\nend\n"
    revision, tree = source_span_guard_parse(source, "receiver-shorthand-block-whole-unit")
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)

    lowering = AdamasV2::ScalarProgramLowerer.new(revision, tree).lower
    lowering.success?.should be_false
    lowering.program.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = source_span_guard_output("receiver-shorthand-block-whole-unit")
    existed_before = File.exists?(output)
    existed_before.should be_false
    staging_glob = File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")
    Dir.glob(staging_glob).should be_empty
    result = AdamasV2::NativeSliceCompiler.new(SOURCE_SPAN_GUARD_MANIFEST).compile(
      revision, output, SOURCE_SPAN_GUARD_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(staging_glob).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && !existed_before
  end
end
