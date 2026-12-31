require "../support/native_instance_build_matrix"

private alias RecursionMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private RECURSION_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-recursive-methods", "main.cr"))
private RECURSION_OUTPUT = "610\n1973\n21\n6\n9\n2\n1\n61578\n91\n154\n141\n1\n-1\n7\n-1\n31\n235\n0\n1090\n0\n2430\n462\n886\n32\n-1\n22\n5097\n5005\n"

# A class with the given bodies of `pick` and `made`, which has its own object.
private def recursion_source(pick : String, made : String = "own.pick(x)", call = "pair.pick(4)") : String
  <<-CRYSTAL
    class Pair
      def initialize(@a : ::Int32)
      end

      def pick(x : ::Int32) : ::Int32
        #{pick}
      end

      def back(x : ::Int32) : ::Int32
        x > 0 ? pick(x - 1) : @a
      end

      def made(x : ::Int32) : ::Int32
        own = ::Pair.new(x)
        #{made}
      end
    end

    pair = Pair.new(1)
    puts(#{call})
    CRYSTAL
end

describe "recursive native instance methods" do
  RecursionMatrix::BUILDS.each do |build|
    {"debug", "release"}.each do |mode|
      it "matches pinned Crystal in #{build[0]}, #{mode}" do
        RecursionMatrix.check(RECURSION_SOURCE, RECURSION_OUTPUT, {mode}, builds: {build})
      end
    end
  end

  it "calls them on an object that a method creates" do
    source = recursion_source("@a += 1\n    x > 0 ? pick(x - 1) + @a : @a", "own.pick(x)\n    own.back(x)", "pair.made(4)")
    RecursionMatrix.check(source + "\nputs(pair.pick(3))\n", "52\n20\n", stack: false)
  end

  {
    {"x > 40 ? x : pick(x + 1) * 2 + 1_000_000", "Arithmetic overflow"},
    {"x == 0 ? 7 // x : pick(x - 1)", "Division by 0"},
    {"@a = @a * 9\n    back(x + 2)", "Arithmetic overflow"},
  }.each do |pick, error|
    it "traps in #{pick.lines.last.strip}" do
      RecursionMatrix.check(recursion_source(pick), nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  # An optimized build can replace such a call with a loop.
  it "ends in a signal when the stack is full" do
    RecursionMatrix.with_project(recursion_source("pick(x &+ 1) &+ @a")) do |scratch, project|
      pinned = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      pinned[:success].should be_false
      pinned[:stderr].should contain("Stack overflow")
      binary = File.join(scratch, "endless")
      manifest = AdamasV2::SpecSupport::ArcProduct.arc_manifest(scratch, "bdwgc-8.2.12-scanned-instance-v1")
      AdamasV2::SpecSupport::ArcProduct.arc_compile(project, binary, manifest, "debug", AdamasV2::NativeInstanceOptimizationMode::Direct, collector: true)
      result = AdamasV2::SpecSupport::ArcProduct.arc_run(binary)
      {Signal::SEGV, Signal::BUS}.should contain(result[:signal])
      result[:stdout].should eq("")
    end
  end

  # The call that closes the ring has no depth of its own.
  it "accepts a ring of 65 methods" do
    ring = ->(count : Int32) do
      String.build do |text|
        text << "class Ring\n  def initialize(@a : ::Int32)\n  end\n"
        count.times do |index|
          text << "\n  def step#{index}(x : ::Int32) : ::Int32\n    x > 0 ? step#{(index + 1) % count}(x - 1) + 1 : @a\n  end\n"
        end
        text << "end\n\nring = Ring.new(5)\nputs(ring.step0(200))\nputs(ring.step7(130))\n"
      end
    end
    RecursionMatrix.check(ring.call(65), "205\n135\n", {"release"}, counted: true, builds: RecursionMatrix::BUILDS.first(1))
    RecursionMatrix.with_project(ring.call(66)) do |_, project|
      expect_raises(Exception, "Int32 methods nest more than 64 calls deep") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "recursion-ring")
      end
    end
  end

  # The object that such a method creates would need a frame for each call.
  it "refuses a method with objects of its own on the way" do
    creates = "an Int32 method without objects cannot call one that creates objects"
    reenters = "cannot reenter its allocating method"
    {
      {"x > 9 ? made(x) : 0", "own.pick(x)", "pair.pick(4)", reenters, true},
      {"x > 9 ? made(x) : 0", "own.pick(x)", "pair.made(4)", creates, true},
      # Nothing calls `made` in this one.
      {"x > 9 ? back(x) : 0", "own.made(x)", "pair.back(4)", nil, true},
      {"x > 9 ? back(x) : 0", "own.made(x)", "pair.made(4)", reenters, false},
    }.each do |pick, made, call, message, ends|
      RecursionMatrix.with_project(recursion_source(pick, made, call)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should be_true if ends
        build = -> { AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "recursion-refusal") }
        message ? expect_raises(Exception, message) { build.call } : build.call
      end
    end
  end
end
