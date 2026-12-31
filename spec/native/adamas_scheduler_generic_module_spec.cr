require "../support/scheduled_modules"

private alias GenericProject = AdamasV2::SpecSupport::ScheduledModules
private alias GenericHost = AdamasV2::SpecSupport::HostedCleanup

private EXPORTED_BATCH = <<-ADM
  export struct Batch(T, N)
    getter values : T[N]
    def initialize(@values : StaticArray(T, N))
    end
  end
  ADM

private EXPORTED_BOX = <<-ADM
  export struct Box(T)
    getter value : T
    def initialize(@value : T)
    end
  end
  ADM

describe "G6b exported generic value structs" do
  it "shares one concrete instantiation between two direct importers" do
    worker = <<-ADM
      import "./types"
      export def doubled(row : Batch(Int32, 2)) : Int32 no alloc
        row.values[0] + row.values[1]
      end
      ADM
    main = <<-ADM
      import "./types"
      import "./worker"
      doubled(Batch(Int32, 0x2).new(StaticArray(Int32, 2).new(21)))
      ADM
    GenericProject.with_project(main, {"types" => EXPORTED_BATCH, "worker" => worker}) do |dir, capture|
      GenericProject.check(dir, capture.call)
    end
  end
end

private def generic_module_refusal(main, files, issue, file = "main", code = "InvalidType")
  GenericProject.with_project(main, files) do |dir, capture|
    GenericProject.check(dir, capture.call, issue: issue, file: file, code: code)
  end
end

private def generic_module_index(snapshot)
  budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 8, max_nodes: 4096_i64, max_require_edges: 8_i64,
    max_events: 1024_i64, max_unit_depth: 4, max_ast_depth: 64, max_total_source_bytes: 8192_i64,
  )
  AdamasV2::ProjectNominalIndexBuilder.build(snapshot, budget)
end

