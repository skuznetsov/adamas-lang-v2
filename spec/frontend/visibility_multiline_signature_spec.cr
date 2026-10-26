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

private def visibility_multiline_signature_span_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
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

        if id == "root_visibility_wrapper"
          wrapper = tree.resolve(tree.root)
          wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier), id
          wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private), id
          wrapper.children.size.should eq(1), id
          wrapper.span.validate_for!(result.revision)
          source.byte_slice(
            wrapper.span.start_byte.to_i32,
            (wrapper.span.end_byte - wrapper.span.start_byte).to_i32
          ).should eq(source.rstrip), id

          method = tree.resolve(wrapper.children.first)
          method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef), id
          method.name.should eq("build"), id
          method.name_span.should_not be_nil
          name_span = method.name_span.not_nil!
          name_span.validate_for!(result.revision)
          source.byte_slice(
            name_span.start_byte.to_i32,
            (name_span.end_byte - name_span.start_byte).to_i32
          ).should eq("build"), id
          method.children.size.should eq(2), id
          signature = tree.resolve(method.children.first)
          signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature), id
          signature.children.size.should eq(2), id
          tree.resolve(signature.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter), id
          tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path), id
          body = tree.resolve(method.children.last)
          body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody), id
          body.children.size.should eq(1), id
          value = tree.resolve(body.children.first)
          value.kind.should eq(AdamasV2::SyntaxNodeKind::Var), id
          value.name.should eq("value"), id
          next
        end

        tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef), id

        owner = tree.resolve(tree.root)
        body = tree.resolve(owner.children.last)
        body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), id
        methods = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef)
        methods.size.should eq(1), id
        method = methods.first
        method.name.should eq("build") if id.in?("multiline_generic_ordinary_private", "singleline_generic_ivar_private", "multiline_ivar_top_union_private", "multiline_generic_ivar_nested_union_private", "generic_result_private", "generic_ivar_default_private", "self_parameter_private")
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

    self_row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == "self_parameter_private" }.not_nil!
    self_source = visibility_multiline_signature_source(self_row)
    self_result = visibility_multiline_signature_parse(self_source, "self_parameter_private")
    self_tree = self_result.tree.not_nil!
    self_parameter = visibility_multiline_signature_nodes(self_tree, AdamasV2::SyntaxNodeKind::MethodParameter).first
    self_type = self_tree.resolve(self_parameter.children.first)
    self_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    self_type.span.validate_for!(self_result.revision)
    visibility_multiline_signature_span_text(self_source, self_type.span).should eq("self")
    self_tree.nodes.any? { |node| node.kind.visibility_modifier? && node.visibility == AdamasV2::DeclarationVisibility::Private }.should be_true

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

  it "publishes source-owned nested ivar unions, generic defaults, and generic method results" do
    nested_id = "multiline_generic_ivar_nested_union_private"
    nested_row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == nested_id }.not_nil!
    nested_source = visibility_multiline_signature_source(nested_row)
    nested_result = visibility_multiline_signature_parse(nested_source, nested_id)
    nested_tree = nested_result.tree.not_nil!
    ivar_parameter = visibility_multiline_signature_nodes(nested_tree, AdamasV2::SyntaxNodeKind::InstanceVariableParameter).first
    nested_type = nested_tree.resolve(ivar_parameter.children.first)
    nested_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nested_type.span.validate_for!(nested_result.revision)
    nested_source.byte_slice(
      nested_type.span.start_byte.to_i32,
      (nested_type.span.end_byte - nested_type.span.start_byte).to_i32
    ).should eq("Array(Int32 | String)")
    nested_tree.resolve(nested_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    union = nested_tree.resolve(nested_type.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union.span.validate_for!(nested_result.revision)
    nested_source.byte_slice(
      union.span.start_byte.to_i32,
      (union.span.end_byte - union.span.start_byte).to_i32
    ).should eq("Int32 | String")
    union.children.each do |arm_ref|
      arm = nested_tree.resolve(arm_ref)
      arm.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      arm.span.validate_for!(nested_result.revision)
    end

    default_id = "generic_ivar_default_private"
    default_row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == default_id }.not_nil!
    default_source = visibility_multiline_signature_source(default_row)
    default_result = visibility_multiline_signature_parse(default_source, default_id)
    default_tree = default_result.tree.not_nil!
    ivar_parameter = visibility_multiline_signature_nodes(default_tree, AdamasV2::SyntaxNodeKind::InstanceVariableParameter).first
    ivar_parameter.children.size.should eq(2)
    restriction = default_tree.resolve(ivar_parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    restriction.span.validate_for!(default_result.revision)
    default_source.byte_slice(
      restriction.span.start_byte.to_i32,
      (restriction.span.end_byte - restriction.span.start_byte).to_i32
    ).should eq("Array(Int32)")
    restriction.children.each do |child_ref|
      child = default_tree.resolve(child_ref)
      child.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      child.span.validate_for!(default_result.revision)
    end
    parameter_default = default_tree.resolve(ivar_parameter.children.last)
    parameter_default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    parameter_default.span.validate_for!(default_result.revision)
    default_source.byte_slice(
      parameter_default.span.start_byte.to_i32,
      (parameter_default.span.end_byte - parameter_default.span.start_byte).to_i32
    ).should eq("= [] of Int32")
    parameter_default.children.size.should eq(1)
    default_literal = default_tree.resolve(parameter_default.children.first)
    default_literal.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    default_literal.span.validate_for!(default_result.revision)
    default_source.byte_slice(
      default_literal.span.start_byte.to_i32,
      (default_literal.span.end_byte - default_literal.span.start_byte).to_i32
    ).should eq("[] of Int32")

    result_id = "generic_result_private"
    result_row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == result_id }.not_nil!
    result_source = visibility_multiline_signature_source(result_row)
    result = visibility_multiline_signature_parse(result_source, result_id)
    tree = result.tree.not_nil!
    method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).first
    signature = tree.resolve(method.children.first)
    generic_result = tree.resolve(signature.children.last)
    generic_result.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_result.span.validate_for!(result.revision)
    result_source.byte_slice(
      generic_result.span.start_byte.to_i32,
      (generic_result.span.end_byte - generic_result.span.start_byte).to_i32
    ).should eq("Array(Int32)")
    generic_result.children.each do |child_ref|
      child = tree.resolve(child_ref)
      child.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      child.span.validate_for!(result.revision)
    end
  end

  it "keeps untyped layouts and root self-receiver wrappers refused" do
    {
      "untyped_multiline_private",
      "default_rhs_linebreak_private",
    }.each do |id|
      row = visibility_multiline_signature_rows.find { |item| item["id"].as_s == id }.not_nil!
      result = visibility_multiline_signature_parse(visibility_multiline_signature_source(row), id)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{id}: #{result.issue.try(&.message)}"
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), id
      result.tree.should be_nil, id
    end
  end

  it "parses a nullable tuple method result with a nil body" do
    source = "class Host\n  private def token_at(offset : Int32) : {ParseToken, Int32}?\n    nil\n  end\nend\n"
    result = visibility_multiline_signature_parse(source, "tuple-nullable-result-minimal")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try { |issue| "#{issue.code} #{issue.range.inspect}: #{issue.message}" }
    tree = result.tree.not_nil!
    method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).first
    signature = tree.resolve(method.children.first)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tuple = tree.resolve(result_type.children.first)
    tuple.kind.should eq(AdamasV2::SyntaxNodeKind::TupleType)
  end

  it "keeps the nonnullable tuple method result control parseable" do
    source = "class Host\n  private def token_at(offset : Int32) : {ParseToken, Int32}\n    nil\n  end\nend\n"
    result = visibility_multiline_signature_parse(source, "tuple-result-minimal")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).first
    signature = tree.resolve(method.children.first)
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::TupleType)
  end

  it "keeps the generic nullable method result control parseable" do
    source = "class Host\n  private def token_at(offset : Int32) : Array(ParseToken)?\n    nil\n  end\nend\n"
    result = visibility_multiline_signature_parse(source, "generic-nullable-result-control")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).first
    signature = tree.resolve(method.children.first)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(result_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "parses the exact private visibility helper body with a nullable tuple result" do
    source = "class Host\n  private def next_visibility_header_token(offset : Int32) : {ParseToken, Int32}?\n    loop do\n      item = @session.raw_item_at(offset)\n      return nil unless item\n\n      if trivia = item.as?(ParseTrivia)\n        return nil if trivia.kind.newline?\n        offset += 1\n      elsif token = item.as?(ParseToken)\n        return {token, offset + 1}\n      else\n        return nil\n      end\n    end\n  end\nend\n"
    result = visibility_multiline_signature_parse(source, "exact-next-visibility-header-token")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try { |issue| "#{issue.code} #{issue.range.inspect}: #{issue.message}" }
    tree = result.tree.not_nil!
    method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).first
    signature = tree.resolve(method.children.first)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(result_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::TupleType)
  end

  it "composes nullable tuple formals and nested generic results with horizontal suffix gaps" do
    source = "class Host\n  private def aggregate(pair : {Int32, String} ?) : Array({Int32, String} ?)\n    nil\n  end\nend\n"
    result = visibility_multiline_signature_parse(source, "tuple-nullable-formal-nested-generic-result")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try { |issue| "#{issue.code} #{issue.range.inspect}: #{issue.message}" }
    tree = result.tree.not_nil!
    method = visibility_multiline_signature_nodes(tree, AdamasV2::SyntaxNodeKind::MethodDef).find { |node| node.name == "aggregate" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.children.size.should eq(2)

    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter_type = tree.resolve(parameter.children.first)
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    visibility_multiline_signature_span_text(source, parameter_type.span).should eq("{Int32, String} ?")
    parameter_tuple = tree.resolve(parameter_type.children.first)
    parameter_tuple.kind.should eq(AdamasV2::SyntaxNodeKind::TupleType)
    visibility_multiline_signature_span_text(source, parameter_tuple.span).should eq("{Int32, String}")

    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    result_type.children.size.should eq(2)
    array_path = tree.resolve(result_type.children.first)
    array_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(array_path.children.first).name.should eq("Array")
    nested_nilable = tree.resolve(result_type.children.last)
    nested_nilable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    visibility_multiline_signature_span_text(source, nested_nilable.span).should eq("{Int32, String} ?")
    tree.resolve(nested_nilable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::TupleType)
  end
end
