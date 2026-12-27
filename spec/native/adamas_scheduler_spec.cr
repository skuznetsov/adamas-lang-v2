require "../support/hosted_cleanup"

describe "cooperative Adamas tasks and channels" do
  {"debug", "release"}.each do |mode|
    it "allows self comparisons in generated steps in #{mode}" do
      source = <<-ADM
        fun reflexive(x : Int32) : Int32
          yield_now()
          if x == x && !(x < x)
            return 1
          end
          0
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          struct reflexive_result out;
          return reflexive(-7, &out) != REFLEXIVE_OK || out.value != 1;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client)
    end

    {"pipeline", "choice", "race", "timeouts", "waiters", "deadlines", "bounds"}.each do |name|
      it "runs #{name} through the product compiler in #{mode}" do
        path = File.join(__DIR__, "fixtures/hosted_scheduler", name)
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"))
      end
    end

    it "resumes two receives in a single standalone expression in #{mode}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("standalone-scheduler") do |directory|
        root = File.join(directory, "main.adm")
        File.write(root, <<-ADM)
          ch = Channel(Int32).new
          worker = spawn do
            ch.send(21)
            ch.send(21)
          end
          ch.receive + ch.receive
          ADM
        snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
        compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
        output = File.join(directory, "product")
        result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
        result.success?.should be_true, result.diagnostic.try(&.message)
        Dir.children(output).should eq(["program"])
        log = IO::Memory.new
        Process.run(result.executable_path.not_nil!, output: log, error: log).success?.should be_true, log.to_s
        log.to_s.should eq("VALUE 42\n")
      end
    end
  end

  {
    {"Channel(BorrowedInt32).new", "not a copyable scheduled value"},
    {"ch = Channel(Int32).new\nch.send(true)", "expected Int"},
    {"ch = Channel(Int32).new\nch.send(ch)", "expected Int"},
    {"ch = Channel(Int32).new\nch = 3", "stable, copyable"},
    {"ch = Channel(Int32).new\nch.unknown", "invalid scheduled receiver"},
    {"ch = Channel(Int32).new\nChannel.select(ch, ch, ch, ch, ch, ch, ch, ch, ch)", "requires 1..8"},
    {"ch = Channel(Int32).new\nChannel.select()", "requires 1..8"},
    {"fun wrong() : Int32\n sleep_ms(1)\nend", "functions must produce Int32"},
    {"fun wrong() : Int32\n yield_now()\n if true\n 12\n end\nend", "functions must produce Int32"},
    {"ch = Channel(Int32).new\nif true\n x = ch.receive\nelse\n x = 3\nend\nx", "unknown or uninitialized scheduled local"},
    {"ch = Channel(Int32).new\nspawn missing(ch)", "spawn requires a declared worker"},
    {"def run(c : Channel(Int32)) : Int32\n c.receive\nend\nw = spawn run(2)\nw.join", "expected Channel"},
    {"ch = Channel(Int32).new\nfoo(42)", "unsupported scheduled expression"},
    {"ch = Channel(Int32).new\nch", "results must be Int32"},
    {"fun ad_step() : Int32\n yield_now()\n 0\nend", "runtime namespace"},
    {"fun owner(fd : BorrowedInt32) : Int32\n w = spawn do\n fd.await_bytes(2)\n end\n fd.await_bytes(1)\nend", "moved descriptor"},
    {"fun owner(fd : BorrowedInt32) : Int32\n w = spawn do\n fd.await_bytes(2)\n end\n v = spawn do\n fd.await_bytes(1)\n end\n 0\nend", "moved descriptor"},
    {"fun owner(fd : BorrowedInt32) : Int32\n if true\n w = spawn do\n fd.await_bytes(2)\n end\n end\n 0\nend", "unconditional spawn"},
    {"def read_word(fd : BorrowedInt32) : Int32\n fd.await_bytes(1)\nend\nfun owner(fd : BorrowedInt32) : Int32\n while spawn(read_word(fd)).join == 3\n yield_now()\n end\n 0\nend", "unconditional spawn"},
    {"def read_word(fd : BorrowedInt32) : Int32\n fd.await_bytes(1)\nend\nfun owner(fd : BorrowedInt32) : Int32\n if false && spawn(read_word(fd)).join == 3\n return 1\n end\n 0\nend", "unconditional spawn"},
    {"def both(a : BorrowedInt32, b : BorrowedInt32) : Int32\n 0\nend\nfun owner(fd : BorrowedInt32) : Int32\n w = spawn both(fd, fd)\n w.join\nend", "moved descriptor"},
    {"def use(fd : BorrowedInt32) : Int32\n fd.await_bytes(1)\nend\nfun owner(fd : BorrowedInt32) : Int32\n fd.await_bytes(spawn(use(fd)).join)\nend", "moved descriptor"},
  }.each do |source, reason|
    it "rejects #{source.lines.first} (#{reason}) without publishing artifacts" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source + "\n", reason)
    end
  end

  it "rejects a 65th simultaneous local before publication" do
    bindings = Array.new(65) { |i| "local#{i} = #{i}" }
    source = "yield_now()\n" + bindings.join("\n") + "\nlocal64\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "64 scalar frame slots")
  end

  it "preserves effect admission and system symbol checks" do
    source = "fun example() : Int32 no alloc\n ch = Channel(Int32).new(1)\n ch.send(1)\n sleep_ms(opaque())\n ch.receive\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "cannot prove no alloc", "NoAllocUnproven")
    source = "fun close() : Int32\n ch = Channel(Int32).new\n 1\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "already exported by macOS", "UnsupportedSyntax")
  end
end
