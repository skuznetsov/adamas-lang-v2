require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private ADAMAS_NATIVE_TYPED_FAILURE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private ADAMAS_NATIVE_TYPED_FAILURE_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private ADAMAS_NATIVE_TYPED_FAILURE_SOURCE = <<-ADM
  def same_payload(ready : Bool) : Int32 fails Int32
    if ready
      41
    else
      fail => 41
    end
  end

  def read_int(ready : Bool) : Int32 fails Int32
    if ready
      41
    else
      fail => 7
    end
  end

  def propagate_plain(ready : Bool) : Int32 fails Int32
    try read_int(ready)
  end

  def propagate_grouped(ready : Bool) : Int32 fails Int32
    try(read_int(ready))
  end

  def propagate_deep(ready : Bool) : Int32 fails Int32
    try propagate_grouped(ready)
  end

  def retag_or_forward(ready : Bool) : Int32 fails Int32
    fail => try read_int(ready)
  end

  def read_bool(ready : Bool) : Bool fails Bool
    if ready
      true
    else
      fail => false
    end
  end

  def propagate_bool(ready : Bool) : Bool fails Bool
    try read_bool(ready)
  end

  def guard(ready : Bool) : Int32 fails Int32
    unless ready
      fail => 41
    end
    41
  end

  def short_circuit(ready : Bool) : Bool fails Bool
    touched = false
    (ready && try read_bool((touched = true) && false)) || touched
  end

  def checked_overflow() : Int32 fails Int32
    2147483647 + 1
  end

  def call_infallible(ready : Bool) : Int32 fails Int32
    infallible_int(ready)
  end

  def overflow_via_infallible_helper() : Int32 fails Int32
    infallible_overflow()
  end

  def conditional_failure_payload(code : Int32) : Int32 fails Int32
    fail => (
      if code != 8
        try read_int(code > 0)
      else
        17
      end
    )
  end

  def overflow_via_try() : Int32 fails Int32
    try checked_overflow()
  end

  def mixed_result(ready : Bool, stop : Bool) : Bool fails Int32
    if stop
      if ready
        fail => 41
      else
        fail => 7
      end
    end
    true
  end

  def infallible_int(ready : Bool) : Int32
    if ready
      42
    else
      7
    end
  end

  def infallible_overflow() : Int32
    2147483647 + 1
  end

  0
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_DRIVER_CASES = [
  {0, "same_payload success", "i1 true", "i32", 0, "41"},
  {0, "same_payload explicit error", "i1 false", "i32", 1, "41"},
  {1, "read_int success", "i1 true", "i32", 0, "41"},
  {1, "read_int explicit error", "i1 false", "i32", 1, "7"},
  {2, "plain try success", "i1 true", "i32", 0, "41"},
  {2, "plain try propagation", "i1 false", "i32", 1, "7"},
  {3, "grouped try success", "i1 true", "i32", 0, "41"},
  {3, "grouped try propagation", "i1 false", "i32", 1, "7"},
  {4, "two-level try success", "i1 true", "i32", 0, "41"},
  {4, "two-level try propagation", "i1 false", "i32", 1, "7"},
  {5, "fail operand retags success", "i1 true", "i32", 1, "41"},
  {5, "fail operand forwards error", "i1 false", "i32", 1, "7"},
  {6, "Bool success", "i1 true", "i1", 0, "true"},
  {6, "Bool error", "i1 false", "i1", 1, "false"},
  {7, "Bool try propagation", "i1 false", "i1", 1, "false"},
  {8, "terminal unless guard passes", "i1 true", "i32", 0, "41"},
  {8, "terminal unless guard fails", "i1 false", "i32", 1, "41"},
  {9, "short-circuit skips failure", "i1 false", "i1", 0, "false"},
  {9, "taken short-circuit propagates", "i1 true", "i1", 1, "false"},
  {10, "direct checked overflow", "", "i32", 2, nil},
  {11, "fallible wrapper calls old i1 helper", "i1 true", "i32", 0, "42"},
  {11, "fallible wrapper calls old i1 helper", "i1 false", "i32", 0, "7"},
  {12, "overflow propagates through i1 helper", "", "i32", 2, nil},
  {13, "conditional payload retags success", "i32 41", "i32", 1, "41"},
  {13, "conditional payload forwards error", "i32 -8", "i32", 1, "7"},
  {13, "conditional payload skips try", "i32 8", "i32", 1, "17"},
  {14, "try forwards checked overflow", "", "i32", 2, nil},
  {15, "Bool result and Int32 error", "i1 false, i1 false", {"i1", "i32"}, 0, "true"},
  {15, "first terminating arm", "i1 true, i1 true", {"i1", "i32"}, 1, "41"},
  {15, "second terminating arm", "i1 false, i1 true", {"i1", "i32"}, 1, "7"},
] of Tuple(Int32, String, String, String | Tuple(String, String), Int32, String?)

