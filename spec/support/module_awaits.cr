module AdamasV2::SpecSupport::ModuleAwaits
  FIXTURES = File.expand_path("../native/fixtures/hosted_scheduler", __DIR__)

  def self.serial : Hash(String, String)
    files = {} of String => String
    %w(main.adm left.adm right.adm).each do |name|
      files[name] = File.read(File.join(FIXTURES, "module_await", name))
    end
    files
  end

  READING = <<-ADM
    export struct Reading
      getter receive : Int32
      getter valid : Bool
      getter last : Int32

      def initialize(@receive : Int32, @valid : Bool, @last : Int32)
      end
    end
    ADM

  # Reuse the combined C oracle, including overflow in an unused argument.
  # Each module has its own private Box and leaf with a different layout.
  def self.serial_records : Hash(String, String)
    files = serial
    files["types.adm"] = READING
    files["main.adm"] = <<-ADM
      import "./types"
      import "./left"
      import "./right"
      fun combined(n : Int32, extra : Int32) : Int32 no alloc
        scope do
          first = await left(n)
          second = await right((await left(first.last)).last, extra + 1)
          if first.valid
            first.last + second.receive
          else
            -1
          end
        end
      end
      ADM
    {"left"  => {"@value : Int32", "n + 2"},
     "right" => {"@other : Bool, @value : Int32", "false, n * 3"}}.each do |name, box|
      payload = name == "left" ? "n, true, Box.new(#{box[1]}).value" : "Box.new(#{box[1]}).value, false, n"
      decl = <<-ADM
        import "./types"
        struct Box
          getter value : Int32
          def initialize(#{box[0]})
          end
        end

        ADM
      original = files["#{name}.adm"]
      files["#{name}.adm"] = decl + original.gsub(") : Int32 no alloc", ") : Reading no alloc")
        .sub(/  n [*+] \d/, "  Reading.new(#{payload})")
    end
    files
  end

  # Keep the controller, checked operations and replay turn counts intact.
  # The worker reads the last word after two private record completions.
  def self.parallel_records : Hash(String, String)
    files = split("parallel_await")
    files["types.adm"] = READING
    %w(leaf.adm middle.adm chain.adm).each do |name|
      files[name] = %(import "./types"\n) + files[name]
    end
    %w(leaf.adm middle.adm).each do |name|
      files[name] = files[name].sub(") : Int32 no alloc", ") : Reading no alloc")
    end
    files["leaf.adm"] = files["leaf.adm"].sub("value * 3 + 2", "Reading.new(value, true, value * 3 + 2)")
    files["chain.adm"] = files["chain.adm"].sub("    result\n", "    result.last\n")
    files
  end

  # A one-word Bool record with an early return and no failure machinery.
  def self.flag_result : Hash(String, String)
    {
      "leaf.adm" => <<-ADM,
        import "./types"
        export async def flag(n : Int32) : Flag no alloc
          scope do
            if n < 0
              return Flag.new(false)
            end
            Flag.new(true)
          end
        end
        ADM
      "main.adm" => <<-ADM,
        import "./types"
        import "./leaf"
        fun total(n : Int32) : Int32 no alloc
          scope do
            row = await flag(n)
            if row.valid
              42
            else
              -1
            end
          end
        end
        ADM
      "types.adm" => <<-ADM,
        export struct Flag
          getter valid : Bool
          def initialize(@valid : Bool)
          end
        end
        ADM
    }
  end

  # The same worker is awaited at the root, nested in a substituted
  # scalar body and also called through a saved handle.
  def self.shared_record : Hash(String, String)
    {
      "leaf.adm" => <<-ADM,
        import "./types"
        export async def reading(x : Int32) : Reading no alloc
          Reading.new(0, true, x)
        end
        ADM
      "main.adm" => <<-ADM,
        import "./types"
        import "./leaf"
        import "./worker"
        fun total(n : Int32) : Int32 no alloc
          scope do
            saved = reading(n + 1)
            job = compute(n + 2)
            row = await reading(n + 3)
            first = await saved
            middle = await job
            first.last * 100 + middle * 10 + row.last
          end
        end
        ADM
      "types.adm"  => READING,
      "worker.adm" => <<-ADM,
        import "./types"
        import "./leaf"
        async def choose(y : Int32) : Int32 no alloc
          scope do
            (await reading(y)).last
          end
        end
        export async def compute(z : Int32) : Int32 no alloc
          scope do
            await choose(z)
          end
        end
        ADM
    }
  end

  # Split at top-level declarations so both layouts exercise the same
  # worker bodies, entry point and C oracle. Only imports and exports vary.
  def self.split(name : String) : Hash(String, String)
    parts = File.read(File.join(FIXTURES, "#{name}.adm")).split(/\n(?=(?:async def|def|fun|enum) )/)
    case name
    when "parallel_await"
      parts.size.should eq(4)
      leaf, middle, chain, root = parts
      {
        "leaf.adm"   => "export #{leaf}",
        "middle.adm" => %(import "./leaf"\nexport #{middle}),
        "chain.adm"  => %(import "./middle"\nexport #{chain}),
        "main.adm"   => %(import "./chain"\n#{root}),
      }
    when "typed_elision"
      parts.size.should eq(6)
      earlier, fault, leaf, forward, sibling, root = parts
      types = %(import "./types"\n)
      {
        "types.adm"  => "export #{earlier}\nexport #{fault}",
        "leaf.adm"   => types + "export #{leaf}",
        "worker.adm" => types + %(import "./leaf"\nexport #{forward}),
        "main.adm"   => types + %(import "./worker"\n#{sibling}\n#{root}),
      }
    else
      raise ArgumentError.new("unknown await fixture #{name}")
    end
  end
end
