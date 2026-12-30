require "../support/scheduled_modules"

private alias AsyncProject = AdamasV2::SpecSupport::ScheduledModules

private ASYNC_LEAF = <<-ADM
  import "./types"
  export async def lookup(n : Int32) : Int32 fails Missing no alloc
    if n < 0
      fail => Missing::Bad(n)
    end
    n
  end
  ADM

private ASYNC_ERROR = "export enum Missing\n  Bad(code : Int32)\nend\n"
private ASYNC_WORK  = "export async def work() : Int32\n  42\nend\n"

describe "separate file scopes for scheduled Adamas workers" do
  it "shares one fallible worker through a diamond and observes both outcomes" do
    branch = <<-ADM
      import "./types"
      import "./leaf"
      export async def branch(n : Int32) : Int32 fails Missing
        scope do
          value = try await lookup(n)
          value + 1
        end
      end
      ADM
    main = <<-ADM
      import "./types"
      import "./left"
      import "./right"
      scope do
        a = left(39)
        b = right(-2)
        sum = 0
        match await a
        when ok(n) then sum = n
        when Missing::Bad(code) then sum = 0
        end
        match await b
        when ok(n) then 0
        when Missing::Bad(code) then sum - code
        end
      end
      ADM
    units = {"types" => ASYNC_ERROR, "leaf" => ASYNC_LEAF,
             "left" => branch.sub("branch", "left"), "right" => branch.sub("branch", "right")}
    AsyncProject.with_project(main, units) do |dir, capture|
      original = capture.call
      File.write(File.join(dir, "leaf.adm"), ASYNC_LEAF.sub("export async", "async"))
      AsyncProject.check(dir, capture.call, issue: "not visible", file: "left")
      AsyncProject.check(dir, original)
    end
  end

  it "does not grant the caller private or transitive worker names" do
    {"private"  => {"dep" => ASYNC_WORK.sub("export ", "")},
     "indirect" => {"dep" => "import \"./leaf\"\n", "leaf" => ASYNC_WORK}}.each_value do |units|
      AsyncProject.with_project("import \"./dep\"\nscope do\n  await work()\nend", units) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: "not visible")
      end
    end
  end

  it "rejects conflicting imports and local definitions before any call" do
    {"export async def", "export def"}.each do |prefix|
      units = {"worker" => ASYNC_WORK, "other" => ASYNC_WORK.sub("export async def", prefix)}
      AsyncProject.with_project("import \"./worker\"\nimport \"./other\"\n42", units) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: "ambiguous module function", file: "other")
      end
    end
    AsyncProject.with_project("import \"./worker\"\n#{ASYNC_WORK.sub("export ", "")}42", {"worker" => ASYNC_WORK}) do |dir, capture|
      AsyncProject.check(dir, capture.call, issue: "ambiguous module function", file: "worker")
    end
  end

  it "requires the actual exported signature types even for inferred task handles" do
    {"", ASYNC_ERROR.sub("export ", "")}.each do |prelude|
      main = "import \"./leaf\"\n#{prelude}scope do\n  task = lookup(42)\n  42\nend"
      AsyncProject.with_project(main, {"leaf" => ASYNC_LEAF, "types" => ASYNC_ERROR}) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: "type 'Missing' is not visible")
      end
    end
  end

  it "allows an ordinary private helper in a worker module with no type declarations" do
    worker = "def add_one(n : Int32) : Int32\n  n + 1\nend\n" + ASYNC_WORK.sub("  42", "  add_one(41)")
    AsyncProject.with_project("import \"./worker\"\nscope do\n await work()\nend", {"worker" => worker}) do |dir, capture|
      AsyncProject.check(dir, capture.call)
    end
  end

  it "does not let an import reinterpret contextual scheduler syntax" do
    %w(await scope listen).each do |name|
      AsyncProject.with_project("import \"./worker\"\n42", {"worker" => ASYNC_WORK.sub("work", name)}) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: "reserved scheduler name", file: "worker")
      end
    end
  end

  it "requires scope, direct arguments and exactly one launch" do
    {"work()"                        => "enclosing task scope",
     "scope do\n spawn work()\nend"  => "already starts",
     "scope do\n await work(0)\nend" => "matching arguments"}.each do |body, issue|
      AsyncProject.with_project("import \"./worker\"\n#{body}", {"worker" => ASYNC_WORK}) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: issue)
      end
    end
  end

  it "does not erase imported failures at launch or await" do
    {"lookup(1)" => "cannot be discarded", "await lookup(1)" => "requires match or try"}.each do |body, issue|
      main = "import \"./leaf\"\nimport \"./types\"\nscope do\n  #{body}\nend\n42"
      AsyncProject.with_project(main, {"leaf" => ASYNC_LEAF, "types" => ASYNC_ERROR}) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: issue)
      end
    end
  end

  it "rejects double and conditional moves at an imported launch" do
    worker = ASYNC_WORK.sub("work()", "work(fd : BorrowedInt32)")
    {"a = work(fd)\n b = work(fd)"  => "moved descriptor",
     "if true\n a = work(fd)\n end" => "unconditional spawn"}.each do |body, issue|
      main = "import \"./worker\"\nfun call_worker(fd : BorrowedInt32) : Int32 no alloc\n scope do\n #{body}\n 42\n end\nend"
      AsyncProject.with_project(main, {"worker" => worker}) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: issue)
      end
    end
  end

  it "does not admit a borrowed view, a handle result or a hidden allocation in a dormant worker" do
    { {ASYNC_WORK.sub("work()", "work(v : Slice(UInt8))"), "ordinary synchronous helper", "InvalidType"},
     {ASYNC_WORK.sub("Int32", "Task"), "cannot contain task", "InvalidType"},
     {ASYNC_WORK.sub("  42", "  if false\n    Array(Int32).new\n  end\n  42"), "Array", "NoAllocUnproven"},
     {ASYNC_WORK + "async def unused() : Int32\n  opaque()\nend", "unverified expression", "NoAllocUnproven"},
    }.each do |worker, issue, code|
      AsyncProject.with_project("import \"./worker\"\n42", {"worker" => worker}) do |dir, capture|
        AsyncProject.check(dir, capture.call, issue: issue, file: "worker", code: code)
      end
    end
  end
