require "../spec_helper"

private def named_call_arguments_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-arguments-spec", "mem://named-call-arguments/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def named_call_arguments_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def named_call_arguments_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
end

private def named_call_arguments_named(tree : AdamasV2::SyntaxTree, name : String) : AdamasV2::SyntaxNode
  named_call_arguments_nodes(tree).find { |node| node.name == name }.not_nil!
end

private def named_call_arguments_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
  form : AdamasV2::CallForm,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.name == name && node.call_form == form
  end.not_nil!
end

private def named_call_arguments_assert_pin_span(
  result : AdamasV2::ParseResult,
  node : AdamasV2::SyntaxNode,
  expected_name : String,
  expected_start : Int64,
  expected_end : Int64,
) : Nil
  tree = result.tree.not_nil!
  node.kind.to_s.should eq("NamedArgument")
  node.name.should eq(expected_name)
  node.span.start_byte.should eq(expected_start)
  node.span.end_byte.should eq(expected_end)
  key_span = node.name_span.not_nil!
  key_span.start_byte.should eq(expected_start)
  key_span.end_byte.should eq(expected_start + expected_name.bytesize.to_i64)
  named_call_arguments_text(result, key_span).should eq(expected_name)
  node.children.size.should eq(1)
  value = tree.resolve(node.children.first)
  value.span.end_byte.should eq(expected_end)
  named_call_arguments_text(result, node.span).starts_with?(expected_name).should be_true
end

private def named_call_arguments_assert_unsupported(
  source : String,
  offending_spelling : String,
  label : String,
) : Nil
  result = named_call_arguments_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  span = issue.range.as(AdamasV2::SourceSpan)
  named_call_arguments_text(result, span).should eq(offending_spelling), issue.message
end

# Source-index-only colon discriminator, intentionally not a parser-positive:
# `key : Int32` is a type annotation, `{key: key}` is a hash decoy, and the
# two actual named entries are `value:` on the first Call and `key:` on the
# second Call. The ownership spec must assert each key's nearest Call; it must
# not claim that this hash-bearing source is admitted by the parser slice.

