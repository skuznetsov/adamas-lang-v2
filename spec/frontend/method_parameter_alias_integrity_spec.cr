require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def method_parameter_alias_integrity_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-parameter-alias-integrity", "mem://method-parameter-alias-integrity/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_parameter_alias_integrity_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = method_parameter_alias_integrity_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def method_parameter_alias_integrity_parameter!(
  tree : AdamasV2::SyntaxTree,
  name : String,
  kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::MethodParameter,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select { |node| node.kind == kind && node.name == name }
  matches.size.should eq(1)
  matches.first
end

private def method_parameter_alias_integrity_copy(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  external_parameter_name : AdamasV2::ExternalParameterNameMetadata? = node.external_parameter_name,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    name,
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
    external_parameter_name: external_parameter_name
  )
end

private def method_parameter_alias_integrity_add_source_label(
  tree : AdamasV2::SyntaxTree,
  parameter : AdamasV2::SyntaxNode,
  external_name : String,
  identity : String,
) : AdamasV2::SyntaxTree
  insertion = parameter.span.start_byte
  inserted_size = external_name.bytesize.to_i64 + 1
  bytes = tree.revision.bytes
  revision_source = String.new(bytes[0...insertion.to_i]) + external_name + " " + String.new(bytes[insertion.to_i..])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-parameter-alias-integrity", "mem://method-parameter-alias-integrity/#{identity}", "root"),
    revision_source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, identity)

  rebase_position = ->(position : Int64) do
    position >= insertion ? position + inserted_size : position
  end
  rebase_span = ->(span : AdamasV2::SourceSpan?) do
    if value = span
      start_byte = rebase_position.call(value.start_byte)
      end_byte = if value.end_byte > insertion || value.start_byte >= insertion
                   value.end_byte + inserted_size
                 else
                   value.end_byte
                 end
      AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
    else
      nil
    end
  end

  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    external_metadata = if node.ref == parameter.ref
                          AdamasV2::ExternalParameterNameMetadata.new(
                            external_name,
                            AdamasV2::SourceSpan.new(revision, insertion, insertion + external_name.bytesize.to_i64)
                          )
                        elsif metadata = node.external_parameter_name
                          AdamasV2::ExternalParameterNameMetadata.new(
                            metadata.name,
                            rebase_span.call(metadata.span).not_nil!
                          )
                        end
    block_parameters = node.block_parameters.map do |block_parameter|
      AdamasV2::BlockParameterMetadata.new(
        block_parameter.name,
        rebase_span.call(block_parameter.name_span).not_nil!
      )
    end
    node_span = if node.ref == parameter.ref
                  AdamasV2::SourceSpan.new(revision, insertion, rebase_position.call(node.span.end_byte))
                else
                  rebase_span.call(node.span).not_nil!
                end
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      node_span,
      node.name,
      node.value,
      children,
      node.call_form,
      rebase_span.call(node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      rebase_span.call(node.end_span),
      node.integer_literal,
      block_parameters,
      rebase_span.call(node.header_span),
      node.multi_assignment_layout,
      external_parameter_name: external_metadata
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def method_parameter_alias_integrity_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.dup
  nodes[replacement.ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def method_parameter_alias_integrity_external_text(
  revision : AdamasV2::SourceRevision,
  metadata : AdamasV2::ExternalParameterNameMetadata,
) : String
  metadata.span.validate_for!(revision)
  String.new(revision.bytes[metadata.span.start_byte.to_i...metadata.span.end_byte.to_i])
end

describe "external parameter name ownership" do
  it "preserves immutable external-name payloads during an identity rebase" do
    source = "class C(T)\n  def copy(source value : T)\n    value\n  end\nend\n"
    tree = method_parameter_alias_integrity_complete!(source, "identity-rebase")
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    metadata = parameter.external_parameter_name.not_nil!
    metadata.name.should eq("source")
    method_parameter_alias_integrity_external_text(tree.revision, metadata).should eq("source")
    String.new(tree.revision.bytes[parameter.span.start_byte.to_i...parameter.span.end_byte.to_i]).should eq("source value : T")

    rebased = SyntaxTreeMutationHelpers.rebase_reachable(tree, "alias-payload-identity") { |node| node }
    rebased.nodes.size.should eq(tree.nodes.size)
    rebased_parameter = method_parameter_alias_integrity_parameter!(rebased, "value")
    rebased_metadata = rebased_parameter.external_parameter_name.not_nil!
    rebased_metadata.name.should eq(metadata.name)
    rebased_metadata.span.should eq(metadata.span)
    method_parameter_alias_integrity_external_text(rebased.revision, rebased_metadata).should eq("source")
    String.new(
      rebased.revision.bytes[rebased_parameter.span.start_byte.to_i...rebased_parameter.span.end_byte.to_i]
    ).should eq("source value : T")
  end

  it "copies external-name strings on metadata ingress and egress" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "metadata-string-copy"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    span = parameter.external_parameter_name.not_nil!.span

    caller_name = String.new("source".to_slice)
    metadata = AdamasV2::ExternalParameterNameMetadata.new(caller_name, span)
    caller_name.to_unsafe[0] = 0x78_u8
    metadata.name.should eq("source")

    returned_name = metadata.name
    returned_name.to_unsafe[0] = 0x78_u8
    metadata.name.should eq("source")
  end

  it "rejects a source alias whose payload was dropped" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "missing-payload"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    replacement = method_parameter_alias_integrity_copy(parameter, external_parameter_name: nil)
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("method parameters require an exact name, restriction, optional source-owned default, and source layout")
  end

  it "rejects an external label that disagrees with its authenticated source span" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "payload-name-mismatch"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    metadata = parameter.external_parameter_name.not_nil!
    forged = AdamasV2::ExternalParameterNameMetadata.new("forged", metadata.span)
    replacement = method_parameter_alias_integrity_copy(parameter, external_parameter_name: forged)
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("method parameters require an exact name, restriction, optional source-owned default, and source layout")
  end

  it "rejects a clipped external-label span" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "clipped-span"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    metadata = parameter.external_parameter_name.not_nil!
    clipped_span = AdamasV2::SourceSpan.new(tree.revision, metadata.span.start_byte + 1, metadata.span.end_byte)
    forged = AdamasV2::ExternalParameterNameMetadata.new(metadata.name, clipped_span)
    replacement = method_parameter_alias_integrity_copy(parameter, external_parameter_name: forged)
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("method parameters require an exact name, restriction, optional source-owned default, and source layout")
  end

  it "rejects an external-label span from another source revision" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "foreign-span"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    metadata = parameter.external_parameter_name.not_nil!
    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("method-parameter-alias-integrity", "mem://method-parameter-alias-integrity/foreign", "root"),
      tree.revision.bytes
    )
    foreign_span = AdamasV2::SourceSpan.new(foreign_revision, metadata.span.start_byte, metadata.span.end_byte)
    forged = AdamasV2::ExternalParameterNameMetadata.new(metadata.name, foreign_span)
    replacement = method_parameter_alias_integrity_copy(parameter, external_parameter_name: forged)
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("source span belongs to a different source revision")
  end

  it "rejects borrowing a sibling parameter's external-label span" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(first value : T, second other : T)\n  end\nend\n",
      "borrowed-sibling-span"
    )
    first = method_parameter_alias_integrity_parameter!(tree, "value")
    second = method_parameter_alias_integrity_parameter!(tree, "other")
    first_metadata = first.external_parameter_name.not_nil!
    second_metadata = second.external_parameter_name.not_nil!
    borrowed = AdamasV2::ExternalParameterNameMetadata.new(first_metadata.name, second_metadata.span)
    replacement = method_parameter_alias_integrity_copy(first, external_parameter_name: borrowed)
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("method parameters require an exact name, restriction, optional source-owned default, and source layout")
  end

  it "rejects alias metadata attached to a NumberLiteral" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n    1\n  end\nend\n",
      "number-literal-metadata"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    number = tree.nodes.find(&.kind.number_literal?).not_nil!
    metadata = parameter.external_parameter_name.not_nil!
    replacement = method_parameter_alias_integrity_copy(number, external_parameter_name: metadata)
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("external parameter-name metadata is only valid on method parameter nodes")
  end

  it "rejects alias metadata attached to a MethodDef" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "method-def-metadata"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    replacement = method_parameter_alias_integrity_copy(
      method,
      external_parameter_name: parameter.external_parameter_name
    )
    error = expect_raises(ArgumentError) { method_parameter_alias_integrity_replace(tree, replacement) }
    error.message.should eq("external parameter-name metadata is only valid on method parameter nodes")
  end

  it "rejects an alias parameter used as a root without its signature owner" do
    tree = method_parameter_alias_integrity_complete!(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "root-without-owner"
    )
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, parameter.ref, "alias-parameter-root") { |node| node }
    end
    error.message.should eq("external method parameter names require a receiver-free nominal MethodDef owner")
  end

  it "authenticates a source-matching alias under a self receiver in its rebased revision" do
    source = "class C(T)\n  def self.copy(value : T) : T\n  end\nend\n"
    tree = method_parameter_alias_integrity_complete!(source, "self-owner-control")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    parameter = method_parameter_alias_integrity_parameter!(tree, "value")

    rebased = method_parameter_alias_integrity_add_source_label(tree, parameter, "source", "self-owner-alias")
    rebased.revision.should_not eq(tree.revision)
    rebased_source = String.new(rebased.revision.bytes)
    rebased_source.should eq("class C(T)\n  def self.copy(source value : T) : T\n  end\nend\n")
    rebased_method = rebased.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    rebased.resolve(rebased_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    rebased_parameter = method_parameter_alias_integrity_parameter!(rebased, "value")
    metadata = rebased_parameter.external_parameter_name.not_nil!
    metadata.name.should eq("source")
    method_parameter_alias_integrity_external_text(rebased.revision, metadata).should eq("source")
    String.new(rebased.revision.bytes[rebased_parameter.span.start_byte.to_i...rebased_parameter.span.end_byte.to_i])
      .should eq("source value : T")
  end
end
