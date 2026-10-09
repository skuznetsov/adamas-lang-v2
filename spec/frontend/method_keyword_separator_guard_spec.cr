require "../spec_helper"

private def method_keyword_guard_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-keyword-guard", "mem://method-keyword-guard/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_keyword_guard_complete_tree : {String, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  source = "class KeywordSeparatorGuardProbe\n  def check(value : Int32, *, required : Bool) : Bool\n    required\n  end\nend\n"
  result = method_keyword_guard_parse(source, "complete-shape")
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  marker = tree.nodes.find(&.kind.method_keyword_separator?).not_nil!
  {source, tree, marker}
end

private def method_keyword_guard_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  value : String? = node.value,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  path_is_absolute : Bool = node.path_is_absolute,
  is_struct : Bool = node.is_struct,
  is_abstract : Bool = node.is_abstract,
  visibility : AdamasV2::DeclarationVisibility? = node.visibility,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  integer_literal : AdamasV2::IntegerLiteralPayload? = node.integer_literal,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  header_span : AdamasV2::SourceSpan? = node.header_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    name,
    value,
    children,
    call_form,
    name_span,
    path_is_absolute,
    is_struct,
    is_abstract,
    visibility,
    end_span,
    integer_literal,
    block_parameters,
    header_span
  )
end

private def method_keyword_guard_replace(
  tree : AdamasV2::SyntaxTree,
  replacements : Array(AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    replacements.find { |candidate| candidate.ref.index == node.ref.index } || node
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def method_keyword_guard_copy_subtree_as_root(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
) : AdamasV2::SyntaxTree
  original = tree.nodes
  selected = Array(Bool).new(original.size, false)
  pending = [root.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if selected[index]
    selected[index] = true
    original[index].children.each { |child| pending << child.index.to_i32 }
  end

  arena = AdamasV2::ArenaId.create(tree.revision, "method-keyword-nonnominal-root")
  refs = Array(AdamasV2::NodeRef?).new(original.size, nil)
  nodes = [] of AdamasV2::SyntaxNode
  original.each_with_index do |node, index|
    next unless selected[index]
    children = node.children.map { |child| refs[child.index.to_i32].not_nil! }
    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      node.span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span
    )
    refs[index] = ref
  end

  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[root.index.to_i32].not_nil!, nodes)
end

private def method_keyword_guard_copy_to_source(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(tree.revision.byte_size.to_i)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "method-keyword-source-forgery")
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      node.integer_literal,
      node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(
          parameter.name,
          AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
        )
      end,
      node.header_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def method_keyword_guard_forge_untyped_suffix(
  tree : AdamasV2::SyntaxTree,
  parameter : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  source = String.new(tree.revision.bytes)
  typed_spelling = "required : Bool"
  untyped_spelling = "required       "
  typed_spelling.bytesize.should eq(untyped_spelling.bytesize)
  source.includes?(typed_spelling).should be_true
  source = source.sub(typed_spelling, untyped_spelling)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "method-keyword-untyped-suffix-forgery")

  original = tree.nodes
  removed = Array(Bool).new(original.size, false)
  restriction = parameter.children.first
  pending = [restriction.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if removed[index]
    removed[index] = true
    original[index].children.each { |child| pending << child.index.to_i32 }
  end

  refs = Array(AdamasV2::NodeRef?).new(original.size, nil)
  nodes = [] of AdamasV2::SyntaxNode
  original.each_with_index do |node, index|
    next if removed[index]

    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    children = if node.ref == parameter.ref
                 [] of AdamasV2::NodeRef
               else
                 node.children.reject { |child| removed[child.index.to_i32] }.map do |child|
                   refs[child.index.to_i32].not_nil!
                 end
               end
    remap_span = ->(span : AdamasV2::SourceSpan) do
      AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
    end
    name_span = node.name_span.try { |span| remap_span.call(span) }
    span = if node.ref == parameter.ref
             name_span.not_nil!
           else
             remap_span.call(node.span)
           end
    block_parameters = node.block_parameters.map do |item|
      AdamasV2::BlockParameterMetadata.new(item.name, remap_span.call(item.name_span))
    end
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |end_span| remap_span.call(end_span) },
      node.integer_literal,
      block_parameters,
      node.header_span.try { |header_span| remap_span.call(header_span) }
    )
    refs[index] = ref
  end

  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32].not_nil!, nodes)
