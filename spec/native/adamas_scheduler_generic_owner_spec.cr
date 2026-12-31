require "../support/hosted_cleanup"

private alias OwnerHost = AdamasV2::SpecSupport::HostedCleanup
private OWNER_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")
private PACKET         = <<-ADM
  struct Packet(T)
    getter payload : T
    getter bias : Int32
    def initialize(@payload : T, @bias : Int32)
    end
  end

  ADM

private def packet_program(body, initialization = "p = Packet(ByteBuffer).new(bytes.move, 10)")
  PACKET + <<-ADM
    fun exercise(n : Int32) : Int32
      match ByteBuffer.new(n)
      when ok(bytes)
        #{initialization}
        #{body}
      else
        -1
      end
    end
    ADM
end

describe "G6c move-only generic structs" do
  it "moves nested metadata, ends a scoped loan and explicitly releases only the final owner" do
    source = packet_program(<<-ADM)
      outer = Packet(Packet(ByteBuffer)).new(p.move, 3)
      tally = 0
      if n > 0
        loan = outer.borrow
        view = loan.payload.payload.slice
        tally = loan.bias + loan.payload.bias + loan.payload.payload.capacity + view.size
      end
      last = outer.move
      last.release
      tally
      ADM
    client = <<-C
      #include "scalar_export.h"
      extern uint64_t owned_heap_allocations(void), owned_heap_releases(void), owned_heap_live(void);
      int main(void) {
        struct exercise_result out = {0};
        uint64_t a = owned_heap_allocations(), f = owned_heap_releases(), live = owned_heap_live();
        if (exercise(29, &out) || out.value != 42 || out.cleanup) return 1;
        return owned_heap_allocations() != a + 1 || owned_heap_releases() != f + 1 || owned_heap_live() != live;
      }
      C
    OwnerHost.check("debug", "c", source, client, interposer: File.join(OWNER_FIXTURES, "owned_heap.c"))
  end
end

