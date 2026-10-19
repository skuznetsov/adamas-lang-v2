require "../spec_helper"
require "json"
require "digest/sha256"

private def case_when_control_public_red_parse(name : String, source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-when-control-public-red", "mem://case-when-control/#{name}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_when_control_public_red_rows : Array(JSON::Any)
  JSON.parse(File.read("spec/frontend/fixtures/case_when_control_candidate_statuses.json"))["cases"].as_a
end

private def case_when_control_public_red_source(name : String, expected_sha256 : String) : String
  row = case_when_control_public_red_rows.find { |entry| entry["name"].as_s == name }
  row.should_not be_nil
  selected = row.not_nil!
  source = selected["source"].as_s
  Digest::SHA256.hexdigest(source).should eq(expected_sha256), name
  selected["source_sha256"].as_s.should eq(expected_sha256), name
  source
end

private def case_when_control_public_red_issue(result : AdamasV2::ParseResult) : String
  if issue = result.issue
    range = issue.range
    "#{issue.code}: #{issue.message.inspect} @#{range.start_byte}..#{range.end_byte}"
  else
    "none"
  end
end

private def case_when_control_source_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def case_when_control_assert_topology(
  source : String,
  tree : AdamasV2::SyntaxTree,
  expected_case_count : Int32,
) : Nil
  nodes = tree.nodes
  parents = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |node, parent_index|
    node.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
  end

  cases = nodes.select(&.kind.case?)
  cases.size.should eq(expected_case_count)
  cases.each do |case_node|
    children = case_node.children.map { |ref| tree.resolve(ref) }
    children.size.should be >= 2
    source.byte_slice(case_node.span.start_byte.to_i32, 4).should eq("case")
    ending = case_node.end_span.not_nil!
    case_when_control_source_slice(source, ending).should eq("end")
    case_node.span.end_byte.should eq(ending.end_byte)

    has_else = children.last.kind.else_arm?
    arms = children[1, children.size - 1 - (has_else ? 1 : 0)]
    arms.should_not be_empty
    arms.each do |arm|
      arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
      arm_children = arm.children.map { |ref| tree.resolve(ref) }
      arm_children.size.should eq(2)
      header, body = arm_children
      header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
      case_when_control_source_slice(source, header.span)[0, 4].should eq("when")
      header_children = header.children.map { |ref| tree.resolve(ref) }
      header_children.should_not be_empty
      header.span.end_byte.should eq(header_children.last.span.end_byte)
      body_children = body.children.map { |ref| tree.resolve(ref) }
      body_children.should_not be_empty
      body.span.start_byte.should eq(body_children.first.span.start_byte)
      body.span.end_byte.should eq(body_children.last.span.end_byte)
      arm.span.start_byte.should eq(header.span.start_byte)
      arm.span.end_byte.should eq(body.span.end_byte)
      parents[arm.ref.index.to_i32].should eq(case_node.ref.index.to_i32)
      parents[header.ref.index.to_i32].should eq(arm.ref.index.to_i32)
      parents[body.ref.index.to_i32].should eq(arm.ref.index.to_i32)
    end

    if has_else
      else_arm = children.last
      keyword = else_arm.name_span.not_nil!
      case_when_control_source_slice(source, keyword).should eq("else")
      keyword.start_byte.should eq(else_arm.span.start_byte)
      else_children = else_arm.children.map { |ref| tree.resolve(ref) }
      else_children.should_not be_empty
      else_arm.span.end_byte.should eq(else_children.last.span.end_byte)
      parents[else_arm.ref.index.to_i32].should eq(case_node.ref.index.to_i32)
    end

    assert_case_when_control_owner_route(tree, case_node, nodes, parents)
  end
end

private def case_when_control_assert_assignment_case_promotion(
  source : String,
  tree : AdamasV2::SyntaxTree,
) : Nil
  nodes = tree.nodes
  assignments = nodes.select do |node|
    next false unless node.kind.assign? && node.children.size == 2

    target = tree.resolve(node.children.first)
    value = tree.resolve(node.children.last)
    target.kind.var? && target.name == "result" && value.kind.case?
  end
  assignments.size.should eq(1)
  assignment = assignments.first
  target = tree.resolve(assignment.children.first)
  case_node = tree.resolve(assignment.children.last)
  target.name.should eq("result")
  case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)

  assignment_start = source.index("result = case").not_nil!.to_i64
  case_start = source.index("case value").not_nil!.to_i64
  case_end_start = source.index("end\n    result").not_nil!.to_i64
  following_result_start = source.index("result\n  end").not_nil!.to_i64
  ending = case_node.end_span.not_nil!

  assignment.span.start_byte.should eq(assignment_start)
  target.span.start_byte.should eq(assignment_start)
  target.span.end_byte.should eq(assignment_start + "result".bytesize)
  case_node.span.start_byte.should eq(case_start)
  ending.start_byte.should eq(case_end_start)
  ending.end_byte.should eq(case_end_start + "end".bytesize)
  case_node.span.end_byte.should eq(ending.end_byte)
  assignment.span.end_byte.should eq(ending.end_byte)
  case_when_control_source_slice(source, target.span).should eq("result")
  case_when_control_source_slice(source, case_node.span).should start_with("case value")
  case_when_control_source_slice(source, ending).should eq("end")
  case_when_control_source_slice(source, assignment.span).should eq(
    source.byte_slice(assignment_start.to_i32, (ending.end_byte - assignment_start).to_i32)
  )

  parents = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |node, parent_index|
    node.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
  end

  assignment_parent_index = parents[assignment.ref.index.to_i32]
  assignment_parent_index.should be >= 0
  assignment_parent = nodes[assignment_parent_index]
  if assignment_parent.kind.expressions?
    method_body_index = parents[assignment_parent_index]
    method_body_index.should be >= 0
    nodes[method_body_index].kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    assignment_parent.children.includes?(assignment.ref).should be_true
    statements = assignment_parent.children
  else
    assignment_parent.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body_index = assignment_parent_index
    statements = assignment_parent.children
  end
  case_when_control_assert_nominal_method_owner(nodes, parents, method_body_index)

  following_result = nodes.find do |node|
    node.kind.var? && node.name == "result" && node.span.start_byte >= ending.end_byte
  end.not_nil!
  following_result.span.start_byte.should eq(following_result_start)
  case_when_control_source_slice(source, following_result.span).should eq("result")
  assignment_statement_index = statements.index(assignment.ref).not_nil!
  following_statement_index = statements.index(following_result.ref).not_nil!
  assignment_statement_index.should be < following_statement_index
