require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private ADAMAS_GENERIC_SCALAR_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET
private ADAMAS_GENERIC_SCALAR_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path

private ADAMAS_GENERIC_SCALAR_SOURCE = <<-ADAMAS
  def identity(value: type T) -> T
    value
  end

  def choose(flag: type Flag, value: type Value) -> Value
    value
  end

  if identity(true)
    identity(choose(true, 7_i32))
  else
    identity(choose(false, 0_i32))
  end
  ADAMAS

private ADAMAS_GENERIC_SCALAR_CRYSTAL_CONTROL = <<-CRYSTAL
  def identity(value : T) : T forall T
    value
  end

  def choose(flag : Flag, value : Value) : Value forall Flag, Value
    value
  end

  if identity(true)
    identity(choose(true, 7_i32))
  else
    identity(choose(false, 0_i32))
  end
  CRYSTAL

private def adamas_generic_scalar_session(project_root : String, experimental_adamas : Bool) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: "adamas-generic-scalar-spec",
      resolution_root_id: "adamas-generic-scalar-project",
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

private def adamas_generic_scalar_index_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 4,
    max_nodes: 512_i64,
    max_require_edges: 4_i64,
    max_events: 64_i64,
    max_unit_depth: 1,
    max_ast_depth: 64,
    max_total_source_bytes: 32_768_i64,
  )
end

private def adamas_generic_scalar_normalized_formals(
  snapshot : AdamasV2::ParsedSourceSnapshot,
  name : String,
) : Tuple(Array(Int32), Array(Int32))
  sealed = AdamasV2::ProjectSourceOrigins.seal(snapshot, adamas_generic_scalar_index_budget)
  origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
  bridge_result = AdamasV2::ProjectHirNativeSourceBridge.capture(origins, adamas_generic_scalar_index_budget)
  bridge = bridge_result.as(AdamasV2::ProjectHirNativeSourceBridge)
  inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(bridge.hir_snapshot)
  event = inventory.events.find { |candidate| candidate.name == name }.not_nil!
  shape = AdamasV2::ProjectHirFormalShape.from_callable_type_formals(event, bridge.hir_snapshot).not_nil!
  shape.forall_variables.each do |variable|
    variable.declaration_ref.should eq(event.source_ref)
  end
  {shape.forall_variables.map(&.position), shape.parameter_positions}
end

private def adamas_generic_scalar_expect_no_publication(
  result : AdamasV2::ProductCompileResult,
  output : String,
) : Nil
  result.compiled?.should be_false
  if native = result.native_result
    native.success?.should be_false
    native.executable_path.should be_nil
    native.diagnostic.should_not be_nil
  else
    result.snapshot.readiness.not_ready?.should be_true
    result.snapshot.diagnostic_count.should be > 0
  end
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

private def adamas_generic_scalar_expect_composite_refusal(
  project : String,
  label : String,
  source : String,
  expected_formals : Array(Tuple(String, Array(String))),
  call_name : String,
) : Nil
  root = File.join(project, "main.adm")
  output = File.join(project, "native-output")
  File.write(root, source)

  product = AdamasV2::ProductCompiler.new(
    session: adamas_generic_scalar_session(project, true),
    native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
  ).compile(
    root_path: root,
    output_directory: output,
    target: ADAMAS_GENERIC_SCALAR_TARGET,
    mode: "debug",
  )
  product.snapshot.readiness.ready_for_semantic_phase?.should be_true,
    product.snapshot.diagnostics.first?.try(&.message)

  sealed = AdamasV2::ProjectSourceOrigins.seal(product.snapshot, adamas_generic_scalar_index_budget)
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed), label
  origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
  bridge_result = AdamasV2::ProjectHirNativeSourceBridge.capture(origins, adamas_generic_scalar_index_budget)
  bridge_result.should be_a(AdamasV2::ProjectHirNativeSourceBridge), label
  bridge = bridge_result.as(AdamasV2::ProjectHirNativeSourceBridge)
  inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(bridge.hir_snapshot)

  expected_formals.each do |name, expected_names|
    event = inventory.events.find { |candidate| candidate.name == name }.not_nil!
    event.generic_callable?.should be_true, "#{label}: #{name} must be inventoried as generic"
    names = event.callable_type_formal_refs.map do |formal|
      bridge.hir_snapshot.resolve(formal).name.not_nil!
    end
    names.should eq(expected_names), "#{label}: #{name} formal order"
  end

  call = inventory.call_sites.find { |candidate| candidate.name == call_name }.not_nil!
  call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect), label
  call.enclosing_callable.should be_nil, label

  macro_admission = AdamasV2::ProjectNativeMacroCallAdmission.capture_project(
    origins,
    adamas_generic_scalar_index_budget,
    ADAMAS_GENERIC_SCALAR_TARGET,
  )
  macro_admission.refusal_for_project_effects.should be_nil, label
  graph = AdamasV2::ProjectNativeCallGraphBuilder.build(
    origins,
    adamas_generic_scalar_index_budget,
    macro_call_admission: macro_admission,
  )
  graph.should_not be_a(AdamasV2::ProjectNativeCallGraphReady), label

  product.native_result.should_not be_nil, label
  adamas_generic_scalar_expect_no_publication(product, output)
end

private def with_adamas_composition(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-composition") do |project|
    root = File.join(project, "main.adm")
    output = File.join(project, "native-output")
    File.write(root, source)
    compiler = AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST)
    product = AdamasV2::ProductCompiler.new(
      session: adamas_generic_scalar_session(project, true),
      native_compiler: compiler,
    ).compile(root_path: root, output_directory: output, target: ADAMAS_GENERIC_SCALAR_TARGET, mode: "debug")
    product.snapshot.readiness.ready_for_semantic_phase?.should be_true, product.snapshot.diagnostics.first?.try(&.message)
    yield product, output, compiler
  end
end

