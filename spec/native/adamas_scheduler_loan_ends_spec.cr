require "../support/scheduler_lowering"

private alias LoanHost = AdamasV2::SpecSupport::HostedCleanup

private def loan_owner(body : String, relay : String = "")
  <<-ADM
    struct Pair(T)
      getter left : T
      getter right : T
      def initialize(@left : T, @right : T)
      end
    end
    def inspect(view : Bytes) : Int32
      view[0]
    end
    async def consume(x : ByteBuffer) : Int32
      yield_now()
      x[1]
    end
    #{relay}async def run() : Int32 fails AllocationError
      scope do
        a = try "AB".encode
        b = try "CD".encode
        p = Pair(ByteBuffer).new(a.move, b.move)
        #{body}
      end
    end
    fun exercise() : Int32
      scope do
        match await run()
        when ok(n) then n
        else -1
        end
      end
    end
    ADM
end

private def loan_check(body : String, expected : Int32, allocations : Int32 = 2, relay : String = "")
  client = <<-C
    #include "scalar_export.h"
    extern uint64_t owned_heap_allocations(void), owned_heap_releases(void);
    int main(void) {
      struct exercise_result out = {0};
      uint64_t a = owned_heap_allocations(), f = owned_heap_releases();
      if (exercise(&out) || out.value != #{expected} || out.cleanup) return 1;
      return owned_heap_allocations() != a + #{allocations} || owned_heap_releases() != f + #{allocations};
    }
    C
  LoanHost.check("release", "c", loan_owner(body, relay), client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/owned_heap.c"))
end

describe "G6e named owner loans" do
  it "ends a struct alias separately from a subslice, then moves the last observed field to a worker" do
    loan_check(<<-ADM, 676666)
      loan = p.borrow
      first = loan.left.slice
      sub = first.slice(1)
      x = p.right.move
      n = x[0] * 10000 + inspect(sub) * 100
      n + await consume(p.left.move)
      ADM
  end

  it "excludes a borrowed argument paired with its owner at a task boundary" do
    worker = <<-ADM
      async def take(view : Bytes, payload : ByteBuffer) : Int32
        payload.release
        view[0]
      end
      ADM
    call = loan_owner("await take(p.left.slice, p.left.move)")
    LoanHost.refuse_descriptor(worker + "\n" + call, "ordinary synchronous helper")
    LoanHost.refuse_descriptor(worker.sub("async def", "def") + "\n" + call, "only a worker can take ownership")
  end

  it "permits a whole move after the last use of a named struct loan" do
    loan_check(<<-ADM, 6568)
      loan = p.borrow
      n = loan.left[0]
      q = p.move
      n * 100 + q.right[1]
      ADM
  end

  it "reuses a released field slot for different bytes only after the last read" do
    body = <<-ADM
      v = p.left.slice
      n = v[0]
      p.left.release
      fresh = try "XY".encode
      n * 100 + fresh[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("n * 100", "v[0] * 100")), "while a byte slice is borrowed")
  end

  it "keeps the sibling alias live after ending another alias of the same storage" do
    loan_check(<<-ADM, 6566)
      v = p.left.slice
      other = v
      n = v[0]
      yield_now()
      m = other[1]
      p.release
      n * 100 + m
      ADM
  end

  {
    "v = p.left.slice\nsub = v.slice(1)\nn = v[0]\np.left.release\nn + sub[0]",
    "loan = p.borrow\nv = loan.left.slice\nn = loan.right.size\nx = p.left.move\nv.size + n",
    "loan = p.borrow\nq = loan.borrow\nn = loan.left.size\np.release\nn + q.right.size",
    "v = p.left.slice\nn = v[0]\nyield_now()\nx = await consume(p.left.move)\nx + v[1]",
    "loan = p.borrow\nn = loan.right.size\nx = loan.left.move\nn + x.size",
  }.each do |body|
    it "rejects a transfer conflicting with #{body.lines.last}" do
      LoanHost.refuse_descriptor(loan_owner(body), "while a byte slice is borrowed")
    end
  end
end

private def loan_fixed(body : String)
  <<-ADM
    fun inspect_loan(flag : Int32) : Int32 no alloc
      dst = StaticArray(UInt8, 8).uninitialized
      match "AB".encode_into(dst)
      when ok(size)
        view = dst.slice
        n = 0
        #{body}
      else -1
      end
    end
    ADM
end

private REFILL = <<-ADM
  match "Z".encode_into(dst)
  when ok(k) then n += dst[0]
  else n = -10
  end
  ADM

private def loan_fixed_check(body : String, zero : Int32, one : Int32)
  loan_run_fixed(loan_fixed(body), zero, one)
end

private def loan_run_fixed(source : String, zero : Int32, one : Int32)
  client = <<-C
    #include "scalar_export.h"
    extern uint64_t heap_observed_allocations(void), heap_observed_releases(void);
    int main(void) {
      struct inspect_loan_result out = {0};
      uint64_t a = heap_observed_allocations(), f = heap_observed_releases();
      if (inspect_loan(0, &out) || out.value != #{zero} || out.cleanup) return 1;
      if (inspect_loan(1, &out) || out.value != #{one} || out.cleanup) return 2;
      return heap_observed_allocations() != a || heap_observed_releases() != f;
    }
    C
  LoanHost.check("release", "c", source, client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/heap_observe.c"))
end

describe "G6e path-sensitive last uses in fixed storage" do
  it "permits immediate refill if the view is never read" do
    loan_fixed_check("#{REFILL}\nn", 90, 90)
  end

  it "uses only the reachable arm and continuation for if and match" do
    loan_fixed_check(<<-ADM, 155, 156)
      if flag == 0
        n = view[0]
        #{REFILL}
      else
        match flag
        when 1
          n = view[1]
          #{REFILL}
        else n = view.size
        end
      end
      n
      ADM
  end

  it "permits refill on a break edge and after the final iteration" do
    loan_fixed_check(<<-ADM, 155, 221)
      i = 0
      while i <= flag
        n += view[i]
        if i == 1
          #{REFILL}
          break
        end
        i += 1
      end
      if flag == 0
        #{REFILL}
      end
      n
      ADM
  end

  it "allows a fresh view and a refill on every iteration without reusing stale bytes" do
    loan_fixed_check(<<-ADM, 155, 335)
      i = 0
      while i <= flag
        part = dst.slice
        n += part[0]
        #{REFILL}
        i += 1
      end
      n
      ADM
  end

  it "separates scope cancellation from the normal fallthrough" do
    loan_fixed_check(<<-ADM, 90, 66)
      scope do
        if flag == 0
          #{REFILL}
          scope.cancel
        end
        n = view[1]
      end
      n
      ADM
  end

  it "keeps the old view on the success path and reports a typed failure after refill" do
    body = loan_fixed(<<-ADM)
      if flag == 0
        #{REFILL}
        fail => Fault::Stop(n)
      end
      view[1]
      ADM
    worker = body.sub("fun inspect_loan", "async def read_or_fail").sub("no alloc", "fails Fault no alloc")
    source = <<-ADM
      enum Fault
        Stop(value : Int32)
      end
      #{worker}
      fun inspect_loan(flag : Int32) : Int32 no alloc
        scope do
          match await read_or_fail(flag)
          when ok(v) then v
          when Fault::Stop(v) then v + 100
          end
        end
      end
      ADM
    loan_run_fixed(source, 190, 66)
    LoanHost.refuse_descriptor(source.sub("Fault::Stop(n)", "Fault::Stop(view[0])"), "while a byte slice is borrowed")
  end

  it "permits a refill before returning from a branch that bypasses a later read" do
    loan_fixed_check(<<-ADM, 90, 65)
      if flag == 0
        #{REFILL}
        return n
      end
      view[0]
      ADM
  end

  {
    "join"               => "if flag == 0\n#{REFILL}\nend\nview[0]",
    "shadowed binding"   => "match flag\nwhen view\n#{REFILL}\nend\nview.size",
    "loop body"          => "while n < 2\nn += view[n]\n#{REFILL}\nend\nn",
    "inner break"        => "while n < 2\nn += view[n]\nwhile flag == 1\n#{REFILL}\nbreak\nend\nend\nn",
    "loop guard"         => "until n == view.size\n#{REFILL}\nend\nn",
    "next"               => "while n < 2\nif flag == 0\n#{REFILL}\nnext\nend\nn += view[n]\nbreak\nend\nn",
    "break"              => "while n < 1\n#{REFILL}\nbreak\nend\nview.size",
    "cancel"             => "scope do\n#{REFILL}\nscope.cancel\nend\nview.size",
    "listen backedge"    => "events = Channel(Int32).new\nlisten events do\non message do |item|\nn += view[item]\nend\non idle_ms(1) do\n#{REFILL}\nend\nend\nn",
    "nested next"        => "while n < 2\nn += view[n]\n#{REFILL}\nif flag == 0\nnext\nend\nbreak\nend\nn",
    "derived slice"      => "child = view.slice(1)\nn = view[0]\n#{REFILL}\nchild[0]",
    "unused cursor"      => "view.lines.each do |_|\n#{REFILL}\nbreak\nend\nn",
    "iterator cursor"    => "view.lines.each do |line|\nn = line[0]\n#{REFILL}\nend\nn",
    "suspended consumer" => "n = view.size\nyield_now()\n#{REFILL}\nview[0]",
    "format operand"     => "match format_into(dst, view.size)\nwhen ok(k) then k\nelse -1\nend",
  }.each do |path, body|
    it "retains storage through #{path}" do
      LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    end
  end
end

describe "G6f ownership on continuing paths" do
  it "ends a loan on the moving edge and still permits the other arm to use it" do
    loan_check(<<-ADM, 6667)
      v = p.left.slice
      n = 0
      if p.right.size == 2
        n = await consume(p.left.move)
      else
        n = v[0]
      end
      r = p.right.move
      n * 100 + r[0]
      ADM
  end

  it "keeps the owner when every consuming alternative exits before the join" do
    loan_check(<<-ADM, 6567)
      match p.left.size
      when 2 if false
        p.left.release
        return 0
      when 3
        if p.right.size == 2
          x = p.move
          return x.left[0]
        else
          p.release
          return 0
        end
      else
        yield_now()
      end
      q = p.move
      q.left[0] * 100 + q.right[0]
      ADM
  end

  it "permits a fresh move in a sibling arm and drops the destination before the next allocation" do
    loan_check(<<-ADM, 6769, 3)
      n = 0
      unless p.left.size == 2
        q = p.left.move
        n = q[1]
      else
        p.left.release
        n = p.right[0]
      end
      c = try "E".encode
      n * 100 + c[0]
      ADM
  end

  it "separates next, break and cancellation from the following read of an iteration-local owner" do
    loan_check(<<-ADM, 156, 7)
      n = 0
      i = 0
      while i < 3
        i += 1
        item = try "B".encode
        match i
        when 1
          x = item.move
          next
        when 3
          item.release
          break
        else
          yield_now()
        end
        n += item[0]
      end
      i = 0
      while i < 2
        i += 1
        scope do
          c = try "Z".encode
          if i == 1
            y = c.move
            scope.cancel
          end
          n += c[0]
        end
      end
      n
      ADM
  end

  it "keeps a typed failure observable when the consuming arm bypasses the join" do
    source = <<-ADM
      enum Fault
        Stop(value : Int32)
      end
      async def choose(flag : Int32) : Int32 fails (AllocationError | Fault)
        bytes = try "AB".encode
        if flag == 1
          x = bytes.move
          fail => Fault::Stop(x[1])
        end
        bytes[0]
      end
      fun exercise(flag : Int32) : Int32
        scope do
          match await choose(flag)
          when ok(n) then n
          when Fault::Stop(n) then 100 + n
          else -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      extern uint64_t owned_heap_allocations(void), owned_heap_releases(void);
      int main(void) {
        struct exercise_result out = {0};
        uint64_t a = owned_heap_allocations(), f = owned_heap_releases();
        if (exercise(0, &out) || out.cleanup || out.value != 65) return 1;
        if (exercise(1, &out) || out.cleanup || out.value != 166) return 2;
        return owned_heap_allocations() != a + 2 || owned_heap_releases() != f + 2;
      }
      C
    LoanHost.check("release", "c", source, client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/owned_heap.c"))
  end

  it "keeps loans live through any use reachable from the moving arm" do
    {"p.left.release", "x = p.move", "await consume(p.left.move)"}.each do |consume|
      LoanHost.refuse_descriptor(loan_owner("v = p.left.slice\nif true\n#{consume}\nend\nv[0]"), "while a byte slice is borrowed")
    end
  end

  {"p.left[0]", "p.left.capacity", "v = p.left.slice\nv.size", "p.left.release\n0",
   "x = p.left.move\nx.size", "q = p.move\nq.right.size", "v = p.borrow\nv.right.size",
   "p.release\n0", "c = try ByteBuffer.new(9)\np.left.size",
   "if true\nyield_now()\nend\np.left.size"}.each do |use|
    it "refuses #{use.lines.first} after a nested one-sided move" do
      body = "match p.left.size\nwhen 1 then yield_now()\nelse\nif true\nx = p.left.move\nend\nend\n#{use}"
      LoanHost.refuse_descriptor(loan_owner(body), "may have been moved or released")
    end
  end

  it "reserves a possible owner even in the last task-local slot" do
    more = Array.new(62) { |i| "buf#{i} = try ByteBuffer.new(1)" }.join("\n")
    body = "#{more}\nif true\nbuf61.release\nend\nextra = try ByteBuffer.new(2)\n0"
    LoanHost.refuse_descriptor(loan_owner(body), "at most 64 buffers")
  end

  it "does not let a conditional release discharge a no alloc promise" do
    source = <<-ADM
      fun exercise(flag : Int32) : Int32 no alloc
        match ByteBuffer.new(11)
        when ok(bytes)
          if flag == 0
            bytes.release
          end
          0
        else -1
        end
      end
      ADM
    LoanHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end

  it "distinguishes an absent leaf from a conditional one" do
    body = "match p.left.size\nwhen 1 then p.left.release\nelse\nx = p.left.move\nend\np.left.size"
    LoanHost.refuse_descriptor(loan_owner(body), "a moved or released buffer cannot be used again")
  end

  it "keeps the short-circuit barrier inside a conditional arm" do
    body = "if true\nif false && await consume(p.left.move) > 0\nreturn 1\nend\nend"
    LoanHost.refuse_descriptor(loan_owner("#{body}\n0"), "loop test or short-circuit operand")
  end
end

describe "G6g owner transfers through loops and scopes" do
  it "moves on a breaking edge after earlier next edges and keeps a sibling usable" do
    loan_check(<<-ADM, 6667)
      n = 0
      i = 0
      while i < 3
        i += 1
        if i < 3
          n = p.left[0]
          next
        end
        scope do
          n = await consume(p.left.move)
          break
        end
      end
      right = p.right.move
      n * 100 + right[0]
      ADM
  end

  it "keeps an unchanged outer owner after a consuming return path" do
    loan_check(<<-ADM, 6567)
      i = 0
      until i == 2
        if i == 3
          q = p.move
          return q.left[1]
        end
        i += 1
      end
      q = p.move
      q.left[0] * 100 + q.right[0]
      ADM
  end

  it "allows a scope cancellation to leave an inner loop and skips its successor" do
    loan_check(<<-ADM, 6568)
      n = 0
      scope do
        while p.right.size > 0
          x = p.left.move
          n = x[0]
          scope.cancel
        end
        n = p.left[1]
      end
      n * 100 + p.right[1]
      ADM
  end

  it "pins the byte iterator's receiver but admits a sibling transfer on break" do
    loan_check(<<-ADM, 6567)
      n = 0
      p.left.slice.lines.each do |line|
        x = p.right.move
        n = line[0] * 100 + x[0]
        break
      end
      n
      ADM
  end

  it "starts each listener handler with the incoming owners" do
    loan_check(<<-ADM, 66)
      ch = Channel(Int32).new(1)
      ch.send(1)
      n = 0
      listen ch do
        on idle_ms(1000) do
          p.left.release
          break
        end
        on message do |value|
          x = p.left.move
          n = x[0] + value
          break
        end
      end
      n
      ADM
  end

  {
    "fallthrough"        => "while true\nx = p.left.move\nend",
    "conditional"        => "until false\nif true\np.left.release\nend\nend",
    "explicit next"      => "while true\nif true\nawait consume(p.left.move)\nnext\nend\nbreak\nend",
    "nested break"       => "while true\nwhile true\np.release\nbreak\nend\nend",
    "inner cancellation" => "while true\nscope do\nx = p.move\nscope.cancel\nend\nend",
    "reused slot"        => "while true\np.left.release\nnew_item = try ByteBuffer.new(4)\nnext\nend",
    "byte iteration"     => "p.left.slice.lines.each do |line|\np.right.release\nend",
    "listener"           => "ch = Channel(Int32).new(1)\nlisten ch do\non message do |value|\np.release\nend\nend",
    "multi-source"       => "listen do\non every_ms(1) do\np.release\nnext\nend\nend",
  }.each do |edge, body|
    it "rejects a repeated outer move through #{edge}" do
      LoanHost.refuse_descriptor(loan_owner("#{body}\n0"), "loop may repeat")
    end
  end

  {
    "zero trips"   => "while p.left.size > 5\np.left.release\nbreak\nend",
    "nested break" => "while p.right.size > 0\nscope do\np.left.release\nbreak\nend\nend",
    "cancel first" => "scope do\nif true\nscope.cancel\nend\nx = p.left.move\nend",
    "cancel last"  => "scope do\nif true\nx = p.left.move\nscope.cancel\nend\nend",
    "outer cancel" => "scope do\nwhile p.right.size > 0\np.left.release\nscope.cancel\nend\nend",
    "inner cancel" => "scope do\nscope do\nif true\np.left.release\nscope.cancel\nend\nend\nend",
  }.each do |edge, body|
    it "keeps conditional ownership at #{edge}" do
      LoanHost.refuse_descriptor(loan_owner("#{body}\np.left.size"), "may have been moved or released")
    end
  end

  it "excludes terminal paths even when followed by an unreachable cancel" do
    loan_check(<<-ADM, 65)
      scope do
        if p.left.size == 1
          p.left.release
          return 0
          scope.cancel
        end
      end
      p.left[0]
      ADM
  end

  it "checks aliases used after a non-local exit and across the next iteration" do
    {"scope do\np.left.release\nscope.cancel\nend\nv[0]",
     "while true\np.left.release\nbreak\nend\nv[0]",
     "while true\nn = v[0]\np.left.release\nnext\nend\n0"}.each do |body|
      LoanHost.refuse_descriptor(loan_owner("v = p.left.slice\n#{body}"), "while a byte slice is borrowed")
    end
  end
end

describe "G6g loop exits and nested handoffs" do
  it "keeps a head loan until its final use on a breaking edge" do
    loan_check(<<-ADM, 6567)
      view = p.left.slice
      n = 0
      while true
        if n == 0
          n = view[0]
          next
        end
        p.left.release
        break
      end
      n * 100 + p.right[0]
      ADM
  end

  it "ignores exits inside a skipped literal loop" do
    loan_check(<<-ADM, 65)
      scope do
        while false
          p.release
          scope.cancel
        end
        until true
          q = p.move
          break
        end
      end
      p.left[0]
      ADM
  end

  it "forwards an incoming owner through a worker's nested scope" do
    relay = <<-ADM
      async def relay(payload : ByteBuffer) : Int32
        scope do
          await consume(payload.move)
        end
      end

      ADM
    loan_check("n = await relay(p.left.move)\nn * 100 + p.right[0]", 6667, relay: relay)
  end

  it "does not carry a released owner through a next that unwinds a scope" do
    body = "while true\nscope do\nx = p.left.move\nnext\nend\nend\n0"
    LoanHost.refuse_descriptor(loan_owner(body), "loop may repeat")
  end
end

describe "G6h field reinitialization" do
  it "keeps the previous owner live while publishing a new field on next and fallthrough" do
    loan_check(<<-ADM, 65888867, 4)
      n = 0
      i = 0
      while i < 2
        old = p.left.move
        p.left = try "XY".encode
        n = n * 100 + old[0]
        i += 1
        if i == 1
          next
        end
      end
      n * 10000 + p.left[0] * 100 + p.right[0]
      ADM
  end

  it "restores an empty field in both arms with a move or fresh allocation" do
    loan_check(<<-ADM, 8867, 4)
      i = 0
      while i < 2
        p.left.release
        if i == 0
          tmp = try "ST".encode
          p.left = tmp.move
        else
          p.left = try "XY".encode
        end
        i += 1
      end
      q = p.move
      q.left[0] * 100 + q.right[0]
      ADM
  end

  it "rejects a conditional replacement before next" do
    body = "while true\np.left.release\nif true\np.left = try ByteBuffer.new(8)\nend\nnext\nend\n0"
    LoanHost.refuse_descriptor(loan_owner(body), "loop may repeat")
  end
end

describe "G6h storage identity, loans and invalid refills" do
  it "keeps a sibling loan and a loan of the extracted local independent of the new field" do
    loan_check(<<-ADM, 65678883, 4)
      sibling = p.right.slice
      old = p.left.move
      view = old.slice
      tmp = try "ST".encode
      p.left = try "XY".encode
      view[0] * 1000000 + sibling[0] * 10000 + p.left[0] * 100 + tmp[0]
      ADM
  end

  it "rotates two fields through a local for three iterations without allocating again" do
    loan_check(<<-ADM, 6765)
      i = 0
      while i < 3
        old = p.left.move
        p.left = p.right.move
        p.right = old.move
        i += 1
      end
      view = p.borrow
      view.left[0] * 100 + view.right[0]
      ADM
  end

  it "can restore the only leaf of a nested wrapper and retain scalar metadata" do
    wrapper = <<-ADM
      struct Box(T)
        getter item : T
        getter tag : Int32
        def initialize(@item : T, @tag : Int32)
        end
      end

      ADM
    loan_check(<<-ADM, 8872, 3, wrapper)
      inner = Box(ByteBuffer).new(p.left.move, 3)
      outer = Box(Box(ByteBuffer)).new(inner.move, 2)
      outer.item.item.release
      outer.item.item = try "XY".encode
      copy = outer.move
      copy.item.item[0] * 100 + copy.tag + copy.item.tag + p.right[0]
      ADM
  end

  it "refills an incoming aggregate and keeps its sibling in its original worker slot" do
    relay = <<-ADM
      async def relay(item : Pair(ByteBuffer)) : Int32
        old = item.left.move
        item.left = old.move
        item.left[0] * 100 + item.right[0]
      end

      ADM
    loan_check("await relay(p.move)", 6567, relay: relay)
  end

  it "allows refilling a hole common to all continuing match arms" do
    loan_check(<<-ADM, 8867, 4)
      i = 0
      while i < 2
        match i == 0
        when true
          tmp = p.left.move
        when false
          p.left.release
        end
        p.left = try "XY".encode
        i += 1
      end
      p.left[0] * 100 + p.right[0]
      ADM
  end

  {
    {"p.left = try ByteBuffer.new(2)", "definitely moved"},
    {"p.left = p.left.move", "definitely moved"},
    {"p.left.release\np.left = p.left.move", "moved or released"},
    {"p.left.release\np.left = try ByteBuffer.new(p.left.size)", "moved or released"},
    {"p.left.release\np.left = p.right", "explicit ByteBuffer move"},
    {"p.left.release\np.left = p.right.move\np.right.size", "moved or released"},
    {"p.left.release\np.release\np.left = try ByteBuffer.new(2)", "definitely moved"},
    {"q = p.move\np.left = try ByteBuffer.new(2)", "definitely moved"},
    {"alias_pair = p.borrow\nalias_pair.left = try ByteBuffer.new(2)", "stored ByteBuffer field"},
    {"if true\np.left.release\nend\np.left = try ByteBuffer.new(2)", "definitely moved"},
    {"v = p.left.slice\np.left.release\np.left = try ByteBuffer.new(2)\nv[0]", "while a byte slice is borrowed"},
    {"p.left.release\nv = p.right.slice\np.left = p.right.move\nv[0]", "while a byte slice is borrowed"},
    {"p.left.release\np.left = try ByteBuffer.new(2)\nv = p.left.slice\np.left.release\nv[0]", "while a byte slice is borrowed"},
    {"while true\np.left.release\nif true\nnext\nend\np.left = try ByteBuffer.new(2)\nend", "loop may repeat"},
    {"while true\nscope do\np.left.release\nif true\nscope.cancel\nend\np.left = try ByteBuffer.new(2)\nend\nend", "loop may repeat"},
    {"while p.right.size > 0\np.left.release\nbreak\nend\np.left = try ByteBuffer.new(2)", "definitely moved"},
  }.each do |body, reason|
    it "rejects #{body.lines.last} after #{body.lines.first} (#{reason})" do
      LoanHost.refuse_descriptor(loan_owner("#{body}\n0"), reason)
    end
  end

  it "checks the allocation failure arm separately from the next iteration" do
    body = <<-ADM
      i = 0
      while i < 2
        p.left.release
        match ByteBuffer.new(2)
        when ok(fresh)
          p.left = fresh.move
        else
          break
        end
        i += 1
      end
      p.right[0]
      ADM
    loan_check(body, 67, 4)
    LoanHost.refuse_descriptor(loan_owner(body.sub("break", "i += 1")), "loop may repeat")
    LoanHost.refuse_descriptor(loan_owner(body.sub("p.right[0]", "p.left.capacity")), "may have been moved or released")
  end

  it "forbids a loan of a previous generation on the next trip" do
    body = <<-ADM
      v = p.left.slice
      n = 0
      i = 0
      while i < 2
        n += v[0]
        i += 1
        p.left.release
        p.left = try "XY".encode
      end
      n
      ADM
    LoanHost.refuse_descriptor(loan_owner(body), "while a byte slice is borrowed")
  end

  it "maps a whole worker handoff by field after refilling in reverse order" do
    relay = <<-ADM
      async def receive_pair(item : Pair(ByteBuffer)) : Int32
        item.left[0] * 100 + item.right[1]
      end

      ADM
    loan_check(<<-ADM, 8884, 4, relay)
      p.left.release
      p.right.release
      p.right = try "ST".encode
      p.left = try "XY".encode
      await receive_pair(p.move)
      ADM
  end

  it "fills two empty slots in reverse order with copy and format" do
    loan_check(<<-ADM, 5298, 4)
      p.left.release
      p.right.release
      p.right = try {97_u8, 98_u8}.copy
      p.left = try format(42)
      p.left[0] * 100 + p.right[1]
      ADM
  end

  it "keeps nested allocations out of a refill destination" do
    nested = "Pair(ByteBuffer).new((try ByteBuffer.new(13)), (try ByteBuffer.new(17))).left.size"
    source = loan_owner("p.left.release\np.left = try ByteBuffer.new(#{nested})\n0")
    LoanHost.refuse_descriptor(source, "not a copyable scheduled value type")
    LoanHost.refuse_descriptor(source.sub(nested, "(try ByteBuffer.new(13)).size"), "requires a fresh local")
  end

  it "rejects a second initialization through another reader of the same leaf" do
    readers = "getter left : T\n  def first : T\n    @left\n  end"
    body = "p.first.release\np.left = try ByteBuffer.new(2)\np.first = try ByteBuffer.new(3)\n0"
    LoanHost.refuse_descriptor(loan_owner(body).sub("getter left : T", readers), "definitely moved")
  end

  it "keeps owned replacements under the invocation-wide no alloc check" do
    source = loan_owner("p.left.release\np.left = try ByteBuffer.new(2)\np.left.capacity")
    # An unused owning worker signature would fail before reaching the allocation.
    source = source.sub(/async def consume.*?\nend\n/m, "")
    source.should_not contain("async def consume")
    source = source.sub("fun exercise() : Int32", "fun exercise() : Int32 no alloc")
    LoanHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end
end

private SUBTREE_TYPES = <<-ADM
  struct Inner(T)
    getter left : T
    getter tag : Int32
    getter right : T
    def initialize(@left : T, @tag : Int32, @right : T)
    end
  end
  struct Wrapper(T, B)
    getter item : T
    getter spare : B
    def initialize(@item : T, @spare : B)
    end
  end

  ADM

private SUBTREE_INIT = <<-ADM
  item = Inner(ByteBuffer).new(p.left.move, 3, p.right.move)
  wrap = Wrapper(Inner(ByteBuffer), ByteBuffer).new(item.move, (try "EF".encode))

  ADM

describe "G6i nested owning subtree replacement" do
  it "preserves the moved leaf and a sibling loan while installing new metadata" do
    loan_check(SUBTREE_INIT + <<-ADM, 65880769, 5, SUBTREE_TYPES)
      v = wrap.spare.slice
      old = wrap.item.left.move
      wrap.item = Inner(ByteBuffer).new((try "XY".encode), 7, (try "ST".encode))
      old[0] * 1000000 + wrap.item.left[0] * 10000 + wrap.item.tag * 100 + v[0]
      ADM
  end

  it "keeps the old aggregate's metadata independent after a whole field extraction" do
    loan_check(SUBTREE_INIT + <<-ADM, 3076583, 5, SUBTREE_TYPES)
      old = wrap.item.move
      fresh = Inner(ByteBuffer).new((try "XY".encode), 7, (try "ST".encode))
      wrap.item = fresh.move
      old.tag * 1000000 + wrap.item.tag * 10000 + old.left[0] * 100 + wrap.item.right[0]
      ADM
  end
end

private SUBTREE_FRESH = "Inner(ByteBuffer).new((try \"XY\".encode), 7, (try \"ST\".encode))"

describe "G6i nested ownership guards" do
  {
    {"wrap.item = #{SUBTREE_FRESH}", "requires a definitely moved"},
    {"wrap.item.left.release\nwrap.item = #{SUBTREE_FRESH}\nwrap.item = #{SUBTREE_FRESH}", "requires a definitely moved"},
    {"wrap.item.left.release\nv = wrap.item.right.slice\nwrap.item = #{SUBTREE_FRESH}\nv[0]", "while a byte slice is borrowed"},
    {"v = wrap.item.right.slice\nwhile true\nn = v[0]\nwrap.item.left.release\nwrap.item = #{SUBTREE_FRESH}\nend", "while a byte slice is borrowed"},
    {"old = wrap.item.move\nwrap.item.left = try \"XY\".encode", "requires a definitely moved"},
    {"old = wrap.item.move\nwrap.item.left = try \"XY\".encode\nwrap.item = #{SUBTREE_FRESH}", "whole moved subtree"},
    {"if true\nwrap.item.left.release\nwrap.item.right.release\nelse\nwrap.item.release\nend\nwrap.item.left = try \"XY\".encode\nwrap.item = #{SUBTREE_FRESH}", "whole moved subtree"},
    {"wrap.item.left.release\nwrap.release\nwrap.item = #{SUBTREE_FRESH}", "requires a definitely moved"},
    {"wrap.item.left.release\nwrap.item = Pair(ByteBuffer).new((try \"XY\".encode), (try \"ST\".encode))", "exact owning specialization"},
    {"wrap.item.left.release\nfresh = #{SUBTREE_FRESH}\nwrap.item = fresh", "explicit move"},
    {"wrap.item.left.release\nfresh = #{SUBTREE_FRESH}\nfresh.right.release\nwrap.item = fresh.move", "partially moved"},
    {"wrap.item.left.release\nfresh = #{SUBTREE_FRESH}\nwrap.item = fresh.move\nfresh.tag", "moved or released"},
    {"wrap.item.left.release\nfresh = #{SUBTREE_FRESH}\nv = fresh.right.slice\nwrap.item = fresh.move\nv[0]", "while a byte slice is borrowed"},
    {"while true\nwrap.item.left.release\nif true\nnext\nend\nwrap.item = #{SUBTREE_FRESH}\nend", "loop may repeat"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} through #{body.lines.last} (#{reason})" do
      LoanHost.refuse_descriptor(loan_owner(SUBTREE_INIT + body + "\n0", SUBTREE_TYPES), reason)
    end
  end
end

describe "G6i nested transfers and repeated initialization" do
  it "reuses a survivor in the constructor and restores the entry state on both repeats" do
    loan_check(SUBTREE_INIT + <<-ADM, 65676575, 3, SUBTREE_TYPES)
      i = 0
      n = 0
      while i < 2
        old = wrap.item.left.move
        n = n * 100 + old[0]
        wrap.item = Inner(ByteBuffer).new(wrap.item.right.move, 8, old.move)
        i += 1
        if i == 1
          next
        end
      end
      n * 10000 + wrap.item.left[0] * 100 + wrap.item.right[0] + wrap.item.tag
      ADM
  end

  it "evaluates a survivor read before dropping it and publishing the new metadata" do
    loan_check(SUBTREE_INIT + <<-ADM, 886783, 5, SUBTREE_TYPES)
      wrap.item.left.release
      wrap.item = Inner(ByteBuffer).new((try "XY".encode), wrap.item.right[0], (try "ST".encode))
      wrap.item.left[0] * 10000 + wrap.item.tag * 100 + wrap.item.right[0]
      ADM
  end

  it "lets an awaited constructor argument transfer a survivor to a worker" do
    loan_check(SUBTREE_INIT + <<-ADM, 886865, 4, SUBTREE_TYPES)
      old = wrap.item.left.move
      wrap.item = Inner(ByteBuffer).new((try "XY".encode), (await consume(wrap.item.right.move)), old.move)
      wrap.item.left[0] * 10000 + wrap.item.tag * 100 + wrap.item.right[0]
      ADM
  end

  it "hands off new metadata and storage in field order after either branch restores the subtree" do
    relay = <<-ADM
      async def relay(w : Wrapper(Inner(ByteBuffer), ByteBuffer)) : Int32
        w.item.left[0] * 1000000 + w.item.tag * 10000 + w.item.right[0] * 100 + w.spare[0]
      end

      ADM
    loan_check(SUBTREE_INIT + <<-ADM, 88078369, 5, SUBTREE_TYPES + relay)
      wrap.item.left.release
      if wrap.spare[0] == 69
        wrap.item = #{SUBTREE_FRESH}
      else
        fresh = #{SUBTREE_FRESH}
        wrap.item = fresh.move
      end
      await relay(wrap.move)
      ADM
  end

  it "retains a descendant's metadata across an enclosing replacement" do
    box = <<-ADM
      struct Box(T)
        getter value : T
        getter id : Int32
        def initialize(@value : T, @id : Int32)
        end
      end

      ADM
    loan_check(<<-ADM, 3071165, 4, SUBTREE_TYPES + box)
      item = Inner(ByteBuffer).new(p.left.move, 3, p.right.move)
      part = Box(Inner(ByteBuffer)).new(item.move, 5)
      outer = Box(Box(Inner(ByteBuffer))).new(part.move, 13)
      old = outer.value.value.move
      fresh = #{SUBTREE_FRESH}
      outer.value = Box(Inner(ByteBuffer)).new(fresh.move, 11)
      old.tag * 1000000 + outer.value.value.tag * 10000 + outer.value.id * 100 + old.left[0]
      ADM
  end

  it "exchanges two complete subtrees through an independent local" do
    loan_check(<<-ADM, 88036783, 4, SUBTREE_TYPES)
      item = Inner(ByteBuffer).new(p.left.move, 3, p.right.move)
      next_item = #{SUBTREE_FRESH}
      both = Pair(Inner(ByteBuffer)).new(item.move, next_item.move)
      old = both.left.move
      both.left = both.right.move
      both.right = old.move
      both.left.left[0] * 1000000 + both.right.tag * 10000 + both.right.right[0] * 100 + both.left.right[0]
      ADM
  end
end

describe "G6i subtree boundaries" do
  it "rejects an allocating subtree replacement under the entry point's no alloc contract" do
    source = loan_owner(SUBTREE_INIT + "wrap.item.left.release\nwrap.item = #{SUBTREE_FRESH}\nwrap.item.tag", SUBTREE_TYPES)
    source = source.sub(/async def consume.*?\nend\n/m, "").sub("fun exercise() : Int32", "fun exercise() : Int32 no alloc")
    LoanHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end

  it "requires exact nominal identity even at identical offsets and widths" do
    types = SUBTREE_TYPES + SUBTREE_TYPES.split("struct Wrapper").first.sub("Inner(T)", "Other(T)")
    body = SUBTREE_INIT + "wrap.item.left.release\nwrap.item = #{SUBTREE_FRESH.sub("Inner(", "Other(")}\n0"
    LoanHost.refuse_descriptor(loan_owner(body, types), "exact owning specialization")
  end

  it "rejects a surviving subtree loan and a write through a borrowed root" do
    body = <<-ADM
      first = Inner(ByteBuffer).new(p.left.move, 3, p.right.move)
      second = #{SUBTREE_FRESH}
      rows = Pair(Inner(ByteBuffer)).new(first.move, second.move)
      wrap = Wrapper(Pair(Inner(ByteBuffer)), ByteBuffer).new(rows.move, (try "QR".encode))
      wrap.item.left.left.release
      view = wrap.item.right.borrow
      first_new = #{SUBTREE_FRESH}
      second_new = #{SUBTREE_FRESH}
      wrap.item = Pair(Inner(ByteBuffer)).new(first_new.move, second_new.move)
      view.tag
      ADM
    LoanHost.refuse_descriptor(loan_owner(body, SUBTREE_TYPES), "struct loan is live")
    alias_body = SUBTREE_INIT + "view = wrap.borrow\nview.item = #{SUBTREE_FRESH}\n0"
    LoanHost.refuse_descriptor(loan_owner(alias_body, SUBTREE_TYPES), "of a local owner")
  end

  it "uses the new contents after a cancelled inner scope or a normal exit" do
    loan_check(SUBTREE_INIT + <<-ADM, 88783, 7, SUBTREE_TYPES)
      i = 0
      while i < 2
        scope do
          wrap.item.left.release
          match i == 0
          when true
            wrap.item = #{SUBTREE_FRESH}
            scope.cancel
          when false
            fresh = #{SUBTREE_FRESH}
            wrap.item = fresh.move
          end
        end
        i += 1
      end
      wrap.item.left[0] * 1000 + wrap.item.tag * 100 + wrap.item.right[0]
      ADM
  end
end

private ROOT_PAIR = "Pair(ByteBuffer).new((try \"XY\".encode), (try \"ST\".encode))"

describe "G6j restoring a local owning structure" do
  it "keeps both generations' values and moves through independent frame words" do
    loan_check(<<-ADM, 3076583, 4, SUBTREE_TYPES)
      initial = Inner(ByteBuffer).new(p.left.move, 3, p.right.move)
      item = initial.move
      old = item.move
      view = old.left.slice
      item = #{SUBTREE_FRESH}
      old.tag * 1000000 + item.tag * 10000 + view[0] * 100 + item.right[0]
      ADM
  end

  it "replaces a partially moved root in another scope and keeps the extracted owner" do
    loan_check(<<-ADM, 658883, 4)
      old = p.left.move
      scope do
        fresh = #{ROOT_PAIR}
        p = fresh.move
        scope.cancel
      end
      old[0] * 10000 + p.left[0] * 100 + p.right[0]
      ADM
  end

  it "recovers a common vacancy after either a complete move or release" do
    loan_check(<<-ADM, 8883, 4)
      if p.left[0] == 65
        old = p.move
      else
        p.release
      end
      p = (#{ROOT_PAIR})
      p.left[0] * 100 + p.right[0]
      ADM
  end

  it "rotates a survivor on explicit and implicit repeats without fresh payloads" do
    loan_check(<<-ADM, 65676567)
      n = 0
      i = 0
      while i < 2
        old = p.left.move
        n = n * 100 + old[0]
        p = Pair(ByteBuffer).new(p.right.move, old.move)
        i += 1
        if i == 1
          next
        end
      end
      n * 10000 + p.left[0] * 100 + p.right[0]
      ADM
  end

  it "swaps whole locals using stable slots and no new payloads" do
    loan_check(<<-ADM, 8865, 4)
      q = #{ROOT_PAIR}
      tmp = p.move
      p = q.move
      q = tmp.move
      p.left[0] * 100 + q.left[0]
      ADM
  end
end

describe "G6j ownership across task and lexical boundaries" do
  it "restores an incoming worker parameter on its first assignment" do
    relay = <<-ADM
      async def rebuild(pair : Pair(ByteBuffer)) : Int32
        old = pair.left.move
        pair = Pair(ByteBuffer).new(pair.right.move, old.move)
        pair.left[0] * 100 + pair.right[0]
      end

      ADM
    loan_check("await rebuild(p.move)", 6765, 2, relay)
  end

  it "keeps the worker's previous generation separate from a new one in the caller" do
    relay = <<-ADM
      async def take(pair : Pair(ByteBuffer)) : Int32
        yield_now()
        pair.left[0]
      end

      ADM
    loan_check(<<-ADM, 6583, 4, relay)
      job = take(p.move)
      p = #{ROOT_PAIR}
      n = await job
      n * 100 + p.right[0]
      ADM
  end

  it "rebuilds a root after a nested extraction and a last read of the survivor" do
    loan_check(SUBTREE_INIT + <<-ADM, 650769, 5, SUBTREE_TYPES)
      old = wrap.item.left.move
      fresh = #{SUBTREE_FRESH}
      wrap = Wrapper(Inner(ByteBuffer), ByteBuffer).new(fresh.move, wrap.spare.move)
      old[0] * 10000 + wrap.item.tag * 100 + wrap.spare[0]
      ADM
  end

  it "ends a survivor loan at its last read and restores both match arms" do
    loan_check(<<-ADM, 6788, 4)
      p.left.release
      view = p.right.slice
      n = view[0]
      match n == 67
      when true
        fresh = #{ROOT_PAIR}
        p = (fresh.move)
      when false
        p = #{ROOT_PAIR}
      end
      n * 100 + p.left[0]
      ADM
  end
end

describe "G6j local initialization guards" do
  {
    {"p = #{ROOT_PAIR}", "root initialization requires a definitely moved"},
    {"if true\np.release\nend\np = #{ROOT_PAIR}", "on every continuing path"},
    {"old = p.move\nn = p.left[0]\np = old.move", "moved or released"},
    {"p.release\np.left = try \"XY\".encode\np = #{ROOT_PAIR}", "whole moved subtree"},
    {"if true\nold = p.move\nelse\np.left.release\np.right.release\nend\np.left = try \"XY\".encode\np = #{ROOT_PAIR}", "whole moved subtree"},
    {"view = p.borrow\nview = #{ROOT_PAIR}", "through a loan"},
    {"p.left.release\nv = p.right.slice\np = #{ROOT_PAIR}\nv[0]", "while a byte slice is borrowed"},
    {"v = p.borrow\np.release\np = #{ROOT_PAIR}\nv.left[0]", "struct loan is live"},
    {"p.release\nfresh = #{ROOT_PAIR}\np = fresh", "explicit move"},
    {"p.release\nfresh = #{ROOT_PAIR}\nfresh.left.release\np = fresh.move", "partially moved"},
    {"p.release\nfresh = #{ROOT_PAIR}\np = fresh.move\nfresh.left[0]", "moved or released"},
    {"p.release\np = #{SUBTREE_FRESH}", "exact owning specialization"},
    {"p.release\np = 42", "constructor or an explicit move"},
    {"job = spawn do\np = p.move\n0\nend\njob.join", "cannot be captured"},
    {"while true\nold = p.move\nif true\nnext\nend\np = old.move\nend", "loop may repeat"},
    {"buf = p.left.move\nbuf.release\nbuf = try \"zz\".encode", "requires a fresh local"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} through #{body.lines.last} (#{reason})" do
      LoanHost.refuse_descriptor(loan_owner(body + "\n0", SUBTREE_TYPES), reason)
    end
  end

  it "counts reserved root slots while staging the last operand" do
    other = Array.new(61) { |i| "buf#{i} = try ByteBuffer.new(1)" }.join("\n")
    body = "p.release\n#{other}\np = #{ROOT_PAIR}\n0"
    LoanHost.refuse_descriptor(loan_owner(body), "at most 64 buffers")
  end

  it "requires a result after the assignment" do
    LoanHost.refuse_descriptor(loan_owner("p.release\np = #{ROOT_PAIR}"), "requires a following result")
  end

  it "keeps the allocating worker outside a no alloc entry point" do
    source = loan_owner("p.release\np = #{ROOT_PAIR}\np.left[0]")
    source = source.sub(/async def consume.*?\nend\n/m, "").sub("fun exercise() : Int32", "fun exercise() : Int32 no alloc")
    LoanHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end
end

private SPLIT_PAIR   = "if p.left[0] == 65\nold = p.left.move\nelse\nold = p.right.move\nend"
private SPLIT_ITEM   = "if true\nwrap.item.left.release\nelse\nwrap.item.right.release\nend"
private REBUILD_WRAP = "fresh = #{SUBTREE_FRESH}\nwrap = Wrapper(Inner(ByteBuffer), ByteBuffer).new(fresh.move, wrap.spare.move)"

describe "G6k whole initialization after conditional moves" do
  it "replaces a different survivor on each if edge" do
    loan_check("#{SPLIT_PAIR}\np = #{ROOT_PAIR}\np.left[0] * 100 + p.right[0]", 8883, 4)
  end

  it "joins only continuing match arms and moves both generations" do
    loan_check(<<-ADM, 8883, 4)
      match p.left.size
      when 1
        old = p.left.move
      when 2
        old = p.right.move
      else
        return -2
      end
      fresh = #{ROOT_PAIR}
      p = fresh.move
      q = p.move
      q.left[0] * 100 + q.right[0]
      ADM
  end

  it "accepts a shared vacancy with a conditional survivor" do
    loan_check("p.left.release\nif true\np.right.release\nend\np = #{ROOT_PAIR}\np.right[0]", 83, 4)
  end

  it "preserves the inner proof across an outer join and clears it before next" do
    loan_check(<<-ADM, 15088, 6)
      i = 0
      n = 0
      while i < 2
        if i < 2
          if i == 0
            n = await consume(p.left.move)
          else
            n += await consume(p.right.move)
          end
        else
          p.release
        end
        p = #{ROOT_PAIR}
        i += 1
        next
      end
      n * 100 + p.left[0]
      ADM
  end

  {
    "scope cancellation" => "scope do\nif true\np.left.release\nscope.cancel\nend\np.right.release\nend",
    "break"              => "while true\nif false\np.left.release\nbreak\nend\np.right.release\nbreak\nend",
  }.each do |edge, body|
    it "includes both #{edge} exits" do
      loan_check("#{body}\np = #{ROOT_PAIR}\np.left[0]", 88, 4)
    end
  end

  it "keeps disjoint vacancies after filling a separate common hole" do
    loan_check(SUBTREE_INIT + <<-ADM, 779, 6, SUBTREE_TYPES)
      wrap.spare.release
      #{SPLIT_ITEM}
      wrap.spare = try "OP".encode
      #{REBUILD_WRAP}
      wrap.item.tag * 100 + wrap.spare[0]
      ADM
  end
end

describe "G6k guards on conditional initialization" do
  {
    "an intact implicit else" => "if true\np.left.release\np.right.release\nend",
    "an intact outer arm"     => "if true\n#{SPLIT_PAIR}\nelse\nyield_now()\nend",
    "a restored inner arm"    => "if true\n#{SPLIT_PAIR}\np = #{ROOT_PAIR}\nelse\np.left.release\nend",
    "an intact match arm"     => "match p.left.size\nwhen 1\np.left.release\nwhen 2\np.right.release\nelse\nyield_now()\nend",
    "two independent skips"   => "if true\np.left.release\nend\nif false\np.right.release\nend",
    "a zero-trip loop"        => "while p.left.size > 0\n#{SPLIT_PAIR}\nbreak\nend",
    "a different root"        => "q = #{ROOT_PAIR}\nif true\np.left.release\nelse\nq.right.release\nend",
    "a repaired common hole"  => "p.left.release\nif true\np.right.release\nend\np.left = try \"XY\".encode",
  }.each do |label, body|
    it "rejects #{label}" do
      LoanHost.refuse_descriptor(loan_owner("#{body}\np = #{ROOT_PAIR}\n0"), "on every continuing path")
    end
  end

  {"n = p.left.size", "v = p.right.slice", "old = p.left.move", "p.right.release", "q = p.move",
   "p = Pair(ByteBuffer).new(p.left.move, (try \"ST\".encode))"}.each do |op|
    it "still rejects #{op} before replacement" do
      LoanHost.refuse_descriptor(loan_owner("#{SPLIT_PAIR}\n#{op}\np = #{ROOT_PAIR}\n0"), "may have been moved or released")
    end
  end

  it "cannot spend the same proof twice" do
    LoanHost.refuse_descriptor(loan_owner("#{SPLIT_PAIR}\np = #{ROOT_PAIR}\np = #{ROOT_PAIR}\n0"), "root initialization requires a definitely moved")
  end

  it "rejects a backedge before replacement" do
    LoanHost.refuse_descriptor(loan_owner("while true\n#{SPLIT_PAIR}\nif true\nnext\nend\np = #{ROOT_PAIR}\nend\n0"), "loop may repeat")
  end

  it "cannot spend a repaired child's vacancy on its parent" do
    body = SUBTREE_INIT + "#{SPLIT_ITEM}\nwrap.item = #{SUBTREE_FRESH}\n#{REBUILD_WRAP}\n0"
    LoanHost.refuse_descriptor(loan_owner(body, SUBTREE_TYPES), "root initialization requires a definitely moved")
  end

  it "rejects a loan crossing restoration even on a definite sibling" do
    body = SUBTREE_INIT + "v = wrap.spare.slice\n#{SPLIT_ITEM}\n#{REBUILD_WRAP}\nv[0]"
    LoanHost.refuse_descriptor(loan_owner(body, SUBTREE_TYPES), "while a byte slice is borrowed")
  end

  it "retains the transitive allocation effect" do
    source = loan_owner("#{SPLIT_PAIR}\np = #{ROOT_PAIR}\np.left[0]").sub(/async def consume.*?\nend\n/m, "")
    source = source.sub("fun exercise() : Int32", "fun exercise() : Int32 no alloc")
    LoanHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end
end

describe "G6k boundary cases for root vacancies" do
  it "restores a worker parameter after a whole move or a field move" do
    relay = <<-ADM
      async def rebuild(pair : Pair(ByteBuffer)) : Int32 fails AllocationError
        if pair.left.size == 2
          old = pair.move
        else
          old = pair.left.move
        end
        pair = #{ROOT_PAIR}
        pair.left[0] * 100 + pair.right[0]
      end

      ADM
    loan_check("try await rebuild(p.move)", 8883, 4, relay)
  end

  it "keeps a definite sibling movable after joining nested leaves" do
    loan_check(SUBTREE_INIT + "#{SPLIT_ITEM}\n#{REBUILD_WRAP}\nwrap.item.tag * 100 + wrap.spare[0]", 769, 5, SUBTREE_TYPES)
  end

  it "cannot authorize a descendant after moving its parent on one match arm" do
    body = SUBTREE_INIT + <<-ADM
      match wrap.spare.size
      when 1
        wrap.release
      when 2
        wrap.item.left.release
      else
        wrap.item.right.release
      end
      wrap.item = #{SUBTREE_FRESH}
      ADM
    {"", "\n#{REBUILD_WRAP}"}.each do |suffix|
      LoanHost.refuse_descriptor(loan_owner(body + suffix + "\n0", SUBTREE_TYPES), "whole moved subtree")
    end
  end

  it "cannot count a repaired subtree as an additional vacancy" do
    body = SUBTREE_INIT + <<-ADM
      wrap.item.release
      if true
        wrap.spare.release
      end
      wrap.item = #{SUBTREE_FRESH}
      wrap = Wrapper(Inner(ByteBuffer), ByteBuffer).new((#{SUBTREE_FRESH}), (try "OP".encode))
      0
      ADM
    LoanHost.refuse_descriptor(loan_owner(body, SUBTREE_TYPES), "on every continuing path")
  end

  it "counts both conditional slots while staging the last operand" do
    other = Array.new(61) { |i| "buf#{i} = try ByteBuffer.new(1)" }.join("\n")
    LoanHost.refuse_descriptor(loan_owner("#{SPLIT_PAIR}\n#{other}\np = #{ROOT_PAIR}\n0"), "at most 64 buffers")
  end
end

private REFILL_ITEM = "wrap.item = #{SUBTREE_FRESH}"
private BOTH_INNERS = <<-ADM
  a1 = Inner(ByteBuffer).new(p.left.move, 3, p.right.move)
  a2 = #{SUBTREE_FRESH}
  wrap = Wrapper(Inner(ByteBuffer), Inner(ByteBuffer)).new(a1.move, a2.move)

  ADM

describe "G6l conditional subtree reinitialization" do
  it "keeps a sibling view live across opposite moves and a single publication" do
    loan_check(SUBTREE_INIT + <<-ADM, 88078369, 5, SUBTREE_TYPES)
      v = wrap.spare.slice
      if wrap.spare.size == 2
        old = wrap.item.left.move
      else
        old = wrap.item.right.move
      end
      #{REFILL_ITEM}
      wrap.item.left[0] * 1000000 + wrap.item.tag * 10000 + wrap.item.right[0] * 100 + v[0]
      ADM
  end

  it "permits a whole move of the target on one match arm and moves in the new value" do
    loan_check(SUBTREE_INIT + <<-ADM, 783, 5, SUBTREE_TYPES)
      match wrap.spare.size
      when 1
        old = wrap.item.move
      when 2
        old = wrap.item.right.move
      else
        old = wrap.item.left.move
      end
      fresh = #{SUBTREE_FRESH}
      wrap.item = fresh.move
      rebuilt = wrap.move
      rebuilt.item.tag * 100 + rebuilt.item.right[0]
      ADM
  end

  it "accepts a common vacancy with a conditional survivor" do
    loan_check(SUBTREE_INIT + "wrap.item.left.release\nif true\nwrap.item.right.release\nend\n#{REFILL_ITEM}\nwrap.item.tag", 7, 5, SUBTREE_TYPES)
  end

  it "preserves proof for a separate subtree when installing the first" do
    loan_check(BOTH_INNERS + <<-ADM, 8883, 8, SUBTREE_TYPES)
      if wrap.item.tag == 3
        wrap.item.left.release
        wrap.spare.right.release
      else
        wrap.item.right.release
        wrap.spare.left.release
      end
      #{REFILL_ITEM}
      wrap.spare = #{SUBTREE_FRESH}
      wrap.item.left[0] * 100 + wrap.spare.right[0]
      ADM
  end

  it "publishes on both loop iterations and preserves the entry snapshot" do
    loan_check(SUBTREE_INIT + <<-ADM, 15007, 7, SUBTREE_TYPES)
      n = 0
      i = 0
      while i < 2
        if i == 0
          n = await consume(wrap.item.left.move)
        else
          n += await consume(wrap.item.right.move)
        end
        #{REFILL_ITEM}
        i += 1
        next
      end
      n * 100 + wrap.item.tag
      ADM
  end

  {
    "scope.cancel"    => "scope do\nif true\nwrap.item.left.release\nscope.cancel\nend\nwrap.item.right.release\nend",
    "break"           => "while true\nif false\nwrap.item.left.release\nbreak\nend\nwrap.item.right.release\nbreak\nend",
    "nested branches" => "if true\n#{SPLIT_ITEM}\nelse\nwrap.item.release\nend",
  }.each do |edge, body|
    it "uses only the continuing #{edge} edges" do
      loan_check(SUBTREE_INIT + "#{body}\n#{REFILL_ITEM}\nwrap.item.tag", 7, 5, SUBTREE_TYPES)
    end
  end
end

describe "G6l projection and ancestor guards" do
  {
    "an intact alternative"               => "if true\nwrap.item.left.release\nwrap.item.right.release\nend",
    "only a sibling vacancy on one path"  => "if true\nwrap.item.left.release\nelse\nwrap.spare.release\nend",
    "an intact path behind a nested join" => "if true\n#{SPLIT_ITEM}\nend",
    "a zero-trip loop"                    => "while wrap.spare.size > 0\n#{SPLIT_ITEM}\nbreak\nend",
    "a repaired common vacancy"           => "wrap.item.left.release\nif true\nwrap.item.right.release\nend\nwrap.item.left = try \"X\".encode",
  }.each do |label, body|
    it "rejects #{label} even if a root replacement is indexed" do
      source = SUBTREE_INIT + "#{body}\n#{REFILL_ITEM}\n#{REBUILD_WRAP}\n0"
      LoanHost.refuse_descriptor(loan_owner(source, SUBTREE_TYPES), "subtree initialization requires a moved or released field on every continuing path")
    end
  end

  it "invalidates a parent proof carried by an untouched conditional sibling" do
    body = SUBTREE_INIT + <<-ADM
      if true
        wrap.item.left.release
        wrap.spare.release
      else
        wrap.item.right.release
      end
      #{REFILL_ITEM}
      #{REBUILD_WRAP}
      0
      ADM
    LoanHost.refuse_descriptor(loan_owner(body, SUBTREE_TYPES), "root initialization requires a moved or released field on every continuing path")
  end

  it "cannot spend a subtree proof twice" do
    source = SUBTREE_INIT + "#{SPLIT_ITEM}\n#{REFILL_ITEM}\n#{REFILL_ITEM}\n0"
    LoanHost.refuse_descriptor(loan_owner(source, SUBTREE_TYPES), "subtree initialization requires a definitely moved")
  end

  it "does not revive a parent moved before an inner join" do
    body = SUBTREE_INIT + <<-ADM
      if true
        if false
          moved = wrap.move
        else
          wrap.item.left.release
        end
      else
        wrap.item.right.release
      end
      #{REFILL_ITEM}
      #{REBUILD_WRAP}
      0
      ADM
    LoanHost.refuse_descriptor(loan_owner(body, SUBTREE_TYPES), "whole moved subtree")
  end

  it "retains the transitive allocation effect across conditional replacement" do
    body = SUBTREE_INIT + "#{SPLIT_ITEM}\n#{REFILL_ITEM}\nwrap.item.tag"
    source = loan_owner(body, SUBTREE_TYPES).sub(/async def consume.*?\nend\n/m, "")
    source = source.sub("fun exercise() : Int32", "fun exercise() : Int32 no alloc")
    LoanHost.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end
end

private NESTED_BOX = SUBTREE_TYPES + <<-ADM
  struct Box(T)
    getter item : T
    def initialize(@item : T)
    end
  end

  ADM

describe "G6l overlapping projections" do
  it "distinguishes three projections with identical offsets and owner sets" do
    loan_check(<<-ADM, 8883, 4, NESTED_BOX)
      w = Box(Pair(ByteBuffer)).new(p.move)
      outer = Box(Box(Pair(ByteBuffer))).new(w.move)
      if true
        old = outer.item.item.left.move
      else
        old = outer.item.item.right.move
      end
      outer.item.item = #{ROOT_PAIR}
      outer.item.item.left[0] * 100 + outer.item.item.right[0]
      ADM
  end

  it "blocks a deeper write when only an outside sibling is definitely vacant" do
    body = SUBTREE_INIT + <<-ADM
      outer = Box(Wrapper(Inner(ByteBuffer), ByteBuffer)).new(wrap.move)
      match outer.item.spare.size
      when 0
        outer.item.release
      when 1
        outer.item.item.left.release
        outer.item.spare.release
      else
        outer.item.item.right.release
        outer.item.spare.release
      end
      outer.item.item = #{SUBTREE_FRESH}
      fresh = #{SUBTREE_FRESH}
      outer.item = Wrapper(Inner(ByteBuffer), ByteBuffer).new(fresh.move, (try "EF".encode))
      0
      ADM
    LoanHost.refuse_descriptor(loan_owner(body, NESTED_BOX), "whole moved subtree")
  end

  it "rejects a nested replacement overlapping a live loan" do
    body = SUBTREE_INIT + <<-ADM
      outer = Box(Wrapper(Inner(ByteBuffer), ByteBuffer)).new(wrap.move)
      v = outer.item.spare.slice
      if true
        outer.item.item.left.release
      else
        outer.item.item.right.release
      end
      fresh = #{SUBTREE_FRESH}
      outer.item = Wrapper(Inner(ByteBuffer), ByteBuffer).new(fresh.move, (try "EF".encode))
      v[0]
      ADM
    LoanHost.refuse_descriptor(loan_owner(body, NESTED_BOX), "while a byte slice is borrowed")
  end

  it "can stage a definite leaf of the partially moved target itself" do
    loan_check(SUBTREE_INIT + <<-ADM, 769, 5, NESTED_BOX)
      outer = Box(Wrapper(Inner(ByteBuffer), ByteBuffer)).new(wrap.move)
      if true
        outer.item.item.left.release
      else
        outer.item.item.right.release
      end
      fresh = #{SUBTREE_FRESH}
      outer.item = Wrapper(Inner(ByteBuffer), ByteBuffer).new(fresh.move, outer.item.spare.move)
      outer.item.item.tag * 100 + outer.item.spare[0]
      ADM
  end

  it "uses the other subtree's independent proof when subsequently restoring the root" do
    loan_check(BOTH_INNERS + <<-ADM, 8883, 8, SUBTREE_TYPES)
      if true
        wrap.item.left.release
        wrap.spare.right.release
      else
        wrap.item.right.release
        wrap.spare.left.release
      end
      #{REFILL_ITEM}
      fresh = #{SUBTREE_FRESH}
      wrap = Wrapper(Inner(ByteBuffer), Inner(ByteBuffer)).new(wrap.item.move, fresh.move)
      wrap.item.left[0] * 100 + wrap.spare.right[0]
      ADM
  end
end

describe "G6m nested loan continuations" do
  it "refills before an inner next only when the outer iteration cannot repeat" do
    body = <<-ADM
      i = 0
      while i <= flag
        n += view[i]
        #{REFILL}
        i += 1
        j = 0
        until j == flag
          j += 1
          next
        end
        break
      end
      n
      ADM
    loan_fixed_check(body, 155, 155)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("break", "next")), "while a byte slice is borrowed")
  end

  it "keeps an outer exit read on the zero-trip path only" do
    loan_fixed_check(<<-ADM, 66, 155)
      while flag == 1
        n = view[0]
        #{REFILL}
        while true
          break
        end
        return n
      end
      view[1]
      ADM
  end

  it "moves a field after the last struct read before two nested loop heads" do
    loan_check(<<-ADM, 6566)
      loan = p.borrow
      n = 0
      while true
        n = loan.left[0] * 100
        n += await consume(p.left.move)
        p.right.slice.lines.each do |line|
          i = 0
          while i < line.size
            i += 1
            next
          end
          next
        end
        break
      end
      n
      ADM
  end

  it "keeps the old generation protected through a real repeat even after restoring the slot" do
    body = <<-ADM
      loan = p.borrow
      n = 0
      i = 0
      while i < 2
        n = loan.left[0]
        p.left.release
        p.left = try "XY".encode
        j = 0
        until j == 2
          j += 1
          next
        end
        i += 1
        break
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("break", "next")), "while a byte slice is borrowed")
    fresh = body.sub("loan = p.borrow\n", "").sub("n = loan.left", "loan = p.borrow\nn = loan.left")
    loan_check(fresh.sub("break", "next"), 8888, 4)
  end

  it "binds cancellation to the inner scope and skips the outer successor on return" do
    loan_fixed_check(<<-ADM, 66, 155)
      scope do
        if flag == 1
          n = view[0]
          #{REFILL}
          scope do
            scope.cancel
          end
          return n
        end
      end
      view[1]
      ADM
  end

  it "discards a synthetic repeat when all paths leave through a branch or match" do
    loan_fixed_check(<<-ADM, 155, 156)
      while true
        n = view[flag]
        #{REFILL}
        while n < 156
          break
        end
        if flag == 0
          break
        else
          match flag
          when 1 then break
          else return -2
          end
        end
      end
      n
      ADM
  end

  it "separates next in a listener from the outer loop and keeps the event order" do
    loan_fixed_check(<<-ADM, 15510, 15511)
      events = Channel(Int32).new(2)
      events.send(1)
      events.send(flag)
      events.close
      while true
        n = view[0]
        #{REFILL}
        listen events do
          on message do |item|
            n = n * 10 + item
            next
          end
        end
        break
      end
      n
      ADM
  end

  it "allows an inner next after the last read in a listener handler" do
    loan_fixed_check(<<-ADM, 155, 156)
      events = Channel(Int32).new(1)
      events.send(flag)
      listen events do
        on message do |item|
          n = view[item]
          #{REFILL}
          i = 0
          while i < item
            i += 1
            next
          end
          break
        end
      end
      n
      ADM
  end

  {
    "outer fallthrough"               => "i = 0\nwhile i < 2\nn += view[0]\n#{REFILL}\ni += 1\nwhile flag == 0\nbreak\nend\nend\nn",
    "inner test"                      => "while true\n#{REFILL}\nuntil n == view.size\nbreak\nend\nbreak\nend\nn",
    "inner body"                      => "while true\n#{REFILL}\nwhile flag == 1\nn = view[0]\nbreak\nend\nbreak\nend\nn",
    "outer break after inner break"   => "while flag == 1\nwhile true\nbreak\nend\n#{REFILL}\nbreak\nend\nview[0]",
    "outer cancel after inner cancel" => "scope do\nscope do\nscope.cancel\nend\n#{REFILL}\nscope.cancel\nend\nview[1]",
    "inner successor"                 => "while true\n#{REFILL}\nwhile true\nbreak\nend\nn = view[1]\nbreak\nend\nn",
    "outer successor"                 => "while flag == 1\n#{REFILL}\nwhile true\nbreak\nend\nbreak\nend\nview[0]",
    "break across scope"              => "while flag == 1\n#{REFILL}\nscope do\nbreak\nend\nreturn n\nend\nview[0]",
    "next across scope"               => "while true\nn = view[0]\n#{REFILL}\nscope do\nnext\nend\nbreak\nend\nn",
    "cancel across loops"             => "scope do\n#{REFILL}\nwhile true\nuntil false\nscope.cancel\nend\nend\nreturn n\nend\nview[1]",
    "sibling next"                    => "while true\nn = view[0]\n#{REFILL}\nif flag == 0\nwhile true\nbreak\nend\nelse\nnext\nend\nbreak\nend\nn",
    "implicit else"                   => "while true\nn = view[0]\n#{REFILL}\nif flag == 0\nbreak\nend\nend\nn",
    "one continuing match"            => "while true\nn = view[0]\n#{REFILL}\nmatch flag\nwhen 0 then break\nelse n += 1\nend\nend\nn",
    "explicit arm next"               => "while true\nn = view[0]\n#{REFILL}\nmatch flag\nwhen 0 then break\nelse next\nend\nend\nn",
    "guard failure"                   => "while true\nn = view[0]\n#{REFILL}\nmatch flag\nwhen 0 if false then break\nelse n += 1\nend\nend\nn",
    "listener cancellation"           => "scope do\nch = Channel(Int32).new(1)\nch.send(1)\n#{REFILL}\nlisten ch do\non message do |_|\nscope.cancel\nend\nend\nreturn n\nend\nview[0]",
  }.each do |path, body|
    it "protects a reachable read via #{path}" do
      LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    end
  end
end

describe "G6m combinations of loop and scope exits" do
  it "rejects a refill exactly when a reachable arm leads to another read" do
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("nested-loan") do |dir|
      path = File.join(dir, "cases.adm")
      # Only next and fallthrough return to the read at the head.
      # Break returns from inside the scope. Cancellation skips that return.
      {false, true}.each do |read_on_break|
        {false, true}.each do |read_on_cancel|
          targets = {"break" => read_on_break, "scope.cancel" => read_on_cancel,
                     "return n" => false, "next" => true, "yield_now()" => true}
          targets.keys.each_repeated_permutation(3) do |arms|
            source = loan_fixed(<<-ADM)
              scope do
                i = 0
                while i < 2
                  n = view[0]
                  #{REFILL}
                  i += 1
                  j = 0
                  until j == 2
                    j += 1
                    if j == 1
                      next
                    end
                    break
                  end
                  scope do
                    scope.cancel
                  end
                  unless flag == 0
                    match flag
                    when 1 if i == 1 then #{arms[0]}
                    else #{arms[1]}
                    end
                  else
                    #{arms[2]}
                  end
                end
                return #{read_on_break ? "view[0]" : "n"}
              end
              #{read_on_cancel ? "view[1]" : "n"}
              ADM
            File.write(path, source)
            snapshot = LoanHost.session(dir).run(root_path: path)
            snapshot.readiness.ready_for_semantic_phase?.should be_true, source
            error = AdamasV2.scheduled_lowering_error(snapshot)
            if arms.any? { |arm| targets[arm] }
              error.should_not be_nil, source
              error.not_nil!.should contain("while a byte slice is borrowed"), source
            else
              error.should be_nil, "#{error}\n#{source}"
            end
            checked += 1
          end
        end
      end
    end
    checked.should eq(500)
  end
end

describe "G6n lexical loan ends" do
  it "ends the old view before a guarded match and restores each nested binding" do
    loan_fixed_check(<<-ADM, 162, 157)
      n = view[0]
      #{REFILL}
      match flag
      when view if view == 1
        match view + 1
        when view then n += view
        end
      else n += 7
      end
      n
      ADM
  end

  it "distinguishes the subject, a shadowed branch and a sibling reading the original" do
    loan_fixed_check(<<-ADM, 155, 66)
      match view[flag]
      when view if view == 65
        #{REFILL}
        if flag == 0
          n += view
        end
      else n = view[1]
      end
      n
      ADM
  end

  it "separates an event parameter from a dead pool view across repeated deliveries" do
    loan_fixed_check(<<-ADM, 15510, 15511)
      events = Channel(Int32).new(2)
      events.send(1)
      events.send(flag)
      events.close
      n = view[0]
      #{REFILL}
      listen events do
        on message do |view|
          n = n * 10 + view
          next
        end
      end
      n
      ADM
  end

  it "can reuse a field slot before an unrelated iterator shadows a struct alias" do
    loan_check(<<-ADM, 658867, 3)
      view = p.borrow
      n = view.left[0]
      p.left.release
      p.left = try "XY".encode
      n = n * 100 + p.left[0]
      p.right.slice.lines.each do |view|
        n = n * 100 + view[0]
      end
      n
      ADM
  end

  it "distinguishes a then parameter from an outer view when registering the task" do
    loan_fixed_check(<<-ADM, 155, 156)
      scope do
        first = spawn do
          flag
        end
        n = view[0]
        #{REFILL}
        second = first.then do |view|
          view + 1
        end
        n += second.join - 1
      end
      n
      ADM
  end
end

describe "G6n pattern and selector boundaries" do
  it "binds nested constructor payloads in the guard and restores the sibling's scope" do
    names = <<-ADM
      enum Number
        Value(n : Int32)
      end
      enum Packet
        Data(number : Number)
      end
      ADM
    body = <<-ADM
      n = view[0]
      #{REFILL}
      match Packet::Data(Number::Value(flag))
      when Packet::Data(Number::Value(view)) if view == 1
        task = spawn do
          view + 1
        end
        n += task.join
      else n += 3
      end
      n
      ADM
    loan_run_fixed(names + "\n" + loan_fixed(body), 158, 157)
    LoanHost.refuse_descriptor(names + "\n" + loan_fixed(body.sub("n += 3", "n += view[1]")), "while a byte slice is borrowed")
  end

  it "separates an outcome payload from an old view of the exact buffer being refilled" do
    body = <<-ADM
      n = view[flag]
      match "Z".encode_into(dst)
      when ok(view) then n += view + dst[0]
      else n = -1
      end
      n
      ADM
    loan_fixed_check(body, 156, 157)
    LoanHost.refuse_descriptor(loan_fixed(body + "\nview[0]"), "while a byte slice is borrowed")
  end

  it "distinguishes a message selector from a same-named variable in the handler" do
    body = <<-ADM
      events = Channel(Int32).new(1)
      events.send(flag)
      n = view[0]
      #{REFILL}
      listen events do
        on message do |item|
          n += item
          break
        end
      end
      n
      ADM
    source = loan_fixed(body).gsub("view", "message")
    loan_run_fixed(source, 155, 156)
    LoanHost.refuse_descriptor(source.sub("n += item", "n += message[item]"), "while a byte slice is borrowed")
  end

  it "keeps a real outer read under bare ok, error and cancelled tags" do
    worker = <<-ADM
      enum Fault
        Lost
      end
      async def task(flag : Int32) : Int32 fails Fault no alloc
        if flag == 0
          fail => Fault::Lost
        end
        flag
      end
      ADM
    {"ok", "error", "cancelled"}.each do |tag|
      arms = {"ok", "error", "cancelled"}.map { |name| "when #{name} then n += #{name == tag ? "view[flag]" : "1"}" }
      body = <<-ADM
        scope do
          work = task(flag)
          rows = Task.all_settled({work})
          #{REFILL}
          match rows[0]
          #{arms.join("\n")}
          end
        end
        n
        ADM
      source = worker + "\n" + loan_fixed(body).gsub("view", tag)
      LoanHost.refuse_descriptor(source, "while a byte slice is borrowed")
      loan_run_fixed(source.sub("n += #{tag}[flag]", "n += 1"), 91, 91)
    end
  end
end

describe "G6n outer loan protection" do
  {
    "match subject"      => "#{REFILL}\nmatch view[0]\nwhen view then n += view\nend\nn",
    "iterator header"    => "#{REFILL}\nview.lines.each do |view|\nn += view[0]\nend\nn",
    "cursor pin"         => "view.lines.each do |view|\n#{REFILL}\nbreak\nend\nn",
    "sibling arm"        => "#{REFILL}\nmatch flag\nwhen view if view > 0 then n += view\nelse n += view[0]\nend\nn",
    "other alias"        => "alias_view = view.slice(1)\nmatch flag\nwhen view\n#{REFILL}\nn = alias_view[0] + view\nend\nn",
    "return to caller"   => "match flag\nwhen view\n#{REFILL}\nn += view\nend\nview[0]",
    "next"               => "while n < 2\nn += view[0]\nmatch flag\nwhen view\n#{REFILL}\nnext\nend\nend\nn",
    "break"              => "while true\nmatch flag\nwhen view\n#{REFILL}\nbreak\nend\nend\nview[0]",
    "scope cancellation" => "scope do\nmatch flag\nwhen view\n#{REFILL}\nscope.cancel\nend\nreturn n\nend\nview[0]",
    "other handler"      => "ch = Channel(Int32).new\nlisten ch do\non message do |view|\n#{REFILL}\nnext\nend\non idle_ms(1) do\nn += view[0]\nbreak\nend\nend\nn",
    "after then"         => "scope do\nt = spawn do\nflag\nend\n#{REFILL}\nchild = t.then do |view|\nview + 1\nend\nn += child.join\nend\nview[0]",
  }.each do |path, body|
    it "protects the original bytes through #{path}" do
      LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    end
  end

  it "does not resurrect a struct loan when an inner name leaves scope" do
    body = <<-ADM
      view = p.borrow
      n = view.left[0]
      match n
      when view
        p.left.release
        p.left = try "XY".encode
        n += view
      end
      n + view.left[0]
      ADM
    LoanHost.refuse_descriptor(loan_owner(body), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_owner(body.sub("n = view.left", "other = view.borrow\nn = view.left").sub("n + view.left", "n + other.left")), "while a byte slice is borrowed")
  end
end

describe "G6n nested binding combinations" do
  it "protects two aliases according to the binding visible at each read" do
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-shadow") do |dir|
      path = File.join(dir, "cases.adm")
      # Both aliases point into the same storage. A binding at one
      # depth can hide either alias without changing the other one.
      ["view", "peer", "x"].each_repeated_permutation(2) do |bindings|
        {"view", "peer"}.each do |name|
          3.times do |depth|
            reads_loan = !bindings.first(depth).includes?(name)
            read = reads_loan ? "n += #{name}[0]" : "n += #{name}"
            {false, true}.each do |inside|
              source = loan_fixed(<<-ADM)
                peer = view.slice(1)
                x = 3
                #{REFILL unless inside}
                match flag
                when #{bindings[0]}
                  match flag + 1
                  when #{bindings[1]}
                    #{REFILL if inside}
                    #{depth == 2 ? read : "n += 1"}
                  end
                  #{read if depth == 1}
                end
                #{read if depth == 0}
                n
                ADM
              File.write(path, source)
              snapshot = LoanHost.session(dir).run(root_path: path)
              snapshot.readiness.ready_for_semantic_phase?.should be_true, source
              error = AdamasV2.scheduled_lowering_error(snapshot)
              if reads_loan
                error.should_not be_nil, source
                error.not_nil!.should contain("while a byte slice is borrowed"), source
              else
                error.should be_nil, "#{error}\n#{source}"
              end
              checked += 1
            end
          end
        end
      end
    end
    checked.should eq(108)
  end
end

describe "G6n outcome bindings and ordinary calls" do
  it "shadows the outer view with either a success or an error payload" do
    worker = <<-ADM
      enum Fault
        Lost(code : Int32)
      end
      async def request(flag : Int32) : Int32 fails Fault no alloc
        if flag == 0
          fail => Fault::Lost(7)
        end
        flag
      end
      ADM
    body = <<-ADM
      scope do
        work = request(flag)
        settled = Task.all_settled(work)
        n = view[0]
        #{REFILL}
        match settled[0]
        when ok(view)
          n += view
        when error(view)
          match view
          when Fault::Lost(view) then n += view
          end
        when cancelled then n = -1
        end
      end
      n
      ADM
    loan_run_fixed(worker + "\n" + loan_fixed(body), 162, 156)
  end

  it "counts an ordinary on(message) loop test as an actual read" do
    helper = "def on(input : Bytes) : Bool\ninput[0] == 65\nend\n"
    body = "#{REFILL}\nwhile on(view)\nbreak\nend\nn"
    source = helper + loan_fixed(body).gsub("view", "message")
    LoanHost.refuse_descriptor(source, "while a byte slice is borrowed")
  end
end

describe "G6n scalar names shared with outcome tags" do
  it "knows that a bare name binds a scalar when matching an established integer local" do
    {"ok", "error", "cancelled"}.each do |name|
      body = <<-ADM
        n = view[0]
        #{REFILL}
        match flag
        when view then n += view
        end
        n
        ADM
      loan_run_fixed(loan_fixed(body).gsub("view", name), 155, 156)
    end
  end

  it "recognizes a parenthesized boolean and an enum constructor as ordinary subjects" do
    body = <<-ADM
      n = view[0]
      #{REFILL}
      match (true)
      when view if view then n += 1
      else n = -1
      end
      match Marker::Set
      when view
        match view
        when Marker::Set then n += 2
        end
      end
      n
      ADM
    source = "enum Marker
Set
end
" + loan_fixed(body).gsub("view", "ok")
    loan_run_fixed(source, 158, 158)
  end

  it "keeps an outer read under a named infallible settlement with no error type" do
    body = <<-ADM
      scope do
        work = spawn do
          flag
        end
        rows = Task.all_settled(work)
        result = rows[0]
        ok = dst.slice
        #{REFILL}
        match result
        when ok then n += ok[0]
        when cancelled then n = -1
        end
      end
      n
      ADM
    source = loan_fixed(body)
    LoanHost.refuse_descriptor(source, "while a byte slice is borrowed")
    loan_run_fixed(source.sub("n += ok[0]", "n += 1"), 91, 91)
  end

  it "does not reuse the outer scalar type when a completion handler rebinds the subject" do
    body = <<-ADM
      scope do
        work = spawn do
          flag
        end
        #{REFILL}
        listen do
          on completed(work) do |flag|
            match flag
            when ok then n += view[0]
            when cancelled then n = -1
            end
            break
          end
        end
      end
      n
      ADM
    source = loan_fixed(body).gsub("view", "ok")
    LoanHost.refuse_descriptor(source, "while a byte slice is borrowed")
    loan_run_fixed(source.sub("n += ok[0]", "n += 1"), 91, 91)
  end
end

describe "G6o task scope exits" do
  it "ends the loan before a nested return while protecting the zero-trip read" do
    loan_fixed_check(<<-ADM, 66, 155)
      while flag == 1
        n = view[0]
        #{REFILL}
        scope do
          scope do
            return n
          end
        end
      end
      view[1]
      ADM
  end

  it "keeps the explicit loop target across two scopes without adding an implicit repeat" do
    body = <<-ADM
      while true
        n = view[flag]
        #{REFILL}
        scope do
          scope do
            break
          end
        end
      end
      n
      ADM
    LoanHost.refuse_descriptor(loan_fixed(body.sub("break", "next")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body + "\nview[1]"), "while a byte slice is borrowed")
    loan_fixed_check(body, 155, 156)
  end

  it "absorbs an inner cancellation before the enclosing return" do
    loan_fixed_check(<<-ADM, 155, 156)
      while true
        n = view[flag]
        #{REFILL}
        scope do
          scope do
            scope.cancel
          end
          return n
        end
      end
      -1
      ADM
  end

  it "keeps an early local cancellation that bypasses the final return" do
    body = <<-ADM
      while true
        n = view[flag]
        #{REFILL}
        scope do
          if flag == 0
            scope.cancel
          end
          return n
        end
      end
      -1
      ADM
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
  end
end

private def scope_loan_error(dir : String, source : String) : String?
  path = File.join(dir, "cases.adm")
  File.write(path, source)
  snapshot = LoanHost.session(dir).run(root_path: path)
  snapshot.readiness.ready_for_semantic_phase?.should be_true, source
  AdamasV2.scheduled_lowering_error(snapshot)
end

describe "G6o scope exit consumers" do
  it "observes the typed failure and the return value through the enclosing await" do
    body = <<-ADM
      while true
        n = view[flag]
        #{REFILL}
        scope do
          value = try await checked(n)
          return value
        end
      end
      -1
      ADM
    worker = loan_fixed(body).sub("fun inspect_loan(flag : Int32) : Int32", "async def choose(flag : Int32) : Int32 fails Fault")
    source = <<-ADM
      enum Fault
        Stop(value : Int32)
      end
      async def checked(n : Int32) : Int32 fails Fault no alloc
        if n == 156
          fail => Fault::Stop(n)
        end
        n
      end
      #{worker}
      fun inspect_loan(flag : Int32) : Int32 no alloc
        scope do
          match await choose(flag)
          when ok(value) then value
          when Fault::Stop(value) then 1000 + value
          end
        end
      end
      ADM
    loan_run_fixed(source, 155, 1156)
    LoanHost.refuse_descriptor(source.sub("await checked(n)", "await checked(view[0])"), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(source.sub("return value", "return view[1]"), "while a byte slice is borrowed")
  end

  it "protects the old generation across a cancel or next even after replacing the field" do
    body = <<-ADM
      loan = p.borrow
      i = 0
      n = 0
      while i < 2
        n = loan.left[0]
        p.left.release
        p.left = try "XY".encode
        i += 1
        scope do
          break
        end
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    {"next", "scope.cancel"}.each do |exit|
      LoanHost.refuse_descriptor(loan_owner(body.sub("break", exit)), "while a byte slice is borrowed")
      fresh = body.sub("loan = p.borrow\n", "").sub("n = loan.left", "loan = p.borrow\nn = loan.left")
      loan_check(fresh.sub("break", exit), 8888, 4)
    end
  end

  it "leaves the listener through a scope while keeping message order and the caller's loan" do
    body = <<-ADM
      events = Channel(Int32).new(2)
      events.send(1)
      events.send(flag)
      events.close
      listen events do
        on message do |item|
          n = view[item]
          #{REFILL}
          scope do
            if item == 1
              break
            else
              return -1
            end
          end
        end
      end
      n
      ADM
    loan_fixed_check(body, 156, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("break", "next")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("break", "scope.cancel")), "while a byte slice is borrowed")
  end

  it "permits a refill on the returning arm even if another arm cancels and repeats" do
    loan_fixed_check(<<-ADM, 155, 221)
      i = 0
      while i < 2
        n += view[i]
        scope do
          if i == flag
            #{REFILL}
            scope do
              return n
            end
          else
            i += 1
            scope.cancel
          end
        end
      end
      -1
      ADM
  end

  {
    "direct cancel"      => "scope.cancel",
    "guarded cancel"     => "match flag\nwhen 1 if flag > 0 then scope.cancel\nelse return n\nend",
    "loop cancel"        => "while flag > 0\nscope.cancel\nend\nreturn n",
    "handler cancel"     => "listen do\non after_ms(1) do\nscope.cancel\nend\nend\nreturn n",
    "one continuing arm" => "if flag == 1\nreturn n\nend",
    "zero-trip loop"     => "until flag == 1\nreturn n\nend",
    "loop-local break"   => "while true\nbreak\nend",
    "child return"       => "child = spawn do\nreturn 1\nend",
    "inner normal exit"  => "scope do\nscope.cancel\nend",
    "shadowed repeat"    => "match flag\nwhen view then scope.cancel\nend",
  }.each do |path, ending|
    it "keeps the repeat after #{path}" do
      body = "while true\nn = view[flag]\n#{REFILL}\nscope do\n#{ending}\nend\nend\nn"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scope-control") do |dir|
        control = scope_loan_error(dir, loan_fixed(body.sub(REFILL, "n += 1")))
        control.should be_nil, "#{control}\n#{body}"
      end
      LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    end
  end
end

describe "G6o nested scope targets" do
  it "keeps the enclosing scope's cancellation target separate from an inner break" do
    body = <<-ADM
      scope do
        while true
          n = view[flag]
          #{REFILL}
          if flag == 0
            scope.cancel
          else
            scope do
              break
            end
          end
        end
        return n + 1
      end
      n
      ADM
    loan_fixed_check(body, 155, 157)
    LoanHost.refuse_descriptor(loan_fixed(body + " + view[0]"), "while a byte slice is borrowed")
  end

  it "keeps fallthrough when cancelling the last inner scope bypasses its return" do
    body = <<-ADM
      while true
        n = view[flag]
        #{REFILL}
        scope do
          scope do
            if flag == 1
              scope.cancel
            end
            return n
          end
        end
      end
      n
      ADM
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
  end

  it "checks each arm and the lexical destination of an earlier cancellation" do
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scope-loan") do |dir|
      # Local cancellation or normal completion at the tail reaches
      # the loop head. Only the earlier nested cancel resumes before
      # the decision. Break alone can reach the post-loop read.
      {false, true}.each do |read_on_break|
        targets = {"break" => read_on_break, "return n" => false,
                   "scope.cancel" => true, "next" => true, "yield_now()" => true}
        {false, true}.each do |early_exit|
          prefix = early_exit ? "scope.cancel" : "scope do\nscope.cancel\nend"
          targets.keys.each_repeated_permutation(3) do |arms|
            source = loan_fixed(<<-ADM)
              i = 0
              while i < 2
                n = view[i]
                #{REFILL}
                i += 1
                scope do
                  if flag < 0
                    #{prefix}
                  end
                  unless flag == 0
                    scope do
                      match flag
                      when 1 if flag > 0 then #{arms[0]}
                      else #{arms[1]}
                      end
                    end
                  else
                    #{arms[2]}
                  end
                end
              end
              #{read_on_break ? "view[1]" : "n"}
              ADM
            # The borrow error must not hide an invalid control-flow fixture.
            control = scope_loan_error(dir, source.sub(REFILL, "n += 1"))
            control.should be_nil, "#{control}\n#{source}"
            error = scope_loan_error(dir, source)
            if early_exit || arms.any? { |arm| targets[arm] }
              error.should_not be_nil, source
              error.not_nil!.should contain("while a byte slice is borrowed"), source
            else
              error.should be_nil, "#{error}\n#{source}"
            end
            checked += 1
          end
        end
      end
    end
    checked.should eq(500)
  end
end

describe "G6p reachable loan uses" do
  it "ignores a dead cancellation and a dead read after a nested return" do
    body = <<-ADM
      while true
        n = view[flag]
        #{REFILL}
        scope do
          if false
            scope.cancel
          end
          return n
          n = view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if false", "if flag == 0")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("return n", "return view[1]")), "while a byte slice is borrowed")
  end

  it "ignores an unreachable suffix even when it has no direct read" do
    loan_fixed_check(<<-ADM, 155, 156)
      while true
        n = view[flag]
        #{REFILL}
        scope do
          return n
          yield_now()
        end
      end
      n
      ADM
  end

  it "skips impossible arms and loop bodies while checking every live operand" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      if false
        n += view[0]
      end
      unless true
        n += view[0]
      end
      while false
        n += view[1]
      end
      until true
        n += view[1]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"if false", "unless true", "while false", "until true"}.each do |head|
      LoanHost.refuse_descriptor(loan_fixed(body.sub(head, "#{head.split.first} flag == 0")), "while a byte slice is borrowed")
    end
  end

  it "keeps the cancellation route to a later read even with a dead suffix" do
    body = "scope do\n#{REFILL}\nscope.cancel\nreturn n\nend\nview[0]"
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
  end
end

describe "G6p expression and match reachability" do
  it "keeps evaluated Boolean operands even when the result is known" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      if false && view[0] == 65
        n += 10
      end
      unless true || view[1] == 66
        n += 20
      end
      if !(flag == 0 || true)
        n += view[1]
      end
      if flag == 0 && false
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"view[0] == 65 && false", "view[0] == 65 || true", "flag == 0 && view[0] == 65",
     "flag == 0 || view[0] == 65", "!(view[0] == 65 && false)"}.each do |test|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("false && view[0] == 65", test)), "while a byte slice is borrowed")
    end
  end

  it "protects match subjects and listener setup before choosing an arm" do
    selectors = {
      "match view[0]\nwhen 65 then n += 1\nelse n += 2\nend",
      "match view[0] == 65 || true\nwhen true then n += 1\nelse n += 2\nend",
      "listen do\non after_ms(1) do\nreturn n\nend\non every_ms(view.size) do\nbreak\nend\nend",
    }
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-setup") do |dir|
      selectors.each do |selection|
        source = loan_fixed("#{REFILL}\n#{selection}\nn")
        control = scope_loan_error(dir, source.sub(REFILL, "n += 1"))
        control.should be_nil, "#{control}\n#{source}"
        LoanHost.refuse_descriptor(source, "while a byte slice is borrowed")
      end
    end
  end

  it "excludes a false guard body but protects a dynamic arm and its fallback" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      match flag
      when 1 if false then n += view[0]
      when 0 then n += 1
      else n += 2
      end
      n
      ADM
    loan_fixed_check(body, 156, 158)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if false", "if flag > 0")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("else n += 2", "else n += view[1]")), "while a byte slice is borrowed")
  end

  it "selects a literal match arm and still validates impossible guards" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      match 2
      when 1 if flag > 0 then n = view[0]
      when 2, 3 if true then n += 10
      else n = view[1]
      end
      match false
      when true then n = view[0]
      else n += 1
      end
      n
      ADM
    loan_fixed_check(body, 166, 167)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if flag > 0", "if view[0] == 65")), "scheduled match guard must be pure")
    {"match 1", "match flag", "match 4"}.each do |test|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("match 2", test)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if true", "if flag == 0")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("match false", "match true")), "while a byte slice is borrowed")
  end
end

describe "G6p reachable destinations" do
  it "requires a reachable local break to leave an unconditional loop" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      until false
        while true
          break
        end
        if false
          break
        end
        return n
        break
      end
      view[0]
      ADM
    loan_fixed_check(body, 155, 156)
    {"until false", "if false"}.each do |head|
      LoanHost.refuse_descriptor(loan_fixed(body.sub(head, "#{head.split.first} flag == 0")), "while a byte slice is borrowed")
    end
  end

  it "retains the earlier exit through a scope and drops the unreachable suffix" do
    body = <<-ADM
      while true
        n = view[flag]
        #{REFILL}
        scope do
          if flag == 0
            break
          end
          return n
          scope.cancel
          n = view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"next", "scope.cancel"}.each do |jump|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("break", jump)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body + " + view[0]"), "while a byte slice is borrowed")
  end

  it "protects a listener sibling even when the first handler always returns" do
    body = <<-ADM
      events = Channel(Int32).new(2)
      events.send(flag)
      events.close
      n = view[flag]
      #{REFILL}
      listen events do
        on message do |item|
          return n + item
          n += view[1]
        end
        on idle_ms(10000) do
          break
          n += view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 157)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("break", "yield_now()")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body + " + view[1]"), "while a byte slice is borrowed")
  end

  it "keeps old and new generations separate when a dead arm mentions an owning loan" do
    body = <<-ADM
      loan = p.borrow
      n = loan.left[0]
      p.left.release
      p.left = try "XY".encode
      if false
        n += loan.left[1]
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("if false", "if n > 0")), "while a byte slice is borrowed")
  end

  it "still checks cursor pins and validates assignments in dead code" do
    body = "view.lines.each do |part|\nbreak\n#{REFILL}\nend\nn"
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed("return n\nn = true\nn"), "stable, copyable local type")
  end

  it "keeps failure payloads and ignores reads after failure" do
    body = loan_fixed(<<-ADM)
      n = view[flag]
      #{REFILL}
      if flag == 0
        fail => Fault::Stop(n)
        n += view[1]
      end
      n
      ADM
    worker = body.sub("fun inspect_loan", "async def read_or_fail").sub("no alloc", "fails Fault no alloc")
    source = <<-ADM
      enum Fault
        Stop(value : Int32)
      end
      #{worker}
      fun inspect_loan(flag : Int32) : Int32 no alloc
        scope do
          match await read_or_fail(flag)
          when ok(value) then value
          when Fault::Stop(value) then 1000 + value
          end
        end
      end
      ADM
    loan_run_fixed(source, 1155, 156)
    LoanHost.refuse_descriptor(source.sub("Fault::Stop(n)", "Fault::Stop(view[1])"), "while a byte slice is borrowed")
  end

  it "checks every selected jump, its dead tail and its destination with and without a write" do
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("reachable-loans") do |dir|
      {false, true}.each do |read_on_break|
        # Fallthrough reads immediately. Next and cancellation repeat
        # the loop. Only break reaches the optional final read.
        reads = {"break" => read_on_break, "return n" => false, "yield_now()" => true,
                 "next" => true, "scope.cancel" => true}
        {"if", "unless"}.each do |keyword|
          {"true", "false", "flag == 0"}.each do |test|
            reads.keys.each_repeated_permutation(2) do |arms|
              source = loan_fixed(<<-ADM)
                while true
                  n = view[flag]
                  #{REFILL}
                  scope do
                    #{keyword} #{test}
                      #{arms[0]}
                      n += view[0]
                    else
                      #{arms[1]}
                      n += view[1]
                    end
                    return n
                  end
                end
                #{read_on_break ? "view[0]" : "n"}
                ADM
              control = scope_loan_error(dir, source.sub(REFILL, "n += 1"))
              control.should be_nil, "#{control}\n#{source}"
              error = scope_loan_error(dir, source)
              yes, no = keyword == "if" ? arms : arms.reverse
              if (test != "false" && reads[yes]) || (test != "true" && reads[no])
                error.should_not be_nil, source
                error.not_nil!.should contain("while a byte slice is borrowed"), source
              else
                error.should be_nil, "#{error}\n#{source}"
              end
              checked += 1
            end
          end
        end
      end
    end
    checked.should eq(300)
  end