end

private def case_when_control_assert_block_then(
  tree : AdamasV2::SyntaxTree,
  control : AdamasV2::SyntaxNode,
  statement_ref : AdamasV2::NodeRef,
) : Nil
  control.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless).should be_true
  control.end_span.should_not be_nil
  children = control.children.map { |ref| tree.resolve(ref) }
  children.size.should eq(3)
  children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  ending = control.end_span.not_nil!
  children[2].span.start_byte.should eq(ending.start_byte)
  children[2].span.end_byte.should eq(ending.start_byte)
  control.span.end_byte.should eq(ending.end_byte)
  then_body = children[1]
  if then_body.ref == statement_ref
    then_body.kind.in?(AdamasV2::SyntaxNodeKind::Case, AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless).should be_true
  else
    then_body.kind.expressions?.should be_true
    then_body.children.should contain(statement_ref)
  end
end

private def case_when_control_assert_nominal_method_owner(
  nodes : Array(AdamasV2::SyntaxNode),
  parent_index : Array(Int32),
  method_body_index : Int32,
) : Nil
  method_body = nodes[method_body_index]
  method_index = parent_index[method_body_index]
  method_index.should be >= 0
  method = nodes[method_index]
  method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  method.children.size.should eq(2)
  method.children.last.should eq(method_body.ref)
  nodes[method.children.first.index.to_i32].kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  nominal_body_index = parent_index[method_index]
  nominal_body_index.should be >= 0
  nominal_body = nodes[nominal_body_index]
  nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  owner_index = parent_index[nominal_body_index]
  owner_index.should be >= 0
  owner = nodes[owner_index]
  owner.kind.in?(AdamasV2::SyntaxNodeKind::ClassDef, AdamasV2::SyntaxNodeKind::ModuleDef).should be_true
  owner.children.last?.should eq(nominal_body.ref)