describe "G6b declaration ownership" do
  it "keeps a caller's private actual separate from fixed types resolved by the exporter" do
    point = <<-ADM
      export struct Point
        getter x : Int32
        def initialize(@x : Int32)
        end
      end
      ADM
    pair = <<-ADM
      import "./geom"
      export alias Origin = Point
      export struct Pair(T)
        getter item : T
        getter start : Origin
        def initialize(@item : T, @start : Point)
        end
      end
      ADM
    local = point.sub("export ", "").gsub("x", "y")
    main = %(import "./pair"\n) + local + "\n" + <<-ADM
      pair = Pair(Point).new(Point.new(20), Origin.new(22))
      pair.item.y + pair.start.x
      ADM
    files = {"geom" => point, "pair" => pair}
    GenericProject.with_project(main, files) { |dir, capture| GenericProject.check(dir, capture.call) }
    generic_module_refusal(main.sub("Origin.new", "Point.new"), files, "expected Point")
  end

  it "resolves type and extent parameters before same-spelled private declarations" do
    library = "struct T\n def initialize(@x : Bool)\n end\nend\nstruct N\n def initialize(@x : Bool)\n end\nend\n" + EXPORTED_BATCH
    main = %(import "./types"\nBatch(Int32, 2).new(StaticArray(Int32, 2).new(42)).values[0])
    GenericProject.with_project(main, {"types" => library}) { |dir, capture| GenericProject.check(dir, capture.call) }
  end

  it "requires direct visibility for every type named in a helper signature" do
    bridge = <<-ADM
      import "./types"
      export def make() : Box(Int32) no alloc
        Box(Int32).new(42)
      end
      ADM
    files = {"types" => EXPORTED_BOX, "bridge" => bridge}
    generic_module_refusal(%(import "./bridge"\nmake().value), files, "type 'Box' is not visible")
    generic_module_refusal(%(import "./bridge"\nBox(Int32).new(42).value), files, "type 'Box' is not visible")
    generic_module_refusal(%(import "./types"\nBox(Int32).new(42).value),
      {"types" => EXPORTED_BOX.sub("export ", "") + "\nexport alias Visible = Int32"}, "type 'Box' is not visible")
  end

  it "shares the original through a diamond, while distinct declarations never merge" do
    left = %(import "./core"\nexport alias Left = Box(Int32))
    right = %(import "./core"\nexport alias Right = Box(Int32))
    main = <<-ADM
      import "./left"
      import "./right"
      q = Channel(Right).new(1)
      q.send(Left.new(42))
      q.receive.value
      ADM
    files = {"core" => EXPORTED_BOX, "left" => left, "right" => right}
    GenericProject.with_project(main, files) { |dir, capture| GenericProject.check(dir, capture.call) }
    generic_module_refusal(main.sub("Left.new", "Box(Int32).new"), files, "type 'Box' is not visible")
    separate = {"left"  => EXPORTED_BOX + "\nexport alias Left = Box(Int32)",
                "right" => EXPORTED_BOX + "\nexport alias Right = Box(Int32)"}
    files = {"bridge_a" => left.sub("./core", "./a"), "bridge_b" => right.sub("./core", "./b"),
             "a" => EXPORTED_BOX, "b" => EXPORTED_BOX}
    generic_module_refusal(main.sub("./left", "./bridge_a").sub("./right", "./bridge_b"), files, "expected Box")
    generic_module_refusal(main, separate, "ambiguous module type", "right")
  end

  it "keeps different generic headers local to separate files" do
    a = EXPORTED_BOX + "\nexport def first() : Int32\n Box(Int32).new(20).value\nend"
    b = EXPORTED_BOX.gsub(/\bT\b/, "U") + "\nexport def second() : Int32\n Box(Int32).new(22).value\nend"
    left = %(import "./a"\nexport def left() : Int32\n first()\nend)
    right = %(import "./b"\nexport def right() : Int32\n second()\nend)
    main = %(import "./left"\nimport "./right"\nleft() + right())
    GenericProject.with_project(main, {"left" => left, "right" => right, "a" => a, "b" => b}) do |dir, capture|
      snapshot = capture.call
      built = generic_module_index(snapshot)
      index = built.as(AdamasV2::ProjectNominalIndexed).snapshot
      slots = index.events.map { |event| index.slot_for_declaration(event.source_ref).not_nil! }
      slots.map(&.id).uniq.size.should eq(2)
      slots.map(&.generic_header.not_nil!.type_parameter_names).should eq([["T"], ["U"]])
      index.root_slot_named("Box").should be_nil
      slots.each do |slot|
        slot.contributions.size.should eq(1)
        path = slot.contributions.first.name_path_ref
        index.query_lexical_nominal_path(path, index.root_namespace_ref).should be_a(AdamasV2::ProjectNominalPathUnknown)
      end
      GenericProject.check(dir, snapshot)
    end
  end

  it "does not attach another file's enum base uncertainty to a clean generic struct" do
    other = "enum Box : UInt8\n One\nend"
    {"./a", "./b"}.each do |first|
      second = first == "./a" ? "./b" : "./a"
      main = %(import "#{first}"\nimport "#{second}"\n42)
      GenericProject.with_project(main, {"a" => other, "b" => EXPORTED_BOX}) do |_, capture|
        index = generic_module_index(capture.call).as(AdamasV2::ProjectNominalIndexed).snapshot
        states = index.events.to_h { |event| {File.basename(event.source_ref.unit_key.uri), event.state} }
        states["a.adm"].should eq(AdamasV2::NominalEventState::CompatibilityUnknown)
        states["b.adm"].should eq(AdamasV2::NominalEventState::Registered)
        index.root_slot_named("Box").should be_nil
      end
    end
  end

  it "keeps three identical headers distinct and still diagnoses a real same-file conflict" do
    main = %(import "./a"\nimport "./b"\nimport "./c"\n42)
    GenericProject.with_project(main, {"a" => EXPORTED_BOX, "b" => EXPORTED_BOX, "c" => EXPORTED_BOX}) do |dir, capture|
      index = generic_module_index(capture.call).as(AdamasV2::ProjectNominalIndexed).snapshot
      index.events.map(&.slot_id).compact.uniq.size.should eq(3)
      index.root_slot_named("Box").should be_nil

      File.write(File.join(dir, "c.adm"), EXPORTED_BOX + "\n" + EXPORTED_BOX.gsub(/\bT\b/, "U"))
      result = generic_module_index(capture.call).as(AdamasV2::ProjectNominalRejected)
      conflict = result.diagnostics.first.as(AdamasV2::ProjectNominalRegistrationDiagnostic)
      conflict.code.should eq(AdamasV2::NominalRegistrationError::GenericHeaderConflict)
      conflict.first_source_ref.unit_key.should eq(conflict.rejected_source_ref.unit_key)
      conflict.first_source_ref.unit_key.uri.should end_with("/c.adm")
    end
  end
end

