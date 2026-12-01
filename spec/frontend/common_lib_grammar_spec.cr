require "../spec_helper"
require "digest/sha256"
require "file_utils"
require "json"
require "random/secure"
require "./syntax_tree_mutation_helpers"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"
require "../support/toolchain_manifest"

private def common_lib_parse(
  source : String,
  label : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-lib-grammar", "mem://common-lib-grammar/#{label}", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def common_lib_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_lib_nodes(tree : AdamasV2::SyntaxTree, kind : String) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == kind }
end

private def common_lib_descendant?(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef, kind : String, name : String? = nil) : Bool
  node = tree.resolve(root)
  return true if node.kind.to_s == kind && (name.nil? || node.name == name)
  node.children.any? { |child| common_lib_descendant?(tree, child, kind, name) }
end

private def common_lib_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  ref : AdamasV2::NodeRef = node.ref,
  name_override : String? = nil,
  is_struct : Bool? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    span,
    name_override || node.name,
    node.value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    is_struct.nil? ? node.is_struct : is_struct.not_nil!,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    node.block_parameters,
    header_span,
    node.multi_assignment_layout,
    node.external_parameter_name,
    node.float_literal,
    regex_options: node.regex_options,
  )
end

private def common_lib_rebind_revision(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : NamedTuple(
  revision: AdamasV2::SourceRevision,
  arena: AdamasV2::ArenaId,
  root: AdamasV2::NodeRef,
  nodes: Array(AdamasV2::SyntaxNode),
)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  remap_ref = ->(ref : AdamasV2::NodeRef) { AdamasV2::NodeRef.new(arena, ref.index) }
  remap_span = ->(span : AdamasV2::SourceSpan?) do
    span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
  end
  nodes = tree.nodes.map do |node|
    AdamasV2::SyntaxNode.new(
      remap_ref.call(node.ref),
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      node.children.map { |child| remap_ref.call(child) },
      node.call_form,
      remap_span.call(node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      remap_span.call(node.end_span),
      node.integer_literal,
      node.block_parameters,
      remap_span.call(node.header_span),
      node.multi_assignment_layout,
      node.external_parameter_name,
      node.float_literal,
      regex_options: node.regex_options
    )
  end
  {revision: revision, arena: arena, root: remap_ref.call(tree.root), nodes: nodes}
end

private def common_lib_visibility_wrapper_fixture(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  member_kind : String,
) : NamedTuple(
  revision: AdamasV2::SourceRevision,
  arena: AdamasV2::ArenaId,
  root: AdamasV2::NodeRef,
  nodes: Array(AdamasV2::SyntaxNode),
)
  fixture = common_lib_rebind_revision(tree, source, label)
  revision = fixture[:revision]
  arena = fixture[:arena]
  body = fixture[:nodes].find { |node| node.kind.lib_body? }.not_nil!
  member = fixture[:nodes].find { |node| node.kind.to_s == member_kind }.not_nil!
  insertion_index = body.ref.index
  wrapper_ref = AdamasV2::NodeRef.new(arena, insertion_index)
  wrapper_span = AdamasV2::SourceSpan.new(
    revision,
    member.span.start_byte - "private ".bytesize.to_i64,
    member.span.end_byte
  )
  remap_ref = ->(ref : AdamasV2::NodeRef) do
    index = ref.index >= insertion_index ? ref.index + 1 : ref.index
    AdamasV2::NodeRef.new(arena, index)
  end
  nodes = [] of AdamasV2::SyntaxNode
  fixture[:nodes].each do |node|
    if node.ref == body.ref
      wrapper = AdamasV2::SyntaxNode.new(
        wrapper_ref,
        AdamasV2::SyntaxNodeKind::VisibilityModifier,
        wrapper_span,
        nil,
        nil,
        [member.ref],
        visibility: AdamasV2::DeclarationVisibility::Private
      )
      nodes << wrapper
    end

    span = if node.ref == body.ref
             AdamasV2::SourceSpan.new(revision, wrapper_span.start_byte, node.span.end_byte)
           else
             node.span
           end
    children = if node.ref == body.ref
                 [wrapper_ref]
               else
                 node.children.map { |child| remap_ref.call(child) }
               end
    nodes << common_lib_copy_node(node, children, span, ref: remap_ref.call(node.ref))
  end
  {revision: revision, arena: arena, root: remap_ref.call(fixture[:root]), nodes: nodes}
end

private def common_lib_wire_attempt(
  source : String,
  label : String,
  candidate_schema_id : String?,
) : {AdamasV2::ParseResult, CandidateSourceClosureTree::SerializedMember, JSON::Any}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-lib-wire", "mem://common-lib-wire/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64, "b" * 64, "c" * 40, "1.21.1", "d" * 40, "e" * 40, "f" * 64,
    candidate_schema_id
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/common_lib_wire_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source)
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  {result, serialized, JSON.parse(String.new(serialized.bytes))}
end

private COMMON_LIB_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private COMMON_LIB_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def common_lib_assert_native_refusal(source : String, label : String) : Nil
  output = File.join(
    ENV["TMPDIR"]? || Dir.tempdir,
    "adamas-v2-common-lib-native-#{Process.pid}-#{label}-#{Random::Secure.rand(UInt64)}"
  )
  File.exists?(output).should be_false
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-lib-native", "mem://common-lib-native/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse.status.should eq(AdamasV2::ParseStatus::Complete)
  result = AdamasV2::NativeSliceCompiler.new(COMMON_LIB_NATIVE_MANIFEST).compile(
    revision, output, COMMON_LIB_NATIVE_TARGET, "debug", true
  )
  result.success?.should be_false
  result.executable_path.should be_nil
  result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  File.exists?(output).should be_false
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(output) if output
end

private def common_lib_project_inventory(source : String, label : String) : {AdamasV2::ProjectHirSourceSnapshot, AdamasV2::ProjectDeclarationInventory}
  parent = File.realpath(Dir.tempdir)
  root = File.join(parent, "adamas-v2-common-lib-inventory-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
  Dir.mkdir(root, 0o700)
  source_path = File.join(root, "root.cr")
  begin
    File.write(source_path, source)
    provider = AdamasV2::FileSourceProvider.new(
      project_root: root,
      workspace_id: "common-lib-grammar-spec",
      resolution_root_id: "common-lib-grammar-spec-root"
    )
    parsed = AdamasV2::CompileSession.new(
      source_provider: provider,
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 2,
        max_require_edges: 2_i64,
        max_dependency_depth: 2,
        max_file_bytes: 16_384_i64,
        max_aggregate_bytes: 32_768_i64,
        parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
      )
    ).run(root_path: source_path)
    parsed.parses.size.should eq(1), label
    parsed.parses.values.first.status.should eq(AdamasV2::ParseStatus::Complete), label
    parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase), label
    snapshot_result = AdamasV2::ProjectHirSourceSnapshot.capture(
      parsed,
      AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 2,
        max_nodes: 4_000_i64,
        max_require_edges: 2_i64,
        max_events: 4_000_i64,
        max_unit_depth: 2,
        max_ast_depth: 128,
        max_total_source_bytes: 32_768_i64
      )
    )
    snapshot_result.should be_a(AdamasV2::ProjectHirSourceSnapshot), label
    snapshot = snapshot_result.as(AdamasV2::ProjectHirSourceSnapshot)
    {snapshot, AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)}
  ensure
    File.delete(source_path) if File.file?(source_path) && !File.symlink?(source_path)
    Dir.delete(root) if Dir.exists?(root) && !File.symlink?(root)
  end
end

