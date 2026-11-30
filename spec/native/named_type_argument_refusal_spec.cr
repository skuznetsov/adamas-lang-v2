require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private NAMED_TYPE_ARGUMENT_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NAMED_TYPE_ARGUMENT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class NamedTypeArgumentNativeWorkspace
  getter root : String

  @owned : Bool
  @identity : File::Info?

  def initialize(@root_source : String, @helper_source : String)
    @root = ""
    @owned = false
    @identity = nil
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-named-type-native-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @owned = true
      @identity = File.info(candidate, false)
      break
    end
    raise "could not reserve a private named-type native workspace" unless @owned
    begin
      verify_identity!
      Dir.mkdir(File.join(@root, "lib"), 0o700)
      File.write(File.join(@root, "main.cr"), @root_source)
      File.write(File.join(@root, "lib/candidate.cr"), @helper_source)
    rescue error : Exception
      remove
      raise error
    end
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)

    ["main.cr", "lib/candidate.cr"].each do |relative|
      path = File.join(@root, relative)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned named-type native workspace")
      end
    end
    lib_dir = File.join(@root, "lib")
    if File.symlink?(lib_dir)
      raise IO::Error.new("owned named-type native lib directory changed identity")
    end
    Dir.delete(lib_dir) if Dir.exists?(lib_dir)
    Dir.delete(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "named-type native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "named-type native workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "named-type native workspace identity changed" unless identity = @identity
    raise "named-type native workspace identity changed" unless identity.same_file?(info)
  end
end

private class NamedTypeArgumentNativeParserPort < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def named_type_argument_native_parse(
  workspace : NamedTypeArgumentNativeWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "named-type-argument-native-workspace",
    resolution_root_id: "named-type-argument-native-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 1,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: NamedTypeArgumentNativeParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.absolute("main.cr"))
end

private def named_type_argument_native_source_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def assert_named_type_native_parameter(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    next false unless node.kind.generic_type? && node.child_count == 2
    base = tree.resolve(node.children.first)
    base.kind.path? && named_type_argument_native_source_text(revision, base.span) == "NamedTuple"
  end
  matches.size.should eq(1)
  generic = matches.first
  named_type_argument_native_source_text(revision, generic.span).should eq("NamedTuple(path: String)")

  parameters = tree.nodes.select { |node| node.kind.method_parameter? }
  parameters.size.should eq(1)
  parameters.first.child_count.should eq(1)
  tree.resolve(parameters.first.children.first).ref.should eq(generic.ref)

  children = generic.children
  children.size.should eq(2)
  tree.resolve(children.first).kind.path?.should be_true
  argument = tree.resolve(children.last)
  argument.kind.named_type_argument?.should be_true
  argument.name.should eq("path")
  argument.name_span.should_not be_nil
  named_type_argument_native_source_text(revision, argument.name_span.not_nil!).should eq("path")
  named_type_argument_native_source_text(revision, argument.span).should eq("path: String")
  argument.child_count.should eq(1)
  value_type = tree.resolve(argument.children.first)
  value_type.kind.path?.should be_true
  named_type_argument_native_source_text(revision, value_type.span).should eq("String")
  generic
end

private def named_type_argument_native_no_artifacts(
  workspace : NamedTypeArgumentNativeWorkspace,
  output : String,
) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

describe "named generic type arguments at the native scalar boundary" do
  it "retains the named type node before refusing the non-Int32 parameter restriction" do
    workspace = NamedTypeArgumentNativeWorkspace.new(
      "require \"./lib/candidate\"\n42\n",
      <<-CR
        class NamedTypeNativeProbe
          def self.answer(value : NamedTuple(path: String)) : Int32
            42
          end
        end
        CR
    )
    output = workspace.absolute("native-output")
    begin
      parsed = named_type_argument_native_parse(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.units.size.should eq(2)
      parsed.sources.local_requires.size.should eq(1)
      parsed.parses.each_value { |parse| parse.status.complete?.should be_true }

      dependency = parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("/lib/candidate.cr") }.not_nil!
      parse = parsed.parses[dependency.key]
      tree = parse.tree.not_nil!
      assert_named_type_native_parameter(tree, parse.revision)

      result = AdamasV2::NativeSliceCompiler.new(NAMED_TYPE_ARGUMENT_NATIVE_MANIFEST).compile(
        parsed,
        output,
        NAMED_TYPE_ARGUMENT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("nominal static method parameter restriction must be one Int32 path")

      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "answer" }.not_nil!
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
      diagnostic_span.validate_for!(parse.revision)
      diagnostic_span.start_byte.should eq(method.span.start_byte)
      diagnostic_span.end_byte.should eq(method.span.end_byte)
      named_type_argument_native_no_artifacts(workspace, output)
    ensure
      workspace.remove
    end
  end
end
