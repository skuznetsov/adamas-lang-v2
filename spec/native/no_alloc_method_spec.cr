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
  it "follows calls on self" do
    check_method_contract(<<-ADM, output: "56\n35\n")
      class Cell
        def initialize(@value : ::Int32)
        end
        def add(delta : ::Int32) : ::Int32
          @value += delta
        end
        def twice(delta : ::Int32) : ::Int32 no alloc
          add(delta) + self.add(delta)
        end
      end

      owner = Cell.new(10)
      puts(owner.twice(12))
      puts(owner.twice(-11))
      ADM
  end

  it "follows calls on the object in a field" do
    check_method_contract(<<-ADM, output: "56\n35\n")
      class Cell
        def initialize(@value : ::Int32)
        end
        def add(delta : ::Int32) : ::Int32
          @value += delta
        end
      end

      class Holder
        def initialize(@cell : ::Cell)
        end
        def twice(delta : ::Int32) : ::Int32 no alloc
          @cell.add(delta) + @cell.add(delta)
        end
      end

      cell = Cell.new(10)
      owner = Holder.new(cell)
      puts(owner.twice(12))
      puts(owner.twice(-11))
      ADM
  end

  it "follows recursive calls" do
    check_method_contract(<<-ADM, output: "209\n6\n")
      class Cell
        def initialize(@value : ::Int32)
        end
        def down(count : ::Int32) : ::Int32 no alloc
          @value += count
          count > 0 ? up(count - 1) + 1 : @value
        end
        def up(count : ::Int32) : ::Int32
          count > 0 ? down(count - 1) + 100 : -count
        end
      end

      owner = Cell.new(1)
      puts(owner.down(4))
      puts(owner.down(-1))
      ADM
  end

  it "follows calls that return a Bool" do
    check_method_contract(<<-ADM, output: "56\n-1\n")
      class Cell
        def initialize(@value : ::Int32)
        end
        def raise?(delta : ::Int32) : ::Bool no alloc
          return false if delta < 0
          @value += delta
          true
        end
      end

      class Holder
        def initialize(@cell : ::Cell)
        end
        def twice(delta : ::Int32) : ::Int32 no alloc
          @cell.raise?(delta) && @cell.raise?(delta) ? delta + 44 : -1
        end
      end

      cell = Cell.new(10)
      owner = Holder.new(cell)
      puts(owner.twice(12))
      puts(owner.twice(-11))
      ADM
  end

  it "follows calls that pass a Bool" do
    check_method_contract(<<-ADM, output: "22\n8\n-301\n")
      class Cell
        def initialize(@value : ::Int32)
        end
        def move(delta : ::Int32, back : ::Bool) : ::Int32 no alloc
          back = !back if delta > 100
          @value += back ? -delta : delta
        end
      end

      class Holder
        def initialize(@cell : ::Cell)
        end
        def twice(back : ::Bool, delta : ::Int32) : ::Int32 no alloc
          @cell.move(delta, back) + @cell.move(delta, delta < 0 || back)
        end
      end

      cell = Cell.new(5)
      owner = Holder.new(cell)
      puts(owner.twice(false, 4))
      puts(owner.twice(true, 6))
      puts(owner.twice(false, 101))
      ADM
  end

  it "follows assignments to a Bool field" do
    check_method_contract(<<-ADM, output: "7\n9\n-14\n14\n")
      class Cell
        def initialize(@back : ::Bool, @value : ::Int32)
        end
        def turn(limit : ::Int32) : ::Bool no alloc
          @back = !@back && @value > limit
        end
        def move(delta : ::Int32) : ::Int32 no alloc
          @value += delta
          turn(10) ? -@value : @value
        end
      end

      class Holder
        def initialize(@cell : ::Cell, @first : ::Bool)
        end
        def push(delta : ::Int32) : ::Int32 no alloc
          return @cell.move(delta) unless @first
          @first = false
          delta
        end
      end

      cell = Cell.new(false, 5)
      owner = Holder.new(cell, true)
      puts(owner.push(7))
      puts(owner.push(4))
      puts(owner.push(5))
      puts(owner.push(0))
      ADM
  end

  it "assigns fields in a program whose classes have only Int32 and Bool ones" do
    source = <<-ADM
      class Gate
        def initialize(@open : ::Bool, @count : ::Int32)
        end
        def toggle(limit : ::Int32) : ::Bool no alloc
          @open = !@open && @count < limit
        end
        def pass(weight : ::Int32) : ::Int32 no alloc
          @count += weight if toggle(40)
          @open ? @count : -@count
        end
        def read(delta : ::Int32) : ::Int32
          @count + delta
        end
        def fresh(weight : ::Int32) : ::Int32
          own = ::Gate.new(true, weight)
          own.read(1)
        end
      end

      gate = Gate.new(false, 5)
      puts(gate.pass(7))
      puts(gate.pass(9))
      puts(gate.fresh(4))
      ADM
    check_method_contract(source, output: "12\n-12\n5\n")
    hidden = source.sub("+= weight if", "+= fresh(weight) if")
    check_method_contract(hidden, {"Gate#pass", "cannot call one that creates objects", "fresh(weight)"})
    # A method that only main calls counts, also through another method.
    called = source.sub("toggle(limit : ::Int32) : ::Bool no alloc", "toggle(limit : ::Int32) : ::Bool")
      .sub("pass(weight : ::Int32) : ::Int32 no alloc", "pass(weight : ::Int32) : ::Int32")
      .sub("read(delta : ::Int32) : ::Int32", "read(delta : ::Int32) : ::Int32 no alloc")
    check_method_contract(called, output: "12\n-12\n5\n")
    # A root function or a wider field selects the scalar compiler, which
    # assigns no field.
    function = "def twice(x : Int32) : Int32\n  x + x\nend\n\ngate ="
    {source.sub("gate =", function), source.sub("@count : ::Int32", "@count : ::UInt64").sub(", 5)", ", 5_u64)")}.each do |other|
      check_method_contract(other, {"Gate#toggle", "nonlocal assignment targets", "@open"})
    end
  end

  it "follows operators between Bool values" do
    check_method_contract(<<-ADM, output: "-5\n14\n-14\n28\ntrue\ntrue\nfalse\n")
      class Gate
        def initialize(@open : ::Bool, @count : ::Int32)
        end
        def mix(limit : ::Int32, flag : ::Bool) : ::Bool no alloc
          @open ^= flag == (@count < limit)
          flag ||= @open
        end
        def pass(weight : ::Int32) : ::Int32 no alloc
          if last = mix(10, weight > 8) & (@open | (weight > 3))
            @count += weight
          end
          last ? @count : -@count
        end
      end

      gate = Gate.new(false, 5)
      puts(gate.pass(3))
      puts(gate.pass(9))
      puts(gate.pass(2))
      puts(gate.pass(14))
      puts(gate.mix(1, true))
      puts(gate.mix(1, false))
      puts(gate.mix(1, false))
      ADM
  end

  it "keeps the scalar compiler for a program that reaches no field assignment" do
    source = <<-ADM
      class Gate
        def initialize(@open : Bool, @count : Int32)
        end
        def close(limit : Int32) : Int32
          @open = false
          limit
        end
        def close_twice(limit : Int32) : Int32
          close(close(limit))
        end
        def read(delta : Int32) : Int32 no alloc
          @count + delta
        end
      end

      gate = Gate.new(false, 5)
      puts(gate.read(7))
      ADM
    check_method_contract(source, output: "12\n")
    # The instance compiler takes only absolute type names, the scalar one
    # assigns no field. So each program passes in one of them.
    reached = source.gsub(": ", ": ::").sub("gate.read(7)", "gate.close_twice(7)")
    check_method_contract(reached, output: "7\n")
  end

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

  it "checks mixed promises even when the root function is unused" do
    source = method_contract_source + "\ndef root(x : Int32) : Int32 no alloc\n  x\nend\n"
    check_method_contract(source)
    check_method_contract(source.sub("  x\nend", "  missing(x)\nend"), {"root", "missing", "missing(x)"})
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