describe "G4a rigid generic composition" do
  it "forwards the same rigid parameter and keeps a failing unused scalar body visible" do
    source = <<-ADAMAS
      def same(a : type T, b : T) -> T; b; end
      def relay(x : type U) -> U; same(x, x); end
      def entry(x : type X) -> X; x; end
      entry(relay(7_i32))
      ADAMAS
    with_adamas_composition(source) do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    end
    bad = source.sub("same(x, x)", "same(x, 1_i32)").sub("entry(relay(7_i32))", "entry(7_i32)")
    with_adamas_composition(bad) do |product, output, _|
      adamas_generic_scalar_expect_no_publication(product, output)
      error = product.native_result.not_nil!.diagnostic.not_nil!
      error.message.should eq("relay: same.T requires relay.U, got Int32")
      error.range.as(AdamasV2::SourceSpan).start_byte.should eq(bad.byte_index("1_i32"))
    end
  end

  {
    "an Array"   => "def first(x : Array of type T) -> T; true; end",
    "a callback" => "def first(f : type X -> type Y, x : X) -> Y; f(x); end",
  }.each do |label, signature|
    it "reports an uncalled generic with #{label} outside the selected scalar profile" do
      source = "#{signature}\ndef id(x : type T) -> T; x; end\nid(7_i32)\n"
      with_adamas_composition(source) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        error = product.native_result.not_nil!.diagnostic.not_nil!
        error.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        error.message.should contain("first")
        error.message.should contain("scalar generic")
        error.range.as(AdamasV2::SourceSpan).start_byte.should be < signature.bytesize
      end
    end
  end

  it "checks cycles in uncalled declarations and allows a shared leaf reached by two paths" do
    source = <<-ADAMAS
      def outer(x : type T) -> T; same(left(x), right(x)); end
      def left(x : type T) -> T; leaf(x); end
      def right(x : type T) -> T; leaf(x); end
      def leaf(x : type T) -> T; x; end
      def same(a : type T, b : T) -> T; a; end
      same(7_i32, 7_i32)
      ADAMAS
    with_adamas_composition(source) do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    end
    bad = source.sub("T; x; end", "T; outer(x); end")
    with_adamas_composition(bad) do |product, output, _|
      adamas_generic_scalar_expect_no_publication(product, output)
      error = product.native_result.not_nil!.diagnostic.not_nil!
      error.message.should contain("recursive")
      error.range.as(AdamasV2::SourceSpan).start_byte.should eq(bad.byte_index("outer(x)"))
    end
  end

  it "agrees with scalar lowering on literal type and range inside a generic call" do
    source = <<-ADAMAS
      def pick(a : type T, b : type U) -> U; b; end
      def relay(x : type T) -> T; pick(0, pick(0x1_i32, x)); end
      relay(7_i32)
      ADAMAS
    with_adamas_composition(source) do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    end
    {"7_u64", "1_i64", "2147483648"}.each do |literal|
      bad = source.sub("0x1_i32", literal)
      with_adamas_composition(bad) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        error = product.native_result.not_nil!.diagnostic.not_nil!
        error.message.should contain("Int32 or Bool")
        error.range.as(AdamasV2::SourceSpan).start_byte.should eq(bad.byte_index(literal))
      end
    end
  end

  it "bounds reached generic bodies without rejecting the last legal depth" do
    {64, 65}.each do |depth|
      source = String.build do |text|
        depth.times do |i|
          value = i + 1 == depth ? "x" : "chain#{i + 1}(x)"
          text << "def chain#{i}(x : type T) -> T; #{value}; end
"
        end
        text << "chain0(37_i32)
