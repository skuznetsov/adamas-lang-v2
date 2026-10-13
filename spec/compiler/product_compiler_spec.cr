require "spec"
require "../../src/adamas_v2"

private def product_compiler_test_snapshot(label : String, ready : Bool, contains_pinned_sources : Bool = false) : AdamasV2::ParsedSourceSnapshot
  key = AdamasV2::SourceUnitKey.new(
    "product-compiler-spec-#{label}",
    "mem://product-compiler/#{label}/main.cr",
    "product-compiler-root-#{label}"
  )
  revision = AdamasV2::SourceRevision.capture(key, "def answer() : Int32\n  42\nend\n".to_slice)
  parse = AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new(128, 20_000, 256)).parse
  parse.status.should eq(AdamasV2::ParseStatus::Complete), parse.issue.try(&.message)

  captured = AdamasV2::CapturedUnit.new("/virtual/product-compiler/#{label}/main.cr", revision, 0_u64)
  units = {} of AdamasV2::SourceUnitKey => AdamasV2::CapturedUnit
  units[key] = captured
  parses = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
  parses[key] = parse
  sources = AdamasV2::ProjectSourceSnapshot.new(
    key,
    units,
    [] of AdamasV2::LocalRequireEdge,
    ready ? AdamasV2::SourceClosureStatus::CapturedForLocalProfile : AdamasV2::SourceClosureStatus::Rejected,
    AdamasV2::SourceCaptureStatus::Stable,
    [] of AdamasV2::PinnedRequireEdge,
    contains_pinned_sources
  )
  diagnostics = [] of AdamasV2::CompileDiagnostic
  unless ready
    diagnostics << AdamasV2::CompileDiagnostic.new(
      AdamasV2::CompileDiagnosticPhase::Capture,
      AdamasV2::CompileDiagnosticCode::MissingSource,
      "selected root source is missing",
      key,
      nil
    )
  end
  AdamasV2::ParsedSourceSnapshot.new(
    sources,
    parses,
    diagnostics,
    ready ? AdamasV2::CompileReadiness::ReadyForSemanticPhase : AdamasV2::CompileReadiness::NotReady
  )
end

private class ProductCompilerSessionProbe < AdamasV2::CompileSession
  getter run_count : Int32
  getter seen_target : String?

  @response : AdamasV2::ParsedSourceSnapshot

  def initialize(@response : AdamasV2::ParsedSourceSnapshot)
    super(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: Dir.current,
        workspace_id: "product-compiler-session-probe",
        resolution_root_id: "product-compiler-session-probe"
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 8,
        max_require_edges: 16,
        max_dependency_depth: 4,
        max_file_bytes: 65_536_i64,
        max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256)
      )
    )
    @run_count = 0
    @seen_target = nil
  end

  def run(*, root_path : String, target : String? = nil) : AdamasV2::ParsedSourceSnapshot
    @run_count += 1
    @seen_target = target
    @response
  end
end

private class ProductCompilerNativeProbe < AdamasV2::NativeSliceCompiler
  getter compile_count : Int32
  getter seen_snapshot : AdamasV2::ParsedSourceSnapshot?
  getter seen_output_directory : String?
  getter seen_target : String?
  getter seen_mode : String?
  getter seen_harness : Bool?

  @response : AdamasV2::NativeCompileResult

  def initialize(@response : AdamasV2::NativeCompileResult)
    super("unused-test-manifest")
    @compile_count = 0
    @seen_snapshot = nil
    @seen_output_directory = nil
    @seen_target = nil
    @seen_mode = nil
    @seen_harness = nil
  end

  def compile(
    parsed : AdamasV2::ParsedSourceSnapshot,
    output_directory : String,
    target : String,
    mode : String = "debug",
    harness : Bool = false,
  ) : AdamasV2::NativeCompileResult
    @compile_count += 1
    @seen_snapshot = parsed
    @seen_output_directory = output_directory
    @seen_target = target
    @seen_mode = mode
    @seen_harness = harness
    @response
  end
