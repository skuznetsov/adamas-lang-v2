require "../spec_helper"

private def nominal_parser_result(source : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new)
  unit = AdamasV2::SourceUnitKey.new("nominal-parser-spec", "mem://nominal-parser", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision, budget).parse
end

private def nominal_source_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def forged_assignment_tree(source : String, target_kind : AdamasV2::SyntaxNodeKind, target_name : String, root_kind : AdamasV2::SyntaxNodeKind) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-class-variable-#{root_kind}-#{target_kind}", "mem://forged-class-variable", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  number_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  assign_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  target_span = AdamasV2::SourceSpan.new(revision, 0_i64, target_name.bytesize.to_i64)
  number_span = AdamasV2::SourceSpan.new(revision, (source.bytesize - 1).to_i64, source.bytesize.to_i64)
  target = AdamasV2::SyntaxNode.new(
    target_ref,
    target_kind,
    target_span,
    target_name,
    nil,
    [] of AdamasV2::NodeRef
  )
  number = AdamasV2::SyntaxNode.new(
    number_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    number_span,
    nil,
    "1",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  assignment = AdamasV2::SyntaxNode.new(
    assign_ref,
    AdamasV2::SyntaxNodeKind::Assign,
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    nil,
    nil,
    [target_ref, number_ref]
  )
  nodes = [target, number, assignment]
  root = assignment.ref
  unless root_kind.assign?
    wrapper_ref = AdamasV2::NodeRef.new(arena, 3_i64)
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref,
      root_kind,
      assignment.span,
      nil,
      nil,
      [assignment.ref]
    )
    nodes << wrapper
    root = wrapper_ref
  end
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def nominal_parameter_tree_with_metadata(field : Symbol) : AdamasV2::SyntaxTree
  source = "x : Int32"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-parameter-#{field}", "mem://forged-parameter", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  type_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  parameter_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  type_span = AdamasV2::SourceSpan.new(revision, 4_i64, 9_i64)
  parameter_span = AdamasV2::SourceSpan.new(revision, 0_i64, 9_i64)
  parameter = AdamasV2::SyntaxNode.new(
    parameter_ref,
    AdamasV2::SyntaxNodeKind::Parameter,
    parameter_span,
    "x",
    nil,
    [type_ref],
    name_span: AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
    path_is_absolute: field == :path_is_absolute,
    is_struct: field == :is_struct,
    is_abstract: field == :is_abstract,
    visibility: field == :visibility ? AdamasV2::DeclarationVisibility::Private : nil,
    end_span: field == :end_span ? parameter_span : nil
  )
  type = AdamasV2::SyntaxNode.new(
    type_ref,
    AdamasV2::SyntaxNodeKind::TypeName,
    type_span,
    nil,
    "Int32",
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, parameter_ref, [type, parameter])
end

