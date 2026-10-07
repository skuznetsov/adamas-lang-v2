require "../spec_helper"
require "json"
require "digest/sha256"

private VISIBILITY_MULTILINE_SIGNATURE_FIXTURE_ROOT = File.join(__DIR__, "fixtures/visibility_multiline_signature")
private VISIBILITY_MULTILINE_SIGNATURE_MANIFEST     = File.join(VISIBILITY_MULTILINE_SIGNATURE_FIXTURE_ROOT, "cases.json")

private def visibility_multiline_signature_rows : Array(JSON::Any)
  JSON.parse(File.read(VISIBILITY_MULTILINE_SIGNATURE_MANIFEST))["cases"].as_a
end

private def visibility_multiline_signature_source(row : JSON::Any) : String
  source = File.read(File.join(VISIBILITY_MULTILINE_SIGNATURE_FIXTURE_ROOT, row["file"].as_s))
  source.bytesize.should eq(row["source_bytes"].as_i), row["id"].as_s
  Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), row["id"].as_s
  source
end

private def visibility_multiline_signature_parse(source : String, id : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-multiline-signature", "mem://visibility-multiline-signature/#{id}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def visibility_multiline_signature_nodes(
  tree : AdamasV2::SyntaxTree,
  kind : AdamasV2::SyntaxNodeKind,
) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind == kind }
end

describe "receiver-free visibility multiline signatures" do
  it "matches the status manifest for every source-bound case" do
    rows = visibility_multiline_signature_rows
    rows.size.should eq(19)

    rows.each do |row|
      id = row["id"].as_s
      source = visibility_multiline_signature_source(row)
      result = visibility_multiline_signature_parse(source, id)

      case row["expected_candidate_status"].as_s
      when "complete"
        result.status.should eq(AdamasV2::ParseStatus::Complete), "#{id}: #{result.issue.try(&.message)}"
        result.issue.should be_nil
        tree = result.tree.not_nil!
        tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef), id

        owner = tree.resolve(tree.root)
        body = tree.resolve(owner.children.last)
        body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), id
        methods = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef)
        methods.size.should eq(1), id
        method = methods.first
        method.name.should eq("build") if id.in?("multiline_generic_ordinary_private", "singleline_generic_ivar_private", "multiline_ivar_top_union_private", "multiline_generic_ivar_nested_union_private")
        method.name.should eq("initialize") if id.in?("mixed_direct_multiline_int_ivar_int", "mixed_private_multiline_int_ivar_int", "protected_unqualified_multiline_ivar_guard") || id.starts_with?("nominal_") || id == "scalar_emission_plan_initialize" || id == "project_nominal_snapshot_initialize"
        method.name.should eq("fetch") if id == "private_unqualified_multiline_default_guard"
        method.children.size.should eq(2), id
        signature = tree.resolve(method.children.first)
        signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature), id
        tree.resolve(method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody), id
        tree.resolve(method.children.first).children.each do |parameter_ref|
          tree.resolve(parameter_ref).span.validate_for!(result.revision)
        end

        wrappers = tree.nodes.select { |node| node.kind.visibility_modifier? && node.children == [method.ref] }
        if source.includes?("private def") || source.includes?("protected def")
          wrappers.size.should eq(1), id
          body.children.should contain(wrappers.first.ref)
          expected_visibility = source.includes?("private def") ? AdamasV2::DeclarationVisibility::Private : AdamasV2::DeclarationVisibility::Protected
          wrappers.first.visibility.should eq(expected_visibility), id
        else
          wrappers.should be_empty
          body.children.should contain(method.ref)
        end
      when "unsupported"
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{id}: #{result.issue.try(&.message)}"
        result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), id
        result.tree.should be_nil, id
        result.root.should be_nil, id
      else
        fail "unknown expected status for #{id}"
      end
    end
  end

  it "preserves source order and the existing typed parameter slot shapes" do
    {
      {"mixed_direct_multiline_int_ivar_int", [AdamasV2::SyntaxNodeKind::MethodParameter, AdamasV2::SyntaxNodeKind::InstanceVariableParameter]},
      {"mixed_private_multiline_int_ivar_int", [AdamasV2::SyntaxNodeKind::MethodParameter, AdamasV2::SyntaxNodeKind::InstanceVariableParameter]},
      {"protected_unqualified_multiline_ivar_guard", [AdamasV2::SyntaxNodeKind::InstanceVariableParameter, AdamasV2::SyntaxNodeKind::InstanceVariableParameter]},
    }.each do |id, expected_kinds|
      row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == id }.not_nil!
      parsed = visibility_multiline_signature_parse(visibility_multiline_signature_source(row), id)
      tree = parsed.tree.not_nil!
      method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).first
      signature = tree.resolve(method.children.first)
      signature.children.map { |ref| tree.resolve(ref).kind }.should eq(expected_kinds), id
    end

    {
      {"multiline_generic_ordinary_private", AdamasV2::SyntaxNodeKind::MethodParameter},
      {"singleline_generic_ivar_private", AdamasV2::SyntaxNodeKind::InstanceVariableParameter},
    }.each do |id, parameter_kind|
      row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == id }.not_nil!
      parsed = visibility_multiline_signature_parse(visibility_multiline_signature_source(row), id)
      tree = parsed.tree.not_nil!
      parameter = visibility_multiline_signature_nodes(tree, parameter_kind).first
      tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType), id
    end

    row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == "multiline_ivar_top_union_private" }.not_nil!
    parsed = visibility_multiline_signature_parse(visibility_multiline_signature_source(row), "multiline_ivar_top_union_private")
    union_parameter = visibility_multiline_signature_nodes(parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::InstanceVariableParameter).first
    parsed.tree.not_nil!.resolve(union_parameter.children.first).kind.to_s.should eq("UnionType")

    row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == "private_unqualified_multiline_default_guard" }.not_nil!
    parsed = visibility_multiline_signature_parse(visibility_multiline_signature_source(row), "private_unqualified_multiline_default_guard")
    tree = parsed.tree.not_nil!
    second_parameter = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodParameter).find { |node| node.name == "second" }.not_nil!
    second_parameter.children.size.should eq(2)
    tree.resolve(second_parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end

  it "keeps generic results, self parameters, unsupported layouts, and nested ivar unions refused" do
    {
      "generic_result_private",
      "self_parameter_private",
      "untyped_multiline_private",
      "default_rhs_linebreak_private",
      "generic_ivar_default_private",
      "multiline_generic_ivar_nested_union_private",
      "root_visibility_wrapper",
    }.each do |id|
      row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == id }.not_nil!
      result = visibility_multiline_signature_parse(visibility_multiline_signature_source(row), id)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{id}: #{result.issue.try(&.message)}"
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), id
      result.tree.should be_nil, id
    end
  end
end
