require "../spec_helper"

module AdamasV2
  def self.prefix_not_lexical_facts_revision(source : String, label : String) : SourceRevision
    SourceRevision.capture(
      SourceUnitKey.new(
        "prefix-not-lexical-facts-spec",
        "mem://prefix-not-lexical-facts/#{label}",
        "root"
      ),
      source.to_slice
    )
  end

  def self.prefix_not_lexical_facts_marker : String
    String.build { |builder| builder << '#' << '{' }
  end

  def self.prefix_not_lexical_facts_assert_one_not(source : String, label : String) : Nil
    result = Parser.new(AdamasV2.prefix_not_lexical_facts_revision(source, label)).parse
    result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    not_nodes = tree.nodes.select { |node| node.kind == SyntaxNodeKind::Not }
    not_nodes.size.should eq(1)

    not_node = not_nodes.first
    not_start = source.index("!true").not_nil!.to_i64
    not_node.span.start_byte.should eq(not_start)
    not_node.span.end_byte.should eq(not_start + "!true".bytesize.to_i64)
    not_node.children.size.should eq(1)

    operand = tree.resolve(not_node.children.first)
    operand.kind.should eq(SyntaxNodeKind::BoolLiteral)
    operand.span.start_byte.should eq(not_start + 1_i64)
    operand.span.end_byte.should eq(not_node.span.end_byte)
    operand.value.should eq("true")
  end

  describe PrefixNotSourceIndex do
    it "authenticates bangs independently in nested interpolation code scopes" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      source = "!root\nvalue = \"fake !text " + marker +
               "\"nested " + marker + "!inner}" + "\"" + "}" + "\"\n!after"
      revision = AdamasV2.prefix_not_lexical_facts_revision(source, "nested-scopes")
      index = PrefixNotSourceIndex.new(revision)

      index.prefix_token_at?(source.index("!root").not_nil!.to_i64).should be_true
      index.prefix_token_at?(source.index("!text").not_nil!.to_i64).should be_false
      index.prefix_token_at?(source.index("!inner").not_nil!.to_i64).should be_true
      index.prefix_token_at?(source.index("!after").not_nil!.to_i64).should be_true
    end

    it "keeps an unsupported child-scope context from poisoning its parent or sibling" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      source = "!before\nvalue = \"" + marker + "$value !hidden} " + marker + "!sibling}" + "\"\n!after"
      revision = AdamasV2.prefix_not_lexical_facts_revision(source, "scope-local-boundary")
      index = PrefixNotSourceIndex.new(revision)

      index.prefix_token_at?(source.index("!before").not_nil!.to_i64).should be_true
      index.prefix_token_at?(source.index("!hidden").not_nil!.to_i64).should be_false
      index.prefix_token_at?(source.index("!sibling").not_nil!.to_i64).should be_true
      index.prefix_token_at?(source.index("!after").not_nil!.to_i64).should be_true
    end

    it "does not admit a later child scope beyond an unsupported parent atom" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      source = "!before\nvalue = %q{opaque}\nvalue = \"" + marker + "!hidden}\"\n!after"
      revision = AdamasV2.prefix_not_lexical_facts_revision(source, "parent-opaque-boundary")
      index = PrefixNotSourceIndex.new(revision)

      index.prefix_token_at?(source.index("!before").not_nil!.to_i64).should be_true
      index.prefix_token_at?(source.index("!hidden").not_nil!.to_i64).should be_false
      index.prefix_token_at?(source.index("!after").not_nil!.to_i64).should be_false
    end

    it "continues prefix framing after an annotation attribute opener" do
      source = "@[AlwaysInline]\ndef run\n  if !true\n    0\n  end\nend\n"
      revision = AdamasV2.prefix_not_lexical_facts_revision(source, "annotation-before-prefix-bang")
      index = PrefixNotSourceIndex.new(revision)

      index.prefix_token_at?(source.index("!true").not_nil!.to_i64).should be_true
    end

    it "continues prefix framing after an opaque macro declaration and annotation" do
      source = "module PrefixAfterMacro\n  macro included\n    property previous : Pointer(self)\n  end\n  @[AlwaysInline]\n  def run\n    if true\n      0\n    end\n  end\nend\n"
      original_revision = AdamasV2.prefix_not_lexical_facts_revision(source, "macro-prefix-baseline")
      result = Parser.new(original_revision).parse
      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)

      insertion = source.index("if true").not_nil!.to_i + "if ".bytesize
      with_prefix_bang = source[0...insertion] + "!" + source[insertion..]
      revision = AdamasV2.prefix_not_lexical_facts_revision(with_prefix_bang, "macro-annotation-prefix-bang")
      index = PrefixNotSourceIndex.new(revision, result.tree.not_nil!.nodes)

      index.prefix_token_at?(with_prefix_bang.index("!true").not_nil!.to_i64).should be_true
      AdamasV2.prefix_not_lexical_facts_assert_one_not(with_prefix_bang, "parsed-macro-annotation-prefix-bang")
    end

    it "parses prefix not after a closed interpolated string in the same method" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      source = "class BangBoundary\n  def run\n    \"" + marker + "1}\"\n    !true\n  end\nend\n"
      AdamasV2.prefix_not_lexical_facts_assert_one_not(source, "same-method-interpolation")
    end

    it "parses prefix not after a nilable index ternary in the same method" do
      source = "class BangBoundary\n  def run\n    flag ? values[0]? : nil\n    !true\n  end\nend\n"
      AdamasV2.prefix_not_lexical_facts_assert_one_not(source, "nilable-index-ternary-before-not")
    end

    it "keeps prefix not available in a later method after interpolation" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      source = "class BangBoundary\n  def earlier\n    \"" + marker + "1}\"\n  end\n  def run\n    !true\n  end\nend\n"
      AdamasV2.prefix_not_lexical_facts_assert_one_not(source, "prior-method-interpolation")
    end

    it "rejects literal, comment, suffix, and member-access bangs" do
      [
        {"\"!text\"", 1_i64},
        {"# !comment\ntrue", 2_i64},
        {"foo!", 3_i64},
        {"obj.!", 4_i64},
      ].each_with_index do |row, index|
        source, offset = row
        revision = AdamasV2.prefix_not_lexical_facts_revision(source, "opaque-#{index}")
        prefix_index = PrefixNotSourceIndex.new(revision)
        prefix_index.prefix_token_at?(offset).should be_false
      end
    end

    it "retains earlier bangs but excludes text beyond an unfinished literal frame" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      source = "!before\n\"unfinished " + marker + "!hidden"
      revision = AdamasV2.prefix_not_lexical_facts_revision(source, "unfinished-frame")
      index = PrefixNotSourceIndex.new(revision)

      index.prefix_token_at?(source.index("!before").not_nil!.to_i64).should be_true
      index.prefix_token_at?(source.index("!hidden").not_nil!.to_i64).should be_false
    end

    it "admits only the adjacent nilable-index suffix before a separator colon" do
      adjacent_source = "flag ? values[0]? : nil\n!true"
      adjacent_revision = AdamasV2.prefix_not_lexical_facts_revision(adjacent_source, "adjacent-index-suffix")
      adjacent_index = PrefixNotSourceIndex.new(adjacent_revision)
      adjacent_index.prefix_token_at?(adjacent_source.index("!true").not_nil!.to_i64).should be_true

      separated_source = "flag ? values[0] ? : nil\n!true"
      separated_revision = AdamasV2.prefix_not_lexical_facts_revision(separated_source, "separated-index-suffix")
      separated_index = PrefixNotSourceIndex.new(separated_revision)
      separated_index.prefix_token_at?(separated_source.index("!true").not_nil!.to_i64).should be_false
    end

    it "keeps colon-prefixed bangs untrusted at root and in closed interpolation" do
      marker = AdamasV2.prefix_not_lexical_facts_marker
      [":!", ":!true\n\"unfinished", "\"" + marker + ":!}" + "\""].each_with_index do |source, index|
        revision = AdamasV2.prefix_not_lexical_facts_revision(source, "colon-bang-#{index}")
        prefix_index = PrefixNotSourceIndex.new(revision)
        prefix_index.prefix_token_at?(source.index("!").not_nil!.to_i64).should be_false
      end
    end
  end
end