end

describe AdamasV2::ProductCompiler do
  it "runs one session and forwards that exact snapshot to native compilation without the harness" do
    snapshot = product_compiler_test_snapshot("ready", true)
    session = ProductCompilerSessionProbe.new(snapshot)
    native_result = AdamasV2::NativeCompileResult.new("/private/tmp/product-compiler-probe/program", nil)
    native = ProductCompilerNativeProbe.new(native_result)

    result = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
      root_path: "/virtual/project/main.cr",
      output_directory: "/private/tmp/product-compiler-output",
      target: "aarch64-apple-darwin25.6.0",
      mode: "release"
    )

    session.run_count.should eq(1)
    session.seen_target.should eq("aarch64-apple-darwin25.6.0")
    result.snapshot.object_id.should eq(snapshot.object_id)
    result.native_result.should be(native_result)
    result.compiled?.should be_true
    native.compile_count.should eq(1)
    native.seen_snapshot.not_nil!.object_id.should eq(snapshot.object_id)
    native.seen_output_directory.should eq("/private/tmp/product-compiler-output")
    native.seen_target.should eq("aarch64-apple-darwin25.6.0")
    native.seen_mode.should eq("release")
    native.seen_harness.should be_false
  end

  it "preserves a not-ready session result and never calls the native compiler" do
    snapshot = product_compiler_test_snapshot("not-ready", false)
    session = ProductCompilerSessionProbe.new(snapshot)
    native = ProductCompilerNativeProbe.new(
      AdamasV2::NativeCompileResult.new(nil, AdamasV2::NativeDiagnostic.new(
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
        "native compiler must not be called"
      ))
    )

    result = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
      root_path: "/virtual/project/missing.cr",
      output_directory: "/private/tmp/product-compiler-not-ready-output",
      target: "aarch64-apple-darwin25.6.0",
      mode: "debug"
    )

    session.run_count.should eq(1)
    result.snapshot.object_id.should eq(snapshot.object_id)
    result.native_result.should be_nil
    result.compiled?.should be_false
    result.snapshot.diagnostics.map(&.code).should eq([AdamasV2::CompileDiagnosticCode::MissingSource])
    native.compile_count.should eq(0)
  end

  it "preserves a typed native refusal without changing the captured snapshot" do
    snapshot = product_compiler_test_snapshot("native-refusal", true)
    session = ProductCompilerSessionProbe.new(snapshot)
    native_diagnostic = AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "construct is outside the native subset"
    )
    native_result = AdamasV2::NativeCompileResult.new(nil, native_diagnostic)
    native = ProductCompilerNativeProbe.new(native_result)

    result = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
      root_path: "/virtual/project/main.cr",
      output_directory: "/private/tmp/product-compiler-refusal-output",
      target: "aarch64-apple-darwin25.6.0",
      mode: "debug"
    )

    result.snapshot.object_id.should eq(snapshot.object_id)
    result.native_result.should be(native_result)
    result.compiled?.should be_false
    result.native_result.not_nil!.diagnostic.should be(native_diagnostic)
    native.compile_count.should eq(1)
  end

  it "never enters native compilation when the source snapshot contains pinned sources" do
    snapshot = product_compiler_test_snapshot("pinned-marker", true, contains_pinned_sources: true)
    session = ProductCompilerSessionProbe.new(snapshot)
    native = ProductCompilerNativeProbe.new(
      AdamasV2::NativeCompileResult.new(nil, AdamasV2::NativeDiagnostic.new(
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
        "native compiler must not receive pinned-source snapshots"
      ))
    )

    result = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
      root_path: "/virtual/project/main.cr",
      output_directory: "/private/tmp/product-compiler-pinned-output",
      target: "aarch64-apple-darwin25.6.0",
      mode: "debug"
    )

    result.snapshot.sources.contains_pinned_sources?.should be_true
    result.native_result.should be_nil
    result.compiled?.should be_false
    native.compile_count.should eq(0)
  end
end
