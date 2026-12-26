require "../support/native_instance_build_matrix"

private alias LoopProduct = AdamasV2::SpecSupport::ArcProduct
private alias LoopBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias LoopMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private alias LoopMode = AdamasV2::NativeInstanceOptimizationMode
private METHOD_LOOP_PROJECT = File.join(__DIR__, "fixtures", "instance-method-loops")
private METHOD_LOOP_OUTPUT  = "0\n55\n56\n-980107325\n21\n1071\n1000\n1135\n1003\n1003\n27\n50\n5\n244\n2\n7\n38\n-980107325\n"

private def loop_text : String
  File.read(File.join(METHOD_LOOP_PROJECT, "main.cr"))
end

# Without a proof the schedule must not forward any read of the method.
private def check_schedule(source : String, expected : Hash(String, Bool)) : Nil
  LoopBridge.with_scratch("method-loops-facts") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "method-loops-facts")
    path = LoopProduct.arc_manifest(scratch, "bdwgc-8.2.12-virtual-graph-locals-v1")
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
    schedule = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, LoopMode::ScalarReplaceLocalFields,
      max_escape_operations: 65536, max_field_operations: 65536)
    expected.each do |name, known|
      ir = plan.method_irs.find! { |entry| entry.method.name == name }
      schedule.scalarized?(ir).should eq(known), name
      ir.operations.any? { |operation| schedule.forwards.has_key?(operation) }.should be_false unless known
    end
  end
end

