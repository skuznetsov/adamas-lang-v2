require "../support/hosted_cleanup"

private alias LoanHost = AdamasV2::SpecSupport::HostedCleanup

private def loan_owner(body : String)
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
    async def run() : Int32 fails AllocationError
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

private def loan_check(body : String, expected : Int32, allocations : Int32 = 2)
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
  LoanHost.check("release", "c", loan_owner(body), client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/owned_heap.c"))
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
