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

  it "returns a negated value early after a registration" do
    check_scope_program(scope_example("defer(release(x))\n  if x > 0\n    return -x + 84\n  end\n  0", " no alloc no raise"))
    check_scope_program(scope_example("defer(release(x))\n  return -x", "", "run(42)"), "VALUE -42\n")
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

private def cursor_example : String
  <<-ADAMAS
  enum ReadError
    Bad(code : Int32)
  end

  enum CloseError
    Closed(code : Int32)
  end

  enum Combined
    Both(primary : ReadError, cleanup : CloseError)
  end

  enum Step
    Item(value : Int32)
    End
  end

  def acquire(n : Int32) : Int32 fails ReadError
    n
  end

  def read_frame(h : Int32) : Step fails ReadError | CloseError | Combined
    if h == 2
      fail => ReadError::Bad(20)
    end
    Step::End
  end

  def close_frame(h : Int32) : Int32 fails CloseError
    if h > 0
      fail => CloseError::Closed(22)
    end
    3
  end

  def work(n : Int32) : Int32 fails ReadError | CloseError | Combined
    h = try acquire(n)
    own(h, try read_frame(h), try close_frame(h), Combined::Both)
    _ = try read_frame(h)
    42
  end

  match work(2)
  when ok(value)
    value
  when ReadError::Bad(x)
    x
  when CloseError::Closed(y)
    y
  when Combined::Both(ReadError::Bad(x), CloseError::Closed(y))
    x + y
  end
  ADAMAS
end