end

describe "G6q known locals at loan uses" do
  it "carries a false copy from the enclosing list through a nested refill" do
    source = loan_fixed(<<-ADM).sub("dst = ", "enabled = false\ndst = ")
      saved = enabled
      enabled = true
      n = view[flag]
      #{REFILL}
      if saved && view[0] == 65
        n += view[1]
      end
      n
      ADM
    loan_run_fixed(source, 155, 156)
    LoanHost.refuse_descriptor(source.sub("if saved", "if enabled"), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(source.sub("saved && view[0] == 65", "view[0] == 65 && saved"), "while a byte slice is borrowed")
  end

  it "joins continuing arms and tests the copied scalar in match guards" do
    body = <<-ADM
      tag = flag
      if flag == 0
        tag = 2
      else
        tag = 2
      end
      key = tag
      n = view[flag]
      #{REFILL}
      match key
      when 1 then n += view[0]
      when 2 if tag < 2 then n += view[1]
      else yield_now()
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("tag = 2", "tag = 1")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("key = tag", "key = tag\ntag = flag")), "while a byte slice is borrowed")
  end

  it "excludes a returning arm and keeps only agreeing match exits" do
    body = <<-ADM
      enabled = true
      match flag
      when 0 then enabled = false
      when 1 then enabled = false
      else return -1
      end
      n = view[flag]
      #{REFILL}
      if enabled
        n += view[1]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("return -1", "yield_now()")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("when 0 then enabled = false", "when 0 then yield_now()")), "while a byte slice is borrowed")
  end

  it "retains an invariant across repeats but forgets writes before the first test" do
    body = <<-ADM
      enabled = false
      i = 0
      n = view[flag]
      #{REFILL}
      while i < 2
        if enabled
          n += view[0]
        end
        i += 1
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"enabled = true", "if flag == 1\nenabled = true\nnext\nend"}.each do |write|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("i += 1", "i += 1\n#{write}")), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if enabled", "if i == 1")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body + " + view[1]"), "while a byte slice is borrowed")
  end

  it "does not confuse the last assignment with a break or cancellation exit" do
    {"scope do" => "scope.cancel", "while flag < 2" => "break"}.each do |head, jump|
      body = <<-ADM
        enabled = false
        #{head}
          if flag == 1
            enabled = true
            #{jump}
          end
          enabled = false
        end
        n = view[flag]
        #{REFILL}
        if enabled
          n += view[0]
        end
        n
        ADM
      LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    end
  end

  it "masks pattern names in both guards and bodies and restores the outer value" do
    body = <<-ADM
      key = 2
      n = view[flag]
      #{REFILL}
      match flag
      when key if key == 1 then n += key
      else yield_now()
      end
      if key == 1
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 157)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("n += key", "n += view[0]")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("n += key", "if key == 1\nn += view[0]\nend").sub("key if key == 1 then ", "key\n").sub("else yield_now()", "")), "while a byte slice is borrowed")
  end

  it "tracks the old owner generation across a proven dead use" do
    body = <<-ADM
      enabled = false
      loan = p.borrow
      n = loan.left[0]
      p.left.release
      p.left = try "XY".encode
      if enabled
        n += loan.left[1]
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("if enabled", "enabled = n > 0\nif enabled")), "while a byte slice is borrowed")
  end
