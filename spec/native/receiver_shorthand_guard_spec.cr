require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private RECEIVER_SHORTHAND_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private RECEIVER_SHORTHAND_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class ReceiverShorthandNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-receiver-shorthand-native-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @identity = File.info(candidate, false)
      @owned = true
      break
    end
    raise "could not reserve a private receiver-shorthand native workspace" unless @owned
    begin
      verify_identity!
    rescue error : Exception
      remove
      raise error
    end
  end

  def output(label : String) : String
    File.join(@root, "output-#{label}")
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)
    FileUtils.rm_rf(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "receiver-shorthand native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "receiver-shorthand native workspace is not mode 0700" unless info.permissions.value == 0o700
    return unless identity = @identity
    raise "receiver-shorthand native workspace identity changed" unless identity.same_file?(info)
  end
end

private def receiver_shorthand_native_case(label : String) : {String, AdamasV2::CallForm, String, Array(String)}
  case label
  when "direct"
    source = <<-CRYSTAL
      class ReceiverShorthandNativeGuard
        def probe(value : Int32)
          choose(value, &.positive?)
        end
      end
      1
      CRYSTAL
    {source, AdamasV2::CallForm::ParenthesizedDirectShorthand, "choose(value, &.positive?)", ["Var", "ShorthandBlock"]}
  when "receiver-prefix"
    source = <<-CRYSTAL
      class ReceiverShorthandNativeGuard
        def probe(values : Array(Int32))
          values.map(1, &.positive?)
        end
      end
      1
      CRYSTAL
    {source, AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments, "values.map(1, &.positive?)", ["Var", "NumberLiteral", "ShorthandBlock"]}
  when "receiver-index"
    source = <<-CRYSTAL
      class ReceiverShorthandNativeGuard
        def probe(values : Array(Int32))
          values.map(&.[0])
        end
      end
      1
      CRYSTAL
    {source, AdamasV2::CallForm::ReceiverParenthesizedShorthand, "values.map(&.[0])", ["Var", "ShorthandBlock"]}
  when "command-prefix"
    source = <<-CRYSTAL
      class ReceiverShorthandNativeGuard
        def probe(value : Int32)
          choose value, ", ", &.positive?
        end
      end
      1
      CRYSTAL
    {source, AdamasV2::CallForm::ImplicitArguments, "choose value, \", \", &.positive?", ["Var", "StringLiteral", "ShorthandBlock"]}
  when "command-no-prefix"
    source = <<-CRYSTAL
      class ReceiverShorthandNativeGuard
        def probe(value : Int32)
          choose &.positive?
        end
      end
      1
      CRYSTAL
    {source, AdamasV2::CallForm::ImplicitArguments, "choose &.positive?", ["ShorthandBlock"]}
  when "receiver-command-prefix"
    source = <<-CRYSTAL
      class ReceiverShorthandNativeGuard
        def probe(values : Array(Int32), value : Int32)
          values.map value, ", ", &.positive?
        end
      end
      1
      CRYSTAL
    {source, AdamasV2::CallForm::ReceiverCommandArguments, "values.map value, \", \", &.positive?", ["Var", "Var", "StringLiteral", "ShorthandBlock"]}
  else
    raise "unknown receiver-shorthand native case #{label}"
  end
end

private def receiver_shorthand_native_expect_unsupported!(label : String) : Nil
  source, expected_form, expression, expected_child_kinds = receiver_shorthand_native_case(label)
  workspace = ReceiverShorthandNativeWorkspace.new
  output = workspace.output(label)
  begin
    File.exists?(output).should be_false, label
    File.symlink?(output).should be_false, label
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("receiver-shorthand-native-#{label}", "mem://receiver-shorthand-native/#{label}", "root"),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
    tree = parsed.tree.not_nil!

    expression_start = source.index(expression).not_nil!.to_i64
    call = tree.nodes.find do |node|
      node.kind.call? && node.call_form == expected_form &&
        node.span.start_byte == expression_start && node.span.end_byte == expression_start + expression.bytesize.to_i64
    end.not_nil!
    tree.resolve(call.ref).children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(expected_child_kinds), label

    if label.in?("command-prefix", "command-no-prefix", "receiver-command-prefix")
      effects = AdamasV2::ProjectNativeMacroSourceEffects.capture_revision(revision, tree)
      context = effects.context_for(call)
      context.should_not be_nil, label
      context = context.not_nil!
      context.has_block.should be_true, label
      case label
      when "command-prefix"
        context.positional_count.should eq(2), label
      when "command-no-prefix"
        context.positional_count.should eq(0), label
      end
    end

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [call.ref], call.span)
    lowered.success?.should be_false, label
    lowered.tree.should be_nil, label
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
    diagnostic.range.should be_a(AdamasV2::SourceSpan), label
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(call.span.start_byte), label
    rejected_span.end_byte.should eq(call.span.end_byte), label

    compiled = AdamasV2::NativeSliceCompiler.new(RECEIVER_SHORTHAND_NATIVE_MANIFEST).compile(
      revision,
      output,
      RECEIVER_SHORTHAND_NATIVE_TARGET,
      "debug",
      true,
    )
    compiled.success?.should be_false, label
    compiled.executable_path.should be_nil, label
    compiled.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
    File.exists?(output).should be_false, label
    File.symlink?(output).should be_false, label
    Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty, label
  ensure
    workspace.remove
  end
end

describe "receiver shorthand native refusal boundary" do
  it "refuses the extracted direct shorthand call before publishing output" do
    receiver_shorthand_native_expect_unsupported!("direct")
  end

  it "refuses the extracted receiver-prefixed shorthand call before publishing output" do
    receiver_shorthand_native_expect_unsupported!("receiver-prefix")
  end

  it "keeps a newly admitted shorthand index read outside native execution" do
    receiver_shorthand_native_expect_unsupported!("receiver-index")
  end

  it "refuses whole command-shorthand calls before publishing output" do
    {"command-prefix", "command-no-prefix", "receiver-command-prefix"}.each do |label|
      receiver_shorthand_native_expect_unsupported!(label)
    end
  end
end