describe "G6c ownership and loan boundaries" do
  {
    {"p = Packet(Packet(ByteBuffer)).new(p.move, 1)\n0", "owning struct requires a fresh local"},
    {"p == p", "cannot be copied or escape"},
    {"pair = {p, 1}\n0", "cannot be copied or escape"},
    {"copy = p\ncopy.bias", "cannot be copied or escape"},
    {"x = p.payload\nx.size", "owned field cannot be copied"},
    {"x = p.payload.move\nx.size", "owned field cannot be copied"},
    {"p.payload.release\n0", "owned field cannot be copied"},
    {"p = p.move\n0", "move requires a fresh local"},
    {"q = p.move\np.bias", "moved or released"},
    {"q = p.move\np.payload.size", "moved or released"},
    {"p.release\np.release\n0", "moved or released"},
    {"p.release\nl = p.borrow\nl.bias", "moved or released"},
    {"l = p.borrow\np.release\nl.bias", "struct loan is live"},
    {"l = p.borrow\nq = l.move\nq.bias", "struct loan is live"},
    {"l = p.borrow\nq = p.move\nl.payload.size", "struct loan is live"},
    {"view = p.payload.slice\np.release\nview.size", "while a byte slice is borrowed"},
    {"if n > 0\nq = p.move\nend\np.bias", "only move or release in its owning block"},
    {"scope do\np.release\nend\np.bias", "only move or release in its owning block"},
    {"outer = Packet(Packet(ByteBuffer)).new(p.move, p.bias)\n0", "moved or released"},
    {"outer = Packet(Packet(ByteBuffer)).new(p.move, 2)\nr = outer.payload\nr.bias", "owned field cannot be copied"},
    {"scope do\nchild = spawn do\np.bias\nend\nchild.join\nend", "cannot be captured"},
    {"l = p.borrow\nscope do\nchild = spawn do\nl.payload.size\nend\nchild.join\nend", "cannot be captured"},
    {"p.payload.slice.lines.each do |line|\np.release\nend\n0", "while a byte slice is borrowed"},
    {"match ByteBuffer.new(5)\nwhen ok(other) then other.size\nelse -1\nend", "exclusive task buffer"},
    {"q = Channel(Packet(ByteBuffer)).new\n0", "not a copyable scheduled value type"},
    {"a = StaticArray(Packet(ByteBuffer), 2).new(p)\n0", "not a copyable scheduled value type"},
  }.each do |body, reason|
    it "refuses #{body.lines.first} (#{reason})" do
      OwnerHost.refuse_descriptor(packet_program(body), reason)
    end
  end

  it "checks the exact owner and left-to-right argument order" do
    {
      {"bytes, 7", "explicit move"},
      {"bytes.move, bytes.size", "moved or released"},
    }.each do |args, issue|
      OwnerHost.refuse_descriptor(packet_program("p.bias", "p = Packet(ByteBuffer).new(#{args})"), issue)
    end
    consume = "async def take(p : Packet(ByteBuffer), n : Int32) : Int32\n p.bias + n\nend\n"
    {
      {"await take(p, 1)", "explicit move"},
      {"await take(p.move, p.bias)", "moved or released"},
      {"job = take(p.move, 1)\np.payload.size", "moved or released"},
      {"p.payload[await take(p.move, 1)]", "moved or released"},
      {"v = p.payload.slice(0, await take(p.move, 1))\nv.size", "while a byte slice is borrowed"},
    }.each do |body, issue|
      source = consume + packet_program(body).sub("match ByteBuffer", "scope do\nmatch ByteBuffer") + "\nend"
      OwnerHost.refuse_descriptor(source, issue)
    end
    helper = "def inspect_view(view : Bytes, n : Int32) : Int32\n view.size + n\nend\n"
    body = "inspect_view(p.payload.slice, await take(p.move, 1))"
    source = helper + consume + packet_program(body).sub("match ByteBuffer", "scope do\nmatch ByteBuffer") + "\nend"
    OwnerHost.refuse_descriptor(source, "while a byte slice is borrowed")
    wrong = consume.sub("Packet(ByteBuffer)", "Packet(Packet(ByteBuffer))")
    source = wrong + packet_program("await take(p.move, 2)").sub("match ByteBuffer", "scope do\nmatch ByteBuffer") + "\nend"
    OwnerHost.refuse_descriptor(source, "exact owning specialization Packet(Packet(ByteBuffer))")
  end

  it "admits one stored leaf and prevents erasure, duplication and indirect storage" do
    {
      {"@bias : Int32", "store exactly one"},
      {"@a : T, @b : T", "store exactly one"},
      {"@a : Packet(T), @b : T", "store exactly one"},
      {"@a : T, @q : Channel(Int32)", "cannot also store"},
      {"@a : T[2]", "copyable elements"},
      {"@a : Tuple(T, Int32)", "cannot store"},
      {"@a : T?", "cannot store"},
      {"@a : Channel(T)", "cannot store"},
    }.each do |fields, issue|
      shape = "struct Bad(T)\n def initialize(#{fields})\n end\nend\n"
      OwnerHost.refuse_descriptor(shape + packet_program("0", "p = Bad(ByteBuffer).new(bytes.move)"), issue)
    end
    both = "async def bad(x : ByteBuffer, y : Packet(ByteBuffer)) : Int32\n 0\nend\n"
    OwnerHost.refuse_descriptor(both + packet_program("p.bias"), "only one owned buffer")
  end

  it "keeps projected storage read-only and rejects hidden owner positions" do
    {
      {"await feed.read_into(p.payload)", "task-local byte buffer"},
      {"loan = p.borrow\nawait feed.read_into(loan.payload)", "cannot replace the buffer"},
    }.each do |body, issue|
      source = packet_program(body).sub("exercise(n", "exercise(feed : BorrowedInt32, n")
      OwnerHost.refuse_descriptor(source, issue)
    end
    source = packet_program("p.bias")
    {
      "alias MyBuf = ByteBuffer\n",
      "async def give() : Packet(ByteBuffer)\n 0\nend\n",
    }.each do |decl|
      OwnerHost.refuse_descriptor(decl + source, "not a copyable scheduled value type")
    end
    OwnerHost.refuse_descriptor(packet_program("a = StaticArray(ByteBuffer, 0).new(bytes)\n0"), "not a copyable scheduled value type")
    bad = source.sub("getter bias : Int32", "getter move : Int32").sub("@bias :", "@move :")
    OwnerHost.refuse_descriptor(bad, "reserves move, borrow and release")
  end

  it "preserves the invocation-wide allocation restriction" do
    source = packet_program("p.bias").sub(") : Int32\n  match", ") : Int32 no alloc\n  match")
    OwnerHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
    worker = "async def hold(p : Packet(ByteBuffer)) : Int32 no alloc\n p.bias\nend\n"
    OwnerHost.refuse_descriptor(worker + packet_program("p.bias"), "requires an allocating invocation", "NoAllocUnproven")
  end
