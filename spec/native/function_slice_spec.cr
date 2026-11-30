require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private FUNCTION_SLICE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private FUNCTION_SLICE_TARGET   = "aarch64-apple-darwin25.6.0"

private def function_slice_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("function-spec", "mem://function-slice/#{label}", "root"),
    source.to_slice
  )
end

private def function_slice_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-function-#{Process.pid}-#{label}"
  )
end

private def function_slice_harness(source : String, label : String, mode : String, expected : String) : Nil
  output = function_slice_output(label)
  FileUtils.rm_rf(output)
  revision = function_slice_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(FUNCTION_SLICE_MANIFEST).compile(
    revision, output, FUNCTION_SLICE_TARGET, mode, true
  )
  unless result.success?
    raise "native function compile failed for #{label}: #{result.diagnostic.try(&.message)}"
  end
  {"module.ll", "module.bc", "module.opt.bc", "module.o", "program"}.each do |name|
    File.file?(File.join(output, name)).should be_true
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

private def function_slice_product(source : String, label : String, mode : String = "debug") : Nil
  output = function_slice_output(label)
  FileUtils.rm_rf(output)
  revision = function_slice_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(FUNCTION_SLICE_MANIFEST).compile(
    revision, output, FUNCTION_SLICE_TARGET, mode, false
  )
  unless result.success?
    raise "native function product failed for #{label}: #{result.diagnostic.try(&.message)}"
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

private def function_slice_diagnostic(
  source : String,
  label : String,
  expected : AdamasV2::NativeDiagnosticCode,
) : Nil
  output = function_slice_output(label)
  FileUtils.rm_rf(output)
  revision = function_slice_revision(source, label)
  AdamasV2::Parser.new(revision).parse.status.complete?.should be_true
  result = AdamasV2::NativeSliceCompiler.new(FUNCTION_SLICE_MANIFEST).compile(
    revision, output, FUNCTION_SLICE_TARGET, "debug", true
  )
  result.success?.should be_false
  result.diagnostic.not_nil!.code.should eq(expected)
  File.exists?(output).should be_false
  Dir.glob(
    File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")
  ).should be_empty
ensure
  FileUtils.rm_rf(output) if output
end

private def lower_function_slice_program(source : String, label : String)
  revision = function_slice_revision(source, label)
  parse = AdamasV2::Parser.new(revision).parse
  raise "function test source did not parse completely" unless parse.status.complete?
  syntax_tree = parse.tree.not_nil!
  lowering = AdamasV2::ScalarProgramLowerer.new(revision, syntax_tree).lower
  raise "function test source did not lower: #{lowering.diagnostic.try(&.message)}" unless program = lowering.program
  {revision: revision, syntax_tree: syntax_tree, program: program}
end

