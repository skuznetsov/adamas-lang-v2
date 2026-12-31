require "../support/hosted_cleanup"

private alias ParseContract = AdamasV2::SpecSupport::HostedCleanup

private def parse_fixture(name : String) : String
  File.read(File.join(__DIR__, "fixtures/hosted_scheduler", name))
end

describe "scheduled numeric input contracts" do
  {"debug", "release"}.each do |mode|
    it "reads only the borrowed extent, preserving midpoint ties and late digits in #{mode}" do
      ParseContract.check(mode, "c", parse_fixture("parse_borrowed.adm"), parse_fixture("parse_borrowed.c"),
        scheduler_selectors: [] of Int32)
    end

    it "transports a nonliteral Float64 through try and await and renders all 24 bytes in #{mode}" do
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
            struct decimal_result r;
            const char expected[] = "-1.7976931348623157e+308";
            for (int i = 0; i < 24; ++i)
                if (decimal(i, &r) || r.value != expected[i] || r.detail || r.cleanup) return i + 1;
            return 0;
        }
        C
      ParseContract.check(mode, "c", parse_fixture("decimal_conversion.adm"), client, scheduler_selectors: [] of Int32)
    end
  end

  it "parses the exact prefix and formats it in place under native and replay heap observation" do
    ParseContract.check("release", "c", parse_fixture("parse_stream.adm"), parse_fixture("parse_stream.c"),
      scheduler_selectors: [] of Int32, replay: true, compare_native: true,
      interposer: File.join(__DIR__, "fixtures/hosted_scheduler/heap_observe.c"))
  end

  it "propagates slice errors through local and imported synchronous helpers without escaping the loan" do
    root = <<-ADM
      import "./numbers"
      fun field(input : BorrowedBytes) : Int32 no alloc
        match decode(input.slice(1))
        when ok(n) then n
        when ParseError::Invalid(i) then 100 + i
        when ParseError::Overflow(i) then 200 + i
        when ParseError::Underflow(i) then 300 + i
        end
      end
      ADM
    decoder = <<-ADM
      export def decode(bytes : Slice(UInt8)) : Int32 fails ParseError no alloc
        try parse_int(bytes)
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct field_result r;
          if (field((const uint8_t *)"=42", 3, &r) || r.value != 42) return 1;
          if (field((const uint8_t *)"=4?", 3, &r) || r.value != 101) return 2;
          if (field((const uint8_t *)"=2147483648", 11, &r) || r.value != 209) return 3;
          return 0;
      }
      C
    local = decoder.sub("export def", "def") + "\n" + root.lines[1..].join('\n')
    ParseContract.check("release", "c", local, client, scheduler_selectors: [] of Int32)
    ParseContract.check("release", "c", root, client, modules: {"numbers.adm" => decoder}, scheduler_selectors: [] of Int32)
  end

  it "keeps an owned slice live during parsing and observes the propagated failure through await" do
    source = <<-ADM
      async def read_value(text : String) : Int32 fails ParseError
        match text.encode
        when ok(buf)
          try parse_int(buf.slice(1))
        else -1
        end
      end
      fun inspect_field() : Int32
        scope do
          match await read_value("=42!")
          when ok(n) then n
          when ParseError::Invalid(i) then 100 + i
          else -2
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct inspect_field_result r;
          return inspect_field(&r) || r.value != 102 || r.detail || r.cleanup;
      }
      C
    ParseContract.check("release", "c", source, client)
  end

  it "checks unused helpers without publishing dead literal references" do
    source = <<-ADM
      def unused(input : Slice(UInt8)) : Int32 no alloc
        match parse_float("2.5")
        when ok(x) then 1
        else -1
        end
      end
      fun score() : Int32 no alloc
        42
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct score_result r;
          return score(&r) || r.value != 42 || r.detail || r.cleanup;
      }
      C
    ParseContract.check("release", "c", source, client, scheduler_selectors: [] of Int32)
    ParseContract.refuse_descriptor(source.sub(%q(parse_float("2.5")), "parse_float(1)"), "requires String or Slice(UInt8)")
  end

  it "checks decoded UTF-8 and escape bytes even when a literal resembles an IR instruction" do
    source = <<-'ADM'
      async def token(kind : Int32) : String no alloc
        if kind == 0
          "42é"
        elsif kind == 1
          "3\\4"
        elsif kind == 2
          "98\""
        else
          "7 @ call asm "
        end
      end

      fun decode(k : Int32) : Int32 no alloc
        scope do
          match parse_int(await token(k))
          when ok(n) then -2
          when ParseError::Invalid(i) then i
          else -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct decode_result r;
          for (int i = 0; i < 4; ++i)
              if (decode(i, &r) || r.value != (i % 2 ? 1 : 2)) return i + 1;
          return 0;
      }
      C
    ParseContract.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "requires exactly one text or byte view and an observed nominal outcome" do
    source = "fun digits() : Int32 no alloc\n match CALL\n when ok(n) then 1\n else 0\n end\nend\n"
    {"parse_int", "parse_float"}.each do |name|
      {"()", "(\"1\", \"2\")"}.each do |args|
        ParseContract.refuse_descriptor(source.sub("CALL", name + args), "requires one input")
      end
      {"(42)", "(true)", "({1_u8, 2_u8})"}.each do |args|
        ParseContract.refuse_descriptor(source.sub("CALL", name + args), "requires String or Slice(UInt8)")
      end
      call = "#{name}(\"0\")"
      ParseContract.refuse_descriptor("fun bad() : Int32 no alloc\n #{call}\n 0\nend", "requires match or try")
      shadow = "enum ParseError\nInvalid(i : Int32)\nOverflow(i : Int32)\nUnderflow(i : Int32)\nend\n"
      ParseContract.refuse_descriptor(shadow + source.sub("CALL", call), "requires the built-in ParseError")
    end
  end

  it "does not allow a captured loan or an allocating operand to hide behind a parser" do
    source = <<-ADM
      fun bad() : Int32 no alloc
        dst = StaticArray(UInt8, 8).uninitialized
        view = dst.slice
        scope do
          child = spawn do
            match parse_int(view)
            when ok(n) then n
            else -1
            end
          end
          child.join
        end
      end
      ADM
    ParseContract.refuse_descriptor(source, "cannot be captured")
    owned = <<-ADM
      fun bad() : Int32 no alloc
        match format(42)
        when ok(b)
          match parse_int(b.slice)
          when ok(n) then n
          else -1
          end
        else -2
        end
      end
      ADM
    ParseContract.refuse_descriptor(owned, "allocates a ByteBuffer", "NoAllocUnproven")
    {"other = b.move", "b.release"}.each do |operation|
      invalid = owned.sub(" no alloc", "").sub("match parse_int", "#{operation}\n    match parse_int")
      ParseContract.refuse_descriptor(invalid, "moved or released")
    end
  end

  it "requires try to propagate the declared failure type" do
    source = <<-ADM
      async def mismatched(text : String) : Float64 fails BufferError no alloc
        try parse_float(text)
      end
      fun parse_result() : Int32 no alloc
        scope do
          match await mismatched("3.5")
          when ok(n) then 1
          else 0
          end
        end
      end
      ADM
    ParseContract.refuse_descriptor(source, "expected BufferError")
  end
