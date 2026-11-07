require "../spec_helper"
require "digest/sha256"
require "json"
require "./syntax_tree_mutation_helpers"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def special_variable_grammar_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("special-variable-grammar-spec", "mem://special-variable-grammar-spec", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def special_variable_grammar_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def special_variable_grammar_assert_leaf(
  result : AdamasV2::ParseResult,
  variable : AdamasV2::SyntaxNode,
  expected_name : String,
) : Nil
  variable.kind.to_s.should eq("SpecialVariable")
  variable.name.should eq(expected_name)
  variable.children.should be_empty
  variable.value.should be_nil
  variable.call_form.should be_nil
  variable.name_span.should be_nil
  variable.path_is_absolute.should be_false
  variable.is_struct.should be_false
  variable.is_abstract.should be_false
  variable.visibility.should be_nil
  variable.end_span.should be_nil
  variable.integer_literal.should be_nil
  variable.block_parameters.should be_empty
  variable.header_span.should be_nil
  variable.multi_assignment_layout.should be_nil
  variable.external_parameter_name.should be_nil
  variable.float_literal.should be_nil
  variable.regex_options.should be_nil
  variable.span.validate_for!(result.revision)
  (variable.span.end_byte - variable.span.start_byte).should eq(2_i64)
  special_variable_grammar_text(result, variable.span).should eq(expected_name)
end

private def special_variable_grammar_copy(
  node : AdamasV2::SyntaxNode,
  *,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    name,
    value,
    children,
    call_form,
    name_span,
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
    float_literal: node.float_literal,
    regex_options: node.regex_options,
  )
end

private def special_variable_grammar_identity(candidate_schema_id : String) : CandidateSourceClosureTree::CaptureIdentity
  schema_sha256 = if candidate_schema_id == CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
                    "f" * 64
                  else
                    Digest::SHA256.hexdigest(File.read("tools/candidate/source_closure_candidate_schema_v4.json"))
                  end
  CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    schema_sha256,
    candidate_schema_id,
  )
end

