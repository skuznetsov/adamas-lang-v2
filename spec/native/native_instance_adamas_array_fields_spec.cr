require "../support/native_instance_build_matrix"

private alias AdamasMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private alias AdamasProduct = AdamasV2::SpecSupport::ArcProduct
private ADAMAS_ROOT = "main.adm"

private def fixture_text(name : String) : String
  File.read(File.join(__DIR__, "fixtures", name, "main.cr"))
end

private def adamas_row(body : String, calls : String, length : Int32 = 8) : String
  <<-ADAMAS
    class Row
      def initialize
        @cells = StaticArray(::Int32, #{length}).new(0)
      end

      def at(index : ::Int32) : ::Int32
        #{body}
      end
    end

    row = Row.new
    #{calls}
    ADAMAS
end

describe "ProductCompiler Int32 array fields in Adamas source" do
  {"debug", "release"}.each do |mode|
    it "matches Crystal where no computed index is negative in #{mode} builds" do
      source = fixture_text("instance-array-fields").lines.reject(&.starts_with?("puts(table.back(")).join('\n')
      AdamasMatrix.check(source, "0\n107\n107\n0\n63\n0\n9\n8\n0\n9\n18\n528\n21\n3\n101\n101\n", {mode}, root: ADAMAS_ROOT)
    end

    it "runs loops over two array fields in #{mode} builds" do
      AdamasMatrix.check(fixture_text("instance-array-methods"), "1\n32640\n1171\n93\n1\n54\n1\n665\n0\n0\n0\n", {mode}, counted: true, root: ADAMAS_ROOT)
    end

    it "counts a negative literal from the end in #{mode} builds" do
      body = <<-ADAMAS
        @cells[-1] = index
            @cells[-8] = index + 1
            @cells[(-2)] = index + 2
            @cells[((-3_i32))] = @cells[-1] + 3
            (@cells[7] &+ @cells[0]) &+ (@cells[6] &+ @cells[5])
        ADAMAS
      calls = "puts(row.at(10))\nputs(row.at(-20))"
      AdamasMatrix.check(adamas_row(body, calls), "46\n-74\n", {mode}, counted: true, root: ADAMAS_ROOT)
      AdamasMatrix.check(adamas_row("@cells[-1] = index\n    @cells[0]", calls, 1), "10\n-20\n", {mode}, counted: true, root: ADAMAS_ROOT)
    end
  end

  # Crystal counts each of these indices from the end, except the last two.
  {
    {"a negative argument", "@cells[index]", -1},
    {"the start of the array from its end", "@cells[index]", -8},
    {"a store", "@cells[index] = 4", -1},
    {"a discarded read", "@cells[index]\n    7", -1},
    {"a local", "place = -1\n    @cells[place]", 0},
    {"a difference", "@cells[0 &- index]", 1},
    {"a sum of literals", "@cells[-2 + 1]", 0},
    {"an element", "@cells[2] = -1\n    @cells[@cells[2]]", 0},
    {"an index after a valid one", "@cells[index] = 5\n    @cells[index &- 3]", 2},
    {"an index past the end", "@cells[index]", 8},
    {"the smallest index", "@cells[index]", -2147483648},
  }.each do |name, body, index|
    it "traps on #{name}" do
      AdamasMatrix.check(adamas_row(body, "puts(row.at(#{index}))"), nil, index == -1 ? {"debug", "release"} : {"release"}, counted: true, oracle: false, root: ADAMAS_ROOT)
    end
  end

  # Each call fills the array of its own frame again.
  it "keeps the array of a no alloc method in its frame" do
    maker = <<-ADAMAS
      class Maker
        def initialize(@turns : ::Int32)
        end

        def go(index : ::Int32) : ::Int32 no alloc
          own = ::Row.new
          own.at(index)
        end
      end
      ADAMAS
    calls = <<-ADAMAS
      maker = Maker.new(1)
      puts(maker.go(2))
      puts(maker.go(499))
      puts(maker.go(2))
      puts(maker.go(499))
      ADAMAS
    body = "old = @cells[index]\n    @cells[index] = 7\n    old &+ @cells[-1]"
    source = ->(length : Int32) { adamas_row(body, calls, length).sub("row = Row.new", maker) }
    AdamasMatrix.check(source.call(500), "0\n7\n0\n7\n", {"debug", "release"}, oracle: false, root: ADAMAS_ROOT)
    # One more element than here does not fit in 4096 bytes. With the object of
    # main this is too much for the stack profile, so it uses the collector.
    builds = AdamasMatrix::BUILDS.reject(&.first.== "hybrid-stack-v1")
    AdamasMatrix.check(source.call(1023), "0\n0\n0\n0\n", oracle: false, root: ADAMAS_ROOT, builds: builds)
    AdamasMatrix.with_project(source.call(1024), ADAMAS_ROOT) do |scratch, project|
      expect_raises(Exception, "cannot prove no alloc for Maker#go: object storage exceeds 4096 bytes in one invocation") do
        AdamasProduct.arc_compile(project, File.join(scratch, "refused"), AdamasProduct.arc_manifest(scratch, "bdwgc-8.2.12-scanned-instance-v1"),
          "debug", AdamasV2::NativeInstanceOptimizationMode::Direct, collector: true, root: ADAMAS_ROOT)
      end
    end
  end

  it "refuses a literal outside the array" do
    {
      {"@cells[8]", 8},
      {"@cells[-9] = index", -9},
      {"@cells[(2147483647)]", 2147483647},
      {"@cells[-2147483648]", -2147483648},
      {"if index > 0\n      @cells[9] = 1\n    end\n    index", 9},
    }.each do |body, index|
      AdamasMatrix.with_project(adamas_row(body, "puts(row.at(0))"), ADAMAS_ROOT) do |_, project|
        expect_raises(Exception, "index #{index} is outside an array of 8 elements") do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "adamas-array-refusal", ADAMAS_ROOT)
        end
      end
    end
  end
end
