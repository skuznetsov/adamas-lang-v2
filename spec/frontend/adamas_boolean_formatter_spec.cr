require "../spec_helper"

private def boolean_format_revision(source : String) : AdamasV2::SourceRevision
  unit = AdamasV2::SourceUnitKey.new("boolean-format", "mem://boolean-format.adm", "root")
  AdamasV2::SourceRevision.capture(unit, source.to_slice)
end

private def boolean_format_parse(revision : AdamasV2::SourceRevision) : AdamasV2::ParseResult
  AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
end

private def boolean_format_tree(revision : AdamasV2::SourceRevision) : AdamasV2::SyntaxTree
  result = boolean_format_parse(revision)
  result.status.complete?.should be_true, result.issue.try(&.message)
  result.tree.not_nil!
end

private def boolean_format_shape(tree : AdamasV2::SyntaxTree)
  tree.nodes.map do |node|
    {node.kind, node.name, node.value, node.call_form, node.children.map(&.index),
     node.block_parameters.flat_map(&.named_leaves).map(&.name)}
  end
end

private def expect_boolean_format(source : String, expected : String) : AdamasV2::SyntaxTree
  profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
  revision = boolean_format_revision(source)
  original_tree = boolean_format_tree(revision)
  formatted = AdamasV2::AdamasBooleanFormatter.format(revision, language_profile: profile)
  String.new(formatted.bytes).should eq(expected)
  formatted.unit.should eq(revision.unit)
  String.new(revision.bytes).should eq(source)
  formatted_tree = boolean_format_tree(formatted)
  boolean_format_shape(formatted_tree).should eq(boolean_format_shape(original_tree))
  second = AdamasV2::AdamasBooleanFormatter.format(formatted, language_profile: profile)
  second.bytes.should eq(formatted.bytes)
  formatted_tree
end