end

describe "G6q repeated and isolated assignments" do
  it "distinguishes an impossible first iteration from a changing repeat test" do
    body = <<-ADM
      enabled = false
      n = view[flag]
      #{REFILL}
      while enabled
        n += view[0]
        enabled = true
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    changing = body.sub("enabled = false", "enabled = true").sub(/n \+= view\[0\]\s+enabled = true/, "enabled = false")
    LoanHost.refuse_descriptor(loan_fixed(changing + " + view[1]"), "while a byte slice is borrowed")
  end

  it "invalidates all listener writes before dispatch and masks payload names" do
    body = <<-ADM
      enabled = false
      item = 2
      events = Channel(Int32).new(2)
      events.send(flag)
      events.close
      n = view[flag]
      #{REFILL}
      listen events do
        on message do |item|
          if enabled
            n += view[1]
          end
          n += item
        end
        on idle_ms(10000) do
          break
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 157)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("break", "enabled = true")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if enabled", "if item == 1")), "while a byte slice is borrowed")
  end

  it "discards writes to a captured scalar when leaving a child task" do
    body = <<-ADM
      enabled = false
      n = view[flag]
      scope do
        child = spawn do
          enabled = true
          1
        end
        n += child.join
      end
      #{REFILL}
      if enabled
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 156, 157)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if enabled", "unless enabled")), "while a byte slice is borrowed")
  end

  it "forgets compound assignments and keeps dead code type checked" do
    body = "key = 2\nkey += flag\n#{REFILL}\nif key != 2\nn += view[1]\nend\nn"
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed("enabled = false\n#{REFILL}\nif enabled\nn = true\nend\nn"), "stable, copyable local type")
  end

  it "checks both incoming values, normal exits and non-local exits against a no-write control" do
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-values") do |dir|
      {false, true}.each do |entry|
        exits = {"enabled = false" => false, "enabled = true" => true, "yield_now()" => entry,
                 "enabled = n == 65" => nil, "return n" => :returned}
        {"if flag == 0", "unless flag == 1", "match flag\nwhen 0"}.each do |header|
          exits.keys.each_repeated_permutation(2) do |arms|
            {false, true}.each do |read_on|
              source = loan_fixed(<<-ADM)
                enabled = #{entry}
                n = view[flag]
                #{header}
                  #{arms[0]}
                else
                  #{arms[1]}
                end
                #{REFILL}
                #{read_on ? "if" : "unless"} enabled
                  n += view[0]
                end
                n
                ADM
              control = scope_loan_error(dir, source.sub(REFILL, "n += 1"))
              control.should be_nil, "#{control}\n#{source}"
              error = scope_loan_error(dir, source)
              if arms.any? { |arm| exits[arm].nil? || exits[arm] == read_on }
                error.should_not be_nil, source
                error.not_nil!.should contain("while a byte slice is borrowed"), source
              else
                error.should be_nil, "#{error}\n#{source}"
              end
              checked += 1
            end
          end
        end
      end
    end
    checked.should eq(300)
  end
