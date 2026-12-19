require "spec"
require "json"
require "../../src/adamas_v2/cli/compile_command"
require "../support/pinned_crystal_source_workspace"
require "../../src/adamas_v2/cli/pinned_crystal_profile_paths"

private alias PinnedCrystalSourceWorkspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace
private PINNED_CRYSTAL_TARGET = AdamasV2::SpecSupport::PINNED_CRYSTAL_TARGET

private class PinnedProfileCountingSourceProvider < AdamasV2::SourceProvider
  getter capture_count : Int32

  @delegate : AdamasV2::FileSourceProvider

  def initialize(project_root : String)
    @delegate = AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: "pinned-profile-cli-spec",
      resolution_root_id: "pinned-profile-cli-spec"
    )
    @capture_count = 0
  end

  def context : AdamasV2::SourceProviderContext
    @delegate.context
  end

  def capture(
    canonical_absolute_path : String,
    discovery_ordinal : UInt64,
    max_bytes : Int64,
  ) : AdamasV2::SourceCaptureResult
    @capture_count += 1
    @delegate.capture(canonical_absolute_path, discovery_ordinal, max_bytes)
  end

  def revalidate(captured : AdamasV2::CapturedUnit, max_bytes : Int64) : AdamasV2::SourceRevalidation
    @delegate.revalidate(captured, max_bytes)
  end
end

private class PinnedProfileCountingParser < AdamasV2::SingleUnitParserPort
  getter parse_count : Int32

  @delegate = AdamasV2::FrontendSingleUnitParserPort.new

  def initialize
    @parse_count = 0
  end

  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    @parse_count += 1
    @delegate.parse(revision, budget)
  end
end

private class PinnedProfileCountingNativeCompiler < AdamasV2::NativeSliceCompiler
  getter compile_count : Int32

  def initialize
    super("unused-test-manifest")
    @compile_count = 0
  end

  def compile(
    parsed : AdamasV2::ParsedSourceSnapshot,
    output_directory : String,
    target : String,
    mode : String = "debug",
    harness : Bool = false,
  ) : AdamasV2::NativeCompileResult
    @compile_count += 1
    AdamasV2::NativeCompileResult.new("/private/tmp/pinned-profile-cli-spec/program", nil)
  end
end

private def pinned_profile_cli_project(workspace : PinnedCrystalSourceWorkspace, name : String, source : String) : String
  project_root = File.join(workspace.root, name)
  Dir.mkdir(project_root)
  File.write(File.join(project_root, "main.cr"), source)
  project_root
end

private def pinned_profile_cli_compile(
  project_root : String,
  source_provider : PinnedProfileCountingSourceProvider,
  parser : PinnedProfileCountingParser,
  native : PinnedProfileCountingNativeCompiler,
  configuration : AdamasV2::PinnedCrystalSourceEnvironment | AdamasV2::PinnedProfileRefusal | Nil,
  target : String = PINNED_CRYSTAL_TARGET,
) : AdamasV2::ProductCompileResult
  session = AdamasV2::CompileSession.new(
    source_provider: source_provider,
    unit_parser: parser,
    pinned_configuration: configuration,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 16,
      max_require_edges: 32,
      max_dependency_depth: 8,
      max_file_bytes: 65_536_i64,
      max_aggregate_bytes: 262_144_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256)
    )
  )
  AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
    root_path: File.join(project_root, "main.cr"),
    output_directory: File.join(project_root, "out"),
    target: target,
    mode: "debug"
  )
end