private def mixed_contract_source(body = "add(@value, delta)", helper = "x + y") : String
  <<-ADM
    class Cell
      def initialize(@value : ::Int32)
      end
      def bump(delta : ::Int32) : ::Int32 no alloc
        #{body}
      end
    end
    def add(x : Int32, y : Int32) : Int32
      #{helper}
    end
    def run(x : Int32) : Int32 no alloc
      item = Cell.new(x)
      item.bump(1)
    end
    puts(run(41))
    puts(run(19))
    ADM
end

describe "mixed no alloc call paths" do
  it "executes a function, an instance method and another function in order" do
    check_method_contract(mixed_contract_source)
    check_method_contract(mixed_contract_source.sub(" no alloc", ""))
    check_method_contract(mixed_contract_source.sub("Int32 no alloc\n  item", "Int32\n  item"))
  end

  it "keeps the method and unmarked helper in a rejected path" do
    source = mixed_contract_source(helper: "Array(Int32).new")
    check_method_contract(source, {"Cell#bump -> add", "new", "Array(Int32).new"})
  end

  it "refuses a broken unused method even if main calls only a function" do
    source = mixed_contract_source("missing(delta)").sub("item = Cell.new(x)\n  item.bump(1)", "x + 1")
    check_method_contract(source, {"Cell#bump", "missing", "missing(delta)"})
  end

  it "does not let recursion hide live object storage" do
    check_method_contract(mixed_contract_source("run(delta)"), {"Cell#bump", "recursive", "run(delta)"})
  end
