require "../spec_helper"
require "digest/sha256"
require "file_utils"
require "json"
require "random/secure"
require "./syntax_tree_mutation_helpers"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def common_lib_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-lib-grammar", "mem://common-lib-grammar/#{label}", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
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
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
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

private COMMON_LIB_NATIVE_MANIFEST = File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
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

  it "keeps alias wildcard outputs refused without publishing a tree" do
    result = common_lib_parse("lib LibWildcardAlias\n  alias Callback = Int32 -> _\nend\n", "wildcard-alias-output")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "rejects forged direct-member roles and visibility wrappers around lib aliases" do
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

    visibility_source = "lib LibVisibilityProbe\n        alias Callback = Int32\nend\n"
    visibility_result = common_lib_parse(visibility_source, "alias-visibility-base")
    visibility_result.status.should eq(AdamasV2::ParseStatus::Complete), visibility_result.issue.try(&.message)
    visibility_base = visibility_result.tree.not_nil!
    mutated_source = visibility_source.sub("        alias", "private alias")
    mutated_source.bytesize.should eq(visibility_source.bytesize)
    visibility_fixture = common_lib_rebind_revision(visibility_base, mutated_source, "lib-alias-visibility-source")
    visibility_revision = visibility_fixture[:revision]
    visibility_arena = visibility_fixture[:arena]
    visibility_body = visibility_fixture[:nodes].find { |node| node.kind.lib_body? }.not_nil!
    visibility_alias = visibility_fixture[:nodes].find { |node| node.kind.type_alias? }.not_nil!
    wrapper_ref = AdamasV2::NodeRef.new(visibility_arena, visibility_fixture[:nodes].size.to_i64)
    wrapper_span = AdamasV2::SourceSpan.new(
      visibility_revision,
      visibility_alias.span.start_byte - "private ".bytesize.to_i64,
      visibility_alias.span.end_byte
    )
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref,
      AdamasV2::SyntaxNodeKind::VisibilityModifier,
      wrapper_span,
      nil,
      nil,
      [visibility_alias.ref],
      visibility: AdamasV2::DeclarationVisibility::Private
    )
    visibility_nodes = visibility_fixture[:nodes].map do |node|
      if node.ref == visibility_body.ref
        body_span = AdamasV2::SourceSpan.new(visibility_revision, wrapper_span.start_byte, node.span.end_byte)
        common_lib_copy_node(node, [wrapper_ref], span: body_span)
      else
        node
      end
    end
    visibility_nodes << wrapper
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        visibility_revision,
        visibility_arena,
        visibility_fixture[:root],
        visibility_nodes
      )
    end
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
    source = "lib Shapes\n  alias Callback = Int32 -> Int32\n  fun opaque(value : typeof(hidden_call))\nend\nvisible_call()\n"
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
    lib_source = "lib Shapes\n  alias Callback = Int32, Bool -> Int32\n  fun callback(value : Callback)\nend\n"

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

  it "refuses a complete LibDef before native artifacts are produced" do
    common_lib_assert_native_refusal(
      "lib Unsupported\n  alias Callback = Int32 -> Int32\n  fun opaque(value : Int32)\nend\n",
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
      {"module", "module Outer\n  lib Inner\n    fun ping\n  end\nend\n"},
      {"class", "class Outer\n  lib Inner\n    fun ping\n  end\nend\n"},
      {"if", "if true\n  lib Inner\n    fun ping\n  end\nend\n"},
      {"call-block", "consume do\n  lib Inner\n    fun ping\n  end\nend\n"},
      {"standalone-proc", "callback = -> do\n  lib Inner\n    fun ping\n  end\nend\n"},
    }
    accepted.each do |(label, source)|
      result = common_lib_parse(source, "nested-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      next unless result.status.complete?
      common_lib_nodes(result.tree.not_nil!, "LibDef").size.should eq(1), label
    end

    rejected = {
      {"inside-method", "class Outer\n  def method\n    lib Inner\n      fun ping\n    end\n  end\nend\n"},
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
      {"missing-fun-name", "lib Broken\n  fun ()\nend\n"},
      {"unparenthesized-proc-parameter", "lib Broken\n  fun apply(Int32 -> Int32)\nend\n"},
      {"duplicate-named-parameters", "lib Broken\n  fun dup(x : Int32, x : Int32)\nend\n"},
      {"constant-named-parameter", "lib Broken\n  fun f(Value : Int32)\nend\n"},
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