end

private def case_when_control_assert_case_arm_parent(
  nodes : Array(AdamasV2::SyntaxNode),
  parent_index : Array(Int32),
  arm_body_index : Int32,
) : Int32
  body = nodes[arm_body_index]
  case_index = if body.kind.when_body?
                 arm_index = parent_index[arm_body_index]
                 arm_index.should be >= 0
                 arm = nodes[arm_index]
                 arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
                 arm.children[1]?.should eq(body.ref)
                 owner_index = parent_index[arm_index]
                 owner_index.should be >= 0
                 nodes[owner_index].kind.should eq(AdamasV2::SyntaxNodeKind::Case)
                 nodes[owner_index].children[1..].should contain(arm.ref)
                 owner_index
               else
                 body.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
                 owner_index = parent_index[arm_body_index]
                 owner_index.should be >= 0
                 nodes[owner_index].kind.should eq(AdamasV2::SyntaxNodeKind::Case)
                 nodes[owner_index].children.last?.should eq(body.ref)
                 owner_index
               end
  case_index
end

private def assert_case_when_control_owner_route(
  tree : AdamasV2::SyntaxTree,
  case_node : AdamasV2::SyntaxNode,
  nodes : Array(AdamasV2::SyntaxNode),
  parents : Array(Int32),
) : Nil
  current_index = case_node.ref.index.to_i32
  loop do
    parent_index = parents[current_index]
    parent_index.should be >= 0
    parent = nodes[parent_index]

    case parent.kind
    when .method_body?
      parent.children.should contain(nodes[current_index].ref)
      case_when_control_assert_nominal_method_owner(nodes, parents, parent_index)
      break
    when .if?, .unless?
      case_when_control_assert_block_then(tree, parent, nodes[current_index].ref)
      current_index = parent_index
    when .when_body?, .else_arm?
      current_index = case_when_control_assert_case_arm_parent(nodes, parents, parent_index)
    when .expressions?
      container_index = parents[parent_index]
      container_index.should be >= 0
      container = nodes[container_index]
      if container.kind.method_body?
        container.children.should eq([parent.ref])
        case_when_control_assert_nominal_method_owner(nodes, parents, container_index)
        break
      elsif container.kind.if? || container.kind.unless?
        container.children[1]?.should eq(parent.ref)
        case_when_control_assert_block_then(tree, container, nodes[current_index].ref)
        current_index = container_index
      elsif container.kind.when_body? || container.kind.else_arm?
        container.children.should contain(parent.ref)
        current_index = case_when_control_assert_case_arm_parent(nodes, parents, container_index)
      else
        fail "Case Expressions escaped a direct admitted method, control, or Case-arm body"
      end
    else
      fail "Case escaped the direct MethodBody, block-control, or Case-arm owner corridor"
    end
  end
end

