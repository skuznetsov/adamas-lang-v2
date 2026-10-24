require "../spec_helper"

module AdamasV2
  # Keeps source-origin checks independent from complete-tree ownership. The
  # probe follows the test-only pattern used for the private prefix-Not index.
  class IsAPredicateShapeValidatorProbe
    def self.type_root_valid?(tree : SyntaxTree, root : NodeRef) : Bool
      IsAPredicateTypeTreeValidator.new(tree.revision, tree.nodes).valid?(root)
    end

    def self.receiver_start_results(source : String, offsets : Array(Int64)) : Array(Bool)
      revision = SourceRevision.capture(
        SourceUnitKey.new("is-a-receiver-source-probe", "mem://is-a-shape/receiver-source-probe", "root"),
        source.to_slice
      )
      index = IsAPredicateSourceIndex.new(revision)
      offsets.map { |offset| index.authored_receiver_start?(offset) }
    end

    def self.shorthand_receiver_start_results(source : String, offsets : Array(Int64)) : Array(Bool)
      revision = SourceRevision.capture(
        SourceUnitKey.new("is-a-shorthand-receiver-probe", "mem://is-a-shape/shorthand-receiver-probe", "root"),
        source.to_slice
      )
      index = IsAPredicateSourceIndex.new(revision)
      offsets.map { |offset| index.authored_shorthand_receiver_start?(offset) }
    end

    def self.keyword_start_results(source : String, offsets : Array(Int64)) : Array(Bool)
      revision = SourceRevision.capture(
        SourceUnitKey.new("is-a-keyword-source-probe", "mem://is-a-shape/keyword-source-probe", "root"),
        source.to_slice
      )
      index = IsAPredicateSourceIndex.new(revision)
      offsets.map { |offset| index.authored_is_a_token?(offset) }
    end

    def self.source_layout_results(
      source : String,
      ranges : Array(Array(Int64)),
    ) : Array(Bool)
      revision = SourceRevision.capture(
        SourceUnitKey.new("is-a-shape-source-probe", "mem://is-a-shape/source-probe", "root"),
        source.to_slice
      )
      validator = IsAPredicateShapeValidator.new(revision, SyntaxSourceLayout.new(revision))
      ranges.map do |range|
        raise ArgumentError.new("IsA source probe requires six byte offsets") unless range.size == 6
        validator.valid_source_layout?(
          SourceSpan.new(revision, range[0], range[1]),
          SourceSpan.new(revision, range[2], range[3]),
          SourceSpan.new(revision, range[4], range[5])
        )
      end
    end

    def self.validate_fragment!(
      source : String,
      receiver_start : Int64,
      receiver_end : Int64,
      type_start : Int64,
      type_end : Int64,
      predicate_start : Int64,
      predicate_end : Int64,
    ) : Nil
      revision = SourceRevision.capture(
        SourceUnitKey.new("is-a-shape-validator-probe", "mem://is-a-shape/validator-probe", "root"),
        source.to_slice
      )
      arena = ArenaId.create(revision, "is-a-shape-validator-probe")
      receiver = SyntaxNode.new(
        NodeRef.new(arena, 0_i64), SyntaxNodeKind::Var,
        SourceSpan.new(revision, receiver_start, receiver_end),
        "value", nil, [] of NodeRef
      )
      segment = SyntaxNode.new(
        NodeRef.new(arena, 1_i64), SyntaxNodeKind::PathSegment,
        SourceSpan.new(revision, type_start, type_end),
        "Item", nil, [] of NodeRef
      )
      path = SyntaxNode.new(
        NodeRef.new(arena, 2_i64), SyntaxNodeKind::Path,
        SourceSpan.new(revision, type_start, type_end),
        nil, nil, [segment.ref]
      )
      predicate = SyntaxNode.new(
        NodeRef.new(arena, 3_i64), SyntaxNodeKind::IsAPredicate,
        SourceSpan.new(revision, predicate_start, predicate_end),
        nil, nil, [receiver.ref, path.ref]
      )
      input = SyntaxNodeShapeInput.new(
        revision, predicate, [receiver, path], [] of SyntaxNode
      )
      IsAPredicateShapeValidator.new(
        revision, SyntaxSourceLayout.new(revision), [receiver, segment, path]
      ).validate!(input)
    end
  end
end

# Shape and source-origin adversaries for the dedicated IsAPredicate validator.
private def is_a_shape_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("is-a-shape-#{label}", "mem://is-a-shape/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def is_a_shape_method_source(body : String) : String
  "class IsAShapeProbe\n  def check(value)\n    #{body}\n  end\nend\n"
end

private def is_a_shape_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  value : String? = node.value,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  absolute : Bool? = nil,
  is_struct : Bool? = nil,
  is_abstract : Bool? = nil,
  visibility : AdamasV2::DeclarationVisibility? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
  integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  block_parameters : Array(AdamasV2::BlockParameterMetadata)? = nil,
  header_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, span, name, value, children, call_form, name_span,
    absolute == true || node.path_is_absolute,
    is_struct == true || node.is_struct,
    is_abstract == true || node.is_abstract,
    visibility || node.visibility, end_span || node.end_span,
    integer_literal || node.integer_literal,
    block_parameters || node.block_parameters,
    header_span || node.header_span
  )
end

