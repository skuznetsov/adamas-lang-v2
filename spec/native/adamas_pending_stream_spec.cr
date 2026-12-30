require "../support/hosted_cleanup"

private PENDING_FIXTURES = File.join(__DIR__, "fixtures/hosted_pending_fd")
private PENDING_STREAM   = File.read(File.join(PENDING_FIXTURES, "stream.adm"))

describe "resumable owned descriptor streams" do
  {"debug", "release"}.each do |mode|
    {"c", "cpp"}.each do |extension|
      it "interleaves pipes without replaying a transfer or losing a prefix from #{extension} in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, extension, PENDING_STREAM,
          File.read(File.join(PENDING_FIXTURES, "witness.c")), pending: true)
      end
    end

    it "suspends between every byte of a header and payload, including truncation, in #{mode}" do
      source = File.read(File.join(__DIR__, "fixtures/hosted_owned_fd/frames.adm")).sub("read_bytes", "await_bytes")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source,
        File.read(File.join(PENDING_FIXTURES, "frames.c")), pending: true)
    end

    it "returns after one EAGAIN, preserves both errors and consumes an interrupted close once in #{mode}" do
      source = AdamasV2::SpecSupport::HostedCleanup.descriptor_words(PENDING_STREAM, 2)
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source,
        File.read(File.join(PENDING_FIXTURES, "interruptions.c")), pending: true)
    end

    it "resumes the largest record at its last byte in #{mode}" do
      source = AdamasV2::SpecSupport::HostedCleanup.descriptor_words(PENDING_STREAM, 32)
      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>
        int main(void) {
          unsigned char bytes[64];
          int sum = 0, p[2];
          alarm(10);
          for (int i = 0; i < 64; ++i) {
            bytes[i] = (unsigned char)(255 + 17 * i);
            sum += bytes[i] * (i % 2 == 0 ? 256 : 1);
          }
          if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) || write(p[1], bytes, 63) != 63) return 1;
          struct pump_state state = {{0}};
          int32_t slot = p[0], out = -1;
          if (pump(&state, PUMP_START, &slot, &out) != PUMP_PENDING || slot != -1 || out != -1) return 2;
          if (write(p[1], bytes + 63, 1) != 1 || close(p[1])) return 3;
          if (pump(&state, PUMP_RESUME, NULL, &out) != PUMP_DONE || out != sum) return 4;
          return 0;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, pending: true)
    end

    it "closes once on a resumed return, work failure or break without reading ahead in #{mode}" do
      source = PENDING_STREAM.sub("total += high * 256 + low", <<-ADM)
        if high == 1
          return total + low
        end
        if high == 2
          fail => ReadError::Process(low)
        end
        if high == 3
          break
        end
        total += high * 256 + low
        ADM
      client = <<-C
        #include "scalar_export.h"
        #include <errno.h>
        #include <fcntl.h>
        #include <unistd.h>
        int main(void) {
          const int32_t expected[] = {0, 12, -5, 7};
          alarm(10);
          for (int i = 1; i <= 3; ++i) {
            int p[2];
            unsigned char prefix[] = {0, 7, (unsigned char)i}, tail[] = {5, 9, 10}, rest[2];
            if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) || write(p[1], prefix, 3) != 3) return 1;
            int monitor = dup(p[0]);
            struct pump_state state = {{0}};
            int32_t slot = p[0], out = 0;
            if (monitor < 0 || pump(&state, PUMP_START, &slot, &out) != PUMP_PENDING || slot != -1) return 2;
            if (write(p[1], tail, 3) != 3 || close(p[1])) return 3;
            if (pump(&state, PUMP_RESUME, NULL, &out) != PUMP_DONE || out != expected[i]) return 4;
            if (fcntl(p[0], F_GETFD) != -1 || errno != EBADF) return 5;
            if (read(monitor, rest, 2) != 2 || rest[0] != 9 || rest[1] != 10 || close(monitor)) return 6;
          }
          return 0;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, pending: true)
    end

    it "traps on an impossible positive read count before using it as an offset in #{mode}" do
      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>
        ssize_t read(int fd, void *p, size_t length) {
          (void)fd; (void)p;
          if (length != 2) _exit(2);
          return 3;
        }
        int main(void) {
          struct pump_state state = {{0}};
          int32_t slot = open("/dev/null", O_RDONLY | O_NONBLOCK), out = 0;
          return pump(&state, PUMP_START, &slot, &out);
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", PENDING_STREAM, client, pending: true, trap: true)
    end
  end

  {
    "replayed setup"           => {"while true", "total += 1\n  while true", "immediate while true"},
    "replayed side effect"     => {"match try pull(h)", "total += 1\n    match try pull(h)", "starting with match try"},
    "conditional loop"         => {"while true", "while total >= 0", "immediate while true"},
    "second pull"              => {"total += high", "_ = try pull(h)\n      total += high", "one pull site"},
    "pre-transfer exit"        => {"total = 0", "total = 0\n  if false\n    return 22\n  end", "before taking"},
    "indirect export"          => {"match work(slot)", "n0 = 1\n  match work(slot)", "direct Int32 export"},
    "additional export input"  => {"fun pump(slot : BorrowedInt32)", "fun pump(slot : BorrowedInt32, n0 : Int32)", "single slot"},
    "skipped owner contract"   => {"total = 0", "requires(true)\n  total = 0", "no contracts"},
    "skipped export contract"  => {"match work(slot)", "requires(true)\n  match work(slot)", "no contracts"},
    "libSystem name collision" => {"fun pump(", "fun fcntl(", "distinct hosted export name"},
    "non-byte field"           => {"low : Int32", "low : UInt64", "Int32 bytes"},
    "missing closer"           => {"try fd.close_fd(CloseError::Io)", "0", "matching take_fd"},
  }.each do |label, change|
    it "rejects #{label} before publishing a resumable export" do
      source = PENDING_STREAM.sub(change[0], change[1])
      source.should_not eq(PENDING_STREAM)
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, change[2])
    end
  end

  it "rejects calling a suspended owner through another function" do
    source = PENDING_STREAM + "\ndef other(slot : BorrowedInt32) : Int32 fails ReadError | CloseError | Combined\n  try work(slot)\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "single direct owner call")
  end

  it "rejects reusing the transfer pointer in work after a suspension" do
    source = PENDING_STREAM.sub("def work(", "def helper(slot : BorrowedInt32) : Int32\n  1\nend\n\ndef work(")
      .sub("total += high", "total += helper(slot)\n      total += high")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "cannot retain or reuse")
  end

  {"no alloc" => "NoAllocUnproven", "no raise" => "NoRaiseUnproven"}.each do |effect, code|
    it "does not infer #{effect} for a resumable read" do
      source = PENDING_STREAM.sub("Combined\n  total", "Combined #{effect}\n  total")
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "AwaitBytes", code)
    end
  end
end