private def case_when_control_assert_semicolon_rejected(source : String, name : String) : Nil
  result = case_when_control_public_red_parse(name, source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{name}: #{case_when_control_public_red_issue(result)}"
  result.tree.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  semicolon = source.index(';').not_nil!.to_i64
  issue.range.start_byte.should eq(semicolon)
  issue.range.end_byte.should eq(semicolon + 1)
end

describe "Case in nominal block-control bodies" do
  it "reports the actual candidate status and first diagnostic for all 26 frozen sources" do
    rows = case_when_control_public_red_rows
    rows.size.should eq(26)
    names = [] of String
    exceptions = [] of String
    complete_count = 0
    unsupported_count = 0
    rejected_count = 0

    rows.each do |row|
      name = row["name"].as_s
      source = row["source"].as_s
      source_sha256 = Digest::SHA256.hexdigest(source)
      source_sha256.should eq(row["source_sha256"].as_s), name
      names.includes?(name).should be_false
      names << name

      begin
        result = case_when_control_public_red_parse(name, source)
        tree_state = result.tree.nil? ? "absent" : "present"
        puts "CASE-CONTROL-CANDIDATE-BASELINE name=#{name} source_sha256=#{source_sha256} status=#{result.status} tree=#{tree_state} issue=#{case_when_control_public_red_issue(result)}"
        # Preserve the captured baseline fields while overlaying only routes
        # admitted by later source-owned Case implementations.
        if name == "case_in_assignment_value"
          source_sha256.should eq("4c0cdece05ca508daa22293b8122e78a2200b03194594c1a4ccc81eede25112f")
          row["proposed_candidate_status"].as_s.should eq("Unsupported")
          row["observed_candidate_status"].as_s.should eq("Unsupported")
          row["observed_tree"].as_bool.should be_false
          row["observed_candidate_issue"].as_s.should eq(
            "UnsupportedSyntax: \"keyword expression is outside the method expression slice\" @54..58"
          )
        end
        expected_status = if name.in?("case_in_elsif_branch", "case_in_assignment_value")
                            AdamasV2::ParseStatus::Complete
                          else
                            case row["proposed_candidate_status"].as_s
                            when "Complete"
                              AdamasV2::ParseStatus::Complete
                            when "Unsupported"
                              AdamasV2::ParseStatus::Unsupported
                            when "Rejected"
                              AdamasV2::ParseStatus::Rejected
                            else
                              fail "unknown proposed status for #{name}"
                            end
                          end
        result.status.should eq(expected_status), "#{name}: #{case_when_control_public_red_issue(result)}"
        case result.status
        when .complete?
          complete_count += 1
          result.tree.should_not be_nil
          result.issue.should be_nil
          if name == "case_in_assignment_value"
            case_when_control_assert_assignment_case_promotion(source, result.tree.not_nil!)
          end
        when .unsupported?
          unsupported_count += 1
          result.tree.should be_nil
          result.issue.should_not be_nil
        when .rejected?
          rejected_count += 1
          result.tree.should be_nil
          result.issue.should_not be_nil
        else
          fail "unexpected status for #{name}: #{result.status}"
        end
      rescue ex : Exception
        details = "#{name}: #{ex.class}: #{ex.message.inspect}"
        exceptions << details
        puts "CASE-CONTROL-CANDIDATE-BASELINE name=#{name} source_sha256=#{source_sha256} exception=#{details}"
      end
    end

    names.size.should eq(26)
    exceptions.should be_empty, exceptions.join("; ")
    complete_count.should eq(12)
    unsupported_count.should eq(12)
    rejected_count.should eq(2)
  end

  it "preserves the exact block-then and recursive Case-arm ownership topology in measured targets" do
    rows = case_when_control_public_red_rows.select { |row| row["classification"].as_s == "positive-target" }
    rows.size.should eq(10)
    rows.each do |row|
      name = row["name"].as_s
      source = row["source"].as_s
      result = case_when_control_public_red_parse(name, source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{case_when_control_public_red_issue(result)}"
      tree = result.tree.not_nil!
      case_count = name.in?("case_arm_nested_control_case", "case_else_nested_unless_case") ? 2 : 1
      case_when_control_assert_topology(source, tree, case_count)
    end
  end

  it "rejects semicolon-separated Case control bodies at the source-owned separator" do
    case_when_control_assert_semicolon_rejected(
      "class Box\n  def f(value : Int32) : Int32\n    if value > 0; case value\n      when 1\n        2\n    end\n    end\n  end\nend\n",
      "semicolon-before-case"
    )
    case_when_control_assert_semicolon_rejected(
      "class Box\n  def f(value : Int32) : Int32\n    if value > 0\n      case value\n      when 1\n        2\n      end; 3\n    end\n  end\nend\n",
      "semicolon-after-case"
    )
    case_when_control_assert_semicolon_rejected(
      "class Box\n  def f(value : Int32) : Int32\n    if value > 0\n      1; if value > 1\n        case value\n        when 2\n          3\n        end\n      end\n    end\n  end\nend\n",
      "semicolon-before-nested-case-control"
    )
  end

  it "preserves semicolon-separated nominal block controls without Case" do
    {
      {"if", AdamasV2::SyntaxNodeKind::If},
      {"unless", AdamasV2::SyntaxNodeKind::Unless},
    }.each do |keyword, expected_kind|
      source = "class Box\n  def f(value : Int32) : Int32\n    #{keyword} value > 0; 1; end; 2\n  end\nend\n"
      result = case_when_control_public_red_parse("semicolon-preservation-#{keyword}", source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), case_when_control_public_red_issue(result)
      tree = result.tree.not_nil!
      tree.nodes.none?(&.kind.case?).should be_true

      method = tree.nodes.find(&.kind.method_def?).not_nil!
      method_body = tree.resolve(method.children.last)
      method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      method_body.children.size.should eq(1)
      authored_body = tree.resolve(method_body.children.first)
      statements = if authored_body.kind.expressions?
                     authored_body.children.map { |ref| tree.resolve(ref) }
                   else
                     [authored_body]
                   end
      statements.map(&.kind).should eq([expected_kind, AdamasV2::SyntaxNodeKind::NumberLiteral])

      control = statements.first
      control.end_span.should_not be_nil
      control_children = control.children.map { |ref| tree.resolve(ref) }
      control_children.size.should eq(3)
      control_children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      control_children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    end
  end

  it "returns Complete for measured target if_singleton_then_case" do
    source = case_when_control_public_red_source("if_singleton_then_case", "3492e07ea92247e7845ec1a4576064a0c80444b95c67bfd5cdbc51615683f7df")
    result = case_when_control_public_red_parse("if_singleton_then_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "if_singleton_then_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target unless_singleton_then_case" do
    source = case_when_control_public_red_source("unless_singleton_then_case", "3101ef640a010b467c3229893095c15cd297c60512fd8c0237c93c22704f8b68")
    result = case_when_control_public_red_parse("unless_singleton_then_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "unless_singleton_then_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target if_expressions_then_case_siblings" do
    source = case_when_control_public_red_source("if_expressions_then_case_siblings", "f02460d67b2b213f0b00e196f7e1fb996ab4186ccd49317494f36bb6ed0cac5b")
    result = case_when_control_public_red_parse("if_expressions_then_case_siblings", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "if_expressions_then_case_siblings: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target unless_expressions_then_case_siblings" do
    source = case_when_control_public_red_source("unless_expressions_then_case_siblings", "5ffc12ccb0f7481440430982eef3ad07098fd3a2a719e28be37f76ac87d079d8")
    result = case_when_control_public_red_parse("unless_expressions_then_case_siblings", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "unless_expressions_then_case_siblings: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target nested_if_unless_case" do
    source = case_when_control_public_red_source("nested_if_unless_case", "245933492b937e3dad4823b59d5bb38f9ddd248716818d28ee716f169de225fd")
    result = case_when_control_public_red_parse("nested_if_unless_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "nested_if_unless_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target nested_unless_if_case" do
    source = case_when_control_public_red_source("nested_unless_if_case", "115f9aa655f17ee54f85245f3932906fb6aea5bff0d25e4bb72f369e6c838f14")
    result = case_when_control_public_red_parse("nested_unless_if_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "nested_unless_if_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target case_arm_nested_control_case" do
    source = case_when_control_public_red_source("case_arm_nested_control_case", "ee66e49996b505d229c6ae667743ba79fa879552353d8e41c44a2a8c651a4c80")
    result = case_when_control_public_red_parse("case_arm_nested_control_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "case_arm_nested_control_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target case_else_nested_unless_case" do
    source = case_when_control_public_red_source("case_else_nested_unless_case", "741f8cf89be9a2018f810accda71950341f2284c5c4c4947eddf17655bec0368")
    result = case_when_control_public_red_parse("case_else_nested_unless_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "case_else_nested_unless_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target module_if_then_case" do
    source = case_when_control_public_red_source("module_if_then_case", "1ec0ce35aae32456474899802d510d9894a90052e3a29c107d421216ad7bfbb8")
    result = case_when_control_public_red_parse("module_if_then_case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "module_if_then_case: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "returns Complete for measured target if_case_assignment_subject_binding" do
    source = case_when_control_public_red_source("if_case_assignment_subject_binding", "e544c59baa03ffbeb7ccf013af473f8035689203b5daf8e71dce388d7234cdcb")
    result = case_when_control_public_red_parse("if_case_assignment_subject_binding", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "if_case_assignment_subject_binding: actual=#{result.status} issue=#{case_when_control_public_red_issue(result)}"
    result.issue.should be_nil
    result.tree.should_not be_nil
  end
end
