require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def user_contract_snapshot(project : String, source : String) : AdamasV2::ParsedSourceSnapshot
  root = File.join(project, "main.adm")
  File.write(root, source)
  session = AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project, workspace_id: "user-contracts", resolution_root_id: "project",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
      max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64, parse_budget: AdamasV2::ParseBudget.new,
    ),
    experimental_adamas: true,
  )
  parsed = session.run(root_path: root)
  parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
  parsed
end

private def check_user_contract_program(source : String, expected : String?, inspect_guards = false, *, checked_adds : Int32? = nil) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("user-contracts") do |project|
    parsed = user_contract_snapshot(project, source)
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      destination = File.join(project, mode)
      result = compiler.compile(parsed, destination, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
      if expected
        status.success?.should be_true, "#{mode} #{status}: #{stderr}"
        stdout.to_s.should eq(expected)
        stderr.to_s.should be_empty
      else
        status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{status}: #{source}"
        stdout.to_s.should be_empty
      end
      if count = checked_adds
        ir = File.read(File.join(destination, "module.ll"))
        ir.scan("call { i32, i1 } @llvm.sadd.with.overflow.i32").size.should eq(count)
        ir.should_not match(/@malloc|@calloc|@GC_|@realloc/)
      end
      if inspect_guards
        # Contract failure edges terminate in unreachable blocks. Do not
        # depend on temporary names or the spelling of the trap declaration.
        ir = File.read(File.join(destination, "module.ll"))
        ir.scan(/br i1 /).size.should be >= 2
        ir.should contain("unreachable")
      end
    end
  end
end

private def reject_user_contract(source : String, label : String, reason : String? = nil) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("invalid-user-contract") do |project|
    parsed = user_contract_snapshot(project, source)
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      destination = File.join(project, mode)
      result = compiler.compile(parsed, destination, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      result.success?.should be_false, label
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidContract), "#{label}: #{diagnostic.message}"
      diagnostic.message.should contain(reason) if reason
      File.exists?(destination).should be_false, label
      File.symlink?(destination).should be_false, label
      Dir.glob(File.join(project, ".#{mode}.adamas-native-*")).should be_empty, label
    end
  end
end

private def user_contract_function(body : String) : String
  <<-ADM
    def sample(x : Int32) : Int32
      #{body}
    end
    0
    ADM
end

describe "native Adamas user contracts" do
  it "refuses a replacement body that lost the source guards, even for an unused function" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("contract-identity") do |project|
      parsed = user_contract_snapshot(project, user_contract_function("requires(x > 0)\n  ensures(result == x)\n  x"))
      budget = AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 4, max_nodes: 20_000_i64, max_require_edges: 4_i64, max_events: 20_000_i64,
        max_unit_depth: 2, max_ast_depth: 256, max_total_source_bytes: 65_536_i64,
      )
      origins = AdamasV2::ProjectSourceOrigins.seal(parsed, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      program = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower.program.not_nil!
      bodies = program.reachable_bodies
      original = bodies.values.first
      tree = original.tree
      tree.contracts.not_nil!.preconditions.clear
      tree.contracts.not_nil!.preconditions.size.should eq(1)
      stripped = AdamasV2::ScalarTree.new(tree.revision, tree.arena_id, tree.root, tree.local_count, tree.nodes,
        tree.local_types, tree.local_names, language_profile: tree.language_profile)
      bodies[original.candidate.reference] = AdamasV2::ProjectScalarFunctionBody.issue(
        original.candidate, original.origin, original.source_body_ref, stripped, original.parameters)
      expect_raises(ArgumentError, /lost its source contracts/) do
        AdamasV2::ProjectScalarProgramValidator.validate_body_closure!(origins, inventory, bodies, AdamasV2::ScalarCompileBudget.new)
      end
    end
  end

  it "checks adjacent pairs and keeps grouped Boolean comparisons distinct" do
    source = <<-ADM
      def accept(flag : Bool) : Int32
        requires(true == flag == false)
        42
      end
      accept(false)
      ADM
    check_user_contract_program(source, nil)
    check_user_contract_program(source.sub("true == flag == false", "(true == flag) == false"), "VALUE 42\n")
    check_user_contract_program(source.sub("true == flag == false", "false == flag == false"), "VALUE 42\n")
    reject_user_contract(user_contract_function("requires(true == false == false)\n  x"), "constant chain", "always false")
  end

  it "agrees with ordinary scalar bodies across chain, grouping and membership boundaries" do
    predicates = [
      "true == flag == false",
      "false == flag == false",
      "flag != true != false",
      "true == (flag and x > 1) == (x < 0 or flag)",
      "(true == flag) == false",
      "0 < x < 3",
      "3 > x >= 0",
      "-2 < x <= x + 1 < 3 < 4",
      "false == (1 < x < 42) == flag",
      "x != 1 != 2",
      "x == 1 == 1",
      "0 < x + 1 <= 43",
      "x in (-1...3)",
      "x + 1 not in [0, 2, 43]",
    ]
    source = String.build do |io|
      predicates.each_with_index do |predicate, i|
        io << "def check#{i}(x : Int32, flag : Bool) : Bool no alloc\n"
        io << "  ensures(result == (#{predicate}))\n"
        io << "  #{predicate}\nend\n"
      end
      predicates.each_index do |i|
        io << "check#{i}(-1, false)\ncheck#{i}(1, true)\ncheck#{i}(42, false)\n"
      end
      io << "42\n"
    end
    check_user_contract_program(source, "VALUE 42\n")
  end

  it "evaluates a computed middle once and skips a later overflowing operand" do
    source = <<-ADM
      def clip(x : Int32) : Int32 no alloc
        requires(0 < x + 1 <= 43)
        requires(!(44 < x < (x + 2147483647)))
        ensures(0 < result <= old(x))
        x
      end
      clip(42)
      ADM
    check_user_contract_program(source, "VALUE 42\n", checked_adds: 2)
    check_user_contract_program(source.sub("44 < x", "0 < x"), nil)
    reject_user_contract(source.sub("result <= old(x)", "result == old(x)"), "right-side equality stays grouped", "same type")
    reject_user_contract(user_contract_function("requires(3 < 2 < true)\n  x"), "unreachable type error", "same type")
    reject_user_contract(user_contract_function("requires(3 < 2 < foo(x))\n  x"), "unreachable call", "cannot call")
  end

  it "combines literal membership, word logic and chains in loop and object invariants" do
    source = <<-ADM
      class Counter
        def initialize(@n : Int32, @edge : UInt64)
          invariant(@n in (0...43) and 0_u64 < @edge <= 18446744073709551615_u64)
        end
        def count(x : Int32) : Int32 no alloc
          requires(x not in [-1, 0] and x in [1, 2, 42])
          ensures(result in [42] and old(x) not in (43...45))
          while x < @n
            invariant(1 <= x <= @n and x not in (4...4))
            x += 1
          end
          x
        end
      end
      c = Counter.new(42, 18446744073709551615_u64)
      c.count(2)
      ADM
    check_user_contract_program(source, "VALUE 42\n")
    check_user_contract_program(source.sub("c.count(2)", "c.count(0)"), nil)
    check_user_contract_program(source.sub("0...43", "0...42"), nil)
    reject_user_contract(user_contract_function("requires(true in [1, 2])\n  x"), "Bool membership", "Int32")
    reject_user_contract(user_contract_function("requires(1 not in [1, 2])\n  x"), "constant list", "always false")
    reject_user_contract(user_contract_function("requires(2 in (2...2))\n  x"), "empty range", "always false")
  end

  it "evaluates a computed membership operand just once without allocating a list" do
    source = <<-ADM
      def select_value(x : Int32) : Int32 no alloc
        requires(x + 1 in [-1, 1, 43])
        x
      end
      select_value(42)
      ADM
    check_user_contract_program(source, "VALUE 42\n", checked_adds: 1)
    check_user_contract_program(source.sub("select_value(42)", "select_value(2147483647)"), nil)
  end

  it "explains stray old and standalone not in a predicate" do
    reject_user_contract(<<-ADM, "implicit method name", "explicit receiver")
      class Value
        def initialize(@x : Int32)
        end
        def old(x : Int32) : Int32
          x
        end
        def read() : Int32
          old(1)
        end
      end
      v = Value.new(42)
      v.read()
      ADM
    reject_user_contract(user_contract_function("old(x)"), "stray snapshot", "old is available only in ensures")
    reject_user_contract(user_contract_function("requires(not (x == 0))\n  x"), "word negation", "use !")
  end

  it "checks scalar preconditions and postconditions with entry snapshots" do
    source = <<-ADM
      def advance(x : Int32) : Int32
        requires(x >= 0 && (x == 0 || x * 2 <= 100))
        ensures(result == x && result > old(x) && result == old(x) + 2)
        x = x + 2
        x
      end
      def choose(flag : Bool, x : Int32) : Bool
        requires(flag || x >= 0)
        ensures((result && flag) || (!result && !flag))
        flag
      end
      def skip_overflow(x : Int32) : Int32
        requires(x == 1 || x + 2147483647 > 0)
        x
      end
      if skip_overflow(1) == 1 && choose(true, -1) && !choose(false, 0)
        advance(0) + advance(18) + advance(20) - 2
      else
        0
      end
      ADM
    check_user_contract_program(source, "VALUE 42\n", inspect_guards: true)
  end

  it "checks invariants for distinct stack objects and their scalar fields" do
    source = <<-ADM
      class Interval
        def initialize(@low : ::Int32, @high : ::Int32)
          invariant(@low <= @high)
        end
        def high() : ::Int32 no alloc
          requires(@low <= @high)
          ensures(result == old(@high))
          @high
        end
      end
      class Adjustment
        def initialize(@enabled : ::Bool, @amount : ::Int32)
          invariant(!@enabled || @amount >= 0)
        end
        def amount() : ::Int32
          if @enabled
            @amount
          else
            0
          end
        end
      end
      def compute(x : ::Int32) : ::Int32 no alloc
        interval = ::Interval.new(x, x + 3)
        adjustment = ::Adjustment.new(true, 2)
        interval.high() + adjustment.amount()
      end
      compute(37)
      ADM
    check_user_contract_program(source, "VALUE 42\n", inspect_guards: true)
  end

  it "accepts loop invariants for empty and nonempty loops" do
    source = <<-ADM
      def sum_to(n : Int32) : Int32
        requires(n >= 0)
        ensures(result >= 0)
        i = 0
        total = 0
        while i < n
          invariant(i >= 0 && i <= n)
          total = total + i
          i = i + 1
        end
        total
      end
      sum_to(0) + sum_to(4) * 7
      ADM
    check_user_contract_program(source, "VALUE 42\n", inspect_guards: true)
  end

  it "preserves entry values across a loop and all clauses on a tail call" do
    source = <<-ADM
      def identity(x : Int32) : Int32
        x
      end
      def consume(x : Int32) : Int32 no alloc
        requires(x >= 0)
        requires(x <= 42)
        ensures(x == 0)
        ensures(result == old(x))
        count = 0
        while x > 0
          invariant(x >= 0)
          invariant(count >= 0)
          x -= 1
          count += 1
        end
        identity(count)
      end
      consume(42)
      ADM
    check_user_contract_program(source, "VALUE 42\n")
  end

  it "preserves unsigned comparison widths and field slots in a method contract" do
    source = <<-ADM
      class Limits
        def initialize(@small : UInt32, @wide : UInt64)
          invariant(@small > 0_u32 && @wide > 0_u64)
        end
        def answer(delta : Int32) : Int32
          requires(@small == 4294967295_u32)
          requires(@wide == 18446744073709551615_u64)
          ensures(result == old(delta) + 1)
          delta + 1
        end
      end
      limits = Limits.new(4294967295_u32, 18446744073709551615_u64)
      limits.answer(41)
      ADM
    check_user_contract_program(source, "VALUE 42\n")
    check_user_contract_program(source.sub("delta + 1", "delta - 1"), nil)
  end

  it "checks both conditional returns and evaluates arguments before entry" do
    function = <<-ADM
      def choose(x : Int32) : Int32 no alloc
        requires(x >= 0)
        ensures(result == 42)
        if x == 0
          1
        else
          2
        end
      end
      ADM
    check_user_contract_program(function + "\nchoose(0)", nil)
    check_user_contract_program(function + "\nchoose(1)", nil)
    # The harness distinguishes normal body overflow from a contract trap.
    check_user_contract_program(function + "\nchoose(2147483647 + 1)", "OVERFLOW\n")
  end

  it "rejects misplaced, impure and ill-typed predicates even in unused functions" do
    cases = {
      "requires after a body expression" => "x\n  requires(x > 0)\n  x",
      "ensures after a body expression"  => "x\n  ensures(result > 0)\n  x",
      "requires after ensures"           => "ensures(result > 0)\n  requires(x > 0)\n  x",
      "invariant outside a loop"         => "invariant(x >= 0)\n  x",
      "unbound name"                     => "requires(missing > 0)\n  x",
      "non-Boolean predicate"            => "requires(x + 1)\n  x",
      "impure call"                      => "requires(puts(x))\n  x",
      "impure skipped operand"           => "requires(false && unknown(x))\n  x",
      "assignment"                       => "requires((x = 1) > 0)\n  x",
      "result in precondition"           => "requires(result > 0)\n  x",
      "old in precondition"              => "requires(old(x) > 0)\n  x",
      "old of expression"                => "ensures(result > old(x + 1))\n  x",
      "old of literal"                   => "ensures(result > old(1))\n  x",
      "old with wrong arity"             => "ensures(result > old(x, x))\n  x",
      "constant false"                   => "requires(1 + 1 > 2)\n  x",
      "empty clause"                     => "requires()\n  x",
      "nested old"                       => "ensures(result > old(old(x)))\n  x",
      "result shadowed by local"         => "ensures(result == x)\n  result = x\n  result",
      "old of result"                    => "ensures(result == old(result))\n  x",
      "body local in postcondition"      => "ensures(result == y)\n  y = x\n  y",
      "wrong receiver"                   => "requires(@x >= 0)\n  x",
      "old in body"                      => "old(x)",
      "late loop invariant"              => "i = 0\n  while i < x\n    i = i + 1\n    invariant(i >= 0)\n  end\n  i",
    }
    cases.each do |label, body|
      reject_user_contract(user_contract_function(body), label)
    end
  end

  it "traps on failed guards and checked overflow, including in no alloc functions" do
    {"requires(x > 1)", "ensures(result < old(x))", "requires(x + 2147483647 > 0)"}.each do |guard|
      source = <<-ADM
        def checked(x : Int32) : Int32 no alloc
          #{guard}
          x + 1
        end
        checked(1)
        ADM
      check_user_contract_program(source, nil)
    end
  end

  it "checks each loop head before the condition, including zero trips and the final backedge" do
    {0, 1}.each do |n|
      source = <<-ADM
        i = 0
        while i < #{n}
          invariant(i < #{n})
          i += 1
        end
        i
        ADM
      check_user_contract_program(source, nil)
    end
  end

  it "does not elide a bad constructor whose object is never used" do
    source = <<-ADM
      class Bounds
        def initialize(@low : ::Int32, @high : ::Int32)
          invariant(@low <= @high)
        end
      end
      unused = Bounds.new(8, 7)
      ADM
    check_user_contract_program(source, nil)
  end

  it "checks postconditions on success and skips them for direct and propagated typed failures" do
    source = <<-ADM
      enum ReadError
        Bad(code : Int32)
      end
      def read(x : Int32) : Int32 fails ReadError no alloc
        requires(x >= 0)
        ensures(x > 0 && result == x)
        if x > 0
          x
        else
          fail => ReadError::Bad(7)
        end
      end
      def checked(x : Int32) : Int32 fails ReadError
        ensures(x > 0 && result == x)
        try read(x)
      end
      def recover(x : Int32) : Int32 no alloc
        ensures(result > 0)
        match checked(x)
        when ok(v) if v > 5 then v
        when ok then 1
        when ReadError::Bad(code) then code
        end
      end
      recover(35) + recover(0)
      ADM
    check_user_contract_program(source, "VALUE 42\n")
  end

  it "allows ordinary bound names outside postconditions" do
    check_user_contract_program(<<-ADM, "VALUE 42\n")
      def count(old : Int32) : Int32
        requires(old >= 0)
        result = 0
        while result < old
          invariant(result >= 0)
          result += 1
        end
        result
      end
      count(42)
      ADM
  end

  it "diagnoses recursive mixed contracts without inventing a no alloc promise" do
    reject_user_contract(<<-ADM, "recursive helper")
      class Example
        def initialize(@n : Int32)
          invariant(@n >= 0)
        end
      end
      def recurse(x : Int32) : Int32
        requires(x >= 0)
        recurse(x)
      end
      recurse(42)
      ADM
  end

  it "refuses root preconditions, name collisions and unsupported reference shapes" do
    reject_user_contract("requires(true)\n42", "root")
    reject_user_contract("def check(x : Int32) : Int32 no alloc\n requires(check(x) > 0)\n x\nend\n42", "recursion")
    reject_user_contract("def check(result : Int32) : Int32\n ensures(result > 0)\n result\nend\n42", "parameter collision")
    reject_user_contract("def requires(x : Int32) : Int32\n x\nend\ndef check(x : Int32) : Int32\n ensures(result > 0)\n requires(x)\nend\ncheck(42)", "shadow")
    reject_user_contract(<<-ADM, "reference field")
      class Container
        def initialize(@payload : String)
          invariant(true)
        end
      end
      ADM
  end

  it "rejects invariants outside constructors and references to unknown fields" do
    sources = {
      "method invariant" => <<-ADM,
        class Bounds
          def initialize(@low : ::Int32, @high : ::Int32)
            invariant(@low <= @high)
          end
          def low() : ::Int32
            invariant(@low <= @high)
            @low
          end
        end
        def read(x : ::Int32) : ::Int32 no alloc
          bounds = ::Bounds.new(x, x)
          bounds.low()
        end
        read(0)
        ADM
      "unknown field" => <<-ADM,
        class Bounds
          def initialize(@low : ::Int32, @high : ::Int32)
            invariant(@low <= @missing)
          end
          def low() : ::Int32
            @low
          end
        end
        def read(x : ::Int32) : ::Int32 no alloc
          bounds = ::Bounds.new(x, x)
          bounds.low()
        end
        read(0)
        ADM
    }
    sources.each { |label, source| reject_user_contract(source, label) }
  end
end
