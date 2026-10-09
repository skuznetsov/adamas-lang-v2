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
  character_literal_core_text(revision, literal.span).should eq("'#{expected_scalar}'")
  literal.span.end_byte.should eq(literal.span.start_byte + expected_scalar.bytesize.to_i64 + 2_i64)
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

  it "keeps deferred escaped Char expressions tree-free Unsupported" do
    escaped = String.new(Bytes[0x27_u8, 0x5c_u8, 0x6e_u8, 0x27_u8])
    source = "class EscapedCharOwner\n  def run\n    consume(#{escaped})\n  end\nend\n"
    revision, result = character_literal_core_parse(source, "escaped-expression")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(revision)
    span.start_byte.should eq(source.index("'\\n'").not_nil!.to_i64)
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
end
