require "../spec_helper"

private def common_assignment_constant_scope_parse(source : String) : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new(
    "common-assignment-constant-scope-spec",
    "mem://common-assignment-constant-scope-spec",
    "root"
  )
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def common_assignment_constant_scope_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_assignment_constant_scope_expect_issue(
  source : String,
  status : AdamasV2::ParseStatus,
  assignment_occurrence : Int32 = 0,
  label : String = "Path assignment",
) : AdamasV2::ParseResult
  result = common_assignment_constant_scope_parse(source)
  result.status.should eq(status), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.root.should be_nil, label
  issue = result.issue.not_nil!
  expected_code = if status == AdamasV2::ParseStatus::Rejected
                    AdamasV2::ParseIssueCode::InvalidAssignmentTarget
                  else
                    AdamasV2::ParseIssueCode::UnsupportedSyntax
                  end
  issue.code.should eq(expected_code), label
  span = issue.range.as(AdamasV2::SourceSpan)
  common_assignment_constant_scope_text(result, span).should eq("="), label

  offset = 0
  assignment_occurrence.times do
    offset = source.index('=', offset).not_nil! + 1
  end
  expected_start = source.index('=', offset).not_nil!.to_i64
  span.start_byte.should eq(expected_start), label
  span.end_byte.should eq(expected_start + 1), label
  result
end

describe "common assignment Path-target classification" do
  it "keeps direct nominal constant assignment on its dedicated production" do
    source = "class C\n  VERSION = 1\nend\n"
    result = common_assignment_constant_scope_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(result.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i]).should eq("VERSION")
    value = tree.resolve(assignment.children[1])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    String.new(result.revision.bytes[assignment.span.start_byte.to_i...assignment.span.end_byte.to_i]).should eq("VERSION = 1")
  end

  it "keeps Pin-valid Path assignments tree-free until Path targets are implemented" do
    expect_issue = AdamasV2::ParseStatus::Unsupported
    [
      {"top-level Path target", "VERSION = 1\n", 0},
      {"parenthesized assignment value", "(VERSION = 1)\n", 0},
      {"nested local assignment value", "value = VERSION = 1\n", 1},
      {"call argument", "consume(VERSION = 1)\n", 0},
      {"control body", "if true\n  VERSION = 1\nend\n", 0},
    ].each do |label, source, occurrence|
      common_assignment_constant_scope_expect_issue(source, expect_issue, occurrence, label)
    end
  end

  it "rejects Path assignments in definition and constant-initializer scopes" do
    common_assignment_constant_scope_expect_issue(
      "def read() : Int32\n  VERSION = 1\n  1\nend\n",
      AdamasV2::ParseStatus::Rejected
    )
    common_assignment_constant_scope_expect_issue(
      "class C\n  def read() : Int32\n    VERSION = 1\n    1\n  end\nend\n",
      AdamasV2::ParseStatus::Rejected
    )
    common_assignment_constant_scope_expect_issue(
      "class C\n  OUTER = (INNER = 2)\nend\n",
      AdamasV2::ParseStatus::Rejected,
      1
    )
  end

  it "rejects a Path assignment inside a nominal method parameter default" do
    source = "class C\n  def read(argument : Int32 = (VERSION = 1)) : Int32\n    argument\n  end\nend\n"
    common_assignment_constant_scope_expect_issue(
      source,
      AdamasV2::ParseStatus::Rejected,
      1,
      "nominal method parameter default"
    )
  end

  it "keeps a bare Path expression valid as a nominal method parameter default" do
    source = "class C\n  def read(argument : Int32 = VERSION) : Int32\n    argument\n  end\nend\n"
    result = common_assignment_constant_scope_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::MethodParameter && node.name == "argument"
    end.not_nil!
    parameter.children.size.should eq(2)
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    value = tree.resolve(default.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    common_assignment_constant_scope_text(result, value.span).should eq("VERSION")
  end

  it "continues to reject grouped and binary assignment targets" do
    common_assignment_constant_scope_expect_issue("(VERSION) = 1\n", AdamasV2::ParseStatus::Rejected)
    common_assignment_constant_scope_expect_issue("value + VERSION = 1\n", AdamasV2::ParseStatus::Rejected)
  end
end

module AdamasV2
  describe "ParseSession lexical assignment scopes" do
    it "restores independent definition and constant-RHS scopes after nesting and exceptions" do
      revision = SourceRevision.capture(
        SourceUnitKey.new("assignment-scope-state", "mem://assignment-scope-state", "root"),
        "scope".to_slice
      )
      session = ParseSession.new(revision, ParseBudget.new)
      point = SourceSpan.new(revision, 0_i64, 0_i64)
      session.definition_scope?.should be_false
      session.constant_assignment_rhs?.should be_false

      expect_raises(ParserAbort) do
        session.with_definition_scope do
          session.with_constant_assignment_rhs_scope do
            session.definition_scope?.should be_true
            session.constant_assignment_rhs?.should be_true
            session.unsupported(point, "forced nested scope failure")
          end
        end
      end
      session.definition_scope?.should be_false
      session.constant_assignment_rhs?.should be_false

      session.with_definition_scope do
        session.definition_scope?.should be_true
        session.constant_assignment_rhs?.should be_false
        session.with_constant_assignment_rhs_scope do
          session.definition_scope?.should be_true
          session.constant_assignment_rhs?.should be_true
          session.with_definition_scope do
            expect_raises(ParserAbort) do
              session.with_constant_assignment_rhs_scope do
                session.unsupported(point, "forced inner scope failure")
              end
            end
            # Both inner counters unwind while their outer scopes remain active.
            session.definition_scope?.should be_true
            session.constant_assignment_rhs?.should be_true
          end
          session.definition_scope?.should be_true
          session.constant_assignment_rhs?.should be_true
        end
        session.definition_scope?.should be_true
        session.constant_assignment_rhs?.should be_false
      end
      session.definition_scope?.should be_false
      session.constant_assignment_rhs?.should be_false
    end

    it "restores a real method definition scope when a later parameter default fails" do
      source = "def read(first : Int32 = temporary = 1, second : Int32 = ) : Int32\n  1\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("assignment-scope-method-failure", "mem://assignment-scope-method-failure", "root"),
        source.to_slice
      )
      session = ParseSession.new(revision, ParseBudget.new)
      session.bind("outer")
      body_called = false
      statements = ->(context : StatementContext, slot : StatementSlot) do
        body_called = true
        session.append(SyntaxNodeKind::NumberLiteral, session.eof_span, value: "1")
      end
      parser = MethodParser.new(session, ExpressionParser.new(session))

      failure = expect_raises(ParserAbort) do
        parser.parse_definition(session.current_token.not_nil!, statements, StatementContext::NominalBody)
      end
      failure.status.should eq(ParseStatus::Rejected)
      failure.issue.code.should eq(ParseIssueCode::ExpectedExpression)
      expected_start = source.index(')').not_nil!.to_i64
      failure_range = failure.issue.range.as(SourceSpan)
      failure_range.start_byte.should eq(expected_start)
      failure_range.end_byte.should eq(expected_start + 1)

      body_called.should be_false
      session.binding_state("outer").should eq(ParseBindingState::Bound)
      session.binding_state("temporary").should be_nil
      session.binding_state("first").should be_nil
      session.binding_state("second").should be_nil
      session.definition_scope?.should be_false
      session.constant_assignment_rhs?.should be_false
    end
  end
end
