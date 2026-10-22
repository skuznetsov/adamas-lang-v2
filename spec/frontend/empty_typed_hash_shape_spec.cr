require "../spec_helper"

private class EmptyTypedHashShapeBuilder
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId
  @source : String
  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("empty-typed-hash-shape", "mem://empty-typed-hash-shape/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "empty-typed-hash-shape")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(start_byte : Int32, end_byte : Int32) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte.to_i64, end_byte.to_i64)
  end

  def occurrence(text : String) : AdamasV2::SourceSpan
    start_byte = @source.index(text).not_nil!
    span(start_byte, start_byte + text.bytesize)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(ref, kind, node_span, name, nil, children)
    ref
  end

  def path(name : String) : AdamasV2::NodeRef
    path_span = occurrence(name)
    segment = append(AdamasV2::SyntaxNodeKind::PathSegment, path_span, name: name)
    append(AdamasV2::SyntaxNodeKind::Path, path_span, [segment])
  end

  def finish_hash(
    key_name : String = "Key",
    value_name : String = "Value",
    opening_start_byte : Int32? = nil,
    child_shape : Symbol = :ordered,
    hash_name : String? = nil,
    hash_end_byte : Int32? = nil,
  ) : AdamasV2::SyntaxTree
    key = path(key_name)
    children = [key] of AdamasV2::NodeRef
    last_child_span = @nodes[key.index.to_i32].span
    unless child_shape == :missing
      value = path(value_name)
      last_child_span = @nodes[value.index.to_i32].span
      case child_shape
      when :ordered
        children << value
      when :swapped
        children = [value, key]
      when :extra
        extra = path("Extra")
        children << value
        children << extra
        last_child_span = @nodes[extra.index.to_i32].span
      else
        raise ArgumentError.new("unknown synthetic child shape")
      end
    end
    opening = opening_start_byte || @source.index("{").not_nil!
    hash = append(
      AdamasV2::SyntaxNodeKind::HashLiteral,
      span(opening, hash_end_byte || last_child_span.end_byte.to_i32),
      children,
      name: hash_name,
    )
    AdamasV2::SyntaxTree.new(@revision, @arena, hash, @nodes)
  end
end

describe "empty typed HashLiteral shape" do
  it "accepts the measured same-line horizontal layouts" do
    {
      "{} of Key => Value",
      "{ } of Key => Value",
      "{}  of  Key  =>  Value",
      "{} of Key=>Value",
      "{}of Key => Value",
      "{\t}\tof\tKey\t=>\tValue",
    }.each_with_index do |source, index|
      tree = EmptyTypedHashShapeBuilder.new(source, "horizontal-#{index}").finish_hash
      tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::HashLiteral)
    end
  end

  it "rejects a complete hash-shaped fragment borrowed from a line comment" do
    error = expect_raises(ArgumentError) do
      EmptyTypedHashShapeBuilder.new("# {} of Key => Value\n", "comment-borrow").finish_hash
    end
    error.message.not_nil!.should contain("source-owned braces")
  end

  it "rejects a complete hash-shaped fragment borrowed from a plain string" do
    error = expect_raises(ArgumentError) do
      EmptyTypedHashShapeBuilder.new("\"{} of Key => Value\"\n", "string-borrow").finish_hash
    end
    error.message.not_nil!.should contain("source-owned braces")
  end

  it "resumes indexing after comments and plain strings" do
    source = "# ignored { }\n\"ignored { }\"\n{} of Key => Value"
    tree = EmptyTypedHashShapeBuilder.new(source, "after-comment-string").finish_hash(
      opening_start_byte: source.rindex("{").not_nil!
    )
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::HashLiteral)
  end

  it "rejects hash-shaped bytes inside interpolated string text and percent strings" do
    interpolated = "\"{} of Key => Value " + "#" + "{value}" + "\""
    percent = "%q({} of Key => Value)"
    {
      {interpolated, "interpolation"},
      {percent, "percent-string"},
    }.each do |source, label|
      opening = source.index("{} of").not_nil!
      error = expect_raises(ArgumentError) do
        EmptyTypedHashShapeBuilder.new(source, label).finish_hash(opening_start_byte: opening)
      end
      error.message.not_nil!.should contain("source-owned braces")
    end
  end

  it "rejects hash-shaped bytes inside heredoc and macro bodies" do
    heredoc = "x = <<-TAG\n{} of Key => Value\nTAG\n"
    macro_source = "{{ {} of Key => Value }}"
    {
      {heredoc, "heredoc"},
      {macro_source, "macro"},
    }.each do |source, label|
      opening = source.index("{} of").not_nil!
      error = expect_raises(ArgumentError) do
        EmptyTypedHashShapeBuilder.new(source, label).finish_hash(opening_start_byte: opening)
      end
      error.message.not_nil!.should contain("source-owned braces")
    end
  end

  it "does not admit newline-separated markers" do
    error = expect_raises(ArgumentError) do
      EmptyTypedHashShapeBuilder.new("{}\nof Key => Value", "newline-gap").finish_hash
    end
    error.message.not_nil!.should contain("source-owned braces")
  end

  it "rejects a Path span that ends inside an identifier token" do
    error = expect_raises(ArgumentError) do
      EmptyTypedHashShapeBuilder.new("{} of Key => ValueSuffix", "path-prefix").finish_hash(
        value_name: "Value"
      )
    end
    error.message.not_nil!.should contain("source-owned braces")
  end

  it "rejects missing, reordered, extra, named, and widened HashLiteral shapes" do
    cases = [
      {"{} of Key => Value", "missing", :missing, nil.as(String?), nil.as(Int32?)},
      {"{} of Key => Value", "swapped", :swapped, nil.as(String?), nil.as(Int32?)},
      {"{} of Key => Value Extra", "extra", :extra, nil.as(String?), nil.as(Int32?)},
      {"{} of Key => Value", "named", :ordered, "forged".as(String?), nil.as(Int32?)},
      {"{} of Key => Value ", "widened", :ordered, nil.as(String?), "{} of Key => Value ".bytesize},
    ]

    cases.each do |source, label, child_shape, hash_name, hash_end_byte|
      expect_raises(ArgumentError) do
        EmptyTypedHashShapeBuilder.new(source, label).finish_hash(
          child_shape: child_shape,
          hash_name: hash_name,
          hash_end_byte: hash_end_byte,
        )
      end
    end
  end
end