private ADAMAS_NATIVE_TYPED_FAILURE_CHANNEL_MISMATCH = <<-ADM
  def leaf() : Int32 fails Int32
    7
  end
  def invalid() : Int32 fails Bool
    try leaf()
  end
  0
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_MISSING_OWNER = <<-ADM
  def leaf() : Int32 fails Int32
    7
  end
  def invalid() : Int32
    try leaf()
  end
  invalid()
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_PLAIN_CALL_TRY = <<-ADM
  def plain() : Int32
    41
  end
  def invalid() : Int32 fails Int32
    try plain()
  end
  0
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_WRONG_PAYLOAD = <<-ADM
  def invalid() : Int32 fails Bool
    fail => 41
  end
  0
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_UNHANDLED_ROOT_CALL = <<-ADM
  def leaf() : Int32 fails Int32
    7
  end
  leaf()
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_ROOT_TRY = <<-ADM
  def leaf() : Int32 fails Int32
    7
  end
  try leaf()
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_UNHANDLED_DISCARDED_CALL = <<-ADM
  def leaf() : Int32 fails Int32
    7
  end
  def unused() : Int32 fails Int32
    leaf()
    41
  end
  0
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_UNTAKEN_MISMATCHED_TRY = <<-ADM
  def leaf() : Int32 fails Int32
    7
  end
  def invalid() : Bool fails Bool
    false && try leaf()
  end
  0
  ADM

private ADAMAS_NATIVE_TYPED_FAILURE_REFUSALS = [
  {"top-level-call", ADAMAS_NATIVE_TYPED_FAILURE_UNHANDLED_ROOT_CALL, "leaf()", "fallible call 'leaf' requires 'try' or 'handle'"},
  {"top-level-try", ADAMAS_NATIVE_TYPED_FAILURE_ROOT_TRY, "try leaf()", "'try' requires an enclosing function with a typed error channel"},
  {"discarded-call", ADAMAS_NATIVE_TYPED_FAILURE_UNHANDLED_DISCARDED_CALL, "leaf()", "fallible call 'leaf' requires 'try' or 'handle'"},
  {"mismatched-channel", ADAMAS_NATIVE_TYPED_FAILURE_CHANNEL_MISMATCH, "try leaf()", "'try' cannot propagate Int32 into the enclosing Bool error channel"},
  {"plain-call-try", ADAMAS_NATIVE_TYPED_FAILURE_PLAIN_CALL_TRY, "try plain()", "'try' requires a typed error channel on 'plain'"},
  {"missing-owner-channel", ADAMAS_NATIVE_TYPED_FAILURE_MISSING_OWNER, "try leaf()", "'try' requires an enclosing function with a typed error channel"},
  {"wrong-failure-payload", ADAMAS_NATIVE_TYPED_FAILURE_WRONG_PAYLOAD, "41", "'fail =>' requires an error value of type Bool"},
  {"untaken-mismatched-try", ADAMAS_NATIVE_TYPED_FAILURE_UNTAKEN_MISMATCHED_TRY, "try leaf()", "'try' cannot propagate Int32 into the enclosing Bool error channel"},
] of Tuple(String, String, String, String)

