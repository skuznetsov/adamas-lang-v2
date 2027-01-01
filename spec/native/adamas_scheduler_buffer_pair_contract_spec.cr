require "../support/hosted_cleanup"

private def pair_call_source(operation : String, before = "", effect = "", result = "0") : String
  <<-ADM
    fun convert() : Int32#{effect}
      #{before}
      match #{operation}
      when ok(value) then #{result}
      else -1
      end
    end
    ADM
end

describe "scheduler buffer pair contracts" do
  storage = "dst = StaticArray(UInt8, 4).uninitialized"
  {"\"abc\".encode", "{0_u8, 255_u8}.copy"}.each do |call|
    it "rejects #{call} even if only a worker requires no alloc" do
      source = pair_call_source(call, result: "value.size")
      worker = "async def stable() : Int32 no alloc\n  42\nend\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(worker + source, "allocates a ByteBuffer", "NoAllocUnproven")
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(pair_call_source(call, effect: " no alloc"),
        "allocates a ByteBuffer", "NoAllocUnproven")
    end

    it "does not allocate a second store for #{call}" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(pair_call_source(call, storage), "exclusive task buffer")
    end
  end

  {"\"abc\".encode_into(dst)", "{0_u8, 255_u8}.copy_into(dst)"}.each do |call|
    it "rejects #{call} during a loan or without error observation" do
      source = pair_call_source(call, storage + "\nview = dst.slice", result: "view.size")
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "while a byte slice is borrowed")
      source = "fun convert() : Int32 no alloc\n#{storage}\n#{call}\n0\nend"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "requires match or try")
    end
  end

  {
    {"\"a\".copy_into(dst)", "initialized UInt8 array or tuple"},
    {"{0_u8, 1}.copy_into(dst)", "initialized UInt8 array or tuple"},
    {"StaticArray(Int32, 2).new(1).copy_into(dst)", "initialized UInt8 array or tuple"},
    {"{1_u8, 2_u8}.encode_into(dst)", "requires a String"},
    {"\"a\".encode_into(1)", "one task-local byte buffer"},
    {"\"a\".encode_into(dst, dst)", "one task-local byte buffer"},
    {"\"a\".encode(dst)", "takes no arguments"},
    {"dst.copy_into(dst)", "cannot be copied or captured"},
  }.each do |call, reason|
    it "rejects #{call}" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(pair_call_source(call, storage), reason)
    end
  end

  it "rejects borrowed sources and a destination captured across tasks" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      pair_call_source("view.copy_into(dst)", storage + "\nview = dst.slice"), "a byte slice cannot escape")
    source = <<-ADM
      fun packet() : Int32 no alloc
        #{storage}
        job = spawn do
          match "a".encode_into(dst)
          when ok(n) then n
          else -1
          end
        end
        job.join
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "a task-local read buffer cannot be captured")
  end

  it "distinguishes export names from fallible receiver operations" do
    source = pair_call_source("\"x\".encode_into(dst)", storage, " no alloc", "value + dst[0]")
      .sub("fun convert", "fun encode_into")
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct encode_into_result out;
        return encode_into(&out) || out.value != 121 || out.detail || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client)
  end

  it "keeps buffer errors nominal" do
    shadow = "enum BufferError\nTooSmall(n : Int32)\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      shadow + pair_call_source("\"a\".encode_into(dst)", storage), "built-in BufferError")
    shadow = "enum AllocationError\nInvalidSize(n : Int32)\nOutOfMemory(n : Int32)\nend\n"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      shadow + pair_call_source("{0_u8, 1_u8}.copy"), "built-in AllocationError")
  end

  it "rechecks ownership after evaluating the source" do
    source = <<-ADM
      async def consume(b : ByteBuffer) : String
        "changed"
      end
      fun convert() : Int32
        scope do
          match ByteBuffer.new(8)
          when ok(dst)
            match (await consume(dst.move)).encode_into(dst)
            when ok(n) then n
            else -1
            end
          else -2
          end
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "moved or released")
  end
end

describe "scheduled byte conversion across task boundaries" do
  it "propagates an observed BufferError and copies a channel payload without allocating" do
    source = <<-ADM
      async def convert(text : String) : Int32 fails BufferError no alloc
        dst = StaticArray(UInt8, 3).uninitialized
        n = try text.encode_into(dst)
        n + dst[0]
      end
      fun observe(flag : Int32) : Int32 no alloc
        scope do
          data = Channel(Tuple(UInt8, UInt8)).new(1)
          data.send({0_u8, 255_u8})
          dst = StaticArray(UInt8, 2).uninitialized
          match data.receive.copy_into(dst)
          when ok(n)
            text = "é"
            if flag == 1
              text = "é€😀"
            end
            match await convert(text)
            when ok(count) then dst[0] + dst[1] + n + count
            when BufferError::TooSmall(required) then 0 - required
            end
          else -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct observe_result out;
        if (observe(0, &out) || out.value != 255 + 2 + 2 + 195 || out.detail || out.cleanup) return 1;
        if (observe(1, &out) || out.value != -9 || out.detail || out.cleanup) return 2;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client)
  end

  it "makes old bytes unreadable after empty, shorter or failed replacement" do
    source = <<-ADM
      fun prefix(choice : Int32) : Int32 no alloc
        dst = StaticArray(UInt8, 3).uninitialized
        match "abc".encode_into(dst)
        when ok(n)
          if n != dst.capacity || dst.size != 3
            return -1
          end
        else return -2
        end
        text = ""
        if choice == 1
          text = "x"
        elsif choice == 2
          text = "xxxx"
        end
        match text.encode_into(dst)
        when ok(n) then dst[n]
        when BufferError::TooSmall(required) then dst[0]
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct prefix_result out;
        for (int i = 0; i < 3; ++i) {
          if (prefix(i, &out) != PREFIX_INVALID || out.detail != (i == 1) || out.cleanup) return i + 1;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client)
  end
end
