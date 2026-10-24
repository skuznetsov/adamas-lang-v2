require "../spec_helper"
require "json"
require "digest/sha256"
require "./syntax_tree_mutation_helpers"

private def parse_case_when_public_red(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-when-public-red", "mem://case-when/red-draft", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_when_source_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def assert_case_when_topology(
  source : String,
  tree : AdamasV2::SyntaxTree,
  expected_case_count : Int32,
) : Nil
  nodes = tree.nodes
  parents = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |parent, parent_index|
    parent.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
  end

  cases = nodes.select(&.kind.case?)
  cases.size.should eq(expected_case_count)
  cases.each do |case_node|
    children = case_node.children.map { |ref| tree.resolve(ref) }
    children.size.should be >= 2
    subject = children.first
    subject.span.start_byte.should be > case_node.span.start_byte
    case_when_source_slice(source, case_node.span)[0, 4].should eq("case")
    ending = case_node.end_span.not_nil!
    case_when_source_slice(source, ending).should eq("end")
    case_node.span.end_byte.should eq(ending.end_byte)

    has_else = children.last.kind.else_arm?
    arms = children[1, children.size - 1 - (has_else ? 1 : 0)]
    arms.should_not be_empty
    arms.each do |arm|
      arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
      arm.span.start_byte.should be > subject.span.end_byte
      arm_children = arm.children.map { |ref| tree.resolve(ref) }
      arm_children.size.should eq(2)
      header, body = arm_children
      header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
      header_children = header.children.map { |ref| tree.resolve(ref) }
      header_children.should_not be_empty
      case_when_source_slice(source, header.span)[0, 4].should eq("when")
      header.span.end_byte.should eq(header_children.last.span.end_byte)
      header_children.each_with_index do |left, index|
        next if index == header_children.size - 1

        right = header_children[index + 1]
        comma = source.index(',', left.span.end_byte.to_i32)
        comma.should_not be_nil
        comma.not_nil!.should be < right.span.start_byte
      end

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
      else_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
      keyword = else_arm.name_span.not_nil!
      case_when_source_slice(source, keyword).should eq("else")
      keyword.start_byte.should eq(else_arm.span.start_byte)
      else_children = else_arm.children.map { |ref| tree.resolve(ref) }
      else_children.should_not be_empty
      else_arm.span.end_byte.should eq(else_children.last.span.end_byte)
      parents[else_arm.ref.index.to_i32].should eq(case_node.ref.index.to_i32)
    end

    parent_index = parents[case_node.ref.index.to_i32]
    parent_index.should be >= 0
    parent = nodes[parent_index]
    parent.children.should contain(case_node.ref)
    parent.span.start_byte.should be <= case_node.span.start_byte
    parent.span.end_byte.should be >= case_node.span.end_byte
  end
end

private def assert_if_unless_return_topology(source : String, tree : AdamasV2::SyntaxTree) : Nil
  tree.nodes.count(&.kind.if?).should eq(1)
  tree.nodes.count(&.kind.unless?).should eq(1)
  tree.nodes.count(&.kind.return?).should eq(2)
  tree.nodes.count(&.kind.case?).should eq(0)

  outer = tree.nodes.find(&.kind.if?).not_nil!
  outer.span.start_byte.should eq(source.index("if value == 0").not_nil!.to_i64)
  outer.span.end_byte.should eq(outer.end_span.not_nil!.end_byte)
  case_when_source_slice(source, outer.end_span.not_nil!).should eq("end")
  condition, then_body, else_body = outer.children.map { |ref| tree.resolve(ref) }
  condition.kind.call?.should be_true
  case_when_source_slice(source, condition.span).should eq("value == 0")
  then_body.kind.return?.should be_true
  case_when_source_slice(source, then_body.span).should eq("return 1")
  else_body.kind.unless?.should be_true

  nested_condition, nested_body, nested_else = else_body.children.map { |ref| tree.resolve(ref) }
  nested_condition.kind.call?.should be_true
  case_when_source_slice(source, nested_condition.span).should eq("value == 2")
  nested_body.kind.return?.should be_true
  case_when_source_slice(source, nested_body.span).should eq("return 2")
  nested_else.kind.nop?.should be_true
  nested_else.span.start_byte.should eq(else_body.end_span.not_nil!.start_byte)
  nested_else.span.end_byte.should eq(else_body.end_span.not_nil!.start_byte)
  case_when_source_slice(source, else_body.end_span.not_nil!).should eq("end")

  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method_body = tree.resolve(method.children.last)
  expressions = tree.resolve(method_body.children.first)
  statements = expressions.children.map { |ref| tree.resolve(ref) }
  statements.map(&.kind).should eq([
    AdamasV2::SyntaxNodeKind::If,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
  ])
  case_when_source_slice(source, statements.last.span).should eq("3")
