require "digest/sha256"
require "file_utils"
require "json"
require "spec"
require "../../src/adamas_v2"
require "../support/native_crash_report"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

module AdamasV2
  def self.union_tag_export_ir_for_spec(
    plan : ProjectScalarEmissionPlan, optimization : ScalarOptimizationMode = ScalarOptimizationMode::Direct,
  ) : String
    manifest = SpecSupport.toolchain_manifest_path
    backend = LLVMScalarBackend.new(NativeToolchain.new(manifest), manifest)
    backend.emit_export_ir(plan, plan.export_entry.not_nil!, plan.program.export.not_nil!.name, optimization)
  end
end

private UNION_TAG_BASELINE_FIXTURES = File.join(__DIR__, "fixtures", "union_tag_baseline")
private UNION_TAG_ORACLE_DRIVER     = <<-CRYSTAL
  [42, -7, 0, Int32::MIN].each do |value|
    puts adamas_union_variant(value)
  end
  CRYSTAL
private UNION_TAG_ORACLE_STDOUT = "1\n10\n1\n10\n"
private UNION_TAG_EXTRACT       = / = extractvalue \{ i1, i32 \} (%\w+), 0/

private UNION_TAG_OBJDUMP_SHA256          = "0f76cf7c856435f4d1394ded85fb711cbc058f3a6d013fa93d293bdc041e1c95"
private UNION_TAG_RUNTIME_RELEASE_OPCODES = %w(mov cmn csinc ret)
private UNION_TAG_WIDENED_RELEASE_OPCODES = %w(tbnz mov cmp b.eq mov ret mov ret brk)

private def check_union_tag_export_opcodes(
  result : AdamasV2::ProductCompileResult,
  mode : String,
  *,
  debug_opcodes : Array(String),
  release_opcodes : Array(String),
) : Nil
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  objdump = File.join(File.dirname(manifest["tools"]["llc"]["path"].as_s), "llvm-objdump")
  sha256 = Digest::SHA256.hexdigest(File.read(objdump))
  sha256.should eq(UNION_TAG_OBJDUMP_SHA256),
    "llvm-objdump SHA-256 mismatch at #{objdump}: expected #{UNION_TAG_OBJDUMP_SHA256}, got #{sha256}"

  object_path = result.native_result.not_nil!.export_paths.not_nil![:object_path]
  disassembly = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(
    objdump, ["--disassemble", "--no-show-raw-insn", object_path], output: disassembly, error: error)
  status.success?.should be_true, "#{status}: #{error}"
  opcodes = disassembly.to_s.scan(/^[ \t]*[0-9a-f]+:[ \t]+(\S+)/m).map(&.[1])
  if mode == "debug"
    opcodes.should contain("ret")
    debug_opcodes.each { |opcode| opcodes.should contain(opcode) }
  else
    opcodes.should eq(release_opcodes)
  end
end

private def union_tag_session(project : String) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project, workspace_id: "union-tag-baseline", resolution_root_id: "project",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 2, max_require_edges: 2, max_dependency_depth: 1,
      max_file_bytes: 4_096_i64, max_aggregate_bytes: 8_192_i64,
      parse_budget: AdamasV2::ParseBudget.new,
    ),
    experimental_adamas: true,
  )
end

private def union_tag_recording_manifest(project : String) : String
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  assembler = manifest["tools"]["llvm_as"].as_h
  recorder = File.join(project, "record-llvm-as")
  File.symlink(assembler["path"].as_s, File.join(project, "pinned-llvm-as"))
  File.write(recorder, <<-'SH')
    #!/bin/sh
    case "$1" in
      *.ll) /bin/cp "$1" "${0%/*}/llvm-input.ll" || exit 1 ;;
    esac
    exec "${0%/*}/pinned-llvm-as" "$@"
    SH
  File.chmod(recorder, 0o755)
  assembler["path"] = JSON::Any.new(recorder)
  assembler["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(recorder)))

  manifest_dir = File.join(project, "tools", "native")
  oracle_dir = File.join(project, "tools", "oracle")
  FileUtils.mkdir_p(manifest_dir)
  FileUtils.mkdir_p(oracle_dir)
  File.copy(File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__), File.join(oracle_dir, "oracle-manifest.json"))
  manifest_path = File.join(manifest_dir, "toolchain-manifest.json")
  File.write(manifest_path, manifest.to_json)
  manifest_path
