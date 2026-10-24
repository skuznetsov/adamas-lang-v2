require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def parse_empty_case_arm_source(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-empty-arm-spec", "mem://case-empty-arm/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def empty_case_arm_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def copied_case_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, span, node.name, node.value, children, node.call_form,
    node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, node.end_span, node.integer_literal, node.block_parameters,
    node.header_span, node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name
  )
end

private def complete_empty_case_tree(source : String) : AdamasV2::SyntaxTree
  result = parse_empty_case_arm_source(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  result.tree.not_nil!
end

describe "source-owned empty Case arms" do
  it "anchors an empty comment-only WhenBody at its immediate next arm" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
            # intentionally empty
          when 2
            2
          end
          0
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    arms = case_node.children[1..].map { |ref| tree.resolve(ref) }.select(&.kind.when_arm?)
    arms.size.should eq(2)
    first_header = tree.resolve(arms[0].children[0])
    first_body = tree.resolve(arms[0].children[1])
    first_header.kind.when_header?.should be_true
    first_body.kind.when_body?.should be_true
    first_body.children.should be_empty
    first_body.span.start_byte.should eq(first_body.span.end_byte)
    first_body.span.start_byte.should eq(arms[1].span.start_byte)
    empty_case_arm_slice(source, arms[1].span)[0, 4].should eq("when")
    empty_case_arm_slice(source, first_body.span).should eq("")
    arms[0].span.end_byte.should eq(first_body.span.start_byte)
  end

  it "keeps an empty ElseArm attached to its exact keyword" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
            1
          else
            # intentionally empty
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    else_arm = tree.resolve(case_node.children.last)
    else_arm.kind.else_arm?.should be_true
    else_arm.children.should be_empty
    keyword = else_arm.name_span.not_nil!
    else_arm.span.start_byte.should eq(keyword.start_byte)
    else_arm.span.end_byte.should eq(keyword.end_byte)
    empty_case_arm_slice(source, keyword).should eq("else")
    ending = case_node.end_span.not_nil!
    empty_case_arm_slice(source, ending).should eq("end")
    case_node.span.end_byte.should eq(ending.end_byte)
  end

  it "rejects an empty ElseArm span that extends beyond its authenticated keyword" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
            1
          else
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    else_arm = tree.nodes.find(&.kind.else_arm?).not_nil!
    keyword = else_arm.name_span.not_nil!
    forged_span = AdamasV2::SourceSpan.new(tree.revision, keyword.start_byte, keyword.end_byte + 1)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "empty-case-else-span-includes-gap") do |node|
        node.ref == else_arm.ref ? copied_case_node(node, forged_span) : node
      end
    end
    error.message.not_nil!.should contain("ElseArm")
  end

  it "stops a nested empty arm at its own end and preserves both following siblings" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
            case value
            when 2
            end
            3
          when 4
            4
          end
          5
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    cases = tree.nodes.select(&.kind.case?).sort_by(&.span.start_byte)
    cases.size.should eq(2)
    outer_case, inner_case = cases
    inner_end = inner_case.end_span.not_nil!
    empty_case_arm_slice(source, inner_end).should eq("end")
    inner_arm = tree.resolve(inner_case.children[1])
    inner_body = tree.resolve(inner_arm.children[1])
    inner_body.children.should be_empty
    inner_body.span.start_byte.should eq(inner_end.start_byte)

    outer_first_arm = tree.resolve(outer_case.children[1])
    outer_first_body = tree.resolve(outer_first_arm.children[1])
    outer_body = outer_first_body.children.map { |ref| tree.resolve(ref) }
    outer_body.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Case,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    empty_case_arm_slice(source, outer_body.last.span).should eq("3")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_body = tree.resolve(method.children.last)
    body_expressions = tree.resolve(method_body.children.first)
    after_case = body_expressions.children.map { |ref| tree.resolve(ref) }.last
    after_case.kind.number_literal?.should be_true
    empty_case_arm_slice(source, after_case.span).should eq("5")
  end

  it "uses the shared separator traversal for empty and multiline then bodies" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1 then
          when 2 then # intentionally empty
          when 3 then 3
          when 4 then
            4
            5
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    arms = case_node.children[1..].map { |ref| tree.resolve(ref) }.select(&.kind.when_arm?)
    arms.size.should eq(4)
    first_body = tree.resolve(arms[0].children[1])
    second_body = tree.resolve(arms[1].children[1])
    same_line_body = tree.resolve(arms[2].children[1])
    multiline_body = tree.resolve(arms[3].children[1])
    first_body.children.should be_empty
    second_body.children.should be_empty
    first_body.span.start_byte.should eq(arms[1].span.start_byte)
    second_body.span.start_byte.should eq(arms[2].span.start_byte)
    same_line_body.children.size.should eq(1)
    empty_case_arm_slice(source, tree.resolve(same_line_body.children.first).span).should eq("3")
    multiline_body.children.size.should eq(2)
    multiline_body.children.map { |ref| empty_case_arm_slice(source, tree.resolve(ref).span) }.should eq(["4", "5"])
  end

  it "retains nonempty same-line and else bodies" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1 then 7
          else
            8
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    arm = tree.resolve(case_node.children[1])
    body = tree.resolve(arm.children[1])
    body.children.size.should eq(1)
    empty_case_arm_slice(source, tree.resolve(body.children.first).span).should eq("7")
    else_arm = tree.resolve(case_node.children.last)
    else_arm.children.size.should eq(1)
    empty_case_arm_slice(source, tree.resolve(else_arm.children.first).span).should eq("8")
  end

  it "preserves the existing missing-condition and missing-end refusal boundaries" do
    missing_condition = parse_empty_case_arm_source(<<-CRYSTAL)
      class Box
        def f(value : Int32) : Int32
          case value
          when
          end
        end
      end
      CRYSTAL
    missing_condition.status.should eq(AdamasV2::ParseStatus::Unsupported)
    missing_condition.tree.should be_nil

    unterminated = parse_empty_case_arm_source(<<-CRYSTAL)
      case value
      when 1
        1
      CRYSTAL
    unterminated.tree.should be_nil
    unterminated.status.should_not eq(AdamasV2::ParseStatus::Complete)
  end

  it "rejects a zero-width WhenBody that skips a real statement" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
            9
          when 2
            2
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    first_arm = tree.resolve(case_node.children[1])
    following_arm = tree.resolve(case_node.children[2])
    first_body_ref = first_arm.children[1]
    anchor = following_arm.span.start_byte
    point = AdamasV2::SourceSpan.new(tree.revision, anchor, anchor)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "empty-case-body-skips-statement") do |node|
        if node.ref == first_body_ref
          copied_case_node(node, point, [] of AdamasV2::NodeRef)
        elsif node.ref == first_arm.ref
          copied_case_node(node, AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, anchor))
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("WhenArm")
  end

  it "rejects an empty anchor that skips an intervening Case delimiter" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
          when 2
          when 3
            3
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    first_arm = tree.resolve(case_node.children[1])
    third_arm = tree.resolve(case_node.children[3])
    first_body_ref = first_arm.children[1]
    anchor = third_arm.span.start_byte
    point = AdamasV2::SourceSpan.new(tree.revision, anchor, anchor)
    without_middle = [case_node.children[0], case_node.children[1], case_node.children[3]]

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "empty-case-body-skips-arm") do |node|
        if node.ref == case_node.ref
          copied_case_node(node, node.span, without_middle)
        elsif node.ref == first_body_ref
          copied_case_node(node, point, [] of AdamasV2::NodeRef)
        elsif node.ref == first_arm.ref
          copied_case_node(node, AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, anchor))
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("source-owned")
  end

  it "rejects an empty WhenBody without its authenticated WhenArm parent" do
    source = <<-CRYSTAL
      class Box
        def f(value : Int32) : Int32
          case value
          when 1
          end
        end
      end
      CRYSTAL
    tree = complete_empty_case_tree(source)
    body = tree.nodes.find(&.kind.when_body?).not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, body.ref, "orphan-empty-case-body") { |node| node }
    end
    error.message.should eq("WhenBody must be child slot 1 of WhenArm")
  end
end