describe AdamasV2::Parser do
  it "admits ClassVariable reads and direct nominal-body initializers for module, class, and struct" do
    source = "module A\n  @@lock = Sync::Mutex.new\n  def value\n    @@lock\n  end\nend\n"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    module_node = tree.resolve(tree.root)
    module_node.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(module_node.children.last)
    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@lock")
    nominal_source_text(target.span, result.revision).should eq("@@lock")
    target.children.should be_empty
    target.integer_literal.should be_nil

    method = tree.resolve(body.children.last)
    method_body = tree.resolve(method.children.last)
    read = tree.resolve(method_body.children.first)
    read.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    read.name.should eq("@@lock")

    ["class", "struct"].each do |owner|
      owned = nominal_parser_result("#{owner} A\n  @@value = 1\nend\n")
      owned.status.should eq(AdamasV2::ParseStatus::Complete)
      owner_node = owned.tree.not_nil!.resolve(owned.tree.not_nil!.root)
      owner_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      body_node = owned.tree.not_nil!.resolve(owner_node.children.last)
      owned.tree.not_nil!.resolve(body_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    end

    standalone = nominal_parser_result("@@standalone\n")
    standalone.status.should eq(AdamasV2::ParseStatus::Complete)
    standalone_node = standalone.tree.not_nil!.resolve(standalone.tree.not_nil!.root)
    standalone_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    nominal_source_text(standalone_node.span, standalone.revision).should eq("@@standalone")
  end

  it "continues class-variable initializer expressions across newline trivia after equals" do
    sources = [
      "class A\n  @@x =\n    1\nend\n",
      "class A\n  @@x =\n\n    1\nend\n",
      "class A\n  @@x =\n  # between\n    1\nend\n",
    ]

    sources.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), source
      tree = result.tree.not_nil!
      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      body = tree.resolve(owner.children.last)
      assignment = tree.resolve(body.children.first)
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
      target.name.should eq("@@x")
      nominal_source_text(target.span, result.revision).should eq("@@x")
      value = tree.resolve(assignment.children.last)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      nominal_source_text(value.span, result.revision).should eq("1")
    end

    # A body terminator after continuation trivia is still a missing RHS.
    missing = nominal_parser_result("class A\n  @@value =\nend\n")
    missing.status.should eq(AdamasV2::ParseStatus::Rejected)
    missing.tree.should be_nil
    missing_issue = missing.issue.not_nil!
    missing_issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    missing_range = missing_issue.range.as(AdamasV2::SourceSpan)
    missing_range.start_byte.should eq(18_i64)
    missing_range.end_byte.should eq(19_i64)

    exhausted = nominal_parser_result("class A\n  @@value =\n")
    exhausted.status.should eq(AdamasV2::ParseStatus::Rejected)
    exhausted.tree.should be_nil
    exhausted_issue = exhausted.issue.not_nil!
    exhausted_issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    exhausted_range = exhausted_issue.range.as(AdamasV2::SourceSpan)
    exhausted_range.start_byte.should eq(18_i64)
    exhausted_range.end_byte.should eq(19_i64)
  end

  it "rejects malformed class variables and keeps writes outside nominal members unsupported" do
    {
      "class A\n  @@\nend\n"                               => AdamasV2::ParseStatus::Rejected,
      "class A\n  @@9bad = 1\nend\n"                       => AdamasV2::ParseStatus::Rejected,
      "class A\n  @@value =\nend\n"                        => AdamasV2::ParseStatus::Rejected,
      "class A\n  @@lock += 1\nend\n"                      => AdamasV2::ParseStatus::Unsupported,
      "class A\n  @@lock : Int32\nend\n"                   => AdamasV2::ParseStatus::Unsupported,
      "class A\n  def value\n    @@lock = 1\n  end\nend\n" => AdamasV2::ParseStatus::Unsupported,
    }.each do |source, status|
      result = nominal_parser_result(source)
      result.status.should eq(status), source
      result.tree.should be_nil
    end

    suffix = nominal_parser_result("@@name? = 1\n")
    suffix.status.should_not eq(AdamasV2::ParseStatus::Complete)
    suffix.tree.should be_nil

    {
      {"class A\n  @@\nend\n", 10_i64, 12_i64},
      {"class A\n  @@9bad = 1\nend\n", 12_i64, 13_i64},
    }.each do |source, start_byte, end_byte|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
      range = issue.range.as(AdamasV2::RawByteRange)
      range.start_byte.should eq(start_byte)
      range.end_byte.should eq(end_byte)
    end

    {
      {"class A\n  @@lock += 1\nend\n", 17_i64, 18_i64},
      {"class A\n  @@lock : Int32\nend\n", 17_i64, 18_i64},
    }.each do |source, start_byte, end_byte|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      case range = issue.range
      when AdamasV2::SourceSpan
        range.start_byte.should eq(start_byte)
        range.end_byte.should eq(end_byte)
      when AdamasV2::RawByteRange
        range.start_byte.should eq(start_byte)
        range.end_byte.should eq(end_byte)
      end
    end

    separated_operator = "class A\n  @@lock\n  += 1\nend\n"
    separated = nominal_parser_result(separated_operator)
    separated.status.should eq(AdamasV2::ParseStatus::Unsupported)
    separated.tree.should be_nil
    separated_issue = separated.issue.not_nil!
    separated_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    separated_range = separated_issue.range.as(AdamasV2::SourceSpan)
    separated_range.start_byte.should eq(19_i64)
    separated_range.end_byte.should eq(separated_operator.bytesize.to_i64)
  end

  it "rejects ClassVariable assignments outside a uniquely owned nominal body after valid local shapes" do
    context_error = "ClassVariable Assign must be a direct member of a uniquely owned ModuleDef/ClassDef NominalBody"
    [
      {"@@value = 1", AdamasV2::SyntaxNodeKind::ClassVariable, "@@value", AdamasV2::SyntaxNodeKind::Assign},
      {"@@value = 1", AdamasV2::SyntaxNodeKind::ClassVariable, "@@value", AdamasV2::SyntaxNodeKind::MethodBody},
      {"@@value = 1", AdamasV2::SyntaxNodeKind::ClassVariable, "@@value", AdamasV2::SyntaxNodeKind::NominalBody},
    ].each do |source, target_kind, target_name, root_kind|
      error = expect_raises(ArgumentError) do
        forged_assignment_tree(source, target_kind, target_name, root_kind)
      end
      error.message.should eq(context_error)
    end
  end

  it "rejects nominal Assign targets other than a ClassVariable" do
    {
      {"value = 1", AdamasV2::SyntaxNodeKind::Var, "value"},
      {"@value = 1", AdamasV2::SyntaxNodeKind::InstanceVariable, "@value"},
    }.each do |source, target_kind, target_name|
      error = expect_raises(ArgumentError) do
        forged_assignment_tree(source, target_kind, target_name, AdamasV2::SyntaxNodeKind::NominalBody)
      end
      error.message.should eq("NominalBody requires ordered nominal declaration children")
    end
  end

  it "validates the ClassVariable integer payload on its expression leaf" do
    source = "@@value"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-class-variable-payload", "mem://forged-class-variable-payload", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    ref = AdamasV2::NodeRef.new(arena, 0_i64)
    leaf = AdamasV2::SyntaxNode.new(
      ref,
      AdamasV2::SyntaxNodeKind::ClassVariable,
      AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
      source,
      nil,
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, ref, [leaf])
    end
    error.message.should eq("ClassVariable requires one exact source-owned @@name spelling, no children, and no integer spelling metadata")
  end

  it "retains ordered nominal declarations, structured paths, and owned end spans" do
    source = "module Outer\n  class ::Types::Box(T) < Base::Root\n    private module Inner\n    end\n    enum State : UInt8\n      Ready\n    end\n  end\nend\nmodule Outer\nend"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    outer = tree.resolve(root.children[0])
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    outer.end_span.should_not be_nil
    nominal_source_text(outer.end_span.not_nil!, result.revision).should eq("end")
    outer_body = tree.resolve(outer.children.last)
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    outer_body.children.size.should eq(1)

    box = tree.resolve(outer_body.children.first)
    box.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    box.is_struct.should be_false
    box.is_abstract.should be_false
    nominal_source_text(box.span, result.revision).should start_with("class ::Types::Box(T)")
    nominal_source_text(box.end_span.not_nil!, result.revision).should eq("end")

    name = tree.resolve(box.children[0])
    name.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    name.path_is_absolute.should be_true
    name.children.map { |segment| tree.resolve(segment).name }.should eq(["Types", "Box"])
    parameters = tree.resolve(box.children[1])
    parameters.kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameterList)
    parameters.children.map { |parameter| tree.resolve(parameter).name }.should eq(["T"])
    superclass = tree.resolve(box.children[2])
    superclass.path_is_absolute.should be_false
    superclass.children.map { |segment| tree.resolve(segment).name }.should eq(["Base", "Root"])

    body = tree.resolve(box.children.last)
    body.children.size.should eq(2)
    visibility = tree.resolve(body.children.first)
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    tree.resolve(visibility.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)

    enum_node = tree.resolve(body.children.last)
    enum_node.kind.should eq(AdamasV2::SyntaxNodeKind::EnumDef)
    enum_node.children.size.should eq(3)
    enum_base = tree.resolve(enum_node.children[1])
    enum_base.children.map { |segment| tree.resolve(segment).name }.should eq(["UInt8"])
    members = tree.resolve(enum_node.children.last)
    members.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    members.children.map { |member| tree.resolve(member).name }.should eq(["Ready"])

    reopening = tree.resolve(root.children[1])
    reopening.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "keeps empty nominal bodies at their real close and preserves class metadata" do
    source = "abstract class Empty(T)\nend\nstruct Value\nend"
    result = nominal_parser_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    abstract_class = tree.resolve(root.children[0])
    abstract_class.is_abstract.should be_true
    abstract_class.is_struct.should be_false
    abstract_body = tree.resolve(abstract_class.children.last)
    abstract_body.children.should be_empty
    abstract_body.span.start_byte.should eq(abstract_class.end_span.not_nil!.start_byte)
    abstract_body.span.end_byte.should eq(abstract_body.span.start_byte)

    struct_node = tree.resolve(root.children[1])
    struct_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    struct_node.is_struct.should be_true
    struct_node.is_abstract.should be_false
  end

  it "matches pinned generic declaration-header boundaries without publishing partial trees" do
    rejected_headers = [
      "enum E(T)\nend",
      "enum E : Base(T)\nend",
      "class A(t)\nend",
      "class A(T, T)\nend",
    ]
    rejected_headers.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil
      result.issue.should_not be_nil
    end

    trailing_comma = nominal_parser_result("class Box(T,)\nend")
    trailing_comma.status.should eq(AdamasV2::ParseStatus::Complete)
    trailing_tree = trailing_comma.tree.not_nil!
    trailing_class = trailing_tree.resolve(trailing_tree.root)
    trailing_parameters = trailing_tree.resolve(trailing_class.children[1])
    trailing_parameters.children.size.should eq(1)

    [
      "class Box(\n  T\n)\nend",
      "class Box(T, # comment\n U)\nend",
    ].each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
    end
  end

  it "returns no tree for nominal syntax outside the slice and preserves valid function-type guards" do
    unsupported_sources = [
      "Foo::Bar",
      "module A :: B\nend",
      "if true\n  module A\n  end\nelse\n  1\nend",
      "def qualified(x : Foo::Bar) : Int32\n  1\nend",
      "def generic(x : Array(Int32)) : Int32\n  1\nend",
      "def union(x : Int32 | String) : Int32\n  1\nend",
    ]
    unsupported_sources.each do |source|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
    end

    method_source = "module A\n  def run(x : Int32) : Int32\n    x\n  end\nend"
    method_result = nominal_parser_result(method_source)
    method_result.status.should eq(AdamasV2::ParseStatus::Complete)
    method_tree = method_result.tree.not_nil!
    module_node = method_tree.nodes.find(&.kind.module_def?).not_nil!
    nominal_body = method_tree.resolve(module_node.children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.size.should eq(1)
    method = method_tree.resolve(nominal_body.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("run")
    signature = method_tree.resolve(method.children.first)
    parameter = method_tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    method_tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_body = method_tree.resolve(method.children.last)
    method_tree.resolve(method_body.children.first).name.should eq("x")

    function_class = nominal_parser_result("def f(x : Int32) : Int32\n  if true\n    class Nested\n    end\n  end\n  x\nend")
    function_class.status.should eq(AdamasV2::ParseStatus::Rejected)
    function_class.tree.should be_nil
  end

  it "defers pin-valid newline and comment trivia after path separators without hiding malformed segments" do
    unsupported_cases = {
      {"module A::\n B\nend\n", 10_i64},
      {"module ::\n A\nend\n", 9_i64},
      {"module A:: # comment\n B\nend\n", 11_i64},
      {"module :: # comment\n A\nend\n", 10_i64},
    }
    unsupported_cases.each do |source, expected_start|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
      result.issue.not_nil!.range.start_byte.should eq(expected_start)
    end

    rejected_cases = {
      {"module A::\nend\n", 11_i64},
      {"module ::\nend\n", 10_i64},
      {"module A::\n", 11_i64},
    }
    rejected_cases.each do |source, expected_start|
      result = nominal_parser_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil
      result.issue.not_nil!.range.start_byte.should eq(expected_start)
    end
  end

  it "rejects forged declaration-name leaves whose bytes are not an admitted token spelling" do
    {
      AdamasV2::SyntaxNodeKind::PathSegment,
      AdamasV2::SyntaxNodeKind::TypeParameter,
      AdamasV2::SyntaxNodeKind::EnumMember,
    }.each_with_index do |kind, index|
      source = "A+"
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("forged-nominal-#{index}", "mem://forged-nominal", "root"),
        source.to_slice
      )
      arena = AdamasV2::ArenaId.create(revision, "syntax")
      ref = AdamasV2::NodeRef.new(arena, 0_i64)
      leaf = AdamasV2::SyntaxNode.new(
        ref,
        kind,
        AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
        "A+",
        nil,
        [] of AdamasV2::NodeRef
      )
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(revision, arena, ref, [leaf])
      end
    end
  end

  it "validates default declaration metadata on legacy nodes and keeps existing budgets" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("legacy-metadata", "mem://legacy-metadata", "root"),
      "1".to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    ref = AdamasV2::NodeRef.new(arena, 0_i64)
    malformed_legacy_node = AdamasV2::SyntaxNode.new(
      ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      path_is_absolute: true,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, ref, [malformed_legacy_node])
    end

    node_limit = nominal_parser_result("module A\nend", AdamasV2::ParseBudget.new(max_nodes: 2))
    node_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    node_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    node_limit.tree.should be_nil

    nesting_limit = nominal_parser_result("module A\n  class B\n  end\nend", AdamasV2::ParseBudget.new(max_nesting: 1))
    nesting_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    nesting_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    nesting_limit.tree.should be_nil

    ast_depth_limit = nominal_parser_result("module A\nend", AdamasV2::ParseBudget.new(max_ast_depth: 2))
    ast_depth_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    ast_depth_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    ast_depth_limit.tree.should be_nil
  end

  it "rejects every new declaration metadata field on an otherwise-valid Parameter" do
    [
      :path_is_absolute,
      :is_struct,
      :is_abstract,
      :visibility,
      :end_span,
    ].each do |field|
      expect_raises(ArgumentError) do
        nominal_parameter_tree_with_metadata(field)
      end
    end
  end

  it "shares one node budget across nominal and following top-level expressions" do
    result = nominal_parser_result("module A\nend\n1", AdamasV2::ParseBudget.new(max_nodes: 5))
    result.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    result.tree.should be_nil
    result.root.should be_nil
  end
end
