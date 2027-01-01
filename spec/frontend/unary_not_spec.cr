require "../spec_helper"

module AdamasV2
  class PrefixNotSourceIndexProbe
    def self.query(source : String, offsets : Array(Int64)) : Array(Bool)
      revision = SourceRevision.capture(
        SourceUnitKey.new("prefix-not-index-probe", "mem://prefix-not-index-probe", "root"),
        source.to_slice
      )
      index = PrefixNotSourceIndex.new(revision)
      offsets.map { |offset| index.prefix_token_at?(offset) }
    end
  end
end

private def unary_not_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("unary-not-spec", "mem://unary-not-spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def unary_not_text(result : AdamasV2::ParseResult, node : AdamasV2::SyntaxNode) : String
  String.new(result.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def unary_not_multistatement_tree(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
) : AdamasV2::SyntaxTree
  true_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  false_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  not_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(
      true_ref,
      AdamasV2::SyntaxNodeKind::BoolLiteral,
      AdamasV2::SourceSpan.new(revision, 1_i64, 5_i64),
      nil,
      "true",
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      false_ref,
      AdamasV2::SyntaxNodeKind::BoolLiteral,
      AdamasV2::SourceSpan.new(revision, 6_i64, 11_i64),
      nil,
      "false",
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      not_ref,
      AdamasV2::SyntaxNodeKind::Not,
      AdamasV2::SourceSpan.new(revision, 0_i64, 5_i64),
      nil,
      nil,
      [true_ref]
    ),
    AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, 11_i64),
      nil,
      nil,
      [not_ref, false_ref]
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def unary_not_clone_tree(
  tree : AdamasV2::SyntaxTree,
  arena : AdamasV2::ArenaId,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, node.ref.index),
      node.kind,
      node.span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span
    )
  end
  AdamasV2::SyntaxTree.new(tree.revision, arena, AdamasV2::NodeRef.new(arena, tree.root.index), nodes)
end

