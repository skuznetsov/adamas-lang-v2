require "../spec_helper"
require "json"
require "digest/sha256"

private def property_nominal_binding_rows : Array(JSON::Any)
  JSON.parse(File.read("spec/frontend/fixtures/property_nominal_member_binding_status_cases.json"))["cases"].as_a
end

private def property_nominal_binding_parse(source : String, name : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("property-nominal-binding", "mem://property-nominal/binding/#{name}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def property_nominal_binding_expected_status(name : String) : AdamasV2::ParseStatus
  case name
  when "Complete"
    AdamasV2::ParseStatus::Complete
  when "Unsupported"
    AdamasV2::ParseStatus::Unsupported
  when "Rejected"
    AdamasV2::ParseStatus::Rejected
  else
    raise "unexpected status in binding status fixture: #{name}"
  end
end

private def property_nominal_binding_candidate_kind(pin_kind : String) : AdamasV2::SyntaxNodeKind
  case pin_kind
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
  when "Path"
    AdamasV2::SyntaxNodeKind::Path
  else
    raise "unexpected binding pin argument kind: #{pin_kind}"
  end
end

private def property_nominal_binding_assert_pin_span(
  expected : JSON::Any,
  actual : AdamasV2::SourceSpan,
  tree : AdamasV2::SyntaxTree,
  label : String,
) : Nil
  range = expected.as_a
  actual.start_byte.should eq(range[0].as_i64), label
  actual.end_byte.should eq(range[1].as_i64), label
  String.new(tree.revision.bytes[actual.start_byte.to_i...actual.end_byte.to_i]).should_not be_empty, label
end

private def property_nominal_binding_assert_pin_node(
  expected : JSON::Any,
  actual : AdamasV2::SyntaxNode,
  tree : AdamasV2::SyntaxTree,
  label : String,
) : Nil
  pin_kind = expected["kind"].as_s
  actual.kind.should eq(property_nominal_binding_candidate_kind(pin_kind)), label
  property_nominal_binding_assert_pin_span(expected["span"], actual.span, tree, label)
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
    actual_children.size.should eq(expected_children.size), label
    expected_children.each_with_index do |expected_child, child_index|
      property_nominal_binding_assert_pin_node(
        expected_child,
        actual_children[child_index],
        tree,
        "#{label} child #{child_index}"
      )
    end
  end
end

private def property_nominal_binding_assert_complete(row : JSON::Any, tree : AdamasV2::SyntaxTree) : Nil
  name = row["name"].as_s
  expected_calls = row["pin_property_calls"].as_a
  calls = tree.nodes.select do |node|
    node.kind.call? && node.name == "property" && node.call_form.try(&.to_s) == "NominalProperty"
  end
  calls.size.should eq(expected_calls.size), name

  calls.each_with_index do |call, index|
    property_call = expected_calls[index]
    property_nominal_binding_assert_pin_span(property_call["span"], call.span, tree, "#{name} property call #{index}")
    call.name_span.should_not be_nil
    property_nominal_binding_assert_pin_span(property_call["name_span"], call.name_span.not_nil!, tree, "#{name} property name #{index}")
    expected_arguments = property_call["arguments"].as_a
    actual_arguments = call.children.map { |ref| tree.resolve(ref) }
    actual_arguments.size.should eq(expected_arguments.size), name

    expected_arguments.each_with_index do |expected, argument_index|
      actual = actual_arguments[argument_index]
      property_nominal_binding_assert_pin_node(expected, actual, tree, "#{name} argument #{argument_index}")
    end
  end
end

describe "property argument binding follows measured parser state" do
  property_nominal_binding_rows.each do |row|
    name = row["name"].as_s
    it "matches the reviewed binding status for #{name}" do
      source = row["source"].as_s
      Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), name
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("property-nominal-binding", "mem://property-nominal/binding/#{name}", "root"),
        source.to_slice
      )
      result = AdamasV2::Parser.new(revision).parse
      expected = property_nominal_binding_expected_status(row["candidate_status"].as_s)
      result.status.should eq(expected), "#{name}: #{result.issue.try(&.message)}"

      if expected.complete?
        property_nominal_binding_assert_complete(row, result.tree.not_nil!)
      else
        result.tree.should be_nil
        result.issue.should_not be_nil
      end
    end
  end
end
