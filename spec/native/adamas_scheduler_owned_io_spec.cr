require "../support/hosted_cleanup"

private OWNED_IO_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

private def borrowed_io_witness : String
  <<-C
    #define _DARWIN_C_SOURCE
    #include "scalar_export.h"
    #include <errno.h>
    #include <fcntl.h>
    #include <signal.h>
    #include <stdint.h>
    #include <stdio.h>
    #include <string.h>
    #include <sys/ioctl.h>
    #include <sys/uio.h>
    #include <unistd.h>

    #define CHECK(e) do { if (!(e)) { fprintf(stderr, "owned_into:%d: %s\\n", __LINE__, #e); _exit(1); } } while (0)
    static int controlled_fd = -1;
    static size_t chunk = 2;
    static ssize_t raw_read(int fd, void *bytes, size_t size) {
      struct iovec item = {bytes, size};
      return readv(fd, &item, 1);
    }
    ssize_t read(int fd, void *bytes, size_t size) {
      if (fd != controlled_fd) return raw_read(fd, bytes, size);
      if (size > chunk) size = chunk;
      return raw_read(fd, bytes, size);
    }

    static void check_case(int mode, size_t expected_size, int expected_unread,
                           const unsigned char *bytes, size_t input_size) {
      int source[2], output[2], monitor;
      int32_t feed, sink;
      struct borrowed_forward_result result = {-99, -99, -99};
      unsigned char received[8] = {0};
      CHECK(pipe(source) == 0 && pipe(output) == 0);
      CHECK(fcntl(source[0], F_SETFL, O_NONBLOCK) == 0);
      CHECK(fcntl(output[1], F_SETFL, O_NONBLOCK) == 0);
      CHECK(write(source[1], bytes, input_size) == (ssize_t)input_size);
      CHECK(close(source[1]) == 0);
      monitor = dup(source[0]);
      CHECK(monitor >= 0);
      controlled_fd = source[0];
      feed = source[0];
      sink = output[1];
      CHECK(borrowed_forward(&feed, &sink, 5, mode, &result) == BORROWED_FORWARD_OK);
      controlled_fd = -1;
      CHECK(feed == -1 && sink == -1 && result.detail == 0 && result.cleanup == 0);
      CHECK(result.value / 65536 == (int32_t)expected_size);
      CHECK(result.value % 65536 == (int32_t)(expected_size ? bytes[0] * 256 + bytes[expected_size - 1] : 0));
      int remaining = -1;
      CHECK(ioctl(monitor, FIONREAD, &remaining) == 0);
      CHECK(remaining == expected_unread && remaining == (int)(input_size - expected_size));
      CHECK(read(output[0], received, sizeof(received)) == (ssize_t)expected_size);
      CHECK(!memcmp(received, bytes, expected_size));
      CHECK(read(output[0], received, 1) == 0);
      CHECK(close(monitor) == 0 && close(output[0]) == 0);
    }

    int main(void) {
      static const unsigned char bytes[] = {0x80, 0xff, 0x01, 0x7f, 0x42, 0xa5};
      alarm(10);
      CHECK(signal(SIGPIPE, SIG_IGN) != SIG_ERR);
      check_case(0, 5, 1, bytes, sizeof(bytes));
      check_case(1, 2, 4, bytes, sizeof(bytes));
      return 0;
    }
    C
end

describe "allocating scheduler byte reads" do
  {"debug", "release"}.each do |mode|
    it "moves owned buffers, balances their heap lifetime and handles typed outcomes in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(OWNED_IO_FIXTURES, "owned_io.adm")),
        File.read(File.join(OWNED_IO_FIXTURES, "owned_io.c")),
        interposer: File.join(OWNED_IO_FIXTURES, "owned_heap.c"))
    end

    it "matches borrowed buffer output on partitioned input in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(OWNED_IO_FIXTURES, "owned_into.adm")), borrowed_io_witness)
    end
  end
end
