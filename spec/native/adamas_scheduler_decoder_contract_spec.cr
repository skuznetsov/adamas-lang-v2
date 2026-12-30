require "../support/scheduled_modules"

private module DecoderContract
  FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler/shared_decoder")
  HOST     = File.read(File.join(FIXTURES, "from_c.adm"))
  STREAM   = File.read(File.join(FIXTURES, "from_stream.adm"))
  DECODER  = File.read(File.join(FIXTURES, "decoder.adm"))

  def self.check(root, decoder = DECODER, *, reason = nil, file = "main", replay = false, code = "InvalidType")
    AdamasV2::SpecSupport::ScheduledModules.with_project(root, {"decoder" => decoder}) do |dir, capture|
      snapshot = capture.call
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, scheduler_replay: replay)
      {"debug", "release"}.each do |mode|
        output = File.join(dir, mode)
        result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
        if reason
          result.success?.should be_false, reason
          File.exists?(output).should be_false
          diagnostic = result.diagnostic.not_nil!
          diagnostic.code.to_s.should eq(code), diagnostic.message
          diagnostic.message.should contain(reason)
          unit = snapshot.sources.units.values.find { |u| u.canonical_absolute_path == File.join(dir, "#{file}.adm") }.not_nil!
          diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(unit.revision)
        else
          result.success?.should be_true, result.diagnostic.try(&.message)
          File.read(result.export_paths.not_nil![:header_path]).should contain("host_word(const uint8_t *, uint64_t,")
        end
      end
    end
  end
end