end

module AdamasV2
  class MethodKeywordSeparatorGuardProbe
    def self.parent_index(nodes : Array(SyntaxNode)) : Array(Int32)
      parents = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end
      parents
    end

    def self.valid?(revision : SourceRevision, nodes : Array(SyntaxNode), parents : Array(Int32)) : Bool
      MethodKeywordSeparatorOwnershipValidator.new(nodes, SyntaxSourceLayout.new(revision)).validate_ownership!(parents)
      true
    rescue ArgumentError
      false
    end
  end
end

describe "bare keyword-only separator tree guards" do
  it "admits one childless separator directly in a typed nominal MethodSignature" do
    source, tree, marker = method_keyword_guard_complete_tree
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!

    marker.kind.should eq(AdamasV2::SyntaxNodeKind::MethodKeywordSeparator)
    marker.name.should be_nil
    marker.value.should be_nil
    marker.children.should be_empty
    marker.call_form.should be_nil
    marker.name_span.should be_nil
    marker.path_is_absolute.should be_false
    marker.is_struct.should be_false
    marker.is_abstract.should be_false
    marker.visibility.should be_nil
    marker.end_span.should be_nil
    marker.integer_literal.should be_nil
    marker.block_parameters.should be_empty
    marker.header_span.should be_nil
    marker.span.end_byte.should eq(marker.span.start_byte + 1)
    String.new(tree.revision.bytes[marker.span.start_byte.to_i...marker.span.end_byte.to_i]).should eq("*")

    signature.children.count { |ref| ref == marker.ref }.should eq(1)
    marker_position = signature.children.index(marker.ref).not_nil!
    after_marker = signature.children[(marker_position + 1)...signature.children.size].map { |ref| tree.resolve(ref) }
    after_marker.any? { |node| node.kind.method_parameter? && node.name == "required" }.should be_true
    before_marker = signature.children[0...marker_position].map { |ref| tree.resolve(ref) }
    before_marker.any? do |node|
      node.kind.method_parameter? && node.children.any? do |ref|
        tree.resolve(ref).kind.in?(
          AdamasV2::SyntaxNodeKind::Path,
          AdamasV2::SyntaxNodeKind::NilableType,
          AdamasV2::SyntaxNodeKind::SelfType,
          AdamasV2::SyntaxNodeKind::GenericType
        )
      end
    end.should be_true
    source[marker.span.start_byte.to_i...marker.span.end_byte.to_i].should eq("*")
  end

  it "rejects a marker span that no longer names the authored asterisk" do
    _source, tree, marker = method_keyword_guard_complete_tree
    forged_bytes = tree.revision.bytes
    forged_bytes[marker.span.start_byte.to_i] = '+'.ord.to_u8
    forged_source = String.new(forged_bytes)

    expect_raises(ArgumentError) do
      method_keyword_guard_copy_to_source(tree, forged_source)
    end
  end

  it "rejects an expanded separator span and all nonempty payloads" do
    _source, tree, marker = method_keyword_guard_complete_tree
    expanded = AdamasV2::SourceSpan.new(tree.revision, marker.span.start_byte, marker.span.end_byte + 1)
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, span: expanded)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, children: [marker.ref])])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, name: "separator")])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, value: "*")])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, call_form: AdamasV2::CallForm::Receiver)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, name_span: marker.span)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, path_is_absolute: true)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, is_struct: true)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, is_abstract: true)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(
        tree,
        [method_keyword_guard_copy(marker, visibility: AdamasV2::DeclarationVisibility::Private)]
      )
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, end_span: marker.span)])
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(
        tree,
        [method_keyword_guard_copy(
          marker,
          integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
        )]
      )
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(
        tree,
        [method_keyword_guard_copy(marker, block_parameters: [AdamasV2::BlockParameterMetadata.new("item", marker.span)])]
      )
    end
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [method_keyword_guard_copy(marker, header_span: marker.span)])
    end
  end

  it "rejects duplicate markers and a marker attached to a non-signature parent" do
    _source, tree, marker = method_keyword_guard_complete_tree
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    duplicate = method_keyword_guard_copy(signature, children: signature.children + [marker.ref])
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [duplicate])
    end

    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_with_marker_child = method_keyword_guard_copy(method, children: method.children + [marker.ref])
    signature_without_marker = method_keyword_guard_copy(
      signature,
      children: signature.children.reject { |ref| ref == marker.ref }
    )
    expect_raises(ArgumentError) do
      method_keyword_guard_replace(tree, [signature_without_marker, method_with_marker_child])
    end
  end

  it "rejects a source-correct marked tree with an untyped suffix parameter" do
    _source, tree, _marker = method_keyword_guard_complete_tree
    required = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "required" }.not_nil!
    expect_raises(ArgumentError) do
      method_keyword_guard_forge_untyped_suffix(tree, required)
    end
  end

  it "rejects a marker detached from the signature or method owner in the owner validator" do
    _source, tree, marker = method_keyword_guard_complete_tree
    nodes = tree.nodes
    parents = AdamasV2::MethodKeywordSeparatorGuardProbe.parent_index(nodes)
    AdamasV2::MethodKeywordSeparatorGuardProbe.valid?(tree.revision, nodes, parents).should be_true

    method = nodes.find(&.kind.method_def?).not_nil!
    detached_marker = parents.dup
    detached_marker[marker.ref.index.to_i32] = method.ref.index.to_i32
    AdamasV2::MethodKeywordSeparatorGuardProbe.valid?(tree.revision, nodes, detached_marker).should be_false

    detached_owner = parents.dup
    detached_owner[method.ref.index.to_i32] = -1
    AdamasV2::MethodKeywordSeparatorGuardProbe.valid?(tree.revision, nodes, detached_owner).should be_false
  end

  it "rejects a valid marked method transplanted out of its nominal owner" do
    _source, tree, _marker = method_keyword_guard_complete_tree
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    expect_raises(ArgumentError) do
      method_keyword_guard_copy_subtree_as_root(tree, method.ref)
    end
  end

  it "keeps untyped parameters outside the marker-specific typed corridor" do
    ordinary = method_keyword_guard_parse(
      "class UntypedParameterPreservationProbe\n  def check(value)\n    value\n  end\nend\n",
      "untyped-preservation"
    )
    ordinary.status.should eq(AdamasV2::ParseStatus::Complete), ordinary.issue.try(&.message)
    ordinary.tree.not_nil!.nodes.any? { |node| node.kind.method_parameter? && node.name == "value" && node.children.empty? }.should be_true

    marked = method_keyword_guard_parse(
      "class UntypedKeywordParameterGuardProbe\n  def check(value : Int32, *, required) : Int32\n    value\n  end\nend\n",
      "untyped-after-marker"
    )
    marked.status.should eq(AdamasV2::ParseStatus::Unsupported), marked.issue.try(&.message)
    marked.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    marked.tree.should be_nil

    untyped_prefix = method_keyword_guard_parse(
      "class UntypedKeywordPrefixGuardProbe\n  def check(value, *, required : Bool) : Bool\n    required\n  end\nend\n",
      "untyped-before-marker"
    )
    untyped_prefix.status.should eq(AdamasV2::ParseStatus::Unsupported), untyped_prefix.issue.try(&.message)
    untyped_prefix.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    untyped_prefix.tree.should be_nil

    trailing = method_keyword_guard_parse(
      "class TrailingKeywordSeparatorGuardProbe\n  def check(value : Int32, *) : Int32\n    value\n  end\nend\n",
      "trailing-marker"
    )
    trailing.status.should eq(AdamasV2::ParseStatus::Unsupported), trailing.issue.try(&.message)
    trailing.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    trailing.tree.should be_nil
  end

  it "keeps receiver-qualified and top-level marker declarations outside the admitted owner" do
    receiver = method_keyword_guard_parse(
      "class ReceiverKeywordParameterGuardProbe\n  def self.check(value : Int32, *, required : Bool) : Bool\n    required\n  end\nend\n",
      "receiver-method"
    )
    receiver.status.should eq(AdamasV2::ParseStatus::Unsupported), receiver.issue.try(&.message)
    receiver.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    receiver.tree.should be_nil

    top_level = method_keyword_guard_parse(
      "def check(value : Int32, *, required : Bool) : Bool\n  required\nend\n",
      "top-level-method"
    )
    top_level.status.should eq(AdamasV2::ParseStatus::Unsupported), top_level.issue.try(&.message)
    top_level.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    top_level.tree.should be_nil
  end
end