describe "parenthesized named call arguments" do
  it "owns direct-call keys through their values and preserves Pin byte locations" do
    source = File.read("#{__DIR__}/fixtures/parser_source_span_full_file/named_call_arguments_direct.cr")
    result = named_call_arguments_parse(source, "direct-fixture")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    decode = named_call_arguments_call(tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)

    # The immutable Pin fixture records zero-based inclusive end locations.
    # These candidate ranges convert those ends to half-open byte spans.
    decode.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "StringLiteral", "NamedArgument", "NamedArgument", "NamedArgument",
    ])
    named_call_arguments_nodes(tree).size.should eq(4)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "enabled"), "enabled", 83_i64, 104_i64)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "retries"), "retries", 112_i64, 122_i64)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "nested"), "nested", 130_i64, 160_i64)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "quoted"), "quoted", 147_i64, 159_i64)

    nested = named_call_arguments_named(tree, "nested")
    decorate = tree.resolve(nested.children.first)
    decorate.kind.to_s.should eq("Call")
    decorate.name.should eq("decorate")
    decorate.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["NamedArgument"])
    tree.resolve(decode.children.last).children.first.should eq(decorate.ref)
    # This committed direct fixture deliberately has a trailing comma after
    # the final named entry; Pin's whole-AST capture preserves it.
    source.includes?("nested: decorate(quoted: \"ok\"),\n    )").should be_true
  end

  it "owns receiver-call keys at their nearest nested Call and keeps positional order" do
    source = File.read("#{__DIR__}/fixtures/parser_source_span_full_file/named_call_arguments_receiver.cr")
    result = named_call_arguments_parse(source, "receiver-fixture")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    configure = named_call_arguments_call(tree, "configure", AdamasV2::CallForm::ReceiverParenthesized)

    configure.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Var", "StringLiteral", "NamedArgument", "NamedArgument",
    ])
    named_call_arguments_nodes(tree).size.should eq(3)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "mode"), "mode", 99_i64, 131_i64)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "enabled"), "enabled", 117_i64, 130_i64)
    named_call_arguments_assert_pin_span(result, named_call_arguments_named(tree, "attempts"), "attempts", 133_i64, 144_i64)

    mode = named_call_arguments_named(tree, "mode")
    nested = tree.resolve(mode.children.first)
    nested.kind.to_s.should eq("Call")
    nested.name.should eq("mode")
    nested.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    nested.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "NamedArgument"])
    tree.resolve(nested.children.last).name.should eq("enabled")
    tree.resolve(configure.children[2]).children.first.should eq(nested.ref)
  end

  it "reads a compact declaration in a group after a line that ends in a name" do
    {"a\n(x: Int32)\n", "a.b = c\n(x: Int32 = 1)\n", "def f\n  (x: Int32)\nend\n", "a # name\n(x: Int32)\n"}.each do |source|
      result = named_call_arguments_parse(source, "group-after-name")
      {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
      nodes = result.tree.not_nil!.nodes
      {nodes.count(&.kind.typed_local_declaration?), nodes.count(&.kind.named_argument?)}.should eq({1, 0})
    end
  end

  it "refuses labels in index brackets and control transfers and a discarded out argument" do
    {
      "a[x: Int32]"                   => {"named index arguments are outside the index access slice", "x"},
      "a[1, by: b]"                   => {"named index arguments are outside the index access slice", "by"},
      "a[1, by: 2] = 3"               => {"named index arguments are outside the index access slice", "by"},
      "a[1, \"by\" : 2]?"             => {"named index arguments are outside the index access slice", "\"by\""},
      "def f\n  return x: Int32\nend" => {"named control-transfer payloads are outside the current transfer syntax slice", "x"},
      "def f\n  return(x: 1)\nend"    => {"named control-transfer payloads are outside the current transfer syntax slice", "x"},
      "a(1, out _)"                   => {"discarded out arguments are outside the parser slice", "_"},
      "a(by: out _)"                  => {"discarded out arguments are outside the parser slice", "_"},
    }.each do |source, (message, text)|
      result = named_call_arguments_parse(source, "unread-label")
      {source, result.status, result.tree}.should eq({source, AdamasV2::ParseStatus::Unsupported, nil})
      issue = result.issue.not_nil!
      {source, issue.message, issue.range.start_byte}.should eq({source, message, source.index(text).not_nil!})
    end
    {"a[x : Int32]", "a[b ? c: d]", "a[:by]", "a(out _by)", "def f(c)\n  return c ? a: b\nend"}.each do |source|
      {source, named_call_arguments_parse(source, "label-control").status}.should eq({source, AdamasV2::ParseStatus::Complete})
    end
  end

  it "refuses duplicate keys and positional arguments after the named section at their source token" do
    duplicate = <<-CRYSTAL
      class NamedDuplicateKeyProbe
        def invoke
          decode(key: 1, key: 2)
        end
      end
      CRYSTAL
    named_call_arguments_assert_unsupported(duplicate, "key", "duplicate-key")

    positional_after_named = <<-CRYSTAL
      class NamedPositionalOrderProbe
        def invoke
          decode(key: 1, 2)
        end
      end
      CRYSTAL
    named_call_arguments_assert_unsupported(positional_after_named, "2", "positional-after-named")
  end

  it "admits named keys in direct-self method bodies while preserving ordinary methods" do
    receiver_method = <<-CRYSTAL
      class ReceiverMethodNamedKeyProbe
        def self.run(value : Int32) : Int32
          decode(key: value)
        end
      end
      CRYSTAL
    receiver_result = named_call_arguments_parse(receiver_method, "direct-self-method-named-key")
    receiver_result.status.should eq(AdamasV2::ParseStatus::Complete), receiver_result.issue.try(&.message)
    receiver_tree = receiver_result.tree.not_nil!
    receiver_named = named_call_arguments_named(receiver_tree, "key")
    receiver_call = named_call_arguments_call(receiver_tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    receiver_call.children.should contain(receiver_named.ref)
    receiver_tree.named_call_argument_member?(receiver_named.ref).should be_true

    ordinary_method = "class OrdinaryMethodNamedKeyProbe\n  def run\n    decode(key: 1)\n  end\nend\n"
    result = named_call_arguments_parse(ordinary_method, "ordinary-method-named-key")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    named = named_call_arguments_named(tree, "key")
    call = named_call_arguments_call(tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    call.children.should contain(named.ref)
    tree.named_call_argument_member?(named.ref).should be_true

    restoration_source = <<-CRYSTAL
      class ReceiverMethodNamedKeyRestorationProbe
        def self.factory() : Int32
          1
        end

        def decode_later
          decode(key: 1)
        end
      end
      CRYSTAL
    restored = named_call_arguments_parse(restoration_source, "receiver-method-scope-restoration")
    restored.status.should eq(AdamasV2::ParseStatus::Complete), restored.issue.try(&.message)
    restored_tree = restored.tree.not_nil!
    restored_named = named_call_arguments_named(restored_tree, "key")
    restored_call = named_call_arguments_call(restored_tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    restored_call.children.should contain(restored_named.ref)
    restored_tree.named_call_argument_member?(restored_named.ref).should be_true
  end

  it "admits the production-shaped named call in a typed direct-self method returning self" do
    source = <<-CRYSTAL
      class LexScanCandidateNamedCallProbe
        def self.trivia(kind : TriviaKind, start_byte : Int32, finish_byte : Int32) : self
          new(start_byte, finish_byte, trivia_kind: kind)
        end
      end
      CRYSTAL
    result = named_call_arguments_parse(source, "direct-self-typed-self-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    trivia = named_call_arguments_call(tree, "new", AdamasV2::CallForm::ParenthesizedDirect)
    trivia.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Var", "Var", "NamedArgument",
    ])
    named = named_call_arguments_named(tree, "trivia_kind")
    trivia.children.should contain(named.ref)
    tree.named_call_argument_member?(named.ref).should be_true
  end

  it "indexes named-call ownership from root, free-function, default, and hash-value expressions" do
    cases = {
      {"root-call", "decode(key: 1)\n", "decode", "root"},
      {"free-function", "def invoke() : Int32\n  decode(key: 1)\nend\n", "decode", "function"},
      {"method-default", "class NamedDefaultOwner\n  def invoke(value : Int32 = decode(key: 1)) : Int32\n    value\n  end\nend\n", "decode", "default"},
      {"hash-value", "class NamedHashValueOwner\n  def invoke\n    {\"inner\" => decode(key: 1)}\n  end\nend\n", "decode", "hash"},
    }

    cases.each do |label, source, call_name, context|
      result = named_call_arguments_parse(source, "shared-index-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      named = named_call_arguments_named(tree, "key")
      call = tree.nodes.find do |node|
        node.kind.call? && node.name == call_name && node.children.includes?(named.ref)
      end.not_nil!
      tree.nodes.count do |node|
        node.kind.call? && node.children.includes?(named.ref)
      end.should eq(1), "#{label}: a named entry has exactly one immediate Call owner"
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.children.last.should eq(named.ref)
      tree.named_call_argument_member?(named.ref).should be_true

      key_start = source.index("key: 1").not_nil!.to_i64
      named.span.start_byte.should eq(key_start)
      named.span.end_byte.should eq(key_start + "key: 1".bytesize.to_i64)
      named_call_arguments_text(result, named.span).should eq("key: 1")
      named.name_span.not_nil!.start_byte.should eq(key_start)
      named.name_span.not_nil!.end_byte.should eq(key_start + "key".bytesize.to_i64)
      value = tree.resolve(named.children.first)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      named_call_arguments_text(result, value.span).should eq("1")

      case context
      when "root"
        tree.root.should eq(call.ref)
      when "function"
        tree.nodes.any? { |node| node.kind.function_def? }.should be_true
      when "default"
        parameter = tree.nodes.find do |node|
          node.kind == AdamasV2::SyntaxNodeKind::MethodParameter && node.name == "value"
        end.not_nil!
        default = tree.resolve(parameter.children.last)
        default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
        default.children.should contain(call.ref)
      when "hash"
        hash = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral }.not_nil!
        hash.children.size.should eq(2)
        hash.children.last.should eq(call.ref)
        tree.resolve(hash.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
      end
    end
  end

  it "parses an existing ternary expression as a named value" do
    source = <<-CRYSTAL
      class NamedTernaryValueProbe
        def invoke(flag)
          decode(key: flag ? 1 : 2)
        end
      end
      CRYSTAL
    result = named_call_arguments_parse(source, "ternary-value")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    decode = named_call_arguments_call(tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    decode.children.size.should eq(1)
    named = tree.resolve(decode.children.first)
    named.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named.children.size.should eq(1)
    tree.resolve(named.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
  end

  it "keeps existing positional-only direct and receiver calls unchanged" do
    source = <<-CRYSTAL
      class NamedPositionalCompatibilityProbe
        def invoke
          decode("payload", 3)
          target = Config
          target.configure("fast", 3)
        end
      end
      CRYSTAL
    result = named_call_arguments_parse(source, "positional-compatibility")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    decode = named_call_arguments_call(tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    decode.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["StringLiteral", "NumberLiteral"])
    configure = named_call_arguments_call(tree, "configure", AdamasV2::CallForm::ReceiverParenthesized)
    configure.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Var", "StringLiteral", "NumberLiteral"])
    named_call_arguments_nodes(tree).should be_empty
  end
end

module AdamasV2
  describe "named-call label token context" do
    it "peeks without committing, scopes only the key colon, then restores value scanning" do
      source = "label: flag ? left : right"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-token-scope", "mem://named-call-token-scope/ternary", "root"),
        source.to_slice
      )
      cursor = TokenCursor.new(revision)

      key = cursor.current_token.not_nil!
      key.kind.identifier?.should be_true
      key.value.should eq("label")
      key.span.start_byte.should eq(0_i64)
      key.span.end_byte.should eq(5_i64)
      checkpoint = cursor.committed_checkpoint

      colon_hint = cursor.peek_after_ignored(1).as(ParseUnsupported)
      colon_hint.span.start_byte.should eq(5_i64)
      colon_hint.span.end_byte.should eq(revision.byte_size)
      cursor.committed_checkpoint.same?(checkpoint).should be_true

      cursor.with_decision(LexScanDecision::TypeColon) do
        rescanned_key = cursor.current_token.not_nil!
        rescanned_key.same_occurrence?(key).should be_true
        cursor.advance_raw(1)

        key_colon = cursor.current_token.not_nil!
        key_colon.kind.should eq(LexTokenKind::Colon)
        key_colon.span.start_byte.should eq(5_i64)
        key_colon.span.end_byte.should eq(6_i64)
        cursor.advance_raw(1)
      end

      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.committed_checkpoint.position.should eq(6)
      cursor.context.ternary_delimiters_enabled?.should be_false

      cursor.with_ternary_delimiters do
        cursor.context.ternary_delimiters_enabled?.should be_true
        cursor.current_token.not_nil!.value.should eq("flag")
        cursor.advance_raw(1)
        cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
        cursor.advance_raw(1)
        cursor.current_token.not_nil!.value.should eq("left")
        cursor.advance_raw(1)
        value_colon = cursor.current_token.not_nil!
        value_colon.kind.should eq(LexTokenKind::Colon)
        value_colon.span.start_byte.should eq(19_i64)
        cursor.advance_raw(1)
        cursor.current_token.not_nil!.value.should eq("right")
        cursor.advance_raw(1)
      end

      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.context.ternary_delimiters_enabled?.should be_false

      double_colon_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-token-scope", "mem://named-call-token-scope/double-colon", "root"),
        "label::value".to_slice
      )
      double_colon_cursor = TokenCursor.new(double_colon_revision)
      double_colon_cursor.current_token.not_nil!.value.should eq("label")
      double_colon_hint = double_colon_cursor.peek_after_ignored(1).as(ParseToken)
      double_colon_hint.kind.should eq(LexTokenKind::DoubleColon)
      double_colon_hint.span.start_byte.should eq(5_i64)
      double_colon_hint.span.end_byte.should eq(7_i64)

      double_colon_cursor.with_decision(LexScanDecision::TypeColon) do
        double_colon_cursor.current_token.not_nil!.value.should eq("label")
        double_colon_cursor.advance_raw(1)
        double_colon_cursor.current_token.not_nil!.kind.should eq(LexTokenKind::DoubleColon)
      end
    end
  end
end