end

describe "G6q contextual outcome names" do
  it "preserves writes to an outer ok when a bare outcome tag binds nothing" do
    body = <<-ADM
      ok = false
      n = view[flag]
      match "Z".encode_into(dst)
      when ok then ok = true
      else return -1
      end
      if ok
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body.sub("n += view[0]", "n += 1"), 66, 67)
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
  end
end

describe "G6r branch facts at loan uses" do
  it "intersects both edges with a known bound and rejects a reachable endpoint or write" do
    body = <<-ADM
      x = flag
      bound = 0
      n = view[flag]
      #{REFILL}
      if bound < (x)
        if x <= 0
          n += view[1]
        end
      else
        unless !(x > 0)
          n += view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"if x <= 1", "x = 0\nif x <= 0", "x -= 1\nif x <= 0"}.each do |guard|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("if x <= 0", guard)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("!(x > 0)", "!(x >= 0)")), "while a byte slice is borrowed")
  end

  it "carries a surviving parameter bound across a return but keeps both continuing arms" do
    body = <<-ADM
      unless flag >= 1
        return -5
      end
      saved = flag
      n = view[flag]
      #{REFILL}
      if saved < 1
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, -5, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("return -5", "yield_now()")), "while a byte slice is borrowed")
  end

  it "uses only necessary Boolean and integer facts inside compound tests" do
    body = <<-ADM
      enabled = flag == 1
      n = view[flag]
      #{REFILL}
      unless !enabled || flag < 1
        if !enabled || flag == 0
          n += view[0]
        end
      end
      if flag >= 0 && flag < 2
        if flag < 0 || flag > 1
          n += view[1]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("!enabled || flag < 1", "!enabled && flag < 1")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("flag >= 0 &&", "flag >= 0 ||")), "while a byte slice is borrowed")
  end

  it "narrows a short-circuit operand only after evaluating the left side" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      if flag > 0 && (flag < 1 && view[0] == 65)
        n += 10
      end
      if flag == 0 || (flag != 0 || view[1] == 66)
        n += 1
      end
      n
      ADM
    loan_fixed_check(body, 156, 157)
    {"flag < 2 && view[0] == 65", "view[0] == 65 && flag < 1"}.each do |rhs|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("flag < 1 && view[0] == 65", rhs)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("flag != 0", "flag != 1")), "while a byte slice is borrowed")
  end

  it "retains a guarded fact in the match body and restores the shadowed local" do
    body = <<-ADM
      key = 0
      n = view[flag]
      #{REFILL}
      match flag
      when key if key > 0
        if key < 1
          n += view[1]
        end
      else yield_now()
      end
      if key != 0
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("key < 1", "key <= 1")), "while a byte slice is borrowed")
    LoanHost.refuse_descriptor(loan_fixed(body.sub("key != 0", "key == 0")), "while a byte slice is borrowed")
  end

  it "keeps the generation of a moved owner readable only until its last feasible use" do
    body = <<-ADM
      loan = p.borrow
      n = loan.left[0]
      p.left.release
      p.left = try "XY".encode
      if n > 10
        if n < 5
          n += loan.left[1]
        end
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("n < 5", "n == 65")), "while a byte slice is borrowed")
  end