describe "ProductCompiler Int32 methods with loops" do
  {"debug", "release"}.each do |mode|
    it "runs loops over fields and locals in #{mode} builds" do
      LoopMatrix.check(loop_text, METHOD_LOOP_OUTPUT, {mode})
    end
  end

  it "optimizes only the methods that call no loop" do
    check_schedule(loop_text, {"straight" => true, "fresh" => false, "linked" => false, "made" => false})
  end

  it "traps on overflow in a body, in a condition, and in a discarded sum" do
    source = loop_text
    {
      {"puts(counted.rows(9))", "puts(pair.rows(9))"},
      {"while count + 1 > 5", nil},
      # Each later sum fits.
      {"counted = Pair.new(3, 1000)", "counted = Pair.new(3, 2147483647)"},
    }.each do |before, after|
      if after
        source.scan(before).size.should eq(1), before
        LoopMatrix.check(source.sub(before, after).sub("puts(counted.rows(0))\n", "").sub("puts(counted.walk(1))\n", ""), nil)
      else
        changed = source.sub("  # The values decide", "  def edge(count : ::Int32) : ::Int32\n    #{before}\n      count\n    end\n    7\n  end\n\n  # The values decide")
        LoopMatrix.check(changed + "puts(pair.edge(4))\n", METHOD_LOOP_OUTPUT + "7\n")
        LoopMatrix.check(changed + "puts(pair.edge(2147483647))\n", nil)
      end
    end
  end

  it "accepts empty bodies, empty arms and nested parentheses" do
    source = loop_text.sub("  # The values decide", <<-CRYSTAL)
        def edges(count : ::Int32) : ::Int32
          while 0 > count
          end
          if count > 3
          else
            @a = 40
          end
          if count > 3
            @b = 7
          else
          end
          @a = 50 if count > 5
          if count > 4
            last = 1
          else
            last = 2
          end
          while (count > last)
            last = #{"(" * 62}last#{")" * 62} &+ (@b &- (last &- 1))
            if last > 100
              last = count
            end
          end
          ((@a &+ last))
        end

        # The values decide
      CRYSTAL
    source += "edges = Pair.new(1, 2)\n" + {0, 3, 4, 5, 6}.map { |count| "puts(edges.edges(#{count}))\n" }.join
    LoopMatrix.check(source, METHOD_LOOP_OUTPUT + "42\n43\n48\n48\n58\n", {"debug", "release"})
  end

  it "refuses other bodies" do
    source = loop_text
    step = "      left = left &- 1\n"
    unsupported = "a method with a loop supports only Int32 assignments"
    unassigned = "a method with a loop reads a local that some path does not assign"
    condition = "a condition in a method with a loop compares two Int32 values with '>'"
    {
      {step, "      left &-= 1\n", unsupported},
      {step, "      left = left - 1\n", unsupported},
      {step, step + "      break if left > 5\n", unsupported},
      {step, step + "      next if left > 5\n", unsupported},
      {step, step + "      return @a if left > 50\n", unsupported},
      {step, step + "      unless left > 5\n        left = 0\n      end\n", unsupported},
      {step, step + "      left = left > 5 ? left : 0\n", unsupported},
      {step, step + "      until 5 > left\n        left = 0\n      end\n", unsupported},
      {step, step + "      read(0)\n", unsupported},
      {step, step + "      ::Pair.new(1, 2)\n", unsupported},
      {step, step + "      ::Pair.new(1, 2).read(0)\n", unsupported},
      {step, "      left = #{"(" * 63}left#{")" * 63} &- 1\n", "nests more than 64 levels deep"},
      {"    left = count\n    while left > 0", "    left = count\n    count = 1\n    while left > 0", "a method with a loop cannot assign its parameter"},
      {"while left > 0", "while left >= 1", condition},
      {"while left > 0", "while 1 <= left", condition},
      {step + "    end\n", step + "    end\n    sum\n", unassigned},
      {step + "    end\n", step + "    end\n    if count > 5\n      last = 1\n    end\n    last\n", unassigned},
      {"      @n = @n &- 3\n", "      @n = @n &- 3\n      @pair\n", "a method with a loop uses only its locals and Int32 fields of its receiver"},
    }.each do |before, after, message|
      source.scan(before).size.should eq(1), before
      LoopMatrix.with_project(source.sub(before, after)) do |scratch, project|
        LoopBridge.run_pinned(project)[:success].should be_true, after
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "method-loops-refusal")
        end
      end
    end
  end

  it "refuses loops in methods with objects of their own" do
    source = loop_text
    empty = "    while 0 > count\n    end\n"
    {
      {"    own.fibonacci(count)\n    own.read(100)", empty + "    own.read(100)", "a method with a loop supports only Int32 assignments"},
      {"    own.fibonacci(count)\n    own\n", empty + "    own\n", "expected a scalar method call on the constructed local"},
      {"def straight(delta : ::Int32) : ::Int32\n", "def straight(delta : ::Int32, count : ::Int32) : ::Int32\n" + empty, "a method with a loop supports only Int32 assignments"},
    }.each do |before, after, message|
      source.scan(before).size.should eq(1), before
      LoopMatrix.with_project(source.sub(before, after).sub("straight(2)", after.includes?("delta") ? "straight(2, 3)" : "straight(2)")) do |scratch, project|
        LoopBridge.run_pinned(project)[:success].should be_true
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "method-loops-refusal")
        end
      end
    end
  end

  # `raised` weighs its three arguments differently, so a swap changes the result.
  it "passes several Int32 arguments from another method" do
    source = <<-CRYSTAL
      class Pair
        def initialize(@a : ::Int32)
        end

        def raised(times : ::Int32, step : ::Int32, last : ::Int32) : ::Int32
          left = times
          while left > 0
            @a = @a &+ step
            left = left &- 1
          end
          @a = @a &- last
          @a
        end

        def plus(value : ::Int32) : ::Int32
          @a + value
        end

        def fresh(times : ::Int32, step : ::Int32) : ::Int32
          own = ::Pair.new(5)
          own.raised(times &- 1, step, 100)
          own.raised(2, times + step, step)
        end

        def outer(times : ::Int32) : ::Int32
          own = ::Pair.new(7)
          own.plus(1)
          own.fresh(times, 10)
        end
      end

      pair = Pair.new(1)
      puts(pair.raised(3, 4, 2))
      puts(pair.fresh(3, 20))
      puts(pair.outer(4))
      puts(pair.plus(0))
      CRYSTAL
    LoopMatrix.check(source, "11\n-29\n-47\n11\n")
  end

  it "refuses other calls with several arguments from another method" do
    source = <<-CRYSTAL
      class Pair
        def initialize(@a : ::Int32)
        end

        def raised(times : ::Int32, step : ::Int32) : ::Int32
          left = times
          while left > 0
            @a = @a + step
            left = left &- 1
          end
          @a
        end

        def plain(left : ::Int32, right : ::Int32) : ::Int32
          left + right
        end

        def fresh(times : ::Int32) : ::Int32
          own = ::Pair.new(5)
          own.raised(times, 2)
        end
      end

      pair = Pair.new(1)
      puts(pair.fresh(3))
      CRYSTAL
    {
      {"own.raised(times, 2)", "own.raised(own, 2)", "requires a decimal Int32 literal, an Int32 parameter"},
      {"own.raised(times, 2)", "own.raised(times, own.raised(1, 2))", "requires a decimal Int32 literal, an Int32 parameter"},
      {"own.raised(times, 2)", "own.plain(times, 2)", "unsupported local receiver method"},
      {"own.raised(times, 2)", "own.fresh(times, 2)", "reference store requires a fresh local receiver"},
      {"def fresh(times : ::Int32) : ::Int32\n    own = ::Pair.new(5)\n    own.raised(times, 2)",
       "def fresh(times : ::Int32, step : ::Int32) : ::Int32\n    own = ::Pair.new(5)\n    own.fresh(times, step)", "cannot reenter"},
    }.each do |original, changed, message|
      source.scan(original).size.should eq(1)
      changed_source = source.sub(original, changed)
      changed_source = changed_source.sub("pair.fresh(3)", "pair.fresh(3, 2)") if message == "cannot reenter"
      LoopMatrix.with_project(changed_source) do |_, project|
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "method-loops-refusal")
        end
      end
    end
  end
end