end

describe "G6c partial initialization" do
  {"debug", "release"}.each do |mode|
    it "handles errors, cancellation, overflow and OOM across construction and handoff (#{mode})" do
      OwnerHost.check(mode, "c", File.read(File.join(OWNER_FIXTURES, "generic_owner_partial.adm")),
        File.read(File.join(OWNER_FIXTURES, "generic_owner_partial.c")), interposer: File.join(OWNER_FIXTURES, "owned_heap.c"))
    end
  end
end

describe "G6c owner transitions" do
  it "keeps at most one live object through next, break, scope cancellation and fresh allocation" do
    source = PACKET + <<-ADM
      fun rounds() : Int32
        i = 0
        total = 0
        while i < 220
          i += 1
          match ByteBuffer.new(11)
          when ok(bytes)
            packet = Packet(ByteBuffer).new(bytes.move, i)
            outer = Packet(Packet(ByteBuffer)).new(packet.move, 1)
            loan = outer.borrow
            if i == 1
              next
            end
            if i == 201
              break
            end
            total += loan.payload.payload.capacity + loan.bias
          else
            return -1
          end
        end
        scope do
          match ByteBuffer.new(17)
          when ok(bytes)
            p = Packet(ByteBuffer).new(bytes.move, 3)
            loan = p.borrow
            scope.cancel
          else
            return -2
          end
        end
        match ByteBuffer.new(23)
        when ok(bytes)
          p = Packet(ByteBuffer).new(bytes.move, 7)
          total + p.payload.capacity + p.bias
        else
          -3
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      extern uint64_t owned_heap_allocations(void), owned_heap_releases(void), owned_heap_live(void), owned_heap_peak(void);
      extern void owned_heap_reset_peak(void);
      int main(void) {
        struct rounds_result out = {0};
        uint64_t a = owned_heap_allocations(), f = owned_heap_releases(), live = owned_heap_live();
        owned_heap_reset_peak();
        if (rounds(&out) || out.value != 199 * 12 + 30 || out.cleanup) return 1;
        if (owned_heap_allocations() != a + 203 || owned_heap_releases() != f + 203) return 2;
        return owned_heap_peak() != live + 1 || owned_heap_live() != live;
      }
      C
    OwnerHost.check("release", "c", source, client, interposer: File.join(OWNER_FIXTURES, "owned_heap.c"))
  end

  it "charges a pending owner during a suspended field and transfers it only once" do
    source = PACKET + <<-ADM
      async def extra() : Int32
        match ByteBuffer.new(17)
        when ok(bytes) then bytes.capacity
        else -1
        end
      end
      async def take(p : Packet(ByteBuffer)) : Int32
        p.payload.capacity + p.bias
      end
      fun budget() : Int32
        scope do
          match ByteBuffer.new(19)
          when ok(bytes)
            p = Packet(ByteBuffer).new(bytes.move, await extra())
            moved = p.move
            await take(moved.move)
          else -1
          end
        end
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("owner-peak") do |dir|
      root = File.join(dir, "main.adm")
      File.write(root, source)
      snapshot = OwnerHost.session(dir).run(root_path: root)
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, scheduler_explain: true)
      result = compiler.compile(snapshot, File.join(dir, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
      report = result.explanation.not_nil!
      report.no_alloc?.should be_false
      report.heap.not_nil!.peak_bytes.should eq(36)
      report.heap.not_nil!.transfers.should eq(1)
      report.heap.not_nil!.sites.map(&.capacity_bytes).sort_by(&.not_nil!).should eq([17, 19])
    end
  end
end

describe "G6c specialization identity and worker layout" do
  it "keeps a same-named user value copyable under no alloc" do
    source = PACKET + <<-ADM
      struct ByteBuffer
        getter id : Int32
        def initialize(@id : Int32)
        end
      end
      fun nominal() : Int32 no alloc
        yield_now()
        p = Packet(ByteBuffer).new(ByteBuffer.new(37), 5)
        copy = p
        copy.payload.id + p.bias
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct nominal_result out = {0};
        return nominal(&out) || out.value != 42 || out.cleanup;
      }
      C
    OwnerHost.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  {true, false}.each do |owner_first|
    it "keeps copy permissions per application (owner first = #{owner_first})" do
      value = "a = Packet(Int32).new(2, 3)\nb = a"
      owner = "p = Packet(ByteBuffer).new(bytes.move, 5)"
      source = packet_program("b.payload + a.bias + p.bias + p.payload.capacity",
        (owner_first ? [owner, value] : [value, owner]).join("\n"))
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          struct exercise_result out = {0};
          return exercise(32, &out) || out.value != 42 || out.cleanup;
        }
        C
      OwnerHost.check("debug", "c", source, client)
    end
  end

  {0, 1, 3}.each do |index|
    it "moves every word around a descriptor and a suspending sibling (position #{index})" do
      params = ["a : Int32", "b : Int32", "feed : BorrowedInt32"].insert(index, "p : Packet(ByteBuffer)")
      args = ["7", "(await extra())", "feed"].insert(index, "p.move")
      source = PACKET + <<-ADM
        async def extra() : Int32
          yield_now()
          3
        end
        async def take(#{params.join(", ")}) : Int32
          loan = p.borrow
          octet = feed.await_bytes(1)
          a + b * 10 + octet * 100 + loan.bias * 1000 + loan.payload.capacity * 10000
        end
        async def relay(feed : BorrowedInt32) : Int32 fails AllocationError
          scope do
            bytes = try ByteBuffer.new(19)
            p = Packet(ByteBuffer).new(bytes.move, 5)
            await take(#{args.join(", ")})
          end
        end
        fun handoff(feed : BorrowedInt32) : Int32
          scope do
            match await relay(feed)
            when ok(n) then n
            else -1
            end
          end
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        #include <unistd.h>
        #include <fcntl.h>
        extern uint64_t owned_heap_allocations(void), owned_heap_releases(void);
        int main(void) {
          int fd[2];
          alarm(10);
          if (pipe(fd) || fcntl(fd[0], F_SETFL, O_NONBLOCK) || write(fd[1], "\\4", 1) != 1 || close(fd[1])) return 1;
          int32_t feed = fd[0];
          struct handoff_result out = {0};
          uint64_t a = owned_heap_allocations(), f = owned_heap_releases();
          if (handoff(&feed, &out) || out.cleanup || out.value != 195437 || feed != -1) return 2;
          return owned_heap_allocations() != a + 1 || owned_heap_releases() != f + 1;
        }
        C
      OwnerHost.check("release", "c", source, client, interposer: File.join(OWNER_FIXTURES, "owned_heap.c"))
    end
  end
end
