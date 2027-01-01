require "../support/native_instance_build_matrix"

private alias ImageProduct = AdamasV2::SpecSupport::ArcProduct
private alias ImageMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix

# The called methods branch, loop, return early, write fields and call each
# other, so the optimizer cannot repeat them in the caller.
private IMAGE_CLASSES = <<-'CRYSTAL'
  class Gate
    def initialize(@on : ::Bool, @a : ::Int32, @off : ::Bool)
    end

    def a(x : ::Int32) : ::Int32
      @a + x
    end

    def pick(x : ::Int32) : ::Int32
      @on ? @a + x : x
    end

    def flip(x : ::Int32) : ::Int32
      @on = !@on
      @off = @on && x > 2
      @on ? 1 : 0
    end

    def count : ::Int32
      @a += 1
      @a
    end

    def off(x : ::Int32) : ::Int32
      return x if @off
      @a
    end

    def two(x : ::Int32, y : ::Int32) : ::Int32
      @a * x - y
    end

    def sum(n : ::Int32) : ::Int32
      s = 0
      while n > 0
        s += n &+ @a
        n -= 1
        break if s > 1000
        @a += 1 if @on
      end
      s
    end

    def outer(x : ::Int32) : ::Int32
      y = pick(x) + pick(1)
      y += inner(y) if @on || @off
      y
    end

    def inner(x : ::Int32) : ::Int32
      @a = @a &* 3 if x > 4
      @a
    end

    def fact(n : ::Int32) : ::Int32
      return @a if n < 2
      n &* fact(n - 1)
    end

    def risky(x : ::Int32) : ::Int32
      @a = 100 // x
      @a
    end
  end

  class Holder
    def initialize(@gate : ::Gate, @n : ::Int32)
    end

    def gate(x : ::Int32) : ::Gate
      @gate
    end

    def swap(gate : ::Gate, x : ::Int32) : ::Int32
      @gate = gate
      0
    end

    def n(x : ::Int32) : ::Int32
      @n + x
    end

    def grow(x : ::Int32) : ::Int32
      while @n < x
        @n *= 2
      end
      @n
    end
  end
  CRYSTAL

