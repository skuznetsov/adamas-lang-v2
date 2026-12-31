require "../support/hosted_cleanup"

private alias PositionContract = AdamasV2::SpecSupport::HostedCleanup
private POSITION_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def position_program : String
  <<-ADM
    async def read_header(feed : BorrowedInt32, other : BorrowedInt32) : Int32 fails (RecordError | BufferError | ExactReadError)
      buffer = StaticArray(UInt8, 8).uninitialized
      count = 0
      pos = try await feed.each_line(buffer) do |line|
        count += line.size
        break
      end
      sleep_ms(1)
      try await feed.each_line(buffer, pos) do |line|
        count += line.size
      end
      count
    end

    fun headers(feed : BorrowedInt32, other : BorrowedInt32) : Int32
      scope do
        match await read_header(feed, other)
        when ok(n) then n
        else -1
        end
      end
    end
    ADM
end

describe "resumable record loops" do
  {"debug", "release"}.each do |mode|
    it "resumes a packet across line, raw and CSV boundaries in #{mode}" do
      PositionContract.check(mode, "c", File.read(File.join(POSITION_FIXTURES, "record_position.adm")),
        File.read(File.join(POSITION_FIXTURES, "record_position.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(POSITION_FIXTURES, "heap_observe.c"))
    end

    it "keeps the suffix through cancellation and pool relocation in #{mode}" do
      # Park with the position live. The older sibling is cancelled, so
      # the reservation moves before the worker resumes in a new loop.
      source = File.read(File.join(POSITION_FIXTURES, "record_resume.adm"))
        .sub(/  first = true.*?    if line.size == 0/m, <<-ADM)
          saved = try await feed.each_line(buffer) do |head|
            if head.size > 0
              total += try parse_int(head)
            end
            break
          end
          gate.receive
          try await feed.each_line(buffer, saved) do |line|
            if line.size == 0
          ADM
      client = File.read(File.join(POSITION_FIXTURES, "record_resume.c"))
        .sub(/    check\("", "".*?    return 0;/m, <<-'C')
            check("1\n23\n4", "5\n", 0, 0, 69);
            check("1\n23\n4", "5\n", 1, 0, 77);
            check("1\n1234", "567", 2, 0, 0);
            check("1\n1234", "567", 3, 0, -6);
            check("1\n23\n4", "5", 5, EIO, -1000 - EIO * 10 - 2);
            return 0;
          C
      PositionContract.check(mode, "c", source, client, scheduler_selectors: [] of Int32,
        replay: true, interposer: File.join(POSITION_FIXTURES, "heap_observe.c"))
    end
  end

  {
    {"copy = pos", "cannot escape"},
    {"return pos", "cannot escape"},
    {"task = spawn do\npos\nend\ntask.join", "cannot escape"},
    {"await other.read_into(buffer)", "invalidated"},
    {"try await other.read_exactly_into(buffer, 2)", "invalidated"},
    {"feed.await_bytes(1)", "invalidated"},
    {"try \"ok\".encode_into(buffer)", "invalidated"},
    {"try format_into(buffer, 42)", "invalidated"},
    {"if count == 0\nawait other.read_into(buffer)\nend", "invalidated"},
    {"try await feed.each_line(buffer, pos) do |x|\nbreak\nend", "consumed"},
    {"try await other.each_line(buffer) do |x|\nbreak\nend", "invalidated"},
    {"try await other.each_line(buffer, pos) do |x|\nbreak\nend", "original descriptor"},
    {"while count > 0\ntry await feed.each_line(buffer, pos) do |x|\nbreak\nend\nend", "nested loop"},
    {"pos = try await feed.each_line(buffer, pos) do |x|\nbreak\nend", "fresh local"},
  }.each do |intervening, reason|
    it "rejects #{intervening.lines.first} before resume" do
      PositionContract.refuse_descriptor(position_program.sub("sleep_ms(1)", intervening), reason)
    end
  end
end
