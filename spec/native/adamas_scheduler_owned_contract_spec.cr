require "../support/hosted_cleanup"

private def owned_source(body : String, operation = "ByteBuffer.new(n)", effect = "") : String
  <<-ADM
    fun own(feed : BorrowedInt32, n : Int32) : Int32#{effect}
      match #{operation}
      when ok(bytes)
        #{body}
      else
        -1
      end
    end
    ADM
end

describe "task-local ByteBuffer ownership" do
  {
    {"copy = bytes\ncopy.size", "cannot be copied or escape"},
    {"bytes", "cannot be copied or escape"},
    {"other = bytes.move\nbytes.size", "moved or released"},
    {"other = bytes.move\nbytes.release\nother.size", "moved or released"},
    {"bytes.release\nbytes[0]", "moved or released"},
    {"bytes.release\nbytes.release\n0", "moved or released"},
    {"bytes.release\nawait feed.read_into(bytes)", "moved or released"},
    {"bytes.release\nview = bytes.slice\nview.size", "moved or released"},
    {"view = bytes.slice\nother = bytes.move\nview.size", "while a byte slice is borrowed"},
    {"view = bytes.slice\nbytes.release\nview.size", "while a byte slice is borrowed"},
    {"view = bytes.slice\nawait feed.read_into(bytes)\nview.size", "while a byte slice is borrowed"},
    {"if n > 0\nbytes.release\nend\nbytes.size", "may have been moved or released"},
    {"while n > 0\nother = bytes.move\nbreak\nend\nbytes.size", "may have been moved or released"},
    {"n = bytes.move\nn", "move requires a fresh local"},
    {"buffer = StaticArray(UInt8, 2).uninitialized\n0", "one read buffer"},
    {"match await feed.read(n)\nwhen ok(bytes) then bytes.size\nelse -1\nend", "fresh local"},
    {"scope do\nchild = spawn do\nbytes.size\nend\nchild.join\nend", "cannot be captured"},
    {"scope do\nchild = spawn do\nview = bytes.slice\nview.size\nend\nchild.join\nend", "cannot be captured"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} (#{reason})" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(owned_source(body), reason)
    end
  end

  {"await feed.read_into(bytes)", "match \"X\".encode_into(bytes)\nwhen ok(n) then n\nelse -1\nend",
   "match format_into(bytes, n)\nwhen ok(k) then k\nelse -1\nend"}.each do |operation|
    it "G6f refuses a conditional write destination for #{operation.lines.first}" do
      body = "if n > 0\nx = bytes.move\nend\n#{operation}"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(owned_source(body), "may have been moved or released")
    end
  end

  {"ByteBuffer.new(n)", "await feed.read(n)", "await feed.read_exactly(n)"}.each do |operation|
    it "refuses #{operation} under the whole-run no alloc contract" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(owned_source("bytes.size", operation, " no alloc"),
        "allocates a ByteBuffer", "NoAllocUnproven")
    end

    it "requires observation of #{operation}" do
      source = "fun own(feed : BorrowedInt32, n : Int32) : Int32\n#{operation}\n0\nend"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "requires match or try")
    end
  end

  it "checks the whole invocation when the promise comes from another worker" do
    worker = "async def constant() : Int32 no alloc\n  42\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(worker + owned_source("bytes.size"),
      "allocates a ByteBuffer", "NoAllocUnproven")
  end

  it "requires a unique unguarded owner on the success edge" do
    {"ok", "ok(bytes) if n > 0"}.each do |pattern|
      source = owned_source("0").sub("ok(bytes)", pattern)
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "unguarded ok(name)")
    end
  end

  it "refuses a second store when the task already uses the scheduler pool" do
    source = owned_source("bytes.size").sub("match ByteBuffer", "buf = StaticArray(UInt8, 3).uninitialized\nmatch ByteBuffer")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "exclusive task buffer")
  end

  it "rejects a user-defined error in place of an intrinsic even with the same layout" do
    shadow = "enum AllocationError\nInvalidSize(n : Int32)\nOutOfMemory(n : Int32)\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(shadow + owned_source("bytes.size"), "built-in AllocationError")
    shadow = "enum ReadError\nFailed(code : Int32)\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(shadow + owned_source("bytes.size", "await feed.read(n)"), "built-in ReadError")
  end