private def is_a_shape_replace(
  tree : AdamasV2::SyntaxTree,
  replacements : Array(AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    replacement = replacements.find { |candidate| candidate.ref.index == node.ref.index }
    replacement || node
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def is_a_shape_subtree_indices(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::SyntaxNode,
) : Array(Int32)
  included = Array(Bool).new(tree.nodes.size, false)
  pending = [root.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if included[index]

    included[index] = true
    tree.nodes[index].children.each { |child| pending << child.index.to_i32 }
  end
  indices = [] of Int32
  included.each_with_index do |selected, index|
    indices << index.to_i32 if selected
  end
  indices
end

private def is_a_shape_rehome_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  span_deltas : Hash(Int32, Int64),
  end_deltas : Hash(Int32, Int64),
  reordered_children : Hash(Int32, Array(Int32)),
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "is-a-shape-rehome-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    index = node.ref.index.to_i32
    delta = span_deltas[index]? || 0_i64
    end_delta = end_deltas[index]? || 0_i64
    rehome_span = ->(span : AdamasV2::SourceSpan?) do
      span.try do |item|
        AdamasV2::SourceSpan.new(
          revision, item.start_byte + delta, item.end_byte + delta + end_delta
        )
      end
    end
    children = if order = reordered_children[index]?
                 order.map { |child| refs[child] }
               else
                 node.children.map { |child| refs[child.index.to_i32] }
               end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(
          revision,
          parameter.name_span.start_byte + delta,
          parameter.name_span.end_byte + delta
        )
      )
    end
    AdamasV2::SyntaxNode.new(
      refs[index], node.kind,
      AdamasV2::SourceSpan.new(
        revision, node.span.start_byte + delta, node.span.end_byte + delta + end_delta
      ),
      node.name, node.value, children, node.call_form,
      rehome_span.call(node.name_span), node.path_is_absolute, node.is_struct,
      node.is_abstract, node.visibility, rehome_span.call(node.end_span),
      node.integer_literal, parameters, rehome_span.call(node.header_span)
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def is_a_shape_rehome_after_insertion(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  insertion_byte : Int64,
  inserted_bytes : Int64,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "is-a-shape-insertion-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    rehome_span = ->(span : AdamasV2::SourceSpan?) do
      span.try do |item|
        start_delta = item.start_byte > insertion_byte ? inserted_bytes : 0_i64
        end_delta = item.end_byte > insertion_byte ? inserted_bytes : 0_i64
        AdamasV2::SourceSpan.new(
          revision, item.start_byte + start_delta, item.end_byte + end_delta
        )
      end
    end
    metadata_span = ->(span : AdamasV2::SourceSpan?) do
      span.try do |item|
        start_delta = item.start_byte >= insertion_byte ? inserted_bytes : 0_i64
        end_delta = item.end_byte > insertion_byte ? inserted_bytes : 0_i64
        AdamasV2::SourceSpan.new(
          revision, item.start_byte + start_delta, item.end_byte + end_delta
        )
      end
    end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name, metadata_span.call(parameter.name_span).not_nil!
      )
    end
    index = node.ref.index.to_i32
    AdamasV2::SyntaxNode.new(
      refs[index], node.kind, rehome_span.call(node.span).not_nil!, node.name,
      node.value, node.children.map { |child| refs[child.index.to_i32] },
      node.call_form, metadata_span.call(node.name_span), node.path_is_absolute,
      node.is_struct, node.is_abstract, node.visibility,
      metadata_span.call(node.end_span), node.integer_literal, parameters,
      metadata_span.call(node.header_span)
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def is_a_shape_shift_statements : {String, String, String, Int64}
  predicate_line = "    eof.is_a?(RawByteRange)"
  shift_prefix = "    components <<TAG"
  shift_line = shift_prefix + (" " * (predicate_line.bytesize - shift_prefix.bytesize))
  prefix = "class IsAShapeProbe\n  def check(components, path_value, eof)\n"
  suffix = "\n  end\nend\n"
  original = prefix + predicate_line + "\n" + shift_line + suffix
  reordered = prefix + shift_line + "\n" + predicate_line + suffix
  {original, reordered, predicate_line, (predicate_line.bytesize + 1).to_i64}
end

private def is_a_shape_statement_source(statement_gap : String, newline : String = "\n") : String
  "class IsAShapeProbe#{newline}  def check(left, right)#{newline}" +
    "    left#{statement_gap}    right.is_a?(Target)#{newline}" +
    "  end#{newline}end#{newline}"
end

private def is_a_shape_complete_tree(body : String) : {String, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  source = is_a_shape_method_source(body)
  result = is_a_shape_parse(source, "complete-#{body.hash}")
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  predicate = tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!
  {source, tree, predicate}
end

private def is_a_shape_forged_fragment(
  source : String,
  label : String,
  predicate_start : Int64,
  predicate_end : Int64,
  receiver_start : Int64,
  receiver_end : Int64,
  type_start : Int64,
  type_end : Int64,
  type_name : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("is-a-shape-forgery-#{label}", "mem://is-a-shape/forgery/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "is-a-shape-forgery")
  receiver_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  segment_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  type_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  predicate_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  is_a_kind = AdamasV2::SyntaxNodeKind::IsAPredicate
  nodes = [
    AdamasV2::SyntaxNode.new(
      receiver_ref, AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, receiver_start, receiver_end),
      "value", nil, [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      segment_ref, AdamasV2::SyntaxNodeKind::PathSegment,
      AdamasV2::SourceSpan.new(revision, type_start, type_end),
      type_name, nil, [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      type_ref, AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SourceSpan.new(revision, type_start, type_end),
      nil, nil, [segment_ref]
    ),
    AdamasV2::SyntaxNode.new(
      predicate_ref, is_a_kind,
      AdamasV2::SourceSpan.new(revision, predicate_start, predicate_end),
      nil, nil, [receiver_ref, type_ref]
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, predicate_ref, nodes)
end

describe "IsAPredicate source and shape adversaries" do
  it "rejects a named generic argument when the wrapper is forged as the type root" do
    _source, tree, predicate = is_a_shape_complete_tree("value.is_a?(NamedTuple(foo: Int32))")
    generic = tree.resolve(predicate.children.last)
    wrapper = tree.resolve(generic.children[1])
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::NamedTypeArgument)

    AdamasV2::IsAPredicateShapeValidatorProbe.type_root_valid?(tree, generic.ref).should be_true
    # The wrapper is source-authentic and valid as this GenericType's direct
    # argument, but it cannot itself occupy the IsA target slot.
    AdamasV2::IsAPredicateShapeValidatorProbe.type_root_valid?(tree, wrapper.ref).should be_false
  end

  it "rejects reversed receiver/type children and every call-like payload" do
    _source, tree, predicate = is_a_shape_complete_tree("value.is_a?(Item)")
    reversed = is_a_shape_copy(predicate, children: predicate.children.reverse)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [reversed]) }

    named = is_a_shape_copy(predicate, name: "is_a?")
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [named]) }
    named_span = is_a_shape_copy(predicate, name_span: predicate.span)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [named_span]) }
    valued = is_a_shape_copy(predicate, value: "false")
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [valued]) }
    call_form = is_a_shape_copy(predicate, call_form: AdamasV2::CallForm::Receiver)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [call_form]) }
    absolute = is_a_shape_copy(predicate, absolute: true)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [absolute]) }
    struct_flag = is_a_shape_copy(predicate, is_struct: true)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [struct_flag]) }
    abstract_flag = is_a_shape_copy(predicate, is_abstract: true)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [abstract_flag]) }
    visibility = is_a_shape_copy(predicate, visibility: AdamasV2::DeclarationVisibility::Private)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [visibility]) }
    end_metadata = is_a_shape_copy(predicate, end_span: predicate.span)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [end_metadata]) }
    integer_metadata = is_a_shape_copy(
      predicate,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [integer_metadata]) }
    block_metadata = is_a_shape_copy(
      predicate,
      block_parameters: [AdamasV2::BlockParameterMetadata.new("item", predicate.span)]
    )
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [block_metadata]) }
    header_metadata = is_a_shape_copy(predicate, header_span: predicate.span)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [header_metadata]) }
  end

  it "rejects a predicate span clipped before its closing parenthesis" do
    _source, tree, predicate = is_a_shape_complete_tree("value.is_a?(Item)")
    clipped_span = AdamasV2::SourceSpan.new(
      tree.revision, predicate.span.start_byte, predicate.span.end_byte - 1
    )
    clipped = is_a_shape_copy(predicate, span: clipped_span)
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [clipped]) }
  end

  it "authenticates token origin independently of owner-tree rejection" do
    positive = "# preceding comment\n\"ordinary text\"\nvalue.is_a?(Item)"
    positive_receiver = positive.index("value").not_nil!.to_i64
    positive_type = positive.index("Item").not_nil!.to_i64
    positive_end = positive_type + 5
    positive_row = [
      positive_receiver, positive_receiver + 5,
      positive_type, positive_type + 4,
      positive_receiver, positive_end,
    ]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(positive, [positive_row]).should eq([true])
    AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
      positive, positive_receiver, positive_receiver + 5,
      positive_type, positive_type + 4, positive_receiver, positive_end
    )

    plain_string_markers = String.build do |io|
      io << '"' << "ordinary " << '#' << '@' << ' ' << '#' << '$' << '"' << '\n'
      io << "value.is_a?(Item)"
    end
    recovered_receiver = plain_string_markers.rindex("value").not_nil!.to_i64
    recovered_type = plain_string_markers.rindex("Item").not_nil!.to_i64
    recovered_end = recovered_type + 5
    recovered_row = [recovered_receiver, recovered_receiver + 5,
                     recovered_type, recovered_type + 4,
                     recovered_receiver, recovered_end]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      plain_string_markers, [recovered_row]
    ).should eq([true])

    multiline_receiver = "  value\n.is_a?(Item)"
    multiline_receiver_start = multiline_receiver.index("value").not_nil!.to_i64
    multiline_receiver_type = multiline_receiver.index("Item").not_nil!.to_i64
    multiline_receiver_end = multiline_receiver_type + 5
    multiline_receiver_row = [
      multiline_receiver_start, multiline_receiver_start + 5,
      multiline_receiver_type, multiline_receiver_type + 4,
      multiline_receiver_start, multiline_receiver_end,
    ]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      multiline_receiver, [multiline_receiver_row]
    ).should eq([true])
    AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
      multiline_receiver, multiline_receiver_start, multiline_receiver_start + 5,
      multiline_receiver_type, multiline_receiver_type + 4,
      multiline_receiver_start, multiline_receiver_end
    )

    borrowed_receiver_comment = "# value\n.is_a?(Item)"
    comment_receiver_start = borrowed_receiver_comment.index("value").not_nil!.to_i64
    comment_receiver_type = borrowed_receiver_comment.index("Item").not_nil!.to_i64
    comment_receiver_end = comment_receiver_type + 5
    comment_receiver_row = [
      comment_receiver_start, comment_receiver_start + 5,
      comment_receiver_type, comment_receiver_type + 4,
      comment_receiver_start, comment_receiver_end,
    ]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      borrowed_receiver_comment, [comment_receiver_row]
    ).should eq([false])
    comment_receiver_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        borrowed_receiver_comment, comment_receiver_start, comment_receiver_start + 5,
        comment_receiver_type, comment_receiver_type + 4,
        comment_receiver_start, comment_receiver_end
      )
    end
    comment_receiver_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )

    string_geometry = " value\n.is_a?(Item)"
    string_receiver_start = string_geometry.index("value").not_nil!.to_i64
    string_geometry_type = string_geometry.index("Item").not_nil!.to_i64
    string_geometry_end = string_geometry_type + 5
    string_geometry_row = [
      string_receiver_start, string_receiver_start + 5,
      string_geometry_type, string_geometry_type + 4,
      string_receiver_start, string_geometry_end,
    ]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      string_geometry, [string_geometry_row]
    ).should eq([true])
    AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
      string_geometry, string_receiver_start, string_receiver_start + 5,
      string_geometry_type, string_geometry_type + 4,
      string_receiver_start, string_geometry_end
    )

    borrowed_receiver_string = "\"value\n.is_a?(Item)\"\n"
    string_borrow_start = borrowed_receiver_string.index("value").not_nil!.to_i64
    string_borrow_type = borrowed_receiver_string.index("Item").not_nil!.to_i64
    string_borrow_end = string_borrow_type + 5
    string_borrow_row = [
      string_borrow_start, string_borrow_start + 5,
      string_borrow_type, string_borrow_type + 4,
      string_borrow_start, string_borrow_end,
    ]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      borrowed_receiver_string, [string_borrow_row]
    ).should eq([false])
    string_borrow_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        borrowed_receiver_string, string_borrow_start, string_borrow_start + 5,
        string_borrow_type, string_borrow_type + 4,
        string_borrow_start, string_borrow_end
      )
    end
    string_borrow_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )

    comment = "# value.is_a?(Item)\n"
    comment_start = comment.index("value").not_nil!.to_i64
    comment_type = comment.index("Item").not_nil!.to_i64
    comment_end = comment_type + 5
    comment_row = [comment_start, comment_start + 5, comment_type, comment_type + 4,
                   comment_start, comment_end]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(comment, [comment_row]).should eq([false])
    comment_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        comment, comment_start, comment_start + 5,
        comment_type, comment_type + 4, comment_start, comment_end
      )
    end
    comment_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )

    string = "\"value.is_a?(Item)\"\n"
    string_start = string.index("value").not_nil!.to_i64
    string_type = string.index("Item").not_nil!.to_i64
    string_end = string_type + 5
    string_row = [string_start, string_start + 5, string_type, string_type + 4,
                  string_start, string_end]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(string, [string_row]).should eq([false])
    string_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        string, string_start, string_start + 5,
        string_type, string_type + 4, string_start, string_end
      )
    end
    string_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )

    macro_source = "{{ value.is_a?(Item) }}"
    macro_start = macro_source.index("value").not_nil!.to_i64
    macro_type = macro_source.index("Item").not_nil!.to_i64
    macro_end = macro_type + 5
    macro_row = [macro_start, macro_start + 5, macro_type, macro_type + 4,
                 macro_start, macro_end]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(macro_source, [macro_row]).should eq([false])
    macro_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        macro_source, macro_start, macro_start + 5,
        macro_type, macro_type + 4, macro_start, macro_end
      )
    end
    macro_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )

    suffix = "value.is_a?Suffix(Item)"
    suffix_start = suffix.index("value").not_nil!.to_i64
    suffix_type = suffix.index("Item").not_nil!.to_i64
    suffix_end = suffix_type + 5
    suffix_row = [suffix_start, suffix_start + 5, suffix_type, suffix_type + 4,
                  suffix_start, suffix_end]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(suffix, [suffix_row]).should eq([false])
    suffix_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        suffix, suffix_start, suffix_start + 5,
        suffix_type, suffix_type + 4, suffix_start, suffix_end
      )
    end
    suffix_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )

    bare_type = "value.is_a? Item"
    AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
      bare_type, 0_i64, 5_i64, 12_i64, 16_i64, 0_i64, 16_i64
    )

    bare_type_suffix = "value.is_a? ItemSuffix"
    prefix_error = expect_raises(ArgumentError) do
      AdamasV2::IsAPredicateShapeValidatorProbe.validate_fragment!(
        bare_type_suffix, 0_i64, 5_i64, 12_i64, 16_i64, 0_i64, 16_i64
      )
    end
    prefix_error.message.should eq(
      "IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token"
    )
  end

  it "authenticates IsA in interpolation code but not closed string-tail text" do
    source = "class IsAInterpolationSource\n  def check(value)\n    message = \"prefix \#{value.is_a?(Item)} tail value.is_a?(Item)\"\n  end\nend\n"
    result = is_a_shape_parse(source, "interpolation-code-origin")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    String.new(tree.revision.bytes[predicate.span.start_byte.to_i...predicate.span.end_byte.to_i])
      .should eq("value.is_a?(Item)")

    interpolation = tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    tree.resolve(interpolation.children.first).ref.should eq(predicate.ref)

    code_keyword = source.index("is_a?").not_nil!.to_i64
    tail_keyword = source.rindex("is_a?").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.keyword_start_results(
      source, [tail_keyword, code_keyword, tail_keyword]
    ).should eq([false, true, false])

    tail_receiver = source.rindex("value.is_a?").not_nil!.to_i64
    tail_type = source.rindex("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.receiver_start_results(
      source, [tail_receiver]
    ).should eq([false])
    tail_row = [tail_receiver, tail_receiver + 5, tail_type, tail_type + 4,
                tail_receiver, tail_type + 5]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      source, [tail_row]
    ).should eq([false])

    forged_span = AdamasV2::SourceSpan.new(
      tree.revision, predicate.span.start_byte, predicate.span.end_byte + 1
    )
    expect_raises(ArgumentError) do
      is_a_shape_replace(tree, [is_a_shape_copy(predicate, span: forged_span)])
    end

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("is-a-interpolation-foreign", "mem://is-a-shape/interpolation-foreign", "root"),
      tree.revision.bytes
    )
    foreign_span = AdamasV2::SourceSpan.new(
      foreign_revision, predicate.span.start_byte, predicate.span.end_byte
    )
    expect_raises(ArgumentError) do
      is_a_shape_replace(tree, [is_a_shape_copy(predicate, span: foreign_span)])
    end
  end

  it "continues source-origin scanning after character and interpolation prefixes" do
    [
      {"character-prefix", "'x'\nvalue.is_a?(Item)"},
      {"closed-interpolation-prefix", "message = \"prefix \#{name}\"\nvalue.is_a?(Item)"},
    ].each do |label, body|
      result = is_a_shape_parse(is_a_shape_method_source(body), "prefix-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.not_nil!.nodes.count(&.kind.is_a_predicate?).should eq(1)
    end
  end

  it "excludes macro-body IsA spelling and resumes after the macro closes" do
    source = "{{ hidden.is_a?(Item) }}\nvalue.is_a?(Item)"
    macro_keyword = source.index("is_a?").not_nil!.to_i64
    root_keyword = source.rindex("is_a?").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.keyword_start_results(
      source, [root_keyword, macro_keyword, root_keyword]
    ).should eq([true, false, true])
  end

  it "keeps unclosed interpolation source tree-free and unauthorized" do
    source = "message = \"prefix \#{value.is_a?(Item)"
    result = is_a_shape_parse(source, "unclosed-interpolation-origin")
    (result.status.rejected? || result.status.unsupported?).should be_true
    result.tree.should be_nil
  end

  it "authenticates complete instance-variable receiver token starts" do
    plain = "value.is_a?(Item)"
    plain_type = plain.index("Item").not_nil!.to_i64
    plain_end = plain_type + 5
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      plain,
      [[0_i64, 5_i64, plain_type, plain_type + 4, 0_i64, plain_end]],
    ).should eq([true])

    instance = "@value.is_a?(Item)"
    instance_type = instance.index("Item").not_nil!.to_i64
    instance_end = instance_type + 5
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      instance,
      [[0_i64, 6_i64, instance_type, instance_type + 4, 0_i64, instance_end]],
    ).should eq([true])

    # The suffix after the leading '@' is spelling-identical to a Var, but it
    # is not the token boundary of a receiver expression.
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      instance,
      [[1_i64, 6_i64, instance_type, instance_type + 4, 1_i64, instance_end]],
    ).should eq([false])

    class_variable = "@@value.is_a?(Item)"
    class_type = class_variable.index("Item").not_nil!.to_i64
    class_end = class_type + 5
    # Starting at the second '@' must not authenticate a partial @@ token as
    # an instance-variable receiver.
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      class_variable,
      [[1_i64, 7_i64, class_type, class_type + 4, 1_i64, class_end]],
    ).should eq([false])
  end

  it "does not borrow receiver starts from numeric, global, or symbol prefixes" do
    numeric_extension = "1value.is_a?(Item)"
    numeric_type = numeric_extension.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      numeric_extension,
      [[1_i64, 6_i64, numeric_type, numeric_type + 4, 1_i64, numeric_type + 5]],
    ).should eq([false])

    newline_receiver = "1\nvalue.is_a?(Item)"
    newline_type = newline_receiver.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      newline_receiver,
      [[2_i64, 7_i64, newline_type, newline_type + 4, 2_i64, newline_type + 5]],
    ).should eq([true])

    global = "$value.is_a?(Item)"
    global_type = global.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      global,
      [[1_i64, 6_i64, global_type, global_type + 4, 1_i64, global_type + 5]],
    ).should eq([false])

    symbol = ":value.is_a?(Item)"
    symbol_type = symbol.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      symbol,
      [[1_i64, 6_i64, symbol_type, symbol_type + 4, 1_i64, symbol_type + 5]],
    ).should eq([false])

    ordinary = "value.is_a?(Item)"
    ordinary_type = ordinary.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      ordinary,
      [[0_i64, 5_i64, ordinary_type, ordinary_type + 4, 0_i64, ordinary_type + 5]],
    ).should eq([true])

    shorthand = "&.is_a?(Item)"
    shorthand_dot = 1_i64
    shorthand_type = shorthand.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      shorthand,
      [[shorthand_dot, shorthand_dot, shorthand_type, shorthand_type + 4, shorthand_dot, shorthand.bytesize.to_i64]],
    ).should eq([true])
    AdamasV2::IsAPredicateShapeValidatorProbe.receiver_start_results(shorthand, [shorthand_dot]).should eq([false])
    AdamasV2::IsAPredicateShapeValidatorProbe.shorthand_receiver_start_results(shorthand, [shorthand_dot]).should eq([true])

    detached_marker = "& .is_a?(Item)"
    detached_dot = 2_i64
    detached_type = detached_marker.index("Item").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      detached_marker,
      [[detached_dot, detached_dot, detached_type, detached_type + 4, detached_dot, detached_marker.bytesize.to_i64]],
    ).should eq([false])
    AdamasV2::IsAPredicateShapeValidatorProbe.shorthand_receiver_start_results(detached_marker, [detached_dot]).should eq([false])

    # The identifier scanner must not publish the inner is_a? spelling as a
    # method token when it is attached to a numeric literal.
    numeric_keyword = "1is_a?(Item)"
    AdamasV2::IsAPredicateShapeValidatorProbe.keyword_start_results(
      numeric_keyword, [1_i64]
    ).should eq([false])
    ordinary_keyword = ordinary.index("is_a?").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.keyword_start_results(
      ordinary, [ordinary_keyword]
    ).should eq([true])

    # Complete recognized numeric literals followed by a line break do not
    # poison later, independently authored predicate tokens.
    ["1_u64\nvalue.is_a?(Item)", "0x01_u8\nvalue.is_a?(Item)"].each do |numeric_control|
      receiver_start = numeric_control.rindex("value").not_nil!.to_i64
      type_start = numeric_control.rindex("Item").not_nil!.to_i64
      result = AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
        numeric_control,
        [[receiver_start, receiver_start + 5, type_start, type_start + 4,
          receiver_start, type_start + 5]],
      )
      result.should eq([true])
    end

    annotation_then_receiver = "value : Item\nvalue.is_a?(Item)"
    later_receiver = annotation_then_receiver.rindex("value").not_nil!.to_i64
    AdamasV2::IsAPredicateShapeValidatorProbe.receiver_start_results(
      annotation_then_receiver, [0_i64, later_receiver]
    ).should eq([true, true])
  end

  it "does not borrow a later sibling expression path as its type child" do
    source = "value.is_a?(Other) && Item"
    start = 0_i64
    item_start = source.index("Item").not_nil!.to_i64
    predicate_end = source.index(")").not_nil!.to_i64 + 1
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      source,
      [[start, start + 5, item_start, item_start + 4, start, predicate_end]],
    ).should eq([false])
    expect_raises(ArgumentError) do
      is_a_shape_forged_fragment(
        source, "neighbor", start, predicate_end,
        start, start + 5, item_start, item_start + 4, "Item"
      )
    end
  end

  it "rejects a clipped Path child over the prefix of ItemExtra" do
    _source, tree, predicate = is_a_shape_complete_tree("value.is_a?(ItemExtra)")
    target = tree.resolve(predicate.children.last)
    segment = tree.resolve(target.children.first)
    clipped_segment_span = AdamasV2::SourceSpan.new(
      tree.revision, segment.span.start_byte, segment.span.start_byte + 4
    )
    clipped_path_span = AdamasV2::SourceSpan.new(
      tree.revision, target.span.start_byte, target.span.start_byte + 4
    )
    clipped_segment = is_a_shape_copy(segment, span: clipped_segment_span, name: "Item")
    clipped_path = is_a_shape_copy(target, span: clipped_path_span)
    expect_raises(ArgumentError) do
      is_a_shape_replace(tree, [clipped_segment, clipped_path])
    end
  end

  it "rejects foreign-revision spans and foreign-arena refs" do
    _source, tree, predicate = is_a_shape_complete_tree("value.is_a?(Item)")
    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("is-a-shape-foreign", "mem://is-a-shape/foreign", "root"),
      tree.revision.bytes
    )
    foreign_span = AdamasV2::SourceSpan.new(
      foreign_revision, predicate.span.start_byte, predicate.span.end_byte
    )
    expect_raises(ArgumentError) do
      is_a_shape_replace(tree, [is_a_shape_copy(predicate, span: foreign_span)])
    end

    foreign_arena = AdamasV2::ArenaId.create(tree.revision, "foreign-is-a-ref")
    foreign_ref_node = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(foreign_arena, predicate.ref.index), predicate.kind,
      predicate.span, predicate.name, predicate.value, predicate.children,
      predicate.call_form, predicate.name_span, predicate.path_is_absolute,
      predicate.is_struct, predicate.is_abstract, predicate.visibility,
      predicate.end_span, predicate.integer_literal, predicate.block_parameters,
      predicate.header_span
    )
    expect_raises(ArgumentError) { is_a_shape_replace(tree, [foreign_ref_node]) }
  end

  it "keeps malformed and keyword-extension forms Rejected or Unsupported and tree-free" do
    [
      "value.is_a?",
      "value.is_a?()",
      "value.is_a?(Item",
      "value.is_a?(42)",
      "value.is_a?(Item, Other)",
      "value.is_a?x",
      "value.is_a?Suffix(Item)",
    ].each_with_index do |body, index|
      result = is_a_shape_parse(is_a_shape_method_source(body), "malformed-#{index}")
      (result.status.rejected? || result.status.unsupported?).should be_true
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "keeps owner and neighboring type permissions independent" do
    shorthand = is_a_shape_parse(
      "class IsAShapeShorthand\n  def check\n    @values.select(&.is_a?(Item))\n  end\nend\n",
      "shorthand"
    )
    shorthand.status.should eq(AdamasV2::ParseStatus::Complete), shorthand.issue.try(&.message)
    shorthand_tree = shorthand.tree.not_nil!
    shorthand_predicate = shorthand_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    shorthand_tree.resolve(shorthand_predicate.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)

    generic_cast = is_a_shape_parse(
      is_a_shape_method_source("value.as?(Array(Item))"), "generic-cast"
    )
    generic_cast.status.should eq(AdamasV2::ParseStatus::Unsupported)
    generic_cast.tree.should be_nil
  end

  it "keeps unrepresented special type forms tree-free in IsA slots" do
    [
      "value.is_a?(Int32 -> String)",
      "value.is_a?(typeof(value))",
      "value.is_a?(self)",
      "value.is_a?({Int32, String})",
      "value.is_a?(Int32*)",
      "value.is_a?(StaticArray(UInt8, 4))",
      "value.is_a?(Int32.class)",
    ].each_with_index do |body, index|
      result = is_a_shape_parse(is_a_shape_method_source(body), "unmeasured-type-#{index}")
      (result.status.rejected? || result.status.unsupported?).should be_true
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "returns tree-free refusal for nested, cast, and index-read receivers" do
    _grouped_source, grouped_tree, grouped_predicate = is_a_shape_complete_tree("(value).is_a?(Item)")
    grouped_receiver = grouped_tree.resolve(grouped_predicate.children.first)
    grouped_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_receiver.children.size.should eq(1)
    grouped_inner = grouped_tree.resolve(grouped_receiver.children.first)
    grouped_inner.kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    [
      "value.is_a?(Item).is_a?(Other)",
      "value.as?(Item).is_a?(Other)",
      "value[0].is_a?(Item)",
      "(value.as?(Item)).is_a?(Other)",
      "(value[0]).is_a?(Item)",
    ].each_with_index do |body, index|
      result = is_a_shape_parse(is_a_shape_method_source(body), "unmeasured-receiver-#{index}")
      (result.status.rejected? || result.status.unsupported?).should be_true
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "admits a measured ordinary shift before a nominal-method IsAPredicate" do
    source = "class IsAShapeProbe\n  def check(components, path_value, eof)\n" +
             "    components << path_value\n    eof.is_a?(RawByteRange)\n" +
             "  end\nend\n"
    result = is_a_shape_parse(source, "shift-before-is-a")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.any? { |node| node.kind.call? && node.name == "<<" }.should be_true
    tree.nodes.any? { |node| node.kind.is_a_predicate? }.should be_true
  end

  it "keeps heredoc, comment, string, and no-space ShiftLeft source barriers distinct" do
    lookalikes = "# sink <<-TAG fake.is_a?(Fake)\n" +
                 "\"sink <<-'TAG' fake.is_a?(Fake)\"\n" +
                 "components << path_value\neof.is_a?(RawByteRange)"
    receiver = lookalikes.rindex("eof.is_a?").not_nil!.to_i64
    type = lookalikes.rindex("RawByteRange").not_nil!.to_i64
    predicate_end = receiver + "eof.is_a?(RawByteRange)".bytesize.to_i64
    lookalike_row = [
      receiver, receiver + "eof".bytesize.to_i64,
      type, type + "RawByteRange".bytesize.to_i64,
      receiver, predicate_end,
    ]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      lookalikes, [lookalike_row]
    ).should eq([true])

    ["sink <<-TAG\nvalue.is_a?(Item)\nTAG\n", "sink <<-'TAG'\nvalue.is_a?(Item)\nTAG\n"].each do |source|
      receiver = source.index("value").not_nil!.to_i64
      type = source.index("Item").not_nil!.to_i64
      predicate_end = receiver + "value.is_a?(Item)".bytesize.to_i64
      row = [receiver, receiver + "value".bytesize.to_i64,
             type, type + "Item".bytesize.to_i64, receiver, predicate_end]
      AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(source, [row]).should eq([false])
    end

    no_space = "components <<TAG\neof.is_a?(RawByteRange)"
    receiver = no_space.rindex("eof.is_a?").not_nil!.to_i64
    type = no_space.rindex("RawByteRange").not_nil!.to_i64
    predicate_end = receiver + "eof.is_a?(RawByteRange)".bytesize.to_i64
    no_space_row = [receiver, receiver + "eof".bytesize.to_i64,
                    type, type + "RawByteRange".bytesize.to_i64,
                    receiver, predicate_end]
    AdamasV2::IsAPredicateShapeValidatorProbe.source_layout_results(
      no_space, [no_space_row]
    ).should eq([false])

    original, reordered, _predicate_line, line_distance = is_a_shape_shift_statements
    parsed = is_a_shape_parse(original, "bare-shift-prefix-owner-base")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    predicate = tree.nodes.find { |node| node.kind.is_a_predicate? }.not_nil!
    shift = tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
    aggregate = tree.nodes.find do |node|
      node.kind.expressions? && node.children.includes?(predicate.ref) && node.children.includes?(shift.ref)
    end.not_nil!
    span_deltas = Hash(Int32, Int64).new
    is_a_shape_subtree_indices(tree, predicate).each { |index| span_deltas[index] = line_distance }
    is_a_shape_subtree_indices(tree, shift).each { |index| span_deltas[index] = -line_distance }
    reordered_children = Hash(Int32, Array(Int32)).new
    reordered_children[aggregate.ref.index.to_i32] = [shift.ref.index.to_i32, predicate.ref.index.to_i32]
    expect_raises(ArgumentError) do
      is_a_shape_rehome_tree(
        tree, reordered, "bare-shift-prefix-owner", span_deltas,
        Hash(Int32, Int64).new, reordered_children
      )
    end
  end

  it "requires source separators and exact receiver ownership in forged method trees" do
    {
      {"lf", "\n", "\n"},
      {"crlf", "\r\n", "\r\n"},
      {"semicolon", "; ", "\n"},
    }.each do |label, gap, newline|
      valid = is_a_shape_parse(
        is_a_shape_statement_source(gap, newline), "is-a-statement-gap-#{label}"
      )
      valid.status.should eq(AdamasV2::ParseStatus::Complete), valid.issue.try(&.message)
      valid.tree.not_nil!.nodes.any? { |node| node.kind.is_a_predicate? }.should be_true
    end

    source = is_a_shape_statement_source("\n")
    parsed = is_a_shape_parse(source, "is-a-forged-gap-base")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    horizontal_gap = source.sub("    left\n    right", "    left     right")
    horizontal_gap.should_not eq(source)
    horizontal_gap.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      is_a_shape_rehome_tree(
        tree, horizontal_gap, "horizontal-only-expression-gap",
        Hash(Int32, Int64).new, Hash(Int32, Int64).new,
        Hash(Int32, Array(Int32)).new
      )
    end

    shifted_gap = source.sub(
      "    left\n    right.is_a?(Target)",
      "    left << right.is_a?(Target) "
    )
    shifted_gap.should_not eq(source)
    shifted_gap.bytesize.should eq(source.bytesize)
    predicate = tree.nodes.find { |node| node.kind.is_a_predicate? }.not_nil!
    aggregate = tree.nodes.find do |node|
      node.kind.expressions? && node.children.includes?(predicate.ref)
    end.not_nil!
    method_body = tree.nodes.find { |node| node.kind.method_body? }.not_nil!
    predicate_deltas = Hash(Int32, Int64).new
    is_a_shape_subtree_indices(tree, predicate).each { |index| predicate_deltas[index] = -1_i64 }
    end_deltas = {aggregate.ref.index.to_i32 => -1_i64, method_body.ref.index.to_i32 => -1_i64}
    expect_raises(ArgumentError) do
      is_a_shape_rehome_tree(
        tree, shifted_gap, "shift-expression-in-expression-gap", predicate_deltas,
        end_deltas, Hash(Int32, Array(Int32)).new
      )
    end

    grouped_source = "class IsAShapeProbe\n  def check(left, right)\n" +
                     "    (right.is_a?(Target))\n  end\nend\n"
    grouped_parse = is_a_shape_parse(grouped_source, "is-a-grouped-gap-base")
    grouped_parse.status.should eq(AdamasV2::ParseStatus::Complete), grouped_parse.issue.try(&.message)
    grouped_tree = grouped_parse.tree.not_nil!
    grouped_predicate = grouped_tree.nodes.find { |node| node.kind.is_a_predicate? }.not_nil!
    grouped_receiver = grouped_tree.resolve(grouped_predicate.children.first)
    insertion = grouped_receiver.span.start_byte + 1
    inserted_source = grouped_source.byte_slice(0, insertion.to_i) + "left << " +
                      grouped_source.byte_slice(insertion.to_i, grouped_source.bytesize - insertion.to_i)
    expect_raises(ArgumentError) do
      is_a_shape_rehome_after_insertion(
        grouped_tree, inserted_source, "grouped-shift-expression-gap", insertion, 8_i64
      )
    end

    direct_source = "class IsAShapeProbe\n  def check(left, right)\n" +
                    "    right.is_a?(Target)\n  end\nend\n"
    direct_parse = is_a_shape_parse(direct_source, "is-a-var-span-base")
    direct_parse.status.should eq(AdamasV2::ParseStatus::Complete), direct_parse.issue.try(&.message)
    direct_tree = direct_parse.tree.not_nil!
    direct_predicate = direct_tree.nodes.find { |node| node.kind.is_a_predicate? }.not_nil!
    direct_receiver = direct_tree.resolve(direct_predicate.children.first)
    direct_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    direct_insertion = direct_receiver.span.start_byte
    direct_inserted = direct_source.byte_slice(0, direct_insertion.to_i) + "left << " +
                      direct_source.byte_slice(direct_insertion.to_i,
                        direct_source.bytesize - direct_insertion.to_i)
    expect_raises(ArgumentError) do
      is_a_shape_rehome_after_insertion(
        direct_tree, direct_inserted, "widened-is-a-var-receiver", direct_insertion, 8_i64
      )
    end
  end

  it "rejects a shift hidden inside a grouped Var receiver" do
    source = "class IsAShapeProbe\n  def check(left, right)\n" +
             "    (right).is_a?(Target)\n  end\nend\n"
    parsed = is_a_shape_parse(source, "grouped-var-receiver-base")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    predicate = tree.nodes.find { |node| node.kind.is_a_predicate? }.not_nil!
    receiver = tree.resolve(predicate.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    insertion = receiver.span.start_byte + 1
    inserted_source = source.byte_slice(0, insertion.to_i) + "left << " +
                      source.byte_slice(insertion.to_i, source.bytesize - insertion.to_i)
    expect_raises(ArgumentError) do
      is_a_shape_rehome_after_insertion(
        tree, inserted_source, "grouped-widened-var-receiver", insertion, 8_i64
      )
    end
  end

  it "keeps statement-list ownership direct while admitting predicates inside a method If expression" do
    source = is_a_shape_method_source("result = value.is_a?(Item)\nresult")
    positive = is_a_shape_parse(source, "direct-method-aggregate")
    positive.status.should eq(AdamasV2::ParseStatus::Complete), positive.issue.try(&.message)
    tree = positive.tree.not_nil!
    predicate = tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!
    method_body = tree.nodes.find { |node| node.kind.to_s == "MethodBody" }.not_nil!
    method_body.children.size.should eq(1)
    aggregate = tree.resolve(method_body.children.first)
    aggregate.kind.to_s.should eq("Expressions")
    aggregate.children.size.should eq(2)
    assignment = tree.resolve(aggregate.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    tree.resolve(assignment.children.last).ref.should eq(predicate.ref)

    nested_source = "class IsAShapeProbe\n  def check(value)\n    if value\n  other.is_a?(Item)\n  false\nelse\n  false\nend\n  end\nend\n"
    nested = is_a_shape_parse(nested_source, "nested-if-owner")
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    nested_predicate = nested_tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!
    predicate_start = nested_source.index("other.is_a?(Item)").not_nil!.to_i64
    nested_predicate.span.start_byte.should eq(predicate_start)
    nested_predicate.span.end_byte.should eq(predicate_start + "other.is_a?(Item)".bytesize.to_i64)
    String.new(nested_tree.revision.bytes[nested_predicate.span.start_byte.to_i...nested_predicate.span.end_byte.to_i]).should eq("other.is_a?(Item)")
    predicate_parent = nested_tree.nodes.find { |node| node.children.includes?(nested_predicate.ref) }.not_nil!
    predicate_parent.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    predicate_parent.children.index(nested_predicate.ref).should eq(0)
    conditional = nested_tree.nodes.find do |node|
      node.kind.if? && node.children.includes?(predicate_parent.ref)
    end.not_nil!
    nested_tree.nodes.any? do |node|
      node.kind.method_body? && node.children.includes?(conditional.ref)
    end.should be_true
  end

  it "keeps the measured nullable target layout and rejects a multiline suffix tree-free" do
    same_line = is_a_shape_parse(
      is_a_shape_method_source("value.is_a?(Item?)"), "nullable-same-line"
    )
    same_line.status.should eq(AdamasV2::ParseStatus::Complete), same_line.issue.try(&.message)
    same_line.tree.not_nil!.nodes.any?(&.kind.nilable_type?).should be_true

    multiline = is_a_shape_parse(
      is_a_shape_method_source("value.is_a?(\nItem\n?\n)"), "nullable-multiline-gap"
    )
    (multiline.status.rejected? || multiline.status.unsupported?).should be_true
    multiline.tree.should be_nil
    multiline.issue.should_not be_nil
  end
end
