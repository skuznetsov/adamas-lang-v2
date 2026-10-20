require "../spec_helper"

private def direct_self_case_owner_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("direct-self-case-owner-spec", "mem://direct-self-case-owner/donor", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def direct_self_case_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  insertion_byte : Int64,
  inserted_bytes : Int64,
) : AdamasV2::SourceSpan
  start_byte = span.start_byte >= insertion_byte ? span.start_byte + inserted_bytes : span.start_byte
  end_byte = span.end_byte >= insertion_byte ? span.end_byte + inserted_bytes : span.end_byte
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def direct_self_case_promote_receiver_method(tree : AdamasV2::SyntaxTree, method_name : String) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  method = nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
  method_index = method.ref.index.to_i32
  source = String.new(tree.revision.bytes)
  definition = "def #{method_name}"
  insertion_byte = source.index(definition).not_nil!.to_i32 + 4
  new_source = source.byte_slice(0, insertion_byte) + "self." + source.byte_slice(insertion_byte, source.bytesize - insertion_byte)
  new_revision = AdamasV2::SourceRevision.capture(tree.revision.unit, new_source.to_slice)
  new_arena = AdamasV2::ArenaId.create(new_revision, "direct-self-case-owner-forgery")
  receiver_ref = AdamasV2::NodeRef.new(new_arena, method_index.to_i64)
  receiver_span = AdamasV2::SourceSpan.new(new_revision, insertion_byte.to_i64, insertion_byte.to_i64 + 4_i64)

  remap_ref = ->(old_ref : AdamasV2::NodeRef) do
    index = old_ref.index
    index += 1_i64 if index >= method_index.to_i64
    AdamasV2::NodeRef.new(new_arena, index)
  end

  forged_nodes = [] of AdamasV2::SyntaxNode
  nodes.each_with_index do |node, old_index|
    if old_index == method_index
      forged_nodes << AdamasV2::SyntaxNode.new(
        receiver_ref,
        AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
        receiver_span,
        nil,
        "self",
        [] of AdamasV2::NodeRef
      )
    end

    mapped_index = old_index.to_i64 + (old_index >= method_index ? 1_i64 : 0_i64)
    mapped_ref = AdamasV2::NodeRef.new(new_arena, mapped_index)
    mapped_children = node.children.map { |child| remap_ref.call(child) }
    if old_index == method_index
      mapped_children = [receiver_ref] + mapped_children
    end
    mapped_span = direct_self_case_shift_span(node.span, new_revision, insertion_byte.to_i64, 5_i64)
    mapped_name_span = node.name_span.try { |span| direct_self_case_shift_span(span, new_revision, insertion_byte.to_i64, 5_i64) }
    mapped_end_span = node.end_span.try { |span| direct_self_case_shift_span(span, new_revision, insertion_byte.to_i64, 5_i64) }
    mapped_header_span = node.header_span.try { |span| direct_self_case_shift_span(span, new_revision, insertion_byte.to_i64, 5_i64) }
    mapped_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        direct_self_case_shift_span(parameter.name_span, new_revision, insertion_byte.to_i64, 5_i64)
      )
    end
    forged_nodes << AdamasV2::SyntaxNode.new(
      mapped_ref,
      node.kind,
      mapped_span,
      node.name,
      node.value,
      mapped_children,
      node.call_form,
      mapped_name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      mapped_end_span,
      node.integer_literal,
      mapped_parameters,
      mapped_header_span
    )
  end

  root_index = tree.root.index + (tree.root.index >= method_index.to_i64 ? 1_i64 : 0_i64)
  AdamasV2::SyntaxTree.new(new_revision, new_arena, AdamasV2::NodeRef.new(new_arena, root_index), forged_nodes)
end

private def direct_self_case_owner_source_at(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes).byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def direct_self_case_owner_assert_promoted_control_case(
  tree : AdamasV2::SyntaxTree,
  control_kind : AdamasV2::SyntaxNodeKind,
) : Nil
  promoted = direct_self_case_promote_receiver_method(tree, "route")
  method = promoted.nodes.find { |node| node.kind.method_def? && node.name == "route" }.not_nil!
  method.children.size.should eq(3)
  promoted.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  cases = promoted.nodes.select(&.kind.case?).sort_by(&.span.start_byte)
  cases.size.should eq(2)

  outer = cases.first
  arm = promoted.resolve(outer.children[1])
  arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
  body = promoted.resolve(arm.children[1])
  body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
  body.children.size.should eq(1)
  control = promoted.resolve(body.children.first)
  control.kind.should eq(control_kind)
  nested = promoted.resolve(control.children[1])
  nested.ref.should eq(cases.last.ref)

  cases.each do |case_node|
    direct_self_case_owner_source_at(promoted, case_node.span).should start_with("case value")
    ending = case_node.end_span.not_nil!
    direct_self_case_owner_source_at(promoted, ending).should eq("end")
    case_node.span.end_byte.should eq(ending.end_byte)
  end
end

describe "direct-self Case owner and arena lookup guards" do
  it "admits a receiver Case nested beneath an If in a Case arm" do
    source = <<-CRYSTAL
      class DirectSelfCaseOwnerProbe
        def route(value : Int32) : Int32
          case value
          when 0
            if value == 1
              case value
              when 2
                2
              else
                0
              end
            end
          else
            0
          end
        end
      end
      CRYSTAL

    parsed = direct_self_case_owner_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    direct_self_case_owner_assert_promoted_control_case(
      parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::If
    )
  end

  it "admits a receiver Case nested beneath an Unless in a Case arm" do
    source = <<-CRYSTAL
      class DirectSelfCaseOwnerProbe
        def route(value : Int32) : Int32
          case value
          when 0
            unless value == 1
              case value
              when 2
                2
              else
                0
              end
            end
          else
            0
          end
        end
      end
      CRYSTAL

    parsed = direct_self_case_owner_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    direct_self_case_owner_assert_promoted_control_case(
      parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::Unless
    )
  end

  it "authenticates one-node lookup handles before indexing the arena" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("direct-self-case-owner-spec", "mem://direct-self-case-owner/arena", "root"),
      "".to_slice
    )
    arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    point = AdamasV2::SourceSpan.new(revision, 0_i64, 0_i64)
    valid = arena.append(AdamasV2::SyntaxNodeKind::Nop, point)
    arena.node_for(valid).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)

    foreign_arena = AdamasV2::ArenaId.create(revision, "foreign-case-owner-arena")
    foreign = AdamasV2::NodeRef.new(foreign_arena, valid.index)
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) { arena.node_for(foreign) }

    out_of_range = AdamasV2::NodeRef.new(arena.arena_id, 1_i64)
    expect_raises(AdamasV2::NodeRef::InvalidIndexError) { arena.node_for(out_of_range) }
  end
end