"
      end
      with_adamas_composition(source) do |product, output, _|
        if depth == 64
          product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        else
          adamas_generic_scalar_expect_no_publication(product, output)
          product.native_result.not_nil!.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
        end
      end
    end
  end

  it "preserves the existing forall profile inside an Adamas unit" do
    with_adamas_composition(ADAMAS_GENERIC_SCALAR_CRYSTAL_CONTROL) do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    end
  end

  it "projects reordered rigid arguments by owner and ordinal" do
    source = <<-ADAMAS
      def last(a : type T, b : type U) -> U; b; end
      def relay(x : type T, y : type U) -> T; last(y, x); end
      if relay(true, 1_i32)
        relay(73_i32, false)
      else
        0_i32
      end
      ADAMAS
    with_adamas_composition(source) do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    end
  end

  it "checks macro admission on the nested call before lowering the selected body" do
    source = <<-ADAMAS
      def record(x : type T) -> T; x; end
      def relay(x : type T) -> T; record(x); end
      relay(7_i32)
      ADAMAS
    with_adamas_composition(source) do |product, output, _|
      adamas_generic_scalar_expect_no_publication(product, output)
      error = product.native_result.not_nil!.diagnostic.not_nil!
      error.message.should contain(AdamasV2::ProjectNativeMacroCallAdmission::REFUSAL_MACRO_SELECTED)
    end
  end

  it "checks nested calls once per declaration and executes both specializations of one inner site" do
    source = <<-ADAMAS
      def same(a : type T, b : T) -> T
        a
      end
      def pick(a : type T, b : type U) -> U
        b
      end
      def relay(x : type T) -> T
        return same(pick(true, x), pick(1_i32, x))
      end
      if relay(true)
        relay(73_i32)
      else
        relay(0_i32)
      end
      ADAMAS
    with_adamas_composition(source) do |product, output, compiler|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      sealed = AdamasV2::ProjectSourceOrigins.seal(product.snapshot, adamas_generic_scalar_index_budget)
      origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
      admission = AdamasV2::ProjectNativeMacroCallAdmission.capture_project(origins, adamas_generic_scalar_index_budget, ADAMAS_GENERIC_SCALAR_TARGET)
      graph = AdamasV2::ProjectNativeCallGraphBuilder.build(origins, adamas_generic_scalar_index_budget, macro_call_admission: admission)
      program = graph.as(AdamasV2::ProjectNativeCallGraphReady).program
      families = program.callables.group_by { |entry| program.bridge.hir_snapshot.resolve(entry.declaration).name }
      families["relay"].size.should eq(2)
      families["same"].size.should eq(2)
      families["pick"].size.should eq(4)
      validation = AdamasV2::ProjectNativeCallGraphSourceValidator::GenericCalls.new(program.bridge)
      families["relay"].each do |caller|
        calls = caller.body.nodes.select(&.kind.function_call?)
        calls.size.should eq(3)
        validation.check!(caller)
        expect_raises(ArgumentError, /symbolic declaration/) do
          validation.check_target!(calls.first.function_syntax_ref.not_nil!, families["same"].first.declaration)
        end
        calls.each do |call|
          callee = program.callables.find { |item| item.reference == call.call_target.not_nil!.reference }.not_nil!
          callee.result_type.should eq(caller.result_type)
          callee.parameter_types.last.should eq(caller.result_type)
        end
      end
      harness = compiler.compile(product.snapshot, output + "-harness", ADAMAS_GENERIC_SCALAR_TARGET, "debug", true)
      harness.success?.should be_true, harness.diagnostic.try(&.message)
      stdout = IO::Memory.new
      Process.run(harness.executable_path.not_nil!, [] of String, output: stdout).success?.should be_true
      stdout.to_s.should eq("VALUE 73\n")
    end
  end

  {
    "same(x, 1_i32)"     => "1_i32",
    "same(x, 1)"         => "1",
    "same(1, x)"         => "1",
    "same(1_i32, x)"     => "x",
    "same(x, y)"         => "y",
    "same(x, id(y))"     => "id(y)",
    "same(x, id(1_i32))" => "id(1_i32)",
  }.each do |expression, conflict|
    it "locates the rigid conflict in #{expression} even with only Int32 consumers" do
      source = <<-ADAMAS
        # café
        def same(a : type T, b : T) -> T; a; end
        def id(x : type T) -> T; x; end
        def relay(x : type U, y : type V) -> U
          #{expression}
        end
        relay(1_i32, 2_i32)
        ADAMAS
      with_adamas_composition(source) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        error = product.native_result.not_nil!.diagnostic.not_nil!
        error.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
        error.message.should contain("same")
        error.message.should contain("relay")
        span = error.range.as(AdamasV2::SourceSpan)
        start = source.byte_index(expression).not_nil! + expression.rindex(conflict).not_nil!
        span.start_byte.should eq(start)
        span.end_byte.should eq(start + conflict.bytesize)
      end
    end
  end

  {
    "a projected wrong formal"      => {"def id(x : type T) -> T; x; end", "id(y)", "result"},
    "a projected literal"           => {"def id(x : type T) -> T; x; end", "id(1_i32)", "result"},
    "an invalid callee"             => {"def id(x : type T) -> T; 1_i32; end", "id(x)", "result"},
    "a hidden concrete requirement" => {"def id(x : ::Int32) : ::Int32; x; end", "id(x)", "generic"},
    "a competing candidate"         => {"def id(x : type T) -> T; x; end\ndef id(x : ::Int32) : ::Int32; x; end", "id(x)", "candidate"},
    "a direct cycle"                => {"", "relay(x, y)", "recurs"},
    "an indirect cycle"             => {"def id(x : type T) -> T; relay(x, x); end", "id(x)", "recurs"},
  }.each do |label, (helper, expression, message)|
    it "refuses #{label} without publishing an executable" do
      source = "#{helper}\ndef relay(x : type T, y : type U) -> T; #{expression}; end\nrelay(1_i32, 2_i32)\n"
      with_adamas_composition(source) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        product.native_result.not_nil!.diagnostic.not_nil!.message.should contain(message)
      end
    end
  end
end

