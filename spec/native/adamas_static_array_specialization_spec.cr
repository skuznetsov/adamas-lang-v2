require "../support/scheduled_modules"

private alias ArrayHost = AdamasV2::SpecSupport::HostedCleanup
private alias ArrayProject = AdamasV2::SpecSupport::ScheduledModules
private alias ArrayLayout = AdamasV2::SchedulerStaticArrayLayout
private alias ArrayKind = AdamasV2::SchedulerValueType

private BATCH_TYPE = <<-ADM
  struct Batch(T, N)
    getter values : StaticArray(T, N)

    def initialize(@values : StaticArray(T, N))
    end
  end

  ADM

private STATIC_BATCH = BATCH_TYPE + <<-ADM

  def transfer(packet : Batch(Int32, 3), outbox : Channel(Batch(Int32, 3))) : StaticArray(Int32, 3) no alloc
    outbox.send(packet)
    packet.values
  end

  fun batches(x : Int32) : Int32 no alloc
    queue = Channel(Batch(Int32, 3)).new(1)
    row = StaticArray(Int32, 3).new(x)
    packet = Batch(Int32, 3).new(row)
    task = spawn transfer(packet, queue)
    packet = Batch(Int32, 3).new(StaticArray(Int32, 3).new(0))
    copy = queue.receive
    result = task.join
    copy.values[2] + result[1] + packet.values[0]
  end
  ADM

private STATIC_BATCH_CLIENT = <<-C
  #include "scalar_export.h"
  int main(void) {
      struct batches_result out;
      return batches(21, &out) != BATCHES_OK || out.value != 42 || out.detail || out.cleanup;
  }
  C

describe "G6a scheduled StaticArray specializations" do
  {"debug", "release"}.each do |mode|
    it "substitutes T and N across spawn, send and return in #{mode}" do
      ArrayHost.check(mode, "c", STATIC_BATCH, STATIC_BATCH_CLIENT, scheduler_selectors: [] of Int32)
    end
  end
end

private NESTED_BATCH = BATCH_TYPE + <<-ADM

  alias Wide = UInt64[2]
  alias Block = Batch(Wide, 0x2)

  fun batches(x : Int32) : Int32 no alloc
    q = Channel(Block).new(1)
    pair = StaticArray(UInt64, 2_i32).new(8589934591_u64)
    q.send(Batch(StaticArray(UInt64, 0x2), 2).new(StaticArray(Wide, 2).new(pair)))
    rows = q.receive.values
    if rows.size != 2 || rows[0].size != 2 || rows[1][1] != 8589934591_u64
      return -1
    end
    small = StaticArray(UInt8, 2).new(255_u8)
    if small[1] != 255_u8
      return -2
    end
    x * small.size
  end
  ADM

private HANDLE_BATCH = BATCH_TYPE + <<-ADM

  alias Bundle = Batch(Channel(Int32), 2)

  fun batches(x : Int32) : Int32 no alloc
    relay = Channel(Bundle).new(1)
    if x == 0
      scope do
        inner = Channel(Int32).new
        relay.send(Bundle.new(StaticArray(Channel(Int32), 2).new(inner)))
      end
      return -1
    end
    sender = Channel(Int32).new(1)
    relay.send(Bundle.new(StaticArray(Channel(Int32), 2).new(sender)))
    pair = relay.receive.values
    pair[0].send(x)
    pair[1].receive + x
  end
  ADM

