require "../support/native_instance_program"
require "../support/native_instance_arc_product"
require "../support/toolchain_manifest"

private def method_contract_source(extra : String = "", body : String = "item = ::Cell.new(value)\n    item.read(1)") : String
  <<-ADM
    class Cell
      def initialize(@value : ::Int32)
      end
      def read(delta : ::Int32) : ::Int32
        @value + delta
      end
      def local(value : ::Int32) : ::Int32 no alloc
        #{body}
      end
      #{extra}
    end

    owner = Cell.new(0)
    puts(owner.local(41))
    puts(owner.local(19))
    ADM
end

private def with_method_contract(&)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("no-alloc-method") do |project|
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "no-alloc-method", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
        max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    yield project, session, AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
  end
end

private def check_method_contract(source : String, refusal : Tuple(String, String, String)? = nil, output = "42\n20\n") : Nil
  with_method_contract do |project, session, environment|
    root = File.join(project, "main.adm")
    File.write(root, source)
    parsed = session.run(root_path: root)
    parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
    {"debug"   => AdamasV2::NativeInstanceOptimizationMode::Direct,
     "release" => AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |mode, optimization|
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, environment,
        instance_optimization: optimization)
      destination = File.join(project, mode)
      result = compiler.compile(parsed, destination, AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
      if refusal
        path, reason, fragment = refusal
        result.success?.should be_false
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.no_alloc_unproven?.should be_true, diagnostic.message
        diagnostic.message.should contain(path)
        diagnostic.message.should contain(reason)
        revision = parsed.sources.units[parsed.sources.root].revision
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(revision)
        String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should contain(fragment)
        File.exists?(destination).should be_false
        Dir.glob(File.join(project, ".#{mode}.adamas-native-*")).should be_empty
      else
        result.success?.should be_true, result.diagnostic.try(&.message)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true, stderr.to_s
        stdout.to_s.should eq(output)
        stderr.to_s.should be_empty
      end
    end
  end
end

describe "no alloc instance methods" do
  it "keeps a private object on the invocation's stack when main and a sibling allocate on the heap" do
    source = method_contract_source(<<-ADM)
      def fresh(value : ::Int32) : ::Cell
        item = ::Cell.new(value)
        item
      end
      ADM
    source += "\nother = owner.fresh(5)\nputs(other.read(1))\n"
    check_method_contract(source, output: "42\n20\n6\n")
  end

  it "refuses an unused promise returning a fresh object" do
    source = method_contract_source(<<-ADM)
      def fresh(value : ::Int32) : ::Cell no alloc
        item = ::Cell.new(value)
        item
      end
      ADM
    check_method_contract(source, {"Cell#fresh", "escapes", "::Cell.new(value)"})
  end
end

private def with_contract_plan(source : String, profile : String? = nil, &)
  with_method_contract do |project, session, _environment|
    root = File.join(project, "main.adm")
    File.write(root, source)
    parsed = session.run(root_path: root)
    parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
    budget = AdamasV2::SpecSupport::NativeInstanceProgram.instance_program_budget
    origins = AdamasV2::ProjectSourceOrigins.seal(parsed, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
    program = AdamasV2::SpecSupport::NativeInstanceProgram.build_from_origins(origins)
    manifest = profile ? AdamasV2::SpecSupport::ArcProduct.arc_manifest(project, profile) : AdamasV2::SpecSupport.toolchain_manifest_path
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(manifest)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

private def contract_function(ir : String, symbol : String) : String
  ir.split("define internal ").find! { |part| part.lines.first?.try(&.includes?("@#{symbol}(")) }.split("\n}", 2).first
end

private def nested_contract_source(count : Int32 = 1) : String
  locals = count.times.map { |i| "item#{i} = ::Cell.new(value)" }.join("\n    ")
  source = method_contract_source(<<-ADM, "part = ::Cell.new(value)\n    part.inner(value)")
    def inner(value : ::Int32) : ::Int32
      #{locals}
      item0.read(1)
    end
    ADM
  source.sub("initialize(@value : ::Int32)\n", "initialize(@value : ::Int32)\n    @link = self\n")
end

describe "per-method object placement" do
  it "proves an unannotated callee, without changing the ABI of a heap caller or sibling" do
    source = nested_contract_source.sub("\nend\n\nowner", <<-ADM)

        def other(value : ::Int32) : ::Int32
          tmp = ::Cell.new(value)
          tmp.inner(value)
        end
      end

      owner
      ADM
    source += "\nputs(owner.other(2))\n"
    check_method_contract(source, output: "42\n20\n3\n")
    with_contract_plan(source) do |plan|
      methods = plan.method_irs.to_h { |ir| {ir.method.name, ir.method} }
      frames = AdamasV2::NativeInstanceOwnership.contract_frames(plan)
      frames[methods["local"]].bytes.should eq(16_u64)
      frames[methods["local"]].peak_bytes.should eq(32_u64)
      frames[methods["inner"]].peak_bytes.should eq(16_u64)
      frames.has_key?(methods["other"]).should be_false
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |mode|
        emitted = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, mode)
        emitted[:requires_collector].should be_true
        ir = emitted[:ir]
        {"local", "inner"}.each do |name|
          body = contract_function(ir, plan.method_symbol(methods[name]))
          body.should contain("alloca i8, i64 16, align 8")
          body.should_not match(/@GC_|@malloc|@calloc|%result_root|@instance_roots/)
        end
        other = contract_function(ir, plan.method_symbol(methods["other"]))
        other.should contain("%result_root")
        other.should contain("@#{plan.runtime_facts.scanned_allocation_symbol}(")
      end
    end
  end

  it "does not reserve dead object storage for fully scalarized contract sites" do
    with_contract_plan(method_contract_source, "bdwgc-8.2.12-virtual-scalar-locals-v1") do |plan|
      local = plan.method_irs.find!(&.method.name.==("local"))
      method = local.method
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode).virtualized?(local).should be_true
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      body = contract_function(ir, plan.method_symbol(method))
      body.should_not match(/alloca i8|@GC_|@malloc|@calloc/)
    end
  end

  it "charges the live call path but excludes main even at the exact byte limit" do
    with_contract_plan(nested_contract_source(255)) do |plan|
      local = plan.method_irs.find!(&.method.name.==("local")).method
      AdamasV2::NativeInstanceOwnership.contract_frames(plan)[local].peak_bytes.should eq(4096_u64)
    end
    check_method_contract(nested_contract_source(256), {"Cell#local -> Cell#inner", "4096 bytes", "::Cell.new(value)"})
    check_method_contract(nested_contract_source(257), {"Cell#local -> Cell#inner", "one invocation", "::Cell.new(value)"})
  end

  it "never publishes an unchecked method even via the direct LLVM entry point" do
    with_contract_plan(nested_contract_source(256)) do |plan|
      expect_raises(AdamasV2::NativeInstanceContractError, /Cell#local -> Cell#inner/) do
        AdamasV2::LLVMNativeInstanceEmitter.emit(plan)
      end
    end
  end

  it "checks the exact allocated class for implicit observers" do
    source = method_contract_source("def finalize(x : ::Int32) : ::Int32\n    @value + x\n  end")
    check_method_contract(source, {"Cell#local", "finalizer", "::Cell.new(value)"})
  end

  it "rejects a store through the borrowed receiver" do
    source = method_contract_source("def store(item : ::Cell, unused : ::Int32) : ::Int32\n    @link = item\n    17\n  end",
      "item = ::Cell.new(value)\n    self.store(item, 0)\n    item.read(1)")
    source = source.sub("initialize(@value : ::Int32)\n", "initialize(@value : ::Int32)\n    @link = self\n")
    check_method_contract(source, {"Cell#local", "local", "self.store"})
  end
end

describe "no alloc proof lifetime" do
  it "keeps snapshots separate when only an unmarked helper grows beyond the bound" do
    with_method_contract do |project, session, environment|
      root = File.join(project, "main.adm")
      File.write(root, nested_contract_source)
      before = session.run(root_path: root)
      File.write(root, nested_contract_source(256))
      after = session.run(root_path: root)
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, environment)
      target = AdamasV2::PinnedCrystalProfileLock::TARGET
      old = compiler.compile(before, File.join(project, "old"), target, "debug")
      old.success?.should be_true, old.diagnostic.try(&.message)
      destination = File.join(project, "new")
      result = compiler.compile(after, destination, target, "debug")
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.no_alloc_unproven?.should be_true, diagnostic.message
      diagnostic.message.should contain("Cell#local -> Cell#inner")
      diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(after.sources.units[after.sources.root].revision)
      File.exists?(destination).should be_false
    end
  end

  it "uses the deepest live path across sibling calls, cycles and field projections" do
    original = File.read(File.join(__DIR__, "fixtures/instance-stack-nested-calls/main.cr"))
    signature = "def deep(value : ::Int32) : ::Int32"
    source = original.sub(signature, "#{signature} no alloc")
    check_method_contract(source, output: "142\n73\n10\n12\n34\n10\n50\n")
    with_contract_plan(source) do |plan|
      deep = plan.method_irs.find!(&.method.name.==("deep")).method
      frames = AdamasV2::NativeInstanceOwnership.contract_frames(plan)
      getter = plan.method_irs.find!(&.method.name.==("next")).method
      frames[getter].peak_bytes.should eq(0_u64)
      frame = frames[deep]
      frame.bytes.should eq(32_u64)
      frame.peak_bytes.should eq(72_u64)
    end
  end

  it "does not skip an unused class promise when a root definition selects scalar lowering" do
    source = method_contract_source + "\ndef root(x : Int32) : Int32 no alloc\n  x\nend\n"
    check_method_contract(source, {"instance method", "outside", "no alloc"})
  end
