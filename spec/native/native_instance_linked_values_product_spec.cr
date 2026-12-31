require "../support/native_instance_build_matrix"

private alias ValueMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private alias ValueArcProduct = AdamasV2::SpecSupport::ArcProduct
private VALUE_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-linked-values", "main.cr"))
private VALUE_OUTPUT = "68\n100\n6\n2\n-16\n8\n20\n"

# The fixture's classes with one more method of `Item`, and a program that
# ends a linked call with it.
private def value_source(definition : String, call : String) : String
  classes = VALUE_SOURCE.split("first = Item.new(11)").first
  classes = classes.sub("class Item\n", "class Item\n#{definition.lines.map { |line| "  #{line}\n" }.join}\n")
  classes = classes.sub("  def factory(", <<-CRYSTAL + "\n\n  def factory(")
      def use(x : ::Int32) : ::Int32
        item = ::Item.new(x)
        own = ::Node.new(3, item)
        #{call}
      end
    CRYSTAL
  "#{classes}first = Item.new(11)\none = Node.new(1, first)\nputs(one.use(8))\n"
end

describe "native calls without writes at the end of a chain" do
  {"debug", "release"}.each do |mode|
    ValueMatrix::BUILDS.each do |build|
      it "read one field in the #{build[0]} #{build[1]} #{mode} build" do
        ValueMatrix.check(VALUE_SOURCE, VALUE_OUTPUT, {mode}, builds: {build})
      end
    end
  end

  it "stop the program at the same errors as pinned Crystal" do
    {
      {"own.item.add(2147483640)", "Arithmetic overflow"},
      {"own.item.from(-2147483648)", "Arithmetic overflow"},
      {"own.item.scaled(1073741824)\nown.item.value", "Arithmetic overflow"},
      {"own.item.over(0)\nown.item.value", "Division by 0"},
    }.each do |call, error|
      ValueMatrix.check(value_source("def over(x : ::Int32) : ::Int32\n  @value // x\nend", call), nil, error: error)
    end
  end

  # The formatter removes empty parentheses, so the fixture has none.
  it "accept empty parentheses" do
    source = value_source("def half : ::Int32\n  @value // 2\nend", "own.link().item().half()\n    own.item.half()")
    ValueMatrix.check(source, "4\n")
  end

  it "leave no object in memory once the optimizer knows the field" do
    counts = [] of Tuple(Int32, Int32)
    {"own.item.value", "own.item.negated", "own.item.from(x)", "own.item.scaled(x)\n    own.item.wrap(2)"}.each do |call|
      ValueMatrix.with_project(value_source("", call)) do |scratch, project|
        {"scanned-instance-v1"     => AdamasV2::NativeInstanceOptimizationMode::Direct,
         "virtual-graph-locals-v1" => AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |profile, optimization|
          methods = ""
          read = ->(ir : String) do
            methods = ir.split("\ndefine internal ").skip(1).select(&.includes?("@instance_method_")).join
            ir
          end
          manifest = ValueArcProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
          ValueArcProduct.arc_compile(project, File.join(scratch, profile), manifest, "debug", optimization, transform: read, collector: true)
          counts << {methods.scan("@GC_malloc(").size, methods.scan(/ call (?:i32|ptr) @instance_method_/).size}
        end
      end
    end
    # The main program creates two objects itself and calls `use`.
    counts.should eq([{4, 3}, {2, 1}, {4, 3}, {2, 1}, {4, 3}, {2, 1}, {4, 5}, {2, 1}])
  end

  it "refuse a method that does anything else" do
    {
      {"def last : ::Int32\n  7\nend", "own.item.last"},
      {"def last : ::Int32\n  @value + @value\nend", "own.item.last"},
      {"def last : ::Int32\n  @value = 5\nend", "own.item.last"},
      {"def last : ::Int32\n  value\nend", "own.item.last"},
      {"def last : ::Int32\n  kept = @value\n  kept\nend", "own.item.last"},
      {"def last(x : ::Int32) : ::Int32\n  x > 0 ? @value : x\nend", "own.item.last(1)"},
    }.each do |definition, call|
      ValueMatrix.with_project(value_source(definition, call)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should be_true, definition
        expect_raises(Exception, "must compute its result from one field read") do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "value-refusal")
        end
      end
    end
  end

  it "refuse more than one argument" do
    source = value_source("def sum(x : ::Int32, y : ::Int32) : ::Int32\n  @value + x + y\nend", "own.item.sum(1, 2)")
    ValueMatrix.with_project(source) do |_, project|
      AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should be_true
      expect_raises(Exception, "reference store requires a fresh local receiver") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "value-refusal")
      end
    end
  end

  it "refuse a missing method and a wrong number of arguments" do
    {"own.item.value(1)", "own.item.wrap", "own.item.absent"}.each do |call|
      ValueMatrix.with_project(value_source("", call)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should be_false, call
        expect_raises(Exception, "the linked read requires an exact scalar method on the getter result") do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "value-refusal")
        end
      end
    end
  end
end