end

private def check_union_tag_baseline(
  label : String,
  *,
  oracle_driver : String = "puts result",
  expected_stdout : String = "11\n",
  optimization : AdamasV2::ScalarOptimizationMode = AdamasV2::ScalarOptimizationMode::Direct,
  record_llvm_input : Bool = false,
  &check : AdamasV2::ProductCompileResult, String, String ->
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("union-tag-#{label}") do |project|
    source = File.read(File.join(UNION_TAG_BASELINE_FIXTURES, "#{label}.adm"))
    main = File.join(project, "main.adm")
    File.write(main, source)
    File.write(File.join(project, "oracle.cr"), "#{source}\n#{oracle_driver}\n")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project, "oracle.cr")
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected_stdout)

    manifest = record_llvm_input ? union_tag_recording_manifest(project) : AdamasV2::SpecSupport.toolchain_manifest_path
    compiler = AdamasV2::ProductCompiler.new(
      session: union_tag_session(project),
      native_compiler: AdamasV2::NativeSliceCompiler.new(manifest, scalar_optimization: optimization),
    )

    {"debug", "release"}.each do |mode|
      output = File.join(project, "out-#{mode}")
      result = compiler.compile(
        root_path: main,
        output_directory: output,
        target: AdamasV2::PinnedCrystalProfileLock::TARGET,
        mode: mode,
      )
      sources = result.snapshot.sources
      sources.units[sources.root].language_profile.experimental_adamas?.should be_true
      Dir.glob(File.join(project, ".out-#{mode}.adamas-native-*")).should be_empty
      yield result, output, mode
    end
  end
end

private def check_union_tag_refusal(result : AdamasV2::ProductCompileResult, output : String) : Nil
  result.compiled?.should be_false
  File.exists?(output).should be_false
end

private def build_union_tag_host(
  result : AdamasV2::ProductCompileResult, output : String, *, overflow : Bool = false,
) : String
  diagnostic = result.native_result.try(&.diagnostic).try(&.message) || result.snapshot.diagnostics.first?.try(&.message)
  result.compiled?.should be_true, diagnostic
  exports = result.native_result.not_nil!.export_paths.not_nil!
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  sdk = manifest["sdk"]
  environment = {
    "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
    "SDKROOT"       => sdk["path"].as_s,
    "LDFLAGS"       => nil,
    "CPPFLAGS"      => nil,
  }
  executable = File.join(output, overflow ? "union-tag-overflow" : "union-tag-host")
  flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-O2", "-fno-lto"]
  flags << "-DTEST_OVERFLOW" if overflow
  link_arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
  arguments = flags + link_arguments + [
    "-I", File.dirname(exports[:header_path]), File.join(UNION_TAG_BASELINE_FIXTURES, "host.c"),
    exports[:object_path], "-o", executable,
  ]
  log = IO::Memory.new
  status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments, env: environment, output: log, error: log)
  status.success?.should be_true, log.to_s
  executable
end

private def check_union_tag_host(executable : String) : Nil
  stderr = IO::Memory.new
  status = Process.run(executable, error: stderr)
  status.success?.should be_true, "#{status}: #{stderr}"
end

private def check_union_tag_overflow(result : AdamasV2::ProductCompileResult, output : String) : Nil
  executable = build_union_tag_host(result, output, overflow: true)
  stderr = IO::Memory.new
  status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, error: stderr)
  status.signal_exit?.should be_true, "#{status}: #{stderr}"
  status.exit_signal?.should eq(Signal::TRAP)
  stderr.to_s.should be_empty
end

private def with_union_tag_program(label : String = "runtime", &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("union-tag-ir") do |project|
    root = File.join(project, "main.adm")
    File.write(root, File.read(File.join(UNION_TAG_BASELINE_FIXTURES, "#{label}.adm")))
    snapshot = union_tag_session(project).run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 512_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 4096_i64,
    )
    origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
    inventory = AdamasV2::ProjectFunctionInventory.build(origins)
    lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
    lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
    yield lowered.program.not_nil!
  end
