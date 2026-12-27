require "../support/hosted_cleanup"

describe "scheduled enum matches" do
  {"debug", "release"}.each do |mode|
    it "transports nested variants and evaluates guarded arms in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler/variants")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"), scheduler_imports: [] of String)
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
