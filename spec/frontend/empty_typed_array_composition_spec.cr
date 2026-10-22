require "../spec_helper"

private def empty_typed_array_composition_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-composition", "mem://empty-typed-array-composition/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def empty_typed_array_composition_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def empty_typed_array_composition_assert_array(
  revision : AdamasV2::SourceRevision,
  tree : AdamasV2::SyntaxTree,
) : AdamasV2::SyntaxNode
  arrays = tree.nodes.select(&.kind.array_literal?)
  arrays.size.should eq(1)

  array = arrays.first
  array.span.validate_for!(revision)
  empty_typed_array_composition_text(revision, array.span).should eq("[] of Item")
  array.children.size.should eq(1)

  path = tree.resolve(array.children.first)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.span.validate_for!(revision)
  empty_typed_array_composition_text(revision, path.span).should eq("Item")
  path.children.size.should eq(1)

  segment = tree.resolve(path.children.first)
  segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
  segment.name.should eq("Item")
  array
end

private def empty_typed_array_composition_publish_fragment(
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-composition", "mem://empty-typed-array-composition/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "empty-array-fragment-#{label}")
  array_start = source.index("[] of Item").not_nil!.to_i64
  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  array_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  type_start = array_start + "[] of ".bytesize.to_i64
  finish = array_start + "[] of Item".bytesize.to_i64

  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    AdamasV2::SourceSpan.new(revision, type_start, finish),
    "Item",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    AdamasV2::SourceSpan.new(revision, type_start, finish),
    nil,
    nil,
    [segment_ref]
  )
  array = AdamasV2::SyntaxNode.new(
    array_ref,
    AdamasV2::SyntaxNodeKind::ArrayLiteral,
    AdamasV2::SourceSpan.new(revision, array_start, finish),
    nil,
    nil,
    [path_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, array_ref, [segment, path, array])
end

private def empty_typed_array_composition_fragment_nodes(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  ref_base : Int64,
  array_start : Int64,
) : {AdamasV2::SyntaxNode, AdamasV2::SyntaxNode, AdamasV2::SyntaxNode}
  segment_ref = AdamasV2::NodeRef.new(arena, ref_base)
  path_ref = AdamasV2::NodeRef.new(arena, ref_base + 1_i64)
  array_ref = AdamasV2::NodeRef.new(arena, ref_base + 2_i64)
  type_start = array_start + "[] of ".bytesize.to_i64
  finish = array_start + "[] of Item".bytesize.to_i64

  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    AdamasV2::SourceSpan.new(revision, type_start, finish),
    "Item",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    AdamasV2::SourceSpan.new(revision, type_start, finish),
    nil,
    nil,
    [segment_ref]
  )
  array = AdamasV2::SyntaxNode.new(
    array_ref,
    AdamasV2::SyntaxNodeKind::ArrayLiteral,
    AdamasV2::SourceSpan.new(revision, array_start, finish),
    nil,
    nil,
    [path_ref]
  )
  {segment, path, array}
end