end

describe "resource access through exported async workers" do
  {"debug", "release"}.each do |mode|
    it "keeps private run slots distinct after two-word arguments in #{mode}" do
      reader = <<-ADM
        async def run(tag : Tuple(Int32, Int32), fd : BorrowedInt32) : Int32
          fd.await_bytes(1)
        end
        export async def take(fd : BorrowedInt32) : Int32 no alloc
          scope do
            await run({1, 2}, fd)
          end
        end
        ADM
      writer = reader.sub("take(", "put(").sub("fd.await_bytes(1)", "fd.await_write(42, 1)")
      main = <<-ADM
        import "./reader"
        import "./writer"
        fun exchange(input : BorrowedInt32, output : BorrowedInt32) : Int32 no alloc
          scope do
            a = take(input)
            b = put(output)
            (await a) + (await b)
          end
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>
        int main(void) {
            alarm(10);
            int p[2], q[2];
            if (pipe(p) || pipe(q)) return 1;
            if (fcntl(p[0], F_SETFL, O_NONBLOCK) || fcntl(q[1], F_SETFL, O_NONBLOCK)) return 2;
            int32_t input = p[0], output = q[1];
            unsigned char b = 41;
            if (write(p[1], &b, 1) != 1) return 3;
            struct exchange_result out;
            if (exchange(&output, &input, &out) != EXCHANGE_INVALID || out.cleanup ||
                input != p[0] || output != q[1]) return 4;
            if (exchange(&input, &output, &out) != EXCHANGE_OK || out.cleanup ||
                input != -1 || output != -1 || out.value != 42) return 5;
            if (fcntl(p[0], F_GETFD) != -1 || fcntl(q[1], F_GETFD) != -1) return 6;
            if (read(q[0], &b, 1) != 1 || b != 42 || read(q[0], &b, 1)) return 7;
            return close(p[1]) || close(q[0]);
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", main, client,
        modules: {"reader.adm" => reader, "writer.adm" => writer},
        scheduler_selectors: [396, 397, 399, 406, 417, 362, 369])
    end
  end
end
