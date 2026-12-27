require "../support/hosted_cleanup"

describe "scheduled enum matches" do
  {"when 1\nelse\n  5", "when 1\n  # no value\nelse\n  5", "when 1\n  5\nelse"}.each do |arms|
    {"def", "fun"}.each do |kind|
      it "requires an Int32 in every tail arm of a scheduled #{kind} (#{arms.inspect})" do
        source = "#{kind} choose(x : Int32) : Int32 no alloc\n yield_now()\n match x\n #{arms}\n end\nend\n"
        source += "fun probe(x : Int32) : Int32\n t = spawn choose(x)\n t.join\nend\n" if kind == "def"
        AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "scheduled functions must produce Int32")
      end
    end
  end

  it "keeps empty non-tail arms and empty anonymous tasks valid" do
    source = <<-ADM
      fun probe(x : Int32) : Int32 no alloc
        t = spawn do
        end
        match x
        when 1
        else
          yield_now()
        end
        t.join + 42
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct probe_result out;
          if (probe(1, &out) != PROBE_OK || out.value != 42) return 1;
          return probe(2, &out) != PROBE_OK || out.value != 42;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  {"debug", "release"}.each do |mode|
    it "transports nested variants and evaluates guarded arms in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler/variants")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"), scheduler_selectors: [] of Int32)
    end
  end

  {
    {"missing nested constructor", "when Packet::Empty\n  1\nwhen Packet::Data(_, true)\n  2", "non-exhaustive scheduled match"},
    {"guarded coverage", "when Packet::Empty\n  1\nwhen Packet::Data(_, _) if true\n  2", "non-exhaustive scheduled match"},
    {"dead arm", "when Packet::Empty\n  1\nwhen Packet::Empty\n  2", "unreachable scheduled match pattern"},
    {"duplicate binding", "when Packet::Data(n, n)\n  1\nelse\n  2", "duplicate scheduled match binding"},
    {"binding write", "when Packet::Data(n, _)\n  n = 3\n  n\nelse\n  2", "is read-only"},
    {"binding op write", "when Packet::Data(n, _)\n  n += 3\n  n\nelse\n  2", "is read-only"},
    {"effectful guard", "when Packet::Data(n, _) if ch.receive == n\n  n\nelse\n  2", "scheduled match guard must be pure"},
    {"foreign variant", "when Other::Empty\n  1\nelse\n  2", "wrong enum type"},
  }.each do |(label, arms, reason)|
    it "rejects #{label} before publishing" do
      source = <<-ADM
        enum Packet
          Empty
          Data(value : Int32, valid : Bool)
        end
        enum Other
          Empty
        end
        fun check() : Int32
          ch = Channel(Int32).new(1)
          packet = Packet::Data(1, true)
          match packet
          #{arms}
          end
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source + "\n", reason)
    end
  end
end
