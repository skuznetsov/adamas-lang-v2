require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def check_no_raise(
  source : String,
  expected : String? = "VALUE 42\n",
  refusal : Tuple(String, String, String)? = nil,
  *, instance : Bool = false,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("no-raise") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "no-raise", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
        max_file_bytes: 32_768_i64, max_aggregate_bytes: 32_768_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    parsed = session.run(root_path: root)
    parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
    environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment if instance
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, environment)
    {"debug", "release"}.each do |mode|
      destination = File.join(project, mode)
      result = compiler.compile(parsed, destination, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: !instance)
      if refusal
        path, operation, fragment = refusal
        result.success?.should be_false, source
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::NoRaiseUnproven), diagnostic.message
        diagnostic.message.should contain("cannot prove no raise for #{path}: ")
        diagnostic.message.should contain(operation)
        revision = parsed.sources.units[parsed.sources.root].revision
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(revision)
        String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(fragment)
        File.exists?(destination).should be_false
        File.symlink?(destination).should be_false
        Dir.glob(File.join(project, ".#{mode}.adamas-native-*")).should be_empty
      else
        result.success?.should be_true, result.diagnostic.try(&.message)
        unless instance
          ir = File.read(File.join(destination, "module.ll"))
          ir.should_not match(/\b(invoke|resume|landingpad|personality)\b|__cxa|@raise|@_Unwind/)
        end
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
        if expected
          status.success?.should be_true, "#{mode} #{status}: #{stderr}"
          stdout.to_s.should eq(expected)
          stderr.to_s.should be_empty
        else
          status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{status}: #{stderr}"
          stdout.to_s.should be_empty
        end
      end
    end
  end
end

private def no_raise_mixed_source(method_promise : String, function_promise : String, helper = "x + y") : String
  <<-ADM
    class Cell
      def initialize(@value : Int32)
      end
      def bump(delta : Int32) : Int32#{method_promise}
        add(@value, delta)
      end
    end
    def add(x : Int32, y : Int32) : Int32
      #{helper}
    end
    def run(x : Int32) : Int32#{function_promise}
      item = Cell.new(x)
      item.bump(1)
    end
    run(41)
    ADM
end