describe "G6a specialization boundaries" do
  {"debug", "release"}.each do |mode|
    it "normalizes bracket types, aliases and literal spellings with a multiword stride in #{mode}" do
      ArrayHost.check(mode, "c", NESTED_BATCH, STATIC_BATCH_CLIENT, scheduler_selectors: [] of Int32)
    end

    it "retains the handle group check through nested fields and aliases in #{mode}" do
      client = STATIC_BATCH_CLIENT.sub("return batches", "if (batches(0, &out) != BATCHES_INVALID) return 2;\n    return batches")
      ArrayHost.check(mode, "c", HANDLE_BATCH, client, scheduler_selectors: [] of Int32)
    end
  end

  {
    {"Batch(Int32, 0)", "positive Int32"},
    {"Batch(Int32, 65)", "1..64 words"},
    {"Batch(UInt64, 33)", "1..64 words"},
    {"Batch(Batch(Int32, 8), 9)", "1..64 words"},
    {"Batch(Int32, 2147483648)", "positive Int32"},
    {"Batch(Int32, 2_u64)", "positive Int32"},
    {"Batch(2, Int32)", "expected a type argument"},
    {"Batch(Int32, Int32)", "expected a constant length"},
    {"Batch(Int32)", "wrong number"},
    {"Batch(BorrowedInt32, 2)", "not a copyable"},
    {"Batch(Unit, 2)", "not a copyable"},
    {"Batch(Slice(UInt8), 2)", "not a copyable"},
  }.each do |instance, reason|
    it "rejects #{instance} before publication" do
      ArrayHost.refuse_descriptor(BATCH_TYPE + "\nq = Channel(#{instance}).new\n0\n", reason)
    end
  end

  {
    {"q = Channel(Batch(Int32, 2)).new\nq.send(Batch(UInt64, 1).new(StaticArray(UInt64, 1).new(0_u64)))", "expected Batch(Int32,2)"},
    {"q = Channel(Batch(Int32, 2)).new\nq.send(Batch(Int32, 3).new(StaticArray(Int32, 3).new(0)))", "expected Batch(Int32,2)"},
    {"q = Channel(Batch(Int32, 2)).new\nq.send(StaticArray(Int32, 2).new(0))", "expected Batch(Int32,2)"},
    {"q = Channel(Int32).new\nb = Batch(Int32, 2).new(StaticArray(Int32, 2).new(1))\nb.values[2]", "index outside"},
    {"q = Channel(Int32).new\nb = StaticArray(UInt8, 0x4).uninitialized\np = Batch(UInt8, 4).new(b)", "read buffer cannot be copied"},
    {"q = Channel(Int32).new\na = StaticArray(Channel(Int32), 2).new(q)\nscope do\n a = StaticArray(Channel(Int32), 2).new(Channel(Int32).new)\nend", "outside its task scope"},
    {"def bad() : Batch(Task, 2)\n 0\nend\nt = spawn bad()", "result cannot contain"},
    {"def bad() : Batch(Int32, 64) fails Int32\n 0\nend\nt = spawn bad()", "including any outcome tag"},
  }.each do |body, reason|
    it "checks #{body.lines.first} (#{reason})" do
      ArrayHost.refuse_descriptor(BATCH_TYPE + "\n#{body}\n0\n", reason)
    end
  end

  it "checks parameter kinds and getters against the stored declaration" do
    use = "\nq = Channel(Batch(Int32, 3)).new\n0\n"
    ArrayHost.refuse_descriptor(BATCH_TYPE.sub("getter values : StaticArray(T, N)", "getter values : T[2]") + use, "getter does not match")
    ArrayHost.refuse_descriptor(BATCH_TYPE.gsub("StaticArray(T, N)", "StaticArray(N, N)") + use, "length parameter")
    ArrayHost.refuse_descriptor(BATCH_TYPE.gsub("StaticArray(T, N)", "StaticArray(T, M)") + use, "undeclared array length")
  end

  it "rechecks the imported extent and element with unchanged consumer bytes and preserves the captured plan" do
    dep = "export alias Row = StaticArray(Int32, 2)\n"
    main = <<-ADM
      import "./row"
      queue = Channel(Row).new(1)
      queue.send(StaticArray(Int32, 2).new(21))
      values = queue.receive
      values[0] + values[1]
      ADM
    ArrayProject.with_project(main, {"row" => dep}) do |dir, capture|
      original = capture.call
      path = File.join(dir, "row.adm")
      File.write(path, dep.sub("Int32, 2", "UInt64, 1"))
      ArrayProject.check(dir, capture.call, issue: "expected StaticArray(UInt64,1)")
      File.write(path, dep.sub("2)", "3)"))
      ArrayProject.check(dir, capture.call, issue: "expected StaticArray(Int32,3)")
      ArrayProject.check(dir, original)
    end
  end