end

private def loan_compare(x : Int32, op : String, y : Int32) : Bool
  case op
  when "<"  then x < y
  when "<=" then x <= y
  when ">"  then x > y
  when ">=" then x >= y
  when "==" then x == y
  when "!=" then x != y
  else           raise "unexpected comparison"
  end
end

describe "G6r refinement boundaries" do
  it "checks reversed operands and both polarities against every region around zero and one" do
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("branch-facts") do |dir|
      %w(< <= > >= == !=).each_repeated_permutation(2) do |ops|
        { {0, 0}, {0, 1}, {1, 0} }.each do |(a, b)|
          {"if", "unless"}.each do |branch|
            # These four representatives cover the entire signed domain
            # for tests whose only cut points are 0 and 1.
            live = {-1, 0, 1, 2}.any? do |x|
              (loan_compare(x, ops[0], a) == (branch == "if")) && loan_compare(b, ops[1], x)
            end
            source = loan_fixed(<<-ADM)
              n = view[0]
              #{REFILL}
              #{branch} flag #{ops[0]} #{a}
                if #{b} #{ops[1]} flag
                  n += view[1]
                end
              end
              n
              ADM
            control = scope_loan_error(dir, source.sub(REFILL, "n += 1"))
            control.should be_nil, "#{control}\n#{source}"
            error = scope_loan_error(dir, source)
            if live
              error.should_not be_nil, source
              error.not_nil!.should contain("while a byte slice is borrowed"), source
            else
              error.should be_nil, "#{error}\n#{source}"
            end
            checked += 1
          end
        end
      end
    end
    checked.should eq(216)
  end

  it "handles strict signed limits and preserves both sides of an excluded point" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      if flag < -2147483648 || flag > 2147483647
        n += view[0]
      end
      if flag >= -1 && flag <= 1 && flag != 0
        if flag == 0
          n += view[1]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"flag <= -2147483648", "flag >= 2147483647"}.each do |edge|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("flag < -2147483648", edge)), "while a byte slice is borrowed")
    end
    {-1, 1}.each do |side|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("flag == 0", "flag == #{side}")), "while a byte slice is borrowed")
    end
  end

  it "removes an excluded signed endpoint before the next ordered comparison" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      if flag != -2147483648 && flag < -2147483647
        n += view[0]
      end
      unless flag == 2147483647
        if 2147483647 <= flag
          n += view[1]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"flag <= -2147483647", "flag < -2147483646"}.each do |test|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("flag < -2147483647", test)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("2147483647 <= flag", "2147483646 <= flag")), "while a byte slice is borrowed")
  end

  it "derives each loop body from its repeated test and preserves break and next" do
    {"while x < 2", "until x >= 2"}.each do |header|
      body = <<-ADM
        x = flag
        n = view[flag]
        #{REFILL}
        #{header}
          if x >= 2
            n += view[1]
          end
          x += 1
        end
        n
        ADM
      loan_fixed_check(body, 155, 156)
      LoanHost.refuse_descriptor(loan_fixed(body.sub("if x >= 2", "if x >= 1")), "while a byte slice is borrowed")
      after = body.sub("x += 1", "break").sub("\nend\nn", "\nend\nif x < 2\nn += view[0]\nend\nn")
      LoanHost.refuse_descriptor(loan_fixed(after), "while a byte slice is borrowed")
    end
    source = loan_fixed(<<-ADM)
      x = flag
      n = view[flag]
      #{REFILL}
      if x > 0
        while x < 2
          if x <= 0
            n += view[0]
            break
          end
          x = 0
          next
        end
      end
      n
      ADM
    LoanHost.refuse_descriptor(source, "while a byte slice is borrowed")
  end

  it "does not export a refinement of a possible scalar binder as an outer fact" do
    body = <<-ADM
      ok = 0
      n = view[flag]
      match flag
      when ok
        if ok < 1
          return -5
        end
      end
      #{REFILL}
      if ok == 0
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body.sub(REFILL, "n += 1"), -5, 132)
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
  end

  it "uses a literal pattern only in its own arm and includes guard failure in the fallback" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      match flag
      when 1 if n == 65
        if flag != 1
          n += view[0]
        end
      else yield_now()
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("yield_now()", "if flag == 1\nn += view[0]\nend")), "while a byte slice is borrowed")
  end
