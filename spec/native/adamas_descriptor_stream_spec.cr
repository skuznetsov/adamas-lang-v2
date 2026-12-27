require "../support/hosted_cleanup"

private DESCRIPTOR_FIXTURES = File.join(__DIR__, "fixtures/hosted_owned_fd")
private DESCRIPTOR_STREAM   = File.read(File.join(DESCRIPTOR_FIXTURES, "stream.adm"))

private def refuse_descriptor(source : String, reason : String, code : String = "InvalidType") : Nil
  source.should_not eq(DESCRIPTOR_STREAM)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("descriptor-refusal") do |directory|
    root = File.join(directory, "main.adm")
    File.write(root, source)
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      result = compiler.compile(snapshot, File.join(directory, mode), AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
      result.success?.should be_false, source
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.to_s.should eq(code), diagnostic.message
      diagnostic.message.should contain(reason)
      diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
      Dir.children(directory).should eq(["main.adm"])
    end
  end
end

# Exercise the same logic with more words per pull and reversed enum tags.
private def descriptor_words(count : Int32) : String
  fields = Array.new(count * 2) { |i| "b#{i}" }
  types = fields.map { |name| "#{name} : Int32" }.join(", ")
  sum = Array.new(count) { |i| "b#{2 * i} * 256 + b#{2 * i + 1}" }.join(" + ")
  DESCRIPTOR_STREAM.sub("Item(high : Int32, low : Int32)\n  End", "End\n  Item(#{types})")
    .gsub("Item(_, _)", "Item(#{fields.map { "_" }.join(", ")})")
    .sub("Item(high, low)", "Item(#{fields.join(", ")})")
    .sub("high * 256 + low", sum)
end

describe "owned system descriptor streams" do
  {"debug", "release"}.each do |mode|
    {"c", "cpp"}.each do |extension|
      it "transfers, reads and closes real pipes and sockets from #{extension} in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, extension, DESCRIPTOR_STREAM,
          File.read(File.join(DESCRIPTOR_FIXTURES, "witness.c")), descriptor: true)
      end
    end

    it "decodes multiple length-prefixed frames and every truncation point in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(DESCRIPTOR_FIXTURES, "frames.adm")),
        File.read(File.join(DESCRIPTOR_FIXTURES, "frames.c")), descriptor: true)
    end

    it "retains the prefix across EINTR and never retries an interrupted close in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", descriptor_words(2),
        File.read(File.join(DESCRIPTOR_FIXTURES, "interruptions.c")), descriptor: true)
    end

    it "copies all 64 bytes of the largest record and reports the last missing byte in #{mode}" do
      client = <<-C
        #include "scalar_export.h"
        #include <unistd.h>
        int main(void) {
          unsigned char bytes[64];
          int sum = 0;
          for (int i = 0; i < 64; ++i) {
            bytes[i] = (unsigned char)(255 + 17 * i);
            sum += bytes[i] * (i % 2 == 0 ? 256 : 1);
          }
          for (int n = 63; n <= 64; ++n) {
            int p[2];
            if (pipe(p) || write(p[1], bytes, (size_t)n) != n || close(p[1])) return 1;
            int32_t slot = p[0];
            if (consume_stream(&slot, 0) != (n == 64 ? sum : -263) || slot != -1) return 2;
          }
          return 0;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", descriptor_words(32), client, descriptor: true)
    end

    it "traps on a null transfer slot before acquisition in #{mode}" do
      client = "#include \"scalar_export.h\"\nint main(void) { return consume_stream(0, 0); }\n"
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", DESCRIPTOR_STREAM, client, trap: true, descriptor: true)
    end
  end

  {
    "empty record"               => {"Item(high : Int32, low : Int32)", "Item", "Int32 bytes"},
    "take without registration"  => {"total = 0", "_ = try take(slot)\n  total = 0", "immediate registration"},
    "escaping descriptor"        => {"if mode == 2", "return h\n  if mode == 2", "owned handle cannot"},
    "unowned helper"             => {"fun consume_stream", "def other(fd : Int32) : Int32 fails CloseError\n  try release(fd)\nend\n\nfun consume_stream", "outside their registration"},
    "uncalled untyped adapter"   => {"def work", "def other(fd : Int32) : Int32\n  try fd.close_fd(CloseError::Io)\nend\n\ndef work", "typed failure"},
    "fabricated acquisition"     => {"try slot.take_fd(ReadError::Invalid)", "7", "matching take_fd"},
    "simulated reader"           => {"try fd.read_bytes(ReadError::Short, ReadError::Io)", "Step::End", "matching take_fd"},
    "missing close"              => {"try fd.close_fd(CloseError::Io)", "0", "matching take_fd"},
    "raw slot store"             => {"total = 0", "slot.store(42)\n  total = 0", "transferred descriptor slot"},
    "raw slot load"              => {"total = 0", "total = slot.load()", "transferred descriptor slot"},
    "fabricated receiver"        => {"fd.close_fd", "77.close_fd", "exact parameter"},
    "non-unit acquisition error" => {"take_fd(ReadError::Invalid)", "take_fd(ReadError::Short)", "0 Int32 fields"},
    "foreign close error"        => {"close_fd(CloseError::Io)", "close_fd(ReadError::Short)", "1 Int32 fields"},
    "constructed error"          => {"close_fd(CloseError::Io)", "close_fd(CloseError::Io(1))", "1 Int32 fields"},
    "cross-domain short read"    => {"read_bytes(ReadError::Short", "read_bytes(CloseError::Io", "same read error type"},
    "combined error as I/O"      => {"ReadError::Short, ReadError::Io", "ReadError::Short, Combined::Both", "2 Int32 fields"},
    "non-byte fields"            => {"low : Int32", "low : UInt64", "Int32 bytes"},
    "ignored side effects"       => {"try fd.close_fd", "_ = 1\n  try fd.close_fd", "single typed try"},
    "skipped contract"           => {"try slot.take_fd", "requires(true)\n  try slot.take_fd", "adapter body"},
    "unregistered close"         => {"def work", "def other(fd : Int32) : Int32 fails CloseError\n  try fd.close_fd(CloseError::Io)\nend\n\ndef work", "require an own registration"},
    "foreign descriptor"         => {"total = 0", "_ = try release(42)\n  total = 0", "exact registered arguments"},
    "read symbol collision"      => {"consume_stream", "read", "distinct hosted export name"},
    "close symbol collision"     => {"consume_stream", "close", "distinct hosted export name"},
  }.each do |label, change|
    it "rejects #{label} before publishing a product" do
      refuse_descriptor(DESCRIPTOR_STREAM.sub(change[0], change[1]), change[2])
    end
  end

  it "rejects a 65-byte record before lowering" do
    fields = Array.new(65) { |i| "b#{i} : Int32" }.join(", ")
    refuse_descriptor(DESCRIPTOR_STREAM.sub("Item(high : Int32, low : Int32)", "Item(#{fields})"),
      "64 payload words", "UnsupportedSyntax")
  end

  {"no alloc" => "NoAllocUnproven", "no raise" => "NoRaiseUnproven"}.each do |effect, code|
    it "does not infer #{effect} through read or close" do
      refuse_descriptor(DESCRIPTOR_STREAM.sub("Combined\n  total", "Combined #{effect}\n  total"), "work -> pull", code)
      refuse_descriptor(DESCRIPTOR_STREAM.sub("fails CloseError\n", "fails CloseError #{effect}\n"), "CloseFd", code)
    end
  end
end