private def special_variable_grammar_serialize(
  source : String,
  result : AdamasV2::ParseResult,
  identity : CandidateSourceClosureTree::CaptureIdentity,
) : CandidateSourceClosureTree::SerializedMember
  member = CandidateSourceClosureTree::Member.new(
    0,
    "src/adamas_v2/frontend/special_variable_grammar_fixture.cr",
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  CandidateSourceClosureTree::MemberSerializer.new(identity, member, result.revision).serialize(result)
end

describe "special match variable grammar" do
  it "parses a match-variable write target and read from one method source" do
    source = "def copy_match\n  $~ = $~\nend\n"
    result = special_variable_grammar_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)

    target = tree.resolve(assignment.children.first)
    special_variable_grammar_assert_leaf(result, target, "$~")

    read = tree.resolve(assignment.children.last)
    special_variable_grammar_assert_leaf(result, read, "$~")
    target.ref.should_not eq(read.ref)
    target.span.start_byte.should be < read.span.start_byte
    special_variable_grammar_text(result, assignment.span).should eq("$~ = $~")
  end

  it "admits the two special spellings in root reads and method expressions without rebinding ordinary locals" do
    source = <<-CR
      $~
      $?
      def copy_match
        prior = $~
        $~ = $~
        consume(prior, $~)
        $~ == $?
      end
      def copy_status
        $? = $?
      end
    CR
    result = special_variable_grammar_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    variables = tree.nodes.select { |node| node.kind.to_s == "SpecialVariable" }.sort_by(&.span.start_byte)
    variables.map { |node| node.name.not_nil! }.should eq(["$~", "$?", "$~", "$~", "$~", "$~", "$~", "$?", "$?", "$?"])
    variables.each do |variable|
      special_variable_grammar_assert_leaf(result, variable, variable.name.not_nil!)
    end

    special_assignments = tree.nodes.select do |node|
      node.kind.assign? && node.children.size == 2 &&
        tree.resolve(node.children.first).kind.to_s == "SpecialVariable"
    end.sort_by(&.span.start_byte)
    special_assignments.map { |node| tree.resolve(node.children.first).name.not_nil! }.should eq(["$~", "$?"])

    consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.children.size.should eq(2)
    retained_local = tree.resolve(consume.children.first)
    retained_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    retained_local.name.should eq("prior")
    tree.resolve(consume.children.last).kind.to_s.should eq("SpecialVariable")
  end

  it "keeps a root local bound across either special-variable assignment" do
    ["$~", "$?"].each do |special_name|
      source = "prior = 1\n#{special_name} = prior\nconsume(prior, #{special_name})\n"
      result = special_variable_grammar_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      assignment = tree.nodes.find do |node|
        node.kind.assign? && node.children.size == 2 &&
          tree.resolve(node.children.first).kind.to_s == "SpecialVariable"
      end.not_nil!
      target = tree.resolve(assignment.children.first)
      special_variable_grammar_assert_leaf(result, target, special_name)
      rhs = tree.resolve(assignment.children.last)
      rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      rhs.name.should eq("prior")

      consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
      retained_local = tree.resolve(consume.children.first)
      retained_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      retained_local.name.should eq("prior")
      special_read = tree.resolve(consume.children.last)
      special_variable_grammar_assert_leaf(result, special_read, special_name)
      target.ref.should_not eq(special_read.ref)
    end
  end

  it "keeps numbered captures, ordinary globals, compound writes, and special-variable parameters outside the leaf grammar" do
    [
      {"numbered capture", "$1\n"},
      {"ordinary global", "$name\n"},
      {"compound special write", "$~ += 1\n"},
      {"special variable parameter", "def invalid($~)\nend\n"},
    ].each do |label, source|
      result = special_variable_grammar_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
    end
  end

  it "rejects forged special-variable spellings, metadata, roles, and borrowed occurrences" do
    source = "def copy_match\n  $~ = $~\nend\n"
    result = special_variable_grammar_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    read = tree.resolve(assignment.children.last)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "special-variable-wrong-spelling") do |node|
        node.ref == target.ref ? special_variable_grammar_copy(node, name: "$?") : node
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "special-variable-forged-metadata") do |node|
        node.ref == target.ref ? special_variable_grammar_copy(node, name_span: target.span) : node
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "special-variable-reused-occurrence") do |node|
        node.ref == target.ref ? special_variable_grammar_copy(node, span: read.span) : node
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "special-variable-relabeled-as-local") do |node|
        node.ref == target.ref ? special_variable_grammar_copy(node, kind: AdamasV2::SyntaxNodeKind::Var) : node
      end
    end

    string_source = "\"$~\"\n"
    string_result = special_variable_grammar_parse(string_source)
    string_result.status.should eq(AdamasV2::ParseStatus::Complete), string_result.issue.try(&.message)
    string_tree = string_result.tree.not_nil!
    string_literal = string_tree.nodes.find(&.kind.string_literal?).not_nil!
    forged_span = AdamasV2::SourceSpan.new(
      string_result.revision,
      string_literal.span.start_byte + 1,
      string_literal.span.start_byte + 3,
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(string_tree, "special-variable-from-string-content") do |node|
        if node.ref == string_literal.ref
          special_variable_grammar_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::SpecialVariable,
            span: forged_span,
            name: "$~",
            value: nil,
            children: [] of AdamasV2::NodeRef,
          )
        else
          node
        end
      end
    end
  end

  it "keeps the legacy token projection closed for the parser-owned spellings" do
    ["$~\n", "$?\n"].each do |source|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("special-variable-legacy-lexer", "mem://special-variable-legacy-lexer", "root"),
        source.to_slice,
      )
      AdamasV2::Lexer.new(revision).lex.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
    end
  end

  it "refuses the new leaf in scalar lowering" do
    source = "$~\n"
    result = special_variable_grammar_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    variable = tree.nodes.find { |node| node.kind.to_s == "SpecialVariable" }.not_nil!

    lowered = AdamasV2::ScalarLowerer.new(result.revision).lower(tree)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(variable.span)

    control_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("special-variable-native-control", "mem://special-variable-native-control", "root"),
      "1\n".to_slice,
    )
    control_tree = AdamasV2::Parser.new(control_revision).parse
    control_tree.status.should eq(AdamasV2::ParseStatus::Complete)
    AdamasV2::ScalarLowerer.new(control_revision).lower(control_tree.tree.not_nil!).success?.should be_true
  end

  it "rejects the complete SpecialVariable tree in both frozen V4 and V5 profiles" do
    source = "$~\n"
    result = special_variable_grammar_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    {
      {"v4", special_variable_grammar_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)},
      {"v5", special_variable_grammar_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }.each do |(version, identity)|
      serialized = special_variable_grammar_serialize(source, result, identity)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Rejected"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      projection = document["projection"].as_h
      projection["status"].as_s.should eq("Rejected"), version
      projection["issue"].as_h["message"].as_s.should contain("outside the selected candidate schema domain"), version
      document["tree"].should eq(JSON::Any.new(nil)), version

      control_source = "1\n"
      control_result = special_variable_grammar_parse(control_source)
      control_result.status.should eq(AdamasV2::ParseStatus::Complete), version
      control_serialized = special_variable_grammar_serialize(control_source, control_result, identity)
      control_serialized.parse_status.should eq("Complete"), version
      control_serialized.projection_status.should eq("Complete"), version
    end
  end
end
