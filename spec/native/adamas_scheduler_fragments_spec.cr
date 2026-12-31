require "../support/hosted_cleanup"

private alias FragmentContract = AdamasV2::SpecSupport::HostedCleanup
private FRAGMENT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def fragment_fixture(name : String) : String
  File.read(File.join(FRAGMENT_FIXTURES, name))
end

describe "streaming record and CSV fragments" do
  if ENV["ADAMAS_TEST_GIB_STREAM"]? == "1"
    it "keeps scanning a pipe past the largest diagnostic offset" do
      FragmentContract.check("release", "c", fragment_fixture("fragment_offset.adm"), fragment_fixture("fragment_offset.c"),
        interposer: File.join(FRAGMENT_FIXTURES, "heap_observe.c"))
    end
  end

  {"debug", "release"}.each do |mode|
    it "validates each byte of MiB-sized records and fields in #{mode}" do
      FragmentContract.check(mode, "c", fragment_fixture("long_fragments.adm"), fragment_fixture("long_fragments.c"),
        interposer: File.join(FRAGMENT_FIXTURES, "heap_observe.c"))
    end

    {"record", "csv"}.each do |kind|
      {1, 2, 5, 12}.each do |capacity|
        it "resumes #{kind} with #{capacity} bytes across pipe and replay partitions in #{mode}" do
          # Compare against the complete-input oracle with its capacity
          # above the entire short corpus. Break after the first loan,
          # including inside an escape or while a CR displaces a byte.
          source = fragment_fixture("#{kind}_fragments.adm").sub(/UInt8, \d+/, "UInt8, #{capacity}")
          client = fragment_fixture("#{kind}_stream.c")
            .sub(/#define CAPACITY \d+/, "#define CAPACITY 64")
            .gsub("#{kind}_stream", "#{kind}_fragments")
            .gsub("#{kind.upcase}_STREAM", "#{kind.upcase}_FRAGMENTS")
          FragmentContract.check(mode, "c", source, client, scheduler_selectors: [] of Int32,
            replay: true, compare_native: true, interposer: File.join(FRAGMENT_FIXTURES, "heap_observe.c"))
        end
      end
    end

    it "switches from complete records to CSV fragments without dropping the buffered prefix in #{mode}" do
      source = fragment_fixture("record_position.adm")
        .sub(/  first_end = try await.*?^  result$/m, <<-ADM)
          length = 0
          try await feed.each_csv_fragment(buffer, meta_end) do |part, field_end, row_end|
            length += part.size
            if field_end
              result = result * 10 + length + 1
              length = 0
            end
          end
          result
          ADM
      FragmentContract.check(mode, "c", source, fragment_fixture("record_position.c"), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(FRAGMENT_FIXTURES, "heap_observe.c"))
    end

    it "preserves live loans, late failures and cancellation across pool relocation in #{mode}" do
      source = fragment_fixture("csv_resume.adm")
        .sub(/  try await feed.each_csv_row.*?^  total \+/m, <<-ADM)
          try await feed.each_csv_fragment(buffer) do |part, field_end, row_end|
            if first
              first = false
              gate.receive
            end
            if mode == 6 && (field_end || row_end)
              return 600
            end
            if mode == 7 && part.size > 0
              return part[0]
            end
            i = 0
            while i < part.size
              total += part[i]
              i += 1
            end
            if field_end
              total += 1000
            end
            if row_end
              total += 10000
            end
          end
          total +
          ADM
      client = fragment_fixture("csv_resume.c")
        .sub(/    check\("", "".*?    return 0;/m, <<-'C')
            check("\"1\"", "\"2\",3\r\n", 0, 0, 12000 + '1' + '"' + '2' + '3', 5);
            check("\"1\"", "\"2\",3\r\n", 1, 0, 77, 2);
            check("\"", "2\"\n", 1, 0, 77, 2);
            check("\"A", "\"x", 2, 0, 0, 4);
            check("\"A", "\"x", 6, 0, -203, 4);
            check("\"A", "\r\n", 6, 0, -304, 5);
            check("\"A", "\r\n", 6, EIO, -1000 - EIO * 10 - 4, 5);
            check("A\r", "", 6, EIO, -1000 - EIO * 10 - 2, 5);
            check("A\"", "", 7, 0, 'A', 2);
            return 0;
          C
      FragmentContract.check(mode, "c", source, client, scheduler_selectors: [] of Int32,
        replay: true, interposer: File.join(FRAGMENT_FIXTURES, "heap_observe.c"))
    end
  end

  {
    {"|part, field_end, row_end|", "|part, field_end|", "completion flag"},
    {"break", "return part", "cannot escape"},
    {"break", "part[0] = 1", "read-only"},
    {"break", "row_end = true", "read-only"},
    {"break", "await feed.read_into(buffer)", "while a byte slice is borrowed"},
    {"break", "feed.await_bytes(1)", "cannot read the descriptor"},
    {"break", "task = spawn do\npart.size\nend\ntask.join", "cannot be captured"},
    {"break", "digest += buffer.size", "reserved read buffer"},
    {"each_csv_fragment(buffer, csv_pos)", "each_csv_row(buffer, csv_pos)", "original framing method"},
  }.each do |from, to, reason|
    it "rejects #{to.lines.first} in a fragment worker" do
      source = fragment_fixture("csv_fragments.adm").gsub(" no alloc", "")
      FragmentContract.refuse_descriptor(source.sub(from, to), reason)
    end
  end

  {
    {"copy = csv_pos", "cannot escape"},
    {"await feed.read_into(buffer)", "invalidated"},
    {"try await feed.each_csv_fragment(buffer, csv_pos) do |p, f, r|\nbreak\nend", "consumed"},
    {"task = spawn do\ncsv_pos\nend\ntask.join", "cannot escape"},
  }.each do |extra, reason|
    it "rejects #{extra.lines.first} before fragment resume" do
      source = fragment_fixture("csv_fragments.adm").gsub(" no alloc", "")
      resume = "try await feed.each_csv_fragment(buffer, csv_pos)"
      FragmentContract.refuse_descriptor(source.sub(resume, "#{extra}\n  #{resume}"), reason)
    end
  end

  it "cannot replace the separator of a pending raw record" do
    source = fragment_fixture("record_fragments.adm").gsub(" no alloc", "")
    FragmentContract.refuse_descriptor(source.sub("buffer, record_pos", "buffer, 42_u8, record_pos"), "one fixed read buffer")
  end
end