describe "common lib and FFI grammar" do
  it "represents the LibC FFI declarations as an owned library body" do
    source = "lib LibC\n  fun dlopen(path : UInt8*, mode : Int32) : Void*\n  fun dlsym(handle : Void*, symbol : UInt8*) : Void*\n  fun dlclose(handle : Void*) : Int32\nend\n"
    result = common_lib_parse(source, "target-libc")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    libs = common_lib_nodes(tree, "LibDef")
    libs.size.should eq(1)
    library = libs.first
    library.children.size.should eq(2)
    library.end_span.should_not be_nil
    common_lib_text(result, library.end_span.not_nil!).should eq("end")

    path = tree.resolve(library.children[0])
    path.kind.to_s.should eq("Path")
    path.children.size.should eq(1)
    path_segment = tree.resolve(path.children[0])
    path_segment.kind.to_s.should eq("PathSegment")
    path_segment.name.should eq("LibC")

    body = tree.resolve(library.children[1])
    body.kind.to_s.should eq("LibBody")
    declarations = body.children.map { |child| tree.resolve(child) }
    declarations.map(&.kind.to_s).should eq(["LibFunctionDecl", "LibFunctionDecl", "LibFunctionDecl"])
    declarations.map(&.name).should eq(["dlopen", "dlsym", "dlclose"])
    declarations.each do |declaration|
      declaration.name_span.should_not be_nil
      common_lib_text(result, declaration.name_span.not_nil!).should eq(declaration.name.not_nil!)
    end

    first = declarations.first
    first.children.map { |child| tree.resolve(child).kind.to_s }.should eq([
      "LibFunctionParameters",
      "LibFunctionResult",
    ])
    parameters = tree.resolve(first.children[0])
    common_lib_text(result, parameters.span).should eq("(path : UInt8*, mode : Int32)")
    parameter_nodes = parameters.children.map { |child| tree.resolve(child) }
    parameter_nodes.map(&.kind.to_s).should eq(["LibFunctionParameter", "LibFunctionParameter"])
    parameter_nodes.map(&.name).should eq(["path", "mode"])
    parameter_nodes.each do |parameter|
      parameter.name_span.should_not be_nil
      parameter.children.size.should eq(1)
    end
    parameter_nodes.first.children.map { |child| tree.resolve(child).kind.to_s }.should eq(["PointerType"])
    parameter_nodes.last.children.map { |child| tree.resolve(child).kind.to_s }.should eq(["Path"])

    result_node = tree.resolve(first.children[1])
    result_node.kind.to_s.should eq("LibFunctionResult")
    common_lib_text(result, result_node.span).should eq(": Void*")
    result_node.children.size.should eq(1)
    tree.resolve(result_node.children[0]).kind.to_s.should eq("PointerType")
  end

  it "preserves contextual FFI names and fixed-array parameter and result types" do
    source = "lib LibCrypto\n  fun asn1_string_print = ASN1_STRING_print(out : Bio*, v : ASN1_STRING) : Int\n  fun keyword_names(if : Int32, end : Int32)\n  fun fixed_array(value : UInt8[128]) : UInt8[128]\nend\n"
    result = common_lib_parse(source, "ffi-contextual-parameter-name")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    library = common_lib_nodes(tree, "LibDef").first
    body = tree.resolve(library.children.last)
    function = tree.resolve(body.children.first)
    function.kind.to_s.should eq("LibFunctionDecl")
    function.name.should eq("asn1_string_print")
    function.name_span.should_not be_nil
    common_lib_text(result, function.name_span.not_nil!).should eq("asn1_string_print")
    function.children.map { |reference| tree.resolve(reference).kind.to_s }.should eq([
      "LibExternalName", "LibFunctionParameters", "LibFunctionResult",
    ])

    external_name = tree.resolve(function.children[0])
    external_name.value.should eq("ASN1_STRING_print")
    common_lib_text(result, external_name.span).should eq("ASN1_STRING_print")

    parameters = tree.resolve(function.children[1])
    common_lib_text(result, parameters.span).should eq("(out : Bio*, v : ASN1_STRING)")
    parameter_nodes = parameters.children.map { |reference| tree.resolve(reference) }
    parameter_nodes.map(&.name).should eq(["out", "v"])
    parameter_nodes.each do |parameter|
      parameter.name_span.should_not be_nil
      common_lib_text(result, parameter.name_span.not_nil!).should eq(parameter.name.not_nil!)
      parameter.children.size.should eq(1)
    end
    out_type = tree.resolve(parameter_nodes.first.children.first)
    out_type.kind.to_s.should eq("PointerType")
    common_lib_text(result, out_type.span).should eq("Bio*")
    v_type = tree.resolve(parameter_nodes.last.children.first)
    v_type.kind.to_s.should eq("Path")
    common_lib_text(result, v_type.span).should eq("ASN1_STRING")

    result_node = tree.resolve(function.children[2])
    result_node.kind.to_s.should eq("LibFunctionResult")
    common_lib_text(result, result_node.span).should eq(": Int")
    result_node.children.size.should eq(1)
    result_type = tree.resolve(result_node.children.first)
    result_type.kind.to_s.should eq("Path")
    common_lib_text(result, result_type.span).should eq("Int")

    keyword_function = body.children.map { |reference| tree.resolve(reference) }
      .find { |declaration| declaration.name == "keyword_names" }.not_nil!
    keyword_function.name.should eq("keyword_names")
    keyword_parameters = tree.resolve(keyword_function.children.first)
    keyword_parameter_nodes = keyword_parameters.children.map { |reference| tree.resolve(reference) }
    keyword_parameter_nodes.map(&.name).should eq(["if", "end"])
    keyword_parameter_nodes.each do |parameter|
      parameter.name_span.should_not be_nil
      common_lib_text(result, parameter.name_span.not_nil!).should eq(parameter.name.not_nil!)
      parameter.children.size.should eq(1)
      keyword_type = tree.resolve(parameter.children.first)
      keyword_type.kind.to_s.should eq("Path")
      common_lib_text(result, keyword_type.span).should eq("Int32")
    end

    fixed_array_function = body.children.map { |reference| tree.resolve(reference) }
      .find { |declaration| declaration.name == "fixed_array" }.not_nil!
    fixed_array_parameters = tree.resolve(fixed_array_function.children.first)
    common_lib_text(result, fixed_array_parameters.span).should eq("(value : UInt8[128])")
    fixed_array_parameter = tree.resolve(fixed_array_parameters.children.first)
    fixed_array_parameter.name.should eq("value")
    fixed_array_parameter.name_span.should_not be_nil
    common_lib_text(result, fixed_array_parameter.name_span.not_nil!).should eq("value")
    fixed_array_type = tree.resolve(fixed_array_parameter.children.first)
    fixed_array_type.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    common_lib_text(result, fixed_array_type.span).should eq("UInt8[128]")
    fixed_array_type.children.map { |reference| common_lib_text(result, tree.resolve(reference).span) }
      .should eq(["UInt8", "128"])

    fixed_array_result = tree.resolve(fixed_array_function.children.last)
    common_lib_text(result, fixed_array_result.span).should eq(": UInt8[128]")
    common_lib_text(result, tree.resolve(fixed_array_result.children.first).span).should eq("UInt8[128]")
  end

  it "keeps grouped Proc type forms outside fixed-array FFI slots" do
    result = common_lib_parse(
      "lib LibGroupedProcArray\n  fun callback(value : (Int32 -> Int32)[2])\nend\n",
      "ffi-array-grouped-proc"
    )
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.should_not be_nil
  end

  it "keeps shared macro forms as ordered opaque LibBody members" do
    source = <<-CRYSTAL
      lib MacroProbe
        enum Values
          Ready = 1
        end
        fun before() : Int32
        {% value = 1 %}
        {{ value }}
        {% begin %}
          begin_value = 2
        {% end %}
        {% if flag?(:enabled) %}
          fun conditional_only() : Int32
          {% unless flag?(:nested) %}
            fun nested_only() : Int32
          {% end %}
        {% end %}
        {% unless flag?(:disabled) %}
          value = 3
        {% end %}
        {% for item in [1] %}
          value = item
        {% end %}
        fun after() : Int32
      end
    CRYSTAL
    result = common_lib_parse(source, "lib-direct-macro-members")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    library = common_lib_nodes(tree, "LibDef").first
    body = tree.resolve(library.children.last)
    members = body.children.map { |reference| tree.resolve(reference) }
    members.map(&.kind.to_s).should eq([
      "EnumDef",
      "LibFunctionDecl",
      "MacroExpression",
      "MacroOutputExpression",
      "MacroTemplateBegin",
      "MacroTemplateIf",
      "MacroTemplateUnless",
      "MacroTemplateFor",
      "LibFunctionDecl",
    ])
    members[1].name.should eq("before")
    members.last.name.should eq("after")
    common_lib_nodes(tree, "LibFunctionDecl").map(&.name).should eq(["before", "after"])

    enum_node = members.first
    enum_body = tree.resolve(enum_node.children.last)
    enum_body.children.map { |reference| tree.resolve(reference).kind.to_s }.should eq(["EnumMember"])

    macro_members = members[2...8]
    macro_sources = macro_members.map { |node| common_lib_text(result, node.span) }
    macro_sources[0].should eq("{% value = 1 %}")
    macro_sources[1].should eq("{{ value }}")
    macro_sources[2].starts_with?("{% begin %}").should be_true
    macro_sources[3].starts_with?("{% if flag?(:enabled) %}").should be_true
    macro_sources[4].starts_with?("{% unless flag?(:disabled) %}").should be_true
    macro_sources[5].starts_with?("{% for item in [1] %}").should be_true
    macro_sources.each_with_index do |macro_source, index|
      if index == 1
        macro_source.starts_with?("{{").should be_true
        macro_source.ends_with?("}}").should be_true
      else
        macro_source.starts_with?("{% ").should be_true
        macro_source.ends_with?("%}").should be_true
      end
    end

    conditional = macro_members[3]
    conditional_source = macro_sources[3]
    conditional_source.should contain("fun conditional_only() : Int32")
    conditional_source.should contain("fun nested_only() : Int32")
    common_lib_descendant?(tree, conditional.ref, "LibFunctionDecl").should be_false
  end

  it "shares direct macro for controls across root, aggregate, and Lib bodies" do
    for_source = "{% for item in [1] %}value = item\n{{ item }}{% end %}"
    cases = {
      {"root", "#{for_source}\nafter_call()\n", "Expressions", "Call", "after_call()"},
      {"aggregate", "lib C\n  struct S\n    #{for_source}\n    after : Int32\n  end\nend\n", "LibAggregateBody", "LibAggregateField", "after : Int32"},
      {"lib", "lib C\n  #{for_source}\n  fun after() : Int32\nend\n", "LibBody", "LibFunctionDecl", "after"},
    }

    cases.each do |(label, source, owner_kind, next_kind, next_value)|
      result = common_lib_parse(source, "direct-macro-for-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      next unless result.status.complete?

      tree = result.tree.not_nil!
      owner = owner_kind == "Expressions" ? tree.resolve(tree.root) : common_lib_nodes(tree, owner_kind).first
      owner.kind.to_s.should eq(owner_kind), label
      direct_members = owner.children.map { |reference| tree.resolve(reference) }
      direct_members.map(&.kind.to_s).should eq(["MacroTemplateFor", next_kind]), label
      direct_macros = direct_members.select { |node| node.kind.to_s == "MacroTemplateFor" }
      common_lib_text(result, direct_macros.first.span).should eq(for_source), label
      next_member = direct_members.last
      if next_kind == "LibFunctionDecl"
        next_member.name.should eq(next_value), label
      else
        common_lib_text(result, next_member.span).should eq(next_value), label
      end
    end
  end

  it "parses parenthesized input lists in direct Lib FFI callback types" do
    source = "lib LibCallbackParameterProbe\n  fun BIO_meth_set_read(BioMethod*, (Bio*, Char*, Int) -> Int)\nend\n"
    result = common_lib_parse(source, "lib-parenthesized-callback-parameter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?
    result.issue.should be_nil

    tree = result.tree.not_nil!
    declaration = common_lib_nodes(tree, "LibFunctionDecl").first
    declaration.name.should eq("BIO_meth_set_read")
    parameters = tree.resolve(declaration.children.first)
    parameters.children.size.should eq(2)
    first_type = tree.resolve(tree.resolve(parameters.children[0]).children.first)
    first_type.kind.to_s.should eq("PointerType")
    common_lib_text(result, first_type.span).should eq("BioMethod*")

    callback_parameter = tree.resolve(parameters.children[1])
    callback_parameter.children.size.should eq(1)
    callback_type = tree.resolve(callback_parameter.children.first)
    callback_type.kind.to_s.should eq("ProcType")
    common_lib_text(result, callback_type.span).should eq("(Bio*, Char*, Int) -> Int")
    callback_type.children.size.should eq(2)
    inputs = tree.resolve(callback_type.children[0])
    inputs.kind.to_s.should eq("ProcTypeInputs")
    inputs.children.map { |reference| common_lib_text(result, tree.resolve(reference).span) }.should eq([
      "Bio*", "Char*", "Int",
    ])
    output = tree.resolve(callback_type.children[1])
    output.kind.to_s.should eq("Path")
    common_lib_text(result, output.span).should eq("Int")
    common_lib_text(result, callback_type.header_span.not_nil!).should eq("->")

    {
      {"zero-with-result", "lib LibCallbackParameterProbe\n  fun zero((-> Int32))\nend\n", 0, 1, true},
      {"zero-without-result", "lib LibCallbackParameterProbe\n  fun zero((->))\nend\n", 0, 1, true},
      {"one-input", "lib LibCallbackParameterProbe\n  fun one((Int32) -> Char*)\nend\n", 1, 1, false},
      {"grouped-bare-proc", "lib LibCallbackParameterProbe\n  fun grouped((Int32 -> Int32))\nend\n", 1, 1, true},
      {"following-parameter", "lib LibCallbackParameterProbe\n  fun boundary(BioMethod*, (Bio*, Char*, Int) -> Int, Int32)\nend\n", 3, 3, false},
    }.each do |(label, variant_source, input_count, parameter_count, grouped)|
      variant = common_lib_parse(variant_source, "lib-callback-#{label}")
      variant.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{variant.issue.try(&.message)}"
      variant.issue.should be_nil
      variant_tree = variant.tree.not_nil!
      variant_declaration = common_lib_nodes(variant_tree, "LibFunctionDecl").first
      variant_parameters = variant_tree.resolve(variant_declaration.children.first)
      variant_parameters.children.size.should eq(parameter_count), label
      variant_proc = common_lib_nodes(variant_tree, "ProcType").first
      variant_inputs = variant_tree.resolve(variant_proc.children.first)
      variant_inputs.children.size.should eq(input_count), label
      if grouped
        callback_root = variant_tree.resolve(variant_tree.resolve(variant_parameters.children.first).children.first)
        callback_root.kind.to_s.should eq("GroupedType"), label
      end
    end

    malformed_source = "lib LibCallbackParameterProbe\n  fun broken((Bio*, Char*, Int))\nend\n"
    malformed = common_lib_parse(malformed_source, "lib-parenthesized-callback-without-arrow")
    malformed.status.should eq(AdamasV2::ParseStatus::Rejected), malformed.issue.try(&.message)
    malformed.tree.should be_nil
    malformed.issue.should_not be_nil
  end

  it "diagnoses Adamas generic notation at the C binding ABI boundary" do
    profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    cases = [
      {"Array of Int32", "of", "'of' type notation"},
      {"type T", "type", "explicit type binder notation"},
    ]

    cases.each_with_index do |(type_text, marker, notation), index|
      source = "lib L; fun f(x : #{type_text}); end\n"
      result = common_lib_parse(source, "adamas-lib-abi-notation-#{index}", profile)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("#{notation} is outside the C binding ABI slice. Use concrete ABI types")
      span = issue.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(source.byte_index(marker).not_nil!.to_i64)
      source.byte_slice(span.start_byte.to_i, span.end_byte.to_i - span.start_byte.to_i).should eq(marker)
    end
  end

  it "keeps FFI callback types and typeof-owned type diagnostics in their own contexts" do
    profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    callback = common_lib_parse(
      "lib L\n  fun f(callback : (Int32) -> Int32)\nend\n",
      "adamas-lib-abi-callback",
      profile
    )
    callback.status.should eq(AdamasV2::ParseStatus::Complete), callback.issue.try(&.message)

    source = "lib L\n  fun f(value : typeof(value.as(Array of Int32)))\nend\n"
    nested = common_lib_parse(source, "adamas-lib-abi-typeof-reentry", profile)
    nested.status.should eq(AdamasV2::ParseStatus::Unsupported), nested.issue.try(&.message)
    issue = nested.issue.not_nil!
    issue.message.should eq("'of' type applications are only supported in input restrictions of a root Adamas def")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.start_byte.should eq(source.rindex("of").not_nil!.to_i64)
    source.byte_slice(span.start_byte.to_i, span.end_byte.to_i - span.start_byte.to_i).should eq("of")
  end

  it "leaves Crystal-profile Lib type parsing unchanged" do
    source = "lib L\n  fun f(value : Array of Int32)\nend\n"
    result = common_lib_parse(source, "crystal-lib-array-of")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.issue.not_nil!.message.should eq("expected ',' or ')' after FFI parameter")
    span = result.issue.not_nil!.range.as(AdamasV2::SourceSpan)
    span.start_byte.should eq(source.byte_index("of").not_nil!.to_i64)
  end

  it "represents direct Lib type declarations with shared recursive RHS types" do
    source = "lib LibIdentityProbe\n  alias A = Void*\n  type X509 = Void*\n  type Callback = Int32, Bool -> Char?\n  fun consume(x : X509)\nend\n"
    result = common_lib_parse(source, "direct-lib-type-defs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?
    result.issue.should be_nil

    tree = result.tree.not_nil!
    library = common_lib_nodes(tree, "LibDef").first
    body = tree.resolve(library.children[1])
    body.kind.to_s.should eq("LibBody")
    members = body.children.map { |reference| tree.resolve(reference) }
    members.map(&.kind.to_s).should eq([
      "TypeAlias", "LibTypeDef", "LibTypeDef", "LibFunctionDecl",
    ])
    members.map { |member| common_lib_text(result, member.span) }.should eq([
      "alias A = Void*",
      "type X509 = Void*",
      "type Callback = Int32, Bool -> Char?",
      "fun consume(x : X509)",
    ])

    type_defs = members[1..2]
    type_names = type_defs.map do |type_def|
      type_def.children.size.should eq(2)
      name = tree.resolve(type_def.children[0])
      name.kind.to_s.should eq("Path")
      common_lib_text(result, name.span)
    end
    type_names.should eq(["X509", "Callback"])

    pointer_rhs = tree.resolve(type_defs[0].children[1])
    pointer_rhs.kind.to_s.should eq("PointerType")
    common_lib_text(result, pointer_rhs.span).should eq("Void*")

    proc_rhs = tree.resolve(type_defs[1].children[1])
    proc_rhs.kind.to_s.should eq("ProcType")
    proc_rhs.children.size.should eq(2)
    proc_inputs = tree.resolve(proc_rhs.children[0])
    proc_inputs.kind.to_s.should eq("ProcTypeInputs")
    proc_inputs.children.map { |reference| common_lib_text(result, tree.resolve(reference).span) }.should eq(["Int32", "Bool"])
    proc_output = tree.resolve(proc_rhs.children[1])
    proc_output.kind.to_s.should eq("NilableType")
    common_lib_text(result, proc_output.span).should eq("Char?")
    common_lib_text(result, proc_rhs.header_span.not_nil!).should eq("->")

    crlf_source = "lib LibIdentityProbe\r\n  alias A = Void*\r\n  type\r\n    X509\r\n    =\r\n    Void*\r\n  type Callback = Int32, Bool -> Char?\r\n  fun consume(x : X509)\r\nend\r\n"
    crlf_result = common_lib_parse(crlf_source, "direct-lib-type-defs-crlf")
    crlf_result.status.should eq(AdamasV2::ParseStatus::Complete), crlf_result.issue.try(&.message)
    next unless crlf_result.status.complete?
    crlf_tree = crlf_result.tree.not_nil!
    crlf_body = crlf_tree.resolve(common_lib_nodes(crlf_tree, "LibDef").first.children[1])
    crlf_members = crlf_body.children.map { |reference| crlf_tree.resolve(reference) }
    crlf_members.map(&.kind.to_s).should eq([
      "TypeAlias", "LibTypeDef", "LibTypeDef", "LibFunctionDecl",
    ])
    crlf_type = crlf_members[1]
    common_lib_text(crlf_result, crlf_type.span).should eq("type\r\n    X509\r\n    =\r\n    Void*")
    crlf_rhs = crlf_tree.resolve(crlf_type.children[1])
    crlf_rhs.kind.to_s.should eq("PointerType")
    common_lib_text(crlf_result, crlf_rhs.span).should eq("Void*")

    comment_source = "lib LibCommentProbe\n  type # after keyword\n    X509 # after name\n    = # after equals\n    Void*\nend\n"
    comment_result = common_lib_parse(comment_source, "direct-lib-type-defs-comments")
    comment_result.status.should eq(AdamasV2::ParseStatus::Complete), comment_result.issue.try(&.message)
    next unless comment_result.status.complete?
    comment_tree = comment_result.tree.not_nil!
    comment_type = common_lib_nodes(comment_tree, "LibTypeDef").first
    common_lib_text(comment_result, comment_type.span).should eq("type # after keyword\n    X509 # after name\n    = # after equals\n    Void*")
    comment_tree.resolve(comment_type.children[0]).kind.to_s.should eq("Path")
    comment_tree.resolve(comment_type.children[1]).kind.to_s.should eq("PointerType")
  end

  it "parses direct Lib constant assignments with shared expression values" do
    source = "lib LibConstantProbe\n  alias Char = LibC::Char\n  type X509 = Void*\n  BIO_TYPE_DESCRIPTOR = 0x0100\n  FLAGS = 0x0100 | 0x0200\n  fun consume(value : X509)\nend\n"
    result = common_lib_parse(source, "lib-constant-values")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?
    result.issue.should be_nil

    tree = result.tree.not_nil!
    library = common_lib_nodes(tree, "LibDef").first
    body = tree.resolve(library.children[1])
    body.kind.to_s.should eq("LibBody")
    members = body.children.map { |reference| tree.resolve(reference) }
    members.map(&.kind.to_s).should eq([
      "TypeAlias", "LibTypeDef", "Assign", "Assign", "LibFunctionDecl",
    ])
    members.map { |member| common_lib_text(result, member.span) }.should eq([
      "alias Char = LibC::Char",
      "type X509 = Void*",
      "BIO_TYPE_DESCRIPTOR = 0x0100",
      "FLAGS = 0x0100 | 0x0200",
      "fun consume(value : X509)",
    ])

    literal_assignment = members[2]
    literal_assignment.children.size.should eq(2)
    literal_target = tree.resolve(literal_assignment.children[0])
    literal_target.kind.to_s.should eq("Path")
    common_lib_text(result, literal_target.span).should eq("BIO_TYPE_DESCRIPTOR")
    literal_value = tree.resolve(literal_assignment.children[1])
    literal_value.kind.to_s.should eq("NumberLiteral")
    common_lib_text(result, literal_value.span).should eq("0x0100")

    composed_assignment = members[3]
    composed_assignment.children.size.should eq(2)
    composed_target = tree.resolve(composed_assignment.children[0])
    common_lib_text(result, composed_target.span).should eq("FLAGS")
    composed_value = tree.resolve(composed_assignment.children[1])
    composed_value.kind.to_s.should eq("Call")
    composed_value.call_form.should eq(AdamasV2::CallForm::Operator)
    composed_value.name.should eq("|")
    common_lib_text(result, composed_value.span).should eq("0x0100 | 0x0200")

    shared_rhs_cases = {
      {"hash-same-line", "HASH", "HASH = {\"key\" => 1}", "NonemptyHashLiteral", "{\"key\" => 1}"},
      {"hash-newline", "HASH", "HASH =\n  {\"key\" => 1}", "NonemptyHashLiteral", "{\"key\" => 1}"},
      {"array-same-line", "ITEMS", "ITEMS = [1, 2]", "NonemptyArrayLiteral", "[1, 2]"},
      {"array-newline", "ITEMS", "ITEMS =\n  [1, 2]", "NonemptyArrayLiteral", "[1, 2]"},
    }
    shared_rhs_cases.each do |(label, name, assignment_text, rhs_kind, rhs_text)|
      rhs_source = "lib LibCompositeRHSProbe\n  #{assignment_text}\nend\n"
      rhs_result = common_lib_parse(rhs_source, "lib-composite-rhs-#{label}")
      rhs_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{rhs_result.issue.try(&.message)}"
      next unless rhs_result.status.complete?
      rhs_result.issue.should be_nil, label

      rhs_tree = rhs_result.tree.not_nil!
      rhs_body = rhs_tree.resolve(common_lib_nodes(rhs_tree, "LibDef").first.children[1])
      rhs_body.children.size.should eq(1), label
      rhs_assignment = rhs_tree.resolve(rhs_body.children.first)
      rhs_assignment.kind.to_s.should eq("Assign"), label
      rhs_target = rhs_tree.resolve(rhs_assignment.children[0])
      rhs_target.kind.to_s.should eq("Path"), label
      common_lib_text(rhs_result, rhs_target.span).should eq(name), label
      rhs_value = rhs_tree.resolve(rhs_assignment.children[1])
      rhs_value.kind.to_s.should eq(rhs_kind), label
      common_lib_text(rhs_result, rhs_value.span).should eq(rhs_text), label
    end

    crlf_source = "lib LibConstantLayoutProbe\r\n  AFTER_EQUALS = # value follows\r\n    0x0400\r\nend\r\n"
    crlf_result = common_lib_parse(crlf_source, "lib-constant-crlf-comment")
    crlf_result.status.should eq(AdamasV2::ParseStatus::Complete), crlf_result.issue.try(&.message)
    next unless crlf_result.status.complete?
    crlf_result.issue.should be_nil

    crlf_tree = crlf_result.tree.not_nil!
    crlf_body = crlf_tree.resolve(common_lib_nodes(crlf_tree, "LibDef").first.children[1])
    crlf_body.children.size.should eq(1)
    crlf_assignment = crlf_tree.resolve(crlf_body.children.first)
    crlf_assignment.kind.to_s.should eq("Assign")
    common_lib_text(crlf_result, crlf_assignment.span).should eq("AFTER_EQUALS = # value follows\r\n    0x0400")
    crlf_target = crlf_tree.resolve(crlf_assignment.children[0])
    common_lib_text(crlf_result, crlf_target.span).should eq("AFTER_EQUALS")
    crlf_value = crlf_tree.resolve(crlf_assignment.children[1])
    common_lib_text(crlf_result, crlf_value.span).should eq("0x0400")

    qualified_source = "lib LibQualifiedConstantProbe\n  Namespace::BIO_TYPE_DESCRIPTOR = 0x0100\nend\n"
    qualified_result = common_lib_parse(qualified_source, "lib-qualified-constant-target")
    qualified_result.status.should eq(AdamasV2::ParseStatus::Complete), qualified_result.issue.try(&.message)
    next unless qualified_result.status.complete?
    qualified_tree = qualified_result.tree.not_nil!
    qualified_body = qualified_tree.resolve(common_lib_nodes(qualified_tree, "LibDef").first.children[1])
    qualified_assignment = qualified_tree.resolve(qualified_body.children.first)
    qualified_assignment.kind.to_s.should eq("Assign")
    qualified_target = qualified_tree.resolve(qualified_assignment.children[0])
    qualified_target.kind.to_s.should eq("Path")
    qualified_target.path_is_absolute.should be_false
    common_lib_text(qualified_result, qualified_target.span).should eq("Namespace::BIO_TYPE_DESCRIPTOR")

    rejected = {
      {"absolute-target", "lib LibAbsoluteConstantProbe\n  ::BIO_TYPE_DESCRIPTOR = 0x0100\nend\n"},
      {"missing-value", "lib LibMissingConstantValue\n  BIO_TYPE_DESCRIPTOR =\nend\n"},
      {"semicolon-value-gap", "lib LibSemicolonConstantProbe\n  BIO_TYPE_DESCRIPTOR =; 0x0100\nend\n"},
    }
    rejected.each do |(label, malformed_source)|
      malformed = common_lib_parse(malformed_source, "lib-constant-#{label}")
      malformed.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{malformed.issue.try(&.message)}"
      malformed.tree.should be_nil, label
      malformed.issue.should_not be_nil, label
    end

    nominal_line_break = common_lib_parse(
      "module NominalConstantControl\n  VALUE =\n    0x0100\nend\n",
      "nominal-constant-layout-control"
    )
    nominal_line_break.status.should eq(AdamasV2::ParseStatus::Unsupported), nominal_line_break.issue.try(&.message)
    nominal_line_break.tree.should be_nil

    nominal_constants = {
      {"module-direct", "module DirectConstantLayout\n  VALUE = 1\nend\n"},
      {"class-private", "class PrivateConstantLayout\n  private VALUE = 1\nend\n"},
    }
    nominal_constants.each do |(label, nominal_source)|
      nominal_result = common_lib_parse(nominal_source, "nominal-constant-layout-#{label}")
      nominal_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{nominal_result.issue.try(&.message)}"
      nominal_tree = nominal_result.tree.not_nil!
      widened_source = nominal_source.sub("= 1", "=\n1")
      widened_source.bytesize.should eq(nominal_source.bytesize), label
      fixture = common_lib_rebind_revision(nominal_tree, widened_source, "nominal-constant-layout-attack-#{label}")
      layout_error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(fixture[:revision], fixture[:arena], fixture[:root], fixture[:nodes])
      end
      layout_error.message.not_nil!.should eq("Assign nodes require a source-owned variable target, value, and no payload"), label
    end
  end

  it "admits parenthesized Proc input lists in aliases and Lib types" do
    accepted = {
      {"root-alias", "alias Callback = (Int32, Bool) -> Char?\n", "TypeAlias"},
      {"lib-type", "lib LibProcAliasProbe\n  type Callback = (Int32, Bool) -> Char?\nend\n", "LibTypeDef"},
    }
    accepted.each do |(label, source, owner_kind)|
      result = common_lib_parse(source, "parenthesized-proc-inputs-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      next unless result.status.complete?

      tree = result.tree.not_nil!
      members = tree.nodes.select { |node| node.kind.to_s == owner_kind }
      members.size.should eq(1), label
      member = members.first
      member.children.size.should eq(2), label
      name = tree.resolve(member.children[0])
      name.kind.to_s.should eq("Path"), label
      common_lib_text(result, name.span).should eq("Callback"), label

      proc_type = tree.resolve(member.children[1])
      proc_type.kind.to_s.should eq("ProcType"), label
      proc_type.children.size.should eq(2), label
      common_lib_text(result, proc_type.span).should eq("(Int32, Bool) -> Char?"), label
      inputs = tree.resolve(proc_type.children[0])
      inputs.kind.to_s.should eq("ProcTypeInputs"), label
      common_lib_text(result, inputs.span).should eq("Int32, Bool"), label
      inputs.children.map { |reference| common_lib_text(result, tree.resolve(reference).span) }.should eq(["Int32", "Bool"]), label
      output = tree.resolve(proc_type.children[1])
      output.kind.to_s.should eq("NilableType"), label
      common_lib_text(result, output.span).should eq("Char?"), label
      common_lib_text(result, proc_type.header_span.not_nil!).should eq("->"), label
    end

    malformed = common_lib_parse("alias Callback = (Int32, Bool)\n", "parenthesized-proc-inputs-missing-arrow")
    malformed.status.should eq(AdamasV2::ParseStatus::Rejected), malformed.issue.try(&.message)
    malformed.tree.should be_nil

    whole_proc_group = common_lib_parse("alias Callback = (Int32 -> Char?)\n", "whole-proc-group-outside-alias-root")
    whole_proc_group.status.should_not eq(AdamasV2::ParseStatus::Complete)
    whole_proc_group.tree.should be_nil

    grouped_suffixes = {
      {"nilable", "(Int32)?", "NilableType"},
      {"pointer", "(Int32)*", "PointerType"},
    }
    grouped_suffixes.each do |(label, rhs, suffix_kind)|
      grouped_result = common_lib_parse("alias A = #{rhs}\n", "parenthesized-proc-inputs-group-suffix-#{label}")
      grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{grouped_result.issue.try(&.message)}"
      next unless grouped_result.status.complete?
      grouped_tree = grouped_result.tree.not_nil!
      alias_node = common_lib_nodes(grouped_tree, "TypeAlias").first
      suffix = grouped_tree.resolve(alias_node.children.last)
      suffix.kind.to_s.should eq(suffix_kind), label
      grouped_tree.resolve(suffix.children.first).kind.to_s.should eq("GroupedType"), label
    end

    method_block_source = "class MethodProcOwner\n  def invoke(&callback :   Int32, Bool  -> Char?  )\n    callback\n  end\nend\n"
    method_block_result = common_lib_parse(method_block_source, "parenthesized-proc-method-block-owner")
    method_block_result.status.should eq(AdamasV2::ParseStatus::Complete), method_block_result.issue.try(&.message)
    method_block_tree = method_block_result.tree.not_nil!
    formal = common_lib_nodes(method_block_tree, "MethodBlockParameter").first
    proc_type = method_block_tree.resolve(formal.children.first)
    proc_type.kind.to_s.should eq("ProcType")
    method_block_tree.resolve(proc_type.children.first).kind.to_s.should eq("ProcTypeInputs")

    grouped_method_block_source = method_block_source.sub(
      "   Int32, Bool  -> Char?  )",
      "  (Int32, Bool) -> Char?  )"
    )
    grouped_method_block_source.bytesize.should eq(method_block_source.bytesize)
    fixture = common_lib_rebind_revision(method_block_tree, grouped_method_block_source, "grouped-method-block-proc-owner")
    rebound_proc_ref = AdamasV2::NodeRef.new(fixture[:arena], proc_type.ref.index)
    grouped_proc_span = AdamasV2::SourceSpan.new(
      fixture[:revision],
      proc_type.span.start_byte - 1,
      proc_type.span.end_byte
    )
    forged_nodes = fixture[:nodes].map do |node|
      node.ref == rebound_proc_ref ? common_lib_copy_node(node, span: grouped_proc_span) : node
    end
    owner_message = "Parenthesized ProcType inputs require a direct TypeAlias/LibTypeDef RHS, authenticated LibAggregateField RHS, or authenticated FFI parameter/result slot"
    owner_error = expect_raises(ArgumentError, owner_message) do
      AdamasV2::SyntaxTree.new(fixture[:revision], fixture[:arena], fixture[:root], forged_nodes)
    end
    owner_error.message.not_nil!.should eq(owner_message)
  end

  it "keeps direct type aliases and FFI declarations ordered on the shared type grammar" do
    source = "alias Callback = Int32, Bool -> LibC::Char?\nmodule CallbackNamespace\n  alias Callback = Int32, Bool -> LibC::Char?\nend\nlib LibAliasProbe\n  fun before(value : Array(LibC::Char?)) : UInt8*\n  alias Char = LibC::Char\n  fun echo(value : Char) : Char\n  alias Callback = Int32, Bool -> LibC::Char?\n  fun invoke(callback : Callback) : Callback\nend\n"
    result = common_lib_parse(source, "type-alias-members")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    callback_aliases = tree.nodes.select do |node|
      node.kind.to_s == "TypeAlias" && common_lib_text(result, node.span).starts_with?("alias Callback =")
    end
    callback_aliases.size.should eq(3)
    callback_aliases.each do |callback_alias|
      callback_type = tree.resolve(callback_alias.children.last)
      callback_type.kind.to_s.should eq("ProcType")
      callback_type.children.size.should eq(2)
      callback_inputs = tree.resolve(callback_type.children.first)
      callback_inputs.kind.to_s.should eq("ProcTypeInputs")
      callback_inputs.children.size.should eq(2)
      callback_inputs.children.map { |reference| tree.resolve(reference).kind.to_s }.should eq(["Path", "Path"])
      callback_inputs.children.map { |reference| common_lib_text(result, tree.resolve(reference).span) }.should eq(["Int32", "Bool"])
      callback_output = tree.resolve(callback_type.children.last)
      callback_output.kind.to_s.should eq("NilableType")
      common_lib_text(result, callback_output.span).should eq("LibC::Char?")
      common_lib_text(result, callback_type.span).should eq("Int32, Bool -> LibC::Char?")
      callback_type.header_span.should_not be_nil
      common_lib_text(result, callback_type.header_span.not_nil!).should eq("->")
    end

    library = common_lib_nodes(tree, "LibDef").first
    body = tree.resolve(library.children[1])
    body.kind.to_s.should eq("LibBody")
    members = body.children.map { |reference| tree.resolve(reference) }
    members.map(&.kind.to_s).should eq([
      "LibFunctionDecl", "TypeAlias", "LibFunctionDecl", "TypeAlias", "LibFunctionDecl",
    ])
    members.map { |member| common_lib_text(result, member.span) }.should eq([
      "fun before(value : Array(LibC::Char?)) : UInt8*",
      "alias Char = LibC::Char",
      "fun echo(value : Char) : Char",
      "alias Callback = Int32, Bool -> LibC::Char?",
      "fun invoke(callback : Callback) : Callback",
    ])

    char_alias = members[1]
    char_alias.children.size.should eq(2)
    char_name = tree.resolve(char_alias.children.first)
    char_name.kind.to_s.should eq("Path")
    char_name.children.size.should eq(1)
    tree.resolve(char_name.children.first).name.should eq("Char")
    char_rhs = tree.resolve(char_alias.children.last)
    char_rhs.kind.to_s.should eq("Path")
    common_lib_text(result, char_rhs.span).should eq("LibC::Char")

    before = members.first
    before_parameters = tree.resolve(before.children.first)
    before_parameter = tree.resolve(before_parameters.children.first)
    array_type = tree.resolve(before_parameter.children.first)
    array_type.kind.to_s.should eq("GenericType")
    common_lib_descendant?(tree, array_type.ref, "NilableType").should be_true
    before_result = tree.resolve(before.children.last)
    tree.resolve(before_result.children.first).kind.to_s.should eq("PointerType")

    callback_alias = members[3]
    callback_type = tree.resolve(callback_alias.children.last)
    callback_type.kind.to_s.should eq("ProcType")
    common_lib_descendant?(tree, callback_type.ref, "NilableType").should be_true
  end

  it "admits wildcard Proc outputs in aliases and Lib types" do
    accepted = {
      {"lib-alias", "lib LibWildcardAlias\n  alias Callback = Int32 -> _\nend\n", "TypeAlias"},
      {"lib-type", "lib LibWildcardType\n  type Callback = Int32 -> _\nend\n", "LibTypeDef"},
    }
    accepted.each do |(label, source, owner_kind)|
      result = common_lib_parse(source, "wildcard-proc-output-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      next unless result.status.complete?

      tree = result.tree.not_nil!
      owners = common_lib_nodes(tree, owner_kind)
      owners.size.should eq(1), label
      owner = owners.first
      owner.children.size.should eq(2), label
      name = tree.resolve(owner.children.first)
      name.kind.to_s.should eq("Path"), label
      common_lib_text(result, name.span).should eq("Callback"), label

      proc_type = tree.resolve(owner.children.last)
      proc_type.kind.to_s.should eq("ProcType"), label
      common_lib_text(result, proc_type.span).should eq("Int32 -> _"), label
      proc_inputs = tree.resolve(proc_type.children.first)
      proc_inputs.kind.to_s.should eq("ProcTypeInputs"), label
      proc_inputs.children.size.should eq(1), label
      common_lib_text(result, tree.resolve(proc_inputs.children.first).span).should eq("Int32"), label
      output = tree.resolve(proc_type.children.last)
      output.kind.to_s.should eq("WildcardType"), label
      common_lib_text(result, output.span).should eq("_"), label
      output.span.end_byte.should eq(output.span.start_byte + 1_i64), label
    end

    ffi_source = "lib LibWildcardSuffix\n  fun inspect(value : _?) : _?\nend\n"
    ffi_result = common_lib_parse(ffi_source, "wildcard-ffi-nullable-slots")
    ffi_result.status.should eq(AdamasV2::ParseStatus::Complete), ffi_result.issue.try(&.message)
    ffi_tree = ffi_result.tree.not_nil!
    ffi_parameter = common_lib_nodes(ffi_tree, "LibFunctionParameter").first
    ffi_nullable = ffi_tree.resolve(ffi_parameter.children.first)
    ffi_nullable.kind.to_s.should eq("NilableType")
    ffi_wildcard = ffi_tree.resolve(ffi_nullable.children.first)
    ffi_wildcard.kind.to_s.should eq("WildcardType")
    common_lib_text(ffi_result, ffi_nullable.span).should eq("_?")

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(ffi_tree, "wildcard-ffi-prefix-without-nullable-owner") do |node|
        node.ref == ffi_parameter.ref ? common_lib_copy_node(node, children: [ffi_wildcard.ref]) : node
      end
    end

    alias_gap = common_lib_parse("lib LibAliasGap\n  alias Callback\n  = Int32\nend\n", "alias-name-equals-gap")
    alias_gap.status.should_not eq(AdamasV2::ParseStatus::Complete)
    alias_gap.tree.should be_nil

    invalid_type_headers = {
      {"missing-type-name", "lib LibMalformedType\n  type = Void*\nend\n"},
      {"missing-type-equals", "lib LibMalformedType\n  type X509 Void*\nend\n"},
      {"missing-type-rhs", "lib LibMalformedType\n  type X509 =\nend\n"},
      {"type-header-semicolon", "lib LibMalformedType\n  type; X509 = Void*\nend\n"},
    }
    invalid_type_headers.each do |(label, source)|
      invalid = common_lib_parse(source, label)
      invalid.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      invalid.tree.should be_nil, label
    end
  end

  it "rejects forged direct-member roles and visibility wrappers around lib members" do
    role_result = common_lib_parse("lib LibRoleProbe\n  alias Callback = Int32, Bool -> Char?\nend\n", "alias-wrong-member-role")
    role_result.status.should eq(AdamasV2::ParseStatus::Complete), role_result.issue.try(&.message)
    role_tree = role_result.tree.not_nil!
    role_body = common_lib_nodes(role_tree, "LibBody").first
    role_alias = role_tree.nodes.find { |node| node.kind.to_s == "TypeAlias" }.not_nil!
    role_rhs = role_tree.resolve(role_alias.children.last)
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(role_tree, "lib-alias-direct-rhs-role") do |node|
        if node.ref == role_body.ref
          common_lib_copy_node(node, [role_rhs.ref])
        else
          node
        end
      end
    end

    type_owner_result = common_lib_parse("lib LibTypeOwnerProbe\n  type Handle = Void*\nend\n", "type-owner-base")
    type_owner_result.status.should eq(AdamasV2::ParseStatus::Complete), type_owner_result.issue.try(&.message)
    type_owner_tree = type_owner_result.tree.not_nil!
    type_owner = type_owner_tree.nodes.find { |node| node.kind.to_s == "LibTypeDef" }.not_nil!
    owner_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(type_owner_tree, type_owner.ref, "lib-detached-typedef") do |node|
        node
      end
    end
    owner_error.message.not_nil!.should contain("LibTypeDef must be a direct member of the source-authenticated final LibBody")

    visibility_source = "lib LibVisibilityProbe\n        alias Callback = Int32\nend\n"
    visibility_result = common_lib_parse(visibility_source, "alias-visibility-base")
    visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), visibility_result.issue.try(&.message)
    visibility_base = visibility_result.tree.not_nil!
    mutated_source = visibility_source.sub("        alias", "private alias")
    mutated_source.bytesize.should eq(visibility_source.bytesize)
    visibility_fixture = common_lib_visibility_wrapper_fixture(
      visibility_base,
      mutated_source,
      "lib-alias-visibility-source",
      "TypeAlias"
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        visibility_fixture[:revision],
        visibility_fixture[:arena],
        visibility_fixture[:root],
        visibility_fixture[:nodes]
      )
    end

    constant_visibility_source = "lib LibConstantVisibilityProbe\n        VALUE = 1\nend\n"
    constant_visibility_result = common_lib_parse(constant_visibility_source, "constant-visibility-base")
    constant_visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), constant_visibility_result.issue.try(&.message)
    constant_visibility_base = constant_visibility_result.tree.not_nil!
    constant_mutated_source = constant_visibility_source.sub("        VALUE", "private VALUE")
    constant_mutated_source.bytesize.should eq(constant_visibility_source.bytesize)
    constant_visibility_fixture = common_lib_visibility_wrapper_fixture(
      constant_visibility_base,
      constant_mutated_source,
      "lib-constant-visibility-source",
      "Assign"
    )
    constant_visibility_error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        constant_visibility_fixture[:revision],
        constant_visibility_fixture[:arena],
        constant_visibility_fixture[:root],
        constant_visibility_fixture[:nodes]
      )
    end
    constant_visibility_error.message.not_nil!.should eq("LibBody must be the ordered direct member list of one LibDef")

    enum_visibility_source = "lib LibEnumVisibilityProbe\n        enum Values\n          Ready = 1\n        end\nend\n"
    enum_visibility_result = common_lib_parse(enum_visibility_source, "enum-visibility-base")
    enum_visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), enum_visibility_result.issue.try(&.message)
    enum_visibility_base = enum_visibility_result.tree.not_nil!
    enum_mutated_source = enum_visibility_source.sub("        enum", "private enum")
    enum_mutated_source.bytesize.should eq(enum_visibility_source.bytesize)
    enum_visibility_fixture = common_lib_visibility_wrapper_fixture(
      enum_visibility_base,
      enum_mutated_source,
      "lib-enum-visibility-source",
      "EnumDef"
    )
    enum_visibility_error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        enum_visibility_fixture[:revision],
        enum_visibility_fixture[:arena],
        enum_visibility_fixture[:root],
        enum_visibility_fixture[:nodes]
      )
    end
    enum_visibility_error.message.not_nil!.should eq("LibBody must be the ordered direct member list of one LibDef")

    aggregate_visibility_source = "lib LibAggregateVisibilityProbe\n        struct Entry\n          value : Int32\n        end\nend\n"
    aggregate_visibility_result = common_lib_parse(aggregate_visibility_source, "aggregate-visibility-base")
    aggregate_visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), aggregate_visibility_result.issue.try(&.message)
    aggregate_visibility_base = aggregate_visibility_result.tree.not_nil!
    aggregate_mutated_source = aggregate_visibility_source.sub("        struct", "private struct")
    aggregate_mutated_source.bytesize.should eq(aggregate_visibility_source.bytesize)
    aggregate_visibility_fixture = common_lib_visibility_wrapper_fixture(
      aggregate_visibility_base,
      aggregate_mutated_source,
      "lib-aggregate-visibility-source",
      "LibAggregateDef"
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        aggregate_visibility_fixture[:revision],
        aggregate_visibility_fixture[:arena],
        aggregate_visibility_fixture[:root],
        aggregate_visibility_fixture[:nodes]
      )
    end

    macro_visibility_source = "lib LibMacroVisibilityProbe\n        {% value = 1 %}\nend\n"
    macro_visibility_result = common_lib_parse(macro_visibility_source, "macro-visibility-base")
    macro_visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), macro_visibility_result.issue.try(&.message)
    macro_visibility_base = macro_visibility_result.tree.not_nil!
    macro_mutated_source = macro_visibility_source.sub("        {%", "private {%")
    macro_mutated_source.bytesize.should eq(macro_visibility_source.bytesize)
    macro_visibility_fixture = common_lib_visibility_wrapper_fixture(
      macro_visibility_base,
      macro_mutated_source,
      "lib-macro-visibility-source",
      "MacroExpression"
    )
    macro_visibility_error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        macro_visibility_fixture[:revision],
        macro_visibility_fixture[:arena],
        macro_visibility_fixture[:root],
        macro_visibility_fixture[:nodes]
      )
    end
    macro_visibility_error.message.not_nil!.should eq("LibBody must be the ordered direct member list of one LibDef")

    role_source = "lib LibConstantRoleProbe\n  VALUE = 1\nend\n"
    role_result = common_lib_parse(role_source, "lib-constant-target-role-base")
    role_result.status.should eq(AdamasV2::ParseStatus::Complete), role_result.issue.try(&.message)
    role_fixture = common_lib_rebind_revision(
      role_result.tree.not_nil!,
      role_source.sub("VALUE", "value"),
      "lib-constant-var-target-role"
    )
    role_assignment = role_fixture[:nodes].find(&.kind.assign?).not_nil!
    role_target = role_fixture[:nodes].find { |node| node.ref == role_assignment.children.first }.not_nil!
    role_target.kind.to_s.should eq("Path")
    role_target.children.size.should eq(1)
    orphaned_segment = role_target.children.first

    role_arena = AdamasV2::ArenaId.create(role_fixture[:revision], "lib-constant-var-target-role-reindexed")
    retained_nodes = role_fixture[:nodes].reject { |node| node.ref == orphaned_segment }
    remapped_refs = Hash(Int64, AdamasV2::NodeRef).new
    retained_nodes.each_with_index do |node, index|
      remapped_refs[node.ref.index] = AdamasV2::NodeRef.new(role_arena, index.to_i64)
    end
    forged_nodes = retained_nodes.map do |node|
      ref = remapped_refs[node.ref.index]
      if node.ref == role_target.ref
        AdamasV2::SyntaxNode.new(
          ref,
          AdamasV2::SyntaxNodeKind::Var,
          node.span,
          "value",
          nil,
          [] of AdamasV2::NodeRef
        )
      else
        children = node.children.map { |child| remapped_refs[child.index] }
        common_lib_copy_node(node, children: children, ref: ref)
      end
    end
    role_owner_message = "LibBody must be the ordered direct member list of one LibDef"
    role_owner_error = expect_raises(ArgumentError, role_owner_message) do
      AdamasV2::SyntaxTree.new(
        role_fixture[:revision],
        role_arena,
        remapped_refs[role_fixture[:root].index],
        forged_nodes
      )
    end
    role_owner_error.message.not_nil!.should eq(role_owner_message)
  end

  it "keeps optional FFI syntax in source order and callback types in one type slot" do
    source = <<-CRYSTAL
      lib Shapes
        fun no_args
        fun empty()
        fun omitted_result(value : Int32)
        fun explicit_result() : Int32
        fun named_callback(callback : Int32 -> Int32) : Int32
        fun grouped_anonymous((Int32 -> Int32))
        fun multi_input(callback : Int32, Bool -> Int32)
        fun zero_no_result(callback : ->)
        fun zero_void(callback : -> Void)
        fun callback_result() : Int32 -> Int32
        fun contextual(type : Int32)
        fun unnamed(Void*, Int32)
        fun varargs(format : UInt8*, ...)
        fun open_file = "fopen"(path : UInt8*, mode : UInt8*) : Void*
        fun opaque(value : typeof(hidden_call))
        fun
          multiline_open =
            NativeOpenHandle
            (handle
              : Void*)
              : Int32
        fun trailing_comma(value : Int32,)
        fun newline_parameters(value : Int32,
          mode : Bool)
      end
      CRYSTAL
    result = common_lib_parse(source, "ffi-shapes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    declarations = common_lib_nodes(tree, "LibFunctionDecl")
    declarations.map(&.name).should eq([
      "no_args", "empty", "omitted_result", "explicit_result", "named_callback",
      "grouped_anonymous", "multi_input", "zero_no_result", "zero_void", "callback_result",
      "contextual", "unnamed", "varargs", "open_file", "opaque", "multiline_open",
      "trailing_comma", "newline_parameters",
    ])

    no_args = declarations[0]
    no_args.children.should be_empty
    empty_parameters = tree.resolve(declarations[1].children[0])
    empty_parameters.kind.to_s.should eq("LibFunctionParameters")
    empty_parameters.children.should be_empty
    common_lib_text(result, empty_parameters.span).should eq("()")
    declarations[2].children.map { |child| tree.resolve(child).kind.to_s }.should eq(["LibFunctionParameters"])
    declarations[3].children.map { |child| tree.resolve(child).kind.to_s }.should eq([
      "LibFunctionParameters", "LibFunctionResult",
    ])

    named = tree.resolve(declarations[4].children[0])
    named.children.size.should eq(1)
    named_parameter = tree.resolve(named.children[0])
    named_parameter.name.should eq("callback")
    tree.resolve(named_parameter.children[0]).kind.to_s.should eq("ProcType")

    grouped = tree.resolve(tree.resolve(declarations[5].children[0]).children[0])
    tree.resolve(grouped.children[0]).kind.to_s.should eq("GroupedType")
    tree.resolve(tree.resolve(grouped.children[0]).children[0]).kind.to_s.should eq("ProcType")

    multi = tree.resolve(tree.resolve(declarations[6].children[0]).children[0])
    tree.resolve(multi.children[0]).kind.to_s.should eq("ProcType")
    zero_no_result_parameter = tree.resolve(tree.resolve(declarations[7].children[0]).children[0])
    tree.resolve(zero_no_result_parameter.children[0]).kind.to_s.should eq("ProcType")
    zero_void_parameter = tree.resolve(tree.resolve(declarations[8].children[0]).children[0])
    tree.resolve(zero_void_parameter.children[0]).kind.to_s.should eq("ProcType")
    callback_result = tree.resolve(declarations[9].children[1])
    tree.resolve(callback_result.children[0]).kind.to_s.should eq("ProcType")

    contextual = tree.resolve(declarations[10].children[0])
    contextual_parameter = tree.resolve(contextual.children[0])
    contextual_parameter.name.should eq("type")
    tree.resolve(contextual_parameter.children[0]).kind.to_s.should eq("Path")

    unnamed = tree.resolve(declarations[11].children[0])
    unnamed.children.size.should eq(2)
    unnamed.children.each do |child|
      parameter = tree.resolve(child)
      parameter.kind.to_s.should eq("LibFunctionParameter")
      parameter.name.should be_nil
      parameter.name_span.should be_nil
      parameter.children.size.should eq(1)
    end

    varargs = tree.resolve(declarations[12].children[0])
    varargs.children.map { |child| tree.resolve(child).kind.to_s }.should eq([
      "LibFunctionParameter", "LibFunctionVarargs",
    ])
    common_lib_text(result, tree.resolve(varargs.children.last).span).should eq("...")

    external = declarations[13]
    external.children.map { |child| tree.resolve(child).kind.to_s }.should eq([
      "LibExternalName", "LibFunctionParameters", "LibFunctionResult",
    ])
    external_name = tree.resolve(external.children[0])
    external_name.value.should eq("fopen")
    common_lib_text(result, external_name.span).should eq("\"fopen\"")

    opaque = declarations[14]
    opaque_parameter = tree.resolve(tree.resolve(opaque.children[0]).children[0])
    type_of = tree.resolve(opaque_parameter.children[0])
    type_of.kind.to_s.should eq("TypeOf")
    common_lib_descendant?(tree, type_of.ref, "Call", "hidden_call").should be_true

    multiline = declarations[15]
    multiline.name.should eq("multiline_open")
    multiline.children.map { |child| tree.resolve(child).kind.to_s }.should eq([
      "LibExternalName", "LibFunctionParameters", "LibFunctionResult",
    ])
    common_lib_text(result, tree.resolve(multiline.children[0]).span).should eq("NativeOpenHandle")
    multiline_parameters = tree.resolve(multiline.children[1])
    multiline_parameter = tree.resolve(multiline_parameters.children.first)
    multiline_parameter.name.should eq("handle")
    tree.resolve(multiline_parameter.children.first).kind.to_s.should eq("PointerType")
    common_lib_text(result, tree.resolve(multiline.children[2]).span).should eq(": Int32")

    trailing_comma = tree.resolve(declarations[16].children[0])
    trailing_comma.children.size.should eq(1)
    tree.resolve(trailing_comma.children.first).name.should eq("value")

    newline_parameters = tree.resolve(declarations[17].children[0])
    newline_parameters.children.size.should eq(2)
    newline_parameters.children.map { |child| tree.resolve(child).name }.should eq(["value", "mode"])
  end

  it "accepts constant FFI names and a semicolon lib header" do
    source = "lib Native;\n  fun NativeOpen()\n  fun open_native = NativeOpenHandle(handle : Void*) : Int32\nend\n"
    result = common_lib_parse(source, "constant-ffi-names")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    declarations = common_lib_nodes(tree, "LibFunctionDecl")
    declarations.map(&.name).should eq(["NativeOpen", "open_native"])
    declarations.each do |declaration|
      declaration.name_span.should_not be_nil
      common_lib_text(result, declaration.name_span.not_nil!).should eq(declaration.name.not_nil!)
    end

    external = tree.resolve(declarations.last.children.first)
    external.kind.to_s.should eq("LibExternalName")
    external.value.should eq("NativeOpenHandle")
    common_lib_text(result, external.span).should eq("NativeOpenHandle")
    common_lib_nodes(tree, "LibFunctionParameter").map(&.name).should eq(["handle"])
  end

  it "does not bind FFI parameter names in the following source" do
    source = "lib Shapes\n  fun opaque(hidden_call : Int32)\nend\npost = hidden_call\n"
    result = common_lib_parse(source, "ffi-parameter-scope")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    post_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "hidden_call" && node.span.start_byte == source.rindex("hidden_call").not_nil!.to_i64
    end.not_nil!
    post_offset = source.index("post =").not_nil!.to_i64
    post_assignment = tree.nodes.find do |node|
      node.kind.assign? && node.span.start_byte == post_offset
    end.not_nil!
    common_lib_descendant?(tree, post_assignment.ref, "Call", "hidden_call").should be_true
    common_lib_descendant?(tree, post_assignment.ref, "Var", "hidden_call").should be_false
    post_call.name.should eq("hidden_call")
  end

  it "keeps lib declarations opaque to call-site inventory" do
    source = "lib Shapes\n  @[Meta::Tag(hidden_call(), mode: true)]\n  alias Callback = Int32 -> Int32\n  type Handle = Void*\n  struct Opaque\n    {% if hidden_aggregate_call() %}\n      optional : Int32\n    {% end %}\n    required : Int32\n  end\n  {% if hidden_macro_call() %}\n    fun macro_only(value : Int32)\n  {% end %}\n  fun opaque(value : typeof(hidden_call))\nend\nvisible_call()\n"
    snapshot, inventory = common_lib_project_inventory(source, "opaque-lib-inventory")

    lib_unknown = inventory.unknowns.find do |unknown|
      snapshot.resolve(unknown.node).kind.to_s == "LibDef"
    end
    lib_unknown.should_not be_nil
    lib_unknown.not_nil!.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
    inventory.call_sites.map { |site| site.name.not_nil! }.should eq(["visible_call"])
  end

  it "keeps LibDef outside the frozen V4 and V5 wire domains" do
    schemas = {
      {"V4", nil.as(String?)},
      {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)},
    }
    lib_source = "lib Shapes\n  alias Callback = Int32, Bool -> Int32\n  type Handle = Void*\n  struct Box\n    value : Int32\n  end\n  fun callback(value : Callback)\nend\n"

    schemas.each do |(version, schema_id)|
      ordinary_result, ordinary_serialized, ordinary_document = common_lib_wire_attempt(
        "consume(1)\n", "#{version.downcase}-ordinary-control", schema_id
      )
      ordinary_result.status.should eq(AdamasV2::ParseStatus::Complete), version
      ordinary_serialized.projection_status.should eq("Complete"), version
      ordinary_document.as_h["tree"].raw.should_not be_nil, version

      lib_result, lib_serialized, lib_document = common_lib_wire_attempt(
        lib_source, "#{version.downcase}-lib-refusal", schema_id
      )
      lib_result.status.should eq(AdamasV2::ParseStatus::Complete), version
      lib_serialized.projection_status.should eq("Rejected"), version
      projection = lib_document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected"), version
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), version
      lib_document.as_h["tree"].raw.should be_nil, version
    end
  end

  it "preserves source-owned Lib C aggregate fields and template members" do
    source = <<-CRYSTAL
      lib C
        struct
          Node
          first, second, include, end : UInt8
          callback : (Int32, Char*) -> Void
          include Foo
          {{ callback_ex }}
          {% value = 1 %}
          {% if flag?(:have_field) %}
            optional : Int32
          {% end %}
          private : UInt16
          required : Node*
          key : UInt8[128]
        end
        union Value
          include : Int32
          bytes : UInt8
        end
      end
    CRYSTAL
    result = common_lib_parse(source, "lib-c-aggregate-fields")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    library = common_lib_nodes(tree, "LibDef").first
    lib_body = tree.resolve(library.children[1])
    aggregates = lib_body.children.map { |reference| tree.resolve(reference) }
    aggregates.map(&.kind.to_s).should eq(["LibAggregateDef", "LibAggregateDef"])
    aggregates.map(&.is_struct).should eq([true, false])

    struct_node = aggregates[0]
    common_lib_text(result, struct_node.end_span.not_nil!).should eq("end")
    struct_name = tree.resolve(struct_node.children[0])
    common_lib_text(result, struct_name.span).should eq("Node")
    struct_body = tree.resolve(struct_node.children[1])
    struct_members = struct_body.children.map { |reference| tree.resolve(reference) }
    struct_members.map(&.kind.to_s).should eq([
      "LibAggregateField", "LibAggregateField", "Include", "MacroOutputExpression", "MacroExpression", "MacroTemplateIf",
      "LibAggregateField", "LibAggregateField", "LibAggregateField",
    ])

    comma_field = struct_members[0]
    comma_field.children.size.should eq(5)
    comma_names = comma_field.children[0...4].map { |reference| tree.resolve(reference) }
    comma_names.map(&.kind.to_s).should eq(["Var", "Var", "Var", "Var"])
    comma_names.map { |node| common_lib_text(result, node.span) }.should eq(["first", "second", "include", "end"])
    common_lib_text(result, comma_field.span).should eq("first, second, include, end : UInt8")
    comma_children = comma_field.children.map { |reference| tree.resolve(reference) }
    0.upto(comma_children.size - 2) do |index|
      comma_children[index].span.end_byte.should be <= comma_children[index + 1].span.start_byte
    end
    common_lib_text(result, comma_children.last.span).should eq("UInt8")

    callback_field = struct_members[1]
    callback_field.children.size.should eq(2)
    common_lib_text(result, tree.resolve(callback_field.children.first).span).should eq("callback")
    callback_type = tree.resolve(callback_field.children.last)
    callback_type.kind.to_s.should eq("ProcType")
    callback_inputs = tree.resolve(callback_type.children.first)
    callback_inputs.kind.to_s.should eq("ProcTypeInputs")
    callback_inputs.children.map { |reference| common_lib_text(result, tree.resolve(reference).span) }.should eq(["Int32", "Char*"])
    common_lib_text(result, tree.resolve(callback_type.children.last).span).should eq("Void")

    include_node = struct_members[2]
    include_node.children.size.should eq(1)
    common_lib_text(result, include_node.span).should eq("include Foo")
    common_lib_text(result, tree.resolve(include_node.children.first).span).should eq("Foo")

    macro_output = struct_members[3]
    common_lib_text(result, macro_output.span).should eq("{{ callback_ex }}")

    macro_expression = struct_members[4]
    common_lib_text(result, macro_expression.span).should eq("{% value = 1 %}")

    conditional = struct_members[5]
    common_lib_text(result, conditional.span).should contain("optional : Int32")
    common_lib_descendant?(tree, conditional.ref, "LibAggregateField").should be_false
    struct_fields = struct_members.select { |node| node.kind.to_s == "LibAggregateField" }
    struct_fields.size.should eq(5)
    common_lib_text(result, struct_fields[2].span).should eq("private : UInt16")
    common_lib_text(result, tree.resolve(struct_fields[3].children.first).span).should eq("required")
    fixed_array_field = struct_fields[4]
    common_lib_text(result, fixed_array_field.span).should eq("key : UInt8[128]")
    fixed_array_field.children.size.should eq(2)
    common_lib_text(result, tree.resolve(fixed_array_field.children.first).span).should eq("key")
    fixed_array_type = tree.resolve(fixed_array_field.children.last)
    fixed_array_type.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    common_lib_text(result, fixed_array_type.span).should eq("UInt8[128]")
    fixed_array_type.children.size.should eq(2)
    common_lib_text(result, tree.resolve(fixed_array_type.children.first).span).should eq("UInt8")
    common_lib_text(result, tree.resolve(fixed_array_type.children.last).span).should eq("128")

    union_node = aggregates[1]
    common_lib_text(result, union_node.end_span.not_nil!).should eq("end")
    union_body = tree.resolve(union_node.children[1])
    union_fields = union_body.children.map { |reference| tree.resolve(reference) }
    union_fields.map(&.kind.to_s).should eq(["LibAggregateField", "LibAggregateField"])
    include_field = union_fields.first
    common_lib_text(result, tree.resolve(include_field.children.first).span).should eq("include")
    common_lib_text(result, include_field.span).should eq("include : Int32")
    common_lib_text(result, tree.resolve(union_fields.last.children.first).span).should eq("bytes")

    {"struct", "union"}.each do |keyword|
      empty_source = "lib C\n  #{keyword}\n    Empty\n  end\nend\n"
      empty_result = common_lib_parse(empty_source, "empty-lib-#{keyword}")
      empty_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{keyword}: #{empty_result.issue.try(&.message)}"
      empty_tree = empty_result.tree.not_nil!
      empty_aggregate = common_lib_nodes(empty_tree, "LibAggregateDef").first
      empty_body = empty_tree.resolve(empty_aggregate.children.last)
      empty_body.children.should be_empty
      empty_body.span.start_byte.should eq(empty_body.span.end_byte)
    end

    field_layouts = {
      {"same-line", "lib C\n  struct S\n    first : Int32 second : Char*\n  end\nend\n"},
      {"same-line-first-field", "lib C\n  struct S first : Int32\n    second : Char*\n  end\nend\n"},
      {"semicolon", "lib C\n  struct S\n    first : Int32; second : Char*\n  end\nend\n"},
    }
    field_layouts.each do |(label, layout_source)|
      layout_result = common_lib_parse(layout_source, "lib-field-layout-#{label}")
      layout_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{layout_result.issue.try(&.message)}"
      layout_tree = layout_result.tree.not_nil!
      layout_aggregate = common_lib_nodes(layout_tree, "LibAggregateDef").first
      layout_body = layout_tree.resolve(layout_aggregate.children.last)
      layout_fields = layout_body.children.map { |reference| layout_tree.resolve(reference) }
      layout_fields.map { |field| common_lib_text(layout_result, field.span) }.should eq(["first : Int32", "second : Char*"]), label
    end
  end

  it "accepts a horizontal same-line Lib aggregate header" do
    source = "lib C struct S\n  value : Int32\nend\nend\n"
    result = common_lib_parse(source, "lib-same-line-aggregate-header")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    library = common_lib_nodes(tree, "LibDef").first
    aggregate = common_lib_nodes(tree, "LibAggregateDef").first
    name = tree.resolve(library.children.first)
    common_lib_text(
      result,
      AdamasV2::SourceSpan.new(result.revision, name.span.end_byte, aggregate.span.start_byte)
    ).should eq(" ")
  end

  it "rejects forged aggregate source ownership and struct discrimination" do
    source = "lib LibAggregateOwnerProbe\n  struct Entry\n    private : Int32\n  end\nend\n"
    result = common_lib_parse(source, "lib-aggregate-owner-base")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    lib_body = common_lib_nodes(tree, "LibBody").first
    aggregate = common_lib_nodes(tree, "LibAggregateDef").first
    aggregate_body = tree.resolve(aggregate.children.last)
    field = tree.resolve(aggregate_body.children.first)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "lib-field-grafted-to-lib-body") do |node|
        if node.ref == lib_body.ref
          common_lib_copy_node(node, [field.ref])
        else
          node
        end
      end
    end

    rebound = common_lib_rebind_revision(tree, source, "lib-aggregate-discriminator-revision")
    rebound_aggregate = rebound[:nodes].find { |node| node.kind.to_s == "LibAggregateDef" }.not_nil!
    forged_nodes = rebound[:nodes].map do |node|
      if node.ref == rebound_aggregate.ref
        common_lib_copy_node(node, is_struct: false)
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(rebound[:revision], rebound[:arena], rebound[:root], forged_nodes)
    end

    {
      {"leading-end", "foo", "end"},
      {"leading-struct-include", "private", "include"},
    }.each do |(label, original_name, forbidden_name)|
      field_source = "lib C\n  struct S\n    #{original_name} : Int32\n  end\nend\n"
      field_result = common_lib_parse(field_source, "lib-aggregate-#{label}-base")
      field_result.status.should eq(AdamasV2::ParseStatus::Complete), field_result.issue.try(&.message)
      field_tree = field_result.tree.not_nil!
      forged_source = field_source.sub("#{original_name} :", "#{forbidden_name} :")
      forged_fixture = common_lib_rebind_revision(field_tree, forged_source, "lib-aggregate-#{label}-revision")
      field_name = forged_fixture[:nodes].find { |node| node.kind.var? }.not_nil!
      name_forged_nodes = forged_fixture[:nodes].map do |node|
        node.ref == field_name.ref ? common_lib_copy_node(node, name_override: forbidden_name) : node
      end
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(
          forged_fixture[:revision],
          forged_fixture[:arena],
          forged_fixture[:root],
          name_forged_nodes
        )
      end
    end
  end

  it "preserves valued EnumMember structure inside a LibBody" do
    source = "lib EnumLibrary\n  enum Values\n    Ready   =   1 | 2\n    Grouped = (1 == 2)\n    Loop = while false\n      3\n    end\n    Callback = make_value do\n      4\n    end\n    BraceCallback = make_value { 5 }\n    Bare\n  end\nend\n"
    result = common_lib_parse(source, "valued-enum-member")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    lib_body = common_lib_nodes(tree, "LibBody").first
    enum_node = tree.resolve(lib_body.children.first)
    enum_node.kind.to_s.should eq("EnumDef")
    enum_body = tree.resolve(enum_node.children.last)
    enum_body.kind.to_s.should eq("EnumBody")
    enum_body.children.size.should eq(6)
    members = enum_body.children.map { |reference| tree.resolve(reference) }
    members.map(&.name).should eq(["Ready", "Grouped", "Loop", "Callback", "BraceCallback", "Bare"])
    members.map { |member| common_lib_text(result, member.span) }.should eq([
      "Ready   =   1 | 2",
      "Grouped = (1 == 2)",
      "Loop = while false\n      3\n    end",
      "Callback = make_value do\n      4\n    end",
      "BraceCallback = make_value { 5 }",
      "Bare",
    ])

    member = members.first
    member.kind.to_s.should eq("EnumMember")
    member.name_span.should_not be_nil
    common_lib_text(result, member.name_span.not_nil!).should eq("Ready")
    member.children.size.should eq(1)
    value = tree.resolve(member.children.first)
    value.kind.to_s.should eq("Call")
    value.name.should eq("|")
    common_lib_text(result, value.span).should eq("1 | 2")

    grouped = tree.resolve(members[1].children.first)
    grouped.kind.to_s.should eq("ExpressionsParen")
    grouped_inner = tree.resolve(grouped.children.first)
    grouped_inner.kind.to_s.should eq("Call")
    grouped_inner.name.should eq("==")

    loop_value = tree.resolve(members[2].children.first)
    loop_value.kind.to_s.should eq("While")
    block_call = tree.resolve(members[3].children.first)
    block_call.kind.to_s.should eq("CallWithBlock")
    block_call.children.size.should eq(2)
    callee = tree.resolve(block_call.children[0])
    callee.kind.to_s.should eq("Call")
    callee.name.should eq("make_value")
    block = tree.resolve(block_call.children[1])
    block.kind.to_s.should eq("Block")
    block.children.size.should eq(1)
    block_value = tree.resolve(block.children.first)
    block_value.kind.to_s.should eq("NumberLiteral")
    common_lib_text(result, block_value.span).should eq("4")

    brace_call = tree.resolve(members[4].children.first)
    brace_call.kind.to_s.should eq("CallWithBlock")
    brace_call.children.size.should eq(2)
    brace_callee = tree.resolve(brace_call.children[0])
    brace_callee.kind.to_s.should eq("Call")
    brace_callee.name.should eq("make_value")
    brace_block = tree.resolve(brace_call.children[1])
    brace_block.kind.to_s.should eq("Block")
    brace_block.children.size.should eq(1)
    brace_value = tree.resolve(brace_block.children.first)
    common_lib_text(result, brace_value.span).should eq("5")

    bare_member = members.last
    bare_member.kind.to_s.should eq("EnumMember")
    bare_member.children.should be_empty
    common_lib_text(result, bare_member.span).should eq("Bare")

    crlf_source = "lib EnumLayout\r\n  enum Values\r\n    Commented = # value follows\r\n      0x0400\r\n  end\r\nend\r\n"
    crlf_result = common_lib_parse(crlf_source, "valued-enum-member-crlf")
    crlf_result.status.should eq(AdamasV2::ParseStatus::Complete), crlf_result.issue.try(&.message)
    next unless crlf_result.status.complete?
    crlf_tree = crlf_result.tree.not_nil!
    crlf_member = crlf_tree.nodes.find { |node| node.kind.enum_member? }.not_nil!
    common_lib_text(crlf_result, crlf_member.span).should eq("Commented = # value follows\r\n      0x0400")
    crlf_value = crlf_tree.resolve(crlf_member.children.first)
    crlf_value.kind.to_s.should eq("NumberLiteral")
    common_lib_text(crlf_result, crlf_value.span).should eq("0x0400")
  end

  it "keeps shared annotation applications as ordered direct LibBody members" do
    source = "lib AnnotatedLibrary\n  @[Meta::Flags(flag_value() { 1 }, width: 2)]\n  enum VerifyMode\n    Read\n  end\n  @[::Meta::Tag]\n  type Handle = Void*\nend\n"
    result = common_lib_parse(source, "lib-annotation-members")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    lib_body = common_lib_nodes(tree, "LibBody").first
    members = lib_body.children.map { |reference| tree.resolve(reference) }
    members.map(&.kind.to_s).should eq(["Annotation", "EnumDef", "Annotation", "LibTypeDef"])
    members.map { |member| common_lib_text(result, member.span) }.should eq([
      "@[Meta::Flags(flag_value() { 1 }, width: 2)]",
      "enum VerifyMode\n    Read\n  end",
      "@[::Meta::Tag]",
      "type Handle = Void*",
    ])

    qualified_annotation = members.first
    annotation_children = qualified_annotation.children.map { |reference| tree.resolve(reference) }
    annotation_children.size.should eq(3)
    annotation_children[0].kind.to_s.should eq("Path")
    annotation_children[0].path_is_absolute.should be_false
    common_lib_text(result, annotation_children[0].span).should eq("Meta::Flags")
    annotation_children[1].kind.to_s.should eq("CallWithBlock")
    flag_call = tree.resolve(annotation_children[1].children.first)
    flag_call.kind.to_s.should eq("Call")
    flag_call.name.should eq("flag_value")
    annotation_children[2].kind.to_s.should eq("NamedArgument")
    annotation_children[2].name.should eq("width")
    width_value = tree.resolve(annotation_children[2].children.first)
    width_value.kind.to_s.should eq("NumberLiteral")
    common_lib_text(result, width_value.span).should eq("2")

    global_annotation = members[2]
    global_children = global_annotation.children.map { |reference| tree.resolve(reference) }
    global_children.size.should eq(1)
    global_children.first.kind.to_s.should eq("Path")
    global_children.first.path_is_absolute.should be_true
    common_lib_text(result, global_children.first.span).should eq("::Meta::Tag")

    order_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "lib-annotation-sibling-order") do |node|
        if node.ref == lib_body.ref
          common_lib_copy_node(
            node,
            children: [lib_body.children[1], lib_body.children[0], lib_body.children[2], lib_body.children[3]]
          )
        else
          node
        end
      end
    end
    order_error.message.should eq("syntax child spans must be ordered and non-overlapping")

    layout_cases = [
      {
        "same-line-spaced-repeated",
        "lib TightSpaced\n  @[A] @[B] enum Mode\n    Read\n  end\nend\n",
        ["Annotation", "Annotation", "EnumDef"],
      },
      {
        "same-line-tight-repeated",
        "lib TightAdjacent\n  @[A]@[B]enum Mode\n    Read\n  end\nend\n",
        ["Annotation", "Annotation", "EnumDef"],
      },
      {
        "same-line-do-block-annotation",
        "lib L\n  @[Attr(factory() do\n    1\n  end)] enum E\n    A\n  end\nend\n",
        ["Annotation", "EnumDef"],
      },
      {
        "same-line-alias-adjacency",
        "lib AliasBoundary\n  alias A = Int32 alias B = Bool\nend\n",
        ["TypeAlias", "TypeAlias"],
      },
      {
        "annotation-directly-before-end",
        "lib TightEnd\n  @[A]end\n",
        ["Annotation"],
      },
    ]
    layout_cases.each do |(label, layout_source, expected_member_kinds)|
      layout_result = common_lib_parse(layout_source, "lib-annotation-#{label}")
      layout_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{layout_result.issue.try(&.message)}"
      next unless layout_result.status.complete?
      layout_tree = layout_result.tree.not_nil!
      layout_body = common_lib_nodes(layout_tree, "LibBody").first
      layout_members = layout_body.children.map { |reference| layout_tree.resolve(reference) }
      layout_members.map(&.kind.to_s).should eq(expected_member_kinds), label
      if label == "same-line-do-block-annotation"
        annotation_arguments = layout_members.first.children.map { |reference| layout_tree.resolve(reference) }
        annotation_arguments[1].kind.to_s.should eq("CallWithBlock")
      end
      if label == "same-line-alias-adjacency"
        layout_members.map { |member| common_lib_text(layout_result, member.span) }.should eq([
          "alias A = Int32",
          "alias B = Bool",
        ])
        layout_members.map do |member|
          member.children.size.should eq(2)
          name = layout_tree.resolve(member.children.first)
          name.kind.to_s.should eq("Path")
          common_lib_text(layout_result, name.span)
        end.should eq(["A", "B"])
      end
    end
  end

  it "rejects a source-shaped comparison graft outside the enum initializer tier" do
    source = "value = 1\nenum ValueTier\n  Bitwise = 1 | 2\n  Explicit = value.==(2)\nend\n"
    result = common_lib_parse(source, "enum-value-tier")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    operator = tree.nodes.find { |node| node.kind.call? && node.name == "|" }.not_nil!
    explicit = tree.nodes.find { |node| node.kind.call? && node.name == "==" }.not_nil!
    explicit.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    explicit_member = tree.nodes.find do |node|
      node.kind.enum_member? && node.name == "Explicit" && node.children == [explicit.ref]
    end.not_nil!
    common_lib_text(result, explicit_member.span).should eq("Explicit = value.==(2)")

    malformed_source = source.sub("1 | 2", "1 < 2")
    malformed_source.bytesize.should eq(source.bytesize)
    rebound = common_lib_rebind_revision(tree, malformed_source, "enum-comparison-tier-graft")
    nodes = rebound[:nodes].map do |node|
      node.ref.index == operator.ref.index ? common_lib_copy_node(node, name_override: "<") : node
    end

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(rebound[:revision], rebound[:arena], rebound[:root], nodes)
    end
    error.message.should eq("EnumMember value is outside the source-owned enum expression tier")
  end

  it "keeps valued EnumMember children outside frozen V4 and V5 projections" do
    source = "enum FrozenValues\n  Ready = 1\nend\n"
    schemas = {
      {"V4", nil.as(String?)},
      {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)},
    }

    schemas.each do |(version, schema_id)|
      result, serialized, document = common_lib_wire_attempt(source, "#{version.downcase}-enum-value", schema_id)
      result.status.should eq(AdamasV2::ParseStatus::Complete), version
      serialized.projection_status.should eq("Rejected"), version
      projection = document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected"), version
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), version
      projection["issue"].as_h["message"].as_s.should eq(
        CandidateSourceClosureTree::MemberSerializer::ENUM_MEMBER_INITIALIZER_GUARD_MESSAGE
      ), version
      document.as_h["tree"].raw.should be_nil, version
    end
  end

  it "refuses a complete LibDef before native artifacts are produced" do
    common_lib_assert_native_refusal(
      "lib Unsupported\n  alias Callback = Int32 -> Int32\n  type Handle = Void*\n  struct Box\n    value : Int32\n  end\n  fun opaque(value : Int32)\nend\n",
      "ffi-declaration"
    )
  end

  it "preserves Proc types in method block parameters beside FFI Proc types" do
    source = "class CallbackHost\n  def invoke(&callback : Int32 -> Int32)\n    callback\n  end\nend\n"
    result = common_lib_parse(source, "method-block-proc-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    formal = tree.nodes.find { |node| node.kind.to_s == "MethodBlockParameter" }.not_nil!
    formal.name.should eq("callback")
    formal.children.size.should eq(1)
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.to_s.should eq("ProcType")
    body_use = tree.nodes.find do |node|
      node.kind.var? && node.name == "callback" && node.span.start_byte > formal.span.end_byte
    end.not_nil!
    body_use.name.should eq("callback")
  end

  it "admits nested library declarations only in the measured owners" do
    accepted = {
      {"module", "module Outer\n  lib Inner\n    enum Values\n      Ready = 1\n    end\n    fun ping\n  end\nend\n"},
      {"class", "class Outer\n  lib Inner\n    enum Values\n      Ready = 1\n    end\n    fun ping\n  end\nend\n"},
      {"if", "if true\n  lib Inner\n    enum Values\n      Ready = 1\n    end\n    fun ping\n  end\nend\n"},
      {"call-block", "consume do\n  lib Inner\n    enum Values\n      Ready = 1\n    end\n    fun ping\n  end\nend\n"},
      {"standalone-proc", "callback = -> do\n  lib Inner\n    enum Values\n      Ready = 1\n    end\n    fun ping\n  end\nend\n"},
    }
    accepted.each do |(label, source)|
      result = common_lib_parse(source, "nested-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      next unless result.status.complete?
      nested_tree = result.tree.not_nil!
      nested_libs = common_lib_nodes(nested_tree, "LibDef")
      nested_libs.size.should eq(1), label
      nested_lib_body = nested_tree.resolve(nested_libs.first.children[1])
      nested_enum = nested_lib_body.children.map { |reference| nested_tree.resolve(reference) }
        .find { |node| node.kind.to_s == "EnumDef" }.not_nil!
      nested_enum_body = nested_tree.resolve(nested_enum.children.last)
      nested_member = nested_tree.resolve(nested_enum_body.children.first)
      nested_member.kind.should eq(AdamasV2::SyntaxNodeKind::EnumMember), label
      nested_member.name.should eq("Ready"), label
      nested_member.name_span.should_not be_nil, label
      common_lib_text(result, nested_member.name_span.not_nil!).should eq("Ready"), label
      nested_member.children.size.should eq(1), label
      nested_value = nested_tree.resolve(nested_member.children.first)
      nested_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
      common_lib_text(result, nested_member.span).should eq("Ready = 1"), label
    end

    rejected = {
      {"inside-method", "class Outer\n  def method\n    lib Inner\n      enum Values\n        Ready = 1\n      end\n    end\n  end\nend\n"},
      {"nested-lib", "lib Outer\n  lib Inner\n    fun nested\n  end\n  fun outer\nend\n"},
    }
    rejected.each do |(label, source)|
      result = common_lib_parse(source, "invalid-owner-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end

    bodyful_fun = common_lib_parse("fun outside(value : Int32) : Int32\n  value\nend\n", "fun-outside-lib")
    bodyful_fun.status.should eq(AdamasV2::ParseStatus::Unsupported), bodyful_fun.issue.try(&.message)
    bodyful_fun.tree.should be_nil

    nested_fun = common_lib_parse("fun enclosing\n  lib Inner\n    fun ping\n  end\nend\n", "inside-fun")
    nested_fun.status.should eq(AdamasV2::ParseStatus::Unsupported), nested_fun.issue.try(&.message)
    nested_fun.tree.should be_nil
  end

  it "rejects malformed lib boundaries and malformed FFI declarations without a tree" do
    rejected = {
      {"missing-name", "lib\nend\n"},
      {"missing-end", "lib MissingEnd\n  fun ping\n"},
      {"qualified-aggregate-name", "lib C\n  struct Foo::Bar\n  end\nend\n"},
      {"absolute-aggregate-name", "lib C\n  struct ::Foo\n  end\nend\n"},
      {"missing-fun-name", "lib Broken\n  fun ()\nend\n"},
      {"unparenthesized-proc-parameter", "lib Broken\n  fun apply(Int32 -> Int32)\nend\n"},
      {"anonymous-typeof-parameter", "lib Broken\n  fun f(typeof(x))\nend\n"},
      {"duplicate-named-parameters", "lib Broken\n  fun dup(x : Int32, x : Int32)\nend\n"},
      {"constant-named-parameter", "lib Broken\n  fun f(Value : Int32)\nend\n"},
      {"missing-ffi-parameter-type", "lib Broken\n  fun f(out : )\nend\n"},
      {"struct-include-field", "lib Broken\n  struct S\n    include : Int32\n  end\nend\n"},
      {"union-include-path", "lib Broken\n  union U\n    include Foo\n  end\nend\n"},
      {"unterminated-lib-macro-control", "lib Broken\n  {% if flag?(:enabled) %}\n    fun branch_only() : Int32\nend\n"},
      {"malformed-arguments", "lib Broken\n  fun broken(value : Int32\nend\n"},
      {"varargs-trailing-comma", "lib Broken\n  fun v(...,)\nend\n"},
      {"comma-needs-proc-arrow", "lib Broken\n  fun f(value : Int32, Bool)\nend\n"},
      {"detached-end", "lib Detached\nend\nend\n"},
    }
    rejected.each do |(label, source)|
      result = common_lib_parse(source, "malformed-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "authenticates the complete lib owner, members, and paired end" do
    source = "lib First\n  fun alpha(value : Int32)\nend\nlib Second\n  fun beta(value : Bool)\nend\n"
    result = common_lib_parse(source, "ownership-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    next unless result.status.complete?

    tree = result.tree.not_nil!
    libraries = common_lib_nodes(tree, "LibDef")
    libraries.size.should eq(2)
    first_body = tree.resolve(libraries[0].children[1])
    second_body = tree.resolve(libraries[1].children[1])
    first_member = tree.resolve(first_body.children[0])
    second_member = tree.resolve(second_body.children[0])
    first_member.name.should eq("alpha")
    second_member.name.should eq("beta")

    rebased = SyntaxTreeMutationHelpers.rebase_reachable(tree, "lib-valid-rebase") { |node| node }
    common_lib_nodes(rebased, "LibDef").size.should eq(2)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, first_member.ref, "lib-detached-declaration") { |node| node }
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "lib-hidden-member") do |node|
        node.ref == first_body.ref ? common_lib_copy_node(node, [] of AdamasV2::NodeRef) : node
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "lib-cross-owner-member-graft") do |node|
        if node.ref == first_body.ref
          common_lib_copy_node(node, [second_member.ref])
        elsif node.ref == second_body.ref
          common_lib_copy_node(node, [first_member.ref])
        else
          node
        end
      end
    end

    second_end = libraries[1].end_span.not_nil!
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "lib-borrowed-end") do |node|
        node.ref == libraries[0].ref ? common_lib_copy_node(node, end_span: second_end) : node
      end
    end
  end
end
