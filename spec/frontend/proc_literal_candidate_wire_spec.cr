require "../spec_helper"
require "digest/sha256"
require "json"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"

private def proc_literal_wire_assert_span(
  wire : JSON::Any,
  span : AdamasV2::SourceSpan,
) : Nil
  fields = wire.as_h
  fields.keys.sort.should eq(["end_byte", "revision_ref", "start_byte"])
  fields["revision_ref"].as_s.should eq("r0")
  fields["start_byte"].as_i64.should eq(span.start_byte)
  fields["end_byte"].as_i64.should eq(span.end_byte)
end

private def proc_literal_wire_assert_optional_span(
  wire : JSON::Any,
  span : AdamasV2::SourceSpan?,
) : Nil
  if expected = span
    proc_literal_wire_assert_span(wire, expected)
  else
    wire.as_nil.should be_nil
  end
end

private def proc_literal_wire_assert_optional_string(wire : JSON::Any, value : String?) : Nil
  if expected = value
    wire.as_s.should eq(expected)
  else
    wire.as_nil.should be_nil
  end
end

private def proc_literal_wire_span_text(
  source : String,
  span : AdamasV2::SourceSpan,
) : String
  String.new(source.to_slice[span.start_byte.to_i...span.end_byte.to_i])
end

describe "Proc literal v4 candidate serializer" do
  it "serializes the source-owned fixture and publishes one exact wire artifact" do
    source_path = "spec/frontend/fixtures/parser_source_span_full_file/proc_literal_probe.cr"
    member_path = "src/adamas_v2/frontend/proc_literal_wire_fixture.cr"
    source = File.read(source_path)
    source_sha256 = Digest::SHA256.hexdigest(source)
    schema_path = "tools/candidate/source_closure_candidate_schema_v4.json"
    schema_sha256 = Digest::SHA256.hexdigest(File.read(schema_path))

    manifest_sha256 = "a" * 64
    closure_sha256 = "b" * 64
    head = "c" * 40
    pin_commit = "d" * 40
    pin_tree = "e" * 40
    pin_version = "1.21.1"
    source_uri = "source-closure://#{manifest_sha256}/#{member_path}"
    resolution_root = "closure:#{closure_sha256}"

    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("adamas-v2-source-closure", source_uri, resolution_root),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    identity = CandidateSourceClosureTree::CaptureIdentity.new(
      manifest_sha256, closure_sha256, head, pin_version, pin_commit, pin_tree, schema_sha256
    )
    member = CandidateSourceClosureTree::Member.new(
      0, member_path, source.bytesize.to_i32, source_sha256
    )
    serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
    serialized.parse_status.should eq("Complete")
    serialized.projection_status.should eq("Complete")

    document = JSON.parse(String.new(serialized.bytes)).as_h
    document.keys.sort.should eq(["candidate", "capture", "member", "parse", "projection", "schema", "source_unit", "tree"])
    document["schema"].as_s.should eq("adamas-v2-candidate-syntax-graph/v4")
    document["candidate"].as_s.should eq("AdamasV2")

    capture = document["capture"].as_h
    capture.keys.sort.should eq(["closure_sha256", "head", "manifest_sha256", "pin", "schema_sha256"])
    capture["manifest_sha256"].as_s.should eq(manifest_sha256)
    capture["closure_sha256"].as_s.should eq(closure_sha256)
    capture["head"].as_s.should eq(head)
    capture["schema_sha256"].as_s.should eq(schema_sha256)
    pin = capture["pin"].as_h
    pin.keys.sort.should eq(["commit", "tree", "version"])
    pin["version"].as_s.should eq(pin_version)
    pin["commit"].as_s.should eq(pin_commit)
    pin["tree"].as_s.should eq(pin_tree)

    member_wire = document["member"].as_h
    member_wire.keys.sort.should eq(["bytes", "order", "path", "sha256"])
    member_wire["order"].as_i64.should eq(0_i64)
    member_wire["path"].as_s.should eq(member_path)
    member_wire["bytes"].as_i64.should eq(source.bytesize.to_i64)
    member_wire["sha256"].as_s.should eq(source_sha256)

    source_unit = document["source_unit"].as_h
    source_unit.keys.sort.should eq(["resolution_root_id", "uri", "workspace_id"])
    source_unit["workspace_id"].as_s.should eq("adamas-v2-source-closure")
    source_unit["uri"].as_s.should eq(source_uri)
    source_unit["resolution_root_id"].as_s.should eq(resolution_root)

    parse = document["parse"].as_h
    parse.keys.sort.should eq(["issue", "status"])
    parse["status"].as_s.should eq("Complete")
    parse["issue"].as_nil.should be_nil
    projection = document["projection"].as_h
    projection.keys.sort.should eq(["issue", "status"])
    projection["status"].as_s.should eq("Complete")
    projection["issue"].as_nil.should be_nil

    wire_tree = document["tree"].as_h
    wire_tree.keys.sort.should eq(["allocated_node_count", "arena_ref", "nodes", "revision_ref", "root"])
    wire_tree["revision_ref"].as_s.should eq("r0")
    wire_tree["arena_ref"].as_s.should eq("a0")
    wire_tree["allocated_node_count"].as_i64.should eq(tree.node_count)
    root_ref = wire_tree["root"].as_h
    root_ref.keys.sort.should eq(["arena_ref", "slot"])
    root_ref["arena_ref"].as_s.should eq("a0")
    root_ref["slot"].as_i64.should eq(tree.root.index)

    wire_nodes = wire_tree["nodes"].as_a
    wire_nodes.size.should eq(tree.nodes.size)
    expected_node_keys = [
      "block_parameters", "call_form", "children", "end_span", "header_span", "integer_literal",
      "is_abstract", "is_struct", "kind", "name", "name_span", "path_is_absolute", "ref",
      "span", "value", "visibility",
    ].sort
    tree.nodes.each_with_index do |node, slot|
      wire = wire_nodes[slot].as_h
      wire.keys.sort.should eq(expected_node_keys)
      ref = wire["ref"].as_h
      ref.keys.sort.should eq(["arena_ref", "slot"])
      ref["arena_ref"].as_s.should eq("a0")
      ref["slot"].as_i64.should eq(slot.to_i64)
      wire["kind"].as_s.should eq(node.kind.to_s)
      proc_literal_wire_assert_span(wire["span"], node.span)
      proc_literal_wire_assert_optional_string(wire["name"], node.name)
      proc_literal_wire_assert_optional_string(wire["value"], node.value)
      proc_literal_wire_assert_optional_string(wire["call_form"], node.call_form.try(&.to_s))
      proc_literal_wire_assert_optional_span(wire["name_span"], node.name_span)
      wire["path_is_absolute"].as_bool.should eq(node.path_is_absolute)
      wire["is_struct"].as_bool.should eq(node.is_struct)
      wire["is_abstract"].as_bool.should eq(node.is_abstract)
      proc_literal_wire_assert_optional_string(wire["visibility"], node.visibility.try(&.to_s))
      proc_literal_wire_assert_optional_span(wire["end_span"], node.end_span)
      proc_literal_wire_assert_optional_span(wire["header_span"], node.header_span)

      if literal = node.integer_literal
        literal_wire = wire["integer_literal"].as_h
        literal_wire.keys.sort.should eq(["kind", "raw_spelling", "value"])
        literal_wire["kind"].as_s.should eq(literal.kind.to_s)
        literal_wire["raw_spelling"].as_s.should eq(literal.raw_spelling)
        encoded_value = literal_wire["value"].as_h
        case value = literal.value
        when Int64
          encoded_value.keys.sort.should eq(["decimal", "type"])
          encoded_value["type"].as_s.should eq("Int64")
          encoded_value["decimal"].as_s.should eq(value.to_s)
        when UInt64
          encoded_value.keys.sort.should eq(["decimal", "type"])
          encoded_value["type"].as_s.should eq("UInt64")
          encoded_value["decimal"].as_s.should eq(value.to_s)
        end
      else
        wire["integer_literal"].as_nil.should be_nil
      end

      child_refs = wire["children"].as_a
      child_refs.size.should eq(node.children.size)
      node.children.each_with_index do |child, child_index|
        child_wire = child_refs[child_index].as_h
        child_wire.keys.sort.should eq(["arena_ref", "slot"])
        child_wire["arena_ref"].as_s.should eq("a0")
        child_wire["slot"].as_i64.should eq(child.index)
      end

      block_parameters = wire["block_parameters"].as_a
      block_parameters.size.should eq(node.block_parameters.size)
      node.block_parameters.each_with_index do |parameter, parameter_index|
        parameter_wire = block_parameters[parameter_index].as_h
        parameter_wire.keys.sort.should eq(["name", "name_span"])
        parameter_wire["name"].as_s.should eq(parameter.name)
        proc_literal_wire_assert_span(parameter_wire["name_span"], parameter.name_span)
      end
    end

    proc_nodes = tree.nodes.select { |node| node.kind.to_s == "ProcLiteral" }.sort_by(&.span.start_byte)
    proc_nodes.size.should eq(3)
    wire_nodes.count { |wire| wire.as_h["kind"].as_s == "ProcLiteral" }.should eq(3)
    wire_nodes.count { |wire| wire.as_h["kind"].as_s == "ProcLiteralArrow" }.should eq(3)
    wire_nodes.count { |wire| wire.as_h["kind"].as_s == "ProcLiteralParameter" }.should eq(6)
    wire_nodes.count { |wire| wire.as_h["kind"].as_s == "ProcLiteralBody" }.should eq(3)

    expected_literals = [
      {"->(value : Int32) { value }", ["value"], "value", "{ value }"},
      {"->(context : StatementContext, grant : IndexWriteStatementGrant?) { parse_atom_with_postfix(context, grant) }", ["context", "grant"], "parse_atom_with_postfix", "{ parse_atom_with_postfix(context, grant) }"},
      {"->(receiver : NodeRef, context : StatementContext, grant : IndexWriteStatementGrant?) { parse_receiver_postfix(receiver, context, grant) }", ["receiver", "context", "grant"], "parse_receiver_postfix", "{ parse_receiver_postfix(receiver, context, grant) }"},
    ]

    proc_nodes.each_with_index do |literal, literal_index|
      literal_text, expected_names, expected_body_name, expected_body_text = expected_literals[literal_index]
      proc_literal_wire_span_text(source, literal.span).should eq(literal_text)
      wire_literal = wire_nodes[literal.ref.index.to_i].as_h
      literal_refs = wire_literal["children"].as_a
      literal_children = literal.children.map { |ref| tree.resolve(ref) }
      literal_refs.map { |ref| ref.as_h["slot"].as_i64 }.should eq(literal_children.map(&.ref.index))
      literal_children.first.kind.to_s.should eq("ProcLiteralArrow")
      proc_literal_wire_span_text(source, literal_children.first.span).should eq("->")
      literal_children.last.kind.to_s.should eq("ProcLiteralBody")
      body = literal_children.last
      proc_literal_wire_span_text(source, body.span).should eq(expected_body_text)

      parameters = literal_children[1...-1]
      parameters.map(&.kind.to_s).should eq(Array(String).new(expected_names.size, "ProcLiteralParameter"))
      parameters.map { |parameter| parameter.name.not_nil! }.should eq(expected_names)
      parameters.each do |parameter|
        name_span = parameter.name_span.not_nil!
        proc_literal_wire_span_text(source, name_span).should eq(parameter.name.not_nil!)
        parameter.children.size.should eq(1)
        type_node = tree.resolve(parameter.children.first)
        type_text = proc_literal_wire_span_text(source, type_node.span)
        if type_node.kind.nilable_type?
          type_text.ends_with?('?').should be_true
          type_node.children.size.should eq(1)
          tree.resolve(type_node.children.first).kind.path?.should be_true
        else
          type_node.kind.path?.should be_true
        end
        type_text.should_not be_empty
      end

      body.children.size.should eq(1)
      body_expression = tree.resolve(body.children.first)
      if literal_index == 0
        body_expression.kind.var?.should be_true
        body_expression.name.should eq("value")
        proc_literal_wire_span_text(source, body_expression.span).should eq("value")
      else
        body_expression.kind.call?.should be_true
        body_expression.name.should eq(expected_body_name)
        body_expression.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
        body_expression.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(expected_names)
        body_expression.children.each do |ref|
          tree.resolve(ref).kind.var?.should be_true
        end
        wire_body = wire_nodes[body_expression.ref.index.to_i].as_h
        wire_body["call_form"].as_s.should eq("ParenthesizedDirect")
      end
    end

    tmpdir = File.expand_path(ENV.fetch("TMPDIR"))
    output_path = File.join(tmpdir, "proc-literal-wire.json")
    File.exists?(output_path).should be_false
    directory_fd = CandidateSourceClosureTree::SecureIO.open_absolute_directory(tmpdir, "Proc serializer output")
    begin
      CandidateSourceClosureTree::SecureIO.write_exclusive_at(
        directory_fd, "proc-literal-wire.json", serialized.bytes,
        CandidateSourceClosureTree::MAX_ARTIFACT_BYTES_EACH, "Proc serializer output"
      )
    ensure
      LibC.close(directory_fd)
    end
    CandidateSourceClosureTree::SecureIO.read_absolute_regular(
      output_path, CandidateSourceClosureTree::MAX_ARTIFACT_BYTES_EACH, "Proc serializer output"
    ).should eq(serialized.bytes)
  end
end