describe "Adamas generic scalar product graph" do
  it "normalizes declaration-owned binders, specializes both primitives, and reuses graph targets" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-product") do |project|
      adamas_root = File.join(project, "main.adm")
      crystal_root = File.join(project, "control.cr")
      File.write(adamas_root, ADAMAS_GENERIC_SCALAR_SOURCE)
      File.write(crystal_root, ADAMAS_GENERIC_SCALAR_CRYSTAL_CONTROL)

      product = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: adamas_root,
        output_directory: File.join(project, "native-output"),
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )
      product.snapshot.readiness.ready_for_semantic_phase?.should be_true, product.snapshot.diagnostics.first?.try(&.message)
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)

      crystal_snapshot = adamas_generic_scalar_session(project, true).run(root_path: crystal_root)
      crystal_snapshot.readiness.ready_for_semantic_phase?.should be_true, crystal_snapshot.diagnostics.first?.try(&.message)
      crystal_snapshot.sources.units[crystal_snapshot.sources.root].language_profile.crystal?.should be_true
      adamas_generic_scalar_normalized_formals(product.snapshot, "identity").should eq(
        adamas_generic_scalar_normalized_formals(crystal_snapshot, "identity")
      )
      adamas_generic_scalar_normalized_formals(product.snapshot, "identity").should eq({[0], [0]})
      adamas_generic_scalar_normalized_formals(product.snapshot, "choose").should eq(
        adamas_generic_scalar_normalized_formals(crystal_snapshot, "choose")
      )
      adamas_generic_scalar_normalized_formals(product.snapshot, "choose").should eq({[0, 1], [0, 1]})

      origins = AdamasV2::ProjectSourceOrigins.seal(product.snapshot, adamas_generic_scalar_index_budget)
        .as(AdamasV2::ProjectSourceOriginsSealed).origins
      origin = origins.root_origin
      origin.captured.language_profile.experimental_adamas?.should be_true
      origin.parsed.language_profile.experimental_adamas?.should be_true
      origin.tree.language_profile.experimental_adamas?.should be_true
      origin.captured.canonical_absolute_path.should eq(File.realpath(adamas_root))
      origin.parsed.revision.same?(origin.revision).should be_true
      origin.tree.revision.same?(origin.revision).should be_true

      macro_admission = AdamasV2::ProjectNativeMacroCallAdmission.capture_project(
        origins,
        adamas_generic_scalar_index_budget,
        ADAMAS_GENERIC_SCALAR_TARGET,
      )
      macro_admission.refusal_for_project_effects.should be_nil
      graph = AdamasV2::ProjectNativeCallGraphBuilder.build(
        origins,
        adamas_generic_scalar_index_budget,
        macro_call_admission: macro_admission,
      )
      graph.should be_a(AdamasV2::ProjectNativeCallGraphReady),
        graph.as?(AdamasV2::ProjectNativeCallGraphRefused).try(&.diagnostic.message)
      program = graph.as(AdamasV2::ProjectNativeCallGraphReady).program
      program.main.revision.same?(origin.revision).should be_true
      callables = program.callables
      callables.size.should eq(3)
      callables.map(&.parameter_types).sort_by { |types| types.map(&.to_s).join(",") }.should eq([
        [AdamasV2::ScalarValueType::Bool],
        [AdamasV2::ScalarValueType::Int32],
        [AdamasV2::ScalarValueType::Bool, AdamasV2::ScalarValueType::Int32],
      ].sort_by { |types| types.map(&.to_s).join(",") })
      callables.each do |callable|
        callable.origin.same?(origin).should be_true
        callable.declaration.source_ref.unit_key.should eq(origin.unit_key)
        callable.definition_ref.source_ref.should eq(callable.declaration.source_ref)
        callable.body_ref.source_ref.unit_key.should eq(origin.unit_key)
        callable.body.revision.same?(origin.revision).should be_true
      end

      calls = program.main.nodes.select(&.kind.function_call?)
      calls.size.should eq(5)
      calls.each do |call|
        syntax = origin.tree.resolve(call.function_syntax_ref.not_nil!)
        syntax.kind.call?.should be_true
      end
      identity_calls = calls.select do |call|
        origin.tree.resolve(call.function_syntax_ref.not_nil!).name == "identity"
      end.sort_by(&.span.start_byte)
      choose_calls = calls.select do |call|
        origin.tree.resolve(call.function_syntax_ref.not_nil!).name == "choose"
      end.sort_by(&.span.start_byte)
      identity_calls.size.should eq(3)
      choose_calls.size.should eq(2)
      identity_calls.map(&.call_result_type).should eq([
        AdamasV2::ScalarValueType::Bool,
        AdamasV2::ScalarValueType::Int32,
        AdamasV2::ScalarValueType::Int32,
      ])
      identity_calls[1].call_target.should eq(identity_calls[2].call_target)
      identity_calls[0].call_target.should_not eq(identity_calls[1].call_target)
      choose_calls[0].call_target.should eq(choose_calls[1].call_target)
      identity_calls[1].call_target.not_nil!.reference.should eq(
        callables.find { |callable| callable.parameter_types == [AdamasV2::ScalarValueType::Int32] }.not_nil!.reference
      )
      choose_calls.first.call_target.not_nil!.reference.should eq(
        callables.find do |callable|
          callable.parameter_types == [AdamasV2::ScalarValueType::Bool, AdamasV2::ScalarValueType::Int32]
        end.not_nil!.reference
      )

      executable = product.native_result.not_nil!.executable_path.not_nil!
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(executable, [] of String, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("")
      stderr.to_s.should eq("")

      harness_output = File.join(project, "native-harness-output")
      harness_result = AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST).compile(
        product.snapshot,
        harness_output,
        ADAMAS_GENERIC_SCALAR_TARGET,
        "debug",
        true,
      )
      harness_result.success?.should be_true, harness_result.diagnostic.try(&.message)
      harness_stdout = IO::Memory.new
      harness_stderr = IO::Memory.new
      Process.run(
        harness_result.executable_path.not_nil!,
        [] of String,
        output: harness_stdout,
        error: harness_stderr,
      ).success?.should be_true
      harness_stdout.to_s.should eq("VALUE 7\n")
      harness_stderr.to_s.should eq("")
    end
  end

  it "locates the unsupported UInt64 argument independently of the program result" do
    ["", "1_i32\n"].each do |tail|
      source = "# café\ndef id(value : type T) -> T; value; end\nid(7_u64)\n#{tail}"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-uint64") do |project|
        root = File.join(project, "main.adm")
        output = File.join(project, "native-output")
        File.write(root, source)
        result = AdamasV2::ProductCompiler.new(
          session: adamas_generic_scalar_session(project, true),
          native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
        ).compile(
          root_path: root,
          output_directory: output,
          target: ADAMAS_GENERIC_SCALAR_TARGET,
          mode: "debug",
        )

        adamas_generic_scalar_expect_no_publication(result, output)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
        diagnostic.message.should eq("UInt64 is outside the native call graph. This position supports Int32 and Bool")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        span.start_byte.should eq(source.byte_index("7_u64").not_nil!.to_i64)
        span.end_byte.should eq(span.start_byte + "7_u64".bytesize)
      end
    end
  end

  it "refuses a repeated type-variable mismatch without publishing native output" do
    source = <<-ADAMAS
      def same(left: type T, right: T) -> T
        left
      end

      same(1_i32, true)
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-mismatch") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "native-output")
      File.write(root, source)
      result = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: output,
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )

      result.snapshot.readiness.ready_for_semantic_phase?.should be_true, result.snapshot.diagnostics.first?.try(&.message)
      adamas_generic_scalar_expect_no_publication(result, output)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    end
  end

  it "refuses a body result from a different binder even when both substitutions are Int32" do
    source = <<-ADAMAS
      def wrong(left: type T, right: type U) -> T
        right
      end

      wrong(1_i32, 2_i32)
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-cross-binder") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "native-output")
      File.write(root, source)
      result = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: output,
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )

      adamas_generic_scalar_expect_no_publication(result, output)
      if native = result.native_result
        diagnostic = native.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
        diagnostic.range.should be_a(AdamasV2::SourceSpan)
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        body_start = source.rindex("right").not_nil!.to_i64
        span.start_byte.should eq(body_start)
        span.end_byte.should eq(body_start + "right".bytesize)
      else
        result.snapshot.diagnostic_count.should be > 0
      end
    end
  end

  it "refuses a concrete body result for a generic result binder" do
    source = <<-ADAMAS
      def constant(value: type T) -> T
        1_i32
      end

      constant(7_i32)
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-literal-result") do |project|
      root = File.join(project, "main.adm")
      File.write(root, source)
      product = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: File.join(project, "native-output"),
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )
      product.snapshot.readiness.ready_for_semantic_phase?.should be_true,
        product.snapshot.diagnostics.first?.try(&.message)
      output = File.join(project, "native-output")
      adamas_generic_scalar_expect_no_publication(product, output)
      diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    end
  end

  it "refuses a duplicate binder declaration without publishing native output" do
    source = <<-ADAMAS
      def duplicate(left: type T, right: type T) -> T
        left
      end

      duplicate(1_i32, 2_i32)
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-malformed") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "native-output")
      File.write(root, source)
      result = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: output,
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )

      adamas_generic_scalar_expect_no_publication(result, output)
      if native = result.native_result
        native.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      else
        result.snapshot.diagnostics.first.not_nil!.message.should contain("T")
      end
    end
  end

  entry_hint = "To select the graph through a concrete root function, write ::Int32 for each parameter and ::Int32 or ::Bool for the result, as in 'def answer(x : ::Int32) : ::Int32'"
  mixed_hint = "type '::Int32' is outside concrete scalar lowering. #{entry_hint}. For calls without generics, concrete lowering uses unqualified types"
  {
    "reached generic call in a concrete executable" => {
      "def answer() : Int32; id(7_i32); end\nanswer()",
      "id(7_i32)",
      "generic call 'id' requires native call-graph lowering. #{entry_hint}",
    },
    "unused generic declaration in a concrete executable" => {
      "def answer() : Int32; 7_i32; end\nanswer()",
      "id",
      "generic definition 'id' requires native call-graph lowering. #{entry_hint}",
    },
    "qualified result in a mixed signature" => {
      "def answer(value : Int32) : ::Int32; id(value); end\nanswer(7_i32)",
      "::Int32",
      mixed_hint,
    },
    "qualified parameter in a mixed signature" => {
      "def answer(value : ::Int32) : Int32; id(value); end\nanswer(7_i32)",
      "::Int32",
      mixed_hint,
    },
    "reached concrete helper without qualified types" => {
      "def inner(value : Int32) : Int32; id(value); end\ndef outer() : ::Int32; inner(7_i32); end\nouter()",
      "inner(7_i32)",
      "native graph call 'inner' has a signature outside the concrete graph profile. Parameters require builtin ::Int32 and results require builtin ::Int32 or ::Bool",
    },
    "generic helper with a shadowed builtin" => {
      "struct Int32; end\nid(7_i32)",
      "id(7_i32)",
      "native graph call 'id' requires unshadowed builtin Int32 and Bool types",
    },
  }.each do |label, (body, fragment, message)|
    it "locates and explains the refusal for #{label}" do
      source = "# café\ndef id(value : type T) -> T; value; end\n#{body}\n"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-signature-diagnostic") do |project|
        root = File.join(project, "main.adm")
        output = File.join(project, "native-output")
        File.write(root, source)
        result = AdamasV2::ProductCompiler.new(
          session: adamas_generic_scalar_session(project, true),
          native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
        ).compile(
          root_path: root,
          output_directory: output,
          target: ADAMAS_GENERIC_SCALAR_TARGET,
          mode: "debug",
        )

        adamas_generic_scalar_expect_no_publication(result, output)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq(message)
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        span.start_byte.should eq(source.byte_index(fragment).not_nil!.to_i64)
        span.end_byte.should eq(span.start_byte + fragment.bytesize)
      end
    end
  end

  it "compiles the parameterized graph entrypoint suggested by mixed-signature diagnostics" do
    source = <<-ADAMAS
      def id(value : type T) -> T
        value
      end

      def answer(x : ::Int32) : ::Int32
        id(x)
      end

      answer(7_i32)
      ADAMAS
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-signature-guidance") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "native-output")
      File.write(root, source)
      result = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: output,
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )

      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      result.compiled?.should be_true, result.native_result.try(&.diagnostic).try(&.message)
    end
  end

  {
    "the concrete root" => {
      "def answer : ::Int32; 1_i32; end\n",
      "answer", "\n",
    },
    "a root with a generic callee" => {
      "def id(value : type T) -> T; value; end\ndef answer : ::Int32; id(1_i32); end\n",
      "answer", "\n",
    },
    "a root condition with a Bool callee" => {
      "def ready : ::Bool; true; end\nif ",
      "ready", "; 1_i32; else; 0_i32; end\n",
    },
    "a reached graph body" => {
      "def inner : ::Int32; 1_i32; end\ndef outer : ::Int32; ",
      "inner", "; end\nouter()\n",
    },
  }.each do |label, (before, name, after)|
    it "suggests parentheses at a bare scalar call in #{label}" do
      prefix = "# café\n" + before
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-graph-implicit-call") do |project|
        root = File.join(project, "main.adm")
        output = File.join(project, "native-output")
        File.write(root, prefix + name + after)
        native_compiler = AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST)
        result = AdamasV2::ProductCompiler.new(
          session: adamas_generic_scalar_session(project, true),
          native_compiler: native_compiler,
        ).compile(
          root_path: root,
          output_directory: output,
          target: ADAMAS_GENERIC_SCALAR_TARGET,
          mode: "debug",
        )

        adamas_generic_scalar_expect_no_publication(result, output)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
        diagnostic.message.should eq("unresolved implicit call #{name}. Write '#{name}()' for a scalar function call")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
        span.start_byte.should eq(prefix.bytesize)
        span.end_byte.should eq(prefix.bytesize + name.bytesize)

        File.write(root, prefix + name + "()" + after)
        repaired = AdamasV2::ProductCompiler.new(
          session: adamas_generic_scalar_session(project, true),
          native_compiler: native_compiler,
        ).compile(
          root_path: root,
          output_directory: output,
          target: ADAMAS_GENERIC_SCALAR_TARGET,
          mode: "debug",
        )
        repaired.compiled?.should be_true, repaired.native_result.try(&.diagnostic).try(&.message)
      end
    end
  end

  {
    "answer + other"  => "answer",
    "other + answer"  => "other",
    "answer if ready" => "answer",
    "typo + answer"   => "answer",
    "answer\nother"   => "answer",
  }.each do |expression, name|
    it "suggests parentheses at the first eligible name in #{expression.inspect}" do
      prefix = "# café\ndef answer : ::Int32; 1_i32; end\ndef other : ::Int32; 2_i32; end\ndef ready : ::Bool; true; end\n"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-graph-implicit-call-order") do |project|
        root = File.join(project, "main.adm")
        output = File.join(project, "native-output")
        File.write(root, prefix + expression + "\n")
        result = AdamasV2::ProductCompiler.new(
          session: adamas_generic_scalar_session(project, true),
          native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
        ).compile(
          root_path: root,
          output_directory: output,
          target: ADAMAS_GENERIC_SCALAR_TARGET,
          mode: "debug",
        )

        adamas_generic_scalar_expect_no_publication(result, output)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
        diagnostic.message.should eq("unresolved implicit call #{name}. Write '#{name}()' for a scalar function call")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        start_byte = prefix.bytesize + expression.byte_index(name).not_nil!
        span.start_byte.should eq(start_byte)
        span.end_byte.should eq(start_byte + name.bytesize)
      end
    end
  end

  {
    "an unknown name in a graph body" => "def outer : ::Int32; missing; end\nouter()\n",
    "a function with a parameter"     => "def inner(x : ::Int32) : ::Int32; x; end\ndef outer : ::Int32; inner; end\nouter()\n",
    "an ambiguous function family"    => "def answer : ::Int32; 1_i32; end\ndef answer(x : ::Int32) : ::Int32; x; end\nanswer\n",
    "a shadowed scalar result type"   => "struct Int32; end\ndef answer : ::Int32; 1_i32; end\nanswer\n",
  }.each do |label, source|
    it "omits a parentheses hint for #{label}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-graph-implicit-call") do |project|
        root = File.join(project, "main.adm")
        output = File.join(project, "native-output")
        File.write(root, source)
        result = AdamasV2::ProductCompiler.new(
          session: adamas_generic_scalar_session(project, true),
          native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
        ).compile(
          root_path: root,
          output_directory: output,
          target: ADAMAS_GENERIC_SCALAR_TARGET,
          mode: "debug",
        )

        adamas_generic_scalar_expect_no_publication(result, output)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.message.should_not contain("for a scalar function call")
      end
    end
  end

  it "locates a concrete graph parameter that uses Bool" do
    source = <<-ADAMAS
      def check(value : ::Bool) : ::Int32
        7
      end

      def outer() : ::Int32
        check(true)
      end

      outer()
      ADAMAS
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-graph-concrete-bool-parameter") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "native-output")
      File.write(root, source)
      result = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: output,
        target: ADAMAS_GENERIC_SCALAR_TARGET,
        mode: "debug",
      )

      adamas_generic_scalar_expect_no_publication(result, output)
      diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      diagnostic.message.should eq("concrete graph callable parameters require ::Int32")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.snapshot.sources.units[result.snapshot.sources.root].revision)
      span.start_byte.should eq(source.byte_index("::Bool").not_nil!.to_i64)
      span.end_byte.should eq(span.start_byte + "::Bool".bytesize)
    end
  end

  it "keeps nested Array binders inventoried while refusing a reachable scalar call" do
    source = <<-ADAMAS
      def first(items: Array of type Item) -> Item
        items[0]
      end

      def mixed(items: Array of type Item, other: Array(Item)) -> Item
        items[0]
      end

      def transform(items: Array of type Item, fn: Item -> type Result) -> Result
        fn(items[0])
      end

      mixed(1_i32, 2_i32)
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-composite-array") do |project|
      adamas_generic_scalar_expect_composite_refusal(
        project,
        "nested-array",
        source,
        [
          {"first", ["Item"]},
          {"mixed", ["Item"]},
          {"transform", ["Item", "Result"]},
        ],
        "mixed",
      )
    end
  end

  it "keeps callback binders inventoried in order while refusing a reachable scalar call" do
    source = <<-ADAMAS
      def transform(fn: type Item -> type Result, value: Item) -> Result
        fn(value)
      end

      transform(1_i32, 2_i32)
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-generic-scalar-callback") do |project|
      adamas_generic_scalar_expect_composite_refusal(
        project,
        "callback",
        source,
        [{"transform", ["Item", "Result"]}],
        "transform",
      )
    end
  end
