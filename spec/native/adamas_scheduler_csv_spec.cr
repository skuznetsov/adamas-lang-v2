require "../support/hosted_cleanup"

private alias CsvContract = AdamasV2::SpecSupport::HostedCleanup
private CSV_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def csv_program : String
  <<-ADM
    async def count_csv(feed : BorrowedInt32) : Int32 fails CsvError
      buffer = StaticArray(UInt8, 12).uninitialized
      count = 0
      try await feed.each_csv_row(buffer) do |row|
        row.each do |field|
          count += field.size + 1
        end
      end
      count
    end

    fun csv_count(feed : BorrowedInt32) : Int32
      scope do
        match await count_csv(feed)
        when ok(n) then n
        when CsvError::TooLong(limit) then 0 - limit
        when CsvError::Failed(code, got) then 0 - code - got
        when CsvError::Invalid(offset) then 0 - 100 - offset
        when CsvError::Unclosed(offset) then 0 - 200 - offset
        end
      end
    end
    ADM
end

describe "bounded streaming CSV" do
  {"debug", "release"}.each do |mode|
    {1, 5, 12}.each do |capacity|
      it "decodes complete rows on native pipes and replay partitions in #{mode} with #{capacity} bytes" do
        CsvContract.check(mode, "c", File.read(File.join(CSV_FIXTURES, "csv_stream.adm")).sub("UInt8, 12", "UInt8, #{capacity}"),
          File.read(File.join(CSV_FIXTURES, "csv_stream.c")).sub("#define CAPACITY 12", "#define CAPACITY #{capacity}"), scheduler_selectors: [] of Int32,
          replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
      end
    end

    {4097, 16377, 16384}.each do |capacity|
      it "shares #{capacity} bytes with FIFOs and resumes a wide row in #{mode}" do
        source = File.read(File.join(CSV_FIXTURES, "csv_capacity.adm")).sub("UInt8, 16384", "UInt8, #{capacity}")
        client = File.read(File.join(CSV_FIXTURES, "csv_capacity.c")).sub("#define CAPACITY 16384", "#define CAPACITY #{capacity}")
        CsvContract.check(mode, "c", source, client, scheduler_selectors: [] of Int32,
          replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
      end
    end

    it "keeps CSV errors, cancellation and relocation observable in #{mode}" do
      CsvContract.check(mode, "c", File.read(File.join(CSV_FIXTURES, "csv_resume.adm")),
        File.read(File.join(CSV_FIXTURES, "csv_resume.c")), scheduler_selectors: [] of Int32,
        replay: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
    end
  end

  {
    {"return field", "cannot escape"},
    {"return row", "cannot escape"},
    {"saved = row", "cannot escape"},
    {"row = field", "read-only"},
    {"field[0] = 1", "read-only"},
    {"other = spawn do\nrow.each do |part|\npart.size\nend\n1\nend\nother.join", "CSV row cannot be captured"},
    {"task = spawn do\nfield.size\nend\ntask.join", "cannot be captured"},
    {"await feed.read_into(buffer)", "while a byte slice is borrowed"},
    {"feed.await_bytes(1)", "cannot read the descriptor"},
    {"count += buffer.size", "reserved read buffer"},
    {"try await feed.each_csv_row(buffer) do |next_row|\n1\nend", "while a byte slice is borrowed"},
  }.each do |body, reason|
    it "refuses #{body.lines.first} inside a CSV loan" do
      CsvContract.refuse_descriptor(csv_program.sub("count += field.size + 1", body), reason)
    end
  end

  it "refuses a view of the old prefix used after the loop" do
    source = csv_program.sub("count = 0", "held = buffer.slice\ncount = 0").sub("\n  count\n", "\n  count + held.size\n")
    CsvContract.refuse_descriptor(source, "while a byte slice is borrowed")
  end

  {
    {"try await", "await", "try await statement"},
    {"each_csv_row(buffer)", "each_csv_row(buffer.slice)", "one fixed read buffer"},
    {"|row|", "|row, extra|", "one row parameter"},
    {"row.each do", "row.each(1) do", "no arguments"},
    {"|field|", "|field, extra|", "one byte slice parameter"},
  }.each do |from, to, reason|
    it "rejects invalid CSV syntax or loans when replacing #{from} with #{to}" do
      CsvContract.refuse_descriptor(csv_program.sub(from, to), reason)
    end
  end

  it "requires the intrinsic CSV error domain" do
    shadow = "enum CsvError\nTooLong(limit : Int32)\nFailed(code : Int32, got : Int32)\nInvalid(i : Int32)\nUnclosed(i : Int32)\nend\n"
    CsvContract.refuse_descriptor(shadow + csv_program, "built-in CsvError")
  end
end

describe "G6m record loop continuations" do
  it "reuses the prefix after its final read and preserves CSV rows, errors and replay" do
    body = <<-ADM
      match "X".encode_into(buffer)
      when ok(size) then yield_now()
      else return -1
      end
      prefix = buffer.slice
      digest = 0
      while true
        digest = prefix[0] - 88
        try await feed.each_csv_row(buffer) do |row|
          row.each do |field|
            digest = append_csv_field(digest, field)
            next
          end
          digest = digest * 10 + 9
          next
        end
        break
      end
      digest
      ADM
    source = File.read(File.join(CSV_FIXTURES, "csv_stream.adm")).sub(/  digest = 0.*?\n  digest\n/m, body + "\n")
    CsvContract.refuse_descriptor(source.sub("break", "next"), "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

describe "G6n CSV row and field scopes" do
  it "reuses the old prefix for a row and shadows the row inside field iteration" do
    source = File.read(File.join(CSV_FIXTURES, "csv_stream.adm"))
      .sub("digest = 0", "field = buffer.slice\ndigest = field.size")
      .sub("|row|", "|field|").sub("row.each", "field.each")
    CsvContract.refuse_descriptor(source.sub("\n  digest\n", "\n  digest + field.size\n"), "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

private def scoped_csv_source
  body = <<-ADM
    match "X".encode_into(buffer)
    when ok(size) then yield_now()
    else return -1
    end
    prefix = buffer.slice
    digest = 0
    while true
      digest = prefix[0] - 88
      scope do
        position = try await feed.each_csv_row(buffer) do |row|
          row.each do |field|
            digest = append_csv_field(digest, field)
          end
          digest = digest * 10 + 9
        end
        break
      end
    end
    digest
    ADM
  File.read(File.join(CSV_FIXTURES, "csv_stream.adm")).sub(/  digest = 0.*?\n  digest\n/m, body + "\n")
end

describe "G6o cancellation across a record loop" do
  it "distinguishes a scoped break from a cancellation inside an assigned CSV read" do
    source = scoped_csv_source
    CsvContract.refuse_descriptor(source.sub("digest = digest * 10 + 9", "scope.cancel"), "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

describe "G6p reachability inside assigned record reads" do
  it "keeps a live cancellation through both cursors and ignores it after next" do
    field = <<-ADM
      if false
        scope.cancel
      end
      digest = append_csv_field(digest, field)
      next
      scope.cancel
      ADM
    source = scoped_csv_source.sub("digest = append_csv_field(digest, field)", field)
    CsvContract.refuse_descriptor(source.sub("if false", "if field.size > 0"), "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

describe "G6q known locals across record and field deliveries" do
  it "uses an invariant cancel guard but invalidates it on a later field write" do
    field = <<-ADM
      if stopped
        scope.cancel
      end
      digest = append_csv_field(digest, field)
      ADM
    source = scoped_csv_source.sub("prefix = buffer.slice", "stopped = false\nprefix = buffer.slice")
      .sub("digest = append_csv_field(digest, field)", field)
    changed = source.sub("digest = append_csv_field(digest, field)", "stopped = true")
    CsvContract.refuse_descriptor(changed, "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

describe "G6r branch facts across record and field deliveries" do
  it "keeps cancellation when the field length can reach the inner endpoint" do
    field = <<-ADM
      width = field.size
      if width > 0
        if width < 1
          scope.cancel
        end
      end
      digest = append_csv_field(digest, field)
      ADM
    source = scoped_csv_source.sub("digest = append_csv_field(digest, field)", field)
    CsvContract.refuse_descriptor(source.sub("width < 1", "width <= 1"), "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

describe "G6s comparisons inside assigned record reads" do
  it "distinguishes a contradictory cancellation from a reachable one across both cursors" do
    field = <<-ADM
      width = field.size
      if width > digest
        if digest >= width
          scope.cancel
        end
      end
      digest = append_csv_field(digest, field)
      ADM
    source = scoped_csv_source.sub("digest = append_csv_field(digest, field)", field)
    CsvContract.refuse_descriptor(source.sub("digest >= width", "digest < width"), "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end

describe "G6t saved guards in streaming fields" do
  it "keeps a feasible cancellation across both cursors after a source write" do
    field = <<-ADM
      width = field.size
      wider = width > digest
      if wider && digest >= width
        scope.cancel
      end
      digest = append_csv_field(digest, field)
      ADM
    source = scoped_csv_source.sub("digest = append_csv_field(digest, field)", field)
    changed = source.sub("if wider", "width = digest\nif wider")
    CsvContract.refuse_descriptor(changed, "while a byte slice is borrowed")
    CsvContract.check("release", "c", source, File.read(File.join(CSV_FIXTURES, "csv_stream.c")),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true, interposer: File.join(CSV_FIXTURES, "heap_observe.c"))
  end
end
