require "../spec_helper"

private def character_literal_core_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("character-literal-core", "mem://character-literal-core/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def character_literal_core_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  span.validate_for!(revision)
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def character_literal_core_complete!(
  source : String,
  label : String,
  expected_scalar : String = "!",
  expected_source : String? = nil,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  revision, result = character_literal_core_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  literals = tree.nodes.select(&.kind.char_literal?)
  literals.size.should eq(1), label
  literal = literals.first
  tree.resolve(literal.ref).ref.should eq(literal.ref)
  literal.value.should eq(expected_scalar)
  literal.children.should be_empty
  literal.name.should be_nil
  literal.integer_literal.should be_nil
  literal.call_form.should be_nil
  literal.name_span.should be_nil
  literal.path_is_absolute.should be_false
  literal.is_struct.should be_false
  literal.is_abstract.should be_false
  literal.visibility.should be_nil
  literal.end_span.should be_nil
  literal.header_span.should be_nil
  literal.block_parameters.should be_empty
  source_spelling = expected_source || "'#{expected_scalar}'"
  character_literal_core_text(revision, literal.span).should eq(source_spelling)
  literal.span.start_byte.should eq(source.index(source_spelling).not_nil!.to_i64)
  literal.span.end_byte.should eq(literal.span.start_byte + source_spelling.bytesize.to_i64)
  {revision, tree, literal}
end

private def character_literal_core_clone(
  node : AdamasV2::SyntaxNode,
  *,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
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
    kind,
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

private def character_literal_core_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "raw CharLiteral parser owners" do
  it "admits the leaf only in the existing expression and initializer slots" do
    sources = [
      {"top-level", "'!'\n"},
      {"direct-method-body", "class CharCoreA\n  def run\n    '!'\n  end\nend\n"},
      {"parenthesized-argument", "class CharCoreB\n  def run\n    consume('!')\n  end\nend\n"},
      {"receiver-expression", "class CharCoreC\n  def run\n    '!'.to_s\n  end\nend\n"},
      {"nil-predicate-receiver", "class CharCoreD\n  def run\n    '!'.nil?\n  end\nend\n"},
      {"nilable-cast-receiver", "class CharCoreE\n  def run\n    '!'.as?(Char)\n  end\nend\n"},
      {"and-left-operand", "class CharCoreFLeft\n  def run\n    '!' && true\n  end\nend\n"},
      {"and-right-operand", "class CharCoreF\n  def run\n    true && '!'\n  end\nend\n"},
      {"or-left-operand", "class CharCoreG\n  def run\n    '!' || false\n  end\nend\n"},
      {"or-right-operand", "class CharCoreGRight\n  def run\n    false || '!'\n  end\nend\n"},
      {"instance-variable-call-receiver", "class CharCoreH\n  def run\n    @receiver.consume('!')\n  end\nend\n"},
      {"index-receiver", "class CharCoreI\n  def run\n    '!'[0]\n  end\nend\n"},
      {"index-argument", "class CharCoreJ\n  def run(items : Array(Char))\n    items['!']\n  end\nend\n"},
      {"index-assigned-value", "class CharCoreK\n  def run(items : Array(Char))\n    items[0] = '!'\n  end\nend\n"},
      {"nominal-constant-rhs", "class CharCoreL\n  TOKEN = '!'\nend\n"},
      {"typed-local-initializer", "class CharCoreM\n  def run\n    token : Char = '!'\n    token\n  end\nend\n"},
      {"property-initializer", "class CharCoreN\n  property token : Char = '!'\nend\n"},
      {"prefix-not-operand", "class CharCoreO\n  def run\n    !'!'\n  end\nend\n"},
      {"ternary-arm", "class CharCoreP\n  def run(flag : Bool)\n    flag ? '!' : nil\n  end\nend\n"},
      {"ternary-false-arm", "class CharCorePFalse\n  def run(flag : Bool)\n    flag ? nil : '!'\n  end\nend\n"},
      {"case-subject", "class CharCoreQ\n  def run\n    case '!'\n    when nil\n      1\n    end\n  end\nend\n"},
      {"case-condition", "class CharCoreR\n  def run(value : Int32)\n    case value\n    when '!'\n      1\n    end\n  end\nend\n"},
      {"case-body", "class CharCoreRBody\n  def run\n    case 1\n    when 1\n      '!'\n    end\n  end\nend\n"},
      {"brace-call-block-body", "class CharCoreS\n  def run\n    @receiver.work() do\n      closing = current_marker(\"!\") { |token| consume('!') }\n    end\n  end\nend\n"},
      {"receiver-shorthand-body", "class CharCoreT\n  def run\n    @values.select(&.includes?('!')).size\n  end\nend\n"},
    ]

    sources.each do |label, source|
      character_literal_core_complete!(source, label)
    end

    character_literal_core_complete!("'π'\n", "top-level-multibyte-scalar", "π")
  end

  it "decodes all eleven simple Char escapes with exact quote-inclusive source spans" do
    escapes = [
      {0x5c_u8, 0x5c},
      {0x27_u8, 0x27},
      {0x61_u8, 0x07},
      {0x62_u8, 0x08},
      {0x65_u8, 0x1b},
      {0x66_u8, 0x0c},
      {0x6e_u8, 0x0a},
      {0x72_u8, 0x0d},
      {0x74_u8, 0x09},
      {0x76_u8, 0x0b},
      {0x30_u8, 0x00},
    ]

    escapes.each_with_index do |(escape_byte, decoded_codepoint), index|
      escaped_source = String.new(Bytes[0x27_u8, 0x5c_u8, escape_byte, 0x27_u8])
      decoded_value = String.new(Bytes[decoded_codepoint.to_u8])
      revision, _tree, literal = character_literal_core_complete!(
        "#{escaped_source}\n",
        "simple-escape-#{index}",
        decoded_value,
        escaped_source
      )

      literal.value.not_nil!.to_slice.to_a.should eq([decoded_codepoint.to_u8])
      literal.value.not_nil!.each_char.map(&.ord).to_a.should eq([decoded_codepoint])
      literal.span.start_byte.should eq(0_i64)
      literal.span.end_byte.should eq(escaped_source.bytesize.to_i64)
      character_literal_core_text(revision, literal.span).should eq(escaped_source)
    end
  end

  it "keeps escaped Char consumption valid in prefix-not and named-value source indexes" do
    escaped_nul = String.new(Bytes[0x27_u8, 0x5c_u8, 0x30_u8, 0x27_u8])
    not_source = "!#{escaped_nul}\n"
    _not_revision, not_result = character_literal_core_parse(not_source, "escaped-nul-prefix-not")
    not_result.status.should eq(AdamasV2::ParseStatus::Complete), not_result.issue.try(&.message)
    not_tree = not_result.tree.not_nil!
    not_node = not_tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Not }.not_nil!
    not_node.children.size.should eq(1)
    not_operand = not_tree.resolve(not_node.children.first)
    not_operand.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
    not_operand.value.not_nil!.to_slice.to_a.should eq([0x00_u8])
    not_operand.span.start_byte.should eq(1_i64)
    not_operand.span.end_byte.should eq(5_i64)

    named_source = "class EscapedCharNamedContext\n  def run\n    consume(value: #{escaped_nul})\n  end\nend\n"
    _named_revision, named_result = character_literal_core_parse(named_source, "escaped-nul-named-value")
    named_result.status.should eq(AdamasV2::ParseStatus::Complete), named_result.issue.try(&.message)
    named_tree = named_result.tree.not_nil!
    named_value = named_tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NamedArgument && node.name == "value"
    end.not_nil!
    named_value.children.size.should eq(1)
    named_char = named_tree.resolve(named_value.children.first)
    named_char.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
    named_char.value.not_nil!.to_slice.to_a.should eq([0x00_u8])
    named_char.span.start_byte.should eq(named_source.index(escaped_nul).not_nil!.to_i64)
    named_char.span.end_byte.should eq(named_char.span.start_byte + escaped_nul.bytesize.to_i64)
  end

  it "keeps escaped apostrophes within admitted IfChain and assignment-RHS source indexes" do
    escaped_apostrophe = String.new(Bytes[0x27_u8, 0x5c_u8, 0x27_u8, 0x27_u8])
    if_source = <<-CRYSTAL
      class EscapedApostropheIfChainProbe
        def choose(flag : Bool) : Char
          if flag
            #{escaped_apostrophe}
          elsif !flag
            'x'
          else
            'y'
          end
        end
      end
      CRYSTAL
    if_revision, if_result = character_literal_core_parse(if_source, "escaped-apostrophe-if-chain")
    if_result.status.should eq(AdamasV2::ParseStatus::Complete), if_result.issue.try(&.message)
    if_tree = if_result.tree.not_nil!
    root_if = if_tree.nodes.find do |node|
      next false unless node.kind.if?
      span = node.span
      String.new(if_revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).starts_with?("if flag")
    end.not_nil!
    root_if.children.size.should eq(3)
    if_tree.if_chain_member?(root_if.ref).should be_true
    elsif_if = if_tree.resolve(root_if.children[2])
    elsif_if.kind.if?.should be_true
    if_tree.if_chain_member?(elsif_if.ref).should be_true
    apostrophe = if_tree.nodes.find do |node|
      node.kind.char_literal? && node.value == "'"
    end.not_nil!
    if_revision.bytes[apostrophe.span.start_byte.to_i...apostrophe.span.end_byte.to_i].to_a.should eq([
      0x27_u8, 0x5c_u8, 0x27_u8, 0x27_u8,
    ])

    assignment_source = <<-CRYSTAL
      class EscapedApostropheAssignmentRhsProbe
        def self.value_for(flag : Bool) : Char
          value = if flag
            #{escaped_apostrophe}
          else
            'x'
          end
          value
        end
      end
      CRYSTAL
    assignment_revision, assignment_result = character_literal_core_parse(assignment_source, "escaped-apostrophe-assignment-rhs")
    assignment_result.status.should eq(AdamasV2::ParseStatus::Complete), assignment_result.issue.try(&.message)
    assignment_tree = assignment_result.tree.not_nil!
    assignment = assignment_tree.nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2
      assignment_tree.resolve(node.children[1]).kind.if?
    end.not_nil!
    rhs_if = assignment_tree.resolve(assignment.children[1])
    assignment_tree.assignment_rhs_if_member?(rhs_if.ref).should be_true
    assigned_apostrophe = assignment_tree.nodes.find do |node|
      node.kind.char_literal? && node.value == "'"
    end.not_nil!
    assignment_revision.bytes[
      assigned_apostrophe.span.start_byte.to_i...assigned_apostrophe.span.end_byte.to_i,
    ].to_a.should eq([0x27_u8, 0x5c_u8, 0x27_u8, 0x27_u8])
  end

  it "keeps Char in malformed grammar slots Rejected and publishes no tree" do
    sources = [
      {"require-path", "require '!'\n"},
      {"type-slot", "class CharTypeSlot\n  def consume(value : '!')\n    value\n  end\nend\n"},
      {"declaration-name", "class CharNameSlot\n  def '!'\n  end\nend\n"},
    ]

    sources.each do |label, source|
      _revision, result = character_literal_core_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken), label
    end
  end

  it "keeps deferred Unicode Char expressions tree-free Unsupported" do
    escaped_sources = [
      {"unicode-four-digit", String.new(Bytes[0x27_u8, 0x5c_u8, 0x75_u8, 0x30_u8, 0x30_u8, 0x34_u8, 0x31_u8, 0x27_u8])},
      {"unicode-braced", String.new(Bytes[0x27_u8, 0x5c_u8, 0x75_u8, 0x7b_u8, 0x34_u8, 0x31_u8, 0x7d_u8, 0x27_u8])},
    ]

    escaped_sources.each do |label, escaped|
      source = "class EscapedCharOwner\n  def run\n    consume(#{escaped})\n  end\nend\n"
      revision, result = character_literal_core_parse(source, label)

      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(revision)
      span.start_byte.should eq(source.index(escaped).not_nil!.to_i64)
    end
  end

  it "keeps deferred Unicode Char Unsupported in an admitted named-call value" do
    escaped = String.new(Bytes[
      0x27_u8, 0x5c_u8, 0x75_u8, 0x30_u8, 0x30_u8, 0x34_u8, 0x31_u8, 0x27_u8,
    ])
    source = "class EscapedUnicodeNamedValueProbe\n  def run\n    consume(value: #{escaped})\n  end\nend\n"
    revision, result = character_literal_core_parse(source, "unicode-escape-named-value")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    range = issue.range.as(AdamasV2::SourceSpan)
    range.validate_for!(revision)
    range.start_byte.should eq(source.index(escaped).not_nil!.to_i64)
  end

  it "rejects malformed simple escapes and keeps the whole parse tree-free" do
    malformed = [
      {"unknown-x", String.new(Bytes[0x27_u8, 0x5c_u8, 0x78_u8, 0x27_u8])},
      {"invalid-one", String.new(Bytes[0x27_u8, 0x5c_u8, 0x31_u8, 0x27_u8])},
      {"missing-simple-close", String.new(Bytes[0x27_u8, 0x5c_u8, 0x30_u8])},
      {"extra-scalar", String.new(Bytes[0x27_u8, 0x5c_u8, 0x30_u8, 0x78_u8, 0x27_u8])},
      {"missing-escaped-apostrophe-close", String.new(Bytes[0x27_u8, 0x5c_u8, 0x27_u8])},
      {"extra-scalar-after-escaped-apostrophe", String.new(Bytes[0x27_u8, 0x5c_u8, 0x27_u8, 0x78_u8, 0x27_u8])},
    ]

    malformed.each do |label, escaped|
      _revision, result = character_literal_core_parse("#{escaped}\n", label)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "preserves the existing fail-closed IsAPredicate source corridor" do
    [
      {"direct", "class CharIsA\n  def check\n    '!'.is_a?(String)\n  end\nend\n"},
      {"grouped", "class CharIsA\n  def check\n    ('!').is_a?(String)\n  end\nend\n"},
    ].each do |label, source|
      _revision, result = character_literal_core_parse(source, "is-a-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
    end

    control = "class CharIsAControl\n  def check(value : Object)\n    value.is_a?(String)\n  end\nend\n"
    _revision, result = character_literal_core_parse(control, "is-a-ordinary-var-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end

  it "rejects same-width source, span, child, and unrelated-metadata forgeries" do
    _revision, tree, literal = character_literal_core_complete!(
      "class CharShapeProbe\n  def run\n    consume('!', \"!\")\n  end\nend\n",
      "shape-forgeries"
    )
    same_width_string = tree.nodes.find(&.kind.string_literal?).not_nil!
    wrong_span = character_literal_core_clone(literal, span: same_width_string.span)
    wrong_value = character_literal_core_clone(literal, value: "?")
    named = character_literal_core_clone(literal, name: "forged")
    child_bearing = character_literal_core_clone(literal, children: [same_width_string.ref])
    payload = AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    block_parameter = AdamasV2::BlockParameterMetadata.new("token", literal.span)

    forgeries = [
      wrong_span,
      wrong_value,
      named,
      child_bearing,
      character_literal_core_clone(literal, call_form: AdamasV2::CallForm::Implicit),
      character_literal_core_clone(literal, name_span: literal.span),
      character_literal_core_clone(literal, path_is_absolute: true),
      character_literal_core_clone(literal, is_struct: true),
      character_literal_core_clone(literal, is_abstract: true),
      character_literal_core_clone(literal, visibility: AdamasV2::DeclarationVisibility::Private),
      character_literal_core_clone(literal, end_span: literal.span),
      character_literal_core_clone(literal, integer_literal: payload),
      character_literal_core_clone(literal, block_parameters: [block_parameter]),
      character_literal_core_clone(literal, header_span: literal.span),
    ]

    forgeries.each do |forged|
      expect_raises(ArgumentError) { character_literal_core_replace(tree, forged) }
    end

    string_kind_on_character_source = character_literal_core_clone(
      literal,
      kind: AdamasV2::SyntaxNodeKind::StringLiteral
    )
    expect_raises(
      ArgumentError,
      "StringLiteral requires a source-matching plain quoted value and no children/name"
    ) do
      character_literal_core_replace(tree, string_kind_on_character_source)
    end
  end

  it "rejects escaped Char value and truncated source-span forgeries" do
    escaped_nul = String.new(Bytes[0x27_u8, 0x5c_u8, 0x30_u8, 0x27_u8])
    source = "class EscapedCharShapeProbe\n  def run\n    consume(#{escaped_nul}, \"!\")\n  end\nend\n"
    revision, tree, literal = character_literal_core_complete!(
      source,
      "escaped-nul-shape-forgeries",
      String.new(Bytes[0x00_u8]),
      escaped_nul
    )
    wrong_value = character_literal_core_clone(literal, value: "?")
    truncated_span = AdamasV2::SourceSpan.new(
      revision,
      literal.span.start_byte,
      literal.span.end_byte - 1_i64
    )

    expect_raises(ArgumentError) { character_literal_core_replace(tree, wrong_value) }
    expect_raises(ArgumentError) do
      character_literal_core_replace(tree, character_literal_core_clone(literal, span: truncated_span))
    end
  end
end
