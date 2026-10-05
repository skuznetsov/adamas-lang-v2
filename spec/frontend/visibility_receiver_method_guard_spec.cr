require "../spec_helper"

private def visibility_receiver_method_guard_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-receiver-method-guard", "mem://visibility-receiver-method-guard/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def visibility_receiver_method_guard_span(
  revision : AdamasV2::SourceRevision,
  start_byte : Int64,
  end_byte : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def visibility_receiver_method_guard_clone(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  root_ref : AdamasV2::NodeRef? = nil,
  method_start_delta : Int64 = 0_i64,
  receiver_start_delta : Int64 = 0_i64,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "visibility-receiver-method-guard-#{label}")

  selected = Array(Bool).new(tree.nodes.size, root_ref.nil?)
  if root = root_ref
    selected.fill(false)
    pending = [root.index.to_i32]
    until pending.empty?
      index = pending.pop
      next if selected[index]
      selected[index] = true
      tree.nodes[index].children.each { |child| pending << child.index.to_i32 }
    end
  end

  refs = Array(AdamasV2::NodeRef?).new(tree.nodes.size, nil)
  nodes = [] of AdamasV2::SyntaxNode
  tree.nodes.each_with_index do |node, old_index|
    next unless selected[old_index]

    mapped_children = node.children.map { |child| refs[child.index.to_i32].not_nil! }
    new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    shift_node = if node.kind.method_def? && method_start_delta != 0 && node.span.start_byte == tree.nodes.find(&.kind.method_def?).not_nil!.span.start_byte
                   method_start_delta
                 elsif node.kind.method_self_receiver? && receiver_start_delta != 0
                   receiver_start_delta
                 else
                   0_i64
                 end
    mapped_span = visibility_receiver_method_guard_span(
      revision,
      node.span.start_byte + shift_node,
      node.span.end_byte + (node.kind.method_self_receiver? ? receiver_start_delta : 0_i64)
    )
    nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      node.kind,
      mapped_span,
      node.name,
      node.value,
      mapped_children,
      node.call_form,
      node.name_span.try { |span| visibility_receiver_method_guard_span(revision, span.start_byte, span.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| visibility_receiver_method_guard_span(revision, span.start_byte, span.end_byte) },
      node.integer_literal
    )
    refs[old_index] = new_ref
  end

  new_root = refs[(root_ref || tree.root).index.to_i32].not_nil!
  AdamasV2::SyntaxTree.new(revision, arena, new_root, nodes)
end

private def visibility_receiver_method_guard_assert_build_rejected(
  message : String,
  &build : -> AdamasV2::SyntaxTree
) : Nil
  error = expect_raises(ArgumentError) do
    build.call
  end
  error.message.should eq(message)
end

private def visibility_receiver_method_guard_tree_with_source_mutation(
  source : String,
  mutated : String,
  label : String,
  method_start_delta : Int64 = 0_i64,
  receiver_start_delta : Int64 = 0_i64,
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(mutated.bytesize)
  donor = visibility_receiver_method_guard_parse(source, "#{label}-donor")
  donor.status.should eq(AdamasV2::ParseStatus::Complete), donor.issue.try(&.message)
  tree = donor.tree.not_nil!
  visibility_receiver_method_guard_clone(
    tree,
    mutated,
    label,
    method_start_delta: method_start_delta,
    receiver_start_delta: receiver_start_delta
  )
end

describe "visibility-wrapped receiver owner guards" do
  it "rejects a source-authentic visibility wrapper transplanted out of its nominal owner" do
    source = "class Box\n  private def self.issue : Int32\n  end\nend\n"
    donor = visibility_receiver_method_guard_parse(source, "transplant-donor")
    donor.status.should eq(AdamasV2::ParseStatus::Complete), donor.issue.try(&.message)
    tree = donor.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!

    visibility_receiver_method_guard_assert_build_rejected(
      "visibility-wrapped receiver MethodDef must be a direct NominalBody member"
    ) do
      visibility_receiver_method_guard_clone(
        tree,
        source,
        "transplanted-wrapper",
        root_ref: wrapper.ref
      )
    end
  end

  it "rejects a newline between private and def in an otherwise valid donor tree" do
    source = "class Box\n  private def self.issue : Int32\n  end\nend\n"
    mutated = source.sub("private def", "private\ndef")
    visibility_receiver_method_guard_assert_build_rejected(
      "visibility-wrapped receiver MethodDef requires a nonempty horizontal-only keyword gap"
    ) do
      visibility_receiver_method_guard_tree_with_source_mutation(source, mutated, "visibility-newline")
    end
  end

  it "rejects a missing private-to-def separator even when the removed byte is relocated" do
    source = "class Box\n  private def self.issue : Int32\n  end\nend\n"
    mutated = source.sub("private def self", "privatedef  self")
    method_start = source.index("def self").not_nil!.to_i64
    visibility_receiver_method_guard_assert_build_rejected(
      "visibility-wrapped receiver MethodDef requires a source-matching private/protected keyword"
    ) do
      visibility_receiver_method_guard_tree_with_source_mutation(
        source,
        mutated,
        "visibility-zero-gap",
        method_start_delta: -1_i64
      )
    end
  end

  it "rejects a missing def-to-self separator even when trivia is relocated before the method dot" do
    source = "class Box\n  private def self.issue : Int32\n  end\nend\n"
    mutated = source.sub("def self.", "defself .")
    receiver_start = source.index("self", source.index("def self").not_nil!.to_i + 3).not_nil!.to_i64
    visibility_receiver_method_guard_assert_build_rejected(
      "visibility-wrapped receiver MethodDef requires a source-matching def keyword"
    ) do
      visibility_receiver_method_guard_tree_with_source_mutation(
        source,
        mutated,
        "def-self-zero-gap",
        receiver_start_delta: -1_i64
      )
    end
  end
end
