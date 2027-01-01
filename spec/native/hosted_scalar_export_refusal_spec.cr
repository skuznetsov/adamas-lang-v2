require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private HOSTED_SCALAR_EXPORT_FIXTURE  = File.expand_path("fixtures/hosted_scalar/export.adm", __DIR__)
private HOSTED_SCALAR_EXPORT_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private HOSTED_SCALAR_EXPORT_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def hosted_scalar_export_session(project_root : String, experimental_adamas : Bool) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: "hosted-scalar-export-refusal",
      resolution_root_id: "hosted-scalar-export-refusal-root",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4,
      max_require_edges: 4,
      max_dependency_depth: 1,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 32_768_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
    experimental_adamas: experimental_adamas,
  )
end

private def compile_hosted_scalar_export(
  project : String,
  filename : String,
  source : String,
  experimental_adamas : Bool = true,
) : AdamasV2::ProductCompileResult
  root = File.join(project, filename)
  File.write(root, source)

  result = AdamasV2::ProductCompiler.new(
    session: hosted_scalar_export_session(project, experimental_adamas),
    native_compiler: AdamasV2::NativeSliceCompiler.new(HOSTED_SCALAR_EXPORT_MANIFEST),
  ).compile(
    root_path: root,
    output_directory: File.join(project, "native-output"),
    target: HOSTED_SCALAR_EXPORT_TARGET,
    mode: "debug",
  )

  result.compiled?.should be_false
  Dir.children(project).sort.should eq([filename])
  result
end

