require "../spec_helper"

private def common_op_assignment_parse(
  source : String,
  label : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-op-assignment", "mem://common-op-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def common_op_assignment_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_op_assignment_node!(
  result : AdamasV2::ParseResult,
  expression : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  tree.nodes.find do |node|
    node.kind.op_assign? && common_op_assignment_text(result, node.span) == expression
  end.not_nil!
end

private def common_op_assignment_assert_shape(
  result : AdamasV2::ParseResult,
  expression : String,
  target_text : String,
  target_kind : AdamasV2::SyntaxNodeKind,
  target_name : String?,
  operator : String,
  value_text : String,
) : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  write = common_op_assignment_node!(result, expression)
  write.children.size.should eq(2)
  target = tree.resolve(write.children.first)
  value = tree.resolve(write.children.last)
  target.kind.should eq(target_kind)
  target.name.should eq(target_name)
  target.ref.should_not eq(value.ref)
  common_op_assignment_text(result, target.span).should eq(target_text)
  common_op_assignment_text(result, value.span).should eq(value_text)
  common_op_assignment_text(result, write.span).should eq(expression)
  write.span.start_byte.should eq(target.span.start_byte)
  write.span.end_byte.should eq(value.span.end_byte)
  write.name.should eq(operator.byte_slice(0, operator.bytesize - 1))
  operator_start = target.span.end_byte
  while operator_start < result.revision.byte_size &&
        result.revision.byte_at(operator_start).in?(0x20_u8, 0x09_u8)
    operator_start += 1
  end
  operator_span = write.name_span.not_nil!
  operator_span.validate_for!(result.revision)
  operator_span.start_byte.should eq(operator_start)
  operator_span.end_byte.should eq(operator_start + operator.bytesize.to_i64)
  common_op_assignment_text(result, operator_span).should eq(operator)
  write
end

private def common_op_assignment_refused(
  source : String,
  label : String,
  marker : String,
  expected_status : AdamasV2::ParseStatus = AdamasV2::ParseStatus::Rejected,
  expected_code : AdamasV2::ParseIssueCode? = nil,
) : Nil
  result = common_op_assignment_parse(source, label)
  result.status.should eq(expected_status), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, "#{label}: rejected source published a tree"
  result.root.should be_nil, "#{label}: rejected source published a root"
  issue = result.issue.not_nil!
  if code = expected_code
    issue.code.should eq(code), "#{label}: #{issue.message}"
  end
  issue.range.should be_a(AdamasV2::SourceSpan), "#{label}: diagnostic range is not a source span"
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  start_byte = String.new(result.revision.bytes).index(marker).not_nil!.to_i64
  span.start_byte.should eq(start_byte), "#{label}: diagnostic starts at the wrong byte"
  span.end_byte.should eq(start_byte + marker.bytesize.to_i64), "#{label}: diagnostic ends at the wrong byte"
end

private def common_op_assignment_regex_unsupported(source : String, label : String) : Nil
  result = common_op_assignment_parse(source, "regex-prefix-#{label}")
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, "#{label}: unsupported source published a tree"
  result.root.should be_nil, "#{label}: unsupported source published a root"
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), "#{label}: #{issue.message}"
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  slash_start = source.index("/=").not_nil!.to_i64
  span.start_byte.should eq(slash_start), "#{label}: diagnostic does not begin at the regex prefix"
  (span.end_byte > span.start_byte).should be_true, "#{label}: empty diagnostic span"
  (span.end_byte <= result.revision.byte_size).should be_true, "#{label}: diagnostic exceeds this revision"
end