end

describe "G4b direct generic diagnostics" do
  {
    "same([], [])"        => {"[]", "cannot infer", false},
    "same(300, 1_u8)"     => {"300", "outside UInt8", false},
    "same(1_u8, 300)"     => {"300", "outside UInt8", false},
    "same(1, true)"       => {"1", "Bool", false},
    "same(true, 1)"       => {"1", "Bool", false},
    "same([300], [1_u8])" => {"300", "outside UInt8", false},
    "same([], [1])"       => {"same([], [1])", "Array(Int32)", true},
    "same([1], [])"       => {"same([1], [])", "Array(Int32)", true},
    "same(1, 1_u8)"       => {"same(1, 1_u8)", "UInt8", true},
  }.each do |call, test|
    it "distinguishes contextual errors from native limitations in #{call}" do
      prefix = "# café\ndef same(a : type T, b : T) -> T; a; end\n"
      with_adamas_composition(prefix + call + "\n") do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        error = product.native_result.not_nil!.diagnostic.not_nil!
        fragment, message, unsupported = test
        error.message.should contain(message)
        error.code.should eq(unsupported ? AdamasV2::NativeDiagnosticCode::UnsupportedSyntax : AdamasV2::NativeDiagnosticCode::InvalidType)
        start = prefix.bytesize + call.byte_index(fragment).not_nil!
        span = error.range.as(AdamasV2::SourceSpan)
        span.start_byte.should eq(start)
        span.end_byte.should eq(start + fragment.bytesize)
      end
    end
  end
