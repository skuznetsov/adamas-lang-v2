require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"
require "../support/native_instance_bridge"

private MATRIX_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private MATRIX_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def with_matrix_product(source : String, extension : String = "adm", *, mode : String = "debug", helper : String? = nil, &) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-product-matrix") do |directory|
    root = File.join(directory, "main.#{extension}")
    output = File.join(directory, "product")
    File.write(root, source + "\n")
    File.write(File.join(directory, "helper.cr"), helper) if helper
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: directory, workspace_id: "product-matrix", resolution_root_id: "matrix-root"
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      experimental_adamas: extension == "adm",
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 5, max_require_edges: 4, max_dependency_depth: 4,
        max_file_bytes: 16_384_i64, max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new
      )
    )
    native = AdamasV2::NativeSliceCompiler.new(MATRIX_MANIFEST)
    product = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
      root_path: root, output_directory: output, target: MATRIX_TARGET, mode: mode
    )
    unless product.compiled?
      File.exists?(output).should be_false
      File.symlink?(output).should be_false
      Dir.glob(File.join(directory, ".product.adamas-native-*")).should be_empty
    end
    yield product, native, directory
  end
end

private def run_matrix_product(path : String, expected : String) : Nil
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(path, output: stdout, error: stderr).success?.should be_true, stderr.to_s
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
end

private def check_matrix_value(source : String, expected : Int32, extension : String = "adm", *, mode : String = "debug", helper : String? = nil) : Nil
  with_matrix_product(source, extension, mode: mode, helper: helper) do |product, native, directory|
    product.snapshot.readiness.ready_for_semantic_phase?.should be_true, product.snapshot.diagnostics.first?.try(&.message)
    product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    run_matrix_product(product.native_result.not_nil!.executable_path.not_nil!, "")
    # The product entry discards the value. Replay the same snapshot with the observing entry.
    harness = native.compile(product.snapshot, File.join(directory, "harness"), MATRIX_TARGET, mode, true)
    harness.success?.should be_true, harness.diagnostic.try(&.message)
    run_matrix_product(harness.executable_path.not_nil!, "VALUE #{expected}\n")
  end
end

describe "ProductCompiler contract profile isolation" do
  it "keeps explicitly declared functions callable in both profiles" do
    source = <<-CR
      def requires(x : Int32) : Int32
        x + 1
      end
      def ensures(x : Int32) : Int32
        x + 1
      end
      def invariant(x : Int32) : Int32
        x + 1
      end
      def old(x : Int32) : Int32
        x + 1
      end
      requires(ensures(invariant(old(38))))
      CR
    check_matrix_value(source, 42, "cr")
    check_matrix_value(source, 42, "adm")
  end
end

describe "ProductCompiler local compound assignment" do
  {
    {"cr", "y = 2\ny += 1\ny", "y = 2\ny = y + 1\ny", 3},
    {"cr", "def change\n y = 2\n y -= 1\n y\nend\nchange()", "def change\n y = 1\n y\nend\nchange()", 1},
    {"adm", "y = 2\ny *= 3\ny", "y = 2\ny = y * 3\ny", 6},
  }.each do |extension, compound, control, expected|
    it "preserves the .#{extension} local update yielding #{expected}" do
      check_matrix_value(control, expected, extension)
      check_matrix_value(compound, expected, extension)
    end
  end

  it "executes a local update inside a hosted function through its C header" do
    source = "fun adamas_compound_probe() : Int32\n y = 2\n y *= 3\n y\nend"
    with_matrix_product(source) do |product, _, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      paths = product.native_result.not_nil!.export_paths.not_nil!
      manifest = JSON.parse(File.read(MATRIX_MANIFEST))
      sdk = manifest["sdk"]
      host = File.join(directory, "host.c")
      File.write(host, <<-'HOST')
        #include <stdio.h>
        #include "scalar_export.h"
        int main(void) { printf("VALUE %d\n", adamas_compound_probe()); return 0; }
        HOST
      executable = File.join(directory, "host")
      arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path=")) +
                  ["-I", File.dirname(paths[:header_path]), host, paths[:object_path], "-o", executable]
      log = IO::Memory.new
      status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments,
        env: {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s},
        output: log, error: log)
      status.success?.should be_true, log.to_s
      run_matrix_product(executable, "VALUE 6\n")
    end
  end

  it "refuses nonlocal targets and unsupported operators without publication" do
    {"factory().depth += 1", "y = 8\ny //= 2\ny"}.each do |source|
      with_matrix_product(source, "cr") do |product|
        product.compiled?.should be_false
        if native = product.native_result
          native.diagnostic.not_nil!.code.invalid_scalar_tree?.should be_false
        else
          product.snapshot.diagnostics.should_not be_empty
        end
      end
    end
  end

  it "resolves an updating helper from a required source file" do
    check_matrix_value("require \"./helper\"\nchange()", 3, "cr",
      helper: "def change\n y = 2\n y += 1\n y\nend\n")
  end
end

private ADAMAS_MATRIX_ID    = "def id(value : type T) -> T; value; end\n"
private ADAMAS_MATRIX_SPARE = "def spare() : Int32 fails Int32; 7_i32; end\n"

private def check_matrix_refusal(source : String, code : AdamasV2::NativeDiagnosticCode, message : String, fragment : String) : Nil
  with_matrix_product(source) do |product|
    product.snapshot.readiness.ready_for_semantic_phase?.should be_true, product.snapshot.diagnostics.first?.try(&.message)
    product.compiled?.should be_false, source
    diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    diagnostic.code.should eq(code), diagnostic.message
    source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32).should eq(fragment), diagnostic.message
    diagnostic.message.should contain(message)
  end
end