end

describe "explicit ByteBuffer worker arguments" do
  worker = <<-ADM
    async def consume(payload : ByteBuffer) : Int32
      payload.size
    end

    ADM

  {
    {"job = consume(bytes)\nawait job", "requires an explicit move"},
    {"job = consume(bytes.move)\nbytes.size", "moved or released"},
    {"view = bytes.slice\njob = consume(bytes.move)\nview.size", "while a byte slice is borrowed"},
    {"if n > 0\njob = consume(bytes.move)\nend\nbytes.capacity", "may have been moved or released"},
    {"if n > 0 && await consume(bytes.move) > 0\nreturn 1\nend\n0", "loop test or short-circuit operand"},
    {"while await consume(bytes.move) > 0\nbreak\nend\n0", "loop test or short-circuit operand"},
    {"bytes[await consume(bytes.move)]", "moved or released"},
    {"await feed.read_into(bytes, await consume(bytes.move))", "moved or released"},
    {"view = bytes.slice(0, await consume(bytes.move))\nview.size", "while a byte slice is borrowed"},
  }.each do |body, reason|
    it "refuses #{body.lines.first} (#{reason})" do
      source = owned_source(body).sub("match ByteBuffer", "scope do\nmatch ByteBuffer") + "\nend"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(worker + source, reason)
    end
  end

  it "rejects reads through an argument already moved earlier in the call" do
    consumer = worker.sub("payload : ByteBuffer", "payload : ByteBuffer, size : Int32")
    body = "job = consume(bytes.move, bytes.size)\nawait job"
    source = owned_source(body).sub("match ByteBuffer", "scope do\nmatch ByteBuffer") + "\nend"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(consumer + source, "moved or released")
  end

  it "rejects two owned formal parameters even before a call" do
    consumer = worker.sub("payload : ByteBuffer", "payload : ByteBuffer, more : ByteBuffer")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(consumer + owned_source("bytes.size"), "only one owned buffer")
  end

  it "keeps nominal user records with this spelling copyable" do
    source = <<-ADM
      struct ByteBuffer
        def initialize(@size : Int32)
        end
        getter size : Int32
      end

      fun local_record() : Int32 no alloc
        yield_now()
        record = ByteBuffer.new(23)
        copy = record
        copy.size
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct local_record_result out = {0};
        return local_record(&out) || out.value != 23;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end
end

describe "explaining allocating reads" do
  it "shows both failure sets and keeps heap bytes outside the no alloc proof" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("owned-explain") do |dir|
      root = File.join(dir, "main.adm")
      File.write(root, File.read(File.join(__DIR__, "fixtures/hosted_scheduler/owned_io.adm")))
      snapshot = AdamasV2::SpecSupport::HostedCleanup.session(dir).run(root_path: root)
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, scheduler_explain: true)
      result = compiler.compile(snapshot, File.join(dir, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
      result.export_paths.should be_nil
      report = result.explanation.not_nil!
      report.no_alloc?.should be_false
      reads = report.awaits.select { |site| site.success_type == "ByteBuffer" }
      reads.size.should eq(2)
      reads.map(&.error_type).should eq(["AllocationError | ExactReadError", "AllocationError | ReadError"])
      reads.each do |site|
        site.decision.should eq("io")
        site.reason.should contain("allocates")
      end
    end
  end
end

describe "G6g buffer destinations after a non-local exit" do
  it "refuses a refill if cancellation can bypass a move or preserve it" do
    {"if n > 0\nscope.cancel\nend\nother = bytes.move",
     "if n > 0\nother = bytes.move\nscope.cancel\nend"}.each do |arm|
      source = owned_source("scope do\n#{arm}\nend\nawait feed.read_into(bytes)")
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "may have been moved or released")
    end
  end

  it "keeps a transferred allocation inside the invocation-wide no alloc check" do
    body = "while true\nscope do\nother = bytes.move\nbreak\nend\nend\n0"
    source = owned_source(body, effect: " no alloc")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "allocates a ByteBuffer", "NoAllocUnproven")
  end
end