end

describe "G4c direct generic diagnostics" do
  {
    "apply(1, ->(v) { v > 0 })"         => {"->(v) { v > 0 }", "Int32 -> Bool", true},
    "apply(true, ->(v) { v + 1 })"      => {"v", "requires Int32", false},
    "apply(1_i32, ->(v : UInt8) { v })" => {"v : UInt8", "must equal Int32", false},
    "apply(300, ->(v : UInt8) { v })"   => {"300", "outside UInt8", false},
  }.each do |call, test|
    it "refuses publication with the contextual reason in #{call}" do
      prefix = "# café\ndef apply(x : type T, fn : T -> type R) -> R; fn.call(x); end\n"
      with_adamas_composition(prefix + call + "\n") do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        error = product.native_result.not_nil!.diagnostic.not_nil!
        fragment, message, unsupported = test
        error.message.should contain(message)
        error.code.should eq(unsupported ? AdamasV2::NativeDiagnosticCode::UnsupportedSyntax : AdamasV2::NativeDiagnosticCode::InvalidType)
        start = prefix.bytesize + call.rpartition(fragment).first.bytesize
        span = error.range.as(AdamasV2::SourceSpan)
        span.start_byte.should eq(start)
        span.end_byte.should eq(start + fragment.bytesize)
      end
    end
  end