end

describe "no alloc method diagnostics" do
  it "keeps the callee and its source when lowering refuses a nested call" do
    source = nested_contract_source.sub("item0.read(1)", "item0.unknown(1)")
    check_method_contract(source, {"Cell#local -> Cell#inner", "unsupported local receiver method", "item0.unknown(1)"})
  end

  it "rejects a fresh reference escaping on either arm" do
    source = method_contract_source(<<-ADM)
      def choose(value : ::Int32) : ::Cell no alloc
        first = ::Cell.new(value)
        second = ::Cell.new(2)
        if value > 0
          first
        else
          second
        end
      end
      ADM
    check_method_contract(source, {"Cell#choose", "escapes", "::Cell.new("})
  end
end

describe "nonconstructing method dependencies" do
  it "records each member of a closed reference-tail cycle once" do
    original = File.read(File.join(__DIR__, "fixtures/instance-bridge-recursive-retention/main.cr"))
    signature = "def left(item : ::RecursionPayload, depth : ::Int32) : ::Int32"
    source = original.sub(signature, "#{signature} no alloc")
    check_method_contract(source, output: "37\n72\n")
    with_contract_plan(source) do |plan|
      frames = AdamasV2::NativeInstanceOwnership.contract_frames(plan)
      frames.keys.map(&.name).sort.should eq(["left", "right"])
      frames.values.all? { |frame| frame.peak_bytes == 0 }.should be_true
    end
  end
end