end

describe "G6r continuing paths and scalar tags" do
  it "retains the outer bound across an inner split and includes both reaching writes" do
    body = <<-ADM
      x = flag
      n = view[flag]
      #{REFILL}
      if x >= 0
        if x > 0
          yield_now()
        else
          yield_now()
        end
        if x < 0
          n += view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"x = -1", "x = n - 200"}.each do |write|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("yield_now()", write)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("x < 0", "x == 0")), "while a byte slice is borrowed")
  end

  it "distinguishes a Boolean condition from a comparison on an unknown union tag" do
    body = <<-ADM
      enabled = flag == 1
      n = view[flag]
      #{REFILL}
      if enabled != false
        if !enabled
          n += view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    union = body.sub("enabled = flag == 1", "events = Channel(Int32 | Bool).new(1)\nevents.send(flag)\nenabled = events.receive")
      .sub("if !enabled", "if enabled != true")
    loan_fixed_check(union.sub(REFILL, "n += 1"), 131, 132)
    LoanHost.refuse_descriptor(loan_fixed(union), "while a byte slice is borrowed")
  end

  it "isolates a saved copy from reassignment and a possible scope cancellation" do
    body = <<-ADM
      x = flag
      n = view[flag]
      #{REFILL}
      if x >= 0
        saved = x
        scope do
          x = -1
          if flag == 1
            scope.cancel
          end
          x = 2
        end
        if saved < 0
          n += view[1]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("saved < 0", "x < 0")), "while a byte slice is borrowed")
  end