end

describe "G4d named constraints at the native boundary" do
  source = <<-ADAMAS
    # café
    abstract class Comparable
      abstract def pick(other : self) : self
    end
    class Meter < Comparable
      def pick(other : Meter) : Meter
        other
      end
    end
    def choose(a : type T, b : T) -> T
      where T is Comparable
      a.pick(b)
    end
    7_i32
    ADAMAS

  it "refuses a second module supplying an implementation even beside a scalar entry point" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-foreign-conformance") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "out")
      File.write(root, "import \"./addon\"\n" + source)
      File.write(File.join(project, "addon.adm"), "class Meter < Comparable\n  def pick(other : Meter) : Meter\n    other\n  end\nend\n")
      result = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(root_path: root, output_directory: output, target: ADAMAS_GENERIC_SCALAR_TARGET, mode: "debug")
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true, result.snapshot.diagnostics.first?.try(&.message)
      result.snapshot.sources.units.size.should eq(2)
      adamas_generic_scalar_expect_no_publication(result, output)
      result.native_result.not_nil!.diagnostic.not_nil!.message.should contain("closed root")
    end
  end

  {
    "checked declaration"       => {source, "where T is Comparable", "no native lowering", true},
    "unused undeclared member"  => {source.sub("a.pick(b)", "a.extra(b)"), "a.extra(b)", "not available", false},
    "unused invalid owner"      => {source.sub("other : Meter", "other : Bool"), "def pick(other : Bool) : Meter\n    other\n  end", "implementation", false},
    "missing contract"          => {source.sub("is Comparable", "is Missing"), "Missing", "public root contract", false},
    "constrained scalar demand" => {source.sub("7_i32", "choose(7_i32, 7_i32)"), "7_i32", "no owner-declared conformance", false},
  }.each do |label, test|
    it "refuses publication and locates the #{label}" do
      input, fragment, message, unsupported = test
      with_adamas_composition(input) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        error = product.native_result.not_nil!.diagnostic.not_nil!
        error.message.should contain(message)
        error.code.should eq(unsupported ? AdamasV2::NativeDiagnosticCode::UnsupportedSyntax : AdamasV2::NativeDiagnosticCode::InvalidType)
        span = error.range.as(AdamasV2::SourceSpan)
        span.start_byte.should eq(input.byte_index(fragment))
        span.end_byte.should eq(span.start_byte + fragment.bytesize)
      end
    end
  end
end

describe "G5 private scalar inference" do
  it "executes independently demanded Int32 and Bool instances including a final return" do
    ["value", "return value"].each do |body|
      source = <<-ADAMAS
        private def identity(value)
          #{body}
        end
        if identity(true)
          identity(73_i32)
        else
          identity(0_i32)
        end
        ADAMAS
      with_adamas_composition(source) do |product, output, compiler|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        harness = compiler.compile(product.snapshot, output + "-harness", ADAMAS_GENERIC_SCALAR_TARGET, "debug", true)
        harness.success?.should be_true, harness.diagnostic.try(&.message)
        stdout = IO::Memory.new
        Process.run(harness.executable_path.not_nil!, [] of String, output: stdout).success?.should be_true
        stdout.to_s.should eq("VALUE 73\n")
      end
    end
  end

  it "checks the body without a caller and points at the declaration before publication" do
    with_adamas_composition("private def identity(x)\n  x\nend\n7_i32\n") do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    end
    ["x + x", "identity(x)", "true", "x.missing()"].each do |body|
      ["7_i32", "identity(7_i32)"].each do |use|
        source = "private def identity(x)\n  #{body}\nend\n#{use}\n"
        with_adamas_composition(source) do |product, output, _|
          adamas_generic_scalar_expect_no_publication(product, output)
          diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
          diagnostic.message.should contain("explicit type annotations")
          diagnostic.range.as(AdamasV2::SourceSpan).start_byte.should eq(source.byte_index(body, source.byte_index('\n').not_nil!))
        end
      end
    end
  end
end

