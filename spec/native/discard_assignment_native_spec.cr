require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private DISCARD_ASSIGNMENT_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private DISCARD_ASSIGNMENT_TARGET   = "aarch64-apple-darwin25.6.0"

private def discard_assignment_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("discard-assignment", "mem://discard-assignment/#{label}", "root"),
    source.to_slice
  )
end

private def discard_assignment_output(label : String) : String
  File.join(ENV["TMPDIR"]? || "/private/tmp", "adamas-discard-assignment-#{Process.pid}-#{label}")
end

private def forged_discard_assignment_tree(
  revision : AdamasV2::SourceRevision,
  node_span : AdamasV2::SourceSpan,
  value_span : AdamasV2::SourceSpan,
  kind : AdamasV2::ScalarNodeKind,
  name : String? = nil,
  local_slot : Int32? = nil,
  local_count : Int32 = 0,
  local_types : Array(AdamasV2::ScalarValueType) = [] of AdamasV2::ScalarValueType,
  local_names : Array(String)? = nil,
) : AdamasV2::ScalarTree
  arena = AdamasV2::ArenaId.create(revision, "discard-ir-forgery")
  value_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  node_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  nodes = [
    AdamasV2::ScalarNode.new(value_ref, AdamasV2::ScalarNodeKind::Int32Literal, value_span, 7, nil, nil, [] of AdamasV2::NodeRef),
    AdamasV2::ScalarNode.new(node_ref, kind, node_span, nil, local_slot, name, [value_ref]),
    AdamasV2::ScalarNode.new(root_ref, AdamasV2::ScalarNodeKind::Sequence, node_span, nil, nil, nil, [node_ref]),
  ]
  AdamasV2::ScalarTree.new(revision, arena, root_ref, local_count, nodes, local_types, local_names)
end

private def forged_discard_local_read_tree(
  revision : AdamasV2::SourceRevision,
  target_span : AdamasV2::SourceSpan,
) : AdamasV2::ScalarTree
  arena = AdamasV2::ArenaId.create(revision, "discard-read-forgery")
  read_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  nodes = [
    AdamasV2::ScalarNode.new(read_ref, AdamasV2::ScalarNodeKind::LocalRead, target_span, nil, 0, "_", [] of AdamasV2::NodeRef),
    AdamasV2::ScalarNode.new(root_ref, AdamasV2::ScalarNodeKind::Sequence, target_span, nil, nil, nil, [read_ref]),
  ]
  AdamasV2::ScalarTree.new(revision, arena, root_ref, 1, nodes, [AdamasV2::ScalarValueType::Int32])
end