end

private def copy_union_tag_tree(
  tree : AdamasV2::ScalarTree,
  *,
  replacement : AdamasV2::ScalarNode? = nil,
  allows_local_union : Bool = tree.allows_local_union?,
) : AdamasV2::ScalarTree
  nodes = tree.nodes
  nodes[replacement.ref.index.to_i] = replacement if replacement
  AdamasV2::ScalarTree.new(
    tree.revision, tree.arena_id, tree.root, tree.local_count, nodes, tree.local_types, tree.local_names,
    language_profile: tree.language_profile, export_kind: tree.export_kind, failure_type: tree.failure_type,
    allows_local_union: allows_local_union,
  )
end

private def validate_union_tag_program!(
  program : AdamasV2::ProjectScalarProgram,
  *,
  main = program.main,
  bodies = program.reachable_bodies,
) : Nil
  AdamasV2::ProjectScalarProgramValidator.validate!(
    program.source_origins, program.inventory, program.root_origin, main, program.root_statement_refs,
    bodies, AdamasV2::ScalarCompileBudget.new, export: program.export)
end

private def union_tag_baseline_text(snapshot : AdamasV2::ParsedSourceSnapshot, span : AdamasV2::SourceSpan) : String
  sources = snapshot.sources
  revision = sources.units[sources.root].revision
  span.validate_for!(revision)
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def check_union_cast_refusal(
  predicate : String,
  code : AdamasV2::NativeDiagnosticCode,
  *,
  message : String,
  highlighted : String,
  setup : String = "",
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("union-cast-refusal") do |project|
    root = File.join(project, "main.adm")
    output = File.join(project, "out")
    source = <<-ADAMAS
      fun adamas_union_variant(value : Int32) : Int32
        #{setup}
        if #{predicate}
          1
        else
          10
        end
      end
      ADAMAS
    File.write(root, source)

    result = AdamasV2::ProductCompiler.new(
      session: union_tag_session(project),
      native_compiler: AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path),
    ).compile(root_path: root, output_directory: output, target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: "debug")

    result.snapshot.readiness.ready_for_semantic_phase?.should be_true, result.snapshot.diagnostics.first?.try(&.message)
    check_union_tag_refusal(result, output)
    issue = result.native_result.not_nil!.diagnostic.not_nil!
    issue.code.should eq(code)
    issue.message.should eq(message)
    span = issue.range.as(AdamasV2::SourceSpan)
    highlighted_start = source.byte_index(predicate).not_nil! + predicate.byte_index(highlighted).not_nil!
    span.start_byte.should eq(highlighted_start)
    union_tag_baseline_text(result.snapshot, span).should eq(highlighted)
  end
end

