require "../support/hosted_cleanup"

describe "first successful scheduled task" do
  {"debug", "release"}.each do |mode|
    {"first_success" => [] of Int32, "first_pipe" => [362, 363, 396, 399, 406, 417]}.each do |fixture, selectors|
      it "runs #{fixture} with the whole-run no alloc checks in #{mode}" do
        path = File.join(__DIR__, "fixtures/hosted_scheduler", fixture)
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"),
          File.read("#{path}.c"), scheduler_selectors: selectors)
      end
    end
  end

  it "cancels seven blocked tasks and permits a later join of the eighth" do
    source = <<-ADM
      fun eight() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          #{(1..7).map { |i| "t#{i} = spawn do\n gate.receive\nend" }.join("\n")}
          last = spawn do
            21
          end
          n = Task.first_success(t1, t2, t3, t4, t5, t6, t7, last)
          n + last.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct eight_result out;
        return eight(&out) != EIGHT_OK || out.value != 42;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "stops descendants of a completed loser and keeps the winner's subtree alive" do
    source = <<-ADM
      fun branches() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          answer = Channel(Int32).new
          early = spawn do
            spawn do
              answer.send(gate.receive + 1)
            end
            12
          end
          late = spawn do
            spawn do
              answer.send(gate.receive + 11)
            end
            yield_now()
            7
          end
          late.join
          result = Task.first_success(late, early)
          gate.send(22)
          result + late.join + answer.receive
        end
      end
      ADM
    # Fallthrough drains the scope. A surviving second reader would deadlock.
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct branches_result out;
        return branches(&out) != BRANCHES_OK || out.value != 42;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "reports a losing close error once and suppresses the winner's value" do
    source = <<-ADM
      fun cleanup(fd : BorrowedInt32) : Int32
        scope do
          blocked = spawn do
            fd.await_bytes(1)
          end
          winner = spawn do
            yield_now()
            42
          end
          Task.first_success(blocked, winner)
        end
      end
      ADM
    # Only the ordinary Darwin profile calls libc close. Replace the
    # descriptor at that instant to catch a retry against its new owner.
    client = <<-C
      #define _DARWIN_C_SOURCE
      #include "scalar_export.h"
      #include <errno.h>
      #include <fcntl.h>
      #include <dlfcn.h>
      #include <sys/event.h>
      #include <unistd.h>
      static int victim, spare, calls, queue = -1;
      int kqueue(void) {
        int (*create)(void) = dlsym(RTLD_NEXT, "kqueue");
        if (!create || queue >= 0) _exit(91);
        return queue = create();
      }
      int close(int fd) {
        if (queue >= 0 && fd == queue) {
          int (*release)(int) = dlsym(RTLD_NEXT, "close");
          if (!release) _exit(92);
          queue = -1;
          return release(fd);
        }
        if (fd != victim || ++calls != 1 || dup2(spare, fd) != fd) _exit(90);
        errno = EIO;
        return -1;
      }
      int main(void) {
        int p[2];
        alarm(5);
        spare = open("/dev/null", O_RDONLY);
        if (spare < 0 || pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK)) return 1;
        victim = p[0];
        int32_t slot = victim;
        struct cleanup_result out;
        if (cleanup(&slot, &out) != CLEANUP_CLOSE || out.value ||
            out.detail != EIO || out.cleanup != EIO) return 2;
        return queue != -1 || slot != -1 || calls != 1 || fcntl(victim, F_GETFD) < 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client)
  end

  {
    {"Task.first_success(a)", "requires 2..8 tasks"},
    {"Task.first_success(a, a, a, a, a, a, a, a, a)", "requires 2..8 tasks"},
    {"Task.first_success(a, 1)", "tasks of the same type"},
    {"Task.first_success(a, plain)", "tasks of the same type"},
    {"Task.first_success(a, other)", "tasks of the same type"},
    {"Task.first_success(a, b)", "requires match or try"},
    {"try Task.first_success(a, b)", "enclosing fallible worker"},
    {"match Task.first_success(a, b)\nwhen ok(n) then n\nend", "non-exhaustive"},
  }.each do |body, message|
    it "rejects #{body.lines.first} before publication" do
      source = <<-ADM
        def number() : Int32 fails Int32
          fail => 1
        end
        def flag() : Int32 fails Bool
          fail => false
        end
        scope do
          a = spawn number()
          b = spawn number()
          plain = spawn do
            0
          end
          other = spawn flag()
          #{body}
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, message)
    end
  end

  it "requires a lexical scope even for plain tasks" do
    source = "a = spawn do\n 1\nend\nb = spawn do\n 2\nend\nTask.first_success(a, b)\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "requires an enclosing task scope")
  end

  it "checks unknown effects even in a losing worker and an unreachable race arm" do
    source = <<-ADM
      def offer(x : Int32) : Int32 fails Bool
        x
      end
      fun checked() : Int32 no alloc
        scope do
          a = spawn offer(42)
          b = spawn offer(0)
          match Task.first_success(a, b)
          when ok(value) then value
          else 0
          end
        end
      end
      ADM
    {source.sub("offer(0)", "offer(opaque())"), source.sub("else 0", "else opaque()"),
     source.sub("  x\n", "  if false\n    opaque()\n  end\n  x\n")}.each do |bad|
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(bad, "opaque", "NoAllocUnproven")
    end
  end
end
