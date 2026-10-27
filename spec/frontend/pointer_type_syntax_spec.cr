require "../spec_helper"
require "./syntax_tree_mutation_helpers"
require "digest/sha256"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def pointer_type_syntax_parse(source : String, label : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("pointer-type-syntax", "mem://pointer-type-syntax/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision, budget).parse}
end

private def pointer_type_syntax_text(revision : AdamasV2::SourceRevision, node : AdamasV2::SyntaxNode) : String
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def pointer_type_syntax_depth(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : Int32
  node = tree.resolve(ref)
  return 1 if node.children.empty?

  1 + node.children.map { |child| pointer_type_syntax_depth(tree, child) }.max
end

private def pointer_type_syntax_clone_span(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end

private def pointer_type_syntax_rebase_to_source(
  tree : AdamasV2::SyntaxTree,
  label : String,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  spans = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| refs[child.index.to_i32] }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, spans.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      spans.call(node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| spans.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| spans.call(span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| spans.call(span) },
      node.multi_assignment_layout,
      external_parameter_name: node.external_parameter_name,
      float_literal: node.float_literal
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def pointer_type_wire_attempt(
  source : String,
  label : String,
  candidate_schema_id : String?,
) : {AdamasV2::ParseResult, CandidateSourceClosureTree::SerializedMember, JSON::Any}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("pointer-type-wire", "mem://pointer-type-wire/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64, "b" * 64, "c" * 40, "1.21.1", "d" * 40, "e" * 40, "f" * 64,
    candidate_schema_id
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/pointer_type_wire_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source)
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  {result, serialized, JSON.parse(String.new(serialized.bytes))}
end

describe "pointer type suffix syntax" do
  it "parses the real cstr.as(UInt32*) shape with exact source ownership" do
    source = "value.as(UInt32*)"
    revision, result = pointer_type_syntax_parse(source, "single-cast")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    pointer = tree.nodes.find { |node| node.kind.to_s == "PointerType" }.not_nil!
    pointer.children.size.should eq(1)
    pointer_type_syntax_text(revision, pointer).should eq("UInt32*")
    pointer.span.start_byte.should eq(source.index("UInt32*").not_nil!.to_i64)
    pointee = tree.resolve(pointer.children.first)
    pointee.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    pointer_type_syntax_text(revision, pointee).should eq("UInt32")
    pointee.span.end_byte.should eq(pointer.span.end_byte - 1)
  end

  it "left-nests repeated pointer suffixes and preserves suffix composition order" do
    source = <<-CR
      alias WidePointer = UInt32**
      alias TriplePointer = UInt8***
      alias OptionalPointer = UInt32*?
      alias PointerToOptional = UInt32?*
      CR
    revision, result = pointer_type_syntax_parse(source, "nested-and-composed")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.to_s == "PointerType" && pointer_type_syntax_text(revision, node) == "UInt32**"
    end.not_nil!
    outer.children.size.should eq(1)
    inner = tree.resolve(outer.children.first)
    inner.kind.to_s.should eq("PointerType")
    pointer_type_syntax_text(revision, inner).should eq("UInt32*")
    pointer_type_syntax_text(revision, outer).should eq("UInt32**")
    pointee = tree.resolve(inner.children.first)
    pointee.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    pointer_type_syntax_text(revision, pointee).should eq("UInt32")

    triple = tree.nodes.find do |node|
      node.kind.to_s == "PointerType" && pointer_type_syntax_text(revision, node) == "UInt8***"
    end.not_nil!
    second = tree.resolve(triple.children.first)
    third = tree.resolve(second.children.first)
    pointer_type_syntax_text(revision, second).should eq("UInt8**")
    pointer_type_syntax_text(revision, third).should eq("UInt8*")

    optional_pointer = tree.nodes.find do |node|
      node.kind.to_s == "PointerType" && pointer_type_syntax_text(revision, node) == "UInt32?*"
    end.not_nil!
    tree.resolve(optional_pointer.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    pointer_to_optional = tree.nodes.find do |node|
      node.kind.to_s == "NilableType" && pointer_type_syntax_text(revision, node) == "UInt32*?"
    end.not_nil!
    tree.resolve(pointer_to_optional.children.first).kind.to_s.should eq("PointerType")
  end

  it "admits pointer suffixes in aliases, annotated aliases, nominal owners, and common type constructors" do
    source = <<-CR
      @[PointerInfo]
      alias BytePointer = UInt8*
      alias WidePointer = UInt32**
      alias NestedPointer = Array(UInt32**)
      alias TuplePointers = {UInt8*, UInt32**}
      alias Callback = Proc(UInt8*, UInt32**)
      alias MaybePointer = UInt32*?
      alias PointerToMaybe = UInt32?*
      class PointerTypeOwner
        def take(value : UInt32*) : UInt32*
          value
        end
      end
      CR
    revision, result = pointer_type_syntax_parse(source, "type-owners")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    {"UInt8*", "UInt32**", "UInt32*", "UInt32?*"}.each do |fragment|
      tree.nodes.any? do |node|
        node.kind.to_s == "PointerType" && pointer_type_syntax_text(revision, node) == fragment
      end.should be_true, fragment
    end
    tree.nodes.any? { |node| node.kind.to_s == "TupleType" }.should be_true
    tree.nodes.any? { |node| node.kind.to_s == "GenericType" && pointer_type_syntax_text(revision, node) == "Array(UInt32**)" }.should be_true
    tree.nodes.any? do |node|
      next false unless node.kind.to_s == "TypeAlias"

      name = tree.resolve(node.children.first)
      name.children.any? { |segment_ref| tree.resolve(segment_ref).name == "BytePointer" }
    end.should be_true
    tree.nodes.any? { |node| node.kind.to_s == "MethodParameter" && node.name == "value" }.should be_true
  end

  it "admits pointer targets in IsA predicates, including a pointer union with Nil" do
    source = <<-CR
      class PointerIsAOwner
        def check(value)
          value.is_a?(UInt32*)
          value.is_a?(UInt32* | Nil)
        end
      end
      CR
    revision, result = pointer_type_syntax_parse(source, "is-a-targets")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicates = tree.nodes.select { |node| node.kind.to_s == "IsAPredicate" }
    predicates.size.should eq(2)
    targets = predicates.map { |predicate| tree.resolve(predicate.children.last) }
    targets.map(&.kind.to_s).should eq(["PointerType", "UnionType"])
    pointer_type_syntax_text(revision, targets.first).should eq("UInt32*")
    pointer_type_syntax_text(revision, targets.last).should eq("UInt32* | Nil")
    tree.resolve(targets.last.children.first).kind.to_s.should eq("PointerType")
  end

  it "keeps suffix recognition horizontal and admits post-suffix comments and CRLF" do
    {
      {"alias Spaced = UInt32 * *\n", "horizontal"},
      {"value.as(UInt32* # after pointer\n)", "line-comment-after-suffix"},
      {"value.as(UInt32*\r\n)", "crlf-after-suffix"},
    }.each do |source, label|
      revision, result = pointer_type_syntax_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      pointer = tree.nodes.find { |node| node.kind.to_s == "PointerType" }.not_nil!
      pointer_type_syntax_text(revision, pointer).should match(/\*\z/)
    end

    {
      {"value.as(UInt32\n*)", "newline-before-suffix"},
      {"value.as(UInt32\r\n*)", "crlf-before-suffix"},
      {"value.as(UInt32 # before pointer\n*)", "comment-before-suffix"},
      {"alias Split = UInt32*\n*\n", "newline-between-suffixes"},
      {"alias Split = UInt32*\r\n*\n", "crlf-between-suffixes"},
    }.each do |source, label|
      _revision, result = pointer_type_syntax_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "composes pointer casts with following typed arrays and admits direct pointer array types" do
    {
      {"value.as(UInt32*)\n[] of Int32\n", "single-cast-before-array"},
      {"value.as(UInt32**)\n[] of Int32\n", "double-cast-before-array"},
      {"value.as(Array(UInt32**))\n[] of Int32\n", "generic-cast-before-array"},
      {"[] of UInt32**\n", "direct-double-pointer-array"},
    }.each do |source, label|
      revision, result = pointer_type_syntax_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      arrays = tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
      arrays.size.should eq(1), label
      pointer = tree.nodes.find { |node| node.kind.to_s == "PointerType" }
      pointer.should_not be_nil, label
      pointer_type_syntax_text(revision, pointer.not_nil!).should contain("*")
    end
  end

  it "keeps pointer type suffixes distinct from multiplication and maximal compound operators" do
    _revision, multiplication = pointer_type_syntax_parse("value * 2", "multiplication-control")
    multiplication.status.should eq(AdamasV2::ParseStatus::Complete), multiplication.issue.try(&.message)
    multiplication.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "PointerType" }.should be_false

    _revision, power = pointer_type_syntax_parse("value ** 2", "power-control")
    power.status.should eq(AdamasV2::ParseStatus::Unsupported)
    power.tree.should be_nil

    _revision, single_star_equal = pointer_type_syntax_parse("alias Invalid = UInt32*=\n", "single-star-equal")
    single_star_equal.status.should_not eq(AdamasV2::ParseStatus::Complete)
    single_star_equal.tree.should be_nil
    _revision, double_star_equal = pointer_type_syntax_parse("alias Invalid = UInt32**=\n", "double-star-equal")
    double_star_equal.status.should_not eq(AdamasV2::ParseStatus::Complete)
    double_star_equal.tree.should be_nil
  end

  it "keeps the known as? restriction explicit and restores suffix context around expression tails" do
    _revision, nilable_pointer = pointer_type_syntax_parse("value.as?(UInt32*)", "nilable-pointer-current-limit")
    nilable_pointer.status.should eq(AdamasV2::ParseStatus::Unsupported)
    nilable_pointer.tree.should be_nil
    nilable_pointer.issue.should_not be_nil

    _revision, power_after_pointer = pointer_type_syntax_parse(
      "value.as(UInt32**)\nvalue ** 2\n",
      "power-after-pointer"
    )
    power_after_pointer.status.should eq(AdamasV2::ParseStatus::Unsupported)
    power_after_pointer.tree.should be_nil

    _revision, multiply_after_pointer = pointer_type_syntax_parse(
      "value.as(UInt32**)\nvalue * 2\n",
      "multiply-after-pointer"
    )
    multiply_after_pointer.status.should eq(AdamasV2::ParseStatus::Complete), multiply_after_pointer.issue.try(&.message)
    multiply_tree = multiply_after_pointer.tree.not_nil!
    multiply_tree.nodes.count { |node| node.kind.to_s == "PointerType" }.should eq(2)
    multiply_tree.nodes.any? do |node|
      node.kind.to_s == "Call" && node.name == "*"
    end.should be_true
  end

  it "charges pointer nodes to node and AST-depth budgets without publishing a partial tree" do
    source = "value.as(UInt32**)"
    revision, complete = pointer_type_syntax_parse(source, "budget-control")
    complete.status.should eq(AdamasV2::ParseStatus::Complete), complete.issue.try(&.message)
    tree = complete.tree.not_nil!
    exact_depth = pointer_type_syntax_depth(tree, tree.root)

    node_limited = AdamasV2::Parser.new(
      revision,
      AdamasV2::ParseBudget.new(max_nodes: tree.nodes.size.to_i32 - 1)
    ).parse
    node_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    node_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    node_limited.tree.should be_nil
    node_limited.root.should be_nil

    depth_limited = AdamasV2::Parser.new(
      revision,
      AdamasV2::ParseBudget.new(max_nodes: tree.nodes.size.to_i32, max_ast_depth: exact_depth - 1)
    ).parse
    depth_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    depth_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    depth_limited.tree.should be_nil
    depth_limited.root.should be_nil
  end

  it "accepts a same-source rebase and rejects forged pointer spans and compound-token prefixes" do
    source = "alias BytePointer = UInt8*\nalias WidePointer = UInt32**\n"
    revision, result = pointer_type_syntax_parse(source, "source-auth-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    pointer = tree.nodes.find do |node|
      node.kind.to_s == "PointerType" && pointer_type_syntax_text(revision, node) == "UInt8*"
    end.not_nil!

    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "pointer-type-source-control") { |node| node }
    unchanged.nodes.size.should eq(tree.nodes.size)
    unchanged.nodes.map(&.kind).should eq(tree.nodes.map(&.kind))

    clipped_end = pointer.span.end_byte - 1
    clipped_span = AdamasV2::SourceSpan.new(revision, pointer.span.start_byte, clipped_end)
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "pointer-type-span-forgery") do |node|
        node.ref == pointer.ref ? pointer_type_syntax_clone_span(node, clipped_span) : node
      end
    end

    mutated_source = source.sub("UInt32**", "UInt32*=")
    expect_raises(ArgumentError) do
      pointer_type_syntax_rebase_to_source(tree, "pointer-type-compound-prefix-forgery", mutated_source)
    end
  end

  it "keeps V4 and V5 projections closed to PointerType while preserving plain typed-empty arrays" do
    schemas = [] of Tuple(String, String?)
    schemas << {"V4", nil.as(String?)}
    schemas << {"V5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID.as(String?)}

    schemas.each do |label, schema_id|
      control, control_serialized, control_document = pointer_type_wire_attempt(
        "[] of UInt32\n",
        "#{label.downcase}-plain-type-control",
        schema_id
      )
      control.status.should eq(AdamasV2::ParseStatus::Complete), control.issue.try(&.message)
      control_serialized.projection_status.should eq("Complete")
      control_document.as_h["projection"].as_h["status"].as_s.should eq("Complete")
      control_document.as_h["tree"].raw.should_not be_nil

      result, serialized, document = pointer_type_wire_attempt(
        "[] of UInt32**\n",
        "#{label.downcase}-pointer-type-rejected",
        schema_id
      )
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      serialized.parse_status.should eq("Complete")
      serialized.projection_status.should eq("Rejected")
      projection = document.as_h["projection"].as_h
      projection["status"].as_s.should eq("Rejected")
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
      document.as_h["tree"].raw.should be_nil
    end
  end
end