private def adamas_native_typed_failure_session(project_root : String) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: "adamas-native-typed-failure",
      resolution_root_id: "adamas-native-typed-failure-root",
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
    experimental_adamas: true,
  )
end

private def adamas_native_typed_failure_product(
  project_root : String,
  source : String,
  label : String,
  native : AdamasV2::NativeSliceCompiler,
  mode : String = "debug",
) : Tuple(AdamasV2::ProductCompileResult, String)
  filename = "main.adm"
  root = File.join(project_root, filename)
  output = File.join(project_root, "native-output-#{label}")
  File.write(root, source)
  product = AdamasV2::ProductCompiler.new(
    session: adamas_native_typed_failure_session(project_root),
    native_compiler: native,
  ).compile(
    root_path: root,
    output_directory: output,
    target: ADAMAS_NATIVE_TYPED_FAILURE_TARGET,
    mode: mode,
  )
  {product, output}
end

private def adamas_native_typed_failure_driver_case(
  callable_index : Int32,
  function_name : String,
  arguments : String,
  payload_types : String | Tuple(String, String),
  expected_status : Int32,
  expected_payload : String?,
  case_index : Int32,
) : String
  result_slot = "result#{case_index}"
  error_slot = "error#{case_index}"
  status = "status#{case_index}"
  status_check = "status_matches#{case_index}"
  status_failure = "status_failure#{case_index}"
  slots_check = "slots_check#{case_index}"
  slots_failure = "slots_failure#{case_index}"
  continue = "continue#{case_index}"
  error_code = case_index * 2 + 1

  call_arguments = [] of String
  call_arguments << arguments unless arguments.empty?
  call_arguments << "ptr %#{result_slot}"
  call_arguments << "ptr %#{error_slot}"
  result_type, error_type = payload_types.is_a?(String) ? {payload_types, payload_types} : payload_types
  result_sentinel = result_type == "i32" ? "991337" : (expected_payload == "false" ? "true" : "false")
  error_sentinel = error_type == "i32" ? "991337" : (expected_payload == "true" ? "false" : "true")
  expected_result, expected_error = case expected_status
                                    when 0
                                      {expected_payload || raise("success case requires a payload"), error_sentinel}
                                    when 1
                                      {result_sentinel, expected_payload || raise("failure case requires a payload")}
                                    when 2
                                      raise "overflow case cannot have a payload" if expected_payload
                                      {result_sentinel, error_sentinel}
                                    else
                                      raise "unknown typed outcome #{expected_status}"
                                    end

  String.build do |io|
    io << "  ; #{function_name}\n"
    io << "  %#{result_slot} = alloca #{result_type}\n"
    io << "  %#{error_slot} = alloca #{error_type}\n"
    io << "  store #{result_type} #{result_sentinel}, ptr %#{result_slot}\n"
    io << "  store #{error_type} #{error_sentinel}, ptr %#{error_slot}\n"
    io << "  %#{status} = call i2 @adamas_project_fn#{callable_index}(#{call_arguments.join(", ")})\n"
    io << "  %#{status_check} = icmp eq i2 %#{status}, #{expected_status}\n"
    io << "  br i1 %#{status_check}, label %#{slots_check}, label %#{status_failure}\n"
    io << "#{status_failure}:\n  ret i32 #{error_code}\n"
    io << "#{slots_check}:\n"
    io << "  %result_after#{case_index} = load #{result_type}, ptr %#{result_slot}\n"
    io << "  %error_after#{case_index} = load #{error_type}, ptr %#{error_slot}\n"
    io << "  %result_matches#{case_index} = icmp eq #{result_type} %result_after#{case_index}, #{expected_result}\n"
    io << "  %error_matches#{case_index} = icmp eq #{error_type} %error_after#{case_index}, #{expected_error}\n"
    io << "  %slots_match#{case_index} = and i1 %result_matches#{case_index}, %error_matches#{case_index}\n"
    io << "  br i1 %slots_match#{case_index}, label %#{continue}, label %#{slots_failure}\n"
    io << "#{slots_failure}:\n  ret i32 #{error_code + 1}\n"
    io << "#{continue}:\n"
  end
