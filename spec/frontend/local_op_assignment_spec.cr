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

  it "admits receiver-property and indexed compound targets" do
    receiver_source = "class Probe\n  def update(receiver : Int32) : Int32\n    receiver.to_s += 1\n  end\nend"
    receiver = local_op_assignment_result(receiver_source)
    receiver.status.should eq(AdamasV2::ParseStatus::Complete), receiver.issue.try(&.message)
    receiver.issue.should be_nil
    receiver_tree = receiver.tree.not_nil!
    receiver_assignment = receiver_tree.nodes.find(&.kind.op_assign?).not_nil!
    receiver_assignment.name.should eq("+")
    receiver_assignment.children.size.should eq(2)
    receiver_target = receiver_tree.resolve(receiver_assignment.children.first)
    receiver_target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver_target.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver_target.name.should eq("to_s")
    receiver_target.children.size.should eq(1)
    receiver_tree.resolve(receiver_target.children.first).name.should eq("receiver")
    receiver_value = receiver_tree.resolve(receiver_assignment.children.last)
    receiver_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_value.value.should eq("1")
    local_op_assignment_text(receiver_tree, receiver_assignment.span).should eq("receiver.to_s += 1")

    index_source = "class Probe\n  def update(values : Array(Int32)) : Int32\n    values[0] += 1\n  end\nend"
    indexed = local_op_assignment_result(index_source)
    indexed.status.should eq(AdamasV2::ParseStatus::Complete), indexed.issue.try(&.message)
    indexed.issue.should be_nil
    tree = indexed.tree.not_nil!
    op_assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    op_assignment.name.should eq("+")
    op_assignment.children.size.should eq(2)
    target = tree.resolve(op_assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    target.call_form.should eq(AdamasV2::CallForm::IndexRead)
    target.name.should eq("[]")
    target.children.size.should eq(2)
    tree.resolve(target.children[0]).name.should eq("values")
    tree.resolve(target.children[1]).value.should eq("0")
    value = tree.resolve(op_assignment.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    local_op_assignment_text(tree, op_assignment.span).should eq("values[0] += 1")
    operator_span = op_assignment.name_span.not_nil!
    operator_start = index_source.index("+=").not_nil!.to_i64
    operator_span.start_byte.should eq(operator_start)
    operator_span.end_byte.should eq(operator_start + 2)
    local_op_assignment_text(tree, operator_span).should eq("+=")
  end

  it "rejects an empty RHS and represents an admitted division assignment" do
    empty = local_op_assignment_result("counter = 1; counter +=")
    empty.status.should eq(AdamasV2::ParseStatus::Rejected)
    empty.tree.should be_nil
    empty.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)

    division = local_op_assignment_result("counter = 1; counter /= 2")
    division.status.should eq(AdamasV2::ParseStatus::Complete), division.issue.try(&.message)
    tree = division.tree.not_nil!
    write = tree.nodes.find(&.kind.op_assign?).not_nil!
    write.name.should eq("/")
    write.children.size.should eq(2)
    target = tree.resolve(write.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("counter")
    value = tree.resolve(write.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("2")
    operator_span = write.name_span.not_nil!
    operator_start = "counter = 1; counter /= 2".index("/=").not_nil!.to_i64
    operator_span.start_byte.should eq(operator_start)
    operator_span.end_byte.should eq(operator_start + 2_i64)
    local_op_assignment_text(tree, operator_span).should eq("/=")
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
      {"true-arm", "left", "true ? left", AdamasV2::ParseIssueCode::InvalidAssignmentTarget},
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

  it "composes empty typed hash equality in either ternary arm" do
    {
      {"true-arm", "true ? ({} of Int32 => String) == ({} of Int32 => String) : false", 1},
      {"false-arm", "true ? false : ({} of Int32 => String) == ({} of Int32 => String)", 2},
    }.each do |arm, expression, comparison_index|
      source = local_op_assignment_context_source(expression, true)
      result = local_op_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{arm}: #{result.issue.try(&.message)}"
      result.issue.should be_nil
      tree = result.tree.not_nil!

      ternary = tree.nodes.find(&.kind.ternary?).not_nil!
      ternary.children.size.should eq(3)
      local_op_assignment_text(tree, ternary.span).should eq(expression)
      comparison = tree.resolve(ternary.children[comparison_index])
      comparison.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      comparison.call_form.should eq(AdamasV2::CallForm::Operator)
      comparison.name.should eq("==")
      comparison.children.size.should eq(2)
      local_op_assignment_text(tree, comparison.span).should eq("({} of Int32 => String) == ({} of Int32 => String)")

      operator_span = comparison.name_span.not_nil!
      operator_start = source.index("==").not_nil!.to_i64
      operator_span.validate_for!(result.revision)
      operator_span.start_byte.should eq(operator_start)
      operator_span.end_byte.should eq(operator_start + 2)
      local_op_assignment_text(tree, operator_span).should eq("==")

      hash_starts = [source.index("{} of Int32 => String"), source.rindex("{} of Int32 => String")]
      hash_starts.first.should_not be_nil
      hash_starts.last.should_not be_nil
      comparison.children.each_with_index do |operand_ref, index|
        grouped = tree.resolve(operand_ref)
        grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        grouped.children.size.should eq(1)
        local_op_assignment_text(tree, grouped.span).should eq("({} of Int32 => String)")

        hash = tree.resolve(grouped.children.first)
        hash.kind.to_s.should eq("HashLiteral")
        hash.span.start_byte.should eq(hash_starts[index].not_nil!.to_i64)
        local_op_assignment_text(tree, hash.span).should eq("{} of Int32 => String")
        hash.children.size.should eq(2)
        key = tree.resolve(hash.children.first)
        key.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        key.children.size.should eq(1)
        tree.resolve(key.children.first).name.should eq("Int32")
        value = tree.resolve(hash.children.last)
        value.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        value.children.size.should eq(1)
        tree.resolve(value.children.first).name.should eq("String")
      end

      other_index = comparison_index == 1 ? 2 : 1
      tree.resolve(ternary.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      tree.resolve(ternary.children[other_index]).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    end
  end

  it "composes empty typed arrays in either ternary arm with exact operator and source order" do
    {
      {"true-arm", "true ? ([] of Int32) == ([] of Int32) : false", 1},
      {"false-arm", "true ? false : ([] of Int32) == ([] of Int32)", 2},
    }.each do |arm, expression, comparison_index|
      source = local_op_assignment_context_source(expression, true)
      result = local_op_assignment_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{arm}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "update" }.not_nil!
      body = tree.resolve(method.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      body.children.size.should eq(1)

      ternary = tree.resolve(body.children.first)
      ternary.kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
      ternary.children.size.should eq(3)
      expression_start = source.index(expression).not_nil!.to_i64
      ternary.span.start_byte.should eq(expression_start)
      ternary.span.end_byte.should eq(expression_start + expression.bytesize.to_i64)
      local_op_assignment_text(tree, ternary.span).should eq(expression)
      local_op_assignment_text(tree, tree.resolve(ternary.children.first).span).should eq("true")

      comparison = tree.resolve(ternary.children[comparison_index])
      comparison.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      comparison.call_form.should eq(AdamasV2::CallForm::Operator)
      comparison.name.should eq("==")
      comparison.children.size.should eq(2)
      local_op_assignment_text(tree, comparison.span).should eq("([] of Int32) == ([] of Int32)")
      operator_span = comparison.name_span.not_nil!
      operator_start = source.index("==").not_nil!.to_i64
      operator_span.start_byte.should eq(operator_start)
      operator_span.end_byte.should eq(operator_start + 2_i64)
      local_op_assignment_text(tree, operator_span).should eq("==")

      other_index = comparison_index == 1 ? 2 : 1
      local_op_assignment_text(tree, tree.resolve(ternary.children[other_index]).span).should eq("false")
      comparison.children.each_with_index do |child_ref, operand_index|
        grouped = tree.resolve(child_ref)
        grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        local_op_assignment_text(tree, grouped.span).should eq("([] of Int32)")
        grouped.children.size.should eq(1)

        array = tree.resolve(grouped.children.first)
        array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
        array_start = operand_index == 0 ? source.index("[] of Int32") : source.rindex("[] of Int32")
        array.span.start_byte.should eq(array_start.not_nil!.to_i64)
        local_op_assignment_text(tree, array.span).should eq("[] of Int32")
        array.children.size.should eq(1)
        local_op_assignment_text(tree, tree.resolve(array.children.first).span).should eq("Int32")
      end
    end
  end
end