end

private def assert_case_assignment_promotion_topology(source : String, tree : AdamasV2::SyntaxTree) : Nil
  assert_case_when_topology(source, tree, 1)
  tree.nodes.count(&.kind.assign?).should eq(1)

  assignment = tree.nodes.find(&.kind.assign?).not_nil!
  assignment.children.size.should eq(2)
  target, value = assignment.children.map { |ref| tree.resolve(ref) }
  target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  target.name.should eq("result")
  value.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
  case_when_source_slice(source, target.span).should eq("result")
  case_when_source_slice(source, value.span).should start_with("case value")
  assignment.span.start_byte.should eq(target.span.start_byte)
  assignment.span.end_byte.should eq(value.span.end_byte)

  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method_body = tree.resolve(method.children.last)
  method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  method_body.children.size.should eq(1)
  statements = tree.resolve(method_body.children.first)
  statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
  statement_nodes = statements.children.map { |ref| tree.resolve(ref) }
  statement_nodes.map(&.kind).should eq([
    AdamasV2::SyntaxNodeKind::Assign,
    AdamasV2::SyntaxNodeKind::Var,
  ])
  statement_nodes.first.ref.should eq(assignment.ref)
  statement_nodes.last.name.should eq("result")
end

private def case_when_clone_as_orphan_root(tree : AdamasV2::SyntaxTree, root : AdamasV2::SyntaxNode) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  selected = {} of Int64 => Bool
  pending = [root.ref]
  until pending.empty?
    ref = pending.pop
    next if selected[ref.index]?

    selected[ref.index] = true
    nodes[ref.index.to_i32].children.each { |child| pending << child }
  end

  arena = AdamasV2::ArenaId.create(tree.revision, "forged-orphan-case")
  old_indices = selected.keys.sort
  remapped = {} of Int64 => AdamasV2::NodeRef
  old_indices.each_with_index do |old_index, new_index|
    remapped[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end
  forged_nodes = old_indices.map do |old_index|
    original = nodes[old_index.to_i32]
    AdamasV2::SyntaxNode.new(
      remapped[old_index], original.kind, original.span, original.name, original.value,
      original.children.map { |child| remapped[child.index] }, original.call_form,
      original.name_span, original.path_is_absolute, original.is_struct, original.is_abstract,
      original.visibility, original.end_span, original.integer_literal
    )
  end
  AdamasV2::SyntaxTree.new(tree.revision, arena, remapped[root.ref.index], forged_nodes)
end

private def case_when_replace_children(
  tree : AdamasV2::SyntaxTree,
  original : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    if node.ref == original.ref
      AdamasV2::SyntaxNode.new(
        node.ref, node.kind, node.span, node.name, node.value, children, node.call_form,
        node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
        node.visibility, node.end_span, node.integer_literal
      )
    else
      node
    end
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private class CaseWhenForbiddenAncestorBuilder
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId
  getter source : String

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("case-when-forbidden-ancestor", "mem://case-when/forged-control", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "forged-control")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(text : String, occurrence : Int32 = 0) : AdamasV2::SourceSpan
    cursor = 0
    occurrence.times { cursor = @source.index(text, cursor).not_nil! + text.bytesize }
    start = @source.index(text, cursor).not_nil!.to_i64
    AdamasV2::SourceSpan.new(@revision, start, start + text.bytesize.to_i64)
  end

  def point(byte_offset : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, byte_offset, byte_offset)
  end

  def between(first : AdamasV2::SourceSpan, last : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, first.start_byte, last.end_byte)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    value : String? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
    integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, nil, value, children, end_span: end_span, integer_literal: integer_literal
    )
    ref
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def case_when_control_ancestor_forgery : AdamasV2::SyntaxTree
  source = "if true\n  case 1\n  when 1\n    2\n  end\nend\n"
  builder = CaseWhenForbiddenAncestorBuilder.new(source)
  condition_span = builder.span("true")
  condition = builder.append(AdamasV2::SyntaxNodeKind::BoolLiteral, condition_span, value: "true")
  subject_span = builder.span("1")
  subject = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral, subject_span, value: "1",
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  when_keyword = builder.span("when")
  condition_span = builder.span("1", 1)
  arm_condition = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral, condition_span, value: "1",
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  header = builder.append(
    AdamasV2::SyntaxNodeKind::WhenHeader,
    builder.between(when_keyword, condition_span),
    [arm_condition]
  )
  body_span = builder.span("2")
  statement = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral, body_span, value: "2",
    integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  body = builder.append(AdamasV2::SyntaxNodeKind::WhenBody, body_span, [statement])
  arm = builder.append(
    AdamasV2::SyntaxNodeKind::WhenArm,
    builder.between(when_keyword, body_span),
    [header, body]
  )
  case_keyword = builder.span("case")
  case_ending = builder.span("end")
  case_node = builder.append(
    AdamasV2::SyntaxNodeKind::Case,
    builder.between(case_keyword, case_ending),
    [subject, arm],
    end_span: case_ending
  )
  control_ending = builder.span("end", 1)
  nop = builder.append(AdamasV2::SyntaxNodeKind::Nop, builder.point(control_ending.start_byte))
  root = builder.append(
    AdamasV2::SyntaxNodeKind::If,
    builder.between(builder.span("if"), control_ending),
    [condition, case_node, nop],
    end_span: control_ending
  )
  builder.finish(root)
end

describe "ordinary method-body case/when public RED" do
  # Source SHA-256: 2e598bc0604516e6c04838da78d3e06208751e65cfb468d21d3f21ccd3f86791
  it "admits a subject, ordered multi-condition arms, and an else" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 0, 1
            2
          when 3
            4
          else
            5
          end
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    assert_case_when_topology(source, result.tree.not_nil!, 1)
  end

  # Source SHA-256: 951351cf3cb12177c438f4a203826b2c3775a4c379fbbdb809906b59aecefe17
  it "admits a subject-bearing case without an else" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 0
            1
          end
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    assert_case_when_topology(source, result.tree.not_nil!, 1)
  end

  # Source SHA-256: 276e4b5363957ab7f4ef3bd18eb5a864d8654ec34a746796b7270b0034171a85
  it "keeps an assignment as the case subject and binds it for the following statement" do
    source = <<-CRYSTAL
      class Box
        def f
          case item = @session.current_item
          when nil
            0
          when ParseTrivia
            1
          when ParseToken
            2
          end
          item
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    assert_case_when_topology(source, result.tree.not_nil!, 1)
    case_node = result.tree.not_nil!.nodes.find(&.kind.case?).not_nil!
    subject = result.tree.not_nil!.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment_children = subject.children.map { |ref| result.tree.not_nil!.resolve(ref) }
    assignment_children.first.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    assignment_children.first.name.should eq("item")
    following_item = result.tree.not_nil!.nodes.find { |node| node.kind.var? && node.name == "item" && node.span.start_byte > case_node.span.end_byte }
    following_item.should_not be_nil
  end

  # Source SHA-256: 794008cee905b4fef1b1d9ab0df72dc000187f410be8d12298d14ecb005433a3
  it "admits comma-newline continuation in an ordered when condition list" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 0,
               1,
               2
            3
          else
            4
          end
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    assert_case_when_topology(source, result.tree.not_nil!, 1)
  end

  # Source SHA-256: a974963e210f94c9405c06289b1a65e8532c1076ab461b294be8efdab8473a80
  it "keeps a nested case in its arm and the following statement outside" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 0
            case value
            when 0
              1
            else
              2
            end
          else
            3
          end
          4
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    assert_case_when_topology(source, result.tree.not_nil!, 2)
    tree = result.tree.not_nil!
    cases = tree.nodes.select(&.kind.case?)
    outer = cases.max_by(&.span.end_byte)
    nested = cases.find { |node| node.ref != outer.ref }.not_nil!
    parents = Array(Int32).new(tree.nodes.size, -1)
    tree.nodes.each_with_index { |parent, index| parent.children.each { |child| parents[child.index.to_i32] = index.to_i32 } }
    nested_parent = tree.nodes[parents[nested.ref.index.to_i32]]
    nested_parent.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
    outer_parent = tree.nodes[parents[outer.ref.index.to_i32]]
    siblings = outer_parent.children
    case_position = siblings.index(outer.ref).not_nil!
    following = tree.resolve(siblings[case_position + 1])
    following.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    case_when_source_slice(source, following.span).should eq("4")
  end
end

private def assert_case_empty_when_fixture_topology(source : String, tree : AdamasV2::SyntaxTree) : Nil
  cases = tree.nodes.select(&.kind.case?)
  cases.size.should eq(1)
  case_node = cases.first
  arms = case_node.children[1..].map { |ref| tree.resolve(ref) }.select(&.kind.when_arm?)
  arms.size.should eq(2)
  empty_arm, following_arm = arms
  empty_header = tree.resolve(empty_arm.children[0])
  empty_body = tree.resolve(empty_arm.children[1])
  empty_header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
  empty_body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
  empty_body.children.should be_empty
  empty_body.span.start_byte.should eq(empty_body.span.end_byte)
  empty_body.span.start_byte.should eq(following_arm.span.start_byte)
  case_when_source_slice(source, empty_body.span).should eq("")
  case_when_source_slice(source, following_arm.span)[0, 4].should eq("when")
  empty_arm.span.end_byte.should eq(empty_body.span.start_byte)
end

private def assert_case_empty_else_fixture_topology(source : String, tree : AdamasV2::SyntaxTree) : Nil
  case_node = tree.nodes.find(&.kind.case?).not_nil!
  else_arm = tree.resolve(case_node.children.last)
  else_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
  else_arm.children.should be_empty
  keyword = else_arm.name_span.not_nil!
  else_arm.span.start_byte.should eq(keyword.start_byte)
  else_arm.span.end_byte.should eq(keyword.end_byte)
  case_when_source_slice(source, keyword).should eq("else")
  ending = case_node.end_span.not_nil!
  case_when_source_slice(source, ending).should eq("end")
  case_node.span.end_byte.should eq(ending.end_byte)
end

describe "the captured Case/When partition with current if/else promotion" do
  it "matches all fourteen immutable rows and source-owned diagnostics" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/case_when_candidate_statuses.json"))
    rows = fixture["cases"].as_a
    rows.size.should eq(14)
    fixture["expected_candidate_partition"]["Complete"].as_i.should eq(5)
    fixture["expected_candidate_partition"]["Unsupported"].as_i.should eq(8)
    fixture["expected_candidate_partition"]["Rejected"].as_i.should eq(1)

    captured_observed = Hash(String, Int32).new(0)
    observed = Hash(String, Int32).new(0)
    pin_observed = Hash(String, Int32).new(0)
    rows.each do |row|
      source = row["source"].as_s
      Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s)
      result = parse_case_when_public_red(source)
      pin_observed[row["pin_status"].as_s] += 1
      captured_status = row["candidate_status"].as_s
      captured_observed[captured_status] += 1
      promoted_if_unless = row["name"].as_s == "if_unless_return_preservation"
      promoted_case_assignment = row["name"].as_s == "case_in_assignment_value_boundary"
      promoted_empty_when = row["name"].as_s == "empty_when_body_before_next_arm"
      promoted_empty_else = row["name"].as_s == "explicit_empty_else_body"
      expected_status = promoted_if_unless || promoted_case_assignment || promoted_empty_when || promoted_empty_else ? "Complete" : captured_status
      observed[expected_status] += 1
      issue_detail = if issue = result.issue
                       range = issue.range
                       "#{issue.code}: #{issue.message} @#{range.start_byte}..#{range.end_byte}"
                     else
                       "none"
                     end
      result.status.to_s.should eq(expected_status), "#{row["name"].as_s}: actual=#{result.status} issue=#{issue_detail}"
      if expected_status == "Complete"
        result.tree.should_not be_nil
        result.issue.should be_nil
        if promoted_if_unless
          captured_status.should eq("Unsupported")
          row["diagnostic"]["code"].as_s.should eq("UnsupportedSyntax")
          row["diagnostic"]["anchor"].as_s.should eq("else")
          assert_if_unless_return_topology(source, result.tree.not_nil!)
        elsif promoted_case_assignment
          captured_status.should eq("Unsupported")
          diagnostic = row["diagnostic"]
          diagnostic["code"].as_s.should eq("UnsupportedSyntax")
          diagnostic["anchor"].as_s.should eq("case")
          diagnostic["message"].as_s.should eq("keyword expression is outside the method expression slice")
          assert_case_assignment_promotion_topology(source, result.tree.not_nil!)
        elsif promoted_empty_when
          captured_status.should eq("Unsupported")
          assert_case_empty_when_fixture_topology(source, result.tree.not_nil!)
        elsif promoted_empty_else
          captured_status.should eq("Unsupported")
          assert_case_empty_else_fixture_topology(source, result.tree.not_nil!)
        end
        next
      end

      result.tree.should be_nil
      issue = result.issue.not_nil!
      diagnostic = row["diagnostic"]
      issue.code.to_s.should eq(diagnostic["code"].as_s), row["name"].as_s
      issue.message.should eq(diagnostic["message"].as_s), row["name"].as_s
      range = issue.range.as(AdamasV2::SourceSpan)
      anchor = diagnostic["anchor"].as_s
      if anchor == "<eof>"
        range.start_byte.should eq(source.bytesize.to_i64)
        range.end_byte.should eq(source.bytesize.to_i64)
      else
        occurrence = diagnostic["occurrence"]?.try(&.as_i) || 0
        cursor = 0
        occurrence.times { cursor = source.index(anchor, cursor).not_nil! + anchor.bytesize }
        start = source.index(anchor, cursor).not_nil!.to_i64
        range.start_byte.should eq(start), row["name"].as_s
        range.end_byte.should eq(start + anchor.bytesize), row["name"].as_s
      end
    end

    captured_observed.should eq({"Complete" => 5, "Unsupported" => 8, "Rejected" => 1})
    observed.should eq({"Complete" => 9, "Unsupported" => 4, "Rejected" => 1})
    pin_observed.should eq({"Accepted" => 11, "Rejected" => 3})
  end
