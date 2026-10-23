require "../spec_helper"
require "../../src/adamas_v2"

private class IncludeGenericIntegrityTreeBuilder
  @revision : AdamasV2::SourceRevision
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode) = [] of AdamasV2::SyntaxNode

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("include-generic-integrity", "mem://include-generic-integrity/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "include-generic-integrity-manual-tree")
  end

  def build(target_text : String) : AdamasV2::SyntaxTree
    class_start = @source.index("class").not_nil!.to_i64
    class_name_start = @source.index("Cell").not_nil!.to_i64
    include_start = @source.index("include").not_nil!.to_i64
    target_start = include_start + "include ".bytesize.to_i64
    end_start = @source.rindex("end").not_nil!.to_i64
    target_end = target_start + target_text.bytesize.to_i64

    @source.byte_slice(target_start.to_i32, target_text.bytesize).should eq(target_text)

    include_span = span(include_start, target_end)
    target = path(target_text, target_start)
    include_node = append(AdamasV2::SyntaxNodeKind::Include, include_span, [target])
    body = append(AdamasV2::SyntaxNodeKind::NominalBody, include_span, [include_node])
    owner_name = path("Cell", class_name_start)
    owner = append(
      AdamasV2::SyntaxNodeKind::ClassDef,
      span(class_start, end_start + "end".bytesize.to_i64),
      [owner_name, body],
      end_span: span(end_start, end_start + "end".bytesize.to_i64)
    )

    AdamasV2::SyntaxTree.new(@revision, @arena, owner, @nodes)
  end

  private def span(start_byte : Int64, end_byte : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte, end_byte)
  end

  private def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, nil, children, nil, nil, false, false, false, nil, end_span
    )
    ref
  end

  private def path(spelling : String, start_byte : Int64) : AdamasV2::NodeRef
    node_span = span(start_byte, start_byte + spelling.bytesize.to_i64)
    segment = append(AdamasV2::SyntaxNodeKind::PathSegment, node_span, name: spelling)
    append(AdamasV2::SyntaxNodeKind::Path, node_span, [segment])
  end
end

describe "Include generic suffix ownership" do
  it "accepts a simple Path include through the source-authentic fixture" do
    source = "class Cell\n  include Lockable\nend\n"
    tree = IncludeGenericIntegrityTreeBuilder.new(source, "simple-path-control").build("Lockable")

    tree.resolve(tree.root).kind.class_def?.should be_true
    include_node = tree.nodes.find { |node| node.kind.to_s == "Include" }.not_nil!
    target = tree.resolve(include_node.children.first)
    target.kind.path?.should be_true
    source.byte_slice(include_node.span.start_byte.to_i32, (include_node.span.end_byte - include_node.span.start_byte).to_i32)
      .should eq("include Lockable")
  end

  it "rejects a Path-only Include that leaves a generic suffix outside its owned span" do
    source = "class Cell\n  include Lockable(Int32)\nend\n"

    error = expect_raises(ArgumentError) do
      IncludeGenericIntegrityTreeBuilder.new(source, "omitted-generic-suffix").build("Lockable")
    end
    error.message.not_nil!.should contain("Include owner rejected the source or declaration corridor")
  end
end