end

describe "parser literal IR proof" do
  {"aarch64-apple-darwin25.6.0", "aarch64-unknown-linux-gnu", "x86_64-unknown-linux-gnu"}.each do |target|
    it "admits only the decoded immutable bytes and their unique local use on #{target}" do
      profile = AdamasV2::SchedulerHostEffects.new(false, false, false, false, literals: {"42" => 1})
      ir = <<-'IR'
        @ad_parse_text_1 = internal constant [2 x i8] c"42", align 1
        define internal void @ad_parse_string() #0 {
          %1 = alloca ptr, align 8
          store ptr @ad_parse_text_1, ptr %1, align 8
          ret void
        }
        attributes #0 = { noinline nounwind sspreq }
        IR
      if target == AdamasV2::SchedulerKernel::LINUX_X86_64
        ir = ir.sub(", align 1", %q(, section ".rodata.ad_parse_text_1", align 1))
        profile.failure(ir.sub(".rodata", ".data"), target: target).should_not be_nil
      end
      check = ->(text : String) { profile.failure(text, target: target) }
      check.call(ir).should be_nil
      check.call(ir.sub("42", "43")).should_not be_nil
      check.call(ir.sub("[2 x i8]", "[3 x i8]")).should_not be_nil
      check.call(ir.sub("internal constant", "external constant")).should_not be_nil
      check.call(ir.sub("constant", "global")).should_not be_nil
      check.call(ir.sub("ad_parse_string", "ad_step")).should_not be_nil
      check.call(ir.sub("text_1,", "text_10,")).should_not be_nil
      check.call(ir.sub("ptr %1,", "ptr @external,")).should_not be_nil
      check.call(ir.lines.reject(&.includes?("store ptr")).join('\n')).should_not be_nil
      check.call(ir.sub("ret void", "call void @external()\n  ret void")).should_not be_nil
      check.call(ir.sub("ret void", "store ptr @ad_parse_text_1, ptr %1, align 8\n  ret void")).should_not be_nil
      AdamasV2::SchedulerHostEffects.new(false, false, false, false).failure(ir, target: target).should_not be_nil
    end
  end
end
