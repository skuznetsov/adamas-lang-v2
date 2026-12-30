require "../support/hosted_cleanup"

private SLICE_MODULE_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def slice_module_root(call = "decode(buffer.slice(0, n), 0)", prelude = "")
  <<-ADM
    import "./decoder"
    #{prelude}
    fun read_part(feed : BorrowedInt32) : Int32 no alloc
      buffer = StaticArray(UInt8, 16).uninitialized
      n = await feed.read_into(buffer)
      #{call}
    end
    ADM
end

private def slice_module_decoder(body = "v[i]")
  "export def decode(v : Slice(UInt8), i : Int32) : Int32\n  #{body}\nend\n"
end

private def with_slice_project(root, files, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("slice-module") do |dir|
    File.write(File.join(dir, "main.adm"), root)
    files.each { |name, source| File.write(File.join(dir, name), source) }
    session = AdamasV2::SpecSupport::HostedCleanup.session(dir, project: true)
    yield dir, session
  end
end

private def slice_capture(dir, session)
  snapshot = session.run(root_path: File.join(dir, "main.adm"))
  snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
  snapshot
end

private def refuse_slice_module(dir, snapshot, file, reason, *, profile = false, code = "InvalidType", expression = nil)
  manifest = AdamasV2::SpecSupport.toolchain_manifest_path
  compiler = AdamasV2::NativeSliceCompiler.new(manifest, scheduler_profile: profile)
  revision = snapshot.sources.units.values.find { |u| u.canonical_absolute_path == File.join(dir, file) }.not_nil!.revision
  {"debug", "release"}.each do |mode|
    output = File.join(dir, "invalid-#{mode}")
    result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
    result.success?.should be_false, reason
    File.exists?(output).should be_false
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.to_s.should eq(code), diagnostic.message
    diagnostic.message.should contain(reason)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.validate_for!(revision)
    span.end_byte.should be > span.start_byte
    if expression
      String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(expression)
    end
  end
end

describe "borrowed slices across explicit Adamas imports" do
  {"debug", "release"}.each do |mode|
    it "checks relative bounds, EOF and refills around temporary borrows through a diamond in #{mode}" do
      fixture = File.join(SLICE_MODULE_FIXTURES, "slice_reader")
      sum, rest = File.read("#{fixture}.adm").split("def window_sum", 2)
      decoder, entry = rest.split("fun slice_reader", 2)
      modules = {
        "sum.adm"     => "export #{sum}",
        "decoder.adm" => "import \"./sum\"\nexport def window_sum#{decoder.gsub(/^def /m, "export def ")}",
      }
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        "import \"./decoder\"\nimport \"./sum\"\nfun slice_reader#{entry}", File.read("#{fixture}.c"),
        modules: modules, scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SLICE_MODULE_FIXTURES, "heap_observe.c"))
    end

    it "keeps FIFO turns, live pool lookup and cancellation inside imported loops in #{mode}" do
      fixture = File.join(SLICE_MODULE_FIXTURES, "slice_move")
      helpers, entry = File.read("#{fixture}.adm").split("fun slice_move", 2)
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        "import \"./loops\"\nfun slice_move#{entry}", File.read("#{fixture}.c"),
        modules: {"loops.adm" => helpers.gsub(/^def /m, "export def ")},
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SLICE_MODULE_FIXTURES, "heap_observe.c"))
    end

    it "checks nested multi-view calls, private names, typed worker errors and observation in #{mode}" do
      fixture = File.join(SLICE_MODULE_FIXTURES, "slice_reports")
      types, body = File.read("#{fixture}.adm").split("def pair_value", 2)
      leaf, body = body.split("def decode_pair", 2)
      decoder, workers = body.split("async def packets", 2)
      # Two distinct pair_value definitions are active at once. Neither
      # local lookup nor recursion detection may use spelling alone.
      root = <<-ADM
        import "./decoder"
        #{types}
        def pair_value(a : Slice(UInt8), b : Slice(UInt8)) : Tuple(Int32, Bool)
          decode_pair(a, b)
        end
        async def packets#{workers.sub("decode_pair(", "pair_value(")}
        ADM
      modules = {
        "decoder.adm" => "import \"./leaf\"\nexport def decode_pair#{decoder}",
        "leaf.adm"    => "export def pair_value#{leaf}",
      }
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", root, File.read("#{fixture}.c"),
        modules: modules, scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SLICE_MODULE_FIXTURES, "heap_observe.c"))
    end
  end

  it "checks a changed private leaf behind an unchanged interface without reopening the old capture" do
    decoder = "import \"./leaf\"\n" + slice_module_decoder("first(v.slice(i))")
    leaf = <<-ADM
      def step(part : Slice(UInt8)) : Int32
        part[0]
      end
      export def first(part : Slice(UInt8)) : Int32
        step(part)
      end
      ADM
    with_slice_project(slice_module_root, {"decoder.adm" => decoder, "leaf.adm" => leaf}) do |dir, session|
      original = slice_capture(dir, session)
      path = File.join(dir, "leaf.adm")
      File.write(path, leaf.sub("part[0]", "if false\n    Array(Int32).new\n  end\n  part[0]"))
      changed = slice_capture(dir, session)
      File.write(path, leaf.sub("part[0]", "part"))
      escape = slice_capture(dir, session)
      File.write(path, leaf.sub("export def", "def"))
      hidden = slice_capture(dir, session)
      refuse_slice_module(dir, changed, "leaf.adm", "decode -> first -> step", code: "NoAllocUnproven", expression: "Array(Int32)")
      refuse_slice_module(dir, escape, "leaf.adm", "cannot escape", expression: "part")
      refuse_slice_module(dir, hidden, "decoder.adm", "not visible", expression: "first(v.slice(i))")
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
      result = compiler.compile(original, File.join(dir, "original"), AdamasV2::PinnedCrystalProfileLock::TARGET, "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
    end
  end

  {
    {"v", "cannot escape"},
    {"pair = {v, i}\ni", "cannot escape"},
    {"v[0] = 3\ni", "read-only"},
    {"yield_now()\ni", "cannot perform scheduler operations"},
    {"ch = Channel(Int32).new(1)\nch.send(v)\ni", "cannot perform scheduler operations"},
    {"child = spawn do\n  v[i]\nend\nchild.join", "cannot perform scheduler operations"},
    {"decode(v, i)", "recursive byte slice helper"},
  }.each do |body, reason|
    it "checks the unused dependency body containing #{body.lines.first}" do
      with_slice_project(slice_module_root("n"), {"decoder.adm" => slice_module_decoder(body)}) do |dir, session|
        refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", reason)
      end
    end
  end

  {
    {"decode(buffer.slice, await feed.read_into(buffer))", "while a byte slice is borrowed"},
    {"v = buffer.slice\nawait feed.read_into(buffer)\ndecode(v, 0)", "while a byte slice is borrowed"},
    {"v = buffer.slice\nchild = spawn do\n  decode(v, 0)\nend\nchild.join", "cannot be captured"},
    {"child = spawn decode(buffer.slice, 0)\nchild.join", "cannot be spawned"},
  }.each do |body, reason|
    it "enforces caller lifetime at the import boundary for #{reason}" do
      with_slice_project(slice_module_root(body), {"decoder.adm" => slice_module_decoder}) do |dir, session|
        refuse_slice_module(dir, slice_capture(dir, session), "main.adm", reason)
      end
    end
  end

  it "rejects transitive, reverse and sibling lookup, even in dead bodies" do
    dep = slice_module_decoder.sub("decode", "leaf")
    transitive = "import \"./leaf\"\n" + slice_module_decoder("leaf(v, i)")
    root = slice_module_root("leaf(buffer.slice, 0)")
    with_slice_project(root, {"decoder.adm" => transitive, "leaf.adm" => dep}) do |dir, session|
      refuse_slice_module(dir, slice_capture(dir, session), "main.adm", "not visible")
    end
    {dep.sub("export def", "def"), "import \"./leaf\""}.each do |prelude|
      files = {"decoder.adm" => slice_module_decoder("leaf(v, i)")}
      files["leaf.adm"] = dep if prelude.starts_with?("import")
      with_slice_project(slice_module_root("n", prelude), files) do |dir, session|
        refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", "not visible")
      end
    end
  end

  it "rejects a collision even when the caller never uses the spelling" do
    files = {"decoder.adm" => slice_module_decoder, "second.adm" => slice_module_decoder}
    with_slice_project(slice_module_root("n", "import \"./second\""), files) do |dir, session|
      refuse_slice_module(dir, slice_capture(dir, session), "second.adm", "ambiguous module function")
    end
  end

  it "does not treat a root worker as a dependency's helper" do
    worker = "async def pick(i : Int32) : Int32\n  i\nend"
    with_slice_project(slice_module_root("n", worker), {"decoder.adm" => slice_module_decoder("pick(i)")}) do |dir, session|
      refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", "cannot perform scheduler operations", expression: "pick(i)")
    end
  end

  it "rejects a dormant private allocation even if a same-named root helper was checked" do
    local = "def step(v : Slice(UInt8)) : Int32\n  v.size\nend"
    unused = local.sub("v.size", "if false\n    Array(Int32).new\n  end\n  v.size")
    with_slice_project(slice_module_root("step(buffer.slice)", local),
      {"decoder.adm" => slice_module_decoder + unused}) do |dir, session|
      refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", "step: 'Array'",
        code: "NoAllocUnproven", expression: "Array(Int32)")
    end
  end

  {
    {"fun extra() : Int32 no alloc\n  1\nend", "only the root module"},
    {"def extra(x : Int32) : Int32\n  x\nend", "requires a Slice(UInt8) helper"},
    {"async def extra(v : Slice(UInt8)) : Int32\n  v.size\nend", "ordinary synchronous helper"},
    {"def extra(v : Slice(UInt8), f : BorrowedInt32) : Int32\n  v.size\nend", "cannot accept handles"},
    {"def extra(v : Slice(UInt8)) : Int32 fails Int32\n  fail => 1\nend", "synchronous byte slice helpers"},
    {"42", "synchronous byte slice helpers"},
  }.each do |extra, reason|
    it "rejects a dependency with #{extra.lines.first}" do
      with_slice_project(slice_module_root, {"decoder.adm" => slice_module_decoder + extra}) do |dir, session|
        refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", reason)
      end
    end
  end

  it "does not leak an interned root type or alias into a dependency" do
    with_slice_project(slice_module_root("n", "alias Index = Int32"),
      {"decoder.adm" => slice_module_decoder.sub("i : Int32", "i : Index")}) do |dir, session|
      refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", "root type is not visible")
    end
  end

  it "keeps borrowed views out of return and channel layouts across files" do
    {slice_module_decoder("v").sub(") : Int32", ") : Slice(UInt8)"),
     slice_module_decoder.sub("i : Int32", "i : Channel(Slice(UInt8))")}.each do |decl|
      with_slice_project(slice_module_root("n"), {"decoder.adm" => decl}) do |dir, session|
        refuse_slice_module(dir, slice_capture(dir, session), "decoder.adm", "'Slice' lacks a proven by-value layout",
          code: "NoAllocUnproven", expression: "Slice(UInt8)")
      end
    end
  end

  it "refuses single-source profile metadata for imported PCs" do
    with_slice_project(slice_module_root, {"decoder.adm" => slice_module_decoder}) do |dir, session|
      refuse_slice_module(dir, slice_capture(dir, session), "main.adm", "maps source lines",
        profile: true, code: "UnsupportedSyntax")
    end
  end
end