describe "ProductCompiler call graph compatibility" do
  {
    {"concrete", "def answer() : Int32; 41_i32; end\n", "answer()"},
    {"generic", ADAMAS_MATRIX_ID, "id(41_i32)"},
    {"qualified", "def answer() : ::Int32; 41_i32; end\n", "answer()"},
    {"static method", "class Pair; def self.first(x : ::Int32) : ::Int32; x; end; end\n", "Pair.first(41_i32)"},
    {"qualified calling a generic", ADAMAS_MATRIX_ID + "def answer(x : ::Int32) : ::Int32; id(x); end\n", "answer(41_i32)"},
  }.each do |label, definitions, root|
    it "preserves the #{label} result beside an unused typed failure" do
      check_matrix_value(definitions + root, 41)
      check_matrix_value(ADAMAS_MATRIX_SPARE + definitions + root, 41)
      check_matrix_value(definitions + ADAMAS_MATRIX_SPARE + root, 41, mode: "release")
    end
  end

  it "checks an unused failure channel and its transitive dependencies before graph publication" do
    helper = "def read() : Int32 fails Int32; fail => 3_i32; end\n"
    propagator = "def spare() : Int32 fails Int32; try read(); end\n"
    check_matrix_value(ADAMAS_MATRIX_ID + helper + propagator + "id(41_i32)", 41)
  end

  it "admits a local update in an ordinary helper reached only from a fallible body" do
    helper = "def change() : Int32\n y = 2\n y += 1\n y\nend\n"
    spare = "def spare() : Int32 fails Bool; change(); end\n"
    check_matrix_value(ADAMAS_MATRIX_ID + helper + spare + "id(41_i32)", 41)
  end

  it "rejects a nested failure declaration before graph selection" do
    nested = "class Pair\n def self.bad() : Int32 fails Int32\n  fail => true\n end\nend\n"
    with_matrix_product(ADAMAS_MATRIX_ID + nested + "id(41_i32)") do |product|
      product.compiled?.should be_false
      product.native_result.should be_nil
      product.snapshot.diagnostics.any? { |issue| issue.message.includes?("requires a concrete root 'def'") }.should be_true
    end
  end

  {
    {"wrong payload", "def spare() : Int32 fails Bool; fail => 41_i32; end\nid(41_i32)", AdamasV2::NativeDiagnosticCode::InvalidType, "'fail =>' requires an error value of type Bool", "41_i32"},
    {"unsupported channel", "def spare() : Int32 fails String; 2; end\nid(41_i32)", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, "expected Int32, Bool, a declared error enum or a union of declared error enums", "String"},
    {"invalid transitive dependency", "def ordinary() : Int32; true; end\ndef spare() : Int32 fails Bool; ordinary(); end\nid(41_i32)", AdamasV2::NativeDiagnosticCode::InvalidType, "function body result differs", "true"},
    {"collision", "def id() : Int32 fails Bool; 1; end\nid(41_i32)", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, "require unique root function names", "id"},
    {"shadow", "struct Int32; end\n" + ADAMAS_MATRIX_SPARE + "id(41_i32)", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, "typed failure error type requires an unshadowed builtin Int32", "Int32"},
    {"graph to failure", ADAMAS_MATRIX_SPARE + "id(spare())", AdamasV2::NativeDiagnosticCode::InvalidType, "Graph callers have no such channel", "spare()"},
    {"graph try", ADAMAS_MATRIX_SPARE + "def answer() : ::Int32; try spare(); end\nanswer()", AdamasV2::NativeDiagnosticCode::InvalidType, "'try' requires an enclosing function with a typed error channel", "try spare()"},
    {"failure to generic", "def spare() : Int32 fails Bool; id(1); end\nid(41_i32)", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, "generic call 'id' is outside the concrete typed failure profile", "id(1)"},
  }.each do |label, tail, code, message, span|
    it "blocks #{label} before graph publication" do
      check_matrix_refusal(ADAMAS_MATRIX_ID + tail, code, message, span)
    end
  end
end

private MATRIX_LEFT_ERROR    = "enum LeftError\n Bad = 1\nend\n"
private MATRIX_RIGHT_ERROR   = "enum RightError\n Bad = 1\nend\n"
private MATRIX_ERROR_TYPES   = MATRIX_LEFT_ERROR + MATRIX_RIGHT_ERROR
private MATRIX_ERROR_HELPERS = <<-ADM
  def left(x : Int32) : Int32 fails LeftError
    if x == 0
      fail => LeftError::Bad
    end
    x
  end

  def both(x : Int32) -> Int32 fails RightError | LeftError
    if x < 0
      fail => RightError::Bad
    end
    try left(x)
  end

  ADM

private MATRIX_ERROR_SOURCE = MATRIX_ERROR_TYPES + MATRIX_ERROR_HELPERS
private MATRIX_STATUS_ARMS  = "status(LeftError::Bad, 7), status(RightError::Bad, 8)"

private def matrix_status_export(arms : String) : String
  "fun outcome(x : Int32) : Int32\n  export_result(both(x), #{arms})\nend"
end

