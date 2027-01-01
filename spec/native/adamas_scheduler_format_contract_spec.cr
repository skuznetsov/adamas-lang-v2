require "../support/hosted_cleanup"

private alias FormatContract = AdamasV2::SpecSupport::HostedCleanup

private def format_source(call : String, storage = "", effect = "") : String
  <<-ADM
    fun packet() : Int32#{effect}
      #{storage}
      match #{call}
      when ok(value) then 0
      else -1
      end
    end
    ADM
end

describe "scheduler formatting contracts" do
  storage = "dst = StaticArray(UInt8, 4).uninitialized"

  it "rejects even a literal owner under a whole-invocation no alloc promise" do
    {"format(0)", "format(0.25_f32)", "format(\"\")"}.each do |call|
      FormatContract.refuse_descriptor(format_source(call, effect: " no alloc"), "allocates a ByteBuffer", "NoAllocUnproven")
    end
    hidden = <<-ADM
      fun packet() : Int32 no alloc
        if false
          match format(42)
          when ok(bytes) then bytes.size
          else -1
          end
        else
          0
        end
      end
      ADM
    FormatContract.refuse_descriptor(hidden, "allocates a ByteBuffer", "NoAllocUnproven")
    worker = "async def stable() : Int32 no alloc\n  42\nend\n"
    FormatContract.refuse_descriptor(worker + format_source("format(-42)"), "allocates a ByteBuffer", "NoAllocUnproven")
  end

  {
    {"format()", "format requires one value"},
    {"format(1, 2)", "format requires one value"},
    {"format_into(dst)", "destination and one value"},
    {"format_into(dst, 1, 2)", "destination and one value"},
    {"format_into(7, 42)", "one task-local byte buffer"},
    {"format_into(dst, true)", "requires a number or String"},
    {"format_into(dst, {1, 2})", "requires a number or String"},
  }.each do |call, reason|
    it "rejects #{call}" do
      FormatContract.refuse_descriptor(format_source(call, storage), reason)
    end
  end

  it "requires an observed result, nominal errors and an exclusive destination" do
    FormatContract.refuse_descriptor("fun packet() : Int32\n  #{storage}\n  format_into(dst, 1)\n  0\nend", "requires match or try")
    FormatContract.refuse_descriptor("fun packet() : Int32\n  format(1)\n  0\nend", "requires match or try")
    FormatContract.refuse_descriptor(format_source("format_into(dst, 42)", storage + "\nview = dst.slice").sub("then 0", "then view.size"), "while a byte slice is borrowed")
    FormatContract.refuse_descriptor(format_source("format(42)", storage), "exclusive task buffer")
    shadow = "enum BufferError\nTooSmall(n : Int32)\nend\n"
    FormatContract.refuse_descriptor(shadow + format_source("format_into(dst, 42)", storage), "built-in BufferError")
    shadow = "enum AllocationError\nInvalidSize(n : Int32)\nOutOfMemory(n : Int32)\nend\n"
    FormatContract.refuse_descriptor(shadow + format_source("format(42)"), "built-in AllocationError")
  end

  it "rechecks the destination after awaiting a value that moved it" do
    source = <<-ADM
      async def consume(b : ByteBuffer) : Int32
        b.capacity
      end
      fun convert() : Int32
        scope do
          match ByteBuffer.new(8)
          when ok(dst)
            match format_into(dst, await consume(dst.move))
            when ok(n) then n
            else -1
            end
          else -2
          end
        end
      end
      ADM
    FormatContract.refuse_descriptor(source, "moved or released")
  end

  it "preserves calls to workers named format and format_into" do
    source = <<-ADM
      async def format(n : Int32) : Int32 no alloc
        n + 1
      end
      async def format_into(n : Int32, k : Int32) : Int32 no alloc
        n + k
      end
      fun named() : Int32 no alloc
        scope do
          value = await format(40)
          await format_into(value, 1)
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct named_result out;
          return named(&out) || out.value != 42 || out.detail || out.cleanup;
      }
      C
    FormatContract.check("release", "c", source, client)
  end

  it "finishes reading the old prefix before replacing it and propagates a typed short write" do
    source = <<-ADM
      async def convert(value : Int32) : Int32 fails BufferError no alloc
        dst = StaticArray(UInt8, 2).uninitialized
        before = try format_into(dst, value)
        after = try format_into(dst, dst[0])
        before + after + dst[0] + dst[1]
      end
      fun observe(value : Int32) : Int32 no alloc
        scope do
          match await convert(value)
          when ok(n) then n
          when BufferError::TooSmall(required) then 0 - required
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct observe_result out;
          /* "9" -> byte 57 -> "57". */
          if (observe(9, &out) || out.value != 1 + 2 + '5' + '7' || out.detail || out.cleanup) return 1;
          if (observe(-99, &out) || out.value != -3 || out.detail || out.cleanup) return 2;
          return 0;
      }
      C
    FormatContract.check("release", "c", source, client)
  end

  {"debug", "release"}.each do |mode|
    it "formats Float32 and awaited Float64 with canonical zero in #{mode}" do
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/fraction_text.adm"))
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
            struct numbers_result out;
            if (numbers(0, &out) || out.value != 3 || out.detail || out.cleanup) return 1;
            if (numbers(1, &out) || out.value != 4 || out.detail || out.cleanup) return 2;
            return 0;
        }
        C
      FormatContract.check(mode, "c", source, client)
    end
  end
end

describe "scheduled format byte agreement" do
  it "matches the checked and owning spellings for subnormal, rounded and large finite values" do
    # Use an independent expected string for every byte. In particular,
    # the first two Float64 values differ in just one canonical word.
    input = <<-ADM
      async def choose(mode : Int32) : Float64
        if mode == 0
          1.0
        elsif mode == 1
          1.0000000000000002
        elsif mode == 2
          5.0e-324
        else
          1.7976931348623157e308
        end
      end
      fun floats(mode : Int32, index : Int32) : Int32
        scope do
          value = await choose(mode)
          match format(value)
          when ok(bytes)
            if bytes.size != bytes.capacity
              return -1
            end
            first = bytes[index]
            match format_into(bytes, value)
            when ok(n)
              if bytes[index] != first
                return -4
              end
              n * 256 + first
            else -2
            end
          else -3
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <string.h>
      int main(void) {
          const char *expected[] = {"1.0", "1.0000000000000002", "5.0e-324", "1.7976931348623157e+308"};
          struct floats_result out;
          for (int mode = 0; mode < 4; ++mode) {
              int n = (int)strlen(expected[mode]);
              for (int i = 0; i < n; ++i) {
                  if (floats(mode, i, &out) || out.detail || out.cleanup ||
                      out.value != n * 256 + expected[mode][i]) return 1 + mode;
              }
          }
          return 0;
      }
      C
    FormatContract.check("release", "c", input, client)
  end
end
