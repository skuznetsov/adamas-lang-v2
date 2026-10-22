require "../spec_helper"

private def local_op_assignment_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("local-op-assignment-spec", "mem://local-op-assignment", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def local_op_assignment_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def local_op_assignment_context_source(expression : String, method_body : Bool) : String
  if method_body
    "class Probe\n  def update(left : Int32, right : Int32, counter : Int32)\n    #{expression}\n  end\nend\n"
  else
    "left = 1; right = 2; counter = 0; #{expression}"
  end
end

describe "local compound assignment syntax" do
  it "preserves the three admitted stems, target/value order, and exact source anchors" do
    {
      {"+=", "+"},
      {"-=", "-"},
      {"*=", "*"},
    }.each do |operator, stem|
      source = "counter = 8; counter#{operator}2"
      result = local_op_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      writes = tree.nodes.select(&.kind.op_assign?)
      writes.size.should eq(1)

      write = writes.first
      write.name.should eq(stem)
      write.children.size.should eq(2)
      target = tree.resolve(write.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("counter")
      value = tree.resolve(write.children.last)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      local_op_assignment_text(tree, write.span).should eq("counter#{operator}2")

      operator_start = source.index(operator).not_nil!.to_i64
      operator_span = write.name_span.not_nil!
      operator_span.start_byte.should eq(operator_start)
      operator_span.end_byte.should eq(operator_start + operator.bytesize)
      local_op_assignment_text(tree, operator_span).should eq(operator)
    end
  end

  it "keeps ordinary binary precedence in the compound RHS" do
    source = "counter = 1; counter += 2 + 3 * 4"
    result = local_op_assignment_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    write = tree.nodes.find(&.kind.op_assign?).not_nil!
    rhs = tree.resolve(write.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rhs.name.should eq("+")
    multiplication = tree.resolve(rhs.children.last)
    multiplication.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    multiplication.name.should eq("*")
    local_op_assignment_text(tree, write.span).should eq("counter += 2 + 3 * 4")
  end

  it "composes through method expressions and a nested assignment RHS" do
    source = "def update(seed : Int32) : Int32\n  current = seed\n  nested = (current += 4)\n  nested\nend"
    result = local_op_assignment_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    writes = tree.nodes.select(&.kind.op_assign?)
    writes.size.should eq(1)

    write = writes.first
    target = tree.resolve(write.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("current")
    value = tree.resolve(write.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    local_op_assignment_text(tree, write.name_span.not_nil!).should eq("+=")
    parent = tree.nodes.find { |node| node.children.includes?(write.ref) }.not_nil!
    parent.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  end

  it "rejects an unbound Call target before inspecting its malformed RHS" do
    source = "missing += )"
    result = local_op_assignment_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    span = issue.range.as(AdamasV2::SourceSpan)
    operator_start = source.index("+=").not_nil!.to_i64
    span.start_byte.should eq(operator_start)
    span.end_byte.should eq(operator_start + 2)
  end

  it "keeps receiver-property and unadmitted indexed compound syntax tree-free" do
    receiver_source = "class Probe\n  def update(receiver : Int32) : Int32\n    receiver.to_s += 1\n  end\nend"
    receiver = local_op_assignment_result(receiver_source)
    receiver.status.should eq(AdamasV2::ParseStatus::Unsupported), receiver.issue.try(&.message)
    receiver.tree.should be_nil
    receiver.root.should be_nil
    receiver_issue = receiver.issue.not_nil!
    receiver_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    receiver_operator_start = receiver_source.index("+=").not_nil!.to_i64
    receiver_issue_span = receiver_issue.range.as(AdamasV2::SourceSpan)
    receiver_issue_span.start_byte.should eq(receiver_operator_start)
    receiver_issue_span.end_byte.should eq(receiver_operator_start + 2)

    index_source = "class Probe\n  def update(values : Array(Int32)) : Int32\n    values[0] += 1\n  end\nend"
    indexed = local_op_assignment_result(index_source)
    indexed.status.should eq(AdamasV2::ParseStatus::Unsupported), indexed.issue.try(&.message)
    indexed.tree.should be_nil
    issue = indexed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("source suffix is outside the parser slice")
    issue_span = issue.range.as(AdamasV2::SourceSpan)
    operator_start = index_source.index("+=").not_nil!.to_i64
    issue_span.start_byte.should eq(operator_start)
    issue_span.end_byte.should eq(index_source.bytesize.to_i64)
  end

  it "rejects an empty RHS and leaves unconfirmed operators unsupported" do
    empty = local_op_assignment_result("counter = 1; counter +=")
    empty.status.should eq(AdamasV2::ParseStatus::Rejected)
    empty.tree.should be_nil
    empty.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)

    deferred = local_op_assignment_result("counter = 1; counter /= 2")
    deferred.status.should eq(AdamasV2::ParseStatus::Unsupported)
    deferred.tree.should be_nil
  end

  it "preserves ordinary nominal class-variable refusals for typed empty collections" do
    {
      "class Probe\n  @@cache = {} of Int32 => String\nend\n",
      "class Probe\n  @@values = [] of Int32\nend\n",
    }.each do |source|
      result = local_op_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
    end
  end

  it "rejects unparenthesized compound assignments in either ternary arm at both expression entries" do
    {
      {"true-arm", "left", "true ? left", AdamasV2::ParseIssueCode::ExpectedExpression},
      {"false-arm", "right", "true ? left : right", AdamasV2::ParseIssueCode::InvalidAssignmentTarget},
    }.each do |arm, target, prefix, expected_issue|
      {"+=", "-=", "*="}.each do |operator|
        { {"file-scope", false}, {"nominal-method", true} }.each do |entry, method_body|
          expression = if arm == "true-arm"
                         "#{prefix} #{operator} 3 : right"
                       else
                         "#{prefix} #{operator} 3"
                       end
          source = local_op_assignment_context_source(expression, method_body)
          result = local_op_assignment_result(source)

          result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{entry} #{arm} #{operator}"
          result.tree.should be_nil, "#{entry} #{arm} #{operator} published a tree"
          result.root.should be_nil, "#{entry} #{arm} #{operator} published a root"
          issue = result.issue.not_nil!
          issue.code.should eq(expected_issue), "#{entry} #{arm} #{operator}: #{issue.message}"
          operator_start = source.index("#{target} #{operator}").not_nil!.to_i64 + target.bytesize + 1
          span = issue.range.as(AdamasV2::SourceSpan)
          span.start_byte.should eq(operator_start), "#{entry} #{arm} #{operator} start"
          span.end_byte.should eq(operator_start + operator.bytesize), "#{entry} #{arm} #{operator} end"
        end
      end
    end
  end

  it "rejects ungrouped indexed assignments in ternary arms" do
    {
      {"true-arm", "true ? items[0] = value : left"},
      {"false-arm", "true ? left : items[0] = value"},
    }.each do |arm, expression|
      source = "class Probe\n  def update(left : Int32, items : Array(Int32), value : Int32)\n    #{expression}\n  end\nend\n"
      result = local_op_assignment_result(source)

      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{arm}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, "#{arm} published a tree"
      result.root.should be_nil, "#{arm} published a root"
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget), arm

      assignment_start = source.index("items[0] = value").not_nil!.to_i64 + "items[0] ".bytesize
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      span.start_byte.should eq(assignment_start), "#{arm} '=' start"
      span.end_byte.should eq(assignment_start + 1), "#{arm} '=' end"
    end
  end

  it "keeps parenthesized ternary-arm assignments and call-argument assignments compositional" do
    {"+=", "-=", "*="}.each do |operator|
      {
        {"true-arm", "true ? (left #{operator} 3) : right", 1},
        {"false-arm", "true ? left : (right #{operator} 3)", 2},
      }.each do |arm, expression, arm_index|
        { {"file-scope", false}, {"nominal-method", true} }.each do |entry, method_body|
          source = local_op_assignment_context_source(expression, method_body)
          result = local_op_assignment_result(source)
          result.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry} #{arm} #{operator}: #{result.issue.try(&.message)}"
          tree = result.tree.not_nil!
          ternary = tree.nodes.find(&.kind.ternary?).not_nil!
          grouped_arm = tree.resolve(ternary.children[arm_index])
          grouped_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
          tree.resolve(grouped_arm.children.first).kind.op_assign?.should be_true
        end
      end
    end

    { {"file-scope", false}, {"nominal-method", true} }.each do |entry, method_body|
      source = local_op_assignment_context_source("true ? left : passthrough(right += 3)", method_body)
      result = local_op_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      ternary = tree.nodes.find(&.kind.ternary?).not_nil!
      call = tree.resolve(ternary.children[2])
      call.kind.call?.should be_true
      tree.resolve(call.children.first).kind.op_assign?.should be_true
    end
  end

  it "preserves nested ternary, outer RHS, and right-associative compound shapes" do
    { {"file-scope", false}, {"nominal-method", true} }.each do |entry, method_body|
      nested_source = local_op_assignment_context_source("true ? false ? left : right : counter", method_body)
      nested = local_op_assignment_result(nested_source)
      nested.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry} nested: #{nested.issue.try(&.message)}"
      nested.tree.not_nil!.nodes.count(&.kind.ternary?).should eq(2)

      rhs_source = local_op_assignment_context_source("counter += true ? left : right", method_body)
      rhs = local_op_assignment_result(rhs_source)
      rhs.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry} RHS: #{rhs.issue.try(&.message)}"
      outer_write = rhs.tree.not_nil!.nodes.find do |node|
        node.kind.op_assign? && rhs.tree.not_nil!.resolve(node.children.first).name == "counter"
      end.not_nil!
      rhs.tree.not_nil!.resolve(outer_write.children.last).kind.ternary?.should be_true

      chained_source = local_op_assignment_context_source("counter += right += 3", method_body)
      chained = local_op_assignment_result(chained_source)
      chained.status.should eq(AdamasV2::ParseStatus::Complete), "#{entry} chained: #{chained.issue.try(&.message)}"
      chained_tree = chained.tree.not_nil!
      chained_outer = chained_tree.nodes.find do |node|
        node.kind.op_assign? && chained_tree.resolve(node.children.first).name == "counter"
      end.not_nil!
      chained_rhs = chained_tree.resolve(chained_outer.children.last)
      chained_rhs.kind.op_assign?.should be_true
      chained_tree.resolve(chained_rhs.children.first).name.should eq("right")
    end
  end

  it "keeps empty typed collection operator-composition guards active in ternary arms" do
    {
      {"empty typed hash true-arm", "true ? ({} of Int32 => String) == ({} of Int32 => String) : false", "operator composition with an empty typed hash is outside the expression slice"},
      {"empty typed hash false-arm", "true ? false : ({} of Int32 => String) == ({} of Int32 => String)", "operator composition with an empty typed hash is outside the expression slice"},
      {"empty typed array true-arm", "true ? ([] of Int32) == ([] of Int32) : false", "operator composition with an empty typed array is outside the expression slice"},
      {"empty typed array false-arm", "true ? false : ([] of Int32) == ([] of Int32)", "operator composition with an empty typed array is outside the expression slice"},
    }.each do |label, expression, expected_message|
      source = local_op_assignment_context_source(expression, true)
      result = local_op_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, "#{label} published a tree"
      result.root.should be_nil, "#{label} published a root"
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq(expected_message)
    end
  end
end
