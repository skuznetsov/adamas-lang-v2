require "../support/hosted_cleanup"

private WRITE_ALL_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "complete output from a borrowed byte range" do
  {"debug", "release"}.each do |mode|
    it "checks native transfers against replay and observes the heap in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(WRITE_ALL_FIXTURES, "write_all.adm")),
        File.read(File.join(WRITE_ALL_FIXTURES, "write_all.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(WRITE_ALL_FIXTURES, "heap_observe.c"))
    end
  end

  it "wakes a parked writer when its peer closes a full pipe" do
    source = <<-ADM
      fun blocked(feed : BorrowedInt32, sink : BorrowedInt32, drain : BorrowedInt32) : Int32 no alloc
        gate = Channel(Int32).new
        closer = spawn do
          go = gate.receive
          yield_now()
          yield_now()
          yield_now()
          yield_now()
          if go == 1
            drain.await_bytes(1)
          else
            0
          end
        end
        buffer = StaticArray(UInt8, 4).uninitialized
        n = await feed.read_into(buffer)
        view = buffer.slice
        gate.send(0)
        result = 0
        match await sink.write_all(view)
        when ok(sent) then result = -1
        when WriteError::Failed(code, sent) then result = code * 100 + sent
        end
        result + closer.join
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      #include <fcntl.h>
      #include <signal.h>
      #include <unistd.h>
      int main(void) {
        alarm(8);
        int src[2], dst[2];
        if (signal(SIGPIPE, SIG_IGN) == SIG_ERR || pipe(src) || pipe(dst) ||
            fcntl(src[0], F_SETFL, O_NONBLOCK) || fcntl(dst[0], F_SETFL, O_NONBLOCK) ||
            fcntl(dst[1], F_SETFL, O_NONBLOCK) || write(src[1], "abcd", 4) != 4 || close(src[1])) return 1;
        unsigned char data[512] = {0};
        for (size_t width = sizeof(data); width; width /= 2) {
          ssize_t n;
          do { n = write(dst[1], data, width); } while (n > 0);
          if (n != -1 || (errno != EAGAIN && errno != EWOULDBLOCK)) return 2;
        }
        int32_t feed = src[0], sink = dst[1], drain = dst[0];
        struct blocked_profile_result out = {0};
        if (blocked_profile(&feed, &sink, &drain, &out) || out.value != EPIPE * 100 ||
            out.detail || out.cleanup || feed != -1 || sink != -1 || drain != -1) return 3;
        if (out.metrics.write_calls < 2 || out.metrics.write_bytes ||
            out.metrics.reactor_creates != 1 || !out.metrics.reactor_events) return 4;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [362, 369, 396, 397, 399, 406, 417], profile: true)
  end

  it "preserves the suffix over interruption and rejects zero progress after a short write" do
    # The ordinary hosted export uses libc. Substitute its write here only,
    # so a return of zero on nonempty input is deterministic.
    source = <<-ADM
      fun interrupted(feed : BorrowedInt32, sink : BorrowedInt32) : Int32
        buffer = StaticArray(UInt8, 4).uninitialized
        n = await feed.read_into(buffer)
        sink.await_write(30841, 2)
        match await sink.write_all(buffer.slice)
        when ok(sent) then -1
        when WriteError::Failed(code, sent) then code * 100 + sent
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      #include <fcntl.h>
      #include <string.h>
      #include <sys/uio.h>
      #include <unistd.h>
      static int target = -1, calls;
      ssize_t write(int fd, const void *bytes, size_t n) {
        if (fd != target) _exit(10);
        switch (++calls) {
        case 1:
          if (n != 2 || memcmp(bytes, "xy", 2)) _exit(11);
          return 2;
        case 2:
          if (n != 4 || memcmp(bytes, "abcd", 4)) _exit(12);
          return 2;
        case 3:
        case 4:
          if (n != 2 || memcmp(bytes, "cd", 2)) _exit(13);
          if (calls == 4) return 0;
          errno = EINTR;
          return -1;
        default: _exit(14);
        }
      }
      int main(void) {
        alarm(8);
        int src[2], dst[2];
        struct iovec input = {"abcd", 4};
        if (pipe(src) || pipe(dst) || fcntl(src[0], F_SETFL, O_NONBLOCK) ||
            fcntl(dst[1], F_SETFL, O_NONBLOCK) || writev(src[1], &input, 1) != 4 || close(src[1])) return 1;
        int32_t feed = src[0], sink = target = dst[1];
        struct interrupted_result out = {0};
        if (interrupted(&feed, &sink, &out) || out.value != EIO * 100 + 2 ||
            out.detail || out.cleanup || feed != -1 || sink != -1) return 2;
        return calls != 4 || close(dst[0]);
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client)
  end
end