describe "hosted scalar export refusal" do
  {"BorrowedBytes" => "bytes", "FrameOutput" => "output"}.each do |type, argument|
    it "refuses returning the call-scoped #{type} handle from a helper" do
      source = <<-ADAMAS
        def keep(value : #{type}) : #{type}
          value
        end

        fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
          _ = keep(#{argument})
          FrameStatus::TruncatedPayload
        end
        ADAMAS

      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-borrow-return") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq("#{type} cannot be returned from a helper")
      end
    end
  end

  it "requires opting into the Adamas root profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-refusal") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", File.read(HOSTED_SCALAR_EXPORT_FIXTURE), false)
      result.native_result.should be_nil
      result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    end
  end

  it "keeps root fun outside the Crystal profile even when the Adamas switch is on" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-crystal") do |project|
      source = File.read(HOSTED_SCALAR_EXPORT_FIXTURE)
      result = compile_hosted_scalar_export(project, "main.cr", source)
      result.native_result.should be_nil
      result.snapshot.parses[result.snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Unsupported)

      diagnostic = result.snapshot.diagnostics.first
      diagnostic.phase.should eq(AdamasV2::CompileDiagnosticPhase::Parse)
      diagnostic.code.should eq(AdamasV2::CompileDiagnosticCode::ParseFailure)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      fun_start = source.index("fun adamas_checked_add").not_nil!.to_i64
      span.start_byte.should eq(fun_start)
      span.end_byte.should eq(fun_start + 3)
    end
  end

  it "diagnoses the hosted frame status enum through ordinary enum admission" do
    source = <<-ADAMAS
      enum FrameStatus : Int32
        Ok = 0
        Truncated = 1
      end

      fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
        FrameStatus::Ok
      end
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-frame-status-name") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("native macro admission cannot model enum 'FrameStatus' declaration effects")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      enum_name = source.index("FrameStatus").not_nil!.to_i64
      span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
      span.start_byte.should eq(enum_name)
      span.end_byte.should eq(enum_name + "FrameStatus".bytesize)
    end
  end

  it "diagnoses other enum names at their authored declaration" do
    source = <<-ADAMAS
      enum OtherStatus : Int32
        Ok = 0
      end

      fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
        FrameStatus::Ok
      end
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-frame-other-enum") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("native macro admission cannot model enum 'OtherStatus' declaration effects")
      diagnostic.message.should_not contain("hosted frame C export ABI")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      enum_name = source.index("OtherStatus").not_nil!.to_i64
      span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
      span.start_byte.should eq(enum_name)
      span.end_byte.should eq(enum_name + "OtherStatus".bytesize)
    end
  end

  it "diagnoses type aliases at their authored names" do
    source = <<-ADAMAS
      alias FrameCode = Int32

      enum FrameStatus : Int32
        Ok = 0
      end

      fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
        FrameStatus::Ok
      end
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-frame-alias-name") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("native macro admission cannot model type alias 'FrameCode' declaration effects")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      alias_name = source.index("FrameCode").not_nil!.to_i64
      span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
      span.start_byte.should eq(alias_name)
      span.end_byte.should eq(alias_name + "FrameCode".bytesize)
    end
  end

  it "does not authenticate a def lookalike as a hosted frame C export" do
    source = <<-ADAMAS
      enum FrameStatus : Int32
        Ok = 0
      end

      def adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
        FrameStatus::Ok
      end
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-frame-def-lookalike") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should contain("native macro admission")
      diagnostic.message.should_not contain("hosted frame C export ABI")
    end
  end

  it "does not reserve a FrameStatus enum nested outside the root namespace" do
    source = <<-ADAMAS
      module Frames
        enum FrameStatus : Int32
          Ok = 0
        end
      end

      fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
        FrameStatus::Ok
      end
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-frame-status-dependency") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should contain("native")
      diagnostic.message.should_not contain("hosted frame C export ABI")
    end
  end

  {
    "Bool parameter"       => {"fun flag(value : Bool) : Int32; 1; end", "requires Int32 or UInt64 parameters and result"},
    "Bool result"          => {"fun flag() : Bool; true; end", "requires Int32 or UInt64 parameters and result"},
    "pointer parameter"    => {"fun read(value : Pointer(UInt8)) : Int32; 1; end", "requires Int32 or UInt64 parameters and result"},
    "second export"        => {"fun first() : Int32; 1; end\nfun second() : Int32; 2; end", "requires exactly one root fun"},
    "top-level expression" => {"fun value() : Int32; 1; end\nvalue()", "admits only the export and scalar def helpers"},
    "reserved main"        => {"fun main() : Int32; 1; end", "distinct from main"},
    "reserved prefix"      => {"fun _name() : Int32; 1; end", "starting with a letter"},
  }.each do |label, (source, message)|
    it "refuses a #{label} without publishing either artifact" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-invalid") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should contain(message)
        diagnostic.range.should be_a(AdamasV2::SourceSpan)
      end
    end
  end

  it "locates an empty export body at the function name" do
    source = "# café\nfun answer() : Int32\n  # missing implementation\nend\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-empty-body") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      diagnostic.message.should eq("function 'answer' requires a body that returns Int32")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(source.byte_index("answer").not_nil!)
      span.end_byte.should eq(span.start_byte + "answer".bytesize)
    end
  end

  it "locates a helper without an explicit result type at its name" do
    source = "# café\nfun answer() : Int32; 42; end\ndef helper\nend\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-helper-result") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("scalar def helper 'helper' requires an explicit result type")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(source.byte_index("helper").not_nil!)
      span.end_byte.should eq(span.start_byte + "helper".bytesize)
    end
  end

  [
    {"untyped parameter", "def helper(operand) : UInt64\n  1_u64\nend", "operand", "scalar def helper 'helper' parameter 'operand' requires an explicit type"},
    {"untyped parameter before missing result", "def helper(operand)\n  1_u64\nend", "operand", "scalar def helper 'helper' parameter 'operand' requires an explicit type"},
    {"typed parameter without result", "def helper(operand : UInt64)\n  operand\nend", "helper", "scalar def helper 'helper' requires an explicit result type"},
    {"splat", "def helper(*operand) : UInt64\n  1_u64\nend", "*operand", "scalar def helper 'helper' does not support splat parameters"},
    {"default", "def helper(operand : UInt64 = 1_u64) : UInt64\n  operand\nend", "= 1_u64", "scalar def helper 'helper' parameter 'operand' does not support a default value"},
    {"visibility", "private def helper : UInt64\n  1_u64\nend", "private", "scalar def helper 'helper' does not support visibility modifiers"},
  ].each do |label, definition, marker, message|
    it "locates a scalar helper refusal for #{label}" do
      prefix = "# café\nfun answer() : Int32; 42; end\n"
      source = prefix + definition + "\n"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-helper") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq(message)
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        span.start_byte.should eq(prefix.bytesize + definition.byte_index(marker).not_nil!)
        span.end_byte.should eq(span.start_byte + marker.bytesize)
      end
    end
  end

  it "locates an empty reached helper body at the definition name for either header spelling" do
    ["helper : UInt64", "helper() : UInt64"].each do |header|
      prefix = "# café\nfun answer() : UInt64; helper(); end\ndef "
      source = prefix + header + "\n  # missing implementation\nend\n"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-empty-helper") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
        diagnostic.message.should eq("scalar def helper 'helper' requires a body that returns UInt64")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        span.start_byte.should eq(prefix.bytesize)
        span.end_byte.should eq(span.start_byte + "helper".bytesize)
      end
    end
  end

  it "shows the required call syntax for a bare scalar helper reference" do
    ["helper : UInt64", "helper() : UInt64"].each do |header|
      prefix = "# café\nfun answer() : UInt64\n  "
      source = prefix + "helper\nend\ndef #{header}\n  42_u64\nend\n"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-bare-call") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
        diagnostic.message.should eq("unresolved implicit call helper. Write 'helper()' for a scalar function call")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        span.start_byte.should eq(prefix.bytesize)
        span.end_byte.should eq(prefix.bytesize + "helper".bytesize)
      end
    end
  end

  {
    "unknown identifier"    => {"typo", "typo", ""},
    "unknown operand"       => {"value + missing", "missing", ""},
    "helper with arguments" => {"helper", "helper", "def helper(x : UInt64) : UInt64; x; end\n"},
  }.each do |label, (body, name, declaration)|
    it "omits the scalar call hint for #{label}" do
      prefix = "# café\nfun answer(value : UInt64) : UInt64\n  "
      source = prefix + body + "\nend\n" + declaration
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-bare-call") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
        diagnostic.message.should eq("unresolved implicit call #{name}")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        start_byte = prefix.bytesize + body.bytesize - name.bytesize
        span.start_byte.should eq(start_byte)
        span.end_byte.should eq(start_byte + name.bytesize)
      end
    end
  end

  {
    "mixed arithmetic" => {"value + 1", "two UInt64 operands for + and -"},
    "UInt64 multiply"  => {"value * 1_u64", "two UInt64 operands for + and -"},
    "mixed ordering"   => {"if value > 1; value; else; 0_u64; end", "same supported integer type"},
  }.each do |label, (body, message)|
    it "refuses #{label} without publishing either artifact" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-type-error") do |project|
        source = "fun checked(value : UInt64) : UInt64; #{body}; end"
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
        diagnostic.message.should contain(message)
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32).should start_with("value")
      end
    end
  end

  {"1u64", "1_u8", "0b1", "1_i128"}.each do |literal|
    it "refuses the literal #{literal} without publishing either artifact" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-literal") do |project|
        source = "fun checked(value : UInt64) : UInt64; value + #{literal}; end"
        result = compile_hosted_scalar_export(project, "main.adm", source)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should contain("only Int32 and UInt64 literals are admitted")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32).should eq(literal)
      end
    end
  end

  it "refuses a standalone UInt64 result before publishing the executable" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("standalone-uint64-result") do |project|
      source = "amount = 4_u64\namount + 1_u64\n"
      result = compile_hosted_scalar_export(project, "main.adm", source)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("a UInt64 program result requires a scalar C export")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(source.index("amount +").not_nil!)
    end
  end

  {
    {"hosted C export", "fun adamas_try_probe() : Int32; try(41); end", AdamasV2::NativeDiagnosticCode::InvalidType, "'try' requires a direct parenthesized call with a typed error channel"},
    {"standalone code", "try(41)", AdamasV2::NativeDiagnosticCode::InvalidType, "'try' requires a direct parenthesized call with a typed error channel"},
  }.each do |lane, body, code, message|
    it "refuses parsed propagation in #{lane} before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-try-refusal") do |project|
        source = "def try(value : Int32) : Int32; value; end\n#{body}\n"
        result = compile_hosted_scalar_export(project, "main.adm", source)
        root = result.snapshot.sources.root
        result.snapshot.parses[root].status.should eq(AdamasV2::ParseStatus::Complete)
        result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(code)
        diagnostic.message.should eq(message)
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.start_byte.should eq(source.index("try(41)").not_nil!)
        span.end_byte.should eq(span.start_byte + "try(41)".bytesize)
      end
    end
  end

  it "authenticates the unsigned literal and arithmetic operator against their source" do
    source = "18_446_744_073_709_551_615_u64 - 1_u64"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("hosted-scalar-unsigned", "mem://hosted-scalar-unsigned", "root"),
      source.to_slice,
    )
    profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    parsed = AdamasV2::Parser.new(revision, language_profile: profile).parse
    lowered = AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
    tree = lowered.tree.not_nil!
    tree.result_type.should eq(AdamasV2::ScalarValueType::UInt64)
    literal = tree.nodes.first
    literal.value.should eq(UInt64::MAX)
    subtract = tree.nodes.find!(&.kind.subtract_checked?)

    forged_literal = AdamasV2::ScalarNode.new(
      literal.ref, literal.kind, literal.span, UInt64::MAX - 1, nil, nil, literal.children,
    )
    forged_operator = AdamasV2::ScalarNode.new(
      subtract.ref, AdamasV2::ScalarNodeKind::AddChecked, subtract.span, nil, nil, nil, subtract.children,
    )
    {
      {forged_literal, "UInt64 literal spelling does not match its source span"},
      {forged_operator, "checked arithmetic operator is absent from the operand source gap"},
    }.each do |node, message|
      nodes = tree.nodes
      nodes[node.ref.index.to_i32] = node
      expect_raises(ArgumentError, message) do
        AdamasV2::ScalarTree.new(revision, tree.arena_id, tree.root, 0, nodes, language_profile: profile)
      end
    end
  end
end