describe "tagged union test baseline" do
  it "pins exact cast outcomes and refuses exact tests outside a native scalar C library" do
    check_union_tag_baseline("exact") do |result, output|
      check_union_tag_refusal(result, output)
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      issue = result.native_result.not_nil!.diagnostic.not_nil!
      issue.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      union_tag_baseline_text(result.snapshot, issue.range.as(AdamasV2::SourceSpan)).should eq("value.as(Int32 | Bool).is_a?(Int32)")
    end
  end

  it "keeps cast receivers outside the Crystal parser profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("union-cast-crystal") do |project|
      root = File.join(project, "main.cr")
      source = File.read(File.join(UNION_TAG_BASELINE_FIXTURES, "exact.adm"))
      File.write(root, source)
      snapshot = union_tag_session(project).run(root_path: root)
      unit = snapshot.sources.units[snapshot.sources.root]
      unit.language_profile.experimental_adamas?.should be_false
      snapshot.parses[snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Unsupported)
      issue = snapshot.diagnostics.first
      issue.code.should eq(AdamasV2::CompileDiagnosticCode::ParseFailure)
      issue.message.should contain("IsAPredicate receiver or type is outside the measured syntax shape")
      union_tag_baseline_text(snapshot, issue.range.as(AdamasV2::SourceSpan)).should eq("value.as(Int32 | Bool).is_a?(Int32)")
    end
  end

  {
    {"Int32 | UInt8", "value", "Int32"},
    {"Bool | Bool", "false", "Bool"},
    {"::Int32 | Bool", "value", "Int32"},
  }.each do |target, operand, tested_type|
    it "rejects #{target} as the target of a private union cast" do
      check_union_cast_refusal(
        "#{operand}.as(#{target}).is_a?(#{tested_type})",
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
        message: "native union cast target must be Int32 | Bool",
        highlighted: target,
      )
    end
  end

  {
    {"tagged", "tagged = value.as(Int32 | Bool)"},
    {"value.as(Int32 | Bool)", ""},
  }.each do |operand, setup|
    it "rejects #{operand} as an already widened union cast operand" do
      check_union_cast_refusal(
        "#{operand}.as(Int32 | Bool).is_a?(Int32)",
        AdamasV2::NativeDiagnosticCode::InvalidType,
        message: "native union cast operand must be Int32 or Bool",
        highlighted: operand,
        setup: setup,
      )
    end
  end

  it "pins both merged tag outcomes and the native union signature boundary" do
    check_union_tag_baseline("merged") do |result, output|
      check_union_tag_refusal(result, output)
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      native = result.native_result.not_nil!
      native.executable_path.should be_nil
      issue = native.diagnostic.not_nil!
      issue.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      issue.message.should contain("supported scalar signature")
      union_tag_baseline_text(result.snapshot, issue.range.as(AdamasV2::SourceSpan)).should start_with(
        "def choose_variant(value : Int32, integer : Bool) : Int32 | Bool\n"
      )
    end
  end

  {"runtime", "unless", "nested", "helper"}.each do |label|
    it "matches Crystal for both variants in the #{label} union fixture" do
      check_union_tag_baseline(label, oracle_driver: UNION_TAG_ORACLE_DRIVER, expected_stdout: UNION_TAG_ORACLE_STDOUT) do |result, output, mode|
        check_union_tag_host(build_union_tag_host(result, output))
        if label == "runtime"
          check_union_tag_export_opcodes(result, mode, debug_opcodes: %w(strb), release_opcodes: UNION_TAG_RUNTIME_RELEASE_OPCODES)
        end
      end
    end
  end

  {"checked", "widened"}.each do |label|
    it "evaluates the selected checked payload before testing its tag in #{label}" do
      overflow_driver = <<-CRYSTAL
        begin
          puts adamas_union_variant(Int32::MAX)
        rescue OverflowError
          puts "OverflowError"
        end
        CRYSTAL
      check_union_tag_baseline(
        label, oracle_driver: "#{UNION_TAG_ORACLE_DRIVER}\n#{overflow_driver}",
        expected_stdout: "#{UNION_TAG_ORACLE_STDOUT}OverflowError\n",
      ) do |result, output, mode|
        check_union_tag_host(build_union_tag_host(result, output))
        if label == "widened"
          check_union_tag_export_opcodes(result, mode, debug_opcodes: %w(bl brk), release_opcodes: UNION_TAG_WIDENED_RELEASE_OPCODES)
        end
        check_union_tag_overflow(result, output)
      end
    end
  end

  it "rejects forged payloads and spans on union wrap and tag test nodes" do
    with_union_tag_program do |program|
      tree = program.resolve(program.export.not_nil!.reference).tree
      wrap = tree.nodes.find!(&.kind.union_wrap?)
      predicate = tree.nodes.find!(&.kind.union_test?)
      expanded_wrap = AdamasV2::SourceSpan.new(tree.revision, wrap.span.start_byte - 1, wrap.span.end_byte)
      receiver_span = tree.resolve(predicate.children.first).span

      {
        {wrap, expanded_wrap, "private union wrap requires one Int32 or Bool operand at the start of its span"},
        {predicate, receiver_span, "private union test requires one union receiver followed by its type test"},
      }.each do |node, span, message|
        misplaced = AdamasV2::ScalarNode.new(node.ref, node.kind, span, nil, nil, nil, node.children)
        with_payload = AdamasV2::ScalarNode.new(node.ref, node.kind, node.span, 1, nil, nil, node.children)
        {misplaced, with_payload}.each do |replacement|
          expect_raises(ArgumentError, message) { copy_union_tag_tree(tree, replacement: replacement) }
        end
      end
    end
  end

  it "seals the exact union producer to the authored cast span" do
    with_union_tag_program("widened") do |program|
      export = program.export.not_nil!
      body = program.resolve(export.reference)
      tree = body.tree
      tests = tree.nodes.select(&.kind.union_is_int32?)
      tests.size.should eq(2)

      first_wrap, second_wrap = tests.map { |test| tree.resolve(test.children.first) }
      first_wrap.kind.union_wrap?.should be_true
      second_wrap.kind.union_wrap?.should be_true
      operand = tree.resolve(first_wrap.children.first)
      operand.kind.function_call?.should be_true
      tree.resolve(second_wrap.children.first).kind.bool?.should be_true

      shortened = AdamasV2::SourceSpan.new(tree.revision, first_wrap.span.start_byte, first_wrap.span.end_byte - 1)
      replacement = AdamasV2::ScalarNode.new(
        first_wrap.ref, first_wrap.kind, shortened, nil, nil, nil, first_wrap.children,
      )
      forged = copy_union_tag_tree(tree, replacement: replacement)
      bodies = program.reachable_bodies
      bodies[export.reference] = AdamasV2::ProjectScalarFunctionBody.issue(
        body.candidate, body.origin, body.source_body_ref, forged, body.parameters,
      )
      expect_raises(ArgumentError, "export intrinsic has no exact source form") do
        validate_union_tag_program!(program, bodies: bodies)
      end
    end
  end

  it "distinguishes direct and merged tag producers before LLVM O2" do
    with_union_tag_program("widened") do |program|
      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      helper = plan.callable_entries.find! { |entry| entry.reference != program.export.not_nil!.reference }
      ir = AdamasV2.union_tag_export_ir_for_spec(plan)
      receivers = ir.scan(UNION_TAG_EXTRACT).map(&.[1])
      receivers.size.should eq(2)
      receivers.each { |receiver| ir.should contain("#{receiver} = insertvalue { i1, i32 }") }
      ir.should contain("define i32 @adamas_union_variant(i32 %arg0)")
      ir.should contain("define internal i32 @.#{helper.symbol}(i32 %arg0)")
      ir.lines.count(&.includes?(" = call i32 @.#{helper.symbol}(")).should eq(1)
      ir.should_not contain("%callout")
      ir.should_not contain("%result")
      ir.should_not contain("call.overflow")
      ir.should match(/^overflow\.\d+:\n  call void @llvm\.trap\(\)\n  unreachable$/m)
    end

    with_union_tag_program("runtime") do |program|
      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      ir = AdamasV2.union_tag_export_ir_for_spec(plan)
      receivers = ir.scan(UNION_TAG_EXTRACT).map(&.[1])
      receivers.size.should eq(1)
      ir.should contain("#{receivers.first} = load { i1, i32 }")
    end
  end

  it "folds only exact tag comparisons before LLVM and keeps the receiver evaluation" do
    with_union_tag_program("widened") do |program|
      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      direct = AdamasV2.union_tag_export_ir_for_spec(plan)
      AdamasV2.union_tag_export_ir_for_spec(plan, AdamasV2::ScalarOptimizationMode::EmptySchedule).should eq(direct)

      folded = AdamasV2.union_tag_export_ir_for_spec(plan, AdamasV2::ScalarOptimizationMode::FoldExactUnionTags)
      folded.scan(UNION_TAG_EXTRACT).size.should eq(0)
      folded.lines.count(&.includes?(" = insertvalue { i1, i32 }")).should eq(4)
      folded.lines.count(&.matches?(/ = call i32 @\.adamas_project_fn\d+\(/)).should eq(1)
      folded.should contain("br i1 true,")
      folded.should contain("br i1 false,")
      folded.should match(/^overflow\.\d+:\n  call void @llvm\.trap\(\)\n  unreachable$/m)
    end

    with_union_tag_program("widened_helper") do |program|
      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      direct = AdamasV2.union_tag_export_ir_for_spec(plan)
      direct.scan(UNION_TAG_EXTRACT).size.should eq(1)
      folded = AdamasV2.union_tag_export_ir_for_spec(plan, AdamasV2::ScalarOptimizationMode::FoldExactUnionTags)
      folded.should contain("target datalayout")
      folded.scan(UNION_TAG_EXTRACT).should be_empty
      folded.should contain("ret i1 true")
    end

    {"runtime", "checked", "helper"}.each do |label|
      with_union_tag_program(label) do |program|
        plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
        direct = AdamasV2.union_tag_export_ir_for_spec(plan)
        direct.scan(UNION_TAG_EXTRACT).size.should eq(1)
        AdamasV2.union_tag_export_ir_for_spec(plan, AdamasV2::ScalarOptimizationMode::FoldExactUnionTags).should eq(direct)
      end
    end
  end

  it "publishes the folded export with the same checked behavior and release object" do
    headers = {} of String => String
    objects = {} of String => String
    llvm_inputs = {} of String => String
    AdamasV2::ScalarOptimizationMode.values.each do |optimization|
      check_union_tag_baseline(
        "widened", oracle_driver: UNION_TAG_ORACLE_DRIVER, expected_stdout: UNION_TAG_ORACLE_STDOUT,
        optimization: optimization, record_llvm_input: true,
      ) do |result, output, mode|
        result.compiled?.should be_true, result.native_result.try(&.diagnostic).try(&.message)
        paths = result.native_result.not_nil!.export_paths.not_nil!
        header = File.read(paths[:header_path])
        object = Digest::SHA256.hexdigest(File.read(paths[:object_path]))
        capture = File.join(File.dirname(output), "llvm-input.ll")
        ir = File.read(capture)
        File.delete(capture)
        case optimization
        when .direct?
          ir.scan(UNION_TAG_EXTRACT).size.should eq(2)
          llvm_inputs[mode] = ir
          headers[mode] = header
          objects[mode] = object
        when .empty_schedule?
          ir.should eq(llvm_inputs[mode])
          header.should eq(headers[mode])
          object.should eq(objects[mode]), "empty schedule changed the #{mode} object"
        when .fold_exact_union_tags?
          ir.scan(UNION_TAG_EXTRACT).should be_empty, "the pilot did not reach the #{mode} assembler input"
          header.should eq(headers[mode])
          if mode == "release"
            object.should eq(objects[mode]), "the pilot changed the pinned release object"
          end
          check_union_tag_host(build_union_tag_host(result, output))
          check_union_tag_overflow(result, output)
        end
      end
    end
  end

  it "rejects a private union scope attached to the project main tree" do
    with_union_tag_program do |program|
      main = copy_union_tag_tree(program.main, allows_local_union: true)
      expect_raises(ArgumentError, "project main cannot own a private scalar union scope") do
        validate_union_tag_program!(program, main: main)
      end
    end
  end

  it "rejects a structurally valid tag test that differs from its source is_a?" do
    with_union_tag_program do |program|
      export = program.export.not_nil!
      body = program.resolve(export.reference)
      predicate = body.tree.nodes.find! { |node| node.kind == AdamasV2::ScalarNodeKind::UnionIsInt32 }
      replacement = AdamasV2::ScalarNode.new(
        predicate.ref, AdamasV2::ScalarNodeKind::UnionIsBool, predicate.span, nil, nil, nil, predicate.children,
      )
      tree = copy_union_tag_tree(body.tree, replacement: replacement)
      bodies = program.reachable_bodies
      bodies[export.reference] = AdamasV2::ProjectScalarFunctionBody.issue(
        body.candidate, body.origin, body.source_body_ref, tree, body.parameters,
      )
      expect_raises(ArgumentError, "export intrinsic kind differs from its source form") do
        validate_union_tag_program!(program, bodies: bodies)
      end
    end
  end
end