describe "Adamas owned cursor checking" do
  registration = "own(h, try read_frame(h), try close_frame(h), Combined::Both)"
  operation = "_ = try read_frame(h)"

  it "keeps the work and close payloads on direct propagation without a C adapter" do
    check_scope_program(cursor_example)
  end

  it "uses declared nested widths, unsigned high bits and a non-leading End tag" do
    source = cursor_example
      .sub("Bad(code : Int32)", "Bad(code : Int32, offset : UInt64, retryable : Bool)")
      .sub("Bad(20)", "Bad(20, 18446744073709551615_u64, true)")
      .sub("when ReadError::Bad(x)", "when ReadError::Bad(x, _, _)")
      .sub("Both(ReadError::Bad(x), CloseError::Closed(y))\n  x + y",
        "Both(ReadError::Bad(x, pos, retryable), CloseError::Closed(y))\n  if pos == 18446744073709551615_u64 && retryable\n    x + y\n  else\n    0\n  end")
    check_scope_program(source)
  end

  it "closes on fallthrough even without a pull and skips ensures on close failure" do
    source = cursor_example.sub(operation, "x = 42").sub("  h = try", "  ensures(result == 0)\n  h = try")
    check_scope_program(source, "VALUE 22\n")
  end

  it "preserves a declared function named own" do
    check_scope_program("def own(n : Int32) : Int32\n  n + 1\nend\nown(41)")
  end

  {"defer", "own"}.each do |name|
    it "leaves implicit #{name} calls in a class to ordinary receiver resolution" do
      source = <<-ADAMAS
        class Counter
          def initialize(@n : ::Int32)
          end
          def #{name}(x : ::Int32) : ::Int32
            @n + x
          end
          def run(x : ::Int32) : ::Int32 no raise
            #{name}(x)
          end
        end
        box = Counter.new(1)
        puts(box.run(41))
        ADAMAS
      check_scope_program(source, refusal: {"NoRaiseUnproven", "implicit receiver call '#{name}'"})
    end
  end

  it "combines the only exit from an owner even before its first pull" do
    source = cursor_example.sub("_ = try read_frame(h)\n  42", "fail => ReadError::Bad(20)")
    check_scope_program(source)
  end

  it "allows successful early return before acquisition" do
    source = cursor_example.sub("  h = try", "  if n == 2\n    return 42\n  end\n  h = try")
    check_scope_program(source)
  end

  it "propagates close overflow without reporting an ordinary typed failure" do
    check_scope_program(cursor_example.sub("if h > 0", "if h + 2147483647 > 0"), "OVERFLOW\n")
  end

  {
    "copy"               => "copy = h",
    "return"             => "return h",
    "mutation"           => "h += 1",
    "reassignment"       => "h = 9",
    "pass to a helper"   => "_ = try acquire(h)",
    "hide in a payload"  => "fail => ReadError::Bad(h)",
    "pass in a dead arm" => "if false\n    return h\n  end",
  }.each do |description, use|
    it "rejects an owned handle escape or write via #{description}" do
      check_scope_program(cursor_example.sub(operation, use), refusal: {"InvalidType", "owned handle cannot"})
    end
  end

  {
    "duplicate acquisition"  => {operation, "another = try acquire(n)", "requires its own immediate registration"},
    "forged handle"          => {"h = try acquire(n)", "h = n", "fresh Int32 local"},
    "registration gap"       => {registration, "x = 0\n  #{registration}", "immediately preceding"},
    "swapped token"          => {operation, "_ = try close_frame(n)", "exact registered arguments"},
    "ordinary cleanup"       => {registration, registration.sub("try close", "close"), "two try calls"},
    "unrelated pair"         => {"Combined::Both)", "ReadError::Bad)", "two distinct enum fields"},
    "unknown pair"           => {"Combined::Both)", "Combined::Absent)", "declared combined failure"},
    "ambiguous close domain" => {"Int32 fails CloseError\n", "Int32 fails CloseError | ReadError\n", "only the close failure"},
    "forged close failure"   => {operation, "fail => CloseError::Closed(99)", "only the owned operations"},
    "raw reader close error" => {"fail => ReadError::Bad(20)", "fail => CloseError::Closed(19)", "only the owned operations"},
    "unrelated loop"         => {operation, "while true\n    break\n  end", "pull in the same cursor loop"},
    "guarded close"          => {operation, "match n\n  when 2 if (try close_frame(h)) > 0 then 1\n  else 0\n  end", "match guard cannot"},
    "reentrant reader"       => {"  Step::End", "  match work(h)\n  when ok(n) then 0\n  else 1\n  end\n  Step::End", "nested or reentrant"},
  }.each do |description, change|
    it "rejects #{description} without publishing artifacts" do
      check_scope_program(cursor_example.sub(change[0], change[1]), refusal: {"InvalidType", change[2]})
    end
  end

  it "refuses an extra close argument even when its first argument is the right handle" do
    source = cursor_example.sub("close_frame(h : Int32)", "close_frame(h : Int32, extra : Int32)")
      .sub("close_frame(h),", "close_frame(h, 1),")
    check_scope_program(source, refusal: {"InvalidType", "owned calls require the handle"})
  end

  it "requires no unrelated match to validate an unused cursor definition" do
    source = cursor_example.partition("match work(2)")[0] + "42"
    check_scope_program(source)
    check_scope_program(source.sub(operation, "return h"), refusal: {"InvalidType", "owned handle cannot"})
  end

  it "propagates an explicit close fault once" do
    check_scope_program(cursor_example.sub(operation, "_ = try close_frame(h)"), "VALUE 22\n")
  end

  it "checks uncalled owners and rejects raw adapter calls from outside them" do
    source = cursor_example.partition("match work(2)")[0] + "match close_frame(2)\nwhen ok(n) then n\nwhen CloseError::Closed(n) then n\nend"
    check_scope_program(source, refusal: {"InvalidType", "outside their registration"})
  end

  it "rejects nested or repeated registration" do
    check_scope_program(cursor_example.sub(registration, "if n > 0\n    #{registration}\n  end"),
      refusal: {"UnsupportedSyntax", "belongs directly"})
    check_scope_program(cursor_example.sub(registration, "#{registration}\n  #{registration}"),
      refusal: {"UnsupportedSyntax", "only one defer or owned cursor"})
  end

  {"no alloc" => "NoAllocUnproven", "no raise" => "NoRaiseUnproven"}.each do |effect, code|
    {"acquire" => "  n\nend", "read_frame" => "  Step::End", "close_frame" => "  3\nend"}.each do |callee, site|
      it "checks #{effect} through #{callee} even without an explicit operation" do
        source = cursor_example.sub(operation, "x = 1").sub("Combined\n  h =", "Combined #{effect}\n  h =")
          .sub(site, "  _ = hidden(1)\n#{site}")
        check_scope_program(source, refusal: {code, "cannot prove #{effect} for work -> #{callee}:"})
      end
    end
  end
end