describe "common compound assignment grammar" do
  it "keeps a root regex prefix tree-free and unsupported" do
    common_op_assignment_regex_unsupported("/=abc/\n", "root")
  end

  it "keeps an assignment-RHS regex prefix tree-free and unsupported" do
    common_op_assignment_regex_unsupported("pattern = /=abc/\n", "assignment-rhs")
  end

  it "keeps a parenthesized call-argument regex prefix tree-free and unsupported" do
    common_op_assignment_regex_unsupported("consume(/=abc/)\n", "call-argument")
  end

  it "keeps a comma-delimited call-argument regex prefix tree-free and unsupported" do
    common_op_assignment_regex_unsupported("consume(1, /=abc/, 3)\n", "call-argument-after-comma")
  end

  it "keeps a grouped regex prefix tree-free and unsupported" do
    common_op_assignment_regex_unsupported("(/=abc/)\n", "grouped")
  end

  it "does not mistake completed literal atoms or command names for regex-prefix positions" do
    {
      {"true /= 1", "true-slash-target"},
      {"false /= 1", "false-slash-target"},
      {"nil /= 1", "nil-slash-target"},
      {"consume /=abc/", "command-call-ambiguity"},
    }.each do |source, label|
      common_op_assignment_refused(
        source,
        label,
        "/=",
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::InvalidAssignmentTarget
      )
    end
  end

  it "charges recursive compound RHS parsing to the nesting budget" do
    budget = AdamasV2::ParseBudget.new(max_nesting: 1)
    nested = common_op_assignment_parse(
      "counter = 0; counter += counter += 1",
      "nested-rhs-budget",
      budget
    )
    nested.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    nested.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    nested.tree.should be_nil
    nested.root.should be_nil

    single = common_op_assignment_parse("counter = 0; counter += 1", "single-rhs-budget", budget)
    single.status.should eq(AdamasV2::ParseStatus::Complete), single.issue.try(&.message)
    single.tree.should_not be_nil
  end

  it "publishes each pinned assignment operator once for a previously bound local" do
    {
      {"+=", "+"}, {"-=", "-"}, {"*=", "*"}, {"/=", "/"}, {"%=", "%"},
      {"|=", "|"}, {"&=", "&"}, {"^=", "^"}, {"**=", "**"}, {"<<=", "<<"},
      {">>=", ">>"}, {"||=", "||"}, {"&&=", "&&"}, {"//=", "//"},
      {"&+=", "&+"}, {"&-=", "&-"}, {"&*=", "&*"},
    }.each_with_index do |(spelling, stem), index|
      source = "counter = 0\ncounter #{spelling} 1\n"
      result = common_op_assignment_parse(source, "local-operator-#{index}")
      write = common_op_assignment_assert_shape(
        result,
        "counter #{spelling} 1",
        "counter",
        AdamasV2::SyntaxNodeKind::Var,
        "counter",
        spelling,
        "1"
      )
      write.name.should eq(stem)
      result.tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(1)
    end
  end

  it "does not fold an operator and a separated equals sign into compound assignment" do
    {
      {"floor-division", "counter = 0\ncounter // = 1"},
      {"slash", "counter = 0\ncounter / = 1"},
      {"power", "counter = 0\ncounter ** = 1"},
      {"star", "counter = 0\ncounter * = 1"},
      {"shift-left", "counter = 0\ncounter << = 1"},
      {"shift-right", "counter = 0\ncounter >> = 1"},
      {"logical-or", "counter = false\ncounter || = true"},
      {"logical-and", "counter = false\ncounter && = true"},
      {"checked-add-adjacent", "counter = 0\ncounter &+ = 1"},
      {"checked-subtract-adjacent", "counter = 0\ncounter &- = 1"},
      {"checked-multiply-adjacent", "counter = 0\ncounter &* = 1"},
      {"checked-add-separated", "counter = 0\ncounter & + = 1"},
      {"checked-subtract-separated", "counter = 0\ncounter & - = 1"},
      {"checked-multiply-separated", "counter = 0\ncounter & * = 1"},
    }.each do |label, source|
      result = common_op_assignment_parse(source, "separated-operator-equals-#{label}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end
  end

  it "supports logical compound assignment on local, ivar, cvar, and index targets" do
    source = <<-CRYSTAL
      class CommonLogicalAssignmentTargets
        @@enabled = false
        @@enabled ||= true

        def update(items : Array(Bool), index : Int32) : Bool
          @enabled ||= true
          items[index] &&= @enabled
          ready = false
          ready ||= items[index]
          ready &&= @enabled
          ready
        end
      end
      CRYSTAL
    result = common_op_assignment_parse(source, "logical-targets")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    writes = tree.nodes.select(&.kind.op_assign?)
    writes.map { |node| node.name.not_nil! }.should eq(["||", "||", "&&", "||", "&&"])
    writes.each do |node|
      span = node.name_span.not_nil!
      (span.end_byte - span.start_byte).should eq(node.name.not_nil!.bytesize.to_i64 + 1)
    end
  end

  it "preserves right association and horizontal-only target spacing for logical operators" do
    source = "left = false; right = true; left  ||= right &&= false"
    result = common_op_assignment_parse(source, "logical-right-association")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    outer = common_op_assignment_node!(result, "left  ||= right &&= false")
    outer.name.should eq("||")
    rhs = result.tree.not_nil!.resolve(outer.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::OpAssign)
    rhs.name.should eq("&&")

    newline = "ready = false\nready\n ||= true"
    common_op_assignment_refused(
      newline,
      "logical-target-newline",
      "||=",
      AdamasV2::ParseStatus::Rejected,
      AdamasV2::ParseIssueCode::InvalidAssignmentTarget
    )
  end

  it "admits logical compound assignments on property targets and rejects invalid lvalues" do
    property_source = <<-CRYSTAL
      class CommonLogicalPropertyTarget
        def update(record) : Bool
          record.enabled ||= true
        end
      end
      CRYSTAL
    property_result = common_op_assignment_parse(property_source, "logical-property-target")
    common_op_assignment_assert_shape(
      property_result,
      "record.enabled ||= true",
      "record.enabled",
      AdamasV2::SyntaxNodeKind::Call,
      "enabled",
      "||=",
      "true"
    )

    {"1 ||= true", "false &&= true"}.each_with_index do |source, index|
      common_op_assignment_refused(
        source,
        "logical-invalid-target-#{index}",
        index == 0 ? "||=" : "&&=",
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::InvalidAssignmentTarget
      )
    end
  end

  it "rejects nominal constant compound targets over the entire operator token" do
    source = "Widget ||= 1"
    result = common_op_assignment_parse(source, "nominal-constant-logical-compound")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    start_byte = source.index("||=").not_nil!.to_i64
    span.start_byte.should eq(start_byte)
    span.end_byte.should eq(start_byte + 3)
  end

  it "preserves IVar and CVar targets in their measured method and nominal owners" do
    source = <<-CRYSTAL
      class CommonOpAssignmentOwners
        @@counter = 0
        @@counter += 1

        def update : Int32
          @counter += 2
          @counter
        end

        private def self.bump : Int32
          @@counter -= 3
          @@counter
        end
      end
      CRYSTAL
    result = common_op_assignment_parse(source, "variable-owner-targets")
    nominal = common_op_assignment_assert_shape(
      result,
      "@@counter += 1",
      "@@counter",
      AdamasV2::SyntaxNodeKind::ClassVariable,
      "@@counter",
      "+=",
      "1"
    )
    ivar = common_op_assignment_assert_shape(
      result,
      "@counter += 2",
      "@counter",
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@counter",
      "+=",
      "2"
    )
    cvar_method = common_op_assignment_assert_shape(
      result,
      "@@counter -= 3",
      "@@counter",
      AdamasV2::SyntaxNodeKind::ClassVariable,
      "@@counter",
      "-=",
      "3"
    )
    nominal.ref.should_not eq(ivar.ref)
    nominal.ref.should_not eq(cvar_method.ref)
    ivar.ref.should_not eq(cvar_method.ref)
    result.tree.not_nil!.nodes.count(&.kind.op_assign?).should eq(3)
  end

  it "keeps zero, one, and plural index targets ordered as IndexRead children" do
    source = <<-CRYSTAL
      class CommonOpAssignmentIndices
        def update(items : Array(Int32), i : Int32, j : Int32) : Int32
          items[i] += 1
          items[i, j] -= 2
          items[] *= 3
          make()[i, j] += 4
          0
        end
      end
      CRYSTAL
    result = common_op_assignment_parse(source, "index-targets")
    tree = result.tree
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    syntax = tree.not_nil!
    {
      {"items[i] += 1", "items[i]", ["items", "i"], "+=", "1"},
      {"items[i, j] -= 2", "items[i, j]", ["items", "i", "j"], "-=", "2"},
      {"items[] *= 3", "items[]", ["items"], "*=", "3"},
      {"make()[i, j] += 4", "make()[i, j]", ["make()", "i", "j"], "+=", "4"},
    }.each do |expression, target_text, children_text, spelling, value_text|
      write = common_op_assignment_node!(result, expression)
      write.children.size.should eq(2)
      target = syntax.resolve(write.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      target.call_form.should eq(AdamasV2::CallForm::IndexRead)
      target.name.should eq("[]")
      common_op_assignment_text(result, target.span).should eq(target_text)
      children = target.children.map { |ref| syntax.resolve(ref) }
      children.size.should eq(children_text.size)
      children.each_with_index do |child, index|
        common_op_assignment_text(result, child.span).should eq(children_text[index])
      end
      operator_span = write.name_span.not_nil!
      common_op_assignment_text(result, operator_span).should eq(spelling)
      value = syntax.resolve(write.children.last)
      common_op_assignment_text(result, value.span).should eq(value_text)
      write.span.start_byte.should eq(target.span.start_byte)
      write.span.end_byte.should eq(value.span.end_byte)
    end
    syntax.nodes.count(&.kind.op_assign?).should eq(4)

    call_target = syntax.resolve(common_op_assignment_node!(result, "make()[i, j] += 4").children.first)
    receiver = syntax.resolve(call_target.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    receiver.name.should eq("make")
  end

  it "accepts newline and comment RHS trivia with typed arrays for each admitted target owner" do
    {
      {"local", "counter = [] of Int32\ncounter +=\n  [] of Int32", "counter +=\n  [] of Int32", "counter", AdamasV2::SyntaxNodeKind::Var},
      {"local-comment", "counter = [] of Int32\ncounter += # RHS follows comment\n  [] of Int32", "counter += # RHS follows comment\n  [] of Int32", "counter", AdamasV2::SyntaxNodeKind::Var},
      {"ivar", "class Probe\n  def update\n    @counter +=\n      [] of Int32\n    @counter\n  end\nend", "@counter +=\n      [] of Int32", "@counter", AdamasV2::SyntaxNodeKind::InstanceVariable},
      {"ivar-comment", "class Probe\n  def update\n    @counter += # RHS follows comment\n      [] of Int32\n    @counter\n  end\nend", "@counter += # RHS follows comment\n      [] of Int32", "@counter", AdamasV2::SyntaxNodeKind::InstanceVariable},
      {"cvar", "class Probe\n  private def self.update : Int32\n    @@counter +=\n      [] of Int32\n    @@counter\n  end\nend", "@@counter +=\n      [] of Int32", "@@counter", AdamasV2::SyntaxNodeKind::ClassVariable},
      {"cvar-comment", "class Probe\n  private def self.update : Int32\n    @@counter += # RHS follows comment\n      [] of Int32\n    @@counter\n  end\nend", "@@counter += # RHS follows comment\n      [] of Int32", "@@counter", AdamasV2::SyntaxNodeKind::ClassVariable},
    }.each do |label, source, expression, target_text, target_kind|
      result = common_op_assignment_parse(source, "typed-rhs-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      write = common_op_assignment_node!(result, expression)
      tree = result.tree.not_nil!
      target = tree.resolve(write.children.first)
      value = tree.resolve(write.children.last)
      target.kind.should eq(target_kind)
      common_op_assignment_text(result, target.span).should eq(target_text)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
      common_op_assignment_text(result, value.span).should eq("[] of Int32")
      value.children.size.should eq(1)
      common_op_assignment_text(result, tree.resolve(value.children.first).span).should eq("Int32")
      common_op_assignment_text(result, write.span).should eq(expression)
      tree.nodes.count(&.kind.op_assign?).should eq(1)
    end
  end

  it "preserves direct nominal CVar compound values across newline and comment RHS boundaries" do
    {
      {"array-newline", "@@items +=\n    [] of Int32", AdamasV2::SyntaxNodeKind::ArrayLiteral, "[] of Int32", ["Int32"]},
      {"array-comment", "@@items += # rhs follows comment\n    [] of Int32", AdamasV2::SyntaxNodeKind::ArrayLiteral, "[] of Int32", ["Int32"]},
      {"hash-newline", "@@items +=\n    {} of Int32 => Int32", AdamasV2::SyntaxNodeKind::HashLiteral, "{} of Int32 => Int32", ["Int32", "Int32"]},
      {"hash-comment", "@@items += # rhs follows comment\n    {} of Int32 => Int32", AdamasV2::SyntaxNodeKind::HashLiteral, "{} of Int32 => Int32", ["Int32", "Int32"]},
    }.each do |label, expression, value_kind, value_text, type_children|
      source = "class Box\n  #{expression}\nend\n"
      result = common_op_assignment_parse(source, "nominal-cvar-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      write = common_op_assignment_node!(result, expression)
      tree = result.tree.not_nil!
      target = tree.resolve(write.children.first)
      value = tree.resolve(write.children.last)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
      common_op_assignment_text(result, target.span).should eq("@@items")
      value.kind.should eq(value_kind)
      common_op_assignment_text(result, value.span).should eq(value_text)
      common_op_assignment_text(result, write.span).should eq(expression)
      common_op_assignment_text(result, write.name_span.not_nil!).should eq("+=")
      value.children.map { |ref| common_op_assignment_text(result, tree.resolve(ref).span) }.should eq(type_children)
      tree.nodes.count(&.kind.op_assign?).should eq(1)
    end
  end

  it "preserves a typed-hash RHS in a singleton-method CVar OpAssign" do
    source = "class Box\n  def self.bump : Int32\n    @@items +=\n      {} of Int32 => Int32\n  end\nend\n"
    result = common_op_assignment_parse(source, "method-cvar-hash-newline")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    expression = "@@items +=\n      {} of Int32 => Int32"
    write = common_op_assignment_node!(result, expression)
    tree = result.tree.not_nil!
    target = tree.resolve(write.children.first)
    value = tree.resolve(write.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    common_op_assignment_text(result, target.span).should eq("@@items")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::HashLiteral)
    common_op_assignment_text(result, value.span).should eq("{} of Int32 => Int32")
    value.children.map { |ref| common_op_assignment_text(result, tree.resolve(ref).span) }.should eq(["Int32", "Int32"])
    common_op_assignment_text(result, write.span).should eq(expression)
    common_op_assignment_text(result, write.name_span.not_nil!).should eq("+=")
    tree.nodes.count(&.kind.op_assign?).should eq(1)
  end

  it "keeps the postfix conditional outside the single published target write" do
    source = "class Probe\n  def update\n    @counter += rhs() if flag()\n  end\nend\n"
    result = common_op_assignment_parse(source, "postfix-if")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    common_op_assignment_text(result, conditional.span).should eq("@counter += rhs() if flag()")
    write = common_op_assignment_node!(result, "@counter += rhs()")
    common_op_assignment_text(result, write.span).should eq("@counter += rhs()")
    conditional.children.size.should eq(3)
    common_op_assignment_text(result, tree.resolve(conditional.children[0]).span).should eq("flag()")
    conditional.children[1].should eq(write.ref)
    tree.resolve(conditional.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    tree.nodes.count(&.kind.op_assign?).should eq(1)
    tree.resolve(write.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    tree.resolve(write.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  end

  it "wraps each measured compound operator in root and method postfix if and unless" do
    {
      {"+=", "+", "if", AdamasV2::SyntaxNodeKind::If},
      {"+=", "+", "unless", AdamasV2::SyntaxNodeKind::Unless},
      {"-=", "-", "if", AdamasV2::SyntaxNodeKind::If},
      {"-=", "-", "unless", AdamasV2::SyntaxNodeKind::Unless},
      {"*=", "*", "if", AdamasV2::SyntaxNodeKind::If},
      {"*=", "*", "unless", AdamasV2::SyntaxNodeKind::Unless},
    }.each do |spelling, stem, keyword, conditional_kind|
      { {"root", false}, {"method", true} }.each do |owner, method_body|
        expression = "counter #{spelling} 1 #{keyword} flag()"
        source = if method_body
                   "class Probe\n  def update\n    counter = 0\n    #{expression}\n  end\nend\n"
                 else
                   "counter = 0\n#{expression}\n"
                 end
        result = common_op_assignment_parse(source, "postfix-#{owner}-#{stem}-#{keyword}")
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        tree = result.tree.not_nil!
        write = common_op_assignment_assert_shape(
          result,
          "counter #{spelling} 1",
          "counter",
          AdamasV2::SyntaxNodeKind::Var,
          "counter",
          spelling,
          "1"
        )
        conditional = tree.nodes.find do |node|
          node.kind == conditional_kind && common_op_assignment_text(result, node.span) == expression
        end.not_nil!
        conditional.children.size.should eq(3)
        common_op_assignment_text(result, tree.resolve(conditional.children[0]).span).should eq("flag()")
        conditional.children[1].should eq(write.ref)
        tree.resolve(conditional.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
        tree.nodes.count(&.kind.op_assign?).should eq(1)
      end
    end
  end

  it "keeps plain assignment postfix control outside the assignment but grouped control inside its RHS" do
    { {"root", false}, {"method", true} }.each do |owner, method_body|
      {
        {"direct", "result = 1 if flag()", true},
        {"grouped", "result = (1 if flag())", false},
      }.each do |form, expression, outer_control|
        source = if method_body
                   "class Probe\n  def update\n    #{expression}\n  end\nend\n"
                 else
                   "#{expression}\n"
                 end
        result = common_op_assignment_parse(source, "plain-postfix-#{owner}-#{form}")
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        tree = result.tree.not_nil!
        assignment = tree.nodes.find do |node|
          node.kind.assign? &&
            tree.resolve(node.children.first).name == "result"
        end.not_nil!
        expected_assignment = outer_control ? "result = 1" : expression
        common_op_assignment_text(result, assignment.span).should eq(expected_assignment)

        controls = tree.nodes.select { |node| node.kind.if? && common_op_assignment_text(result, node.span).includes?("flag()") }
        controls.size.should eq(1)
        control = controls.first
        if outer_control
          control.children[1].should eq(assignment.ref)
          common_op_assignment_text(result, control.span).should eq(expression)
        else
          control.children[1].should_not eq(assignment.ref)
          common_op_assignment_text(result, control.span).should eq("1 if flag()")
          tree.resolve(assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        end
      end
    end
  end

  it "parses grouped postfix if and unless inside plain and compound assignment RHSs" do
    {
      {"root", "plain", "if", AdamasV2::SyntaxNodeKind::If},
      {"root", "plain", "unless", AdamasV2::SyntaxNodeKind::Unless},
      {"root", "compound", "if", AdamasV2::SyntaxNodeKind::If},
      {"root", "compound", "unless", AdamasV2::SyntaxNodeKind::Unless},
      {"method", "plain", "if", AdamasV2::SyntaxNodeKind::If},
      {"method", "plain", "unless", AdamasV2::SyntaxNodeKind::Unless},
      {"method", "compound", "if", AdamasV2::SyntaxNodeKind::If},
      {"method", "compound", "unless", AdamasV2::SyntaxNodeKind::Unless},
    }.each do |owner, form, keyword, expected_kind|
      expression = if form == "plain"
                     "result = (1 #{keyword} flag())"
                   else
                     "counter += (1 #{keyword} flag())"
                   end
      source_body = form == "compound" ? "counter = 0\n#{expression}" : expression
      source = if owner == "method"
                 "class Probe\n  def update\n    #{source_body.gsub("\n", "\n    ")}\n  end\nend\n"
               else
                 "#{source_body}\n"
               end
      result = common_op_assignment_parse(source, "grouped-#{owner}-#{form}-#{keyword}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      write = if form == "plain"
                tree.nodes.find do |node|
                  node.kind.assign? && tree.resolve(node.children.first).name == "result"
                end.not_nil!
              else
                common_op_assignment_node!(result, expression)
              end
      grouped = tree.resolve(write.children.last)
      grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      common_op_assignment_text(result, grouped.span).should eq("(1 #{keyword} flag())")
      grouped.children.size.should eq(1)
      control = tree.resolve(grouped.children.first)
      control.kind.should eq(expected_kind)
      common_op_assignment_text(result, control.span).should eq("1 #{keyword} flag()")
      control.children.size.should eq(3)
      condition = tree.resolve(control.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      condition.name.should eq("flag")
      tree.resolve(control.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      tree.resolve(control.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
      common_op_assignment_text(result, write.span).should eq(expression)
    end
  end

  it "composes grouped postfix controls in ordinary call arguments and Case subjects" do
    call_source = "consume((1 if flag()))\n"
    call_result = common_op_assignment_parse(call_source, "grouped-call-argument-postfix")
    call_result.status.should eq(AdamasV2::ParseStatus::Complete), call_result.issue.try(&.message)
    call_tree = call_result.tree.not_nil!
    consume = call_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.children.size.should eq(1)
    argument = call_tree.resolve(consume.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_op_assignment_text(call_result, argument.span).should eq("(1 if flag())")
    argument_control = call_tree.resolve(argument.children.first)
    argument_control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    common_op_assignment_text(call_result, argument_control.span).should eq("1 if flag()")
    common_op_assignment_text(call_result, consume.span).should eq("consume((1 if flag()))")

    case_source = "case (1 unless flag())\nwhen 1\n  2\nend\n"
    case_result = common_op_assignment_parse(case_source, "grouped-case-subject-postfix")
    case_result.status.should eq(AdamasV2::ParseStatus::Complete), case_result.issue.try(&.message)
    case_tree = case_result.tree.not_nil!
    case_node = case_tree.nodes.find(&.kind.case?).not_nil!
    subject = case_tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_op_assignment_text(case_result, subject.span).should eq("(1 unless flag())")
    subject_control = case_tree.resolve(subject.children.first)
    subject_control.kind.should eq(AdamasV2::SyntaxNodeKind::Unless)
    common_op_assignment_text(case_result, subject_control.span).should eq("1 unless flag()")
  end

  it "keeps empty groups, missing closing parentheses, and grouped statement lists tree-free" do
    common_op_assignment_refused(
      "result = ()",
      "empty-group",
      ")",
      AdamasV2::ParseStatus::Rejected,
      AdamasV2::ParseIssueCode::ExpectedExpression
    )

    missing = common_op_assignment_parse("result = (1 if flag()", "missing-group-close")
    missing.status.should eq(AdamasV2::ParseStatus::Rejected), missing.issue.try(&.message)
    missing.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedRightParen)
    missing.tree.should be_nil
    missing.root.should be_nil

    common_op_assignment_refused(
      "result = (1; 2)",
      "grouped-statement-list",
      ";",
      AdamasV2::ParseStatus::Unsupported,
      AdamasV2::ParseIssueCode::UnsupportedSyntax
    )
  end

  it "preserves right-associative compound RHS parsing without duplicating the outer target" do
    source = "left = 1; right = 2; left += right += 3"
    result = common_op_assignment_parse(source, "nested-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = common_op_assignment_node!(result, "left += right += 3")
    rhs = tree.resolve(outer.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::OpAssign)
    tree.resolve(rhs.children.first).name.should eq("right")
    tree.nodes.count(&.kind.op_assign?).should eq(2)
    tree.nodes.count { |node| node.kind.var? && node.name == "left" }.should eq(2)
  end

  it "rejects unbound, invalid, safe, grouped, and line-separated compound targets tree-free" do
    {
      {"counter += 1", "unbound-local", "+="},
      {"counter = counter += 1", "initializing-local", "+="},
      {"@counter\n += 1", "line-break-before-operator", "+="},
      {"1 += 2", "literal-target", "+="},
      {"build() += 2", "call-target", "+="},
      {"items[index]? += 1", "safe-index-target", "+="},
      {"(items[index]) += 1", "grouped-index-target", "+="},
      {"(@counter) += 1", "grouped-ivar-target", "+="},
      {"+=start", "missing-target", "+="},
    }.each do |body, label, marker|
      source = if label.in?("safe-index-target", "grouped-index-target")
                 "class Probe\n  def update(items : Array(Int32), index : Int32) : Int32\n    #{body}\n  end\nend\n"
               elsif label == "unbound-local"
                 body
               else
                 body
               end
      expected_status = label == "safe-index-target" ? AdamasV2::ParseStatus::Unsupported : AdamasV2::ParseStatus::Rejected
      common_op_assignment_refused(source, label, marker, expected_status)
    end
  end

  it "rejects a primary assignment operator when no target reaches it" do
    ["= 1", "@counter + = 1"].each_with_index do |source, index|
      common_op_assignment_refused(
        source,
        "orphan-primary-assignment-#{index}",
        "=",
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::InvalidAssignmentTarget
      )
    end
  end

  it "classifies targetless compound tokens without treating slash-prefix ambiguity as a target" do
    [
      {"+= 1", "targetless-plus", "+="},
      {"-= 1", "targetless-minus", "-="},
      {"*= 1", "targetless-star", "*="},
      {"\n+= 1", "line-leading-plus", "+="},
      {"\n-= 1", "line-leading-minus", "-="},
      {"\n*= 1", "line-leading-star", "*="},
    ].each do |source, label, marker|
      common_op_assignment_refused(
        source,
        label,
        marker,
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::InvalidAssignmentTarget
      )
    end

    {
      {"%= 1", "targetless-percent", "%="},
      {"|= 1", "targetless-pipe", "|="}, {"&= 1", "targetless-and", "&="},
      {"^= 1", "targetless-xor", "^="}, {"**= 1", "targetless-power", "**="},
      {"<<= 1", "targetless-shift-left", "<<="}, {">>= 1", "targetless-shift-right", ">>="},
      {"||= 1", "targetless-logical-or", "||="}, {"&&= 1", "targetless-logical-and", "&&="},
      {"//= 1", "targetless-floor-division", "//="}, {"&+= 1", "targetless-wrapping-plus", "&+="},
      {"&-= 1", "targetless-wrapping-minus", "&-="}, {"&*= 1", "targetless-wrapping-times", "&*="},
    }.each do |source, label, marker|
      common_op_assignment_refused(
        source,
        label,
        marker,
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::InvalidAssignmentTarget
      )
    end

    common_op_assignment_refused(
      "/= 1",
      "targetless-slash-prefix",
      "/=",
      AdamasV2::ParseStatus::Unsupported,
      AdamasV2::ParseIssueCode::UnsupportedSyntax
    )
  end

  it "keeps compound method names outside this slice" do
    {
      {"def +=(other)\n  other\nend", "+=", "root-plus"},
      {"def -=(other)\n  other\nend", "-=", "root-minus"},
      {"def *=(other)\n  other\nend", "*=", "root-star"},
      {"def self.+=(other)\n  other\nend", "+=", "self-plus"},
      {"def self.-=(other)\n  other\nend", "-=", "self-minus"},
      {"def self.*=(other)\n  other\nend", "*=", "self-star"},
      {"def //=(other)\n  other\nend", "//=", "root-floor-division"},
      {"def self.||=(other)\n  other\nend", "||=", "self-logical-or"},
    }.each do |source, marker, label|
      common_op_assignment_refused(
        source,
        "compound-method-name-#{label}",
        marker,
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseIssueCode::InvalidAssignmentTarget
      )
    end
  end

  it "keeps assignment spellings inside strings and comments opaque" do
    source = "message = \"@counter += 1\"\n# @@counter -= 1\nmessage"
    result = common_op_assignment_parse(source, "opaque-text")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.none?(&.kind.op_assign?).should be_true
    string = tree.nodes.find(&.kind.string_literal?).not_nil!
    common_op_assignment_text(result, string.span).should eq("\"@counter += 1\"")
  end
end