describe "empty typed array composition after earlier source forms" do
  it "accepts the ordinary [] of Item atom with a source-backed Path child" do
    source = <<-CRYSTAL
      class EmptyTypedArrayCompositionBaseline
        def value
          [] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "baseline")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    empty_typed_array_composition_assert_array(revision, result.tree.not_nil!)
  end

  it "keeps the later [] of Item atom and floor-division Call after a legal expression" do
    source = <<-CRYSTAL
      class EmptyTypedArrayCompositionAfterDivision
        def quotient : Int32
          4 // 2
        end

        def value
          [] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "after-division")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    empty_typed_array_composition_assert_array(revision, tree)
    division = tree.nodes.find { |node| node.kind.call? && node.name == "//" }.not_nil!
    empty_typed_array_composition_text(revision, division.span).should eq("4 // 2")
  end

  it "keeps the later [] of Item atom and CharLiteral after a legal character literal" do
    source = <<-CRYSTAL
      class EmptyTypedArrayCompositionAfterCharacter
        def character : Char
          '{'
        end

        def value
          [] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "after-character")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    empty_typed_array_composition_assert_array(revision, tree)
    character = tree.nodes.find { |node| node.kind.to_s == "CharLiteral" }.not_nil!
    empty_typed_array_composition_text(revision, character.span).should eq("'{'")
  end

  it "keeps the later array after a plain string and a comment containing matching text" do
    source = <<-CRYSTAL
      class EmptyTypedArrayCompositionAfterPlainForms
        def label : String
          "plain string before the array"
        end

        # [] of Item is comment text, not an array node.
        def value
          [] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "after-plain-forms")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    empty_typed_array_composition_assert_array(revision, result.tree.not_nil!)
  end

  it "preserves a parsed index and empty typed hash before the later array" do
    source = <<-CRYSTAL
      class EmptyTypedArrayCompositionAfterIndexAndHash
        def value(items : Array)
          items[0]
          {} of Item => Item
          [] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "after-index-and-hash")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    empty_typed_array_composition_assert_array(revision, tree)

    index_read = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read?) == true
    end.not_nil!
    empty_typed_array_composition_text(revision, index_read.span).should eq("items[0]")

    hash = tree.nodes.find { |node| node.kind.to_s == "HashLiteral" }.not_nil!
    empty_typed_array_composition_text(revision, hash.span).should eq("{} of Item => Item")
  end

  it "accepts an adjacent empty typed array in a named argument" do
    source = <<-CRYSTAL
      class Example
        def value
          collect(items:[] of Item)
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "adjacent-named-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    empty_typed_array_composition_assert_array(revision, tree)
    tree.nodes.any? { |node| node.kind.call? && node.name == "collect" }.should be_true
  end

  it "accepts an empty typed array in a spaced named argument control" do
    source = <<-CRYSTAL
      class Example
        def value
          collect(items: [] of Item)
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "spaced-named-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    empty_typed_array_composition_assert_array(revision, tree)
    tree.nodes.any? { |node| node.kind.call? && node.name == "collect" }.should be_true
  end

  it "reports an adjacent ternary array spelling without publishing a tree" do
    source = <<-CRYSTAL
      class Example
        def value
          true ? 1:[] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "adjacent-ternary")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.issue.should_not be_nil
    result.tree.should be_nil
  end

  it "reports Pin-invalid whitespace before a named-argument colon without publishing a tree" do
    source = <<-CRYSTAL
      class Example
        def value
          collect(items :[] of Item)
        end
      end
      CRYSTAL

    _, result = empty_typed_array_composition_parse(source, "spaced-before-named-colon")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.issue.should_not be_nil
    result.tree.should be_nil
  end

  it "accepts an empty typed array in a spaced ternary branch control" do
    source = <<-CRYSTAL
      class Example
        def value
          true ? 1 : [] of Item
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_composition_parse(source, "spaced-ternary")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    empty_typed_array_composition_assert_array(revision, result.tree.not_nil!)
  end

  it "authenticates lexical prefix fragments without asserting parser grammar admission" do
    prefixes = [
      {"ternary", "true ? 1 : 2\n"},
      {"index", "items[0]\n"},
      {"brace-block", "loop { 1 }\n"},
      {"method-result-union", "def earlier : Int32 | Nil\n  1\nend\n"},
      {"nilable-annotation", "def earlier(item : Item?)\nend\n"},
      {"nilable-index", "items[0]?\n"},
      {"empty-typed-hash", "{} of Item => Item\n"},
      {"shift-left", "items << item\n"},
    ]

    prefixes.each do |label, prefix|
      source = "#{prefix}[] of Item"
      tree = empty_typed_array_composition_publish_fragment(source, "lexical-prefix-#{label}")
      tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    end
  end

  it "publishes a public fragment with an exact source-backed [] of Item" do
    accepted = empty_typed_array_composition_publish_fragment("[] of Item", "valid-fragment")
    accepted.resolve(accepted.root).kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
  end

  it "validates every source bracket when public arrays are allocated in reverse order" do
    source = "[] of Item\n[] of Item"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("empty-typed-array-composition", "mem://empty-typed-array-composition/reverse-allocation", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "reverse-array-allocation")
    marker = "[] of Item"
    first_start = source.index(marker).not_nil!.to_i64
    second_start = first_start + marker.bytesize.to_i64 + "\n".bytesize.to_i64
    first_start.should eq(0_i64)
    (second_start + marker.bytesize.to_i64).should eq(revision.byte_size)

    later = empty_typed_array_composition_fragment_nodes(revision, arena, 0_i64, second_start)
    earlier = empty_typed_array_composition_fragment_nodes(revision, arena, 3_i64, first_start)
    root_ref = AdamasV2::NodeRef.new(arena, 6_i64)
    root = AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size),
      nil,
      nil,
      [earlier[2].ref, later[2].ref]
    )

    tree = AdamasV2::SyntaxTree.new(
      revision,
      arena,
      root_ref,
      [later[0], later[1], later[2], earlier[0], earlier[1], earlier[2], root]
    )
    tree.resolve(root_ref).kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    tree.resolve(root_ref).children.should eq([earlier[2].ref, later[2].ref])

    arrays = tree.nodes.select(&.kind.array_literal?)
    arrays.size.should eq(2)
    arrays.map { |array| empty_typed_array_composition_text(revision, array.span) }.should eq([marker, marker])
    arrays.map { |array| array.span.start_byte }.should eq([second_start, first_start])
    arrays.each do |array|
      array.span.validate_for!(revision)
      array.children.size.should eq(1)
      path = tree.resolve(array.children.first)
      path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      path.path_is_absolute.should be_false
      path.children.size.should eq(1)
      segment = tree.resolve(path.children.first)
      segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
      segment.name.should eq("Item")
      empty_typed_array_composition_text(revision, path.span).should eq("Item")
      segment.span.validate_for!(revision)
      empty_typed_array_composition_text(revision, segment.span).should eq("Item")
    end
  end

  it "rejects public fragments whose matching bytes belong to opaque source forms" do
    interpolated_string = String.build do |io|
      io << '"'
      io << "[] of Item "
      io << '#'
      io << "{value}"
      io << '"'
    end
    decoys = [
      {"regex", "/[] of Item/"},
      {"operator-symbol", ":[] of Item"},
      {"command-operator-symbol", "value :[] of Item"},
      {"nilable-annotation-then-operator-symbol", "def earlier(item : Item?)\nend\nvalue :[] of Item"},
      {"nilable-index-then-operator-symbol", "items[0]?\nvalue :[] of Item"},
      {"unmatched-question-then-operator-symbol", "true ? 1\nvalue :[] of Item"},
      {"percent-string", "%q([] of Item)"},
      {"backtick", "`[] of Item`"},
      {"heredoc", "<<-DOC\n[] of Item\nDOC\n"},
      {"heredoc-bare", "<<DOC\n[] of Item\nDOC\n"},
      {"adjacent-macro", "{{ [] of Item }}"},
      {"macro-control", "{% if true %} [] of Item {% end %}"},
      {"malformed-char", "'[] of Item'"},
      {"interpolated-string-text", interpolated_string},
      {"escaped-string", "\"\\[] of Item\""},
      {"comment", "# [] of Item\n"},
      {"plain-string", "\"[] of Item\""},
    ]

    decoys.each do |label, source|
      expect_raises(ArgumentError) do
        empty_typed_array_composition_publish_fragment(source, "borrowed-#{label}")
      end
    end
  end
end
