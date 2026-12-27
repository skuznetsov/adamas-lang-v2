require "../support/hosted_cleanup"

describe "typed scheduler messages and whole-run no alloc" do
  {"debug", "release"}.each do |mode|
    {"messages", "words", "pool", "expiry", "unions", "handles"}.each do |fixture|
      it "runs #{fixture} through the hosted compiler in #{mode}" do
        path = File.join(__DIR__, "fixtures/hosted_scheduler", fixture)
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"),
          closed_scheduler: fixture != "expiry")
      end
    end

    it "moves descriptors to workers and selects typed partial reads in #{mode}" do
      directory = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(directory, "typed_race.adm")), File.read(File.join(directory, "race.c")))
    end

    it "proves a standalone worker and keeps harness printing outside the proof in #{mode}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduled-no-alloc") do |directory|
        root = File.join(directory, "main.adm")
        File.write(root, <<-ADM)
          def produce(ch : Channel(Bool)) : Int32 no alloc
            ch.send(true)
            42
          end
          ch = Channel(Bool).new
          worker = spawn produce(ch)
          if ch.receive
            worker.join
          else
            0
          end
          ADM
        snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
        compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
        {true, false}.each do |harness|
          output = File.join(directory, "program-#{harness}")
          result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: harness)
          result.success?.should be_true, result.diagnostic.try(&.message)
          Dir.children(output).should eq(["program"])
          log = IO::Memory.new
          Process.run(result.executable_path.not_nil!, output: log, error: log).success?.should be_true, log.to_s
          log.to_s.should eq(harness ? "VALUE 42\n" : "")
        end
      end
    end
  end

  {
    {"ch = Channel(Bool).new\nch.send(1)", "expected Bool"},
    {"ch = Channel(Int32).new\nch.receive_or(true)", "expected Int32"},
    {"ch = Channel(UInt64).new\nch.send(1_i64)", "expected UInt64"},
    {"ch = Channel(Tuple(Int32, Bool)).new\nch.send({true, 1})", "expected Tuple"},
    {"a = Channel(Bool).new\nb = Channel(Int32).new\nChannel.select(a, b)", "same type"},
    {"a = Channel(Bool).new\nChannel.select_for(0, 1, a)", "expected Bool"},
    {"a = Channel(Bool).new\na = Channel(Int32).new", "stable, copyable"},
    {"def take(ch : Channel(Bool)) : Int32\n 0\nend\na = Channel(Int32).new\nspawn take(a)", "expected Channel(Bool)"},
    {"ch = Channel(Tuple(BorrowedInt32, Bool)).new", "not a copyable"},
    {"alias Bad = Bad | Int32\nch = Channel(Bad).new", "recursive"},
    {"alias Bad = Bool | BorrowedInt32\nch = Channel(Bad).new", "not a copyable"},
    {"ch = Channel(Int32?).new\nch.send(true)", "expected Union"},
    {"ch = Channel(Int32?).new\nx = ch.receive\nif x.nil?\n x = nil\nend", "read-only"},
    {"ch = Channel(Task).new\nch.send(0)", "expected Task"},
    {"ch = Channel(StaticArray(Int32, 65)).new", "1..64 words"},
    {"ch = Channel(StaticArray(Int32, 64)).new\nx = ch.receive", "64 scalar frame slots"},
    {"struct Item\n def initialize(@other : Item)\n end\nend\nch = Channel(Item).new", "recursive"},
    {"struct Item\n getter x : Bool\n def initialize(@x : Int32)\n end\nend\nch = Channel(Item).new", "getter does not match"},
    {"struct Item\n def initialize(@x : Int32)\n  opaque()\n end\nend\nch = Channel(Item).new", "empty field initializer"},
    {"struct Item\n def initialize(@x : Int32)\n end\n opaque()\nend\nch = Channel(Item).new", "only an empty initializer"},
    {"struct Box(T)\n def initialize(@x : T)\n end\nend\na = Channel(Box(Int32)).new\na.send(Box(Bool).new(true))", "expected Box(Int32)"},
    {"struct A\n def initialize(@x : Int32)\n end\nend\nstruct B\n def initialize(@x : Int32)\n end\nend\nch = Channel(A).new\nch.send(B.new(1))", "expected A"},
  }.each do |source, reason|
    it "refuses unsafe or incompatible messages (#{reason}) without publication" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source + "\n0\n", reason)
    end
  end

  it "keeps no raise on its own proof path" do
    source = "fun mixed() : Int32 no raise\n ch = Channel(Int32).new(1)\n ch.send(1)\n ch.receive\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "cannot prove no raise", "NoRaiseUnproven")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source.sub("no raise", "no alloc no raise"), "cannot prove no alloc", "NoAllocUnproven")
  end

  {
    {"struct Leaks\n def initialize(@fd : BorrowedInt32)\n end\nend\nfun run() : Int32 no alloc\n ch = Channel(Leaks).new\n 0\nend", "BorrowedInt32"},
    {"fun run() : Int32 no alloc\n w = spawn do\n  child = spawn do\n   opaque()\n  end\n  child.join\n end\n w.join\nend", "opaque"},
    {"fun run(fd : BorrowedInt32) : Int32 no alloc\n fd.await_bytes(1)\nend", "descriptor"},
    {"fun run(ms : Int32) : Int32 no alloc\n ch = Channel(Int32).new\n ch.receive_for(ms, 0)\nend", "host clock"},
    {"fun run() : Int32 no alloc\n w = spawn do\n  sleep_ms(1)\n  0\n end\n w.join\nend", "host clock"},
    {"def work() : Int32\n opaque()\nend\nfun run() : Int32 no alloc\n w = spawn work()\n w.join\nend", "opaque"},
    {"fun run() : Int32 no alloc\n w = spawn do\n  Array(Int32).new\n  0\n end\n w.join\nend", "Array"},
    {"def unused() : Int32 no alloc\n sleep_ms(1)\n 0\nend\nyield_now()\n0", "host clock"},
    {"fun run() : Int32 no alloc\n ch = Channel(Int32).new\n if false\n  ch.send(opaque())\n end\n 0\nend", "opaque"},
  }.each do |source, reason|
    it "rejects an unproved scheduled effect (#{reason}) with a source span" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source + "\n", reason, "NoAllocUnproven")
    end
  end
end