describe "G6b copy and lifetime checks" do
  it "takes independent copies at task creation and buffered send across an imported worker" do
    worker = <<-ADM
      import "./types"
      export async def echo(row : Batch(Int32, 2)) : Batch(Int32, 2) no alloc
        row
      end
      ADM
    main = <<-ADM
      import "./types"
      import "./worker"
      scope do
        queue = Channel(Batch(Int32, 2)).new(1)
        row = Batch(Int32, 2).new(StaticArray(Int32, 2).new(21))
        job = echo(row)
        queue.send(row)
        row = Batch(Int32, 2).new(StaticArray(Int32, 2).new(0))
        message = queue.receive
        result = await job
        result.values[0] + message.values[1] + row.values[0]
      end
      ADM
    GenericProject.with_project(main, {"types" => EXPORTED_BATCH, "worker" => worker}) do |dir, capture|
      GenericProject.check(dir, capture.call)
    end
  end

  it "retains ordered arguments even when neither appears in the one-word payload" do
    tag = "export struct Tag(A, B)\n def initialize(@n : Int32)\n end\nend"
    main = <<-ADM
      import "./types"
      q = Channel(Tag(Int32, Bool)).new(1)
      q.send(Tag(Bool, Int32).new(42))
      42
      ADM
    generic_module_refusal(main, {"types" => tag}, "expected Tag")
  end

  it "checks every concrete demand including indirect, phantom and nested handle actuals" do
    types = EXPORTED_BOX + "\n" + EXPORTED_BATCH + "\nexport struct Tag(T)\n def initialize(@n : Int32)\n end\nend"
    {
      "Box(Task)", "Box(Channel(Int32))", "Box(Tuple(Int32, Task))",
      "Box(StaticArray(Channel(Int32), 2))", "Batch(Channel(Int32), 2)",
      "Box(Box(Task))", "Tag(Task)", "Box(Local)", "Box(Shared)",
    }.each do |demand|
      main = <<-ADM
        import "./types"
        struct Local
          def initialize(@q : Channel(Int32))
          end
        end
        alias Shared = Channel(Int32)
        valid = Box(Int32).new(42)
        q = Channel(#{demand}).new
        valid.value
        ADM
      generic_module_refusal(main, {"types" => types}, "cannot contain task or channel handles")
    end
  end

  it "keeps task-local buffers, loans and descriptor capabilities out of stored values" do
    {"BorrowedInt32", "BorrowedBytes", "ByteBuffer", "Slice(UInt8)", "Tuple(Int32, Slice(UInt8))"}.each do |arg|
      main = %(import "./types"\nq = Channel(Box(#{arg})).new\n42)
      generic_module_refusal(main, {"types" => EXPORTED_BOX}, "lacks a proven by-value layout", code: "NoAllocUnproven")
    end
    main = <<-ADM
      import "./types"
      q = Channel(Int32).new
      buf = StaticArray(UInt8, 2).uninitialized
      box = Box(StaticArray(UInt8, 2)).new(buf)
      42
      ADM
    generic_module_refusal(main, {"types" => EXPORTED_BOX}, "read buffer cannot be copied")
  end

  it "rejects private fields, public signatures containing private actuals and fixed forbidden storage even when unused" do
    hidden = "struct Secret\n def initialize(@n : Int32)\n end\nend\n"
    unused = %(import "./types"\n42)
    {
      EXPORTED_BOX.sub("@value : T", "@value : Secret"),
      EXPORTED_BOX.sub("value : T", "value : Secret"),
      EXPORTED_BOX + "\nexport alias Public = Box(Secret)",
      EXPORTED_BOX + "\nexport def take(value : Box(Secret)) : Int32\n 42\nend",
      EXPORTED_BOX + "\nexport struct Wrapped(T)\n def initialize(@x : Box(Secret))\n end\nend",
    }.each do |definition|
      generic_module_refusal(unused, {"types" => hidden + definition}, "private type 'Secret'", "types")
    end
    {"Channel(Int32)", "Task", "Tuple(T, Channel(T))", "StaticArray(Task, 2)"}.each do |bad|
      generic_module_refusal(unused, {"types" => EXPORTED_BOX.sub("@value : T", "@value : #{bad}")}, "cannot contain", "types")
    end
    {"ByteBuffer", "BorrowedInt32", "Slice(UInt8)", "Array(T)", "Unknown(T)"}.each do |bad|
      generic_module_refusal(unused, {"types" => EXPORTED_BOX.sub("@value : T", "@value : #{bad}")},
        "lacks a proven by-value layout", "types", "NoAllocUnproven")
    end
  end

  it "refuses handle-bearing worker results and keeps private handle wrappers subject to scope checks" do
    library = EXPORTED_BOX + "\nexport async def bad() : Box(Task) no alloc\n 0\nend"
    generic_module_refusal(%(import "./types"\n42), {"types" => library}, "cannot contain", "types")
    main = <<-ADM
      import "./types"
      struct Private(T)
        def initialize(@q : T)
        end
      end
      outer = Private(Channel(Box(Int32))).new(Channel(Box(Int32)).new)
      scope do
        outer = Private(Channel(Box(Int32))).new(Channel(Box(Int32)).new)
      end
      42
      ADM
    generic_module_refusal(main, {"types" => EXPORTED_BOX}, "outside its task scope")
  end
end

describe "G6b specialization across source revisions" do
  it "rechecks imported parameter roles, storage, visibility, readers and effects on recapture" do
    relay = <<-ADM
      import "./types"
      export struct Envelope(N, T)
        getter item : Batch(T, N)
        def initialize(@item : Batch(T, N))
        end
      end
      ADM
    main = <<-ADM
      import "./types"
      import "./relay"
      row = Envelope(2, Int32).new(Batch(Int32, 2).new(StaticArray(Int32, 2).new(21)))
      row.item.values[0] + row.item.values[1]
      ADM
    GenericProject.with_project(main, {"types" => EXPORTED_BATCH, "relay" => relay}) do |dir, capture|
      original = capture.call
      Dir.mkdir(File.join(dir, "initial"))
      GenericProject.check(File.join(dir, "initial"), original)
      path = File.join(dir, "types.adm")
      {
        {EXPORTED_BATCH.sub("Batch(T, N)", "Batch(N, T)"), "expected a type argument", "main"},
        {EXPORTED_BATCH.sub("getter values : T[N]", "getter values : Bool[N]"), "getter does not match", "types"},
        {EXPORTED_BATCH.sub("@values : ", "@extra : UInt64[32], @values : "), "exceeds 64 words", "types"},
        {EXPORTED_BATCH.sub("@values : ", "@q : Channel(T), @values : "), "cannot contain", "types"},
        {EXPORTED_BATCH.sub("export ", "") + "\nexport alias Visible = Int32", "is not visible", "relay"},
      }.each do |replacement, issue, file|
        File.write(path, replacement)
        GenericProject.check(dir, capture.call, issue: issue, file: file)
      end
      File.write(path, EXPORTED_BATCH.sub("\n  end", "\n    1\n  end"))
      GenericProject.check(dir, capture.call, issue: "executable initializer", file: "types", code: "NoAllocUnproven")
      GenericProject.check(dir, original)
    end
  end
end

describe "G6b imported generic async results" do
  {"debug", "release"}.each do |mode|
    it "preserves fields, typed failures, FIFO and cancellation without heap calls in native and replay #{mode}" do
      fixtures = File.expand_path("fixtures/hosted_scheduler", __DIR__)
      fixture = File.join(fixtures, "module_record_await")
      modules = {} of String => String
      errors, records = File.read(File.join(fixture, "types.adm")).split("export struct Reading", 2)
      modules["types.adm"] = errors + "export struct Reading(T)" +
                             records.sub("struct Summary", "struct Summary(T)").gsub("Int32", "T")
      %w(leaf.adm worker.adm).each do |name|
        modules[name] = File.read(File.join(fixture, name)).gsub(/\b(Reading|Summary)\b/) { |type| "#{type}(Int32)" }
      end
      GenericHost.check(mode, "c", File.read(File.join(fixture, "main.adm")),
        File.read(File.join(fixture, "combined.c")), modules: modules,
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(fixtures, "heap_observe.c"))
    end
  end
end

describe "G6b exported template contracts" do
  it "checks fixed extents, forwarded roles and constructor arity even in unused exports" do
    unused = %(import "./types"\n42)
    {
      {"StaticArray(T, 0)", "positive Int32 length"},
      {"T[65]", "positive Int32 length"},
      {"Batch(T, 0)", "positive Int32 length"},
      {"Batch(T)", "wrong number of type arguments"},
      {"Batch(T, Int32)", "expected a constant length"},
      {"Batch(1, 2)", "expected a type argument"},
      {"T(Int32)", "cannot be a type constructor"},
    }.each do |field, issue|
      types = EXPORTED_BATCH + "\n" + EXPORTED_BOX.sub("@value : T", "@value : #{field}")
      generic_module_refusal(unused, {"types" => types}, issue, "types")
    end
  end

  it "requires direct visibility for fixed names in an inferred getter result" do
    point = "export struct Point\n getter x : Int32\n def initialize(@x : Int32)\n end\nend"
    library = <<-ADM
      import "./point"
      export struct Pair(T)
        getter start : Point
        def initialize(@start : Point, @item : T)
        end
      end
      export def make() : Pair(Bool)
        Pair(Bool).new(Point.new(42), true)
      end
      ADM
    main = %(import "./library"\nmake().start.x)
    files = {"point" => point, "library" => library}
    generic_module_refusal(main, files, "type 'Point' is not visible")
    concrete = library.sub("Pair(T)", "Pair").sub("@item : T", "@item : Bool").gsub("Pair(Bool)", "Pair")
    generic_module_refusal(main, {"point" => point, "library" => concrete}, "type 'Point' is not visible")
    GenericProject.with_project(%(import "./point"\n) + main, files) do |dir, capture|
      GenericProject.check(dir, capture.call)
    end
  end
end
