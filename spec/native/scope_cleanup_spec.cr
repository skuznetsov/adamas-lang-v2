require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def scope_snapshot(project : String, source : String) : AdamasV2::ParsedSourceSnapshot
  root = File.join(project, "main.adm")
  File.write(root, source)
  session = AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project, workspace_id: "scope-cleanup", resolution_root_id: "project",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
      max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64, parse_budget: AdamasV2::ParseBudget.new,
    ),
    experimental_adamas: true,
  )
  parsed = session.run(root_path: root)
  parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
  parsed
end

private def check_scope_program(source : String, expected : String? = "VALUE 42\n", *, refusal : Tuple(String, String)? = nil) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scope-cleanup") do |project|
    parsed = scope_snapshot(project, source)
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      destination = File.join(project, mode)
      product = compiler.compile(parsed, destination, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      if refusal
        product.success?.should be_false, source
        diagnostic = product.diagnostic.not_nil!
        diagnostic.code.to_s.should eq(refusal[0]), diagnostic.message
        diagnostic.message.should contain(refusal[1])
        diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(parsed.sources.units[parsed.sources.root].revision)
        File.exists?(destination).should be_false
        Dir.glob(File.join(project, ".#{mode}.adamas-native-*")).should be_empty
        next
      end
      product.success?.should be_true, product.diagnostic.try(&.message)
      stdout = IO::Memory.new
      status = Process.run(product.executable_path.not_nil!, output: stdout)
      if expected
        status.success?.should be_true, "#{mode} #{status}: #{source}"
        stdout.to_s.should eq(expected)
      else
        status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{status}: #{source}"
        stdout.to_s.should be_empty
      end
    end
  end
end

private def scope_example(body : String, effects = "", suffix = "run(42)") : String
  <<-ADAMAS
  def release(x : Int32) : Int32
    requires(x == 42)
    x
  end
  def run(x : Int32) : Int32#{effects}
    #{body}
  end
  #{suffix}
  ADAMAS
end

describe "Adamas scalar scope cleanup" do
  it "captures values at registration, before reassignment and fallthrough" do
    check_scope_program(scope_example("defer(release(x))\n  x = 0\n  42", " no alloc no raise"))
  end

  it "does not run a later registration on an earlier exit" do
    check_scope_program(scope_example("if x == 42\n    return x\n  end\n  defer(release(0))\n  0"))
  end

  it "runs cleanup on an exit from a loop and on a final early return" do
    check_scope_program(scope_example("defer(release(0))\n  while x > 0\n    return x\n  end\n  0"), nil)
    check_scope_program(scope_example("defer(release(0))\n  return x"), nil)
  end

  it "checks postconditions even when both branches return" do
    body = "ensures(result == 42)\n  defer(release(42))\n  if x == 42\n    return x\n  else\n    return 0\n  end"
    check_scope_program(scope_example(body))
    check_scope_program(scope_example(body, suffix: "run(1)"), nil)
  end

  it "merges returning match arms without producing a fallthrough value" do
    check_scope_program(scope_example("defer(release(x))\n  match x\n  when 42\n    return x\n  else\n    return 0\n  end"))
  end

  it "stages an enum result with fields and checks its declared identity" do
    source = <<-ADAMAS
      enum Choice
        Yes(value : Int32)
        No
      end
      def release(x : Int32) : Int32
        x
      end
      def choose(x : Int32) : Choice
        defer(release(x))
        return Choice::Yes(x)
      end
      match choose(42)
      when Choice::Yes(n) then n
      when Choice::No then 0
      end
      ADAMAS
    check_scope_program(source)
    wrong = "enum Other\n  No\nend\n" + source.sub("return Choice::Yes(x)", "return Other::No")
    check_scope_program(wrong, refusal: {"InvalidType", "enum type must be Choice"})
  end

  it "leaves a declared function named defer callable" do
    check_scope_program("def defer(n : Int32) : Int32\n  n + 1\nend\ndefer(41)")
  end

  it "retains the original payload and skips success checks on nested failure" do
    check_scope_program(<<-ADAMAS)
      enum Problem
        Invalid(detail : Int32)
      end
      def release(x : Int32) : Int32
        x
      end
      def stop(x : Int32) : Int32 fails Problem
        fail => Problem::Invalid(x)
      end
      def run(x : Int32) : Int32 fails Problem no alloc no raise
        ensures(result == 99)
        defer(release(x))
        return try stop(x)
      end
      match run(42)
      when ok then 0
      when Problem::Invalid(detail) then detail
      end
      ADAMAS
  end

  {
    "multiple registrations"       => {"defer(release(x))\n  defer(release(x))\n  x", "only one defer"},
    "branch-local registration"    => {"if x == 42\n    defer(release(x))\n    return x\n  end\n  0", "belongs directly"},
    "computed captures"            => {"defer(release(x + 1))\n  x", "captures only locals"},
    "missing cleanup"              => {"defer()\n  x", "one direct cleanup call"},
    "a value in place of a call"   => {"defer(x)\n  x", "one direct cleanup call"},
    "a parenthesized keyword call" => {"return(x)", "separate same-line value"},
  }.each do |description, pair|
    it "rejects #{description} at the source without publishing output" do
      check_scope_program(scope_example(pair[0]), refusal: {"UnsupportedSyntax", pair[1]})
    end
  end

  it "checks the declared type on every return, including unused branches" do
    check_scope_program(scope_example("if x == 0\n    return false\n  end\n  x"), refusal: {"InvalidType", "declared result type"})
  end

  it "validates registration even in an unused unannotated function" do
    check_scope_program(scope_example("defer(missing(x))\n  x", suffix: "42"), refusal: {"UnresolvedImplicitCall", "missing"})
  end

  it "refuses to discard a typed cleanup error" do
    source = scope_example("defer(release(x))\n  x").sub(") : Int32\n", ") : Int32 fails Int32\n").sub("requires(x == 42)", "fail => x")
    check_scope_program(source, refusal: {"InvalidType", "fallible call 'release'"})
  end

  {"no alloc" => "NoAllocUnproven", "no raise" => "NoRaiseUnproven"}.each do |effect, code|
    it "follows a deferred callee while proving #{effect}" do
      source = scope_example("defer(release(x))\n  x", " #{effect}", "0").sub("requires(x == 42)", "hidden(x)")
      check_scope_program(source, refusal: {code, "cannot prove #{effect} for run -> release:"})
    end
  end
end
