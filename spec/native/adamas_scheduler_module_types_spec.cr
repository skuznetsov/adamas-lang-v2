require "../support/hosted_cleanup"

private TYPE_POINT = <<-ADM
  export struct Point
    getter x : Int32
    def initialize(@x : Int32)
    end
  end
  ADM

private TYPE_ERROR = "export enum Missing\n  Bad(code : Int32)\nend\n"
private TYPE_PARSE = <<-ADM
  import "./types"
  export def parse(x : Int32) : Point fails Missing no alloc
    if x < 0
      fail => Missing::Bad(x)
    end
    Point.new(x)
  end
  ADM

private TYPE_USE = <<-ADM
  import "./types"
  import "./parse"
  match parse(42)
  when ok(p) then p.x
  when Missing::Bad(x) then x
  end
  ADM

private def with_type_project(main, dependencies, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("module-types") do |dir|
    File.write(File.join(dir, "main.adm"), main)
    dependencies.each { |name, text| File.write(File.join(dir, "#{name}.adm"), text) }
    session = AdamasV2::SpecSupport::HostedCleanup.session(dir, project: true)
    capture = -> {
      snapshot = session.run(root_path: File.join(dir, "main.adm"))
      snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
      snapshot
    }
    yield dir, capture
  end
end

private def run_type_project(dir, snapshot, *, issue = nil, file = "main", code = "InvalidType")
  compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
  {"debug", "release"}.each do |mode|
    output = File.join(dir, issue ? "refused-#{mode}" : "build-#{mode}")
    result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
    if issue
      result.success?.should be_false, issue
      File.exists?(output).should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.to_s.should eq(code), diagnostic.message
      diagnostic.message.should contain(issue)
      unit = snapshot.sources.units.values.find { |u| u.canonical_absolute_path == File.join(dir, "#{file}.adm") }.not_nil!
      diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(unit.revision)
    else
      result.success?.should be_true, result.diagnostic.try(&.message)
      log = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: log, error: log).success?.should be_true, log.to_s
      log.to_s.should eq("VALUE 42\n")
    end
  end
end