end

private def adamas_native_typed_failure_driver : String
  String.build do |io|
    io << "\ndefine i32 @main() {\nentry:\n"
    ADAMAS_NATIVE_TYPED_FAILURE_DRIVER_CASES.each_with_index do |test_case, case_index|
      io << adamas_native_typed_failure_driver_case(
        test_case[0],
        test_case[1],
        test_case[2],
        test_case[3],
        test_case[4],
        test_case[5],
        case_index.to_i32,
      )
    end
    io << "  ret i32 0\n}\n"
  end
end

private def adamas_native_typed_failure_tool_environment(manifest : JSON::Any) : Hash(String, String?)
  sdk = manifest["sdk"]
  {
    "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
    "SDKROOT"       => sdk["path"].as_s,
    "LDFLAGS"       => nil,
    "CPPFLAGS"      => nil,
  }
end

private def adamas_native_typed_failure_run_tool(
  manifest : JSON::Any,
  tool_name : String,
  arguments : Array(String),
) : Nil
  tool = manifest["tools"][tool_name]
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(
    tool["path"].as_s,
    arguments,
    output: stdout,
    error: stderr,
    env: adamas_native_typed_failure_tool_environment(manifest),
  )
  status.success?.should be_true, "#{tool_name} failed: #{stderr.to_s}#{stdout.to_s}"
end

private def adamas_native_typed_failure_link_driver(output : String, mode : String) : String
  manifest = JSON.parse(File.read(ADAMAS_NATIVE_TYPED_FAILURE_MANIFEST))
  ir_path = File.join(output, "module.ll")
  llvm_ir = File.read(ir_path)
  llvm_ir.lines.count { |line| line == "define i32 @main() {" }.should eq(1)
  llvm_ir = llvm_ir.sub("define i32 @main() {", "define internal i32 @adamas_product_main() {")

  function_definitions = llvm_ir.lines.select do |line|
    line.starts_with?("define internal i2 @adamas_project_fn")
  end
  function_symbols = function_definitions.map do |line|
    line.split('@')[1].split('(')[0]
  end
  function_symbols.should eq((0...16).map { |index| "adamas_project_fn#{index}" })
  retag_body = llvm_ir.split("define internal i2 @adamas_project_fn5(", 2).last.split("\n}", 2).first
  retag_body.lines.count(&.includes?("call i2 @adamas_project_fn1(")).should eq(1)
  llvm_ir.should contain("define internal i1 @adamas_project_fn16(i1 %arg0, ptr %result)")
  llvm_ir.should contain("define internal i1 @adamas_project_fn17(ptr %result)")
  llvm_ir.should contain("call i1 @adamas_project_fn16(")
  llvm_ir.should contain("call i1 @adamas_project_fn17(")

  File.write(ir_path, llvm_ir + adamas_native_typed_failure_driver)
  bitcode_path = File.join(output, "module.bc")
  optimized_path = File.join(output, "module.opt.bc")
  object_path = File.join(output, "module.o")
  executable_path = File.join(output, "program")
  adamas_native_typed_failure_run_tool(manifest, "llvm_as", [ir_path, "-o", bitcode_path])
  passes = mode == "release" ? "default<O2>,verify" : "verify"
  adamas_native_typed_failure_run_tool(manifest, "opt", ["-passes=#{passes}", bitcode_path, "-o", optimized_path])
  adamas_native_typed_failure_run_tool(
    manifest,
    "llc",
    ["-mtriple=#{manifest["target"].as_s}", "-filetype=obj", optimized_path, "-o", object_path],
  )

  clang = manifest["tools"]["clang"]["path"].as_s
  link_arguments = manifest["link_arguments"].as_a.map(&.as_s)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(
    clang,
    [object_path, "-o", executable_path] + link_arguments,
    output: stdout,
    error: stderr,
    env: adamas_native_typed_failure_tool_environment(manifest),
  )
  status.success?.should be_true, "clang failed: #{stderr.to_s}#{stdout.to_s}"
  executable_path