describe AdamasV2::PinnedCrystalProfilePaths do
  it "loads a complete explicit path tuple through the locked profile loader" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      paths = AdamasV2::PinnedCrystalProfilePaths.new(
        workspace.authority_path,
        workspace.pin_src_root,
        workspace.pin_lib_root
      )

      result = paths.load(PINNED_CRYSTAL_TARGET)

      result.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      result.as(AdamasV2::PinnedCrystalSourceEnvironment).profile.target.should eq(PINNED_CRYSTAL_TARGET)
    ensure
      workspace.remove
    end
  end

  it "preserves a missing-authority refusal instead of converting explicit configuration to absence" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      paths = AdamasV2::PinnedCrystalProfilePaths.new(
        File.join(workspace.root, "missing-authority.json"),
        workspace.pin_src_root,
        workspace.pin_lib_root
      )

      result = paths.load(PINNED_CRYSTAL_TARGET)

      result.should be_a(AdamasV2::PinnedProfileRefusal)
      result.as(AdamasV2::PinnedProfileRefusal).code.should eq(AdamasV2::PinnedProfileRefusalCode::AuthorityUnavailable)
    ensure
      workspace.remove
    end
  end

  it "returns the product target refusal before reading a selected authority path" do
    paths = AdamasV2::PinnedCrystalProfilePaths.new(
      "/private/tmp/nonexistent-pinned-profile-authority.json",
      "/private/tmp/nonexistent-pin-src",
      "/private/tmp/nonexistent-pin-lib"
    )

    result = paths.load("aarch64-apple-darwin")

    result.should be_a(AdamasV2::PinnedProfileRefusal)
    result.as(AdamasV2::PinnedProfileRefusal).code.should eq(AdamasV2::PinnedProfileRefusalCode::TargetMismatch)
  end

  it "refuses invalid explicit profiles before capture, parsing, or native compilation" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      project_root = pinned_profile_cli_project(workspace, "refusal", "def answer() : Int32\n  42\nend\n")
      invalid_cli_profiles = [
        {File.join(workspace.root, "missing-authority.json"), PINNED_CRYSTAL_TARGET},
        {workspace.authority_path, "aarch64-apple-darwin"},
      ]

      invalid_cli_profiles.each_with_index do |profile, index|
        authority_path, target = profile
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        source_provider = PinnedProfileCountingSourceProvider.new(project_root)
        parser = PinnedProfileCountingParser.new
        native = PinnedProfileCountingNativeCompiler.new
        command = AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) {
          configuration = options.pinned_profile.try { |paths| paths.load(options.target) }
          pinned_profile_cli_compile(project_root, source_provider, parser, native, configuration, options.target)
        })
        arguments = [
          "--project-root", project_root,
          "--source", "main.cr",
          "--output-dir", File.join(project_root, "out-#{index}"),
          "--toolchain-manifest", "/private/tmp/unused-cli-profile-manifest.json",
          "--target", target,
          "--pinned-crystal-authority", authority_path,
          "--pinned-crystal-src-root", workspace.pin_src_root,
          "--pinned-crystal-lib-root", workspace.pin_lib_root,
        ]

        command.run(arguments, stdout, stderr).should eq(1)

        stderr.to_s.should eq("")
        response = JSON.parse(stdout.to_s)
        response["status"].as_s.should eq("refused")
        response["executable_path"].as_nil.should be_nil
        response["diagnostics"].as_a.first["code"].as_s.should eq("PinnedProfileRefusal")
        source_provider.capture_count.should eq(0)
        parser.parse_count.should eq(0)
        native.compile_count.should eq(0)
      end
    ensure
      workspace.remove
    end
  end

  it "keeps default local-only and explicit unused-profile sources eligible for native compilation" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      source = "def answer() : Int32\n  42\nend\n"
      project_root = pinned_profile_cli_project(workspace, "unused-profile", source)
      [nil, workspace.load_profile].each_with_index do |configuration, index|
        if index == 1
          configuration.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
        end
        source_provider = PinnedProfileCountingSourceProvider.new(project_root)
        parser = PinnedProfileCountingParser.new
        native = PinnedProfileCountingNativeCompiler.new

        result = pinned_profile_cli_compile(project_root, source_provider, parser, native, configuration)

        result.compiled?.should be_true
        result.snapshot.sources.contains_pinned_sources?.should be_false
        source_provider.capture_count.should eq(1)
        parser.parse_count.should eq(1)
        native.compile_count.should eq(1)
      end
    ensure
      workspace.remove
    end
  end

  it "keeps selected sync/mutex sources not-ready and outside native compilation" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      project_root = pinned_profile_cli_project(workspace, "selected-sync-mutex", "require \"sync/mutex\"\n")
      configuration = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      source_provider = PinnedProfileCountingSourceProvider.new(project_root)
      parser = PinnedProfileCountingParser.new
      native = PinnedProfileCountingNativeCompiler.new

      result = pinned_profile_cli_compile(project_root, source_provider, parser, native, configuration)

      result.snapshot.sources.contains_pinned_sources?.should be_true
      result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.native_result.should be_nil
      source_provider.capture_count.should eq(1)
      parser.parse_count.should be > 1
      native.compile_count.should eq(0)
    ensure
      workspace.remove
    end
  end
  it "reports the first pinned require when a complete captured profile cannot enter native compilation" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      source = "require \"sanitize/policy/html_sanitizer/safelist\"\n42\n"
      project_root = pinned_profile_cli_project(workspace, "selected-safelist", source)
      configuration = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      source_provider = PinnedProfileCountingSourceProvider.new(project_root)
      parser = PinnedProfileCountingParser.new
      native = PinnedProfileCountingNativeCompiler.new
      result = pinned_profile_cli_compile(project_root, source_provider, parser, native, configuration)
      result.snapshot.sources.contains_pinned_sources?.should be_true
      result.snapshot.sources.capture_status.stable?.should be_true
      result.snapshot.diagnostics.should be_empty
      result.native_result.should be_nil
      native.compile_count.should eq(0)

      probe_command = AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) { result })
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      arguments = [
        "--project-root", project_root, "--source", "main.cr",
        "--output-dir", File.join(project_root, "out"),
        "--toolchain-manifest", "/unused", "--target", PINNED_CRYSTAL_TARGET,
      ]
      probe_command.run(arguments, stdout, stderr).should eq(1)
      response = JSON.parse(stdout.to_s)
      response["status"].as_s.should eq("refused")
      response["executable_path"].as_nil.should be_nil
      diagnostic = response["diagnostics"].as_a.first
      diagnostic["code"].as_s.should eq("PinnedSourcesUnsupported")
      diagnostic["message"].as_s.should_not be_empty
      diagnostic["location"]["path"].as_s.should eq(File.join(project_root, "main.cr"))
      diagnostic["location"]["start_byte"].as_i64.should eq(0_i64)
      diagnostic["location"]["end_byte"].as_i64.should eq(source.index('\n').not_nil!.to_i64)
      stderr.to_s.should eq("")
      File.exists?(File.join(project_root, "out")).should be_false
    ensure
      workspace.remove
    end
  end

  it "preserves a session diagnostic when a pinned source and an unresolved require coexist" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      project_root = pinned_profile_cli_project(workspace, "pinned-and-missing",
        "require \"sanitize/policy/html_sanitizer/safelist\"\nrequire \"unknown_external_dependency\"\n42\n")
      configuration = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      native = PinnedProfileCountingNativeCompiler.new
      result = pinned_profile_cli_compile(project_root, PinnedProfileCountingSourceProvider.new(project_root),
        PinnedProfileCountingParser.new, native, configuration)
      result.snapshot.sources.contains_pinned_sources?.should be_true
      result.snapshot.diagnostics.should_not be_empty
      native.compile_count.should eq(0)
      command = AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) { result })
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      command.run([
        "--project-root", project_root, "--source", "main.cr",
        "--output-dir", File.join(project_root, "out"),
        "--toolchain-manifest", "/unused", "--target", PINNED_CRYSTAL_TARGET,
      ], stdout, stderr).should eq(1)
      response = JSON.parse(stdout.to_s)
      response["diagnostics"].as_a.map { |diagnostic| diagnostic["code"].as_s }.should eq(
        result.snapshot.diagnostics.map { |diagnostic| diagnostic.code.to_s }
      )
      File.exists?(File.join(project_root, "out")).should be_false
    ensure
      workspace.remove
    end
  end
end