private IMAGE_MAIN = <<-'CRYSTAL'
  class Main
    def initialize(@z : ::Int32)
    end

    def plain(x : ::Int32) : ::Int32
      g = ::Gate.new(true, 3, false)
      g.a(x)
    end

    def picked(x : ::Int32) : ::Int32
      g = ::Gate.new(true, 3, false)
      g.pick(x)
    end

    def flipped(x : ::Int32) : ::Int32
      g = ::Gate.new(true, 3, false)
      g.flip(x)
      g.flip(x)
      g.pick(x)
    end

    def counted(x : ::Int32) : ::Int32
      g = ::Gate.new(true, 3, false)
      g.count
      g.count
      g.count
    end

    def early(x : ::Int32) : ::Int32
      g = ::Gate.new(true, 3, true)
      g.off(x)
    end

    def later(x : ::Int32) : ::Int32
      g = ::Gate.new(false, 3, true)
      g.flip(x)
      g.off(9)
    end

    def looped(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      g.sum(x)
      g.a(0)
    end

    def summed(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      g.sum(x)
    end

    def nested(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      g.outer(x)
      g.outer(2)
    end

    def recursive(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      g.fact(x)
    end

    def held(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      h = ::Holder.new(g, 1)
      h.grow(x)
      h.n(0)
    end

    def swapped(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      k = ::Gate.new(true, 40, true)
      h = ::Holder.new(g, 1)
      g.flip(3)
      g.count
      h.swap(k, 1)
      h.grow(x)
      k.outer(x)
      h.gate(1).a(1)
    end

    def mixed(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      g.a(1)
      g.count
      g.a(1)
      g.sum(3)
      g.a(2)
    end

    def several(x : ::Int32) : ::Int32
      g = ::Gate.new(true, x, true)
      g.count
      h = ::Gate.new(false, x + 2, true)
      g.count
      h.count
      g.flip(3)
      k = ::Gate.new(false, 1, true)
      h.outer(x)
      g.pick(x)
    end
  end

  m = Main.new(7)
  puts(m.plain(5))
  puts(m.plain(1))
  puts(m.picked(5))
  puts(m.picked(1))
  puts(m.flipped(5))
  puts(m.flipped(1))
  puts(m.counted(5))
  puts(m.counted(1))
  puts(m.early(5))
  puts(m.early(1))
  puts(m.later(5))
  puts(m.later(1))
  puts(m.looped(5))
  puts(m.looped(1))
  puts(m.summed(5))
  puts(m.summed(1))
  puts(m.nested(5))
  puts(m.nested(1))
  puts(m.recursive(5))
  puts(m.recursive(1))
  puts(m.held(5))
  puts(m.held(1))
  puts(m.swapped(5))
  puts(m.swapped(1))
  puts(m.mixed(5))
  puts(m.mixed(1))
  puts(m.several(5))
  puts(m.several(1))
  CRYSTAL

private IMAGE_OUTPUT = "8\n4\n8\n4\n8\n4\n6\n6\n5\n1\n9\n3\n10\n2\n50\n2\n78\n8\n600\n1\n8\n1\n121\n121\n11\n7\n5\n1\n"

private def image_schedule(scratch : String, program, profile : String)
  manifest = ImageProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
  plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(manifest))
  {plan, AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)}
end

private def image_source(body : String, statements : String) : String
  <<-CRYSTAL
    #{IMAGE_CLASSES}

    class Main
      def initialize(@z : ::Int32)
      end

      def run(x : ::Int32) : ::Int32
        #{body}
      end
    end

    m = Main.new(7)
    #{statements}
    CRYSTAL
end

describe "ProductCompiler calls on objects without a heap address" do
  {"debug", "release"}.each do |mode|
    it "runs branches, loops, early returns and inner calls in #{mode} builds" do
      ImageMatrix.check("#{IMAGE_CLASSES}\n\n#{IMAGE_MAIN}\n", IMAGE_OUTPUT, {mode})
    end
  end

  it "passes the fields through the stack for one call only" do
    expected = {
      "plain"     => {0, 0},
      "picked"    => {1, 1},
      "flipped"   => {3, 3},
      "counted"   => {3, 3},
      "early"     => {1, 1},
      "later"     => {2, 2},
      "looped"    => {1, 1},
      "summed"    => {1, 1},
      "nested"    => {2, 2},
      "recursive" => {1, 1},
      "held"      => {0, 1},
      "swapped"   => {0, 4},
      "mixed"     => {2, 2},
      "several"   => {6, 6},
    }
    ImageMatrix.with_project("#{IMAGE_CLASSES}\n\n#{IMAGE_MAIN}\n") do |scratch, project|
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "image-facts")
      {"scanned-instance-v1", "virtual-scalar-locals-v1", "virtual-graph-locals-v1", "partial-graph-locals-v1"}.each_with_index do |profile, index|
        plan, schedule = image_schedule(scratch, program, profile)
        # The result counts the calls of the whole program.
        total = expected.values.sum { |one| index == 0 ? 0 : index == 1 ? one[0] : one[1] }
        schedule.image_calls.size.should eq(total), profile
        expected.each do |name, (_, graph)|
          ir = plan.method_irs.find! { |entry| entry.method.name == name }
          linked = name.in?("held", "swapped")
          schedule.virtualized?(ir).should eq(index > 1 || (index == 1 && !linked)), "#{profile} #{name}"
        end
      end
    end
  end

  it "allocates nothing for the objects of a method" do
    source = image_source("g = ::Gate.new(true, x, true)\n    h = ::Holder.new(g, 1)\n    h.grow(x)\n    g.sum(x)\n    g.fact(3)", "puts(m.run(5))")
    ImageMatrix.with_project(source) do |scratch, project|
      counts = {"scanned-instance-v1", "virtual-graph-locals-v1"}.map do |profile|
        text = ""
        manifest = ImageProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        ImageProduct.arc_compile(project, File.join(scratch, profile), manifest, "debug",
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, transform: ->(ir : String) { text = ir }, collector: true)
        methods = text.split("\ndefine internal ").skip(1).select(&.includes?("@instance_method_")).join
        {methods.scan("@GC_malloc(").size, methods.scan(/%receiver_image_\d+ = alloca/).size}
      end
      # The main program creates its own object in both profiles.
      (counts[0][0] - counts[1][0]).should eq(2)
      counts.map(&.[1]).should eq({0, 2})
    end
  end

  it "stops at the same error as a method on a real object" do
    body = "g = ::Gate.new(true, x, true)\n    g.count\n    CALL\n    g.a(x)"
    {
      {"g.risky(x &- 1)", "Division by 0"},
      {"g.outer(2147483647)", "Arithmetic overflow"},
      {"g.sum(x)\n    g.a(2147483647)", "Arithmetic overflow"},
    }.each do |call, error|
      ImageMatrix.check(image_source(body.sub("CALL", call), "puts(m.run(1))"), nil, error: error)
    end
  end
end