end

private def adamas_native_typed_failure_expect_refusal(
  project_root : String,
  label : String,
  source : String,
  native : AdamasV2::NativeSliceCompiler,
  expected_span : String,
  expected_message : String,
) : Nil
  product, output = adamas_native_typed_failure_product(project_root, source, label, native)
  product.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  product.snapshot.parses[product.snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Complete)
  product.compiled?.should be_false
  product.native_result.should_not be_nil
  product.native_result.not_nil!.success?.should be_false
  diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
  diagnostic.message.should eq(expected_message)
  revision = product.snapshot.sources.units[product.snapshot.sources.root].revision
  span = diagnostic.range.as(AdamasV2::SourceSpan)
  span.validate_for!(revision)
  String.new(revision.bytes).byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32).should eq(expected_span)
  File.exists?(output).should be_false
  Dir.glob(File.join(project_root, ".native-output-#{label}.adamas-native-#{Process.pid}-*")).should be_empty
end

describe "native Adamas typed failure outcomes" do
  it "executes tagged outcomes and preserves the inactive payload slot in debug and release" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-typed-failure-native") do |project|
      native = AdamasV2::NativeSliceCompiler.new(ADAMAS_NATIVE_TYPED_FAILURE_MANIFEST)
      {"debug", "release"}.each do |mode|
        product, output = adamas_native_typed_failure_product(
          project,
          ADAMAS_NATIVE_TYPED_FAILURE_SOURCE,
          "outcomes-#{mode}",
          native,
          mode,
        )
        product.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
        product.snapshot.parses[product.snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Complete)
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)

        executable = adamas_native_typed_failure_link_driver(output, mode)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(executable, output: stdout, error: stderr)
        status.success?.should be_true, "#{mode} driver exit #{status.exit_code}: #{stderr.to_s}"
        stdout.to_s.should eq("")
        stderr.to_s.should eq("")
      end
    end
  end

  it "rejects unhandled calls, incompatible channels and invalid propagation or failure payloads" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-typed-failure-refusal") do |project|
      native = AdamasV2::NativeSliceCompiler.new(ADAMAS_NATIVE_TYPED_FAILURE_MANIFEST)
      ADAMAS_NATIVE_TYPED_FAILURE_REFUSALS.each do |label, source, span, message|
        adamas_native_typed_failure_expect_refusal(project, label, source, native, span, message)
      end
    end
  end

  {
    {"program root", "try h(1)", "try h(1)"},
    {"ordinary function", "def caller(x : Int32) : Int32; try h(x); end\ncaller(1)", "try h(x)"},
  }.each do |position, body, span|
    it "diagnoses an infallible try operand in the #{position} independently of unrelated failures" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-try-infallible") do |project|
        native = AdamasV2::NativeSliceCompiler.new(ADAMAS_NATIVE_TYPED_FAILURE_MANIFEST)
        {
          {"unrelated-fails", "def unused() : Int32 fails Int32; 7; end\n"},
          {"no-fails", ""},
        }.each do |label, unrelated|
          source = "def h(x : Int32) : Int32; x; end\n#{unrelated}#{body}\n"
          adamas_native_typed_failure_expect_refusal(project, label, source, native, span, "'try' requires a typed error channel on 'h'")
        end
      end
    end
  end

  it "refuses propagation in the qualified scalar call graph before publication" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-try-qualified-graph") do |project|
      native = AdamasV2::NativeSliceCompiler.new(ADAMAS_NATIVE_TYPED_FAILURE_MANIFEST)
      source = <<-ADM
        def h(x : ::Int32) : ::Int32
          x
        end
        def caller(x : ::Int32) : ::Int32
          try h(x)
        end
        caller(1)
        ADM
      adamas_native_typed_failure_expect_refusal(
        project, "qualified-graph", source, native, "try h(x)",
        "'try' requires an enclosing function with a typed error channel",
      )
    end
  end
end