end

describe "nominal if/unless return preservation" do
  it "retains no-else controls and following method statements" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          if value == 0
            return 1
          end
          unless value == 2
            return 2
          end
          3
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind == AdamasV2::SyntaxNodeKind::If }.should eq(1)
    tree.nodes.count { |node| node.kind == AdamasV2::SyntaxNodeKind::Unless }.should eq(1)
    tree.nodes.count { |node| node.kind == AdamasV2::SyntaxNodeKind::Return }.should eq(2)
    tree.nodes.count(&.kind.case?).should eq(0)

    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body_expressions = tree.resolve(method_body.children.first)
    body_expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements = body_expressions.children.map { |ref| tree.resolve(ref) }
    statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::If,
      AdamasV2::SyntaxNodeKind::Unless,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    case_when_source_slice(source, statements.last.span).should eq("3")

    controls = statements[0, 2]
    controls.each_with_index do |control, index|
      expected_keyword = index == 0 ? "if" : "unless"
      expected_condition = index == 0 ? "value == 0" : "value == 2"
      expected_return = index == 0 ? "return 1" : "return 2"
      control.span.start_byte.should eq(source.index(expected_keyword).not_nil!.to_i64)
      case_when_source_slice(source, control.end_span.not_nil!).should eq("end")
      control.span.end_byte.should eq(control.end_span.not_nil!.end_byte)
      condition, then_body, implicit_else = control.children.map { |ref| tree.resolve(ref) }
      case_when_source_slice(source, condition.span).should eq(expected_condition)
      then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Return)
      case_when_source_slice(source, then_body.span).should eq(expected_return)
      implicit_else.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
      implicit_else.span.start_byte.should eq(control.end_span.not_nil!.start_byte)
      implicit_else.span.end_byte.should eq(control.end_span.not_nil!.start_byte)
    end
  end