describe "read-only Bytes at a module boundary" do
  it "allows a single borrowed parameter and a plain decoder with no value declarations" do
    host = DecoderContract::HOST.sub(", offset : Int32, field : Int32", "").sub(", offset, field", "")
    {"Bytes", "Slice(UInt8)"}.each do |type|
      DecoderContract.check(host, "export def decode_at(b : #{type}) : Int32 no alloc\n  b.size\nend\n")
    end
  end

  it "keeps visible declarations named Bytes distinct from the built-in view" do
    decoder = "export alias Bytes = Int32\nexport def decode_at(b : Bytes) : Int32 no alloc\n  b + 1\nend\n"
    host = DecoderContract::HOST.sub("input.slice, offset, field", "offset")
    DecoderContract.check(host, decoder)
    DecoderContract.check(host.sub("decode_at(offset)", "decode_at(input.slice)"), decoder, reason: "cannot escape")
    DecoderContract.check(DecoderContract::HOST, "export alias BorrowedBytes = Int32\n" + DecoderContract::DECODER,
      reason: "synchronous value module")
  end

  it "excludes replay, workers, extra borrows, descriptors and unpromised roots" do
    host = DecoderContract::HOST
    DecoderContract.check(host, replay: true, reason: "cannot use scheduler replay")
    DecoderContract.check(host.sub(" no alloc", ""), reason: "explicit no alloc")
    DecoderContract.check(host, DecoderContract::DECODER + "\nexport async def task() : Int32 no alloc\n  1\nend\n",
      reason: "cannot import async workers")
    {"BorrowedBytes", "BorrowedInt32"}.each do |type|
      DecoderContract.check(host.sub("offset : Int32", "offset : #{type}"), reason: "only Int32 parameters")
    end
  end

  it "refuses Bytes in stored and returned value layouts" do
    {
      "export def leak(b : Bytes) : Bytes no alloc\n  b\nend\n",
      "export struct Stored\n  getter bytes : Bytes\n  def initialize(@bytes : Bytes)\n  end\nend\n",
      "export enum Packet\n  Body(bytes : Bytes)\nend\n",
      "export def leak(b : Bytes) : Tuple(Int32, Bytes) no alloc\n  {1, b}\nend\n",
    }.each do |declaration|
      DecoderContract.check(DecoderContract::HOST, DecoderContract::DECODER + "\n" + declaration,
        reason: "'Bytes' lacks a proven by-value layout", file: "decoder", code: "NoAllocUnproven")
    end
  end

  it "checks subranges against the immediate parent and reports bounds failures after admission" do
    source = <<-ADM
      import "./decoder"
      fun window(input : BorrowedBytes, offset : Int32, count : Int32) : Int32 no alloc
        parent = input.slice(1, 2)
        first(parent.slice(offset, count))
      end
      ADM
    decoder = "export def first(bytes : Bytes) : Int32 no alloc\n  bytes[0]\nend\n"
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          const uint8_t b[] = {17, 31, 252, 37};
          struct window_result r;
          if (window(b, 4, 1, 1, &r) != WINDOW_OK || r.value != 252) return 1;
          if (window(b, 4, 1, 2, &r) != WINDOW_INVALID || r.detail != 2) return 2;
          if (window(b, 4, 0, INT32_MAX, &r) != WINDOW_INVALID || r.detail != INT32_MAX) return 3;
          if (window(b, 4, INT32_MAX, 1, &r) != WINDOW_INVALID || r.detail != INT32_MAX) return 4;
          if (window(b, 4, 2, 0, &r) != WINDOW_INVALID || r.detail != 0) return 5;
          if (window(b, 4, -1, 1, &r) != WINDOW_INVALID || r.detail != -1) return 6;
          if (window(b, (uint64_t)INT32_MAX + 1, 0, 1, &r) != WINDOW_INVALID_ARGUMENT || r.detail != -1) return 7;
          if (window(b, 4, 5, 1, &r) != WINDOW_INVALID || r.detail != 5) return 8;
          return 0;
      }
      C
    {"c", "cpp"}.each do |language|
      AdamasV2::SpecSupport::HostedCleanup.check("release", language, source, client,
        modules: {"decoder.adm" => decoder}, scheduler_selectors: [] of Int32)
    end
  end

  it "prevents writes, alternate buffer owners, escape and ignored typed failures" do
    host = DecoderContract::HOST
    DecoderContract.check(host.sub("  decode_at", "  input[0] = 1\n  decode_at"), reason: "read-only")
    DecoderContract.check(host.sub("  decode_at", "  buf = StaticArray(UInt8, 5).uninitialized\n  decode_at"),
      reason: "cannot perform scheduler operations")
    call = "decode_at(input.slice, offset, field)"
    DecoderContract.check(host.sub(call, "input.slice"), reason: "cannot escape")
    DecoderContract.check(host.sub(call, "u16_be(input.slice, ByteOffset.new(offset), DecodeError::Body)"),
      reason: "requires match or try")
  end

  it "rejects a count in the offset position and an allocation in the shared implementation" do
    decoder = DecoderContract::DECODER
    count = decoder.split("export enum").first.gsub("ByteOffset", "ByteCount")
    DecoderContract.check(DecoderContract::HOST, count + decoder.sub("ByteOffset.new(offset)", "ByteCount.new(offset)"),
      reason: "expected ByteOffset", file: "decoder")
    allocating = decoder.sub("  offset = ", "  a = Array(Int32).new\n  offset = ")
    {DecoderContract::HOST, DecoderContract::STREAM}.each do |root|
      DecoderContract.check(root, allocating, reason: "decode_at -> u16_be", file: "decoder", code: "NoAllocUnproven")
    end
  end

  it "forbids task transfer and refill during a live loan through the new spelling" do
    stream = DecoderContract::STREAM
    DecoderContract.check(stream, DecoderContract::DECODER.sub("export def u16_be", "export async def u16_be"),
      reason: "ordinary synchronous helper", file: "decoder")
    call = "decode_at(buffer.slice(0, count), offset, field)"
    DecoderContract.check(stream.sub(call, "view = buffer.slice\n  await feed.read_into(buffer, 1)\n  decode_at(view, offset, field)"),
      reason: "while a byte slice is borrowed")
    DecoderContract.check(stream.sub(call, "view = buffer.slice\n  job = spawn do\n    decode_at(view, offset, field)\n  end\n  job.join"),
      reason: "cannot be captured by another task")
  end
end
