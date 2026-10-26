require "../spec_helper"
require "json"
require "digest/sha256"

private def property_nominal_main_rows : Array(JSON::Any)
  JSON.parse(File.read("spec/frontend/fixtures/property_nominal_member_status_cases.json"))["cases"].as_a
end

private def property_nominal_parse(source : String, name : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("property-nominal-member", "mem://property-nominal/#{name}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def property_nominal_expected_status(name : String) : AdamasV2::ParseStatus
  case name
  when "Complete"
    AdamasV2::ParseStatus::Complete
  when "Unsupported"
    AdamasV2::ParseStatus::Unsupported
  when "Rejected"
    AdamasV2::ParseStatus::Rejected
  else
    raise "unexpected status in property status fixture: #{name}"
  end
end

private def property_nominal_source_slice(
  tree : AdamasV2::SyntaxTree,
  span : AdamasV2::SourceSpan,
) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def property_nominal_assert_pin_span(
  expected : JSON::Any,
  actual : AdamasV2::SourceSpan,
  tree : AdamasV2::SyntaxTree,
  label : String,
) : Nil
  range = expected.as_a
  actual.start_byte.should eq(range[0].as_i64), label
  actual.end_byte.should eq(range[1].as_i64), label
  property_nominal_source_slice(tree, actual).should_not be_empty, label
end

private def property_nominal_candidate_kind(pin_kind : String) : AdamasV2::SyntaxNodeKind
  case pin_kind
  when "Generic"
    AdamasV2::SyntaxNodeKind::GenericType
  when "Union"
    AdamasV2::SyntaxNodeKind::NilableType
  when "Path"
    AdamasV2::SyntaxNodeKind::Path
  when "Call"
    AdamasV2::SyntaxNodeKind::Call
  when "Var"
    AdamasV2::SyntaxNodeKind::Var
  when "Assign"
    AdamasV2::SyntaxNodeKind::Assign
  when "TypeDeclaration"
    AdamasV2::SyntaxNodeKind::TypeDeclaration
  when "BoolLiteral"
    AdamasV2::SyntaxNodeKind::BoolLiteral
  when "NumberLiteral"
    AdamasV2::SyntaxNodeKind::NumberLiteral
  when "NilLiteral"
    AdamasV2::SyntaxNodeKind::NilLiteral
  else
    raise "unexpected pin argument kind: #{pin_kind}"
  end
end

private def property_nominal_parent_indices(tree : AdamasV2::SyntaxTree) : Array(Int32)
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |parent, parent_index|
    parent.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
  end
  parents
end

private def property_nominal_assert_pin_node(
  expected : JSON::Any,
  actual : AdamasV2::SyntaxNode,
  tree : AdamasV2::SyntaxTree,
  label : String,
) : Nil
  pin_kind = expected["kind"].as_s
  actual.kind.should eq(property_nominal_candidate_kind(pin_kind)), label
  property_nominal_assert_pin_span(expected["span"], actual.span, tree, label)
  if expected.as_h.has_key?("name")
    actual.name.should eq(expected["name"].as_s), label
  end
  if expected.as_h.has_key?("global")
    actual.path_is_absolute.should eq(expected["global"].as_bool), label
  end
  if expected.as_h.has_key?("value")
    actual.value.should eq(expected["value"].raw.to_s), label
  end

  if expected.as_h.has_key?("children")
    expected_children = expected["children"].as_a
    actual_children = actual.children.map { |ref| tree.resolve(ref) }
    if pin_kind == "Union"
      # Crystal represents `T?` as a two-Path Union; this parser exposes the
      # same source construct as NilableType(T), with one semantic child.
      expected_children.size.should eq(2), label
      expected_children[1]["kind"].as_s.should eq("Path"), label
      expected_children[1]["global"].as_bool.should be_true, label
      expected_children[1]["span"].should eq(expected_children[0]["span"]), label
      actual_children.size.should eq(1), label
      property_nominal_assert_pin_node(
        expected_children[0],
        actual_children[0],
        tree,
        "#{label} nullable type"
      )
    else
      actual_children.size.should eq(expected_children.size), label
      expected_children.each_with_index do |expected_child, child_index|
        property_nominal_assert_pin_node(
          expected_child,
          actual_children[child_index],
          tree,
          "#{label} child #{child_index}"
        )
      end
    end
  end
end

private def property_nominal_assert_owner(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  parents : Array(Int32),
  row_name : String,
) : Nil
  member_index = parents[call.ref.index.to_i32]
  member_index.should be >= 0
  member = tree.nodes[member_index]

  if member.kind.visibility_modifier?
    member.children.should eq([call.ref])
    expected_visibility = row_name == "private_property" ? "Private" : "Protected"
    member.visibility.try(&.to_s).should eq(expected_visibility)
    member_index = parents[member_index]
    member_index.should be >= 0
    member = tree.nodes[member_index]
  end

  member.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  nominal_index = parents[member.ref.index.to_i32]
  nominal_index.should be >= 0
  nominal = tree.nodes[nominal_index]
  nominal.kind.in?(AdamasV2::SyntaxNodeKind::ClassDef, AdamasV2::SyntaxNodeKind::ModuleDef).should be_true
  nominal.children.last.should eq(member.ref)
end

private def property_nominal_assert_target_shape(row : JSON::Any, tree : AdamasV2::SyntaxTree) : Nil
  name = row["name"].as_s
  calls = tree.nodes.select do |node|
    node.kind.call? && node.name == "property" && node.call_form.try(&.to_s) == "NominalProperty"
  end
  expected_calls = row["pin_property_calls"].as_a
  calls.size.should eq(expected_calls.size), name
  parents = property_nominal_parent_indices(tree)

  calls.each_with_index do |call, index|
    expected = expected_calls[index]
    call.name.should eq("property")
    call.name_span.should_not be_nil
    property_nominal_assert_pin_span(expected["span"], call.span, tree, "#{name} property call")
    property_nominal_assert_pin_span(expected["name_span"], call.name_span.not_nil!, tree, "#{name} property name")
    property_nominal_source_slice(tree, call.name_span.not_nil!).should eq("property")
    property_nominal_assert_owner(tree, call, parents, name)

    expected_arguments = expected["arguments"].as_a
    actual_arguments = call.children.map { |ref| tree.resolve(ref) }
    actual_arguments.size.should eq(expected_arguments.size), name
    expected_arguments.each_with_index do |argument, argument_index|
      actual = actual_arguments[argument_index]
      property_nominal_assert_pin_node(argument, actual, tree, "#{name} argument #{argument_index}")
    end
  end

  if name == "struct_typed_property"
    tree.resolve(tree.root).is_struct.should be_true
  end
end

private def property_nominal_assert_ordinary_call(row : JSON::Any, tree : AdamasV2::SyntaxTree) : Nil
  name = row["name"].as_s
  calls = tree.nodes.select { |node| node.kind.call? && node.name == "property" }
  calls.size.should eq(1), name
  call = calls.first
  expected_call = row["pin_property_calls"].as_a.first
  property_nominal_assert_pin_span(expected_call["span"], call.span, tree, "#{name} ordinary call")
  call.name_span.should_not be_nil, name
  property_nominal_assert_pin_span(expected_call["name_span"], call.name_span.not_nil!, tree, "#{name} ordinary name")
  expected_form = case name
                  when "method_property_parentheses"
                    "ParenthesizedDirect"
                  when "method_property_without_arguments"
                    "Implicit"
                  when "parenthesized_property_call"
                    "ParenthesizedDirect"
                  when "missing_property_argument"
                    "Implicit"
                  when "receiver_property_call"
                    "ReceiverCommandArguments"
                  else
                    "ImplicitArguments"
                  end
  call.call_form.try(&.to_s).should eq(expected_form), name

  expected_arguments = expected_call["arguments"].as_a
  actual_arguments = call.children.map { |ref| tree.resolve(ref) }
  actual_arguments.size.should eq(expected_arguments.size), name
  expected_arguments.each_with_index do |argument, index|
    property_nominal_assert_pin_node(argument, actual_arguments[index], tree, "#{name} argument #{index}")
  end

  if name.in?("parenthesized_property_call", "missing_property_argument")
    property_nominal_assert_owner(tree, call, property_nominal_parent_indices(tree), name)
  end
end

private def property_nominal_assert_predicate_command(tree : AdamasV2::SyntaxTree) : Nil
  calls = tree.nodes.select { |node| node.kind.call? && node.name == "property?" }
  calls.size.should eq(1)
  call = calls.first
  call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
  call.children.size.should eq(1)
  call.span.validate_for!(tree.revision)
  call.name_span.should_not be_nil
  call.name_span.not_nil!.validate_for!(tree.revision)
  property_nominal_source_slice(tree, call.span).should eq("property? active")
  property_nominal_source_slice(tree, call.name_span.not_nil!).should eq("property?")

  argument = tree.resolve(call.children.first)
  argument.kind.call?.should be_true
  argument.call_form.should eq(AdamasV2::CallForm::Implicit)
  argument.name.should eq("active")
  argument.span.validate_for!(tree.revision)
  property_nominal_source_slice(tree, argument.span).should eq("active")
  property_nominal_assert_owner(tree, call, property_nominal_parent_indices(tree), "property_predicate_macro")
end

private def property_nominal_assert_method_body_local_binding(
  row : JSON::Any,
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
) : Nil
  name = row["name"].as_s
  expected_call = row["pin_property_calls"].as_a.first
  calls = tree.nodes.select { |node| node.kind.call? && node.name == "property" }
  calls.size.should eq(1), name
  call = calls.first
  property_nominal_assert_pin_span(expected_call["span"], call.span, tree, "#{name} property call")
  property_nominal_assert_pin_span(expected_call["name_span"], call.name_span.not_nil!, tree, "#{name} property name")
  property_nominal_source_slice(tree, call.name_span.not_nil!).should eq("property"), name
  call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments), name
  call.children.size.should eq(1), name
  property_nominal_assert_pin_node(expected_call["arguments"].as_a.first, tree.resolve(call.children.first), tree, name)

  method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
  body = tree.resolve(method.children.last)
  (body.span.start_byte <= call.span.start_byte).should be_true, name
  (call.span.end_byte <= body.span.end_byte).should be_true, name
  body_local = tree.nodes.find do |node|
    node.kind.var? && node.name == "enabled" && node.span.start_byte > call.span.end_byte &&
      node.span.end_byte <= body.span.end_byte
  end.not_nil!
  property_nominal_source_slice(tree, body_local.span).should eq("enabled"), name
  body_local.span.validate_for!(result.revision)
end

describe "property as a direct nominal member" do
  property_nominal_main_rows.each do |row|
    name = row["name"].as_s
    it "matches the current scoped status for #{name}" do
      source = row["source"].as_s
      Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), name
      result = property_nominal_parse(source, name)
      expected = if name == "default_local_binding" || name == "property_predicate_macro"
                   AdamasV2::ParseStatus::Complete
                 else
                   property_nominal_expected_status(row["candidate_status"].as_s)
                 end
      result.status.should eq(expected), "#{name}: #{result.issue.try(&.message)}"

      if expected.complete?
        tree = result.tree.not_nil!
        if name == "default_local_binding"
          property_nominal_assert_method_body_local_binding(row, result, tree)
        elsif name == "property_predicate_macro"
          property_nominal_assert_predicate_command(tree)
        elsif row["classification"].as_s == "ordinary-call-preservation"
          property_nominal_assert_ordinary_call(row, tree)
        else
          property_nominal_assert_target_shape(row, tree)
        end
      else
        result.tree.should be_nil
        result.issue.should_not be_nil
      end
    end
  end
end