end

private def check_loan_relation(dir : String, body : String, live : Bool)
  source = loan_fixed("n = view[0]\n#{REFILL}\n#{body}\nn")
    .sub("flag : Int32", "flag : Int32, limit : Int32, mid : Int32")
  control = scope_loan_error(dir, source.sub(REFILL, "n += 1"))
  control.should be_nil, "#{control}\n#{source}"
  error = scope_loan_error(dir, source)
  if live
    error.should_not be_nil, source
    error.not_nil!.should contain("while a byte slice is borrowed"), source
  else
    error.should be_nil, "#{error}\n#{source}"
  end
end

describe "G6s relations between unknown locals" do
  it "checks all comparison pairs in both orientations and on both edges" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-relations") do |dir|
      %w(< <= > >= == !=).each_repeated_permutation(2) do |ops|
        {"if", "unless"}.each do |branch|
          {false, true}.each do |swap|
            live = {-1, 0, 1}.any? do |x|
              a, b = swap ? {0, x} : {x, 0}
              (loan_compare(x, ops[0], 0) == (branch == "if")) && loan_compare(a, ops[1], b)
            end
            a, b = swap ? {"limit", "flag"} : {"flag", "limit"}
            check_loan_relation(dir, <<-ADM, live)
              #{branch} flag #{ops[0]} limit
                if #{a} #{ops[1]} #{b}
                  n += view[1]
                end
              end
              ADM
          end
        end
      end
    end
  end

  it "checks every two-edge composition against concrete orderings of three values" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-chains") do |dir|
      # Three ranks realize every weak ordering, including every tie.
      ranks = [0, 1, 2].repeated_permutations(3)
      %w(< <= > >= == !=).each_repeated_permutation(3) do |ops|
        live = ranks.any? do |r|
          loan_compare(r[0], ops[0], r[1]) && loan_compare(r[1], ops[1], r[2]) && loan_compare(r[2], ops[2], r[0])
        end
        check_loan_relation(dir, <<-ADM, live)
          if flag #{ops[0]} mid && mid #{ops[1]} limit
            if limit #{ops[2]} flag
              n += view[1]
            end
          end
          ADM
      end
    end
  end

  it "carries a copy through the original's reassignment and forgets either changed endpoint" do
    body = <<-ADM
      x = flag
      limit = size
      if x >= limit
        return -1
      end
      n = view[flag]
      #{REFILL}
      saved = (x)
      x = limit
      if limit <= saved || x != limit
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"x = limit", "x += 2", "limit = x", "limit -= 2"}.each do |write|
      changed = body.sub("x = limit", write).sub("limit <= saved || x != limit", "limit <= x")
      LoanHost.refuse_descriptor(loan_fixed(changed), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("x = limit", "limit = saved")), "while a byte slice is borrowed")
  end

  it "keeps a derived order across a write to the intermediate value" do
    body = <<-ADM
      x = flag
      saved = x
      mid = size
      n = view[flag]
      limit = n
      #{REFILL}
      unless mid <= saved || mid > limit
        mid = limit
        if x >= limit || mid != limit
          n += view[0]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"mid >= limit", "x < limit"}.each do |test|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("x >= limit", test)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("mid <= saved ||", "mid <= saved &&")), "while a byte slice is borrowed")
  end

  it "admits every outcome from either continuing branch" do
    body = <<-ADM
      x = flag
      limit = size
      n = view[flag]
      #{REFILL}
      if x < limit
        yield_now()
      else
        x = limit
      end
      if x > limit
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"x = n", "yield_now()"}.each do |other|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("x = limit", other)), "while a byte slice is borrowed")
    end
    LoanHost.refuse_descriptor(loan_fixed(body.sub("x > limit", "x >= limit")), "while a byte slice is borrowed")
  end

  it "keeps an evaluated left read and checks the guard only on its own edge" do
    body = <<-ADM
      x = flag
      n = view[flag]
      #{REFILL}
      match n
      when 155 if size > x
        if x >= size && view[0] == 65
          n += 1
        end
      else yield_now()
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"view[0] == 65 && x >= size", "x < size && view[0] == 65"}.each do |condition|
      LoanHost.refuse_descriptor(loan_fixed(body.sub("x >= size && view[0] == 65", condition)), "while a byte slice is borrowed")
    end
    fallback = body.sub("yield_now()", "if x >= size\nn += view[1]\nend")
    LoanHost.refuse_descriptor(loan_fixed(fallback), "while a byte slice is borrowed")
  end