end

module AdamasV2
  # Exercise the declarations, interning and actual backend emission. Calling
  # the assertion writer directly would miss a disconnected consumer.
  def self.static_array_probe_source(snapshot : ParsedSourceSnapshot) : String
    budget = ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 1024_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 8192_i64,
    )
    origins = ProjectSourceOrigins.seal(snapshot, budget).as(ProjectSourceOriginsSealed).origins
    SchedulerProgram.lower?(origins).not_nil!.source(false)
  end
end

private def check_array_carrier(code : String, error : String? = nil)
  tools = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))["tools"]
  log = IO::Memory.new
  status = Process.run(tools["clang"]["path"].as_s, %w(--no-default-config -target aarch64-unknown-linux-gnu -ffreestanding -std=c11 -fsyntax-only -x c -),
    input: IO::Memory.new(code), output: log, error: log)
  if error
    status.success?.should be_false
    log.to_s.should contain(error)
  else
    status.success?.should be_true, log.to_s
  end
end

describe "G6a private word ABI" do
  it "checks the stride before multiplying and refuses local-only elements transitively" do
    wide = ArrayKind.new("UInt64", 2)
    ArrayLayout.checked?(wide, 32).not_nil!.words.should eq(64)
    ArrayLayout.checked?(wide, 33).should be_nil
    ArrayLayout.checked?(wide, Int32::MAX).should be_nil
    ArrayLayout.checked?(ArrayKind.new("Empty", 0), 2).should be_nil
    {ArrayKind::Unit, ArrayKind::Descriptor, ArrayKind::ReadBuffer, ArrayKind::ByteSlice, ArrayKind::RecordPosition,
     ArrayKind::FragmentPosition, ArrayKind::CsvRow, ArrayKind::OwnedBytes}.each do |local|
      ArrayLayout.checked?(local, 1).should be_nil
      wrapped = ArrayKind.new("Wrapper", fields: [local])
      ArrayLayout.checked?(wrapped, 1).should be_nil
    end
  end

  it "makes the target reject stale carriers and stale specialization sizes" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("static-array-abi") do |dir|
      root = File.join(dir, "main.adm")
      File.write(root, <<-ADM)
        alias Bytes = UInt8[3]
        def work() : Int32 no alloc
          a = Channel(Bytes).new
          b = Channel(StaticArray(UInt8, 0x3)).new
          c = Channel(StaticArray(UInt64, 3)).new
          42
        end
        job = spawn work()
        job.join
        ADM
      code = AdamasV2.static_array_probe_source(ArrayHost.session(dir).run(root_path: root))
      reason = "StaticArray stride, extent or alignment"
      code.lines.count(&.includes?(reason)).should eq(2)
      check_array_carrier(code)
      check_array_carrier(code.sub(", message[AD_LOCALS]", "; short message[AD_LOCALS]"), "StaticArray carrier ad_task.message")
      check_array_carrier(code.sub("int32_t pool", "unsigned int pool"), "StaticArray carrier ad_run.pool")
      check_array_carrier(code.sub("v[AD_LOCALS], message", "v[1], message"), "StaticArray carrier ad_task.v")
      check_array_carrier(code.sub("sizeof(int32_t[3][1]) == 12", "sizeof(int32_t[3][1]) == 3"), reason)
      check_array_carrier(code.sub("sizeof(int32_t[3][2]) == 24", "sizeof(int32_t[3][2]) == 12"), reason)
    end
  end
end

