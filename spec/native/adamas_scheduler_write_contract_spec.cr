require "../support/hosted_cleanup"

private def write_source(body : String, helper = "") : String
  <<-ADM
    #{helper}
    fun send_view(feed : BorrowedInt32, sink : BorrowedInt32) : Int32 no alloc
      buffer = StaticArray(UInt8, 4).uninitialized
      n = await feed.read_into(buffer)
      #{body}
    end
    ADM
end

describe "borrowed write contract" do
  send_view = "await sink.write_all(buffer.slice)"
  handled = "match #{send_view}\nwhen ok(count) then count\nwhen WriteError::Failed(code, sent) then code + sent\nend"

  {
    {send_view, "write_all requires match or try"},
    {"try #{send_view}", "try requires an enclosing fallible worker"},
    {handled.sub("buffer.slice", "buffer"), "one borrowed byte slice"},
    {handled.sub("buffer.slice", "n"), "one borrowed byte slice"},
    {handled.sub("buffer.slice", "buffer.slice, n"), "one borrowed byte slice"},
    {handled.sub("sink.", "n."), "write_all requires a descriptor"},
    {handled.sub("buffer.slice", "buffer.slice(0, await feed.read_into(buffer))"), "while a byte slice is borrowed"},
    {"view = buffer.slice\n#{handled.sub("buffer.slice", "view")}\nawait feed.read_into(buffer)\nview.size", "while a byte slice is borrowed"},
    {handled.sub("Failed(code, sent)", "Failed(code)"), "wrong payload count"},
    {handled.sub(/when WriteError.*\n/, ""), "non-exhaustive scheduled match"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} (#{reason})" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(write_source(body), reason)
    end
  end

  it "checks ownership again after a suspending slice bound moves the sink" do
    helper = <<-ADM
      async def move_sink(sink : BorrowedInt32) : Int32 no alloc
        sink.await_write(1, 1)
        1
      end
      ADM
    body = handled.sub("buffer.slice", "buffer.slice(0, await move_sink(sink))")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(write_source("scope do\n#{body}\nend", helper),
      "a moved descriptor cannot be used again")
  end

  it "keeps a same-shaped user error nominally distinct" do
    helper = <<-ADM
      enum WriteError
        Failed(code : Int32, sent : Int32)
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(write_source(handled, helper), "requires the built-in WriteError")
  end

  it "checks effects inside the failure handler" do
    body = handled.sub("code + sent", "opaque()")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(write_source(body), "opaque", "NoAllocUnproven")
  end

  it "preserves a named view across failure and retries exactly the unsent suffix" do
    source = write_source(<<-ADM)
      view = buffer.slice
      match await sink.write_all(view)
      when ok(count) then -1
      when WriteError::Failed(code, sent) then
        match await sink.write_all(view.slice(sent))
        when ok(rest) then code * 1000 + sent * 100 + rest * 10 + view[0]
        when WriteError::Failed(other, partial) then -2
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      int main(void) {
        struct send_view_replay_plan p = {0};
        struct send_view_replay_result out = {0};
        for (int i = 0; i < 4; ++i) {
          p.events[i] = (struct send_view_replay_event){0, 0, SEND_VIEW_REPLAY_READ, i + 1};
          p.events[4+i+(i >= 2)] = (struct send_view_replay_event){1, 1, SEND_VIEW_REPLAY_WRITE, i + 1};
        }
        p.events[6] = (struct send_view_replay_event){1, 1, SEND_VIEW_REPLAY_WRITE_ERROR, EIO};
        p.count = 9;
        int status = send_view_replay(&p, &out);
        if (status || out.value != EIO * 1000 + 221 || out.detail || out.cleanup) return 1;
        return p.elapsed_ms != 1 || p.closed != 3 || p.consumed != 511;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "keeps the ready prefix atomic and a legacy SHORT fatal in either slot order" do
    source = <<-ADM
      async def transfer(feed : BorrowedInt32, kind : Int32) : Int32 no alloc
        buffer = StaticArray(UInt8, 3).uninitialized
        if kind == 0
          n = await feed.read_into(buffer)
          match await feed.write_all(buffer.slice)
          when ok(count) then count
          when WriteError::Failed(code, sent) then code + sent
          end
        else
          feed.await_bytes(2)
        end
      end

      fun mixed_write(a : BorrowedInt32, b : BorrowedInt32, slot : Int32) : Int32 no alloc
        scope do
          left = transfer(a, slot)
          right = transfer(b, 1 - slot)
          x = await left
          y = await right
          x + y
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      int main(void) {
        for (int slot = 0; slot < 2; ++slot) {
          for (int prefix = 0; prefix <= 2; prefix += 2) {
            struct mixed_write_replay_plan p = {0};
            struct mixed_write_replay_result out = {0};
            for (int i = 0; i < 3; ++i)
              p.events[i] = (struct mixed_write_replay_event){0, slot, MIXED_WRITE_REPLAY_READ, 10+i};
            p.events[3] = (struct mixed_write_replay_event){1, 1-slot, MIXED_WRITE_REPLAY_READ, 7};
            for (int i = 0; i < prefix; ++i)
              p.events[4+i] = (struct mixed_write_replay_event){2, slot, MIXED_WRITE_REPLAY_WRITE, 10+i};
            p.events[4+prefix] = (struct mixed_write_replay_event){2, slot, MIXED_WRITE_REPLAY_WRITE_ERROR, EIO};
            p.events[5+prefix] = (struct mixed_write_replay_event){2, 1-slot, MIXED_WRITE_REPLAY_EOF, 0};
            p.count = 6 + prefix;
            int status = mixed_write_replay(slot, &p, &out);
            if (status != MIXED_WRITE_REPLAY_SHORT || out.detail != 1 || out.value || out.cleanup) return 1;
            /* A writer visited first consumes one fault or both ready
             * bytes. A legacy error visited first prevents both actions. */
            unsigned mask = 15u | (1u << (5+prefix)) | (slot ? 0u : prefix ? 48u : 16u);
            if (p.elapsed_ms != 2 || p.closed != 3 || p.consumed != mask) return 2;
            for (int i = 0; i < p.steps; ++i)
              if (p.trace[i].at_ms >= 2) return 3;
          }
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "performs no write or park for an empty view and one write for a ready full buffer" do
    source = write_source(handled)
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <unistd.h>
      #include <string.h>
      #include <signal.h>
      #include <sys/wait.h>
      int main(void) {
        /* The export must leave the host's SIGPIPE policy alone. */
        pid_t child = fork();
        if (child < 0) return 7;
        if (!child) {
          alarm(5);
          int src[2], dst[2];
          if (signal(SIGPIPE, SIG_DFL) == SIG_ERR || pipe(src) || pipe(dst) ||
              fcntl(src[0], F_SETFL, O_NONBLOCK) || fcntl(dst[1], F_SETFL, O_NONBLOCK) ||
              write(src[1], "a", 1) != 1 || close(src[1]) || close(dst[0])) _exit(8);
          int32_t feed = src[0], sink = dst[1];
          struct send_view_profile_result out = {0};
          send_view_profile(&feed, &sink, &out);
          _exit(9);
        }
        int status;
        if (waitpid(child, &status, 0) != child || !WIFSIGNALED(status) || WTERMSIG(status) != SIGPIPE) return 10;
        for (int count = 0; count <= 4; count += 4) {
          struct send_view_profile_result out = {0};
          int src[2], dst[2];
          if (pipe(src) || pipe(dst) || fcntl(src[0], F_SETFL, O_NONBLOCK) ||
              fcntl(dst[1], F_SETFL, O_NONBLOCK)) return 1;
          if (count && write(src[1], "abcd", count) != count) return 2;
          if (close(src[1])) return 3;
          int32_t feed = src[0], sink = dst[1];
          if (send_view_profile(&feed, &sink, &out) || out.value != count || out.cleanup) return 4;
          if (feed != -1 || sink != -1 || out.metrics.write_calls != (uint64_t)(count != 0) ||
              out.metrics.write_bytes != (uint64_t)count || out.metrics.poll_calls) return 5;
          char bytes[5];
          if (read(dst[0], bytes, sizeof(bytes)) != count || memcmp(bytes, "abcd", count) || close(dst[0])) return 6;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [362, 369, 396, 397, 399, 406, 417], profile: true)
  end

  it "keeps identical Failed payloads distinct when try widens the two error domains" do
    source = <<-ADM
      async def echo(io : BorrowedInt32) : Int32 fails (WriteError | ExactReadError) no alloc
        buffer = StaticArray(UInt8, 2).uninitialized
        n = try await io.read_exactly_into(buffer, 2)
        try await io.write_all(buffer.slice(0, n))
      end

      fun duplex(io : BorrowedInt32) : Int32 no alloc
        scope do
          match await echo(io)
          when ok(count) then count
          when ExactReadError::End then -1
          when ExactReadError::Truncated(got) then -2
          when ExactReadError::Failed(code, got) then 1000 + 10 * code + got
          when WriteError::Failed(code, sent) then 2000 + 10 * code + sent
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      int main(void) {
        for (int mode = 0; mode < 3; ++mode) {
          struct duplex_replay_plan p = {0};
          struct duplex_replay_result out = {0};
          p.events[0] = (struct duplex_replay_event){0, 0, DUPLEX_REPLAY_READ, 9};
          p.events[1] = (struct duplex_replay_event){1, 0, DUPLEX_REPLAY_READ, 4};
          p.events[2] = (struct duplex_replay_event){2, 0, DUPLEX_REPLAY_WRITE, 9};
          p.events[3] = (struct duplex_replay_event){3, 0, DUPLEX_REPLAY_WRITE, 4};
          if (mode == 1) p.events[1] = (struct duplex_replay_event){1, 0, DUPLEX_REPLAY_READ_ERROR, EIO};
          if (mode == 2) p.events[3] = (struct duplex_replay_event){3, 0, DUPLEX_REPLAY_WRITE_ERROR, EIO};
          p.count = 4;
          int expected = mode ? 1000 * mode + 10 * EIO + 1 : 2;
          if (duplex_replay(&p, &out) || out.value != expected || out.detail || out.cleanup) return 1;
          if (p.closed != 1 || p.consumed != (mode == 1 ? 3u : 15u)) return 2;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end