private def check_mapped_client(paths, directory : String, extension : String, left_code : Int32) : Nil
  check_matrix_client(paths, directory, extension, <<-HOST)
    #include "scalar_export.h"
    int main(void) {
      int32_t value = 123;
      if (OUTCOME_OK != 0 || OUTCOME_INVALID_ARGUMENT != -1 ||
          OUTCOME_LEFT_ERROR_BAD != #{left_code} || OUTCOME_RIGHT_ERROR_BAD != 8) return 1;
      if (outcome(0, &value) != #{left_code} || value != 123) return 2;
      if (outcome(-1, &value) != 8 || value != 123) return 3;
      if (outcome(#{left_code}, &value) != 0 || value != #{left_code}) return 4;
      if (outcome(0, 0) != -1 || outcome(7, 0) != -1) return 5;
      return 0;
    }
    HOST
end

private def check_matrix_client(paths, directory : String, extension : String, source : String) : Nil
  manifest = JSON.parse(File.read(MATRIX_MANIFEST))
  sdk = manifest["sdk"]
  host = File.join(directory, "host.#{extension}")
  File.write(host, source)
  executable = File.join(directory, "host-#{extension}")
  flags = extension == "cpp" ? ["-std=c++17"] : ["-std=c11"]
  arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path=")) +
              flags + ["-Wall", "-Wextra", "-Werror", "-I", File.dirname(paths[:header_path]), host, paths[:object_path], "-o", executable]
  log = IO::Memory.new
  status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments,
    env: {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s},
    output: log, error: log)
  status.success?.should be_true, log.to_s
  run_matrix_product(executable, "")
end

describe "ProductCompiler declared failure boundary" do
  it "checks named error sets beside a generic graph entry" do
    check_matrix_value(ADAMAS_MATRIX_ID + MATRIX_ERROR_SOURCE + "id(41_i32)", 41)
  end

  it "keeps unrelated enum declaration barriers in a mixed generic project" do
    other = "enum Foreign\n  Tag\nend\n"
    check_matrix_refusal(ADAMAS_MATRIX_ID + MATRIX_ERROR_SOURCE + other + "id(41_i32)",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, "cannot model enum 'Foreign' declaration effects", "Foreign")
  end

  it "keeps user-defined handle and export_result callable next to fails" do
    check_matrix_value(MATRIX_ERROR_SOURCE + <<-ADM, 42)
      def handle(x : Int32) : Int32
        x + 1
      end
      def export_result(x : Int32) : Int32
        x + 1
      end
      export_result(handle(40))
      ADM
  end

  it "refuses a call back into a mapped C entry at the source call" do
    source = MATRIX_ERROR_SOURCE + "def recurse() : Int32 fails LeftError; outcome(0); end\n" + matrix_status_export(MATRIX_STATUS_ARMS)
    check_matrix_refusal(source, AdamasV2::NativeDiagnosticCode::InvalidType, "a status-mapped C entry cannot be called as a scalar helper", "outcome(0)")
  end

  {"debug", "release"}.each do |mode|
    it "executes only the selected arm across widening and nested recovery in #{mode}" do
      source = MATRIX_ERROR_SOURCE + <<-ADM
        def recover(x : Int32) : Int32
          handle(both(x), on(LeftError::Bad, 41), on(RightError::Bad, 42))
        end

        def primitive(ok : Bool) : Int32 fails Bool
          if ok
            3
          else
            fail => false
          end
        end

        def overflow() : Int32
          2147483647 + 1
        end

        one = handle(both(0), on(RightError::Bad, overflow()), on(LeftError::Bad, recover(-1)))
        two = handle(both(7), on(LeftError::Bad, overflow()), on(RightError::Bad, overflow()))
        three = handle(primitive(true), overflow())
        four = handle(primitive(false), recover(0))
        one * 10000 + two * 1000 + three * 100 + four
        ADM
      check_matrix_value(source, 427341, mode: mode)
    end

    it "allows contracted C entries to use getter-only stack objects in #{mode}" do
      source = <<-ADM
        class LocalPair
          def initialize(@first : Int32, @second : Int32)
          end
          def read() : Int32
            @first
          end
        end
        fun checked_pair(x : Int32) : Int32 no alloc
          requires(x >= 0)
          ensures(result == old(x))
          item = LocalPair.new(x, 1)
          item.read()
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        paths = product.native_result.not_nil!.export_paths.not_nil!
        check_matrix_client(paths, directory, "c", <<-HOST)
          #include "scalar_export.h"
          int main(void) { return checked_pair(42) == 42 ? 0 : 1; }
          HOST
      end
    end

    it "returns typed errors from a no raise C entry without writing the result in #{mode}" do
      source = MATRIX_ERROR_SOURCE + <<-ADM
        fun outcome(x : Int32) : Int32 no raise
          export_result(both(x), #{MATRIX_STATUS_ARMS})
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        paths = product.native_result.not_nil!.export_paths.not_nil!
        check_mapped_client(paths, directory, "c", 7)
        check_mapped_client(paths, directory, "cpp", 7)
      end
    end

    it "checks contracted C entries after null validation and only on mapped success in #{mode}" do
      source = MATRIX_ERROR_SOURCE + <<-ADM
        fun outcome(x : Int32) : Int32 no alloc
          requires(x >= -1)
          ensures(x > 0 && result == old(x))
          export_result(both(x), #{MATRIX_STATUS_ARMS})
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        paths = product.native_result.not_nil!.export_paths.not_nil!
        check_mapped_client(paths, directory, "c", 7)
        check_matrix_client(paths, directory, "cpp", <<-HOST)
          #include "scalar_export.h"
          int main() { return outcome(-2, nullptr) == -1 ? 0 : 1; }
          HOST
      end
    end

    it "maps private errors to stable C and C++ statuses and writes only success in #{mode}" do
      {
        {MATRIX_ERROR_TYPES, 7},
        {MATRIX_RIGHT_ERROR + MATRIX_LEFT_ERROR, 7},
        {MATRIX_ERROR_TYPES, 11},
      }.each do |types, code|
        source = types + MATRIX_ERROR_HELPERS + matrix_status_export(MATRIX_STATUS_ARMS.sub(", 7)", ", #{code})"))
        with_matrix_product(source, mode: mode) do |product, _, directory|
          product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
          paths = product.native_result.not_nil!.export_paths.not_nil!
          {"c", "cpp"}.each { |extension| check_mapped_client(paths, directory, extension, code) }
        end
      end
    end
  end

  {
    {"a missing variant", "handle(both(1), on(LeftError::Bad, 2))", "handler must cover every variant"},
    {"a repeated variant", "handle(both(1), on(LeftError::Bad, 2), on(LeftError::Bad, 3))", "duplicate error variant"},
    {"a foreign variant", "handle(left(1), on(RightError::Bad, 2))", "handler variant is outside LeftError"},
    {"an untyped fallback", "handle(left(1), 2)", "requires on("},
    {"a non-fallible operand", "handle(1, 2)", "requires a direct fallible call"},
    {"a callee without errors", "def plain() : Int32; 1; end\nhandle(plain(), 2)", "requires a fallible call"},
    {"a wrong success type", "handle(left(1), on(LeftError::Bad, true))", "handler must return Int32"},
    {"narrowing", "def narrow() : Int32 fails LeftError; try both(0); end", "cannot propagate RightError | LeftError into the enclosing LeftError"},
    {"equal carriers with foreign declarations", "def wrong() : Int32 fails RightError; try left(0); end", "cannot propagate LeftError into the enclosing RightError"},
    {"a primitive caller", "def wrong() : Int32 fails Int32; try left(0); end", "cannot propagate LeftError into the enclosing Int32"},
    {"a primitive callee", "def old() : Int32 fails Int32; fail => 1; end\ndef wrong() : Int32 fails RightError; try old(); end", "cannot propagate Int32 into the enclosing RightError"},
    {"a raw carrier", "def wrong() : Int32 fails LeftError; fail => 1; end", "expected a declared error variant of LeftError"},
    {"an unknown member", "def wrong() : Int32 fails LeftError; fail => LeftError::Other; end", "expected a declared error variant of LeftError"},
    {"a foreign member", "def wrong() : Int32 fails LeftError; fail => RightError::Bad; end", "expected a declared error variant of LeftError"},
    {"an unhandled hosted call", "fun outcome() : Int32; left(0); end", "requires 'try' or 'handle'"},
  }.each do |label, tail, reason|
    it "refuses #{label} before publication" do
      with_matrix_product(MATRIX_ERROR_SOURCE + tail) do |product|
        product.compiled?.should be_false
        diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.invalid_type?.should be_true, diagnostic.message
        diagnostic.message.should contain(reason)
      end
    end
  end

  {
    {"missing mapping", "status(LeftError::Bad, 7)", "cover every declared failure variant"},
    {"repeated mapping", "status(LeftError::Bad, 7), status(LeftError::Bad, 8)", "duplicate status variant"},
    {"foreign mapping", "status(Foreign::Bad, 7), status(RightError::Bad, 8)", "must belong to the helper"},
    {"repeated code", MATRIX_STATUS_ARMS.sub(", 7)", ", 8)"), "status codes must be distinct"},
    {"success status", MATRIX_STATUS_ARMS.sub(", 7)", ", 0)"), "positive Int32 literal"},
    {"invalid-argument status", MATRIX_STATUS_ARMS.sub(", 7)", ", -1)"), "positive Int32 literal"},
  }.each do |label, arms, reason|
    it "publishes no header or object for #{label}" do
      with_matrix_product(MATRIX_ERROR_SOURCE + matrix_status_export(arms)) do |product|
        product.compiled?.should be_false
        diagnostic = product.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.unsupported_syntax?.should be_true, diagnostic.message
        diagnostic.message.should contain(reason)
      end
    end
  end
end

describe "ProductCompiler propagation before member access" do
  {"debug", "release"}.each do |mode|
    it "propagates from a helper and a primitive before converting the successful result in #{mode}" do
      source = <<-ADM
        enum ReadError
          First
          Second
        end
        def first(bytes : BorrowedBytes) : UInt32 fails ReadError
          try bytes.read_u16_be(bytes.start, ReadError::First)
        end
        def compare(bytes : BorrowedBytes) : UInt32 fails ReadError
          left = first(bytes)?.to_u64
          right = bytes.read_u16_be(bytes.start + ByteCount.new(2_u64), ReadError::Second)?.to_u64
          if left == right
            31_u32
          else
            32_u32
          end
        end
        fun compare_words(bytes : BorrowedBytes) : UInt32
          handle(compare(bytes), on(ReadError::First, 21_u32), on(ReadError::Second, 22_u32))
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
          #include "scalar_export.h"
          int main(void) {
            uint8_t data[] = {0, 0, 0, 0};
            if (compare_words(data, 1) != 21) return 1;
            if (compare_words(data, 3) != 22) return 2;
            if (compare_words(data, 4) != 31) return 3;
            data[3] = 1;
            return compare_words(data, 4) != 32;
          }
          HOST
      end
    end
  end

  it "reports the missing channel before attempting a member lookup" do
    check_matrix_refusal("def plain() : Int32; 1; end\nplain()?.value",
      AdamasV2::NativeDiagnosticCode::InvalidType, "'?.' requires a typed error channel on 'plain'", "plain()?")
  end

  it "requires an enclosing channel for the shorthand" do
    check_matrix_refusal("def read() : Int32 fails Bool; 1; end\nread()?.value",
      AdamasV2::NativeDiagnosticCode::InvalidType, "'?.' requires an enclosing function", "read()?")
  end

  it "reports an error-set mismatch at the shorthand" do
    source = MATRIX_ERROR_SOURCE + "def bad() : Int32 fails LeftError; both(0)?.value; end"
    check_matrix_refusal(source, AdamasV2::NativeDiagnosticCode::InvalidType,
      "'?.' cannot propagate RightError | LeftError", "both(0)?")
  end

  it "suggests propagation only for a missing predicate with a fallible zero-argument counterpart" do
    check_matrix_refusal("def read() : Int32 fails Bool; 1; end\nread?.value",
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall, "read()?.value", "read?")
  end
end

private BYTE_TAKE_ERRORS = "enum ReadError\n  First\n  Second\nend\n"

private def byte_take_source(body : String) : String
  BYTE_TAKE_ERRORS + "def read(bytes : BorrowedBytes) : UInt32 fails ReadError\n" + body.lines.map { |line| "  #{line}\n" }.join +
    "end\nfun read_words(bytes : BorrowedBytes) : UInt32\n" +
    "  handle(read(bytes), on(ReadError::First, 0x10001_u32), on(ReadError::Second, 0x10002_u32))\nend"
end

describe "ProductCompiler UInt32 comparisons" do
  {"debug", "release"}.each do |mode|
    it "orders the full range as unsigned numbers in #{mode}" do
      source = <<-ADM
        enum ReadError
          Short
        end

        def pick(index : UInt32) : UInt32
          value = 0_u32
          value = if index == 1_u32
            2147483647_u32
          else
            value
          end
          value = if index == 2_u32
            2147483648_u32
          else
            value
          end
          value = if index == 3_u32
            4294967295_u32
          else
            value
          end
          value
        end

        def flag(value : Bool) : UInt32
          if value
            1_u32
          else
            0_u32
          end
        end

        def compare(bytes : BorrowedBytes) : UInt32 fails ReadError
          first, rest = try bytes.take_u16_be(ReadError::Short)
          second, rest = try rest.take_u16_be(ReadError::Short)
          operator, rest = try rest.take_u16_be(ReadError::Short)
          left = pick(first)
          right = pick(second)
          result = flag(1_u32 <= pick(first) < right)
          result = if operator == 0_u32
            flag(left == right)
          else
            result
          end
          result = if operator == 1_u32
            flag(left != right)
          else
            result
          end
          result = if operator == 2_u32
            flag(left < right)
          else
            result
          end
          result = if operator == 3_u32
            flag(left <= right)
          else
            result
          end
          result = if operator == 4_u32
            flag(left > right)
          else
            result
          end
          result = if operator == 5_u32
            flag(left >= right)
          else
            result
          end
          result
        end

        fun compare_words(bytes : BorrowedBytes) : UInt32
          handle(compare(bytes), on(ReadError::Short, 9_u32))
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
          #include "scalar_export.h"
          int main(void) {
            static const uint32_t values[] = {0u, 2147483647u, 2147483648u, 4294967295u};
            for (uint8_t a = 0; a < 4; a++) for (uint8_t b = 0; b < 4; b++) {
              uint32_t x = values[a], y = values[b];
              uint32_t expected[] = {x == y, x != y, x < y, x <= y, x > y, x >= y, 1u <= x && x < y};
              for (uint8_t operator = 0; operator < 7; operator++) {
                uint8_t bytes[] = {0, a, 0, b, 0, operator};
                if (compare_words(bytes, sizeof bytes) != expected[operator]) return 10 + operator;
              }
            }
            return 0;
          }
          HOST
      end
    end
  end

  {
    {"an Int32 literal", "word == 1", "equality operands must have the same supported type"},
    {"a UInt64 value", "word < word.to_u64", "ordered comparisons require operands of the same supported integer type"},
    {"a byte count", "word == bytes.size", "equality operands must have the same supported type"},
    {"arithmetic on the operand", "word + 1_u32 == word", "checked arithmetic requires Int32 operands or two UInt64 operands for + and -"},
  }.each do |label, condition, message|
    it "refuses a comparison with #{label}" do
      body = "word = try bytes.read_u16_be(bytes.start, ReadError::First)\nif #{condition}\n  word\nelse\n  0_u32\nend"
      with_matrix_product(byte_take_source(body)) do |product, _, _|
        product.compiled?.should be_false
        product.native_result.not_nil!.diagnostic.not_nil!.message.should eq(message)
      end
    end
  end
end

describe "ProductCompiler byte views with a remainder" do
  {"debug", "release"}.each do |mode|
    it "reads consecutive prefixes through their remainders in #{mode}" do
      source = byte_take_source(<<-ADM)
        first, rest = try bytes.take_u16_be(ReadError::First)
        # The first two bytes are no longer reachable here.
        second,
          tail = try rest.take_u16_be(ReadError::Second)
        if tail.size == ByteCount.new(1_u64)
          fail => ReadError::First
        end
        if tail.size > ByteCount.new(0_u64)
          first
        else
          second
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
          #include "scalar_export.h"
          #include <stddef.h>
          int main(void) {
            static const uint8_t data[] = {0xff, 0x12, 0x34, 0xfe, 0xdc, 0x56, 0x78};
            const uint8_t *odd = data + 1;
            if (read_words(NULL, 0) != 0x10001) return 1;
            if (read_words(odd, 0) != 0x10001) return 2;
            if (read_words(odd, 1) != 0x10001) return 3;
            if (read_words(odd, 2) != 0x10002) return 4;
            if (read_words(odd, 3) != 0x10002) return 5;
            if (read_words(odd, 4) != 0xfedc) return 6;
            if (read_words(odd, 5) != 0x10001) return 7;
            return read_words(odd, 6) != 0x1234;
          }
          HOST
      end
    end
  end

  it "leaves either result of a take unnamed" do
    source = byte_take_source("_, rest = try bytes.take_u16_be(ReadError::First)\nword, _ = try rest.take_u16_be(ReadError::Second)\nword")
    with_matrix_product(source) do |product, _, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
        #include "scalar_export.h"
        int main(void) {
          static const uint8_t data[] = {0x12, 0x34, 0xfe, 0xdc};
          if (read_words(data, 1) != 0x10001) return 1;
          if (read_words(data, 3) != 0x10002) return 2;
          return read_words(data, 4) != 0xfedc;
        }
        HOST
    end
  end

  {"debug", "release"}.each do |mode|
    it "reads a list of pairs in a loop in #{mode}" do
      source = byte_take_source(<<-ADM)
        wanted, rest = try bytes.take_u16_be(ReadError::First)
        found = 0x10003_u32
        kind = 0_u32
        value = 0_u32
        while rest.size > ByteCount.new(0_u64)
          kind, rest = try rest.take_u16_be(ReadError::Second)
          value, rest = try rest.take_u16_be(ReadError::Second)
          found = if kind == wanted
            value
          else
            found
          end
        end
        found
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
          #include "scalar_export.h"
          #include <stddef.h>
          static const uint8_t data[] = {0xff, 0x00, 0x07, 0x00, 0x01, 0xaa, 0xbb, 0x00, 0x07, 0x12, 0x34, 0x00, 0x08, 0xcc, 0xdd, 0x00, 0x07, 0xfe, 0xdc};
          static uint32_t expected(const uint8_t *bytes, uint64_t size) {
            if (size < 2) return 0x10001;
            uint32_t wanted = bytes[0] * 256u + bytes[1], found = 0x10003;
            for (uint64_t at = 2; at < size; at += 4) {
              if (size - at < 4) return 0x10002;
              if (bytes[at] * 256u + bytes[at + 1] == wanted) found = bytes[at + 2] * 256u + bytes[at + 3];
            }
            return found;
          }
          int main(void) {
            const uint8_t *odd = data + 1;
            if (read_words(NULL, 0) != 0x10001 || read_words(NULL, 8) != 0x10001) return 1;
            for (uint64_t size = 0; size < sizeof data; size++) {
              if (read_words(odd, size) != expected(odd, size)) return (int)size + 2;
            }
            if (expected(odd, 6) != 0x10003 || expected(odd, 10) != 0x1234 || expected(odd, 18) != 0xfedc) return 30;
            return expected(odd, 17) != 0x10002;
          }
          HOST
      end
    end
  end

  it "keeps the name of a remainder across takes, loops and calls of the function" do
    source = byte_take_source(<<-ADM)
      count, rest = try bytes.take_u16_be(ReadError::First)
      word, rest = try rest.take_u16_be(ReadError::First)
      while rest.size > ByteCount.new(4_u64)
        while rest.size > ByteCount.new(6_u64)
          _, rest = try rest.take_u16_be(ReadError::Second)
        end
        word, rest = try rest.take_u16_be(ReadError::Second)
      end
      last, tail = try rest.take_u16_be(ReadError::Second)
      if tail.size == ByteCount.new(count.to_u64)
        last
      else
        word
      end
      ADM
    with_matrix_product(source) do |product, _, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
        #include "scalar_export.h"
        int main(void) {
          static const uint8_t data[] = {0, 2, 0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6};
          if (read_words(data, 3) != 0x10001) return 1;
          if (read_words(data, 4) != 0x10002) return 2;
          if (read_words(data, 6) != 1) return 3;
          if (read_words(data, 7) != 1) return 4;
          if (read_words(data, 8) != 2) return 5;
          if (read_words(data, 10) != 3) return 6;
          if (read_words(data, 14) != 5) return 7;
          return read_words(data, 13) != 4;
        }
        HOST
    end
  end

  it "reads a list in a loop of a conditional arm" do
    source = byte_take_source(<<-ADM)
      word, rest = try bytes.take_u16_be(ReadError::First)
      if word == 7_u32
        while rest.size > ByteCount.new(0_u64)
          word, rest = try rest.take_u16_be(ReadError::Second)
        end
        word
      else
        0x10003_u32
      end
      ADM
    with_matrix_product(source) do |product, _, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
        #include "scalar_export.h"
        int main(void) {
          static const uint8_t data[] = {0, 7, 1, 2, 3, 4, 5};
          if (read_words(data, 1) != 0x10001 || read_words(data, 2) != 7) return 1;
          if (read_words(data, 3) != 0x10002 || read_words(data, 4) != 0x102) return 2;
          if (read_words(data, 6) != 0x304 || read_words(data, 7) != 0x10002) return 3;
          return read_words(data + 1, 6) != 0x10003;
        }
        HOST
    end
  end

  # Both parameters name the C input, so the first take ends both of them.
  two_views = ->(use_before : String, use_after : String) do
    BYTE_TAKE_ERRORS + "def pair(a : BorrowedBytes, b : BorrowedBytes) : UInt32 fails ReadError\n" + use_before +
    "  word, rest = try a.take_u16_be(ReadError::First)\n" + use_after +
    "end\ndef forward(view : BorrowedBytes) : UInt32 fails ReadError\n  try pair(view, view)\nend\n" +
    "fun read_words(bytes : BorrowedBytes) : UInt32\n" +
    "  handle(forward(bytes), on(ReadError::First, 0x10001_u32), on(ReadError::Second, 0x10002_u32))\nend"
  end

  it "allows the second name of one view before its take" do
    source = two_views.call("  if b.size == ByteCount.new(3_u64)\n    fail => ReadError::Second\n  end\n", "  word\n")
    with_matrix_product(source) do |product, _, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
        #include "scalar_export.h"
        int main(void) {
          static const uint8_t data[] = {0x12, 0x34, 0xfe, 0xdc};
          if (read_words(data, 1) != 0x10001) return 1;
          if (read_words(data, 3) != 0x10002) return 2;
          return read_words(data, 4) != 0x1234;
        }
        HOST
    end
  end

  it "refuses the second name of one view after its take" do
    source = two_views.call("", "  if b.size > rest.size\n    word\n  else\n    0_u32\n  end\n")
    check_matrix_refusal(source, AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "'b' cannot be used after take_u16_be. Use the remainder", "b")
  end

  first = "word, rest = try bytes.take_u16_be(ReadError::First)\n"
  {
    {"a call without propagation", "word = bytes.take_u16_be(ReadError::First)\nword",
     "take_u16_be requires 'try' and a declared error variant", "bytes.take_u16_be(ReadError::First)"},
    {"a missing remainder", "word = try bytes.take_u16_be(ReadError::First)\nword",
     "take_u16_be returns a value and a remainder", "try bytes.take_u16_be(ReadError::First)"},
    {"a view used after its take", first + "if bytes.size > ByteCount.new(2_u64)\n  word\nelse\n  0_u32\nend",
     "'bytes' cannot be used after take_u16_be. Use the remainder", "bytes"},
    {"a view taken twice", first + "other, more = try bytes.take_u16_be(ReadError::Second)\nword",
     "'bytes' cannot be used after take_u16_be. Use the remainder", "bytes"},
    {"a remainder used after its take", first + "next_word, tail = try rest.take_u16_be(ReadError::Second)\nif rest.size > tail.size\n  word\nelse\n  next_word\nend",
     "'rest' cannot be used after take_u16_be. Use the remainder", "rest"},
    {"a remainder bound to another used name", first + "other, tail = try rest.take_u16_be(ReadError::Second)\nlast, rest = try tail.take_u16_be(ReadError::Second)\nword",
     "the remainder of take_u16_be requires a new local name", "rest"},
    {"a remainder bound to the name of its view", "word, bytes = try bytes.take_u16_be(ReadError::First)\nword",
     "the remainder of take_u16_be requires a new local name", "bytes"},
    {"one name for both results", "word, word = try bytes.take_u16_be(ReadError::First)\nword",
     "the remainder of take_u16_be requires a new local name", "word"},
    {"a copied remainder", first + "copy = rest\nword",
     "'rest' is a byte remainder. It supports only size and take_u16_be", "rest"},
    {"a positioned read of a remainder", first + "try rest.read_u16_be(rest.start, ReadError::Second)",
     "'rest' is a byte remainder. It supports only size and take_u16_be", "rest"},
    {"a copy used after the original is taken", "copy = bytes\n" + first + "if copy.size > rest.size\n  word\nelse\n  0_u32\nend",
     "'copy' cannot be used after take_u16_be. Use the remainder", "copy"},
    {"an original used after its copy is taken", "copy = bytes\nword, rest = try copy.take_u16_be(ReadError::First)\nif bytes.size > rest.size\n  word\nelse\n  0_u32\nend",
     "'bytes' cannot be used after take_u16_be. Use the remainder", "bytes"},
    {"a take from an integer", "count = 1_u32\nword, rest = try count.take_u16_be(ReadError::First)\nword",
     "take_u16_be requires the name of a byte view or its remainder", "count"},
    {"a value of another type", "flag = true\nflag, rest = try bytes.take_u16_be(ReadError::First)\n1_u32",
     "local reassignment must preserve its established type", "flag"},
    {"a take inside a condition", "if bytes.size > ByteCount.new(4_u64)\n  word, rest = try bytes.take_u16_be(ReadError::First)\nend\n1_u32",
     "take_u16_be must be a statement of the function body or of a loop body", first.chomp},
    {"a take inside an arm of a loop", first + "while rest.size > ByteCount.new(1_u64)\n  if word == 1_u32\n    word, rest = try rest.take_u16_be(ReadError::Second)\n    word\n  else\n    word\n  end\nend\nword",
     "take_u16_be must be a statement of the function body or of a loop body", "word, rest = try rest.take_u16_be(ReadError::Second)"},
    {"a take of the input in a loop", "word = 0_u32\nwhile bytes.size > ByteCount.new(1_u64)\n  word, rest = try bytes.take_u16_be(ReadError::First)\nend\nword",
     "a take in a loop must assign the remainder back to the name it is taken from", "rest"},
    {"a take in a loop that drops the remainder", first + "while rest.size > ByteCount.new(1_u64)\n  word, _ = try rest.take_u16_be(ReadError::Second)\nend\nword",
     "a take in a loop must assign the remainder back to the name it is taken from", "_"},
    {"a take in a loop with a new value name", first + "while rest.size > ByteCount.new(1_u64)\n  next_word, rest = try rest.take_u16_be(ReadError::Second)\nend\nword",
     "fresh locals inside a control expression are outside this slice", "next_word"},
    {"a loop over a remainder that was taken", first + "_, tail = try rest.take_u16_be(ReadError::Second)\nwhile tail.size > ByteCount.new(1_u64)\n  word, rest = try rest.take_u16_be(ReadError::Second)\nend\nword",
     "'rest' cannot be used after take_u16_be. Use the remainder", "rest"},
    {"another multiple assignment", "word, rest = (try bytes.take_u16_be(ReadError::First))\nword",
     "a multiple assignment here must be written 'value, rest = try view.take_u16_be(Error::Variant)'", "word, rest = (try bytes.take_u16_be(ReadError::First))"},
    {"a take as the function result", first.chomp,
     "take_u16_be cannot be the last statement of a function", first.chomp},
  }.each do |label, body, message, fragment|
    it "refuses #{label}" do
      check_matrix_refusal(byte_take_source(body), message.starts_with?("take_u16_be re") || message.includes?("supports only") ? AdamasV2::NativeDiagnosticCode::InvalidType : AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, message, fragment)
    end
  end
end

describe "ProductCompiler experimental match" do
  it "selects the arm of a declared enum local" do
    check_matrix_value(<<-ADM, 41)
      enum Kind
        Data
        Control
      end
      kind = Kind::Data
      match kind
      when Kind::Data then 41
      when Kind::Control then 42
      end
      ADM
  end
end

describe "ProductCompiler native match control flow" do
  {"debug", "release"}.each do |mode|
    it "runs a negated match subject in #{mode}" do
      check_matrix_value(<<-ADM, 42, mode: mode)
        def score(flag : Bool) : Int32
          match !flag
          when true then 40
          when false then 2
          end
        end
        score(false) + score(true)
        ADM
    end

    it "advances an enum state machine with a match inside a loop in #{mode}" do
      check_matrix_value(<<-ADM, 42, mode: mode)
        enum State
          Start
          Running
          Done
        end
        def run(limit : Int32) : Int32
          steps = 0
          state = State::Start
          while steps < limit
            state = match state
            when State::Start then State::Running
            when State::Running then State::Done
            when State::Done then State::Start
            end
            steps += 1
          end
          match state
          when State::Start then 0
          when State::Running then 1
          when State::Done then 42
          end
        end
        run(5)
        ADM
    end

    it "matches words taken from a remainder in a loop in #{mode}" do
      source = byte_take_source(<<-ADM)
        kept, rest = try bytes.take_u16_be(ReadError::First)
        word = 0_u32
        while rest.size > ByteCount.new(0_u64)
          word, rest = try rest.take_u16_be(ReadError::Second)
          kept = match word
          when 0_u32, 65535_u32 then kept
          else word
          end
        end
        kept
        ADM
      with_matrix_product(source, mode: mode) do |product, _, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                          product.snapshot.diagnostics.first?.try(&.message)
        check_matrix_client(product.native_result.not_nil!.export_paths.not_nil!, directory, "c", <<-HOST)
          #include "scalar_export.h"
          int main(void) {
            const uint8_t words[] = {0, 7, 0, 0, 0, 42, 255, 255};
            if (read_words(words, 1) != 0x10001) return 1;
            if (read_words(words, 4) != 7) return 2;
            if (read_words(words, 7) != 0x10002) return 3;
            return read_words(words, 8) != 42;
          }
          HOST
      end
    end

    it "evaluates the subject once and only runs the selected arm in #{mode}" do
      check_matrix_value(<<-ADM, 42, mode: mode)
        x = 0
        y = match (x = x + 1)
        when -1, 0 then 2147483647 + 1
        when 1, 2
          x += 1
          40
        else
          0
        end
        x + y
        ADM
    end

    it "distinguishes same-name errors with equal ordinals and unwinds nested ok scopes in #{mode}" do
      check_matrix_value(MATRIX_ERROR_SOURCE + <<-ADM, 4273, mode: mode)
        value = 3
        a = match both(0)
        when ok(value) then 2147483647 + value
        when RightError::Bad then 0
        when LeftError::Bad then 4
        end
        b = match both(-1)
        when ok(value) then 0
        when LeftError::Bad then 0
        else
          value - 1
        end
        c = match both(2)
        when ok(value)
          value + (match both(5)
          when ok(value) then value
          else 0
          end)
        else 0
        end
        a * 1000 + b * 100 + c * 10 + value
        ADM
    end

    it "returns a declared enum across helper calls and a nested match in #{mode}" do
      check_matrix_value(<<-ADM, 42, mode: mode)
        enum Kind
          Data
          Control
        end
        def flip(x : Kind) : Kind
          match x
          when Kind::Data then Kind::Control
          when Kind::Control then Kind::Data
          end
        end
        match flip(Kind::Data)
        when Kind::Data then 0
        when Kind::Control then 42
        end
        ADM
    end

    it "propagates failure from one arm and from an all-exiting match in #{mode}" do
      check_matrix_value(MATRIX_ERROR_SOURCE + <<-ADM, 42, mode: mode)
        def always(x : Bool) : Int32 fails LeftError | RightError
          match x
          when true then fail => LeftError::Bad
          when false then fail => RightError::Bad
          end
        end
        def forward(x : Int32) : Int32 fails LeftError | RightError
          match both(x)
          when ok(value) then value
          when LeftError::Bad then fail => LeftError::Bad
          when RightError::Bad then try always(false)
          end
        end
        a = match forward(40)
        when ok(result) then result
        else 0
        end
        b = match forward(0)
        when ok then 0
        when LeftError::Bad then 1
        else 0
        end
        c = match forward(-1)
        when ok then 0
        when RightError::Bad then 1
        else 0
        end
        a + b + c
        ADM
    end
  end
end

describe "ProductCompiler native match boundaries" do
  {"debug", "release"}.each do |mode|
    it "does not catch checked overflow as a declared failure in #{mode}" do
      source = MATRIX_LEFT_ERROR + <<-ADM
        def next_value(x : Int32) : Int32 fails LeftError
          x + 1
        end
        match next_value(2147483647)
        when ok(value) then value
        else 42
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, native, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        harness = native.compile(product.snapshot, File.join(directory, "harness"), MATRIX_TARGET, mode, true)
        harness.success?.should be_true, harness.diagnostic.try(&.message)
        run_matrix_product(harness.executable_path.not_nil!, "OVERFLOW\n")
      end
    end
  end

  it "retains enum identity in an ok binding and matches Int32 minimum" do
    check_matrix_value(MATRIX_LEFT_ERROR + <<-ADM, 42)
      enum Kind
        Data
        Control
      end
      def read_kind() : Kind fails LeftError
        Kind::Data
      end
      match read_kind()
      when ok(kind)
        match kind
        when Kind::Data
          match -2147483648
          when -2147483648 then 42
          else 0
          end
        when Kind::Control then 1
        end
      else 2
      end
      ADM
  end

  {
    {"a sibling read", "match both(1)\nwhen ok(n) then n\nelse n\nend", "unresolved implicit call n", "n"},
    {"a read after end", "match both(1)\nwhen ok(n) then n\nelse 0\nend\nn", "unresolved implicit call n", "n"},
    {"a binding write", "match both(1)\nwhen ok(n) then n = 3\nelse 0\nend", "binding 'n' is read-only", "n"},
    {"a compound binding write", "n = 1\nmatch both(1)\nwhen ok(n) then n += 3\nelse 0\nend", "binding 'n' is read-only", "n"},
    {"an uncovered error", "match both(1)\nwhen ok(n) then n\nwhen LeftError::Bad then 0\nend", "missing RightError::Bad", nil},
    {"a fallback without success", "match both(1)\nwhen LeftError::Bad then 0\nelse 1\nend", "requires an ok arm", nil},
    {"a foreign error", "match left(1)\nwhen ok then 0\nwhen RightError::Bad then 1\nend", "must be a variant of LeftError", "RightError::Bad"},
    {"an ill-typed untaken arm", "match true\nwhen true then 1\nelse 2 + false\nend", "checked arithmetic requires", "2 + false"},
    {"inconsistent arm types", "match true\nwhen true then 1\nelse false\nend", "arms must have the same type", nil},
    {"inconsistent enum types", "match true\nwhen true then LeftError::Bad\nelse RightError::Bad\nend", "same enum type", nil},
    {"an enum argument of another type", "def f(x : LeftError) : Int32\n match x\n when LeftError::Bad then 1\n end\nend\nf(RightError::Bad)", "enum type must be LeftError", "f(RightError::Bad)"},
    {"an enum result of another type", "def f() : LeftError\n RightError::Bad\nend\nmatch f()\nwhen LeftError::Bad then 1\nend", "enum type must be LeftError", "RightError::Bad"},
    {"a primitive error channel", "def f() : Int32 fails Int32\n 2\nend\nmatch f()\nwhen ok then 0\nelse 1\nend", "requires a declared error domain", "match f()\nwhen ok then 0\nelse 1\nend"},
  }.each do |label, expression, message, fragment|
    it "rejects #{label} at its authored span" do
      code = message.starts_with?("unresolved") ? AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall : AdamasV2::NativeDiagnosticCode::InvalidType
      check_matrix_refusal(MATRIX_ERROR_SOURCE + expression, code, message, fragment || expression)
    end
  end
end

describe "ProductCompiler native match enum declarations" do
  it "admits a closed enum used exclusively by a helper signature" do
    check_matrix_value(<<-ADM, 42)
      enum Kind
        Data
      end
      def ignore(x : Kind) : Int32
        1
      end
      match true
      when true then 42
      when false then 0
      end
      ADM
  end
end

private MATRIX_PACKET = <<-ADM
  enum Packet
    Data(code : Int32, ready : Bool)
    Done
  end

  ADM

describe "ProductCompiler native payload match" do
  {"debug", "release"}.each do |mode|
    it "evaluates fields once in order and guards only after the pattern matches in #{mode}" do
      check_matrix_value(MATRIX_PACKET + <<-ADM, 42, mode: mode)
        n = 0
        code = 40
        result = match Packet::Data((n = n + 1), n == 1)
        when Packet::Done if 2147483647 + 1 > 0 then 0
        when Packet::Data(code, false) if 2147483647 + code > 0 then 0
        when Packet::Data(code, ready) if code == 0 then 0
        when Packet::Data(code, ready) if ready then code
        when Packet::Data(_, _) then -1
        when Packet::Done then -2
        end
        result + n + code
        ADM
    end

    it "copies nested payloads through helpers and distinguishes every Bool case in #{mode}" do
      check_matrix_value(MATRIX_PACKET + <<-ADM, 42, mode: mode)
        enum Envelope
          Wrapped(item : Packet, serial : UInt64)
          Empty
        end
        def wrap(p : Packet) : Envelope
          Envelope::Wrapped(p, 18446744073709551615_u64)
        end
        def score(e : Envelope) : Int32
          match e
          when Envelope::Wrapped(Packet::Data(n, true), s) if s == 18446744073709551615_u64
            n
          when Envelope::Wrapped(Packet::Data(_, false), _) then -10
          when Envelope::Wrapped(Packet::Data(_, true), _) then -20
          when Envelope::Wrapped(Packet::Done, _) then 2
          when Envelope::Empty then -30
          end
        end
        score(wrap(Packet::Data(40, true))) + score(wrap(Packet::Done))
        ADM
    end

    it "preserves error fields through a wider try and retries guarded success arms in #{mode}" do
      check_matrix_value(<<-ADM, 42, mode: mode)
        enum Problem
          Invalid(code : Int32)
          Lost
        end
        enum Other
          Detail(a : UInt64, b : UInt64)
        end
        def checked(n : Int32) : Int32 fails Problem
          if n < 0
            fail => Problem::Invalid(0 - n)
          end
          n
        end
        def relay(n : Int32) : Int32 fails Problem | Other
          try checked(n)
        end
        def score(n : Int32) : Int32
          match relay(n)
          when ok(x) if x > 10 then x
          when ok(x) then x + 1
          when Problem::Invalid(code) if code < 20 then -1
          when Problem::Invalid(code) then code
          when Problem::Lost then -2
          when Other::Detail(_, _) then -3
          end
        end
        score(-28) + score(11) + score(2)
        ADM
    end
  end
end

describe "ProductCompiler native match guards and nested fields" do
  {"debug", "release"}.each do |mode|
    it "destructures a successful call, switching to a sibling pattern after a false guard in #{mode}" do
      check_matrix_value(MATRIX_PACKET + MATRIX_LEFT_ERROR + <<-ADM, 42, mode: mode)
        def receive(n : Int32) : Packet fails LeftError
          if n == 0
            fail => LeftError::Bad
          end
          Packet::Data(n, n > 0)
        end
        def score(n : Int32) : Int32
          match receive(n)
          when ok(Packet::Data(x, true)) if x > 20 then x
          when ok(Packet::Data(x, true)) then x + 1
          when ok(Packet::Data(_, false)) then 1
          when ok(Packet::Done) then -3
          when LeftError::Bad then 2
          end
        end
        score(30) + score(8) + score(-1) + score(0)
        ADM
    end

    it "binds complete nested enum values and restores the enclosing local after a guard in #{mode}" do
      check_matrix_value(MATRIX_PACKET + <<-ADM, 42, mode: mode)
        enum Box
          Put(packet : Packet)
          Stop
        end
        x = 2
        total = 0
        value = Box::Stop
        while total < 40
          value = Box::Put(Packet::Data(10, true))
          total += match value
          when Box::Put(x)
            match x
            when Packet::Data(x, _) if x > 0 then x
            else 40
            end
          when Box::Stop then 40
          end
        end
        total + x
        ADM
    end

    it "preserves checked overflow in a selected guard in #{mode}" do
      source = MATRIX_PACKET + <<-ADM
        match Packet::Data(2147483647, true)
        when Packet::Data(n, _) if n + 1 > 0 then 1
        else 42
        end
        ADM
      with_matrix_product(source, mode: mode) do |product, native, directory|
        product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
        harness = native.compile(product.snapshot, File.join(directory, "harness"), MATRIX_TARGET, mode, true)
        harness.success?.should be_true, harness.diagnostic.try(&.message)
        run_matrix_product(harness.executable_path.not_nil!, "OVERFLOW\n")
      end
    end
  end
end

describe "ProductCompiler native match payload diagnostics" do
  {
    {"a foreign error constructor", "enum Wrong\n  Lost(code : Int32)\nend\ndef run() : Int32 fails Packet\n  fail => Wrong::Lost(0)\nend\nmatch run()\nwhen ok(x) then x\nelse 0\nend", "expected a declared error variant of Packet", "Wrong::Lost(0)"},
    {"a tag-only handler for errors with fields", "def run() : Int32 fails Packet\n  fail => Packet::Data(0, true)\nend\nmatch handle(run(), on(Packet::Data, 0), on(Packet::Done, 1))\nwhen 0 then 0\nelse 1\nend", "use match to handle errors with fields", "handle(run(), on(Packet::Data, 0), on(Packet::Done, 1))"},
    {"failure propagation inside a guard", "def run() : Bool fails Packet\n  fail => Packet::Done\nend\ndef read() : Int32 fails Packet\n  match Packet::Done\n  when Packet::Done if try run() then 1\n  else 0\n  end\nend\nmatch read()\nwhen ok(n) then n\nelse 0\nend", "guard cannot assign, write output or transfer failure", "try run()"},
    {"a read after the last arm", "match Packet::Data(1, true)\nwhen Packet::Data(code, _) then code\nelse 0\nend\ncode", "unresolved implicit call code", "code"},
    {"a non-Bool guard", "match Packet::Data(4, true)\nwhen Packet::Data(code, _) if code then 1\nelse 0\nend", "guard requires Bool", "code"},
    {"an assignment in a guard", "x = false\nmatch Packet::Done\nwhen Packet::Done if (x = true) then 42\nelse 0\nend", "guard cannot assign", "x = true"},
    {"guard-only coverage", "match Packet::Done\nwhen Packet::Data(_, _) if true then 1\nwhen Packet::Done then 0\nend", "missing Packet::Data", nil},
    {"too few constructor arguments", "match Packet::Data(1)\nwhen Packet::Data(_, _) then 1\nelse 0\nend", "Packet::Data requires 2 fields", "Packet::Data(1)"},
    {"an omitted constructor argument list", "match Packet::Data\nwhen Packet::Data(_, _) then 1\nelse 0\nend", "Packet::Data requires 2 fields", "Packet::Data"},
    {"a binding write", "match Packet::Data(1, true)\nwhen Packet::Data(x, _) then x = 3\nelse 0\nend", "binding 'x' is read-only", "x"},
    {"a sibling guard reading a binding", "match Packet::Data(1, true)\nwhen Packet::Data(x, _) if x < 0 then x\nwhen Packet::Data(_, _) if x > 0 then 2\nelse 0\nend", "unresolved implicit call x", "x"},
    {"an incorrect field type", "match Packet::Data(true, 1)\nwhen Packet::Data(_, _) then 1\nelse 0\nend", "Packet::Data field 'code' requires Int32", "true"},
    {"a foreign nested enum", "enum Wrong\n  Done\nend\nenum Wrapper\n  Put(p : Packet)\nend\nmatch Wrapper::Put(Wrong::Done)\nwhen Wrapper::Put(_) then 1\nend", "enum type must be Packet", "Wrapper::Put(Wrong::Done)"},
    {"an omitted pattern argument list", "match Packet::Done\nwhen Packet::Data then 1\nelse 0\nend", "requires 2 payload patterns", "Packet::Data"},
    {"a guarded success without fallback", "def read() : Int32 fails Packet\n fail => Packet::Data(42, true)\nend\nmatch read()\nwhen ok(x) if x > 0 then x\nelse 0\nend", "missing ok", "match read()\nwhen ok(x) if x > 0 then x\nelse 0\nend"},
  }.each do |label, expression, message, fragment|
    it "rejects #{label} at the authored span" do
      code = message.starts_with?("unresolved") ? AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall : AdamasV2::NativeDiagnosticCode::InvalidType
      check_matrix_refusal(MATRIX_PACKET + expression, code, message, fragment || expression)
    end
  end

  {"n", "_", "0_u32"}.each do |pattern|
    it "rejects a UInt32 field outside a borrowed export with pattern #{pattern}" do
      source = "enum Packet\n  Word(n : UInt32)\n  Done\nend\nmatch Packet::Done\nwhen Packet::Word(#{pattern}) then 1\nelse 0\nend"
      check_matrix_refusal(source, AdamasV2::NativeDiagnosticCode::InvalidType, "UInt32 enum field requires a borrowed export", "UInt32")
    end
  end

  it "diagnoses a recursive enum layout at its declaration" do
    check_matrix_refusal("enum Rec\n  Next(other : Rec)\n  Last\nend\nmatch Rec::Last\nwhen Rec::Next(_) then 1\nelse 0\nend", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax, "acyclic scalar layout", "Rec")
  end

  {"debug", "release"}.each do |mode|
    it "retries grouped scalar alternatives in source order in #{mode}" do
      check_matrix_value(<<-ADM, 42, mode: mode)
        def score(x : Int32) : Int32
          match x
          when 1, 2 if x == 2 then 40
          when 1 if x > 0 then 2
          else -1
          end
        end
        score(1) + score(2)
        ADM
    end
  end
end