end

describe "Case statement slot guards" do
  it "admits Case as an expression in a call-block body" do
    source = <<-CRYSTAL
      class Box
        def f
          client.run do
            case 1
            when 1
              2
            end
          end
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(1)
    block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("run")
    body = tree.resolve(block.children.last)
    body.kind.block?.should be_true
    body.children.size.should eq(1)
    statements = tree.resolve(body.children.first)
    case_node = if statements.kind.expressions?
                  statements.children.size.should eq(1)
                  tree.resolve(statements.children.first)
                else
                  statements
                end
    case_node.kind.case?.should be_true
    case_node.span.start_byte.should eq(source.index("case 1").not_nil!.to_i64)
    case_when_source_slice(source, case_node.end_span.not_nil!).should eq("end")
  end

  it "preserves source-authenticated private and protected Case method ownership" do
    ["private", "protected"].each do |visibility|
      source = <<-CRYSTAL
        class Box
          #{visibility} def f
            case 1
            when 1
              2
            end
          end
        end
        CRYSTAL

      result = parse_case_when_public_red(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      parents = Array(Int32).new(tree.nodes.size, -1)
      tree.nodes.each_with_index do |parent, parent_index|
        parent.children.each do |child|
          parents[child.index.to_i32] = parent_index.to_i32
        end
      end

      wrappers = tree.nodes.select(&.kind.visibility_modifier?)
      wrappers.size.should eq(1)
      wrapper = wrappers.first
      expected_visibility = if visibility == "private"
                              AdamasV2::DeclarationVisibility::Private
                            else
                              AdamasV2::DeclarationVisibility::Protected
                            end
      wrapper.visibility.should eq(expected_visibility)
      wrapper.span.start_byte.should eq(source.index("#{visibility} def f").not_nil!.to_i64)
      wrapper.children.size.should eq(1)

      method = tree.resolve(wrapper.children.first)
      method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      parents[method.ref.index.to_i32].should eq(wrapper.ref.index.to_i32)
      method.span.start_byte.should eq(source.index("def f").not_nil!.to_i64)
      method.span.end_byte.should eq(wrapper.span.end_byte)
      method.children.size.should eq(2)
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)

      method_body = tree.resolve(method.children.last)
      method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      parents[method_body.ref.index.to_i32].should eq(method.ref.index.to_i32)
      method_body.children.size.should eq(1)
      case_node = tree.resolve(method_body.children.first)
      case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
      tree.nodes.count(&.kind.case?).should eq(1)
      parents[case_node.ref.index.to_i32].should eq(method_body.ref.index.to_i32)
      method_body.span.start_byte.should eq(case_node.span.start_byte)
      method_body.span.end_byte.should eq(case_node.span.end_byte)
      case_node.span.start_byte.should eq(source.index("case 1").not_nil!.to_i64)
      ending = case_node.end_span.not_nil!
      case_when_source_slice(source, ending).should eq("end")
      case_node.span.end_byte.should eq(ending.end_byte)

      nominal_body_index = parents[wrapper.ref.index.to_i32]
      nominal_body_index.should be >= 0
      nominal_body = tree.nodes[nominal_body_index]
      nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      nominal_body.children.should eq([wrapper.ref])
      owner_index = parents[nominal_body_index]
      owner_index.should be >= 0
      owner = tree.nodes[owner_index]
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      owner.children.last.should eq(nominal_body.ref)
    end
  end

  it "admits a typed direct-self receiver Case" do
    source = <<-CRYSTAL
      class Box
        def self.f : Int32
          case 1
          when 1
            2
          end
        end
      end
      CRYSTAL

    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(1)
    method = tree.nodes.find { |node| node.kind.method_def? && node.children.size == 3 }.not_nil!
    tree.resolve(method.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    tree.resolve(method.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    tree.resolve(method.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  end

  it "keeps direct and assignment-subject call blocks tree-free Unsupported" do
    direct = <<-CRYSTAL
      class Box
        def f
          case client.run do
            1
          end
          when 1
            2
          end
        end
      end
      CRYSTAL
    assigned = <<-CRYSTAL
      class Box
        def f
          case item = client.run do
            1
          end
          when 1
            2
          end
        end
      end
      CRYSTAL

    expect_case_unsupported_keyword(direct, "do")
    expect_case_unsupported_keyword(assigned, "do")
  end

  it "keeps class-variable compound assignment outside Case statement corridors" do
    arm = <<-CRYSTAL
      class Box
        def f(value : Int32)
          case value
          when 1
            @@count += 2
          end
        end
      end
      CRYSTAL
    subject = <<-CRYSTAL
      class Box
        def f
          case item = @@count += 2
          when nil
            0
          end
        end
      end
      CRYSTAL
    nested_block = <<-CRYSTAL
      class Box
        def f(value : Int32)
          case value
          when 1
            client.run do
              @@count += 2
            end
          end
        end
      end
      CRYSTAL

    arm_result = parse_case_when_public_red(arm)
    arm_result.status.should eq(AdamasV2::ParseStatus::Unsupported), arm_result.issue.try(&.message)
    arm_result.tree.should be_nil
    arm_result.root.should be_nil
    arm_issue = arm_result.issue.not_nil!
    arm_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    arm_range = arm_issue.range.as(AdamasV2::SourceSpan)
    arm_start = arm.index("@@count +=").not_nil!.to_i64
    arm_range.start_byte.should eq(arm_start)
    arm_range.end_byte.should eq(arm_start + "@@count += 2".bytesize)
    case_when_source_slice(arm, arm_range).should eq("@@count += 2")

    expect_case_unsupported_keyword(subject, "+=")

    nested_result = parse_case_when_public_red(nested_block)
    nested_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    nested_result.tree.should be_nil
    nested_result.root.should be_nil
    nested_issue = nested_result.issue.not_nil!
    nested_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    nested_issue.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    nested_range = nested_issue.range.as(AdamasV2::SourceSpan)
    nested_start = nested_block.index("@@count += 2").not_nil!.to_i64
    nested_range.start_byte.should eq(nested_start)
    nested_range.end_byte.should eq(nested_start + "@@count += 2".bytesize)
    case_when_source_slice(nested_block, nested_range).should eq("@@count += 2")
  end

  it "accepts a locally valid detached Case as a public tree root" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_case_when/parser_source_span_case_when_ordinary_subject_multiple_when_else.json"))
    source = fixture["source"].as_s
    tree = parse_case_when_public_red(source).tree.not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    detached = case_when_clone_as_orphan_root(tree, case_node)
    root = detached.resolve(detached.root)
    root.kind.case?.should be_true
    root.span.should eq(case_node.span)
    root.children.size.should eq(case_node.children.size)
    case_when_source_slice(source, root.span).should start_with("case")
    case_when_source_slice(source, root.end_span.not_nil!).should eq("end")
  end

  it "rejects a detached WhenBody corridor containing a nested Case" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_case_when/parser_source_span_case_when_nested_case_then_following_statement.json"))
    source = fixture["source"].as_s
    tree = parse_case_when_public_red(source).tree.not_nil!
    body = tree.nodes.find do |node|
      node.kind.when_body? && node.children.any? { |ref| tree.resolve(ref).kind.case? }
    end.not_nil!
    body.children.any? { |ref| tree.resolve(ref).kind.case? }.should be_true
    error = expect_raises(ArgumentError) { case_when_clone_as_orphan_root(tree, body) }
    error.message.should eq("WhenBody must be child slot 1 of WhenArm")
  end

  it "rejects an orphan ElseArm corridor containing a nested Case" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
            2
          else
            case value
            when 3
              4
            end
          end
        end
      end
      CRYSTAL
    result = parse_case_when_public_red(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assert_case_when_topology(source, tree, 2)
    outer_else = tree.nodes.find do |node|
      node.kind.else_arm? && node.children.any? { |ref| tree.resolve(ref).kind.case? }
    end.not_nil!
    outer_else.children.any? { |ref| tree.resolve(ref).kind.case? }.should be_true

    error = expect_raises(ArgumentError) { case_when_clone_as_orphan_root(tree, outer_else) }
    error.message.should eq("ElseArm must be the optional final Case child")
  end

  it "rejects a WhenHeader that omits source text between its keyword and first condition" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_case_when/parser_source_span_case_when_ordinary_subject_multiple_when_else.json"))
    source = fixture["source"].as_s
    tree = parse_case_when_public_red(source).tree.not_nil!
    header = tree.nodes.find { |node| node.kind.when_header? && node.children.size == 2 }.not_nil!
    replacement = [header.children.last]
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "when-header-missing-first-condition") do |node|
        if node.ref == header.ref
          AdamasV2::SyntaxNode.new(
            node.ref, node.kind, node.span, node.name, node.value, replacement, node.call_form,
            node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
            node.visibility, node.end_span, node.integer_literal, node.block_parameters, node.header_span
          )
        else
          node
        end
      end
    end
    error.message.should eq("WhenHeader requires one or more source-owned conditions after when")
  end

  it "rejects crossed WhenArm slots, a nonfinal or duplicated else, and shared body children" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_case_when/parser_source_span_case_when_ordinary_subject_multiple_when_else.json"))
    source = fixture["source"].as_s
    tree = parse_case_when_public_red(source).tree.not_nil!
    arms = tree.nodes.select(&.kind.when_arm?)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    else_arm = tree.nodes.find(&.kind.else_arm?).not_nil!
    subject = case_node.children.first

    crossed_children = arms.first.children.map { |ref| tree.resolve(ref) }
    error = expect_raises(ArgumentError) do
      case_when_replace_children(tree, arms.first, [crossed_children[1].ref, crossed_children[0].ref])
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")

    error = expect_raises(ArgumentError) do
      case_when_replace_children(tree, case_node, [subject, else_arm.ref, arms[0].ref, arms[1].ref])
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")

    error = expect_raises(ArgumentError) do
      case_when_replace_children(tree, case_node, [subject, arms[0].ref, arms[1].ref, else_arm.ref, else_arm.ref])
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")

    body = tree.nodes.find(&.kind.when_body?).not_nil!
    statement = body.children.first
    error = expect_raises(ArgumentError) do
      case_when_replace_children(tree, body, [statement, statement])
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end

  it "publishes a source-authentic Case under an If body" do
    tree = case_when_control_ancestor_forgery
    root = tree.resolve(tree.root)
    root.kind.if?.should be_true
    condition, body, _ = root.children.map { |ref| tree.resolve(ref) }
    condition.kind.bool_literal?.should be_true
    body.kind.case?.should be_true
    body.span.start_byte.should eq(root.span.start_byte + "if true\n  ".bytesize)
    body.end_span.should_not be_nil
  end
end

private def expect_case_unsupported_keyword(source : String, needle : String) : Nil
  result = parse_case_when_public_red(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported)
  result.tree.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  range = issue.range.as(AdamasV2::SourceSpan)
  start = source.index(needle).not_nil!.to_i64
  range.start_byte.should eq(start)
  range.end_byte.should eq(start + needle.bytesize)
end
