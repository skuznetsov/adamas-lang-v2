require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias ScalarProduct = AdamasV2::SpecSupport::ArcProduct
private alias ScalarBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias ScalarMode = AdamasV2::NativeInstanceOptimizationMode
private SCALAR_PROJECT = File.join(__DIR__, "fixtures", "instance-scalar-factories")
private SCALAR_OUTPUT  = "46\n70\n5\n80\n42\n31\n32\n1\n11\n5\n21\n6\n107\n0\n100\n0\n100\n23\n0\n"
private SCALAR_BUILDS  = {
  {"hybrid-stack-v1", ScalarMode::ElideLocalOwnership},
  {"hybrid-arc-v1", ScalarMode::Direct},
  {"scanned-instance-v1", ScalarMode::Direct},
  {"scanned-instance-v1", ScalarMode::ScalarReplaceLocalFields},
  {"virtual-graph-locals-v1", ScalarMode::ScalarReplaceLocalFields},
  {"partial-graph-locals-v1", ScalarMode::ScalarReplaceLocalFields},
}

# The local `made` is a factory result. Its links are unknown to the caller.
private def scalar_stem_source(params : String, guard : String, first : String, second : String, body : String, factory : Bool) : String
  <<-CRYSTAL
    class Leaf
      def initialize(@n : ::Int32)
      end

      def read(delta : ::Int32) : ::Int32
        @n + delta
      end
    end

    class Branch
      def initialize(@tag : ::Int32, @leaf : ::Leaf)
      end

      def tag(delta : ::Int32) : ::Int32
        @tag + delta
      end

      def leaf(unused : ::Int32) : ::Leaf
        @leaf
      end

      def make(n : ::Int32, m : ::Int32) : ::Branch
        hidden = ::Leaf.new(n)
        made = ::Branch.new(m, hidden)
        made
      end
    end

    class Stem
      def initialize(@branch : ::Branch)
      end

      def branch(unused : ::Int32) : ::Branch
        @branch
      end

      def hold(other : ::Branch, unused : ::Int32) : ::Int32
        @branch = other
        1
      end

      def run(#{params}) : #{factory ? "::Stem" : "::Int32"}
        leaf = ::Leaf.new(100)
        own = ::Branch.new(a, leaf)
        made = own.make(a, #{guard})
        stem = ::Stem.new(own)
        if #{guard} > 3
          stem.hold(#{first}, 0)
        else
          stem.hold(#{second}, 0)
        end
    #{body}#{factory ? "\n    stem" : ""}
      end
    end

    leaf = ::Leaf.new(1)
    branch = ::Branch.new(2, leaf)
    root = ::Stem.new(branch)
    #{factory ? "got = root.run(ARGUMENTS)\nputs(got.branch(0).leaf(0).read(5))" : "puts(root.run(ARGUMENTS))"}
    CRYSTAL
end

private def with_scalar_project(source : String, & : String, String ->) : Nil
  ScalarBridge.with_scratch("scalar-factories") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    yield scratch, project
  end
end

private def scalar_compile(scratch : String, project : String, output : String, profile : String, optimization : ScalarMode, mode : String) : String
  ScalarProduct.arc_compile(project, output, ScalarProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}"), mode, optimization,
    collector: profile != "hybrid-stack-v1", inspect_optimized: ->(optimized : String) { optimized.should_not contain("@GC_") })
end

describe "ProductCompiler factories with only Int32 parameters" do
  it "matches the pinned compiler in every profile" do
    oracle = ScalarBridge.run_pinned(SCALAR_PROJECT)
    {oracle[:success], oracle[:stdout]}.should eq({true, SCALAR_OUTPUT}), oracle[:stderr]
    ScalarBridge.with_scratch("scalar-factories") do |scratch|
      SCALAR_BUILDS.each do |profile, optimization|
        {"debug", "release"}.each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          scalar_compile(scratch, SCALAR_PROJECT, output, profile, optimization, mode)
          result = ScalarProduct.arc_run(output)
          {result[:code], result[:stdout]}.should eq({0, SCALAR_OUTPUT}), label
        end
      end
    end
  end

  # A single state cannot decide this. It shows only one arm of the choice.
  {false, true}.each do |factory|
    it "refuses reads of the links inside a factory result on any path (#{factory ? "factory" : "Int32 method"})" do
      {
        {"a : ::Int32", "a", "own", "made", "1"},
        {"a : ::Int32", "a", "made", "own", "4"},
        {"a : ::Int32, b : ::Int32", "b", "own", "made", "4, 1"},
        {"a : ::Int32, b : ::Int32", "b", "made", "own", "1, 4"},
      }.each do |(params, guard, first, second, arguments)|
        source = scalar_stem_source(params, guard, first, second, "    stem.branch(0).leaf(0).read(1)", factory).sub("ARGUMENTS", arguments)
        with_scalar_project(source) do |scratch, project|
          output = File.join(scratch, "refused")
          error = expect_raises(Exception, "ARC product compilation failed") do
            scalar_compile(scratch, project, output, "hybrid-stack-v1", ScalarMode::ElideLocalOwnership, "debug")
          end
          error.message.not_nil!.should contain("getter must select a fresh local or a final typed reference parameter")
          File.exists?(output).should be_false
        end
        # The result itself can be the last receiver.
        source = source.sub("stem.branch(0).leaf(0).read(1)", "stem.branch(0).tag(1)")
        with_scalar_project(source) do |scratch, project|
          oracle = ScalarBridge.run_pinned(project)
          oracle[:success].should be_true, oracle[:stderr]
          output = File.join(scratch, "accepted")
          scalar_compile(scratch, project, output, "hybrid-stack-v1", ScalarMode::ElideLocalOwnership, "debug")
          result = ScalarProduct.arc_run(output)
          {result[:code], result[:stdout]}.should eq({0, oracle[:stdout]})
        end
      end
    end
  end
end