private def discard_assignment_compile_case(
  revision : AdamasV2::SourceRevision,
  label : String,
  mode : String,
  expected : String,
) : Nil
  output = discard_assignment_output("#{label}-#{mode}")
  FileUtils.rm_rf(output)
  result = AdamasV2::NativeSliceCompiler.new(DISCARD_ASSIGNMENT_MANIFEST).compile(
    revision, output, DISCARD_ASSIGNMENT_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

private def discard_assignment_case(source : String, label : String, expected : String, modes : Array(String)) : Nil
  revision = discard_assignment_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  discard_targets = tree.nodes.select(&.kind.discard_target?)
  discard_targets.size.should eq(1)
  target = discard_targets.first
  target.span.end_byte.should eq(target.span.start_byte + 1)
  source.byte_slice(target.span.start_byte.to_i32, 1).should eq("_")

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  scalar_tree = lowering.tree.not_nil!
  scalar_tree.local_names.should_not contain("_")
  discard_nodes = scalar_tree.nodes.select(&.kind.discard_assign?)
  discard_nodes.size.should eq(1)
  discard = discard_nodes.first
  discard.name.should be_nil
  discard.local_slot.should be_nil
  discard.children.size.should eq(1)
  scalar_tree.value_type(discard.ref).should eq(scalar_tree.value_type(discard.children.first))

  modes.each do |mode|
    discard_assignment_compile_case(revision, label, mode, expected)
  end
end

describe AdamasV2::NativeSliceCompiler do
  it "preserves the discard assignment RHS as its value without binding underscore" do
    discard_assignment_case("_ = 11_i32", "value", "VALUE 11\n", ["debug", "release"] of String)
  end

  it "evaluates a nested side-effecting RHS once and preserves its resulting local value" do
    source = "counter = 1_i32\nvalue = (_ = (counter += (counter += 1_i32)))\nvalue * 10 + counter"
    discard_assignment_case(source, "nested-effect-once", "VALUE 33\n", ["debug", "release"] of String)
  end

  it "preserves Bool RHS values" do
    discard_assignment_case("_ = true", "bool-value", "VALUE_BOOL true\n", ["debug", "release"] of String)
  end

  it "rejects forged discard payloads, non-plain operators, and underscore local slots" do
    source = "_ = 7_i32"
    revision = discard_assignment_revision(source, "forged-payload")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    syntax_assignment = syntax_tree.nodes.find(&.kind.assign?).not_nil!
    syntax_value = syntax_tree.resolve(syntax_assignment.children.last)

    payload_error = expect_raises(ArgumentError) do
      forged_discard_assignment_tree(
        revision, syntax_assignment.span, syntax_value.span,
        AdamasV2::ScalarNodeKind::DiscardAssign, "_"
      )
    end
    payload_error.message.not_nil!.should contain("DiscardAssign requires one value child")
    local_assign_error = expect_raises(ArgumentError) do
      forged_discard_assignment_tree(
        revision, syntax_assignment.span, syntax_value.span,
        AdamasV2::ScalarNodeKind::Assign, "_", 0, 1,
        [AdamasV2::ScalarValueType::Int32]
      )
    end
    local_assign_error.message.not_nil!.should contain("Assign requires a valid slot/name")
    local_table_error = expect_raises(ArgumentError) do
      forged_discard_assignment_tree(
        revision, syntax_assignment.span, syntax_value.span,
        AdamasV2::ScalarNodeKind::DiscardAssign, local_count: 1,
        local_types: [AdamasV2::ScalarValueType::Int32], local_names: ["_"]
      )
    end
    local_table_error.message.not_nil!.should contain("nonempty, non-discard, and unique")

    target = syntax_tree.resolve(syntax_assignment.children.first)
    local_read_error = expect_raises(ArgumentError) do
      forged_discard_local_read_tree(revision, target.span)
    end
    local_read_error.message.not_nil!.should contain("LocalRead requires a valid slot and name")

    prefixed_source = "@_ = 7_i32"
    prefixed_revision = discard_assignment_revision(prefixed_source, "forged-prefixed-target")
    # This source is intentionally forged directly: the parser slice does not
    # admit the instance-variable prefix, but the scalar validator must still
    # reject a discard span that begins at the `_` byte inside `@_`.
    interior_underscore_span = AdamasV2::SourceSpan.new(
      prefixed_revision, 1, 10
    )
    prefixed_value_span = AdamasV2::SourceSpan.new(prefixed_revision, 5, 10)
    prefixed_source_error = expect_raises(ArgumentError) do
      forged_discard_assignment_tree(
        prefixed_revision, interior_underscore_span, prefixed_value_span,
        AdamasV2::ScalarNodeKind::DiscardAssign
      )
    end
    prefixed_source_error.message.not_nil!.should contain("DiscardAssign source span must begin with `_`")

    malformed_source = "_ += 7_i32"
    malformed_revision = discard_assignment_revision(malformed_source, "forged-operator")
    malformed_assignment_span = AdamasV2::SourceSpan.new(malformed_revision, 0, 10)
    malformed_value_span = AdamasV2::SourceSpan.new(malformed_revision, 5, 10)
    compound_source_error = expect_raises(ArgumentError) do
      forged_discard_assignment_tree(
        malformed_revision, malformed_assignment_span, malformed_value_span,
        AdamasV2::ScalarNodeKind::DiscardAssign
      )
    end
    compound_source_error.message.not_nil!.should contain("DiscardAssign source span must begin with `_`")
  end
end