private def clone_function_slice_tree(
  tree : AdamasV2::ScalarTree,
  role : String,
  replaced_call_index : Int64? = nil,
  replacement_syntax_ref : AdamasV2::NodeRef? = nil,
  replacement_name_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::ScalarTree
  arena = AdamasV2::ArenaId.create(tree.revision, role)
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    syntax_ref = node.function_syntax_ref
    name_span = node.function_name_span
    if node.kind.function_call? && replaced_call_index == node.ref.index
      syntax_ref = replacement_syntax_ref || syntax_ref
      name_span = replacement_name_span || name_span
    end
    AdamasV2::ScalarNode.new(
      AdamasV2::NodeRef.new(arena, node.ref.index),
      node.kind,
      node.span,
      node.value,
      node.local_slot,
      node.name,
      children,
      node.bool_value,
      node.comparison_operators,
      node.comparison_middle_policies,
      node.function_ref,
      node.call_result_type,
      name_span,
      syntax_ref
    )
  end
  AdamasV2::ScalarTree.new(
    tree.revision,
    arena,
    AdamasV2::NodeRef.new(arena, tree.root.index),
    tree.local_count,
    nodes,
    tree.local_types,
    tree.local_names
  )
end

private def clone_function_slice_record(
  function : AdamasV2::ScalarFunction,
  body : AdamasV2::ScalarTree = function.body,
  parameters : Array(AdamasV2::ScalarParameter) = function.parameters,
) : AdamasV2::ScalarFunction
  AdamasV2::ScalarFunction.new(
    function.reference,
    function.name,
    function.name_span,
    function.definition_span,
    parameters,
    function.result_type,
    body,
    function.definition_ref
  )
end

module AdamasV2
  def self.function_slice_compile_tree_without_program(tree : ScalarTree, manifest : String) : String
    toolchain = NativeToolchain.new(manifest)
    output = File.join(
      ENV["TMPDIR"]? || "/private/tmp",
      "adamas-function-rejected-tree-#{Process.pid}"
    )
    LLVMScalarBackend.new(toolchain, manifest).compile(tree, output, true, "debug")
  end
end

describe AdamasV2::NativeSliceCompiler do
  it "compiles a direct function call through the source-only API and keeps product output silent" do
    source = "add(41)\ndef add(x : Int32) : Int32\n  x + 1\nend"
    {"debug", "release"}.each do |mode|
      function_slice_harness(source, "add-forty-one-#{mode}", mode, "VALUE 42\n")
    end
    function_slice_product(source, "add-product")
  end

  it "supports zero-arity calls, same-named locals and parameters, and declaration-only main" do
    cases = {
      {"zero-arity", "def seven() : Int32\n  7\nend\nseven()", "VALUE 7\n"},
      {"bound-local-direct-call", "f = 99\ndef f(x : Int32) : Int32\n  x + 1\nend\nf(2)", "VALUE 3\n"},
      {"bound-parameter-direct-call", "def f(x : Int32) : Int32\n  x + 1\nend\ndef use(f : Int32) : Int32\n  f(2)\nend\nuse(99)", "VALUE 3\n"},
      {"declarations-only", "def seven() : Int32\n  7\nend", "NO_VALUE\n"},
      {"trailing-definition", "def seven() : Int32\n  7\nend\n0\ndef unused() : Int32\n  8\nend", "VALUE 0\n"},
    }
    cases.each do |label, source, expected|
      function_slice_harness(source, label, "debug", expected)
    end
  end

  it "offers parentheses only for a unique zero-argument scalar signature in the Adamas profile" do
    adamas = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    crystal = AdamasV2::SourceLanguageProfile::Crystal
    scalar = "def helper() : Int32\n  1\nend\n"
    cases = {
      {adamas, scalar, ". Write 'helper()' for a scalar function call"},
      {adamas, "def helper() : String\n  \"x\"\nend\n", ""},
      {adamas, scalar + scalar, ""},
      {crystal, scalar, ""},
    }
    cases.each do |profile, declarations, hint|
      revision = function_slice_revision(declarations + "helper\n", "implicit-call-hint")
      parsed = AdamasV2::Parser.new(revision, language_profile: profile).parse
      parsed.status.complete?.should be_true, parsed.issue.try(&.message)
      lowered = AdamasV2::ScalarProgramLowerer.new(revision, parsed.tree.not_nil!, parse_result: parsed).lower
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
      diagnostic.message.should eq("unresolved implicit call helper#{hint}")
    end
  end

  it "preserves recursive frames, forward calls, and mutual recursion" do
    cases = {
      {
        "recursive-sum",
        "sum(10)\ndef sum(n : Int32) : Int32\n  if n == 0\n    0\n  else\n    n + sum(n - 1)\n  end\nend",
        "VALUE 55\n",
      },
      {
        "mutual-even-odd",
        "even(10)\ndef even(n : Int32) : Bool\n  if n == 0\n    true\n  else\n    odd(n - 1)\n  end\nend\ndef odd(n : Int32) : Bool\n  if n == 0\n    false\n  else\n    even(n - 1)\n  end\nend",
        "VALUE_BOOL true\n",
      },
    }
    cases.each do |label, source, expected|
      {"debug", "release"}.each do |mode|
        function_slice_harness(source, "#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "evaluates arguments left to right and propagates nested checked overflow" do
    ordered = "x = 1\npair((if true\n  x = x + 1\n  x\nelse\n  x\nend), x)\ndef pair(a : Int32, b : Int32) : Int32\n  a * 10 + b\nend"
    function_slice_harness(ordered, "argument-order-debug", "debug", "VALUE 22\n")

    overflow = "outer(2147483647)\ndef inner(x : Int32) : Int32\n  x + 1\nend\ndef outer(x : Int32) : Int32\n  inner(x)\nend"
    {"debug", "release"}.each do |mode|
      function_slice_harness(overflow, "nested-overflow-#{mode}", mode, "OVERFLOW\n")
    end

    dead_overflow = "if false\n  overflow()\nelse\n  7\nend\ndef overflow() : Int32\n  2147483647 + 1\nend"
    function_slice_harness(dead_overflow, "dead-valid-call", "debug", "VALUE 7\n")
  end

  it "checks reached definitions statically but leaves uncalled bodies lazy" do
    lazy = "def bad() : Int32\n  true\nend\n7"
    function_slice_harness(lazy, "unused-bool-result", "debug", "VALUE 7\n")

    dead_call = "if false\n  bad()\nelse\n  7\nend\ndef bad() : Int32\n  true\nend"
    function_slice_diagnostic(dead_call, "dead-static-demand", AdamasV2::NativeDiagnosticCode::InvalidType)

    unused_empty = "def empty() : Int32\nend\n8"
    function_slice_harness(unused_empty, "unused-empty-body", "debug", "VALUE 8\n")
    reached_empty = "empty()\ndef empty() : Int32\nend"
    function_slice_diagnostic(reached_empty, "reached-empty-body", AdamasV2::NativeDiagnosticCode::InvalidType)
  end

  it "rejects unresolved, mismatched, overloaded, and noncaptured calls without artifacts" do
    function_slice_diagnostic("missing()", "unresolved-direct", AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
    function_slice_diagnostic(
      "def take(x : Int32) : Int32\n  x\nend\ntake()",
      "wrong-arity",
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
    function_slice_diagnostic(
      "def take(x : Int32) : Int32\n  x\nend\ntake(true)",
      "wrong-argument-type",
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
    function_slice_diagnostic(
      "def same() : Int32\n  1\nend\ndef same() : Int32\n  2\nend\nsame()",
      "reached-overload",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
    function_slice_diagnostic(
      "x = 5\ndef no_capture() : Int32\n  x\nend\nno_capture()",
      "top-level-capture",
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall
    )
    function_slice_diagnostic(
      "def no_leak(x : Int32) : Int32\n  x\nend\nx",
      "parameter-leak",
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall
    )
  end
end

describe AdamasV2::ScalarProgram do
  it "checks FunctionRef owner and bounds before table lookup" do
    context = lower_function_slice_program("def f() : Int32\n  1\nend\nf()", "ref-boundaries")
    program = context[:program]
    function = program.functions.first
    program.resolve(function.reference).name.should eq("f")
    expect_raises(AdamasV2::FunctionRef::OwnerMismatchError) do
      program.resolve(AdamasV2::FunctionRef.new(AdamasV2::FunctionProgramOwner.issue, 0_i64))
    end
    {-1_i64, program.functions.size.to_i64, Int64::MAX}.each do |slot|
      expect_raises(AdamasV2::FunctionRef::InvalidIndexError) do
        program.resolve(AdamasV2::FunctionRef.new(program.owner, slot))
      end
    end
  end

  it "defensively copies parameter and call-signature metadata" do
    context = lower_function_slice_program(
      "def f(x : Int32, flag : Bool) : Int32\n  x\nend\nf(1, true)",
      "immutable-parameters"
    )
    function = context[:program].functions.first
    parameters = function.parameters
    parameters.clear
    function.parameters.size.should eq(2)

    seed = [AdamasV2::ScalarValueType::Int32, AdamasV2::ScalarValueType::Bool]
    resolved = AdamasV2::ScalarResolvedCall.new(function.reference, seed, AdamasV2::ScalarValueType::Int32)
    seed.clear
    resolved.parameter_types.size.should eq(2)
    exposed = resolved.parameter_types
    exposed.clear
    resolved.parameter_types.size.should eq(2)
  end

  it "rejects a call linked to another same-revision source call" do
    context = lower_function_slice_program(
      "def f(x : Int32) : Int32\n  x\nend\nf(1) + f(2)",
      "call-source-link"
    )
    program = context[:program]
    calls = program.main.nodes.select(&.kind.function_call?).sort_by(&.span.start_byte)
    calls.size.should eq(2)
    second_syntax_ref = calls.last.function_syntax_ref.not_nil!
    forged_main = clone_function_slice_tree(
      program.main,
      "forged-call-source",
      calls.first.ref.index,
      second_syntax_ref
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarProgram.new(context[:revision], context[:syntax_tree], forged_main, program.owner, program.functions)
    end
  end

  it "rejects swapped body/main source regions and a foreign-revision parameter span" do
    context = lower_function_slice_program(
      "def first(x : Int32) : Int32\n  x + 1\nend\ndef second(x : Int32) : Int32\n  x + 2\nend\nfirst(3) + second(4)",
      "program-source-links"
    )
    program = context[:program]
    functions = program.functions
    functions.size.should eq(2)

    swapped_body = clone_function_slice_tree(functions.last.body, "swapped-second-body")
    functions[0] = clone_function_slice_record(functions.first, swapped_body)
    expect_raises(ArgumentError) do
      AdamasV2::ScalarProgram.new(context[:revision], context[:syntax_tree], program.main, program.owner, functions)
    end

    functions = program.functions
    foreign_revision = function_slice_revision("foreign parameter bytes", "foreign-parameter-revision")
    first_parameter = functions.first.parameters.first
    foreign_parameter = AdamasV2::ScalarParameter.new(
      first_parameter.name,
      first_parameter.value_type,
      AdamasV2::SourceSpan.new(foreign_revision, first_parameter.name_span.start_byte, first_parameter.name_span.end_byte),
      first_parameter.syntax_ref
    )
    functions[0] = clone_function_slice_record(functions.first, parameters: [foreign_parameter])
    expect_raises(ArgumentError) do
      AdamasV2::ScalarProgram.new(context[:revision], context[:syntax_tree], program.main, program.owner, functions)
    end

    forged_main = clone_function_slice_tree(functions.last.body, "swapped-function-main")
    expect_raises(ArgumentError) do
      AdamasV2::ScalarProgram.new(context[:revision], context[:syntax_tree], forged_main, program.owner, program.functions)
    end
  end

  it "rejects function metadata on a non-call and a call tree without program authentication" do
    revision = function_slice_revision("", "noncall-metadata")
    arena = AdamasV2::ArenaId.create(revision, "noncall-metadata")
    owner = AdamasV2::FunctionProgramOwner.issue
    reference = AdamasV2::FunctionRef.new(owner, 0_i64)
    root = AdamasV2::ScalarNode.new(
      AdamasV2::NodeRef.new(arena, 0_i64),
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(revision, 0_i64, 0_i64),
      nil,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
      function_ref: reference
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(revision, arena, root.ref, 0, [root])
    end

    context = lower_function_slice_program("def f() : Int32\n  1\nend\nf()", "standalone-call-tree")
    call_tree = context[:program].main
    error = expect_raises(Exception) do
      AdamasV2.function_slice_compile_tree_without_program(call_tree, FUNCTION_SLICE_MANIFEST)
    end
    error.message.not_nil!.should contain("FunctionCall requires a validated ScalarProgram")
  end

  it "reports the source definition when the aggregate lowering budget is exhausted" do
    source = "def f() : Int32\n  1\nend\nf()"
    revision = function_slice_revision(source, "function-budget-range")
    syntax_tree = AdamasV2::Parser.new(revision).parse.tree.not_nil!
    definition = syntax_tree.nodes.find(&.kind.function_def?).not_nil!
    span = AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size)
    budget = AdamasV2::ScalarCompileBudget.new
    budget.consume!(span, AdamasV2::ScalarCompileBudget::MAX_ITEMS - 6)

    result = AdamasV2::ScalarProgramLowerer.new(revision, syntax_tree, budget).lower
    result.success?.should be_false
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
    diagnostic_range = diagnostic.range.as(AdamasV2::SourceSpan)
    diagnostic_range.start_byte.should eq(definition.span.start_byte)
    diagnostic_range.end_byte.should eq(definition.span.end_byte)
  end
end
