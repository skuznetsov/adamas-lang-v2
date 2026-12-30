require "../support/hosted_cleanup"

private SLICE_CONTRACT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def slice_program(body : String, helpers = "") : String
  <<-ADM
    #{helpers}
    fun slice_check(feed : BorrowedInt32) : Int32 no alloc
      buffer = StaticArray(UInt8, 16).uninitialized
      n = await feed.read_into(buffer)
      #{body}
    end
    ADM
end

describe "task-local byte slice lifetime" do
  {"debug", "release"}.each do |mode|
    it "decodes two views per iteration and propagates typed errors in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(SLICE_CONTRACT_FIXTURES, "slice_reports.adm")),
        File.read(File.join(SLICE_CONTRACT_FIXTURES, "slice_reports.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SLICE_CONTRACT_FIXTURES, "heap_observe.c"))
    end
  end

  helper = <<-ADM
    def decode(view : Slice(UInt8), i : Int32) : Int32 no alloc
      view[i]
    end
    ADM

  {
    "view = buffer.slice\nawait feed.read_into(buffer)\nview.size",
    "view = buffer.slice\nif n > 0\nawait feed.read_into(buffer)\nend\nview[0]",
    "view = buffer.slice\nmatch n\nwhen view then\nawait feed.read_into(buffer)\nend\nview.size",
    "decode(buffer.slice(0, n), await feed.read_into(buffer))",
    "buffer.slice[await feed.read_into(buffer)]",
    "buffer.slice(0, n).slice(0, await feed.read_into(buffer)).size",
  }.each do |body|
    it "refuses a refill during #{body.lines.first}" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program(body, helper), "while a byte slice is borrowed")
    end
  end

  {
    {"view = buffer.slice\nview", "cannot escape"},
    {"view = buffer.slice\nrow = {view, n}\nn", "cannot escape"},
    {"view = buffer.slice\nview = buffer.slice(0, n)\nn", "requires a fresh local"},
    {"view = buffer.slice\nchild = spawn do\nview[0]\nend\nchild.join", "cannot be captured"},
    {"view = buffer.slice\nscope do\nchild = spawn do\n1\nend\nnext_job = child.then { |v| view.size + v }\nnext_job.join\nend", "cannot be captured"},
    {"child = spawn decode(buffer.slice, 0)\nchild.join", "cannot be spawned"},
    {"view = buffer.slice\nch = Channel(Int32).new(1)\nch.send(view)\nn", "cannot escape"},
    {"decode(n, 0)", "expected a borrowed Slice(UInt8)"},
    {"decode(buffer.slice, false)", "expected Int32"},
    {"buffer.slice(0, n, 1).size", "optional offset and length"},
    {"buffer.slice(0, true).size", "expected Int32"},
    {"view = buffer.slice\nview[0] = 1\nn", "a byte slice is read-only"},
  }.each do |body, reason|
    it "refuses an invalid slice operation with #{reason}" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program(body, helper), reason)
    end
  end

  {
    {"decode(view, i)", "recursive byte slice helper"},
    {"ch = Channel(Int32).new(1)\nview[i]", "cannot perform scheduler operations"},
    {"yield_now()\nview[i]", "cannot perform scheduler operations"},
    {"job = spawn do\nview[i]\nend\njob.join", "cannot perform scheduler operations"},
    {"view", "cannot escape"},
    {"view[i] == 0", "must produce Int32"},
  }.each do |body, reason|
    it "checks even an unused slice helper containing #{body.lines.first}" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("n", helper.sub("view[i]", body)), reason)
    end
  end

  it "rejects async helpers and indirect recursion" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("n", helper.sub("def decode", "async def decode")),
      "ordinary synchronous helper")
    indirect = helper.sub("view[i]", "other(view, i)") + "\n" + helper.sub("def decode", "def other").sub("view[i]", "decode(view, i)")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("n", indirect), "recursive byte slice helper")
  end

  it "rejects task handles, descriptors and hidden async effects in helpers" do
    {"Channel(Int32)", "BorrowedInt32", "Task"}.each do |type|
      definition = helper.sub("i : Int32", "i : #{type}")
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("n", definition), "cannot accept handles or descriptors")
    end
    definition = helper.sub("view[i]", "Channel.selected")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("n", definition), "cannot perform scheduler operations")
  end

  it "bounds nested expansion independently of runtime input length" do
    definitions = String.build do |io|
      io << "def part0(v : Slice(UInt8)) : Int32 no alloc\n v.size\nend\n"
      1.upto(8) do |i|
        io << "def part#{i}(v : Slice(UInt8)) : Int32 no alloc\n part#{i - 1}(v) + part#{i - 1}(v)\nend\n"
      end
    end
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("part8(buffer.slice)", definitions),
      "too many byte slice helper expansions")
    locals = Array.new(60) { |i| "field#{i} = #{i}" }.join("\n")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("#{locals}\ndecode(buffer.slice, 0)", helper),
      "exceeds 64 scalar frame slots")
  end

  it "does not admit slices in channel layouts or return types" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("ch = Channel(Slice(UInt8)).new\nn"),
      "'Slice' lacks a proven by-value layout", "NoAllocUnproven")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(slice_program("n", helper.sub(") : Int32 no alloc", ") : Slice(UInt8) no alloc")),
      "'Slice' lacks a proven by-value layout", "NoAllocUnproven")
  end
end