describe "prefix not" do
  it "parses a scalar operand and nested prefixes with source-owned spans" do
    source = "!true"
    result = unary_not_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.resolve(tree.root)
    outer.kind.to_s.should eq("Not")
    outer.children.size.should eq(1)
    operand = tree.resolve(outer.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    outer.span.start_byte.should eq(0_i64)
    outer.span.end_byte.should eq(source.bytesize.to_i64)
    unary_not_text(result, outer).should eq("!true")

    nested = unary_not_result("!!true")
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    outer_not = nested_tree.resolve(nested_tree.root)
    outer_not.kind.to_s.should eq("Not")
    inner_not = nested_tree.resolve(outer_not.children.first)
    inner_not.kind.to_s.should eq("Not")
    nested_tree.resolve(inner_not.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
  end

  it "binds prefix not before comparison, arithmetic, and unary signs" do
    cases = {
      "!true == false" => "comparison",
      "!true + 1"      => "addition",
      "-!true"         => "negation",
      "!-1"            => "not-signed-literal",
    }

    cases.each do |source, shape|
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      case source
      when "!true == false"
        shape.should eq("comparison")
        root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        root.name.should eq("==")
        tree.resolve(root.children.first).kind.to_s.should eq("Not")
      when "!true + 1"
        shape.should eq("addition")
        root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        root.name.should eq("+")
        tree.resolve(root.children.first).kind.to_s.should eq("Not")
      when "-!true"
        shape.should eq("negation")
        root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        root.name.should eq("-")
        tree.resolve(root.children.first).kind.to_s.should eq("Not")
      when "!-1"
        shape.should eq("not-signed-literal")
        root.kind.to_s.should eq("Not")
        root.children.size.should eq(1)
        signed_literal = tree.resolve(root.children.first)
        signed_literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        signed_literal.value.should eq("-1")
      end
    end
  end

  it "preserves existing class-variable, nil-predicate, and nilable-cast operands" do
    {
      {"@@flag", "ClassVariable"},
      {"value.nil?", "NilPredicate"},
      {"value.as?(Int32)", "NilableCast"},
    }.each do |body, operand_kind|
      control_source = "class PrefixNotOperands\n  def value(value : Int32) : Bool\n    #{body}\n  end\nend\n"
      control = unary_not_result(control_source)
      control.status.should eq(AdamasV2::ParseStatus::Complete), "control #{body}: #{control.issue.try(&.message)}"

      source = "class PrefixNotOperands\n  def value(value : Int32) : Bool\n    !#{body}\n  end\nend\n"
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "not #{body}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      not_node = tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
      tree.resolve(not_node.children.first).kind.to_s.should eq(operand_kind)
    end
  end

  it "binds Not before nominal logical conjunction and preserves attached call blocks" do
    logical_source = "class PrefixNotLogical\n  def combine(value : Bool, other : Bool) : Bool\n    !value && other\n  end\nend\n"
    logical_control = unary_not_result(logical_source.sub("!value", "value"))
    logical_control.status.should eq(AdamasV2::ParseStatus::Complete), logical_control.issue.try(&.message)

    logical = unary_not_result(logical_source)
    logical.status.should eq(AdamasV2::ParseStatus::Complete), logical.issue.try(&.message)
    logical_tree = logical.tree.not_nil!
    conjunction = logical_tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::And }.not_nil!
    conjunction.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    logical_tree.resolve(conjunction.children.first).kind.to_s.should eq("Not")
    logical_tree.resolve(conjunction.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    block_source = "class Probe\n  def self.answer(obj : Object) : Int32\n    !obj.call do\n      1\n    end + 1\n  end\nend\n"
    block_result = unary_not_result(block_source)
    block_result.status.should eq(AdamasV2::ParseStatus::Complete), block_result.issue.try(&.message)
    block_tree = block_result.tree.not_nil!
    addition = block_tree.nodes.find { |node| node.kind.call? && node.name == "+" }.not_nil!
    negated_call = block_tree.resolve(addition.children.first)
    negated_call.kind.to_s.should eq("Not")
    call_with_block = block_tree.resolve(negated_call.children.first)
    call_with_block.kind.to_s.should eq("CallWithBlock")
    block_tree.resolve(call_with_block.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    block_tree.resolve(call_with_block.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  end

  it "uses existing operands through argument, grouping, function-tail, and condition slots" do
    argument_control = unary_not_result("Owner.answer(0)")
    argument_control.status.should eq(AdamasV2::ParseStatus::Complete), argument_control.issue.try(&.message)
    argument = unary_not_result("Owner.answer(!0)")
    argument.status.should eq(AdamasV2::ParseStatus::Complete), argument.issue.try(&.message)
    argument_tree = argument.tree.not_nil!
    argument_call = argument_tree.resolve(argument_tree.root)
    argument_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    argument_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    argument_tree.resolve(argument_call.children.last).kind.to_s.should eq("Not")

    grouped_control = unary_not_result("0 == 1")
    grouped_control.status.should eq(AdamasV2::ParseStatus::Complete), grouped_control.issue.try(&.message)
    grouped = unary_not_result("!(0 == 1)")
    grouped.status.should eq(AdamasV2::ParseStatus::Complete), grouped.issue.try(&.message)
    grouped_tree = grouped.tree.not_nil!
    grouped_root = grouped_tree.resolve(grouped_tree.root)
    grouped_root.kind.to_s.should eq("Not")
    grouped_tree.resolve(grouped_root.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)

    function_control = unary_not_result("def answer() : Bool\n  true\nend\n")
    function_control.status.should eq(AdamasV2::ParseStatus::Complete), function_control.issue.try(&.message)
    function_tail = unary_not_result("def answer() : Bool\n  !true\nend\n")
    function_tail.status.should eq(AdamasV2::ParseStatus::Complete), function_tail.issue.try(&.message)
    function_tail.tree.not_nil!.nodes.count { |node| node.kind.to_s == "Not" }.should eq(1)

    condition_control = unary_not_result("class Probe\n  def self.answer : Int32\n    if 0\n      1\n    end\n  end\nend\n")
    condition_control.status.should eq(AdamasV2::ParseStatus::Complete), condition_control.issue.try(&.message)
    condition = unary_not_result("class Probe\n  def self.answer : Int32\n    if !0\n      1\n    end\n  end\nend\n")
    condition.status.should eq(AdamasV2::ParseStatus::Complete), condition.issue.try(&.message)
    condition.tree.not_nil!.nodes.count { |node| node.kind.to_s == "Not" }.should eq(1)
  end

  it "accepts measured horizontal, LF, CRLF, and complete-comment operand gaps" do
    ["! true", "!\ntrue", "!\r\ntrue", "! # comment\ntrue"].each do |source|
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      root = result.tree.not_nil!.resolve(result.tree.not_nil!.root)
      root.kind.to_s.should eq("Not")
      result.tree.not_nil!.resolve(root.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    end
  end

  it "keeps cached prefix facts stable after a later unsupported region" do
    source = "!!true\n\"unterminated"
    final_byte = source.bytesize.to_i64 - 1

    forward = AdamasV2::PrefixNotSourceIndexProbe.query(source, [0_i64, 1_i64, final_byte, 0_i64, 1_i64])
    forward.should eq([true, true, false, true, true])

    reverse = AdamasV2::PrefixNotSourceIndexProbe.query(source, [final_byte, 0_i64, 1_i64])
    reverse.should eq([false, true, true])
  end

  it "does not let rejected member or identifier bangs seed nested prefixes" do
    AdamasV2::PrefixNotSourceIndexProbe.query("!!true", [0_i64, 1_i64]).should eq([true, true])
    AdamasV2::PrefixNotSourceIndexProbe.query("obj.!!true", [4_i64, 5_i64]).should eq([false, false])
    AdamasV2::PrefixNotSourceIndexProbe.query("foo!!!true", [3_i64, 4_i64, 5_i64]).should eq([false, false, false])
    AdamasV2::PrefixNotSourceIndexProbe.query("obj.!!true", [5_i64, 4_i64]).should eq([false, false])
  end

  it "keeps raw character bytes opaque while resuming at the next source token" do
    escaped = "'\\!'\n!true\n"
    AdamasV2::PrefixNotSourceIndexProbe.query(escaped, [2_i64, 5_i64]).should eq([false, false])

    malformed = "'!x\n!true\n"
    AdamasV2::PrefixNotSourceIndexProbe.query(malformed, [1_i64, 4_i64]).should eq([false, false])

    adjacent = "'!'!true\n!true\n"
    AdamasV2::PrefixNotSourceIndexProbe.query(adjacent, [1_i64, 3_i64]).should eq([false, false])

    unicode = "'π'!true\n!true\n"
    AdamasV2::PrefixNotSourceIndexProbe.query(unicode, [1_i64, 2_i64, 4_i64]).should eq([false, false, false])

    raw_newline = "'\n'!true\n!true\n"
    AdamasV2::PrefixNotSourceIndexProbe.query(raw_newline, [3_i64]).should eq([false])

    member_witness = "'*'.ord.to_u8\n!true\n"
    member_bang = member_witness.index("!true").not_nil!.to_i64
    AdamasV2::PrefixNotSourceIndexProbe.query(member_witness, [member_bang]).should eq([true])

    later_unicode_bang = 10_i64
    AdamasV2::PrefixNotSourceIndexProbe.query(unicode, [later_unicode_bang]).should eq([true])
    AdamasV2::PrefixNotSourceIndexProbe.query(raw_newline, [9_i64]).should eq([true])
  end

  it "parses a prefix Not after a raw character literal with exact byte spans" do
    source = "'!'\n!true\n"
    result = unary_not_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    character = tree.resolve(root.children.first)
    character.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
    character.value.should eq("!")
    character.span.start_byte.should eq(0_i64)
    character.span.end_byte.should eq(3_i64)
    unary_not_text(result, character).should eq("'!'")

    not_node = tree.resolve(root.children.last)
    not_node.kind.should eq(AdamasV2::SyntaxNodeKind::Not)
    not_node.span.start_byte.should eq(4_i64)
    not_node.span.end_byte.should eq(9_i64)
    unary_not_text(result, not_node).should eq("!true")
    not_node.children.size.should eq(1)

    operand = tree.resolve(not_node.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    operand.value.should eq("true")
    operand.span.start_byte.should eq(5_i64)
    operand.span.end_byte.should eq(9_i64)
  end

  it "rejects a forged Not that swallows two statements while accepting an identical-source clone" do
    source = "!true\nfalse"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("unary-not-multistatement", "mem://unary-not/multistatement", "root"),
      source.to_slice
    )
    original_arena = AdamasV2::ArenaId.create(revision, "unary-not-multistatement-control")
    original = unary_not_multistatement_tree(revision, original_arena)

    clone_arena = AdamasV2::ArenaId.create(revision, "unary-not-multistatement-clone")
    clone = unary_not_clone_tree(original, clone_arena)
    clone.resolve(clone.root).kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)

    forged_arena = AdamasV2::ArenaId.create(revision, "unary-not-multistatement-forgery")
    first_ref = AdamasV2::NodeRef.new(forged_arena, 0_i64)
    second_ref = AdamasV2::NodeRef.new(forged_arena, 1_i64)
    expressions_ref = AdamasV2::NodeRef.new(forged_arena, 2_i64)
    forged_root = AdamasV2::NodeRef.new(forged_arena, 3_i64)
    forged_nodes = [
      AdamasV2::SyntaxNode.new(
        first_ref,
        AdamasV2::SyntaxNodeKind::BoolLiteral,
        AdamasV2::SourceSpan.new(revision, 1_i64, 5_i64),
        nil,
        "true",
        [] of AdamasV2::NodeRef
      ),
      AdamasV2::SyntaxNode.new(
        second_ref,
        AdamasV2::SyntaxNodeKind::BoolLiteral,
        AdamasV2::SourceSpan.new(revision, 6_i64, 11_i64),
        nil,
        "false",
        [] of AdamasV2::NodeRef
      ),
      AdamasV2::SyntaxNode.new(
        expressions_ref,
        AdamasV2::SyntaxNodeKind::Expressions,
        AdamasV2::SourceSpan.new(revision, 1_i64, 11_i64),
        nil,
        nil,
        [first_ref, second_ref]
      ),
      AdamasV2::SyntaxNode.new(
        forged_root,
        AdamasV2::SyntaxNodeKind::Not,
        AdamasV2::SourceSpan.new(revision, 0_i64, 11_i64),
        nil,
        nil,
        [expressions_ref]
      ),
    ]
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, forged_arena, forged_root, forged_nodes)
    end
    error.message.should eq("Not requires one source-owned prefix token and one admitted operand without metadata")
  end

  it "recognizes existing keyword-led prefix positions without granting new grammar" do
    {"if !true"     => 3_i64,
     "unless !true" => 7_i64,
     "while !true"  => 6_i64,
     "return !true" => 7_i64,
     "when !true"   => 5_i64}.each do |source, offset|
      AdamasV2::PrefixNotSourceIndexProbe.query(source, [offset]).should eq([true]), source
    end

    control = unary_not_result("while true\n  0\nend\n")
    control.status.should eq(AdamasV2::ParseStatus::Complete), control.issue.try(&.message)
    loop = unary_not_result("while !true\n  0\nend\n")
    loop.status.should eq(AdamasV2::ParseStatus::Complete), loop.issue.try(&.message)
    loop_tree = loop.tree.not_nil!
    loop_node = loop_tree.resolve(loop_tree.root)
    loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    loop_tree.nodes.count { |node| node.kind.to_s == "Not" }.should eq(1)
  end

  it "accepts a prefix Not after every keyword that starts an expression" do
    {
      "until !true\n  0\nend",
      "until !(1 > 2) || !false\n  0\nend",
      "while true\n  break !true\nend",
      "while true\n  break !true if !false\nend",
      "while true\n  next !(1 > 2)\nend",
      "if true\n  0\nelse !true\nend",
      "case !true\nwhen true\n  0\nend",
      "case true\nwhen !true then !false\nelse !true\nend",
      "foo do !true end",
    }.each do |source|
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      nots = result.tree.not_nil!.nodes.select { |node| node.kind.to_s == "Not" }
      nots.map(&.span.start_byte).sort!.should eq((0...source.bytesize).select { |offset| source.byte_at(offset) == '!'.ord }.map(&.to_i64)), source
    end
  end

  it "accepts every ordinary expression as the operand" do
    [
      "!a[0]", "!a[0]?", "!{1, 2}", "!{1 => 2}", "![1]", "!(1..2)", "!->{ 1 }", "!`ls`", "!\"\#{a}\"",
      "!typeof(1)", "!yield", "!begin\n1\nend", "!a.b { 1 }", "!a.as?(B)", "!@@a", "!::A", "!A(B)", "!{{ a }}",
    ].each do |operand|
      source = "def f\n#{operand}\nend"
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{operand}: #{result.issue.try(&.message)}"
      nots = result.tree.not_nil!.nodes.select(&.kind.not?)
      nots.map { |node| unary_not_text(result, node) }.should eq([operand])
    end
  end

  it "keeps method names that match a keyword out of prefix positions" do
    {"a.until !b", "a.break !b", "a.next !b", "a.else !b", "a.case !b", "a.then !b", "a.do !b"}.each do |source|
      # The Not is the argument of that method.
      AdamasV2::PrefixNotSourceIndexProbe.query(source, [source.index!('!').to_i64]).should eq([true]), source
      tree = unary_not_result(source).tree.not_nil!
      call = tree.nodes.find! { |node| node.kind.call? && node.name == source[2...-3] }
      {call.name, call.call_form}.should eq({source[2...-3], AdamasV2::CallForm::ReceiverCommandArguments})
      tree.resolve(call.children.last).kind.not?.should be_true, source
    end
    {"a.until != b", "a.next! != b", "break_even != b", "until_now != b"}.each do |source|
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      result.tree.not_nil!.nodes.none? { |node| node.kind.to_s == "Not" }.should be_true, source
    end
  end

  it "keeps finding a prefix Not after every token of the preceding source" do
    {
      "a = 7 % 3", "a = 7 %3", "a = 7%3", "a = 7 % -3", "a = 7 % 3 % 2", "a = \"s\" % 1", "a = \"s\" % [1]", "a = \"s\" % {1}",
      "a = `ls`", "a = $~", "a = $?", "@@_a", "{% raise \"x\" %}", "{% a = b %}",
    }.each do |head|
      source = "#{head}\n!true\nfoo(!false)\n"
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      nots = result.tree.not_nil!.nodes.select { |node| node.kind.to_s == "Not" }
      nots.map(&.span.start_byte).sort!.should eq((0...source.bytesize).select { |offset| source.byte_at(offset) == '!'.ord }.map(&.to_i64)), source
    end
    operand = unary_not_result("a = 7 % 3\nb = a % !true\n")
    operand.status.should eq(AdamasV2::ParseStatus::Complete), operand.issue.try(&.message)
    operand.tree.not_nil!.nodes.count { |node| node.kind.to_s == "Not" }.should eq(1)
  end

  it "finds a prefix Not in macro expressions and command interpolations" do
    {
      "{% if !a %}\n1\n{% end %}\n!b",
      "{% unless !a %}\n1\n{% end %}\n!b",
      "{% if a %}\n1\n{% elsif !b && !(c || !d) %}\n2\n{% end %}\n",
      "{% if a %}\n{% unless !b %}\n{{ !c }}\n{% end %}\n{% else %}\n{% d = !e %}\n{% end %}\n",
      "{% for x in [!a, b] %}\n{{ !x }}\n{% end %}\n",
      "{% begin %}\n{{ !a }}\n{% end %}\n",
      "{% if \"\#{!a}\" == !b %}\n1\n{% end %}\n",
      "macro m(a)\n  {% if !a %}\n    {{ !a }}\n  {% end %}\nend\n!b\n",
      "`x \#{!a}`\n!b\n",
      "`x \#{\"y \#{!a}\"}`\n",
    }.each do |source|
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      nots = result.tree.not_nil!.nodes.select { |node| node.kind.to_s == "Not" }
      nots.map(&.span.start_byte).sort!.should eq((0...source.bytesize).select { |offset| source.byte_at(offset) == '!'.ord }.map(&.to_i64)), source
    end
  end

  it "keeps the text of macros and commands out of prefix positions" do
    {
      "{% if a %}\n!b\n{% end %}\n!c"           => 1,
      "macro m(a)\n  !a\n  x = !{{a}}\nend\n!c" => 1,
      "`!a \#{b}`\n!c"                          => 1,
      "{% if a.b! %}\n1\n{% end %}\n"           => 0,
    }.each do |source, count|
      result = unary_not_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      nots = result.tree.not_nil!.nodes.select { |node| node.kind.to_s == "Not" }
      nots.map(&.span.start_byte).should eq(count == 0 ? [] of Int64 : [source.rindex!('!').to_i64]), source
    end
  end

  it "does not borrow bang bytes from suffixes, comments, strings, or member access" do
    rows = [
      {"foo! # comment\ntrue", 3_i64},
      {"# text !\ntrue", 7_i64},
      {"\"!true\"", 1_i64},
      {"obj.!", 4_i64},
      {"obj. !true", 5_i64},
      {"obj. # comment\n!true", 15_i64},
      {"# comment\r!true", 10_i64},
    ]

    rows.each do |source, offset|
      AdamasV2::PrefixNotSourceIndexProbe.query(source, [offset]).should eq([false]), source.inspect
    end
  end

  it "recognizes a bang on the right side of an admitted infix operator" do
    AdamasV2::PrefixNotSourceIndexProbe.query("a != !b", [2_i64, 5_i64]).should eq([false, true])
  end

  it "authenticates a prefix after an already-admitted typed array and index context" do
    control_source = "class PrefixNot\n  def first(items : Array(Int32)) : Int32\n    items[0]\n  end\nend\n"
    control = unary_not_result(control_source)
    control.status.should eq(AdamasV2::ParseStatus::Complete), control.issue.try(&.message)
    control_tree = control.tree.not_nil!
    control_read = control_tree.nodes.find { |node| node.call_form == AdamasV2::CallForm::IndexRead }.not_nil!
    control_tree.resolve(control_read.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    source = "class PrefixNot\n  def first(items : Array(Int32)) : Int32\n    !items[0]\n  end\nend\n"
    result = unary_not_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    root = tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
    read = tree.resolve(root.children.first)
    read.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    read.call_form.should eq(AdamasV2::CallForm::IndexRead)
    tree.resolve(read.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "does not reinterpret expression assignment or adjacent token neighbors as prefix not" do
    direct_write = unary_not_result("class PrefixNot\n  def write(items : Array(Int32), value : Int32) : Int32\n    items[0] = value\n  end\nend\n")
    direct_write.status.should eq(AdamasV2::ParseStatus::Complete), direct_write.issue.try(&.message)

    assignment_source = "class PrefixNot\n  def write(items : Array(Int32), value : Int32) : Int32\n    !(items[0] = value)\n  end\nend\n"
    assignment = unary_not_result(assignment_source)
    assignment.status.should eq(AdamasV2::ParseStatus::Complete), assignment.issue.try(&.message)
    assignment_tree = assignment.tree.not_nil!
    not_node = assignment_tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
    grouped_write = assignment_tree.resolve(not_node.children.first)
    grouped_write.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_write.children.size.should eq(1)
    write = assignment_tree.resolve(grouped_write.children.first)
    write.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
    write.children.size.should eq(3)
    target, index, value = write.children.map { |ref| assignment_tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("items")
    index.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    value.name.should eq("value")
    unary_not_text(assignment, write).should eq("items[0] = value")
    unary_not_text(assignment, grouped_write).should eq("(items[0] = value)")

    not_match = unary_not_result("value !~ pattern")
    not_match.status.should eq(AdamasV2::ParseStatus::Unsupported)
    not_match.tree.should be_nil

    suffix = unary_not_result("foo!")
    suffix.status.should eq(AdamasV2::ParseStatus::Complete)
    suffix_root = suffix.tree.not_nil!.resolve(suffix.tree.not_nil!.root)
    suffix_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    suffix_root.name.should eq("foo!")

    {"class PrefixNot\n  def read(obj : Object) : Object\n    obj.!\n  end\nend\n", "Path.!\n"}.each do |source|
      receiver_suffix = unary_not_result(source)
      receiver_suffix.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      receiver_suffix.tree.should be_nil
      receiver_suffix.root.should be_nil
    end
  end
end
