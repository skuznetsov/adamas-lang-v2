require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def with_no_alloc_compiler(&)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("no-alloc") do |project|
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "no-alloc", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
        max_file_bytes: 32_768_i64, max_aggregate_bytes: 32_768_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield project, session, compiler
  end
end

private def check_no_alloc(
  source : String,
  refusal : Tuple(String, String, String)? = nil,
  other_error : AdamasV2::NativeDiagnosticCode? = nil,
) : Nil
  with_no_alloc_compiler do |project, session, compiler|
    root = File.join(project, "main.adm")
    File.write(root, source)
    snapshot = session.run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    {"debug", "release"}.each do |mode|
      output = File.join(project, mode)
      result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      if refusal || other_error
        result.success?.should be_false, source
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(other_error || AdamasV2::NativeDiagnosticCode::NoAllocUnproven), diagnostic.message
        if refusal
          path, reason, fragment = refusal
          diagnostic.message.should contain("cannot prove no alloc for #{path}: ")
          diagnostic.message.should contain(reason)
          revision = snapshot.sources.units[snapshot.sources.root].revision
          span = diagnostic.range.as(AdamasV2::SourceSpan)
          span.validate_for!(revision)
          String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(fragment)
        end
        File.exists?(output).should be_false
        File.symlink?(output).should be_false
        Dir.glob(File.join(project, ".#{mode}.adamas-native-*")).should be_empty
      else
        result.success?.should be_true, result.diagnostic.try(&.message)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
        stdout.to_s.should eq("VALUE 42\n")
        stderr.to_s.should be_empty
      end
    end
  end
end