describe AdamasV2::AdamasBooleanFormatter do
  it "normalizes only logical operators and preserves grouping and mixed precedence" do
    source = "true&&false or (false||true) && true"
    expected = "true and false or (false or true) and true"
    tree = expect_boolean_format(source, expected)
    tree.resolve(tree.root).kind.or?.should be_true
    tree.nodes.count(&.kind.expressions_paren?).should eq(1)
  end

  it "preserves tabs, comments, CRLF, and non-code literal text" do
    source = "# && || café\r\ntrue\t&&# keep ||\r\n\tfalse||\r\n\ttrue\r\n\"literal && ||\"\r\n"
    expected = "# && || café\r\ntrue\tand # keep ||\r\n\tfalse or\r\n\ttrue\r\n\"literal && ||\"\r\n"
    expect_boolean_format(source, expected)
  end

  it "preserves the local, declaration, and call roles of and and or" do
    source = <<-ADM
      def and(enabled : Bool) : Bool
        enabled
      end
      and = true
      or = false
      ready and(false)
      value.and(true)||value.or(false)
      and&&or
      ADM
    expected = source.sub(")||value", ") or value").sub("and&&or", "and and or")
    tree = expect_boolean_format(source, expected)
    root = tree.resolve(tree.root)
    command = tree.resolve(root.children[3])
    tree.resolve(command.children.first).name.should eq("and")
    disjunction = tree.resolve(root.children[4])
    disjunction.children.map { |ref| tree.resolve(ref).name }.should eq(["and", "or"])
    conjunction = tree.resolve(root.children[5])
    locals = conjunction.children.map { |ref| tree.resolve(ref) }
    locals.map(&.kind.var?).should eq([true, true])
    locals.map(&.name).should eq(["and", "or"])
  end

  it "preserves the owning calls and shadowed block parameters" do
    source = <<-ADM
      flag = false
      outer inner do |flag|
        flag&&true
      end
      outer inner { |flag| flag || false }
      ADM
    expected = source.sub("flag&&true", "flag and true").sub("flag || false", "flag or false")
    tree = expect_boolean_format(source, expected)
    owners = tree.nodes.select(&.kind.call_with_block?)
    owners.map { |node| tree.resolve(node.children.first).name }.should eq(["outer", "inner"])
    owners.each do |node|
      block = tree.resolve(node.children.last)
      block.block_parameters.map(&.name).should eq(["flag"])
    end
  end

  it "keeps symbolic logic exposed in direct and receiver command arguments" do
    source = "puts a&&b||c\nlogger.puts a || b&&c\n"
    tree = expect_boolean_format(source, source)
    commands = tree.resolve(tree.root).children.map { |ref| tree.resolve(ref) }
    commands.map(&.call_form).should eq([
      AdamasV2::CallForm::ImplicitArguments, AdamasV2::CallForm::ReceiverCommandArguments,
    ])
    commands.each do |command|
      argument = tree.resolve(command.children.last)
      argument.kind.or?.should be_true
      argument.children.any? { |ref| tree.resolve(ref).kind.and? }.should be_true
    end
  end

  it "keeps a bare not call and its symbolic conjunction argument" do
    source = "not a&&b"
    tree = expect_boolean_format(source, source)
    call = tree.resolve(tree.root)
    call.kind.call?.should be_true
    call.name.should eq("not")
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(1)
    tree.resolve(call.children.first).kind.and?.should be_true
  end

  it "normalizes grouped arguments and assignment values" do
    source = "puts(a&&b)\nputs a&&(b||c)\ny = a&&b\n"
    expected = "puts(a and b)\nputs a&&(b or c)\ny = a and b\n"
    tree = expect_boolean_format(source, expected)
    _, _, assignment = tree.resolve(tree.root).children.map { |ref| tree.resolve(ref) }
    tree.resolve(assignment.children.last).kind.and?.should be_true
  end

  it "keeps symbolic Boolean chains in ungrouped ternary conditions" do
    source = <<-ADM
      a&&b||c ? 1 : 2
      result = a||b&&c ? 1 : 2
      (a&&b ? 1 : 2)
      a ? 1 : b||c ? 2 : 3
      ADM
    tree = expect_boolean_format(source, source)
    conditions = tree.nodes.select(&.kind.ternary?).map { |node| tree.resolve(node.children.first) }
    conditions.count(&.kind.or?).should eq(3)
    conditions.count(&.kind.and?).should eq(1)
  end

  it "keeps symbolic Boolean operators in ungrouped ternary arms" do
    source = "a ? b&&c : b||c"
    tree = expect_boolean_format(source, source)
    root = tree.resolve(tree.root)
    root.kind.ternary?.should be_true
    tree.resolve(root.children[1]).kind.and?.should be_true
    tree.resolve(root.children[2]).kind.or?.should be_true
  end

  it "normalizes Boolean expressions grouped inside ternary operands" do
    source = <<-ADM
      result = (a&&b) ? (b||c) : (c&&a)
      keep = a&&b ? (b||c) : c||a
      ADM
    expected = <<-ADM
      result = (a and b) ? (b or c) : (c and a)
      keep = a&&b ? (b or c) : c||a
      ADM
    expect_boolean_format(source, expected)
  end

  it "keeps symbolic Boolean operators exposed in compound assignment values" do
    source = <<-ADM
      flag = false
      ready = true
      total = 0
      flag ||= a&&b||c
      ready &&= a||b&&c
      (total += a&&b)
      ADM
    tree = expect_boolean_format(source, source)
    writes = tree.nodes.select(&.kind.op_assign?)
    writes.map(&.name).should eq(["||", "&&", "+"])
    writes.map { |write| tree.resolve(write.children.last).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Or, AdamasV2::SyntaxNodeKind::Or, AdamasV2::SyntaxNodeKind::And,
    ])
  end

  it "normalizes grouped compound values and independently delimited indexes" do
    source = <<-ADM
      flag = false
      ready = true
      flag ||= (a&&b)
      ready &&= a||(b&&c)
      table[false||true] ||= a&&b
      y = a&&b
      ADM
    expected = <<-ADM
      flag = false
      ready = true
      flag ||= (a and b)
      ready &&= a||(b and c)
      table[false or true] ||= a&&b
      y = a and b
      ADM
    expect_boolean_format(source, expected)
  end

  it "keeps symbolic range endpoints exposed and normalizes grouped endpoints" do
    source = <<-ADM
      a&&b..c||d
      a&&b...c||d
      (a&&b)..(c||d)
      a&&b...(c||d)
      ADM
    expected = <<-ADM
      a&&b..c||d
      a&&b...c||d
      (a and b)..(c or d)
      a&&b...(c or d)
      ADM
    tree = expect_boolean_format(source, expected)
    ranges = tree.nodes.select(&.kind.range_literal?)
    ranges.map(&.value).should eq(["..", "...", "..", "..."])
    ranges.first.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::And, AdamasV2::SyntaxNodeKind::Or,
    ])
  end

  it "keeps Crystal and refused Adamas inputs byte-identical" do
    crystal = boolean_format_revision("true&&false")
    result = AdamasV2::AdamasBooleanFormatter.format(crystal, language_profile: AdamasV2::SourceLanguageProfile::Crystal)
    result.should be(crystal)

    profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    {
      {"true&&false\ntrue or\n", AdamasV2::ParseStatus::Rejected},
      {"def ready : Bool or Bool\n  true\nend", AdamasV2::ParseStatus::Rejected},
      {"true&&false\nread_value rescue recover_value\n", AdamasV2::ParseStatus::Unsupported},
    }.each do |source, status|
      revision = boolean_format_revision(source)
      original = boolean_format_parse(revision)
      original.status.should eq(status), source
      result = AdamasV2::AdamasBooleanFormatter.format(revision, language_profile: profile)
      result.should be(revision)
      boolean_format_parse(result).issue.not_nil!.code.should eq(original.issue.not_nil!.code)
    end
  end
end