end

describe "G6s relation invalidation" do
  it "checks a second iteration and a break that bypasses the final test" do
    {"while x < size", "until size <= x"}.each do |header|
      body = <<-ADM
        n = view[flag]
        x = flag
        #{REFILL}
        #{header}
          if x >= size
            n += view[0]
          end
          x += 1
        end
        n
        ADM
      loan_fixed_check(body, 155, 156)
      after = body.sub("x += 1", "break").sub("\nend\nn", "\nend\nif x < size\nn += view[0]\nend\nn")
      LoanHost.refuse_descriptor(loan_fixed(after), "while a byte slice is borrowed")
    end
    repeated = <<-ADM
      n = view[flag]
      x = flag
      #{REFILL}
      if x < size
        while x < size || view[0] == 65
          x = size
          next
        end
      end
      n
      ADM
    LoanHost.refuse_descriptor(loan_fixed(repeated), "while a byte slice is borrowed")
    loan_fixed_check(repeated.sub("while x < size ||", "while x >= size &&"), 155, 156)
  end

  it "projects a normal scope and invalidates a write before a skipped restoration" do
    body = <<-ADM
      n = view[flag]
      x = flag
      limit = size
      #{REFILL}
      if x < limit
        saved = x
        scope do
          x = limit
          yield_now()
          x = saved
        end
        if x >= limit
          n += view[1]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"if flag == 1\nscope.cancel\nend", "yield_now()"}.each_with_index do |step, i|
      changed = body.sub("yield_now()", step)
      changed = changed.sub("x = saved", "yield_now()") if i == 1
      LoanHost.refuse_descriptor(loan_fixed(changed), "while a byte slice is borrowed")
    end
  end

  it "masks both an outer comparison and a possible match binder's new relation" do
    {"key", "ok"}.each do |name|
      inner = <<-ADM
        #{name} = flag
        n = view[flag]
        #{REFILL}
        if #{name} < size
          match size
          when #{name}
            if #{name} >= size
              n += view[0]
            end
          end
        end
        n
        ADM
      loan_fixed_check(inner.sub(REFILL, "n += 1"), 131, 132)
      LoanHost.refuse_descriptor(loan_fixed(inner), "while a byte slice is borrowed")
      outer = <<-ADM
        #{name} = size
        n = view[flag]
        match flag
        when #{name}
          if #{name} >= size
            return -1
          end
        end
        #{REFILL}
        if #{name} >= size
          n += view[0]
        end
        n
        ADM
      loan_fixed_check(outer.sub(REFILL, "n += 1"), 131, 132)
      LoanHost.refuse_descriptor(loan_fixed(outer), "while a byte slice is borrowed")
    end
  end

  it "carries equality through copies of unknown Booleans without identifying a union tag" do
    body = <<-ADM
      enabled = flag == 1
      saved = enabled
      n = view[flag]
      #{REFILL}
      if saved != enabled
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    union = body.sub("saved = enabled", "events = Channel(Int32 | Bool).new(1)\nevents.send(flag)\nsaved = events.receive")
      .sub("if saved != enabled", "if saved != enabled && saved != !enabled")
    loan_fixed_check(union.sub(REFILL, "n += 1"), 131, 132)
    LoanHost.refuse_descriptor(loan_fixed(union), "while a byte slice is borrowed")
  end

  it "releases an owned field exactly once per generation under a transitive guard" do
    body = <<-ADM
      loan = p.borrow
      n = loan.left[0]
      mid = loan.left[1]
      limit = loan.right[0]
      p.left.release
      p.left = try "XY".encode
      if n < mid && mid <= limit
        if n >= limit
          n += loan.left[1]
        end
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("n >= limit", "n < limit")), "while a byte slice is borrowed")
  end
end

describe "G6t stored Boolean origins" do
  it "uses a copied comparison on both edges after changing the original flag" do
    body = <<-ADM
      small = flag < size
      saved = (small)
      small = false
      n = view[flag]
      #{REFILL}
      if saved
        if size <= flag
          n += view[0]
        end
      else
        if flag < size
          n += view[1]
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    {"flag = size", "size = flag", "flag += 2", "size -= 2", "saved = false"}.each do |write|
      changed = body.sub("if saved", "#{write}\nif saved")
      LoanHost.refuse_descriptor(loan_fixed(changed), "while a byte slice is borrowed")
    end
  end

  it "uses current path facts to resolve a flag at the read site" do
    body = <<-ADM
      small = flag < size
      n = view[flag]
      #{REFILL}
      if flag >= size
        if small && view[0] == 65
          n += 1
        end
      else
        unless small || view[0] == 65
          n += 1
        end
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("small && view[0] == 65", "view[0] == 65 && small")), "while a byte slice is borrowed")
  end
end

describe "G6t Boolean origin implications" do
  it "checks both implications for every comparison pair and polarity against concrete ranks" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-orders") do |dir|
      %w(< <= > >= == !=).each_repeated_permutation(2) do |ops|
        {"if", "unless"}.each do |branch|
          live = {-1, 0, 1}.any? do |x|
            (loan_compare(x, ops[0], 0) == (branch == "if")) && loan_compare(0, ops[1], x)
          end
          a = "flag #{ops[0]} limit"
          b = "limit #{ops[1]} flag"
          { {a, "saved", b}, {b, a, "saved"} }.each do |test, outer, inner|
            check_loan_relation(dir, <<-ADM, live)
              saved = #{test}
              #{branch} #{outer}
                if #{inner}
                  n += view[0]
                end
              end
              ADM
          end
        end
      end
    end
  end

  it "handles negated copies, literals, match and the necessary edges of compound tests" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-edges") do |dir|
      {
        {"ready = flag < limit\nsaved = !ready\nready = true", "unless saved"},
        {"saved = flag < limit\nsaved = !saved", "if saved == false"},
        {"saved = flag < limit", "if false != saved"},
        {"saved = flag < limit", "match saved\nwhen true"},
        {"saved = !(flag >= limit)", "match mid\nwhen 1 if saved"},
        {"saved = flag < limit && mid > 1", "if saved"},
        {"saved = flag >= limit || mid == 1", "unless saved"},
        {"ready = flag < mid\nsaved = ready && mid <= limit", "if saved"},
        {"saved = flag < limit\nif !saved\nreturn -1\nend", "if true"},
      }.each do |definition, branch|
        fallback = branch.starts_with?("match") ? "else yield_now()" : ""
        body = <<-ADM
          #{definition}
          #{branch}
            if flag >= limit
              n += view[0]
            end
          #{fallback}
          end
          ADM
        check_loan_relation(dir, body, false)
        check_loan_relation(dir, body.sub("if flag >= limit", "if flag < limit"), true)
      end
      {"flag < limit || mid > 1", "!(flag >= limit && mid == 1)"}.each do |test|
        check_loan_relation(dir, "saved = #{test}\nif saved && flag >= limit\nn += view[0]\nend", true)
      end
    end
  end

  it "keeps a sampled bit and forgets the relation on a source write" do
    body = <<-ADM
      n = view[flag]
      x = flag
      if x >= size
        return -1
      end
      saved = x < size
      x = size
      #{REFILL}
      unless saved
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 155, 156)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("unless saved", "if saved && x >= size")), "while a byte slice is borrowed")
  end

  it "preserves checked cleanup under a saved comparison on an owned field" do
    body = <<-ADM
      loan = p.borrow
      n = loan.left[0]
      limit = loan.right[0]
      small = n < limit
      p.left.release
      p.left = try "XY".encode
      if small && n >= limit
        n += loan.left[1]
      end
      n * 100 + p.left[0]
      ADM
    loan_check(body, 6588, 3)
    LoanHost.refuse_descriptor(loan_owner(body.sub("n >= limit", "n < limit")), "while a byte slice is borrowed")
  end
end

describe "G6t Boolean origin invalidation" do
  it "intersects normal predecessors, including a scope that can skip restoration" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-join") do |dir|
      {
        {"if mid == 1\nyield_now()\nelse\nmid = 3\nend", false},
        {"if mid == 1\nsaved = !saved\nreturn -1\nend", false},
        {"if mid == 1\nyield_now()\nelse\nflag = limit\nend", true},
        {"if mid == 1\nsaved = !saved\nend", true},
        {"match mid\nwhen 1 then yield_now()\nelse limit = flag\nend", true},
        {"scope do\nmid = flag\nend", false},
        {"scope do\nlimit = flag\nend", true},
        {"scope do\nflag = limit\nif mid == 1\nscope.cancel\nend\nsaved = flag < limit\nend", true},
      }.each do |step, live|
        check_loan_relation(dir, <<-ADM, live)
          saved = flag < limit
          #{step}
          if saved && flag >= limit
            n += view[0]
          end
          ADM
      end
    end
  end

  it "checks headers and backedges before trusting a loop-invariant flag" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-loop") do |dir|
      {"flag = limit", "limit = flag", "saved = true"}.each do |write|
        check_loan_relation(dir, <<-ADM, true)
          saved = flag < limit
          while mid < 2
            if saved && flag >= limit
              n += view[0]
            end
            #{write}
            mid += 1
            next
          end
          ADM
      end
      check_loan_relation(dir, <<-ADM, true)
        saved = flag < limit
        if saved
          while flag < limit || saved && view[0] == 65
            flag = limit
            next
          end
        end
        ADM
      check_loan_relation(dir, <<-ADM, false)
        saved = flag < limit
        while saved
          if flag >= limit
            n += view[0]
          end
          break
        end
        ADM
    end
  end

  it "masks the source on binding and kills predicates about the binder on exit" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-mask") do |dir|
      {"key", "ok"}.each do |name|
        check_loan_relation(dir, <<-ADM, true)
          #{name} = flag
          saved = #{name} < limit
          match limit
          when #{name} if saved
            if #{name} >= limit
              n += view[0]
            end
          else yield_now()
          end
          ADM
        check_loan_relation(dir, <<-ADM, true)
          #{name} = limit
          saved = false
          match flag
          when #{name}
            saved = #{name} < limit
          end
          if saved && #{name} >= limit
            n += view[0]
          end
          ADM
      end
    end
  end

  it "keeps evaluated inputs live and cannot infer a union tag from a failed equality" do
    body = <<-ADM
      n = view[flag]
      #{REFILL}
      sampled = view[0] == 65
      if sampled && flag != flag
        n += 1
      end
      n
      ADM
    loan_fixed_check(body.sub(REFILL, "n += 1"), 66, 67)
    LoanHost.refuse_descriptor(loan_fixed(body), "while a byte slice is borrowed")
    union = <<-ADM
      events = Channel(Int32 | Bool).new(1)
      events.send(flag)
      item = events.receive
      saved = item != true
      n = view[flag]
      #{REFILL}
      if saved && item != false
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(union.sub(REFILL, "n += 1"), 131, 132)
    LoanHost.refuse_descriptor(loan_fixed(union), "while a byte slice is borrowed")
  end
end

describe "G6t bounded predicate replay" do
  it "cuts a repeated conjunction conservatively and rules out a recursive self-link" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-budget") do |dir|
      lines = ["part0 = flag < limit"]
      (1..5).each do |i|
        lines << "part#{i} = part#{i - 1} && part#{i - 1}"
      end
      # Expanded costs are 3, 9, 21, 45, 93. Above the bound,
      # a continuation that would require the lost link stays live.
      {3, 4, 5}.each do |i|
        check_loan_relation(dir, <<-ADM, i >= 4)
          #{lines.join("\n")}
          if part#{i} && flag >= limit
            n += view[0]
          end
          ADM
      end
      check_loan_relation(dir, <<-ADM, true)
        saved = flag < limit
        saved = !saved && mid == 1
        if saved && flag >= limit
          n += view[0]
        end
        ADM
    end
  end

  it "drops an indirect dependency without forgetting the already sampled intermediate" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("loan-flag-links") do |dir|
      {"flag >= limit" => true, "!ready" => false}.each do |use, live|
        check_loan_relation(dir, <<-ADM, live)
          ready = flag < limit
          saved = ready && mid == 1
          flag = limit
          if saved && #{use}
            n += view[0]
          end
          ADM
      end
      check_loan_relation(dir, <<-ADM, true)
        saved = mid == 1 && flag < limit
        while n < 1000
          if saved && flag >= limit
            n += view[0]
          end
          flag = limit
          n += 1
        end
        ADM
    end
  end
end

describe "G6t task-local origins" do
  it "isolates a continuation parameter and a write to a captured flag" do
    body = <<-ADM
      saved = flag < size
      n = view[flag]
      scope do
        first = spawn do
          size
        end
        second = first.then do |flag|
          saved = flag >= size
          flag
        end
        n += second.join
      end
      #{REFILL}
      if saved && flag >= size
        n += view[0]
      end
      n
      ADM
    loan_fixed_check(body, 157, 158)
    LoanHost.refuse_descriptor(loan_fixed(body.sub("if saved && flag >= size", "if saved && flag < size")), "while a byte slice is borrowed")
  end
end