describe "native no alloc contract" do
  it "executes guarded payload destructuring on success and failure" do
    source = <<-ADM
      enum ReadError
        Bad(code : Int32)
      end
      def read(x : Int32) : Int32 fails ReadError
        if x > 0
          x
        else
          fail => ReadError::Bad(7)
        end
      end
      def checked(x : Int32) : Int32 no alloc
        match read(x)
        when ok(v) if v > 5 then v
        when ok then 1
        when ReadError::Bad(code) then code
        end
      end
      checked(35) + checked(0)
      ADM
    check_no_alloc(source)
  end

  it "accepts a closed recursive component without promising bounded stack use" do
    source = <<-ADM
      def even_check(x : Int32) : Bool no alloc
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
    check_no_alloc(source)
  end

  it "excludes unrelated uncalled bodies from a contract" do
    source = <<-ADM
      def unrelated(x : Int32) : Int32
        Array(Int32).new
        x
      end
      def test(x : Int32) : Int32 no alloc
        x
      end
      test(42)
      ADM
    check_no_alloc(source)
  end

  it "checks resolved bodies independently of the spelling of a helper" do
    source = <<-ADM
      def malloc(x : Int32) : Int32
        x
      end
      def test(x : Int32) : Int32 no alloc
        malloc(x)
      end
      test(42)
      ADM
    check_no_alloc(source)
  end

  it "accepts a disjoint graph root after checking its concrete sibling" do
    source = <<-ADM
      def test(x : Int32) : Int32 no alloc
        x
        x
      end
      def unrelated(x : ::Int32) : ::Int32
        x
      end
      unrelated(42)
      ADM
    check_no_alloc(source)
  end

  it "rejects the same constructor even in an unused chain" do
    source = <<-ADM
      def allocate(x : Int32) : Int32
        Array(Int32).new
        x
      end
      def middle(x : Int32) : Int32
        allocate(x)
      end
      def top(x : Int32) : Int32 no alloc
        middle(x)
      end
      0
      ADM
    check_no_alloc(source, {"top -> middle -> allocate", "constructor 'Array(Int32).new'", "Array(Int32).new"})
  end

  it "checks a contract before selecting the instance backend" do
    source = <<-ADM
      class Box
      end
      def build(x : Int32) : Int32 no alloc
        Box.new
        x
      end
      build(1)
      ADM
    check_no_alloc(source, {"build", "no stack placement proof", "Box.new"})
  end

  it "checks a contract before accepting an unrelated graph root" do
    source = <<-ADM
      def test(x : Int32) : Int32 no alloc
        Array(Int32).new
        x
      end
      def unrelated(x : ::Int32) : ::Int32
        x
      end
      unrelated(42)
      ADM
    check_no_alloc(source, {"test", "no stack placement proof", "Array(Int32).new"})
  end

  it "rejects collection literals without a fixed storage proof" do
    source = <<-ADM
      def test(x : Int32) : Int32 no alloc
        [x, 1]
        x
      end
      0
      ADM
    check_no_alloc(source, {"test", "collection literal", "[x, 1]"})
  end

  it "refuses an external call without a known effect" do
    source = <<-ADM
      lib LibC
        fun foo(x : Int32) : Int32
      end
      def test(x : Int32) : Int32 no alloc
        LibC.foo(x)
      end
      0
      ADM
    check_no_alloc(source, {"test", "unknown allocation effect of call 'LibC.foo'", "LibC.foo(x)"})
  end

  it "refuses an indirect call without a known target" do
    source = <<-ADM
      def test(x : Int32) : Int32 no alloc
        x.call(123)
      end
      0
      ADM
    check_no_alloc(source, {"test", "unknown allocation effect", "x.call(123)"})
  end

  it "visits constant-false branches" do
    source = <<-ADM
      def test(x : Int32) : Int32 no alloc
        if false
          unknown(x)
        else
          x
        end
      end
      0
      ADM
    check_no_alloc(source, {"test", "unknown allocation effect", "unknown(x)"})
  end

  it "visits short-circuited operands" do
    source = <<-ADM
      def x() : Bool no alloc
        true || unknown()
      end
      0
      ADM
    check_no_alloc(source, {"x", "unknown allocation effect", "unknown()"})
  end

  it "checks the rest of a recursive component" do
    source = <<-ADM
      def even_check(x : Int32) : Bool no alloc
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
          Array(Int32).new
          even_check(x - 1)
        end
      end
      even_check(6)
      ADM
    check_no_alloc(source, {"even_check -> odd_check", "no stack placement proof", "Array(Int32).new"})
  end

  it "follows calls inside a guard" do
    source = <<-ADM
      def bad(x : Int32) : Bool
        Array(Int32).new
        true
      end
      def f(x : Int32) : Int32 no alloc
        match x
        when 1 if bad(x) then 2
        else 0
        end
      end
      0
      ADM
    check_no_alloc(source, {"f -> bad", "no stack placement proof", "Array(Int32).new"})
  end

  it "follows try and inspects a failure value" do
    source = <<-ADM
      def leaf(x : Int32) : Int32 fails Int32
        fail => unknown(x)
      end
      def entry(x : Int32) : Int32 fails Int32 no alloc
        try leaf(x)
      end
      0
      ADM
    check_no_alloc(source, {"entry -> leaf", "unknown allocation effect", "unknown(x)"})
  end

  it "follows the matched call to a payload constructor argument" do
    source = <<-ADM
      enum ReadError
        Bad(code : Int32)
      end
      def read(x : Int32) : Int32 fails ReadError
        if x > 0
          x
        else
          fail => ReadError::Bad(unknown(x))
        end
      end
      def checked(x : Int32) : Int32 no alloc
        match read(x)
        when ok(v) if v > 5 then v
        when ok then 1
        when ReadError::Bad(code) then code
        end
      end
      checked(35) + checked(0)
      ADM
    check_no_alloc(source, {"checked -> read", "unknown allocation effect", "unknown(x)"})
  end

  it "checks a recovery arm even when its error is never produced" do
    source = <<-ADM
      enum E
        Missing
      end
      def leaf(x : Int32) : Int32 fails E
        x
      end
      def entry(x : Int32) : Int32 no alloc
        handle(leaf(x), on(E::Missing, unknown(x)))
      end
      0
      ADM
    check_no_alloc(source, {"entry", "unknown allocation effect", "unknown(x)"})
  end

  it "follows a handled callee whose body is outside the contract" do
    source = <<-ADM
      enum E
        Missing
      end
      def leaf(x : Int32) : Int32 fails E
        unknown(x)
      end
      def entry(x : Int32) : Int32 no alloc
        handle(leaf(x), on(E::Missing, 0))
      end
      0
      ADM
    check_no_alloc(source, {"entry -> leaf", "unknown allocation effect", "unknown(x)"})
  end

  it "checks the C export itself" do
    source = <<-ADM
      fun plus(x : Int32) : Int32 no alloc
        unknown(x)
      end
      ADM
    check_no_alloc(source, {"plus", "unknown allocation effect", "unknown(x)"})
  end

  it "retains unrelated type errors" do
    source = <<-ADM
      def x() : Int32 no alloc
        true
      end
      0
      ADM
    check_no_alloc(source, other_error: AdamasV2::NativeDiagnosticCode::InvalidType)
  end

  it "does not re-lower a concrete contract as an unchecked graph call" do
    source = <<-ADM
      def test(x : Int32) : Int32 no alloc
        x
        x
      end
      def unrelated(x : ::Int32) : ::Int32
        x
      end
      unrelated(test(42))
      ADM
    check_no_alloc(source, other_error: AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "rechecks a changed helper in the same session and recovers after repair" do
    with_no_alloc_compiler do |project, session, compiler|
      root = File.join(project, "main.adm")
      {"x + 1", "unknown(x)", "x + 2"}.each_with_index do |body, index|
        File.write(root, <<-ADM
          def helper(x : Int32) : Int32
            #{body}
          end
          def entry(x : Int32) : Int32 no alloc
            helper(x)
          end
          entry(40)
          ADM
        )
        snapshot = session.run(root_path: root)
        snapshot.readiness.ready_for_semantic_phase?.should be_true
        output = File.join(project, index.to_s)
        result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, "debug", harness: true)
        if index == 1
          diagnostic = result.diagnostic.not_nil!
          diagnostic.code.no_alloc_unproven?.should be_true
          diagnostic.message.should contain("entry -> helper")
          File.exists?(output).should be_false
        else
          result.success?.should be_true, result.diagnostic.try(&.message)
          stdout = IO::Memory.new
          Process.run(result.executable_path.not_nil!, output: stdout).success?.should be_true
          stdout.to_s.should eq("VALUE #{index == 0 ? 41 : 42}\n")
        end
      end
    end
  end
end
