require "../spec_helper"

private def statement_sequence_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("statement-sequence", "mem://statement-sequence/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def statement_sequence_body(tree : AdamasV2::SyntaxTree, body : AdamasV2::SyntaxNode) : Array(AdamasV2::SyntaxNode)
  if body.kind.function_body? || body.kind.method_body?
    return [] of AdamasV2::SyntaxNode if body.children.empty?
    body = tree.resolve(body.children.first)
  end

  return [] of AdamasV2::SyntaxNode if body.kind.nop?
  return body.children.map { |child| tree.resolve(child) } if body.kind.expressions?

  [body]
end

private def statement_sequence_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  statement_sequence_text(tree, node.span)
end

private def statement_sequence_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "shared statement-sequence grammar characterization" do
  it "preserves ordered newline- and semicolon-separated statements in scalar and nominal bodies" do
    scalar = statement_sequence_parse("def scalar() : Int32\n  first = 1; second = 2\n  first\nend\n")
    scalar.status.should eq(AdamasV2::ParseStatus::Complete), scalar.issue.try(&.message)
    scalar_tree = scalar.tree.not_nil!
    scalar_function = scalar_tree.nodes.find!(&.kind.function_def?)
    scalar_body = scalar_tree.resolve(scalar_function.children.last)
    scalar_body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    statement_sequence_body(scalar_tree, scalar_body).map { |node| statement_sequence_text(scalar_tree, node) }
      .should eq(["first = 1", "second = 2", "first"])

    nominal = statement_sequence_parse(<<-CR)
      module StatementSequenceNominal
        def nominal() : Int32
          first = 1; second = 2
          first
        end
      end
      CR
    nominal.status.should eq(AdamasV2::ParseStatus::Complete), nominal.issue.try(&.message)
    nominal_tree = nominal.tree.not_nil!
    method = nominal_tree.nodes.find!(&.kind.method_def?)
    method_body = nominal_tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    statement_sequence_body(nominal_tree, method_body).map { |node| statement_sequence_text(nominal_tree, node) }
      .should eq(["first = 1", "second = 2", "first"])
  end

  it "preserves nested scalar and nominal control-body statement order" do
    scalar = statement_sequence_parse(<<-CR)
      def scalar_control(flag : Bool) : Int32
        if flag
          first = 1
          second = 2
        else
          third = 3
          third
        end
        first
      end
      CR
    scalar.status.should eq(AdamasV2::ParseStatus::Complete), scalar.issue.try(&.message)
    scalar_tree = scalar.tree.not_nil!
    scalar_if = scalar_tree.nodes.find!(&.kind.if?)
    scalar_then = statement_sequence_body(scalar_tree, scalar_tree.resolve(scalar_if.children[1]))
    scalar_else = statement_sequence_body(scalar_tree, scalar_tree.resolve(scalar_if.children[2]))
    scalar_then.map { |node| statement_sequence_text(scalar_tree, node) }.should eq(["first = 1", "second = 2"])
    scalar_else.map { |node| statement_sequence_text(scalar_tree, node) }.should eq(["third = 3", "third"])

    nominal = statement_sequence_parse(<<-CR)
      class StatementSequenceControl
        def nominal(flag : Bool) : Int32
          if flag
            first = 1
            second = 2
          else
            third = 3
            third
          end
          first
        end
      end
      CR
    nominal.status.should eq(AdamasV2::ParseStatus::Complete), nominal.issue.try(&.message)
    nominal_tree = nominal.tree.not_nil!
    nominal_if = nominal_tree.nodes.find!(&.kind.if?)
    nominal_then = statement_sequence_body(nominal_tree, nominal_tree.resolve(nominal_if.children[1]))
    nominal_else = statement_sequence_body(nominal_tree, nominal_tree.resolve(nominal_if.children[2]))
    nominal_then.map { |node| statement_sequence_text(nominal_tree, node) }.should eq(["first = 1", "second = 2"])
    nominal_else.map { |node| statement_sequence_text(nominal_tree, node) }.should eq(["third = 3", "third"])
  end

  it "keeps adjacent same-line statements outside the sequence grammar" do
    {
      "def scalar() : Int32\n  first = 1 second = 2\nend\n",
      "class C\n  def nominal() : Int32\n    first = 1 second = 2\n  end\nend\n",
    }.each do |source|
      result = statement_sequence_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "accepts empty function bodies and empty scalar/nominal control arms" do
    function = statement_sequence_parse("def empty() : Int32\nend\n")
    function.status.should eq(AdamasV2::ParseStatus::Complete), function.issue.try(&.message)
    function_body = function.tree.not_nil!.nodes.find!(&.kind.function_body?)
    function_body.children.should be_empty

    scalar_source = <<-CR
      def empty_control(flag : Bool) : Int32
        if flag
        end
      end
      CR
    scalar_control = statement_sequence_parse(scalar_source)
    scalar_control.status.should eq(AdamasV2::ParseStatus::Complete), scalar_control.issue.try(&.message)
    scalar_tree = scalar_control.tree.not_nil!
    scalar_control.root.should eq(scalar_tree.root)
    scalar_if = scalar_tree.nodes.find!(&.kind.if?)
    scalar_if.children.size.should eq(3)
    scalar_condition = scalar_tree.resolve(scalar_if.children[0])
    scalar_condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    scalar_condition.name.should eq("flag")
    statement_sequence_text(scalar_tree, scalar_condition).should eq("flag")
    scalar_then = scalar_tree.resolve(scalar_if.children[1])
    scalar_else = scalar_tree.resolve(scalar_if.children[2])
    scalar_then.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    scalar_else.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    scalar_end = scalar_if.end_span.not_nil!
    statement_sequence_text(scalar_tree, scalar_end).should eq("end")
    scalar_if.span.end_byte.should eq(scalar_end.end_byte)

    nominal_source = <<-CR
      class C
        def empty_control(flag : Bool) : Int32
          if flag
          end
        end
      end
      CR
    nominal_control = statement_sequence_parse(nominal_source)
    nominal_control.status.should eq(AdamasV2::ParseStatus::Complete), nominal_control.issue.try(&.message)
    nominal_tree = nominal_control.tree.not_nil!
    nominal_control.root.should eq(nominal_tree.root)
    nominal_if = nominal_tree.nodes.find!(&.kind.if?)
    nominal_if.children.size.should eq(3)
    nominal_if_body = nominal_tree.resolve(nominal_if.children[1])
    nominal_if_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    nominal_tree.resolve(nominal_if.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    nominal_end = nominal_if.end_span.not_nil!
    statement_sequence_text(nominal_tree, nominal_end).should eq("end")
    nominal_if.span.end_byte.should eq(nominal_end.end_byte)
  end

  it "admits a Case statement after a semicolon in an If body" do
    result = statement_sequence_parse(<<-CR)
      class C
        def f(value : Int32) : Int32
          if value > 0; case value
            when 1
              2
          end
          end
        end
      end
      CR
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find do |node|
      node.kind.if? && statement_sequence_text(tree, node).starts_with?("if value > 0")
    end.not_nil!
    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    condition.call_form.should eq(AdamasV2::CallForm::Operator)
    condition.name.should eq(">")
    statement_sequence_text(tree, condition).should eq("value > 0")
    condition_operands = condition.children.map { |ref| tree.resolve(ref) }
    condition_operands.size.should eq(2)
    condition_operands[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    condition_operands[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    statement_sequence_text(tree, condition_operands[0]).should eq("value")
    statement_sequence_text(tree, condition_operands[1]).should eq("0")
    body = statement_sequence_body(tree, tree.resolve(control.children[1]))
    body.size.should eq(1)
    body.first.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    statement_sequence_text(tree, body.first).should start_with("case value")
    statement_sequence_text(tree, body.first.end_span.not_nil!).should eq("end")
  end

  it "rejects unexpected post-statement control keywords in scalar and nominal bodies" do
    sources = {
      "def scalar(flag : Bool) : Int32\n  if flag\n    1 then\n    2\n  end\nend\n",
      "class C\n  def nominal(flag : Bool) : Int32\n    if flag\n      1 then\n      2\n    end\n  end\nend\n",
    }

    sources.each do |source|
      result = statement_sequence_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
      result.root.should be_nil

      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      issue.message.should eq("unexpected keyword then")
      issue_range = issue.range.as(AdamasV2::SourceSpan)
      start_byte = source.index("then").not_nil!.to_i64
      issue_range.start_byte.should eq(start_byte)
      issue_range.end_byte.should eq(start_byte + 4)
      String.new(source.to_slice[issue_range.start_byte.to_i...issue_range.end_byte.to_i]).should eq("then")
    end
  end

  it "admits symbol literals as entries in a nominal control body" do
    source = <<-CR
      module ControlSymbolEntry
        def value() : Symbol
          if true
            :ready
          else
            :waiting
          end
        end
      end
      CR
    result = statement_sequence_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    result.root.should eq(tree.root)
    method = tree.nodes.find!(&.kind.method_def?)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body = statement_sequence_body(tree, method_body)
    body.size.should eq(1)

    control = body.first
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    statement_sequence_text(tree, condition).should eq("true")
    then_symbol = tree.resolve(control.children[1])
    then_symbol.kind.should eq(AdamasV2::SyntaxNodeKind::SymbolLiteral)
    then_symbol.value.should eq("ready")
    statement_sequence_text(tree, then_symbol).should eq(":ready")
    else_symbol = tree.resolve(control.children[2])
    else_symbol.kind.should eq(AdamasV2::SyntaxNodeKind::SymbolLiteral)
    else_symbol.value.should eq("waiting")
    statement_sequence_text(tree, else_symbol).should eq(":waiting")
    ending = control.end_span.not_nil!
    statement_sequence_text(tree, ending).should eq("end")
    control.span.end_byte.should eq(ending.end_byte)
  end
end