end

private def typed_mixed_source : String
  <<-ADM
    class Reading
      def initialize(@enabled : Bool, @small : UInt32, @wide : UInt64, @value : Int32)
      end
      def choose(delta : Int32) : Int32 no alloc
        if @enabled && valid(@small, @wide)
          @value + delta
        else
          0
        end
      end
    end
    def valid(small : UInt32, wide : UInt64) : Bool
      small == 4294967295_u32 && wide == 18446744073709551615_u64
    end
    def answer(value : Int32) : Int32 no alloc
      item = Reading.new(true, 4294967295_u32, 18446744073709551615_u64, value)
      item.choose(1)
    end
    answer(41)
    ADM
end

private def check_mixed_result(source : String) : Nil
  with_method_contract do |project, session, _environment|
    root = File.join(project, "main.adm")
    File.write(root, source)
    parsed = session.run(root_path: root)
    parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      result = compiler.compile(parsed, File.join(project, mode), AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
    end
  end
end

describe "mixed scalar receiver storage" do
  it "transports exact field values in a pure executable without a pinned output environment" do
    check_mixed_result(typed_mixed_source)
  end

  it "passes a getter result into an ordinary UInt32 helper without a hosted export" do
    check_mixed_result(<<-ADM)
      class Code
        def initialize(@n : UInt32)
        end
        def get() : UInt32
          @n
        end
      end
      def valid(value : UInt32) : Bool
        value == 42_u32
      end
      def run(x : Int32) : Int32 no alloc
        code = Code.new(42_u32)
        if valid(code.get())
          x
        else
          0
        end
      end
      run(42)
      ADM
  end

  it "supports a typed receiver without any root function declarations" do
    source = method_contract_source.sub("initialize(@value : ::Int32)", "initialize(@value : ::Int32, @flag : ::Bool)")
      .sub("::Cell.new(value)", "::Cell.new(value, true)").sub("Cell.new(0)", "Cell.new(0, false)")
      .sub("@value + delta", "if @flag\n      @value + delta\n    else\n      0\n    end")
    check_method_contract(source)
  end

  it "rejects a method writing a field or leaking a local" do
    check_method_contract(mixed_contract_source("@value = delta\n    delta"), {"Cell#bump", "assignment", "@value"})
    check_method_contract(mixed_contract_source("copy = Cell.new(delta)\n    copy"), {"Cell#bump", "escape", "copy"})
  end

  it "resolves homonymous methods by exact receiver and rejects implicit shadowing" do
    other = <<-ADM
      class Other
        def initialize(@value : Int32)
        end
        def bump(delta : Int32) : Int32
          @value - delta
        end
      end
      ADM
    source = other + "\n" + mixed_contract_source.sub("item.bump(1)", "second = Other.new(9)\n  item.bump(3) - second.bump(7)")
    check_method_contract(source)
    shadow = mixed_contract_source.sub("  def bump", "  def add(x : Int32, y : Int32) : Int32\n    x - y\n  end\n  def bump")
    check_method_contract(shadow, {"Cell#bump", "shadow", "add(@value, delta)"})
    inherited = mixed_contract_source("object_id()") + "\ndef object_id() : Int32\n  42\nend\n"
    check_method_contract(inherited, {"Cell#bump", "shadow", "object_id()"})
  end

  it "counts the maximum live mixed path, sharing bytes between sibling calls" do
    wide = <<-ADM
      class Wide
        def initialize(@a : UInt64, @b : UInt64, @c : UInt64, @d : UInt64)
        end
      end
      ADM
    locals = 64.times.map { |i| "p#{i} = Wide.new(1_u64, 2_u64, 3_u64, 4_u64)" }.join("\n    ")
    source = wide + "\n" + mixed_contract_source("#{locals}\n    add(@value, delta)")
    # 63 * 32 + 8 * 4 live bytes in the caller, plus 64 * 32 in bump.
    outer = 63.times.map { |i| "w#{i} = Wide.new(1_u64, 2_u64, 3_u64, 4_u64)" }.join("\n  ")
    tail = 7.times.map { |i| "v#{i} = Cell.new(x)" }.join("\n  ")
    source = source.sub("item = Cell.new(x)", "#{outer}\n  #{tail}\n  item = Cell.new(x)\n  _ = item.bump(1)")
    check_method_contract(source)
    check_method_contract(source.sub("puts(run(41))", "holder = Cell.new(1)\nputs(run(41))"),
      {"mixed program", "4100 live object bytes", "run(41)"})
    check_method_contract(source.sub("v0 = Cell.new(x)", "extra = Cell.new(x)\n  v0 = Cell.new(x)"),
      {"run", "4100 live object bytes", "item.bump(1)"})
  end
end