describe "native no raise contract" do
  it "runs typed failure values through try and match without unwinding" do
    check_no_raise(<<-ADM)
      enum ReadError
        Bad(code : Int32)
      end
      def read(x : Int32) : Int32 fails ReadError no raise
        if x > 0
          x
        else
          fail => ReadError::Bad(7)
        end
      end
      def forward(x : Int32) : Int32 fails ReadError no alloc no raise
        try read(x)
      end
      def checked(x : Int32) : Int32 no raise
        match forward(x)
        when ok(value) then value
        when ReadError::Bad(code) then code
        end
      end
      checked(35) + checked(0)
      ADM
  end

  it "checks all bodies in a closed recursive component" do
    check_no_raise(<<-ADM)
      def even_check(x : Int32) : Bool no raise
        if x == 0
          true
        else
          odd_check(x - 1)
        end
      end
      def odd_check(x : Int32) : Bool
        if x == 0
          false
        else
          even_check(x - 1)
        end
      end
      if even_check(6)
        42
      else
        0
      end
      ADM
  end

  it "permits contract traps and checked arithmetic status returns" do
    source = <<-ADM
      def checked(x : Int32) : Int32 no raise
        requires(x > 0)
        ensures(result == x)
        x
      end
      checked(42)
      ADM
    check_no_raise(source)
    check_no_raise(source.sub("checked(42)", "checked(0)"), expected: nil)
    check_no_raise(<<-ADM, expected: "OVERFLOW\n")
      def overflow() : Int32 no raise
        2147483647 + 1
      end
      overflow()
      ADM
  end

  it "checks an unused promise and reports the failing operation at its source" do
    check_no_raise(<<-ADM, refusal: {"unused", "unknown", "unknown(x)"})
      def unused(x : Int32) : Int32 no raise
        unknown(x)
      end
      0
      ADM
  end

  it "follows an unmarked helper to a declared external C call" do
    check_no_raise(<<-ADM, refusal: {"root -> helper", "LibC.abs", "LibC.abs(x)"})
      lib LibC
        fun abs(x : Int32) : Int32
      end
      def helper(x : Int32) : Int32
        LibC.abs(x)
      end
      def root(x : Int32) : Int32 no raise
        helper(x)
      end
      0
      ADM
  end

  it "refuses an indirect call and checks a constant-false branch" do
    check_no_raise(<<-ADM, refusal: {"root", "call", "x.call(123)"})
      def root(x : Int32) : Int32 no raise
        x.call(123)
      end
      0
      ADM
    check_no_raise(<<-ADM, refusal: {"root", "unknown", "unknown(x)"})
      def root(x : Int32) : Int32 no raise
        if false
          unknown(x)
        else
          x
        end
      end
      0
      ADM
  end

  it "checks a recursive component beyond its back edge" do
    check_no_raise(<<-ADM, refusal: {"root -> helper", "unknown", "unknown(x)"})
      def root(x : Int32) : Int32 no raise
        helper(x)
      end
      def helper(x : Int32) : Int32
        if x == 0
          root(1)
        else
          unknown(x)
        end
      end
      0
      ADM
  end

  it "checks expressions in failure payloads and recovery arms" do
    check_no_raise(<<-ADM, refusal: {"entry -> leaf", "unknown", "unknown(x)"})
      def leaf(x : Int32) : Int32 fails Int32
        fail => unknown(x)
      end
      def entry(x : Int32) : Int32 fails Int32 no raise
        try leaf(x)
      end
      0
      ADM
    check_no_raise(<<-ADM, refusal: {"entry", "unknown", "unknown(x)"})
      enum E
        Missing
      end
      def leaf(x : Int32) : Int32 fails E
        x
      end
      def entry(x : Int32) : Int32 no raise
        handle(leaf(x), on(E::Missing, unknown(x)))
      end
      0
      ADM
  end

  it "follows closed stack methods in both directions across function boundaries" do
    check_no_raise(no_raise_mixed_source(" no raise", ""))
    check_no_raise(no_raise_mixed_source("", " no raise"))
    check_no_raise(no_raise_mixed_source(" no raise", "", "unknown(x)"), refusal: {"Cell#bump -> add", "unknown", "unknown(x)"})
    check_no_raise(no_raise_mixed_source("", " no raise", "unknown(x)"), refusal: {"run -> Cell#bump -> add", "unknown", "unknown(x)"})
  end

  it "keeps no raise independent of a separate no alloc traversal" do
    check_no_raise(<<-ADM, refusal: {"unused -> helper", "unknown unwinding effect", "raise(x)"})
      def checked(x : Int32) : Int32 no alloc
        x
      end
      def unused(x : Int32) : Int32 no raise
        helper(x)
      end
      def helper(x : Int32) : Int32
        raise(x)
      end
      checked(42)
      ADM
  end

  it "cannot skip an unused promise when a qualified root selects the graph" do
    check_no_raise(<<-ADM, refusal: {"unused", "unknown unwinding effect", "raise(x)"})
      def unused(x : Int32) : Int32 no raise
        raise(x)
      end
      def dispatch(x : ::Int32) : ::Int32
        x
      end
      dispatch(42)
      ADM
  end

  it "checks standalone methods and rejects an unreachable unproved method" do
    source = <<-ADM
      class Cell
        def initialize(@value : Int32)
        end
        def read() : Int32 no alloc no raise
          @value
        end
      end
      item = Cell.new(42)
      item.read()
      ADM
    check_no_raise(source)
    broken = source.sub("@value\n  end", "@value\n  end\n  def unused(x : Int32) : Int32 no raise\n    raise(x)\n  end")
    check_no_raise(broken, refusal: {"Cell#unused", "raise", "raise(x)"})
  end

  it "refuses an otherwise executable mutable method without a closed unwind proof" do
    source = <<-ADM
      class Cell
        def initialize(@value : ::Int32)
        end
        def reset(x : ::Int32) : ::Int32
          @value = x
          @value
        end
      end
      cell = Cell.new(1)
      puts(cell.reset(42))
      ADM
    check_no_raise(source, expected: "42\n", instance: true)
    marked = source.sub(") : ::Int32\n", ") : ::Int32 no raise\n")
    check_no_raise(marked, refusal: {"Cell#reset", "unwinding effect", "@value = x"}, instance: true)
  end

  it "uses a resolved body even when the helper is named raise" do
    check_no_raise(<<-ADM)
      def raise(x : Int32) : Int32
        x + 1
      end
      def first(x : Int32) : Int32 no alloc
        raise(x)
      end
      def second(x : Int32) : Int32 no raise
        raise(x)
      end
      first(20) + second(20)
      ADM
  end

  it "checks calls in guards even when a later arm covers the same variant" do
    check_no_raise(<<-ADM, refusal: {"root", "risky", "risky(v)"})
      enum E
        Bad
      end
      def f(x : Int32) : Int32 fails E
        x
      end
      def root(x : Int32) : Int32 no raise
        match f(x)
        when ok(v) if risky(v) then 42
        when ok then 1
        when E::Bad then 2
        end
      end
      root(42)
      ADM
  end

  it "cannot borrow stack placement from a disjoint no alloc root in a C library" do
    check_no_raise(<<-ADM, refusal: {"checked_pair", "LocalPair.new", "LocalPair.new(x, 1)"})
      class LocalPair
        def initialize(@first : Int32, @second : Int32)
        end
        def read() : Int32
          @first
        end
      end
      def reserved() : Int32 no alloc
        7
      end
      fun checked_pair(x : Int32) : Int32 no raise
        item = LocalPair.new(x, 1)
        item.read()
      end
      ADM
  end

  it "checks a promised C export even when it is unused" do
    check_no_raise(<<-ADM, refusal: {"plus", "unknown", "unknown(x)"})
      fun plus(x : Int32) : Int32 no raise
        unknown(x)
      end
      ADM
  end
end
