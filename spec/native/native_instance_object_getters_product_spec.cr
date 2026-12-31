require "../support/native_instance_build_matrix"

private alias GetterMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private GETTER_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-object-getters", "main.cr"))
private GETTER_OUTPUT = "11\n12\n0\n20\n0\n20\n11\n5\n5\n5\n0\n5\n32\n"

# A holder of one object with the given method, then the given program.
private def getter_source(definition : String, statements : String) : String
  <<-CRYSTAL
    class Item
      def initialize(@value : ::Int32)
      end

      def add(x : ::Int32) : ::Int32
        @value + x
      end

      def mix(x : ::Int32) : ::Int32
        @value &+ x
      end

      def value : ::Int32
        @value
      end
    end

    class Holder
      def initialize(@item : ::Item)
      end

      #{definition.lines.join("\n  ")}
    end

    item = ::Item.new(11)
    holder = ::Holder.new(item)
    #{statements.lines.join("\n")}
    CRYSTAL
end

private GETTER = "def item : ::Item\n  @item\nend"

# `pinned` tells whether pinned Crystal accepts the program that we refuse.
private def refuse_getter(definition : String, statements : String, message : String, *, pinned : Bool) : Nil
  GetterMatrix.with_project(getter_source(definition, statements)) do |_, project|
    AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(pinned), definition
    expect_raises(Exception, message) do
      AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "getter-refusal")
    end
  end
end

describe "native object getters without parameters" do
  {"debug", "release"}.each do |mode|
    GetterMatrix::BUILDS.each do |build|
      it "reads objects through them in the #{build[0]} #{build[1]} #{mode} build" do
        GetterMatrix.check(GETTER_SOURCE, GETTER_OUTPUT, {mode}, builds: {build})
      end
    end
  end

  # The formatter removes empty parentheses, so the fixture has none.
  it "accepts empty parentheses" do
    source = getter_source(<<-CRYSTAL, "puts(holder.item().value())\nsaved = holder.item()\nputs(saved.value)\nputs(holder.use(4))")
      def item() : ::Item
        @item
      end

      def use(x : ::Int32) : ::Int32
        made = ::Item.new(x)
        other = ::Holder.new(made)
        other.item().add(1)
      end
      CRYSTAL
    GetterMatrix.check(source, "11\n11\n5\n")
  end

  it "reads the receiver of a joined thread through one" do
    source = getter_source(GETTER, "result = 0\n::Thread.new { result = holder.item.mix(1) }.join\nputs(result)")
    GetterMatrix.check(source, "12\n", stack: false, counted: true)
  end

  it "resolves a getter by its name and number of arguments" do
    {
      {GETTER, "puts(holder.item(1).value)"},
      {"def item(n : ::Int32) : ::Item\n  @item\nend", "puts(holder.item.value)"},
    }.each do |definition, statements|
      refuse_getter(definition, statements, "receiver name and arity do not resolve", pinned: false)
    end
  end

  it "refuses the forms that are not compiled yet" do
    use = "def use(x : ::Int32) : ::Int32\n  made = ::Item.new(x)\n  other = ::Holder.new(made)\n  other.item.value\nend"
    {
      {"def made : ::Item\n  other = ::Item.new(1)\n  other\nend", "puts(holder.made.value)", "reference field result requires a direct read"},
      {"#{GETTER}\n#{use}", "puts(holder.use(1))", "expected a scalar method call on the constructed local"},
    }.each { |definition, statements, message| refuse_getter(definition, statements, message, pinned: true) }
  end
end
