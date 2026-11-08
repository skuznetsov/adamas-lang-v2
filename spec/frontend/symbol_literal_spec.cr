require "../spec_helper"

private def symbol_literal_parse(source : String) : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new("symbol-literal-spec", "mem://symbol-literal", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def symbol_literal_source(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def symbol_literal_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "SymbolLiteral" }
end

private def symbol_literal_assert_exact_nodes(
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
  expected : Array(String),
) : Nil
  symbols = symbol_literal_nodes(tree)
  symbols.size.should eq(expected.size)

  symbols.each_with_index do |symbol, index|
    value = expected[index]
    symbol.span.validate_for!(result.revision)
    symbol.name.should be_nil
    symbol.value.should eq(value)
    symbol.children.should be_empty
    symbol.call_form.should be_nil
    symbol.name_span.should be_nil
    symbol_literal_source(result, symbol.span).should eq(":" + value)
  end
end

describe "symbol literals" do
  it "parses a symbol literal in a typed instance-variable default" do
    source = "class Mutex\n  def initialize(@type : Type = :checked)\n  end\nend\n"
    result = symbol_literal_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.should_not be_nil
  end

  it "preserves a qualified type annotation beside the symbol default" do
    source = "class QualifiedSymbolDefault\n  def initialize(@mode : ::Config::Mode = :checked)\n  end\nend\n"
    result = symbol_literal_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.children.size.should eq(2)
    type_node = tree.resolve(parameter.children.first)
    symbol_literal_source(result, type_node.span).should eq("::Config::Mode")
    default = tree.resolve(parameter.children.last)
    default.kind.to_s.should eq("ParameterDefault")
    tree.resolve(default.children.first).kind.to_s.should eq("SymbolLiteral")
    symbol_literal_assert_exact_nodes(result, tree, ["checked"])
  end

  it "composes an Include member, a symbol default, and ordinary initializer assignments" do
    source = <<-CRYSTAL
      module Sync
        class Mutex
          include Lockable
          def initialize(@type : Type = :checked)
            @counter = 0
            @mu = MU.new
          end
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    include_member = tree.nodes.find { |node| node.kind.to_s == "Include" }.not_nil!
    include_member.children.size.should eq(1)
    tree.resolve(include_member.children.first).kind.path?.should be_true

    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.children.size.should eq(2)
    default = tree.resolve(parameter.children.last)
    default.kind.to_s.should eq("ParameterDefault")
    default_value = tree.resolve(default.children.first)
    default_value.kind.to_s.should eq("SymbolLiteral")
    symbol_literal_assert_exact_nodes(result, tree, ["checked"])

    assignments = tree.nodes.select(&.kind.assign?)
    assignments.map { |node| tree.resolve(node.children.first).name }.should eq(["@counter", "@mu"])
  end

  it "owns keyword and constant spellings, continuations, named values, and symbol ternary arms" do
    source = <<-CRYSTAL
      class SymbolBoundaryProbe
        def value(flag : Bool, input : String)
          consume(mode: :include, finish: :end, truthy: :true, absent: :nil,
            constant: :Foo, underscored: :_state9, digit_tail: :state9)
          flag ? :yes : :no
          flag ? input : :fallback
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbol_literal_assert_exact_nodes(
      result,
      tree,
      ["include", "end", "true", "nil", "Foo", "_state9", "state9", "yes", "no", "fallback"]
    )

    ternaries = tree.nodes.select(&.kind.ternary?)
    ternaries.size.should eq(2)
    first = ternaries[0]
    tree.resolve(first.children[1]).value.should eq("yes")
    tree.resolve(first.children[2]).value.should eq("no")
    second = ternaries[1]
    tree.resolve(second.children[1]).kind.var?.should be_true
    tree.resolve(second.children[2]).value.should eq("fallback")

    named_values = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
    named_values.size.should eq(7)
    named_values.each do |argument|
      tree.resolve(argument.children.first).kind.to_s.should eq("SymbolLiteral")
    end
  end

  it "keeps an unspaced named-argument label colon separate from its Var value" do
    source = "class NamedColonBoundary\n  def value(input : String)\n    consume(mode:input)\n  end\nend\n"
    result = symbol_literal_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    arguments = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
    arguments.size.should eq(1)
    argument = arguments.first
    argument.children.size.should eq(1)
    argument.name.should eq("mode")
    key_span = argument.name_span.not_nil!
    symbol_literal_source(result, key_span).should eq("mode")
    value = tree.resolve(argument.children.first)
    value.kind.var?.should be_true
    value.name.should eq("input")
    tree.nodes.count { |node| node.kind.to_s == "SymbolLiteral" }.should eq(0)
  end

  it "composes terminal suffix symbols with equality operators and ternary separators" do
    source = <<-CRYSTAL
      class SymbolSuffixComposition
        def value(condition : Bool)
          consume(:ready?, :ready!, :writer=)
          :name==:other
          :name!=:other
          condition ? :ready! : :fallback
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbol_literal_assert_exact_nodes(
      result,
      tree,
      ["ready?", "ready!", "writer=", "name", "other", "name", "other", "ready!", "fallback"]
    )

    comparisons = tree.nodes.select do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && ["==", "!="].includes?(node.name)
    end
    comparisons.map(&.name).should eq(["==", "!="])
    comparisons.each_with_index do |comparison, index|
      comparison.children.size.should eq(2)
      tree.resolve(comparison.children.first).value.should eq("name")
      tree.resolve(comparison.children.last).value.should eq("other")
      symbol_literal_source(result, comparison.span).should eq(index == 0 ? ":name==:other" : ":name!=:other")
    end

    ternary = tree.nodes.find(&.kind.ternary?).not_nil!
    tree.resolve(ternary.children[1]).value.should eq("ready!")
    tree.resolve(ternary.children[2]).value.should eq("fallback")
  end

  it "composes logical, index, and tuple symbols through later expressions" do
    source = <<-CRYSTAL
      class SymbolTupleComposition
        def value(flag : Bool, items : Hash(Symbol, Int32))
          flag && :ready
          flag || :or_ready
          !:negated
          items[:index_key]
          {:left, :right}
          {flag ? :yes : :no, :tail}
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbol_literal_assert_exact_nodes(result, tree, ["ready", "or_ready", "negated", "index_key", "left", "right", "yes", "no", "tail"])

    logical = tree.nodes.find(&.kind.and?).not_nil!
    tree.resolve(logical.children.last).kind.to_s.should eq("SymbolLiteral")
    tree.resolve(logical.children.last).value.should eq("ready")

    logical_or = tree.nodes.find(&.kind.or?).not_nil!
    tree.resolve(logical_or.children.last).kind.to_s.should eq("SymbolLiteral")
    tree.resolve(logical_or.children.last).value.should eq("or_ready")

    index_read = tree.nodes.find { |node| node.call_form == AdamasV2::CallForm::IndexRead }.not_nil!
    index_read.children.size.should eq(2)
    tree.resolve(index_read.children.first).name.should eq("items")
    index_value = tree.resolve(index_read.children.last)
    index_value.kind.to_s.should eq("SymbolLiteral")
    index_value.value.should eq("index_key")

    tuples = tree.nodes.select { |node| node.kind.to_s == "TupleLiteral" }
    tuples.size.should eq(2)
    tuples.map(&.span.start_byte).should eq(tuples.map(&.span.start_byte).sort)
    tuples.first.children.map { |ref| tree.resolve(ref).value }.should eq(["left", "right"])
    later_values = tuples.last.children.map { |ref| tree.resolve(ref) }
    later_values.size.should eq(2)
    later_values.first.kind.ternary?.should be_true
    later_values.last.kind.to_s.should eq("SymbolLiteral")
    later_values.last.value.should eq("tail")
  end

  it "admits a SymbolLiteral as a typed-local initializer" do
    source = "class SymbolTypedLocalProbe\n  def value\n    mode : Symbol = :ready\n    mode\n  end\nend\n"
    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    initializer = tree.resolve(declaration.children.last)
    initializer.kind.to_s.should eq("SymbolLiteral")
    initializer.value.should eq("ready")
    symbol_literal_source(result, initializer.span).should eq(":ready")
    symbol_literal_assert_exact_nodes(result, tree, ["ready"])
  end

  it "admits a SymbolLiteral as a nominal property initializer" do
    source = "class SymbolPropertyProbe\n  property mode : Symbol = :ready\nend\n"
    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.type_declaration?).not_nil!
    declaration.children.size.should eq(3)
    initializer = tree.resolve(declaration.children.last)
    initializer.kind.to_s.should eq("SymbolLiteral")
    initializer.value.should eq("ready")
    symbol_literal_source(result, initializer.span).should eq(":ready")
    symbol_literal_assert_exact_nodes(result, tree, ["ready"])
  end

  it "rejects an unspaced symbol command that consumes the ternary separator" do
    source = <<-CRYSTAL
      class SymbolTernaryBoundary
        def value(condition : Bool, value : String)
          condition ? value :fallback
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    range = issue.range.as(AdamasV2::SourceSpan)
    method_end_start = source.index("end").not_nil!.to_i64
    range.start_byte.should eq(method_end_start)
    range.end_byte.should eq(method_end_start + 3)
    symbol_literal_source(result, range).should eq("end")
  end

  it "keeps symbol case subjects and when conditions within the public parser" do
    source = <<-CRYSTAL
      class SymbolCaseBoundary
        def value
          case :case
          when :when, :other
            :body
            :last
          else
            :fallback
          end
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    case_node.children.size.should eq(3)
    subject = tree.resolve(case_node.children.first)
    subject.kind.to_s.should eq("SymbolLiteral")
    subject.value.should eq("case")

    when_arm = tree.resolve(case_node.children[1])
    when_arm.kind.when_arm?.should be_true
    case_node.children[1].should eq(when_arm.ref)
    header = tree.resolve(when_arm.children.first)
    header.kind.when_header?.should be_true
    when_conditions = header.children.map { |ref| tree.resolve(ref) }
    when_conditions.map(&.value).should eq(["when", "other"])
    when_conditions.each { |condition| condition.kind.to_s.should eq("SymbolLiteral") }

    when_body = tree.resolve(when_arm.children.last)
    when_body.kind.when_body?.should be_true
    when_arm.children.should eq([header.ref, when_body.ref])
    when_values = when_body.children.map { |ref| tree.resolve(ref) }
    when_values.map(&.value).should eq(["body", "last"])
    when_values.each { |body_value| body_value.kind.to_s.should eq("SymbolLiteral") }

    else_arm = tree.resolve(case_node.children.last)
    else_arm.kind.else_arm?.should be_true
    case_node.children.last.should eq(else_arm.ref)
    else_values = else_arm.children.map { |ref| tree.resolve(ref) }
    else_values.map(&.value).should eq(["fallback"])
    else_values.each { |body_value| body_value.kind.to_s.should eq("SymbolLiteral") }

    symbol_literal_assert_exact_nodes(
      result,
      tree,
      ["case", "when", "other", "body", "last", "fallback"]
    )
  end

  it "keeps a protected symbol expression within the public Begin/rescue parser" do
    source = <<-CRYSTAL
      class SymbolBeginRescueBoundary
        def value
          begin
            :rescue
          rescue problem: Fault::Primary
            return 0
          end
        end
      end
      CRYSTAL

    result = symbol_literal_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    protected_node = tree.resolve(begin_node.children.first)
    protected_node.kind.to_s.should eq("SymbolLiteral")
    protected_node.value.should eq("rescue")
    symbol_literal_assert_exact_nodes(result, tree, ["rescue"])
  end
end
