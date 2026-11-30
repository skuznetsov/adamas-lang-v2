require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private PROJECT_NATIVE_MACRO_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private PROJECT_NATIVE_MACRO_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET
private PROJECT_NATIVE_MACRO_CONFIG   = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment

private def project_native_macro_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("native-macro-admission", "mem://native-macro-admission/#{label}", "root"),
    source.to_slice
  )
end

private def project_native_macro_parsed(
  scratch : String,
  source : String,
  extra_files : Hash(String, String) = {} of String => String,
) : AdamasV2::ParsedSourceSnapshot
  project_root = File.join(scratch, "project")
  FileUtils.mkdir_p(project_root)
  File.write(File.join(project_root, "main.cr"), source)
  extra_files.each do |relative_path, content|
    target = File.expand_path(relative_path, project_root)
    raise "project fixture file escaped its root" unless target.starts_with?(project_root + File::SEPARATOR)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, content)
  end

  provider = AdamasV2::FileSourceProvider.new(
    project_root: project_root,
    workspace_id: "native-macro-admission",
    resolution_root_id: "native-macro-admission-root"
  )
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    pinned_configuration: PROJECT_NATIVE_MACRO_CONFIG,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4,
      max_require_edges: 4,
      max_dependency_depth: 2,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 32_768_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
  )
  parsed = session.run(root_path: File.join(project_root, "main.cr"), target: PROJECT_NATIVE_MACRO_TARGET)
  parse_diagnostics = parsed.diagnostics.map { |diagnostic| "#{diagnostic.phase}/#{diagnostic.code}: #{diagnostic.message}" }.join("\n")
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase), parse_diagnostics
  parsed.diagnostic_count.should eq(0)
  parsed.parses.each_value { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
  parsed
end

private def project_native_macro_assert_graph_selected(parsed : AdamasV2::ParsedSourceSnapshot) : Nil
  sealed = AdamasV2::ProjectSourceOrigins.seal(
    parsed,
    AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 8,
      max_nodes: 20_000_i64,
      max_require_edges: 16_i64,
      max_events: 20_000_i64,
      max_unit_depth: 4,
      max_ast_depth: 256,
      max_total_source_bytes: 65_536_i64,
    ),
  )
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
  profile = AdamasV2::ProjectNativeCallGraphShapeProbe.build(origins, AdamasV2::ScalarCompileBudget.new)
  profile.selected_for_root?(origins.root_origin).should be_true
end

private def project_native_macro_assert_call(source : String, label : String, name : String) : Nil
  revision = project_native_macro_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  calls = parsed.tree.not_nil!.nodes.select { |node| node.kind.call? && node.name == name }
  calls.size.should eq(1), "#{label} must retain one source-owned #{name} call"
  calls.first.call_form.try(&.parenthesized_direct?).should eq(true), label
end

private def project_native_macro_expect_revision_admission_refusal(
  source : String,
  label : String,
  name : String,
  expected_call_form : AdamasV2::CallForm,
  require_call_refusal : Bool = true,
  require_aggregate_clear : Bool = false,
) : Nil
  revision = project_native_macro_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  tree.revision.same?(revision).should be_true, "#{label} tree must belong to the captured revision"
  calls = tree.nodes.select { |node| node.kind.call? && node.name == name }
  calls.size.should eq(1), "#{label} must retain exactly one source-owned #{name} call"
  call = calls.first
  tree.resolve(call.ref).same?(call).should be_true, "#{label} call must be the exact node in its captured tree"
  call.call_form.should eq(expected_call_form), label

  admission = AdamasV2::ProjectNativeMacroCallAdmission.for_revision(
    PROJECT_NATIVE_MACRO_TARGET,
    PROJECT_NATIVE_MACRO_CONFIG,
  )
  aggregate_refusal = admission.refusal_for_revision_effects(revision, tree)
  aggregate_refusal.should be_nil if require_aggregate_clear
  call_refusal = admission.refusal_for_revision_call(revision, tree, call)
  if require_call_refusal
    call_refusal.should_not be_nil, "#{label} must refuse this exact parser-owned call"
  else
    (aggregate_refusal || call_refusal).should_not be_nil,
      "#{label} must refuse either the aggregate effects or this exact call"
  end
