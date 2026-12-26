require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private MATCH_BORROWED_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private MATCH_BORROWED_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def with_match_borrowed_product(source : String, mode : String = "debug", &) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("match-borrowed") do |directory|
    root = File.join(directory, "main.adm")
    output = File.join(directory, "product")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: directory, workspace_id: "match-borrowed", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      experimental_adamas: true,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1,
        max_file_bytes: 16_384_i64, max_aggregate_bytes: 16_384_i64,
        parse_budget: AdamasV2::ParseBudget.new,
      ),
    )
    product = AdamasV2::ProductCompiler.new(
      session: session,
      native_compiler: AdamasV2::NativeSliceCompiler.new(MATCH_BORROWED_MANIFEST),
    ).compile(root_path: root, output_directory: output, target: MATCH_BORROWED_TARGET, mode: mode)
    unless product.compiled?
      File.exists?(output).should be_false
      File.symlink?(output).should be_false
      Dir.glob(File.join(directory, ".product.adamas-native-*")).should be_empty
    end
    yield product, directory
  end
end

private def run_match_borrowed_client(paths, directory : String, source : String) : Nil
  manifest = JSON.parse(File.read(MATCH_BORROWED_MANIFEST))
  sdk = manifest["sdk"]
  host = File.join(directory, "host.c")
  executable = File.join(directory, "host")
  File.write(host, source)
  arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path=")) +
              ["-std=c11", "-Wall", "-Wextra", "-Werror", "-I", File.dirname(paths[:header_path]),
               host, paths[:object_path], "-o", executable]
  log = IO::Memory.new
  status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments,
    env: {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s},
    output: log, error: log)
  status.success?.should be_true, log.to_s
  log = IO::Memory.new
  status = Process.run(executable, output: log, error: log)
  status.success?.should be_true, "client exited #{status.exit_code}: #{log}"
  log.to_s.should eq("")
end

private MATCH_BORROWED_READ = <<-ADM
  enum ReadError
    Short
  end

  def read_word(bytes : BorrowedBytes) : UInt32 fails ReadError
    try bytes.read_u16_be(bytes.start, ReadError::Short)
  end
  ADM

describe "Native Adamas match with borrowed bytes" do
  it "lowers bound success names in comparison chains in guards and bodies" do
    source = <<-ADM
      enum ReadError
        Short
      end
      def read(n : Int32) : Int32 fails ReadError
        n
      end
      fun classify(n : Int32) : Int32
        match read(n)
        when ok(v) if 0 < v < 10
          if 2 < v < 8
            1
          else
            2
          end
        when ok(v) then v
        when ReadError::Short then -1
        end
      end
      ADM
    with_match_borrowed_product(source) do |product, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                        product.snapshot.diagnostics.first?.try(&.message)
      run_match_borrowed_client(product.native_result.not_nil!.export_paths.not_nil!, directory, <<-C)
        #include "scalar_export.h"
        int main(void) {
          if (classify(-2) != -2) return 1;
          if (classify(1) != 2) return 2;
          if (classify(5) != 1) return 3;
          if (classify(9) != 2) return 4;
          return classify(10) != 10;
        }
        C
    end
  end

  {"debug", "release"}.each do |mode|
    it "dispatches the read result and unsigned word values through a C client in #{mode}" do
      source = MATCH_BORROWED_READ + <<-ADM

        fun classify_word(bytes : BorrowedBytes) : UInt32
          match read_word(bytes)
          when ok(word)
            match word
            when 0_u32 then 10_u32
            when 32768_u32, 65535_u32 then 20_u32
            else
              30_u32
            end
          when ReadError::Short then 40_u32
          end
        end
        ADM
      with_match_borrowed_product(source, mode) do |product, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                          product.snapshot.diagnostics.first?.try(&.message)
        run_match_borrowed_client(product.native_result.not_nil!.export_paths.not_nil!, directory, <<-C)
          #include "scalar_export.h"
          #include <stddef.h>
          int main(void) {
            const uint8_t words[] = {0, 0, 0x80, 0, 0xff, 0xff, 0x12, 0x34};
            if (classify_word(NULL, 0) != 40) return 1;
            if (classify_word(NULL, 8) != 40) return 2;
            if (classify_word(words, 1) != 40) return 3;
            if (classify_word(words, 2) != 10) return 4;
            if (classify_word(words + 2, 2) != 20) return 5;
            if (classify_word(words + 4, 2) != 20) return 6;
            return classify_word(words + 6, 2) != 30;
          }
          C
      end
    end

    it "preserves unsigned 64-bit boundaries and evaluates only the selected arm in #{mode}" do
      source = <<-ADM
        fun next_number(n : UInt64) : UInt64
          match n
          when 18446744073709551615_u64 then 42_u64
          when 9223372036854775808_u64 then 11_u64
          else
            n + 1_u64
          end
        end
        ADM
      with_match_borrowed_product(source, mode) do |product, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                          product.snapshot.diagnostics.first?.try(&.message)
        run_match_borrowed_client(product.native_result.not_nil!.export_paths.not_nil!, directory, <<-C)
          #include "scalar_export.h"
          int main(void) {
            if (next_number(0) != 1) return 1;
            if (next_number(UINT64_C(9223372036854775808)) != 11) return 2;
            if (next_number(UINT64_MAX - 1) != UINT64_MAX) return 3;
            /* Evaluating the else arm here would overflow. */
            return next_number(UINT64_MAX) != 42;
          }
          C
      end
    end
  end

  it "refuses a take inside a match arm" do
    source = MATCH_BORROWED_READ + <<-ADM

      def invalid(bytes : BorrowedBytes) : UInt32 fails ReadError
        match true
        when true
          word, _ = try bytes.take_u16_be(ReadError::Short)
          word
        when false then 0_u32
        end
      end

      fun classify_word(bytes : BorrowedBytes) : UInt32
        handle(invalid(bytes), on(ReadError::Short, 40_u32))
      end
      ADM
    with_match_borrowed_product(source) do |product, _|
      product.compiled?.should be_false
      diagnostic = product.native_result.try(&.diagnostic).try(&.message) ||
                   product.snapshot.diagnostics.first?.try(&.message) || ""
      diagnostic.should contain("take_u16_be")
    end
  end

  it "refuses a match subject that reads a consumed view" do
    source = MATCH_BORROWED_READ + <<-ADM

      def invalid(bytes : BorrowedBytes) : UInt32 fails ReadError
        word, _ = try bytes.take_u16_be(ReadError::Short)
        match read_word(bytes)
        when ok(value) then value
        when ReadError::Short then word
        end
      end

      fun classify_word(bytes : BorrowedBytes) : UInt32
        handle(invalid(bytes), on(ReadError::Short, 40_u32))
      end
      ADM
    with_match_borrowed_product(source) do |product, _|
      product.compiled?.should be_false
      diagnostic = product.native_result.try(&.diagnostic).try(&.message) ||
                   product.snapshot.diagnostics.first?.try(&.message) || ""
      diagnostic.should contain("take_u16_be")
    end
  end