private SETTLED_BATCH = BATCH_TYPE + <<-ADM

  enum BatchError
    Bad(code : Int32)
  end

  def produce(x : Int32, gate : Channel(Int32)) : Batch(Int32, 2) fails BatchError no alloc
    if x == 0
      gate.receive
    end
    if x < 0
      fail => BatchError::Bad(x)
    end
    Batch(Int32, 2).new(StaticArray(Int32, 2).new(x))
  end

  fun batches(x : Int32) : Int32 no alloc
    scope do
      gate = Channel(Int32).new
      good = spawn produce(x, gate)
      bad = spawn produce(-7, gate)
      blocked = spawn produce(0, gate)
      yield_now()
      blocked.cancel
      rows = Task.all_settled({good, bad, blocked})
      total = 0
      i = 0
      while i < rows.size
        match rows[i]
        when ok(batch) then total += batch.values[1]
        when BatchError::Bad(code) then total -= code
        when cancelled then total += 14
        end
        i += 1
      end
      total
    end
  end
  ADM

describe "G6a typed task outcomes" do
  {"debug", "release"}.each do |mode|
    it "preserves success, failure and cancellation through dynamically indexed settlements in #{mode}" do
      ArrayHost.check(mode, "c", SETTLED_BATCH, STATIC_BATCH_CLIENT, scheduler_selectors: [] of Int32)
    end
  end
end

describe "G6a declaration-bound extents" do
  it "keeps a bracket extent separate from an outer length and evaluates a suspending fill once" do
    source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/static_tile.adm"))
    {"debug", "release"}.each do |mode|
      ArrayHost.check(mode, "c", source, STATIC_BATCH_CLIENT, scheduler_selectors: [] of Int32)
    end
  end

  it "does not grant the private array layout a public C calling convention" do
    ArrayHost.refuse_descriptor(STATIC_BATCH.sub("fun batches(x : Int32)", "fun batches(x : StaticArray(Int32, 3))"),
      "scheduled exports accept Int32 or BorrowedInt32")
    ArrayHost.refuse_descriptor(STATIC_BATCH.sub("fun batches(x : Int32) : Int32", "fun batches(x : Int32) : Batch(Int32, 3)"),
      "scheduled functions must return Int32")
  end
end

private FORWARDED_BATCH = <<-ADM
  struct Envelope(N, T)
    getter batch : Inner(T, N)
    def initialize(@batch : Inner(T, N))
    end
  end

  struct Inner(X, M)
    getter payload : Batch(X, M)
    def initialize(@payload : Batch(X, M))
    end
  end

  #{BATCH_TYPE}

  fun batches(x : Int32) : Int32 no alloc
    q = Channel(Envelope(0x2, Int32)).new(1)
    b = Batch(Int32, 2).new(StaticArray(Int32, 2).new(x))
    b = Batch(Int32, 2).new(StaticArray(Int32, 2).new(b.values[1]))
    q.send(Envelope(2, Int32).new(Inner(Int32, 2).new(b)))
    row = q.receive.batch.payload.values
    row[0] + row[1]
  end
  ADM

describe "G6a extent forwarding" do
  it "propagates stored extents backwards across two later declarations in different positions" do
    {"debug", "release"}.each do |mode|
      ArrayHost.check(mode, "c", FORWARDED_BATCH, STATIC_BATCH_CLIENT, scheduler_selectors: [] of Int32)
    end
  end

  it "rejects a forwarded constant also used as a type and never infers a length from a cycle" do
    ArrayHost.refuse_descriptor(FORWARDED_BATCH.gsub("Inner(T, N)", "Inner(N, N)"), "length parameter")
    cycle = "struct Cycle(N)\n def initialize(@next : Cycle(N))\n end\nend\nq = Channel(Cycle(2)).new\n0\n"
    ArrayHost.refuse_descriptor(cycle, "expected a type argument")
    ArrayHost.refuse_descriptor(cycle.sub("Cycle(2)", "Cycle(Int32)"), "recursive")
  end

  it "does not exchange equal-width transposed shapes" do
    source = <<-ADM
      q = Channel(StaticArray(StaticArray(Int32, 2), 3)).new
      row = StaticArray(Int32, 3).new(0)
      q.send(StaticArray(StaticArray(Int32, 3), 2).new(row))
      0
      ADM
    ArrayHost.refuse_descriptor(source, "expected StaticArray(StaticArray(Int32,2),3)")
  end
end