end

private def project_native_macro_expect_revision_refusal(
  source : String,
  label : String,
  name : String,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-macro-#{label}") do |scratch|
    project_native_macro_assert_call(source, label, name)
    output = File.join(scratch, "native-output")
    result = AdamasV2::NativeSliceCompiler.new(
      PROJECT_NATIVE_MACRO_MANIFEST,
      PROJECT_NATIVE_MACRO_CONFIG
    ).compile(
      project_native_macro_revision(source, label),
      output,
      PROJECT_NATIVE_MACRO_TARGET,
      "debug",
      true
    )
    result.success?.should be_false, "#{label}: source call must be refused before native publication"
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    File.symlink?(output).should be_false
    Dir.glob(File.join(scratch, ".native-output.adamas-native-#{Process.pid}-*")).should be_empty
  end
end

private def project_native_macro_expect_snapshot_refusal(
  source : String,
  label : String,
  name : String?,
  graph_selected : Bool = false,
  extra_files : Hash(String, String) = {} of String => String,
  expected_project_call : String? = nil,
  expected_enum_macro_count : Int32 = 0,
  expected_message : String? = nil,
  expected_span_source : String? = nil,
  expected_span_text : String? = nil,
  expected_source_uri_suffix : String? = nil,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-macro-project-#{label}") do |scratch|
    if name
      project_native_macro_assert_call(source, label, name)
    end
    parsed = project_native_macro_parsed(scratch, source, extra_files)
    parsed.parses.size.should eq(1 + extra_files.size), "#{label} must fully parse every project unit"
    project_native_macro_assert_graph_selected(parsed) if graph_selected
    root_parse = parsed.parses[parsed.sources.root].not_nil!
    if name
      root_calls = root_parse.tree.not_nil!.nodes.select { |node| node.kind.call? && node.name == name }
      root_calls.size.should eq(1), "#{label} must preserve its call in the captured root unit"
    else
      hir_result = AdamasV2::ProjectHirSourceSnapshot.capture(
        parsed,
        AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 8,
          max_nodes: 20_000_i64,
          max_require_edges: 16,
          max_events: 20_000_i64,
          max_unit_depth: 4,
          max_ast_depth: 256,
          max_total_source_bytes: 65_536_i64,
        ),
      )
      hir_result.should be_a(AdamasV2::ProjectHirSourceSnapshot), "#{label} must produce an exact source inventory"
      inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(
        hir_result.as(AdamasV2::ProjectHirSourceSnapshot),
      )
      root_calls = inventory.call_sites.select { |site| site.source_ref.unit_key == parsed.sources.root }
      root_calls.should be_empty, "#{label} must exercise a project effect without a root runtime call"
      if expected_enum_macro_count > 0
        tree = root_parse.tree.not_nil!
        enum_node = tree.nodes.find(&.kind.enum_def?).not_nil!
        body = tree.resolve(enum_node.children.last)
        macro_refs = body.children.select do |ref|
          tree.resolve(ref).kind.in?(
            AdamasV2::SyntaxNodeKind::MacroExpression,
            AdamasV2::SyntaxNodeKind::MacroOutputExpression,
            AdamasV2::SyntaxNodeKind::MacroTemplateIf,
            AdamasV2::SyntaxNodeKind::MacroTemplateUnless,
            AdamasV2::SyntaxNodeKind::MacroTemplateFor,
            AdamasV2::SyntaxNodeKind::MacroTemplateBegin
          )
        end
        macro_refs.size.should eq(expected_enum_macro_count), label
        macro_unknowns = inventory.unknowns.select do |unknown|
          unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedMacro &&
            unknown.node.source_ref.unit_key == parsed.sources.root
        end
        macro_unknowns.size.should eq(expected_enum_macro_count), label
        macro_unknowns.each do |unknown|
          macro_refs.should contain(unknown.node.source_ref.node_ref), label
          unknown.lexical_owner.not_nil!.source_ref.node_ref.should eq(enum_node.ref), label
        end
      end
    end
    if expected_project_call
      project_calls = parsed.parses.values.flat_map do |parse_result|
        parse_result.tree.not_nil!.nodes.select { |node| node.kind.call? && node.name == expected_project_call }
      end
      project_calls.size.should eq(1), "#{label} must preserve exactly one #{expected_project_call} call in the project"
    end

    output = File.join(scratch, "native-output")
    result = AdamasV2::NativeSliceCompiler.new(
      PROJECT_NATIVE_MACRO_MANIFEST,
      PROJECT_NATIVE_MACRO_CONFIG
    ).compile(
      parsed,
      output,
      PROJECT_NATIVE_MACRO_TARGET,
      "debug",
      true
    )
    result.success?.should be_false, "#{label}: captured call must be refused before native publication"
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq(expected_message.not_nil!) if expected_message
    if span_text = expected_span_text
      source_text = expected_span_source.not_nil!
      unit = if uri_suffix = expected_source_uri_suffix
               parsed.sources.units.values.find { |captured| captured.key.uri.ends_with?(uri_suffix) }.not_nil!
             else
               parsed.sources.units[parsed.sources.root]
             end
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(unit.revision)
      expected_start = source_text.index(span_text).not_nil!.to_i64
      span.start_byte.should eq(expected_start), "#{label} diagnostic must point to its authored source token"
      span.end_byte.should eq(expected_start + span_text.bytesize)
    end
    File.exists?(output).should be_false
    File.symlink?(output).should be_false
    Dir.glob(File.join(scratch, ".native-output.adamas-native-#{Process.pid}-*")).should be_empty
  end
end

private def project_native_macro_expect_revision_effect_refusal(
  source : String,
  label : String,
  expected_message : String,
  expected_span_text : String,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-macro-effect-#{label}") do |scratch|
    revision = project_native_macro_revision(source, label)
    output = File.join(scratch, "native-output")
    result = AdamasV2::NativeSliceCompiler.new(
      PROJECT_NATIVE_MACRO_MANIFEST,
      PROJECT_NATIVE_MACRO_CONFIG
    ).compile(revision, output, PROJECT_NATIVE_MACRO_TARGET, "debug", true)
    result.success?.should be_false, "#{label}: declaration effects must be refused before native publication"
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq(expected_message)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.validate_for!(revision)
    expected_start = source.index(expected_span_text).not_nil!.to_i64
    span.start_byte.should eq(expected_start)
    span.end_byte.should eq(expected_start + expected_span_text.bytesize)
    File.exists?(output).should be_false
    File.symlink?(output).should be_false
    Dir.glob(File.join(scratch, ".native-output.adamas-native-#{Process.pid}-*")).should be_empty
  end
end

private def project_native_macro_assert_revision_value(source : String, label : String, expected : String) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-macro-control-#{label}") do |scratch|
    output = File.join(scratch, "native-output")
    result = AdamasV2::NativeSliceCompiler.new(
      PROJECT_NATIVE_MACRO_MANIFEST,
      PROJECT_NATIVE_MACRO_CONFIG
    ).compile(
      project_native_macro_revision(source, label),
      output,
      PROJECT_NATIVE_MACRO_TARGET,
      "debug",
      true
    )
    result.success?.should be_true, result.diagnostic.try(&.message)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
    status.success?.should be_true
    stdout.to_s.should eq(expected)
    stderr.to_s.should eq("")
  end
end

private def project_native_macro_assert_snapshot_value(
  source : String,
  label : String,
  expected : String,
  extra_files : Hash(String, String) = {} of String => String,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-macro-control-project-#{label}") do |scratch|
    parsed = project_native_macro_parsed(scratch, source, extra_files)
    parsed.parses.size.should eq(1 + extra_files.size), "#{label} must fully parse every project unit"
    output = File.join(scratch, "native-output")
    result = AdamasV2::NativeSliceCompiler.new(
      PROJECT_NATIVE_MACRO_MANIFEST,
      PROJECT_NATIVE_MACRO_CONFIG
    ).compile(
      parsed,
      output,
      PROJECT_NATIVE_MACRO_TARGET,
      "debug",
      true
    )
    result.success?.should be_true, result.diagnostic.try(&.message)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
    status.success?.should be_true
    stdout.to_s.should eq(expected)
    stderr.to_s.should eq("")
  end
end

describe "native macro admission boundary" do
  it "identifies the rejected class variable by name" do
    source = "module Counter\n  @@count\nend\n42\n"
    project_native_macro_expect_revision_effect_refusal(
      source,
      "class-variable-effect",
      "native macro admission cannot model class variable '@@count' declaration effects",
      "@@count",
    )
  end

  it "reports a direct enum declaration and its name through revision admission" do
    source = "enum RevisionStatus : Int32\n  Ready = 0\nend\n42\n"
    project_native_macro_expect_revision_effect_refusal(
      source,
      "revision-enum-source-span",
      "native macro admission cannot model enum 'RevisionStatus' declaration effects",
      "RevisionStatus",
    )
  end

  it "reports an enum in the authenticated require closure at its owning source name" do
    root_source = "require \"./lib/remote_status\"\n42\n"
    dependency_source = "enum RemoteStatus : Int32\n  Ready = 0\nend\n"
    project_native_macro_expect_snapshot_refusal(
      root_source,
      "dependency-enum-source-span",
      nil,
      extra_files: {"lib/remote_status.cr" => dependency_source},
      expected_message: "native macro admission cannot model enum 'RemoteStatus' declaration effects",
      expected_span_source: dependency_source,
      expected_span_text: "RemoteStatus",
      expected_source_uri_suffix: "/lib/remote_status.cr",
    )
  end

  it "refuses private root and protected nominal macros before native publication" do
    private_source = <<-CRYSTAL
      private macro private_marker(*values)
        {% for byte, i in values %}
          {{template_loop_call(byte, i)}}
        {% end %}
        %buffer
        %buffer{index_probe(0)}
      end

      42
      CRYSTAL
    parsed = AdamasV2::Parser.new(project_native_macro_revision(private_source, "private-root-macro")).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    private_tree = parsed.tree.not_nil!
    macro_vars = private_tree.nodes.select { |node| node.kind.macro_var? && node.name == "buffer" }
    macro_vars.size.should eq(2)
    indexed_macro_var = macro_vars.find { |node| !node.children.empty? }.not_nil!
    private_tree.resolve(indexed_macro_var.children.first).name.should eq("index_probe")
    template_for = private_tree.nodes.find(&.kind.macro_template_for?).not_nil!
    template_for.children.size.should eq(4)
    template_for.children[0, 2].map { |ref| private_tree.resolve(ref).name }.should eq(["byte", "i"])
    private_tree.nodes.any? { |node| node.kind.call? && node.name == "template_loop_call" }.should be_true
    project_native_macro_expect_snapshot_refusal(private_source, "private-root-macro", nil)

    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "protected-nominal-macro", nil)
      class ProtectedMacroContainer
        protected macro protected_marker
        end
      end

      42
      CRYSTAL
  end

  it "refuses a standalone macro begin without publishing its template calls or declarations" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "standalone-macro-begin", nil)
      {% begin %}{{ hidden_template_call() }}
      def generated_from_template
        generated_template_call()
      end
      {% end %}

      42
      CRYSTAL
  end

  it "refuses a standalone macro unless without publishing its template calls or declarations" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "standalone-macro-unless", nil)
      {% unless false %}{{ hidden_unless_call() }}
      def generated_from_unless
        generated_unless_call()
      end
      {% end %}

      42
      CRYSTAL
  end

  it "refuses a standalone macro for before native publication" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "standalone-macro-for", nil)
      {% for item in macro_for_header_probe() %}
        {{macro_for_body_probe(item)}}
      {% end %}

      42
      CRYSTAL
  end

  it "refuses an enum containing only direct macro forms before native publication" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "enum-direct-macro-forms", nil, expected_enum_macro_count: 6)
      enum TemplateOnly
        {% 1 %}
        {{ 2 }}
        {% if true %}HiddenIf = 3{% end %}
        {% unless false %}HiddenUnless = 4{% end %}
        {% for item in items %}HiddenFor = item{% end %}
        {% begin %}HiddenBegin = 5{% end %}
      end
      CRYSTAL
  end

  it "refuses standalone macro controls inside an uncalled root function before native publication" do
    [
      {"{% begin %}", "MacroTemplateBegin", "begin"},
      {"{% if true %}", "MacroTemplateIf", "if"},
      {"{% unless false %}", "MacroTemplateUnless", "unless"},
    ].each do |opener, kind, label|
      source = "def dormant : Int32\n" +
               "  #{opener}{{ hidden_template_call() }}\n" +
               "  def generated_from_template\n" +
               "    generated_template_call()\n" +
               "  end\n" +
               "  {% end %}\n" +
               "  1\n" +
               "end\n\n" +
               "42\n"

      revision = project_native_macro_revision(source, "uncalled-function-macro-#{label}")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      function = tree.nodes.find { |node|
        (node.kind.function_def? || node.kind.method_def?) && node.name == "dormant"
      }.not_nil!
      template_control = tree.nodes.find { |node| node.kind.to_s == kind }.not_nil!
      template_control.span.start_byte.should be >= function.span.start_byte
      template_control.span.end_byte.should be <= function.span.end_byte
      tree.nodes.any? { |node| node.kind.call? && node.name == "hidden_template_call" }.should be_true

      project_native_macro_expect_snapshot_refusal(source, "uncalled-function-macro-#{label}", nil)
    end
  end

  it "refuses the root record macro collision in the SourceRevision overload" do
    project_native_macro_expect_revision_refusal(<<-CRYSTAL, "root-record-revision", "record")
      def record(value : Int32) : Int32
        value
      end

      record(7)
      CRYSTAL
  end

  it "refuses the root debugger macro collision in the SourceRevision overload" do
    project_native_macro_expect_revision_refusal(<<-CRYSTAL, "root-debugger-revision", "debugger")
      def debugger() : Int32
        7
      end

      debugger()
      CRYSTAL
  end

  it "refuses the root record macro collision in the parsed-project overload" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "root-record-project", "record")
      def record(value : Int32) : Int32
        value
      end

      record(7)
      CRYSTAL
  end

  it "refuses a declaration-time record macro effect in the SourceRevision overload" do
    project_native_macro_expect_revision_refusal(<<-CRYSTAL, "module-record-revision", "record")
      module IgnoredMacroBody
        record(7)
      end

      42
      CRYSTAL
  end

  it "refuses a declaration-time record macro effect in the parsed-project overload" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "module-record-project", "record")
      module IgnoredMacroBody
        record(7)
      end

      42
      CRYSTAL
  end

  it "refuses Extend declaration effects in revision and parsed-project macro admission" do
    source = "module ExtendMacroTarget\n  extend External\nend\n"
    revision = project_native_macro_revision(source, "extend-revision")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "Extend" }.should eq(1)

    admission = AdamasV2::ProjectNativeMacroCallAdmission.for_revision(
      PROJECT_NATIVE_MACRO_TARGET,
      PROJECT_NATIVE_MACRO_CONFIG,
    )
    admission.refusal_for_revision_effects(revision, tree).should eq(
      "native macro admission cannot model Extend declaration effects"
    )

    project_native_macro_expect_snapshot_refusal(source, "module-extend-project", nil)
  end

  it "refuses the root debugger macro collision in the parsed-project overload" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "root-debugger-project", "debugger")
      def debugger() : Int32
        7
      end

      debugger()
      CRYSTAL
  end

  it "admits a zero-argument ordinary record after the macro arity does not match in the SourceRevision overload" do
    project_native_macro_assert_revision_value(<<-CRYSTAL, "zero-argument-record-revision", "VALUE 42\n")
      def record() : Int32
        42
      end

      record()
      CRYSTAL
  end

  it "admits a zero-argument ordinary record after the macro arity does not match in the parsed-project overload" do
    project_native_macro_assert_snapshot_value(<<-CRYSTAL, "zero-argument-record-project", "VALUE 42\n")
      def record() : Int32
        42
      end

      record()
      CRYSTAL
  end

  it "refuses a selected free helper whose body call collides with the debugger macro" do
    project_native_macro_expect_revision_refusal(<<-CRYSTAL, "selected-helper-debugger-body", "debugger")
      def debugger() : Int32
        7
      end

      def selected_helper() : Int32
        debugger()
      end

      selected_helper()
      CRYSTAL
  end

  it "keeps an uncalled function with a macro-shaped body call lazy" do
    project_native_macro_assert_revision_value(<<-CRYSTAL, "uncalled-debugger-body", "VALUE 42\n")
      def unused_helper() : Int32
        debugger()
      end

      42
      CRYSTAL
  end

  it "refuses the record collision after the explicit-signature graph lane is selected" do
    project_native_macro_expect_snapshot_refusal(<<-CRYSTAL, "graph-record-collision", "record", true)
      def record(value : ::Int32) : ::Int32
        value
      end

      record(7)
      CRYSTAL
  end

  it "keeps an ordinary explicitly typed free call admitted in the SourceRevision overload" do
    project_native_macro_assert_revision_value(<<-CRYSTAL, "plus-one-revision", "VALUE 42\n")
      def plus_one(value : Int32) : Int32
        value + 1
      end

      plus_one(41)
      CRYSTAL
  end

  it "keeps a direct nominal getter admitted in the parsed-project overload" do
    project_native_macro_assert_snapshot_value(<<-CRYSTAL, "fresh-getter-project", "VALUE 42\n")
      class FreshGetter
        def self.getter : ::Int32
          42
        end
      end

      FreshGetter.getter()
      CRYSTAL
  end

  it "keeps an absolute nominal receiver getter admitted in the parsed-project overload" do
    project_native_macro_assert_snapshot_value(<<-CRYSTAL, "absolute-fresh-getter-project", "VALUE 42\n")
      class FreshGetter
        def self.getter : ::Int32
          42
        end
      end

      ::FreshGetter.getter()
      CRYSTAL
  end

  it "refuses a macro lookup on Object despite a reopened source getter Def stop" do
    project_native_macro_expect_revision_admission_refusal(<<-CRYSTAL, "reopened-object-getter-macro", "getter", AdamasV2::CallForm::ReceiverParenthesized, false)
      class Object
        def self.getter : ::Int32
          42
        end
      end

      Object.getter()
      CRYSTAL
  end

  it "does not treat a same-leaf getter under a different namespace as the declared receiver" do
    project_native_macro_expect_revision_admission_refusal(<<-CRYSTAL, "wrong-owner-fresh-getter", "getter", AdamasV2::CallForm::ReceiverParenthesized)
      class FreshGetter
        def self.getter : ::Int32
          42
        end
      end

      Wrong::FreshGetter.getter()
      CRYSTAL
  end

  it "checks inherited macro lookup before an ordinary root Def in a class method" do
    project_native_macro_expect_revision_admission_refusal(<<-CRYSTAL, "class-method-implicit-getter-macro", "getter", AdamasV2::CallForm::ParenthesizedDirect, false, true)
      def getter() : ::Int32
        42
      end

      class Fresh
        def self.run : ::Int32
          getter()
        end
      end

      Fresh.run()
      CRYSTAL
  end

  it "refuses a macro effect in a required helper even when the root has no call" do
    project_native_macro_expect_snapshot_refusal(
      "require \"./helper\"\n42\n",
      "required-helper-record-effect",
      nil,
      extra_files: {"helper.cr" => "module IgnoredMacroBody\n  record(7)\nend\n"},
      expected_project_call: "record",
    )
  end

  it "executes an ordinary helper from an effect-free required file" do
    project_native_macro_assert_snapshot_value(
      "require \"./helper\"\nplus_one(41)\n",
      "required-helper-plus-one",
      "VALUE 42\n",
      {"helper.cr" => "def plus_one(value : Int32) : Int32\n  value + 1\nend\n"},
    )
  end
end