describe "G5 private graph boundaries" do
  it "reuses one symbolic edge for Bool and Int32 without confusing the demands" do
    source = <<-ADAMAS
      private def identity(x)
        x
      end
      def relay(v : type U) -> U; identity(v); end
      if relay(false)
        relay(0_i32)
      else
        relay(83_i32)
      end
      ADAMAS
    with_adamas_composition(source) do |product, output, compiler|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      harness = compiler.compile(product.snapshot, output + "-harness", ADAMAS_GENERIC_SCALAR_TARGET, "debug", true)
      harness.success?.should be_true, harness.diagnostic.try(&.message)
      stdout = IO::Memory.new
      Process.run(harness.executable_path.not_nil!, [] of String, output: stdout).success?.should be_true
      stdout.to_s.should eq("VALUE 83\n")
    end
  end

  it "keeps the literal diagnostics and refuses unsupported representations" do
    {"[]" => "cannot infer", "1_u8" => "inferred UInt8", "[true]" => "inferred Array(Bool)",
     "3_000_000_000" => "outside Int32"}.each do |argument, message|
      with_adamas_composition("private def identity(x)\n  x\nend\nidentity(#{argument})\n") do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.message.should contain(message)
      end
    end
  end

  it "refuses ambiguous families, mutual recursion, bad arity and builtin shadowing" do
    head = "private def identity(x)\n  x\nend\n"
    [head + head + "identity(1_i32)\n",
     head + "def identity(x : Int32) : Int32\n  x\nend\nidentity(1_i32)\n",
     head + "identity(1_i32, 2_i32)\n", head + "class Bool\nend\nidentity(7_i32)\n",
     "private def identity(x)\n  other(x)\nend\nprivate def other(v)\n  identity(v)\nend\n7_i32\n"].each do |source|
      with_adamas_composition(source) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
      end
    end
  end
end

describe "G5 private visibility and effect boundaries" do
  it "does not expose an imported private declaration to the matcher, batch or native compiler" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-private-import") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "out")
      File.write(root, "import \"./dep\"\nidentity(7_i32)\n")
      File.write(File.join(project, "dep.adm"), "private def identity(x)\n  x\nend\n")
      product = AdamasV2::ProductCompiler.new(
        session: adamas_generic_scalar_session(project, true),
        native_compiler: AdamasV2::NativeSliceCompiler.new(ADAMAS_GENERIC_SCALAR_MANIFEST),
      ).compile(root_path: root, output_directory: output, target: ADAMAS_GENERIC_SCALAR_TARGET, mode: "debug")
      product.snapshot.readiness.ready_for_semantic_phase?.should be_true, product.snapshot.diagnostics.first?.try(&.message)
      product.snapshot.sources.units.size.should eq(2)
      adamas_generic_scalar_expect_no_publication(product, output)
      sources = AdamasV2::ProjectHirSourceSnapshot.capture(product.snapshot, adamas_generic_scalar_index_budget).as(AdamasV2::ProjectHirSourceSnapshot)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(sources)
      template = AdamasV2::ProjectCallableCandidateCatalog.from_index(index).templates.find! { |t| t.event.name == "identity" }
      site = index.inventory.call_sites.find! { |s| s.name == "identity" }
      template.event.source_ref.unit_key.should_not eq(site.call.source_ref.unit_key)
      index.private_signature(template.event).should be_nil
      match = AdamasV2::ProjectHirTypeUnifier.match_local_formals(index, site, template, [] of AdamasV2::ProjectHirArgumentTypeFact, sources)
      match.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      batch = AdamasV2::ProjectCallableBatchSession.new(index)
      batch.select(site, [AdamasV2::ProjectCallableScalarType::Int32]).should_not be_a(AdamasV2::ProjectCallableLookupFound)
    end
  end

  it "cannot silently grant a no alloc or no raise proof to a caller" do
    ["no alloc", "no raise"].each do |effect|
      source = "private def identity(x)\n  x\nend\ndef consume() : Int32 #{effect}\n  identity(7_i32)\nend\nconsume()\n"
      with_adamas_composition(source) do |product, output, _|
        adamas_generic_scalar_expect_no_publication(product, output)
        product.native_result.not_nil!.diagnostic.not_nil!.message.should contain("effect contracts")
      end
    end
  end
end

describe "G5 private call identity" do
  it "preserves macro admission on the private call" do
    with_adamas_composition("private def record(x)\n  x\nend\nrecord(7_i32)\n") do |product, output, _|
      adamas_generic_scalar_expect_no_publication(product, output)
      product.native_result.not_nil!.diagnostic.not_nil!.message.should contain(AdamasV2::ProjectNativeMacroCallAdmission::REFUSAL_MACRO_SELECTED)
    end
  end

  it "separates two forwarders with the same parameter name and reuses both specializations" do
    source = <<-ADAMAS
      private def first(value)
        value
      end
      private def second(value)
        return value
      end
      if first(second(true))
        second(first(7_i32))
      else
        first(second(0_i32))
      end
      ADAMAS
    with_adamas_composition(source) do |product, _, _|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      sealed = AdamasV2::ProjectSourceOrigins.seal(product.snapshot, adamas_generic_scalar_index_budget)
      origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
      admission = AdamasV2::ProjectNativeMacroCallAdmission.capture_project(origins, adamas_generic_scalar_index_budget, ADAMAS_GENERIC_SCALAR_TARGET)
      graph = AdamasV2::ProjectNativeCallGraphBuilder.build(origins, adamas_generic_scalar_index_budget, macro_call_admission: admission)
      program = graph.as(AdamasV2::ProjectNativeCallGraphReady).program
      families = program.callables.group_by(&.declaration.source_ref)
      families.size.should eq(2)
      families.each_value do |entries|
        entries.map(&.result_type.to_s).sort.should eq(["Bool", "Int32"])
        entries.each { |entry| entry.parameter_types.should eq([entry.result_type]) }
      end
    end
  end
end