describe "module value types and typed failures" do
  it "keeps one identity through a diamond and rechecks changed fields before publication" do
    types = TYPE_POINT + "\n" + TYPE_ERROR
    with_type_project(TYPE_USE, {"types" => types, "parse" => TYPE_PARSE}) do |dir, capture|
      original = capture.call
      path = File.join(dir, "types.adm")
      File.write(path, types.gsub("Int32", "Slice(UInt8)"))
      run_type_project(dir, capture.call, issue: "lacks a proven", file: "types", code: "NoAllocUnproven")
      File.write(path, types.sub("export enum", "enum"))
      run_type_project(dir, capture.call, issue: "not visible", file: "parse")
      File.write(path, types.sub("initialize(@x : Int32)", "initialize(@x : Int32)\n    Array(Int32).new"))
      run_type_project(dir, capture.call, issue: "initializer", file: "types", code: "NoAllocUnproven")
      run_type_project(dir, original)
    end
  end

  it "resolves an exported alias and a variant payload in their declaring scopes" do
    definitions = <<-ADM
      import "./point"
      export alias Position = Point
      export enum Token
        At(p : Position)
      end
      ADM
    main = <<-ADM
      import "./token"
      match Token::At(Position.new(42))
      when Token::At(p) then p.x
      end
      ADM
    files = {"point" => TYPE_POINT, "token" => definitions}
    with_type_project(main, files) { |dir, capture| run_type_project(dir, capture.call) }
    with_type_project(main.sub("Position.new", "Point.new"), files) do |dir, capture|
      run_type_project(dir, capture.call, issue: "not visible")
    end
  end

  it "requires the original signature types even when a caller only reads an inferred result" do
    bridge = "import \"./types\"\nexport def point() : Point\n  Point.new(42)\nend"
    files = {"types" => TYPE_POINT, "bridge" => bridge}
    main = "import \"./bridge\"\npoint().x"
    with_type_project(main, files) do |dir, capture|
      run_type_project(dir, capture.call, issue: "type 'Point' is not visible")
      File.write(File.join(dir, "main.adm"), "import \"./types\"\n" + main)
      run_type_project(dir, capture.call)
    end
  end

  it "keeps equal-layout types distinct through nested tuple interning" do
    library = TYPE_POINT + "\n" + <<-ADM
      export def take(pair : Tuple(Point, Int32)) : Int32
        pair[0].x
      end
      ADM
    bridge = <<-ADM
      import "./library"
      export alias Expected = Point
      export def forward(pair : Tuple(Expected, Int32)) : Int32
        take(pair)
      end
      ADM
    main = "import \"./bridge\"\n" + TYPE_POINT.sub("export ", "") + "\nforward({Point.new(42), 0})"
    with_type_project(main, {"library" => library, "bridge" => bridge}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "expected Tuple")
    end
  end

  it "separates disjoint private names and refuses conflicting visible declarations even if unused" do
    left = TYPE_POINT.sub("export ", "") + "\nexport alias Count = Int32\nexport def left() : Count\n  Point.new(20).x\nend"
    right = TYPE_POINT.sub("export ", "") + "\nexport def right() : Int32\n  Point.new(22).x\nend"
    main = "import \"./left\"\nimport \"./right\"\nleft() + right()"
    with_type_project(main, {"left" => left, "right" => right}) do |dir, capture|
      run_type_project(dir, capture.call)
      File.write(File.join(dir, "right.adm"), right + "\nexport alias Count = Int32\n")
      run_type_project(dir, capture.call, issue: "ambiguous module type", file: "right")
    end
  end

  it "rejects a private name anywhere in an exported layout or function signature" do
    [
      "export alias Public = Tuple(Int32, Missing)",
      "export enum Token\n  At(x : Missing)\nend",
      TYPE_POINT.gsub("Int32", "Missing"),
      "export def consume(x : Missing) : Int32\n  42\nend",
      "export def build() : Missing\n  Missing::Bad(1)\nend",
      "export def read() : Int32 fails Missing\n  42\nend",
    ].each do |bad|
      library = TYPE_ERROR.sub("export ", "") + bad
      with_type_project("import \"./library\"\n42", {"library" => library}) do |dir, capture|
        run_type_project(dir, capture.call, issue: "private type 'Missing'", file: "library")
      end
    end
  end

  it "rejects transitive, mismatched, incomplete and discarded failures" do
    files = {"types" => TYPE_POINT + "\n" + TYPE_ERROR, "parse" => TYPE_PARSE}
    indirect = TYPE_USE.sub("import \"./types\"\n", "")
    wrong = TYPE_USE.sub("match parse", "enum Other\n  Bad(code : Int32)\nend\nmatch parse")
    {
      indirect                                          => "not visible",
      wrong.sub("when Missing", "when Other")           => "wrong enum type",
      TYPE_USE.sub("when Missing::Bad(x) then x\n", "") => "non-exhaustive",
      "import \"./parse\"\nparse(42)\n42"               => "requires match or try",
    }.each do |main, message|
      with_type_project(main, files) { |dir, capture| run_type_project(dir, capture.call, issue: message) }
    end
  end

  it "does not admit a local error with the same name and layout as a hidden signature type" do
    library = TYPE_PARSE.sub(" : Point fails", " : Int32 fails").sub("Point.new(x)", "x")
    main = TYPE_USE.sub("import \"./types\"\n", TYPE_ERROR.sub("export ", "")).sub("p.x", "p")
    with_type_project(main, {"types" => TYPE_ERROR, "parse" => library}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "type 'Missing' is not visible")
    end
  end

  it "propagates a payload across synchronous frames and widens the error tag and padding" do
    bridge = <<-ADM
      import "./types"
      import "./parse"
      export enum Earlier
        Other(code : Int32, detail : Int32)
      end
      export def checked(x : Int32) : Point fails Earlier | Missing
        try parse(x)
      end
      export def answer(x : Int32) : Int32
        match checked(x)
        when ok(p) then p.x
        when Earlier::Other(code, detail) then 0
        when Missing::Bad(code) then 0 - code
        end
      end
      ADM
    main = "import \"./bridge\"\nanswer(-40) + answer(2)"
    files = {"types" => TYPE_POINT + "\n" + TYPE_ERROR, "parse" => TYPE_PARSE, "bridge" => bridge}
    with_type_project(main, files) { |dir, capture| run_type_project(dir, capture.call) }
  end

  it "matches nested imported error payloads and rejects an alias in the error domain" do
    details = "export enum Detail\n  At(index : Int32)\nend\n"
    outer = <<-ADM
      import "./details"
      export enum Fault
        Nested(why : Detail)
      end
      export def read() : Int32 fails Fault
        fail => Fault::Nested(Detail::At(42))
      end
      ADM
    main = <<-ADM
      import "./outer"
      import "./details"
      match read()
      when ok(x) then 0
      when Fault::Nested(Detail::At(index)) then index
      end
      ADM
    with_type_project(main, {"outer" => outer, "details" => details}) do |dir, capture|
      run_type_project(dir, capture.call)
      File.write(File.join(dir, "outer.adm"), outer.sub("why : Detail", "why : Reason") + "\nexport alias Reason = Detail")
      run_type_project(dir, capture.call, issue: "declared enum", file: "outer")
    end
  end

  it "counts nested errors even when child layouts were already resolved" do
    library = String.build do |io|
      io << "export enum E0\n  Empty\nend\n"
      1.upto(32) do |index|
        io << "export enum E#{index}\n  Wrap(inner : E#{index - 1})\nend\n"
      end
      io << "export def small() : Int32 fails E31\n  0\nend\n"
      io << "export def deep() : Int32 fails E32\n  0\nend\n"
    end
    with_type_project("import \"./errors\"\n42", {"errors" => library}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "nested enum depth limit", file: "errors")
    end
  end

  it "keeps an imported ordinary function synchronous even when its result is a task value type" do
    library = TYPE_POINT + "\nexport def point() : Point\n  Point.new(42)\nend"
    main = "import \"./library\"\njob = spawn point()\njob.join.x"
    with_type_project(main, {"library" => library}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "module helper cannot be spawned")
    end
  end

  it "does not silently change an ordinary C entry to the scheduler status ABI" do
    main = "import \"./types\"\nfun example() : Int32 no alloc\n  Point.new(42).x\nend"
    with_type_project(main, {"types" => TYPE_POINT}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "scheduled C entry")
    end
  end

  it "checks unused definitions and keeps invalid layouts out of the whole invocation" do
    {
      "export alias Loop = Loop"                                                             => "recursive",
      "export alias Jobs = Tuple(Task, Int32)"                                               => "cannot contain",
      "export enum Packet\n  Next(value : Packet)\nend"                                      => "recursive",
      TYPE_ERROR + "\nexport def wrong() : Int32 fails Missing | Missing\n  42\nend"         => "duplicate error",
      TYPE_ERROR + "export alias E = Missing\nexport def wrong() : Int32 fails E\n  42\nend" => "declared enum",
    }.each do |library, message|
      with_type_project("import \"./library\"\n42", {"library" => library}) do |dir, capture|
        run_type_project(dir, capture.call, issue: message, file: "library")
      end
    end
    with_type_project("import \"./library\"\n42", {"library" => TYPE_POINT + "\nclass Builder\nend"}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "reference type 'Builder'", file: "library", code: "NoAllocUnproven")
    end
    library = TYPE_POINT + "\ndef unused() : Int32\n  Array(Int32).new\n  0\nend"
    with_type_project("import \"./library\"\n42", {"library" => library}) do |dir, capture|
      run_type_project(dir, capture.call, issue: "lacks a proven", file: "library", code: "NoAllocUnproven")
    end
  end
end