end

describe "Native Adamas match receiver scope" do
  it "does not let a success binding read the size of a shadowed remainder" do
    source = MATCH_BORROWED_READ + <<-ADM

      def read(x : UInt32) : UInt32 fails ReadError
        x
      end
      def parse(b : BorrowedBytes) : UInt32 fails ReadError
        word, rest = try b.take_u16_be(ReadError::Short)
        match read(word)
        when ok(rest)
          if rest.size == ByteCount.new(0_u64)
            1_u32
          else
            3_u32
          end
        else 2_u32
        end
      end
      fun probe(b : BorrowedBytes) : UInt32
        handle(parse(b), on(ReadError::Short, 0_u32))
      end
      ADM
    with_match_borrowed_product(source) do |product, _|
      product.compiled?.should be_false
      diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      diagnostic.message.should contain("size requires a BorrowedBytes receiver")
    end
  end

  it "binds the successful byte count of a fallible helper" do
    source = MATCH_BORROWED_READ + <<-ADM

      def count(b : BorrowedBytes) : ByteCount fails ReadError
        b.size
      end
      fun classify_count(b : BorrowedBytes) : UInt32
        match count(b)
        when ok(n)
          if n == ByteCount.new(2_u64)
            42_u32
          else
            0_u32
          end
        when ReadError::Short then 3_u32
        end
      end
      ADM
    with_match_borrowed_product(source) do |product, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                        product.snapshot.diagnostics.first?.try(&.message)
      run_match_borrowed_client(product.native_result.not_nil!.export_paths.not_nil!, directory, <<-C)
        #include "scalar_export.h"
        int main(void) {
          const uint8_t bytes[] = {1, 2};
          return classify_count(bytes, 2) != 42 || classify_count(bytes, 1) != 0;
        }
        C
    end
  end
end

describe "Native Adamas match with private payloads and borrowed reads" do
  {"debug", "release"}.each do |mode|
    it "keeps a unit read failure distinct from a successful UInt32 field in #{mode}" do
      source = MATCH_BORROWED_READ + <<-ADM

        enum Packet
          Word(n : UInt32)
          Empty
        end
        fun inspect_word(bytes : BorrowedBytes) : UInt32
          packet = match read_word(bytes)
          when ok(n) then Packet::Word(n)
          when ReadError::Short then Packet::Empty
          end
          match packet
          when Packet::Word(n) if n > 32767_u32 then n
          when Packet::Word(_) then 41_u32
          when Packet::Empty then 42_u32
          end
        end
        ADM
      with_match_borrowed_product(source, mode) do |product, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                          product.snapshot.diagnostics.first?.try(&.message)
        run_match_borrowed_client(product.native_result.not_nil!.export_paths.not_nil!, directory, <<-C)
          #include "scalar_export.h"
          int main(void) {
            const uint8_t words[] = {0xff, 0xff, 0, 1};
            if (inspect_word(words, 1) != 42) return 1;
            if (inspect_word(words, 2) != 65535) return 2;
            return inspect_word(words + 2, 2) != 41;
          }
          C
      end
    end
  end
end
