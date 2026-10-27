require "../spec_helper"

module AdamasV2
  # Exercise the same local shape validator used by SyntaxTree validation with
  # deliberately forged Case-arm node shapes.
  def self.validate_case_arm_shape_for_spec!(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
    nodes : Array(SyntaxNode),
  ) : Nil
    input = SyntaxNodeShapeInput.new(revision, node, children, [] of SyntaxNode)
    layout = SyntaxSourceLayout.new(revision)
    tuple_source_index = DelimitedListSourceIndex.new(revision, nodes)
    tuple_validator = TupleLiteralValidator.new(revision, tuple_source_index, layout, nodes)
    CaseWhenOwnershipValidator.new(revision, layout, nodes, tuple_validator).validate_shape!(input)
  end
end

private def visibility_self_case_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "visibility-self-case-inline-spec",
      "mem://visibility-self-case-inline/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def visibility_self_case_source_at(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def visibility_self_case_assert_tree_free_refusal(source : String, label : String) : Nil
  result = visibility_self_case_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
end

private def visibility_self_case_forged_node(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  index : Int64,
  kind : AdamasV2::SyntaxNodeKind,
  start_byte : Int64,
  end_byte : Int64,
  children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
  name_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    AdamasV2::NodeRef.new(arena, index),
    kind,
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte),
    nil,
    nil,
    children,
    name_span: name_span
  )
end

describe "visibility-wrapped self Case with inline arm statements" do
  it "admits the exact eleven-arm method under private and protected self wrappers" do
    fixture = File.read("spec/frontend/fixtures/visibility_self_case_inline/decoded_simple_escape.cr")
    variants = [
      {"private", fixture, AdamasV2::DeclarationVisibility::Private},
      {
        "protected",
        fixture.sub("private def self.decoded_simple_escape", "protected def self.decoded_simple_escape"),
        AdamasV2::DeclarationVisibility::Protected,
      },
    ]

    variants.each do |label, source, visibility|
      result = visibility_self_case_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      wrappers = tree.nodes.select(&.kind.visibility_modifier?)
      wrappers.size.should eq(1)
      wrappers.first.visibility.should eq(visibility)
      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
      nominal_body = tree.resolve(owner.children.last)
      nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      nominal_body.children.should eq([wrappers.first.ref])

      method = tree.resolve(wrappers.first.children.first)
      method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      method.children.size.should eq(3)
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      signature = tree.resolve(method.children[1])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      signature.children.size.should eq(2)
      method_body = tree.resolve(method.children[2])
      method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      method_body.children.size.should eq(1)
      tree.nodes.count(&.kind.case?).should eq(1)

      case_node = tree.nodes.find(&.kind.case?).not_nil!
      visibility_self_case_source_at(source, case_node.span)[0, 4].should eq("case")
      ending = case_node.end_span.not_nil!
      visibility_self_case_source_at(source, ending).should eq("end")
      case_node.span.end_byte.should eq(ending.end_byte)

      children = case_node.children.map { |ref| tree.resolve(ref) }
      children.size.should eq(13) # subject + eleven WhenArms + final ElseArm
      visibility_self_case_source_at(source, children.first.span).should eq("byte")
      arms = children[1, 11]
      arms.each do |arm|
        arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
        visibility_self_case_source_at(source, arm.span)[0, 4].should eq("when")
        arm_children = arm.children.map { |ref| tree.resolve(ref) }
        arm_children.map(&.kind).should eq([
          AdamasV2::SyntaxNodeKind::WhenHeader,
          AdamasV2::SyntaxNodeKind::WhenBody,
        ])
        body = arm_children.last
        body.children.size.should eq(1)
        tree.resolve(body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      end

      else_arm = children.last
      else_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
      visibility_self_case_source_at(source, else_arm.name_span.not_nil!).should eq("else")
      else_arm.children.size.should eq(1)
      tree.resolve(else_arm.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
      tree.nodes.count(&.kind.else_arm?).should eq(1)
    end
  end

  it "composes inline then and else bodies with existing Case owners and multiline arms" do
    source = <<-CRYSTAL
      class VisibilitySelfCaseComposition
        private def ordinary(value : Int32) : Int32
          case value
          when 0 then assigned = value
          when 1
            assigned = value
          else assigned = value
          end
        end

        def self.direct(value : Int32) : Int32
          case value
          when 0 then value
          when 1 # the word then here is a comment
            value
          else value
          end
        end

        private def self.mixed(value : Int32) : Int32
          case value
          when 0, 1 then assigned = value
          when "then" # the word then here is a comment, too
            assigned = value
          when 1
            assigned = value
          else assigned = value
          end
        end
      end
      CRYSTAL

    result = visibility_self_case_parse(source, "existing-owner-composition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(3)
    tree.nodes.count(&.kind.when_arm?).should eq(7)
    tree.nodes.count(&.kind.else_arm?).should eq(3)

    mixed = tree.nodes.find { |node| node.kind.method_def? && node.name == "mixed" }.not_nil!
    mixed_case = tree.nodes.find { |node| node.kind.case? && node.span.start_byte > mixed.span.start_byte && node.span.end_byte < mixed.span.end_byte }.not_nil!
    mixed_arms = mixed_case.children[1..].map { |ref| tree.resolve(ref) }.select(&.kind.when_arm?)
    mixed_arms.size.should eq(3)
    first_header, first_body = mixed_arms.first.children.map { |ref| tree.resolve(ref) }
    first_header.children.size.should eq(2)
    tree.resolve(first_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    visibility_self_case_source_at(source, first_header.span).should eq("when 0, 1")
    visibility_self_case_source_at(source, AdamasV2::SourceSpan.new(
      tree.revision,
      first_header.span.end_byte,
      first_body.span.start_byte
    )).should eq(" then ")

    decoy_header, decoy_body = mixed_arms[1].children.map { |ref| tree.resolve(ref) }
    visibility_self_case_source_at(source, decoy_header.span).should eq("when \"then\"")
    visibility_self_case_source_at(source, decoy_body.span).should eq("assigned = value")
    else_arm = tree.resolve(mixed_case.children.last)
    visibility_self_case_source_at(source, AdamasV2::SourceSpan.new(
      tree.revision,
      else_arm.name_span.not_nil!.end_byte,
      tree.resolve(else_arm.children.first).span.start_byte
    )).should eq(" ")

    crlf_source = source.gsub("\n", "\r\n")
    crlf_result = visibility_self_case_parse(crlf_source, "crlf-composition")
    crlf_result.status.should eq(AdamasV2::ParseStatus::Complete), crlf_result.issue.try(&.message)
    crlf_tree = crlf_result.tree.not_nil!
    crlf_mixed = crlf_tree.nodes.find { |node| node.kind.method_def? && node.name == "mixed" }.not_nil!
    crlf_case = crlf_tree.nodes.find { |node| node.kind.case? && node.span.start_byte > crlf_mixed.span.start_byte && node.span.end_byte < crlf_mixed.span.end_byte }.not_nil!
    crlf_arms = crlf_case.children[1..].map { |ref| crlf_tree.resolve(ref) }.select(&.kind.when_arm?)
    crlf_arms.size.should eq(3)
    crlf_multiline_header, crlf_multiline_body = crlf_arms[1].children.map { |ref| crlf_tree.resolve(ref) }
    crlf_gap = visibility_self_case_source_at(crlf_source, AdamasV2::SourceSpan.new(
      crlf_tree.revision,
      crlf_multiline_header.span.end_byte,
      crlf_multiline_body.span.start_byte
    ))
    crlf_gap.should contain("\r\n")
  end

  it "admits a whole Case assignment RHS under private and protected self methods" do
    original_source = "class C\n  private def self.run(value : Int32) : Int32\n    result = case value\n    when 0 then value\n    else value\n    end\n  end\nend\n"
    with_read_source = "class C\n  private def self.run(value : Int32) : Int32\n    result = case value\n    when 0 then 1\n    else 2\n    end\n    result\n  end\nend\n"
    variants = [
      {"private-original-witness", original_source, AdamasV2::DeclarationVisibility::Private, false},
      {"private-result-read", with_read_source, AdamasV2::DeclarationVisibility::Private, true},
      {
        "protected-result-read",
        with_read_source.sub("private def self.run", "protected def self.run"),
        AdamasV2::DeclarationVisibility::Protected,
        true,
      },
    ]

    variants.each do |label, source, visibility, reads_result|
      result = visibility_self_case_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      result.root.should_not be_nil
      tree = result.tree.not_nil!

      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      nominal_body = tree.resolve(owner.children.last)
      nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      nominal_body.children.size.should eq(1)
      wrapper = tree.resolve(nominal_body.children.first)
      wrapper.kind.visibility_modifier?.should be_true
      wrapper.visibility.should eq(visibility)
      wrapper.children.size.should eq(1)

      method = tree.resolve(wrapper.children.first)
      method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      method.children.size.should eq(3)
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      body = tree.resolve(method.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      body.children.size.should eq(1)
      body_content = tree.resolve(body.children.first)
      body_statements = if reads_result
                          body_content.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
                          visibility_self_case_source_at(source, body_content.span).should eq(
                            "result = case value\n    when 0 then 1\n    else 2\n    end\n    result"
                          )
                          body_content.children.map { |ref| tree.resolve(ref) }
                        else
                          body_content.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
                          [body_content]
                        end
      body_statements.size.should eq(reads_result ? 2 : 1)

      assignment = body_statements.first
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("result")
      visibility_self_case_source_at(source, target.span).should eq("result")

      case_node = tree.resolve(assignment.children.last)
      case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
      visibility_self_case_source_at(source, case_node.span)[0, 4].should eq("case")
      case_end = case_node.end_span.not_nil!
      visibility_self_case_source_at(source, case_end).should eq("end")
      case_node.span.end_byte.should eq(case_end.end_byte)
      assignment.span.start_byte.should eq(target.span.start_byte)
      assignment.span.end_byte.should eq(case_node.span.end_byte)
      expected_case_source = if reads_result
                               "case value\n    when 0 then 1\n    else 2\n    end"
                             else
                               "case value\n    when 0 then value\n    else value\n    end"
                             end
      visibility_self_case_source_at(source, case_node.span).should eq(expected_case_source)
      visibility_self_case_source_at(source, assignment.span).should eq("result = #{expected_case_source}")

      case_children = case_node.children.map { |ref| tree.resolve(ref) }
      case_children.size.should eq(3)
      subject = case_children.first
      subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      subject.name.should eq("value")
      when_arm = case_children[1]
      when_arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
      when_children = when_arm.children.map { |ref| tree.resolve(ref) }
      when_children.map(&.kind).should eq([
        AdamasV2::SyntaxNodeKind::WhenHeader,
        AdamasV2::SyntaxNodeKind::WhenBody,
      ])
      when_header, when_body = when_children
      visibility_self_case_source_at(source, when_header.span).should eq("when 0")
      visibility_self_case_source_at(source, AdamasV2::SourceSpan.new(
        tree.revision,
        when_header.span.end_byte,
        when_body.span.start_byte
      )).should eq(" then ")
      when_value = tree.resolve(when_body.children.first)
      expected_value_kind = reads_result ? AdamasV2::SyntaxNodeKind::NumberLiteral : AdamasV2::SyntaxNodeKind::Var
      when_value.kind.should eq(expected_value_kind)

      else_arm = case_children.last
      else_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
      else_keyword = else_arm.name_span.not_nil!
      visibility_self_case_source_at(source, else_keyword).should eq("else")
      else_value = tree.resolve(else_arm.children.first)
      visibility_self_case_source_at(source, AdamasV2::SourceSpan.new(
        tree.revision,
        else_keyword.end_byte,
        else_value.span.start_byte
      )).should eq(" ")
      else_value.kind.should eq(expected_value_kind)

      if reads_result
        bound_read = body_statements.last
        bound_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        bound_read.name.should eq("result")
        visibility_self_case_source_at(source, bound_read.span).should eq("result")
      end
    end
  end

  it "admits a Case under control in a private self method" do
    source = "class C\n  private def self.run(value : Int32) : Int32\n    if value > 0\n      case value\n      when 0 then value\n      else value\n      end\n    end\n  end\nend\n"
    result = visibility_self_case_parse(source, "control-ancestor")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(1)

    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    method = tree.resolve(wrapper.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    statements = tree.resolve(method_body.children.first)
    control = if statements.kind.expressions?
                statements.children.size.should eq(1)
                tree.resolve(statements.children.first)
              else
                statements
              end
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    case_node = tree.resolve(control.children[1])
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    visibility_self_case_source_at(source, case_node.span).should start_with("case value")
    ending = case_node.end_span.not_nil!
    visibility_self_case_source_at(source, ending).should eq("end")
    case_node.span.end_byte.should eq(ending.end_byte)
  end

  it "admits a Case in a private self-method callback body" do
    source = "class C\n  private def self.run(value : Int32) : Int32\n    value.tap do\n      case value\n      when 0 then value\n      else value\n      end\n    end\n  end\nend\n"
    result = visibility_self_case_parse(source, "call-block-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    method = tree.resolve(wrapper.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body_statement = tree.resolve(method_body.children.first)
    body_statement.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(body_statement.children.first)
    call.kind.call?.should be_true
    call.name.should eq("tap")
    callback = tree.resolve(body_statement.children.last)
    callback.kind.block?.should be_true
    callback.children.size.should eq(1)
    statements = tree.resolve(callback.children.first)
    case_node = if statements.kind.expressions?
                  statements.children.size.should eq(1)
                  tree.resolve(statements.children.first)
                else
                  statements
                end
    case_node.kind.case?.should be_true
    visibility_self_case_source_at(source, case_node.span).should start_with("case value")
    ending = case_node.end_span.not_nil!
    visibility_self_case_source_at(source, ending).should eq("end")
    case_node.span.end_byte.should eq(ending.end_byte)
  end

  it "keeps a semicolon-separated second statement after inline then tree-free" do
    source = "class C\n  private def self.run(value : Int32) : Int32\n    case value\n    when 0 then value; value\n    else value\n    end\n  end\nend\n"
    visibility_self_case_assert_tree_free_refusal(source, "semicolon-after-then")
  end

  it "keeps an adjacent second expression after inline then tree-free" do
    source = "class C\n  private def self.run(value : Int32) : Int32\n    case value\n    when 0 then 1 2\n    else 0\n    end\n  end\nend\n"
    visibility_self_case_assert_tree_free_refusal(source, "second-statement-after-then")
  end

  it "keeps a later-line second statement after inline then tree-free" do
    source = "class C\n  private def self.run(value : Int32) : Int32\n    case value\n    when 0 then 1\n      2\n    else 0\n    end\n  end\nend\n"
    visibility_self_case_assert_tree_free_refusal(source, "second-later-line-statement-after-then")
  end

  it "keeps a later-line second statement after inline else tree-free" do
    source = "class C\n  private def self.run(value : Int32) : Int32\n    case value\n    when 0 then 1\n    else 0\n      2\n    end\n  end\nend\n"
    visibility_self_case_assert_tree_free_refusal(source, "second-later-line-statement-after-inline-else")
  end

  it "admits a source-owned generic signature on a private receiver Case method" do
    source = "class C\n  private def self.run(value : Array(Int32)) : Int32\n    case value\n    when 0 then 1\n    else 0\n    end\n  end\nend\n"
    result = visibility_self_case_parse(source, "generic-signature")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    nominal_body = tree.resolve(root.children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.size.should eq(1)
    visibility = tree.resolve(nominal_body.children.first)
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    visibility.children.size.should eq(1)

    method = tree.resolve(visibility.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("run")
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.children.size.should eq(1)
    generic = tree.resolve(parameter.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    visibility_self_case_source_at(source, generic.span).should eq("Array(Int32)")
    generic.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    generic.children.map { |ref| visibility_self_case_source_at(source, tree.resolve(ref).span) }.should eq(["Array", "Int32"])
    generic.children.each_with_index do |ref, index|
      path = tree.resolve(ref)
      path.children.size.should eq(1)
      segment = tree.resolve(path.children.first)
      segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
      segment.name.should eq(index == 0 ? "Array" : "Int32")
    end
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    result_type.children.size.should eq(1)
    result_segment = tree.resolve(result_type.children.first)
    result_segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    result_segment.name.should eq("Int32")
    visibility_self_case_source_at(source, result_type.span).should eq("Int32")
    visibility_self_case_source_at(source, result_segment.span).should eq("Int32")

    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)
    case_node = tree.resolve(method_body.children.first)
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_node.children.size.should eq(3)
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    subject.name.should eq("value")
    case_ending = case_node.end_span.not_nil!
    case_node.span.end_byte.should eq(case_ending.end_byte)
    visibility_self_case_source_at(source, case_ending).should eq("end")

    when_arm = tree.resolve(case_node.children[1])
    when_arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
    when_header, when_body = when_arm.children.map { |ref| tree.resolve(ref) }
    when_header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
    when_body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
    visibility_self_case_source_at(source, when_header.span).should eq("when 0")
    when_body.children.size.should eq(1)
    visibility_self_case_source_at(source, tree.resolve(when_body.children.first).span).should eq("1")
    else_arm = tree.resolve(case_node.children.last)
    else_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
    visibility_self_case_source_at(source, else_arm.name_span.not_nil!).should eq("else")
    else_arm.children.size.should eq(1)
    visibility_self_case_source_at(source, tree.resolve(else_arm.children.first).span).should eq("0")
  end

  it "rejects forged multi-statement bodies behind inline then and else separators" do
    when_source = "when 0 then 1\n  2"
    when_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "visibility-self-case-shape-spec",
        "mem://visibility-self-case/forged-when",
        "root"
      ),
      when_source.to_slice
    )
    when_arena = AdamasV2::ArenaId.create(when_revision, "forged-inline-when")
    condition = visibility_self_case_forged_node(
      when_revision,
      when_arena,
      0_i64,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      5_i64,
      6_i64
    )
    header = visibility_self_case_forged_node(
      when_revision, when_arena, 1_i64, AdamasV2::SyntaxNodeKind::WhenHeader, 0_i64, 6_i64, [condition.ref]
    )
    first_when_statement = visibility_self_case_forged_node(
      when_revision, when_arena, 2_i64, AdamasV2::SyntaxNodeKind::NumberLiteral, 12_i64, 13_i64
    )
    second_when_statement = visibility_self_case_forged_node(
      when_revision, when_arena, 3_i64, AdamasV2::SyntaxNodeKind::NumberLiteral, 16_i64, 17_i64
    )
    forged_when_body = visibility_self_case_forged_node(
      when_revision,
      when_arena,
      4_i64,
      AdamasV2::SyntaxNodeKind::WhenBody,
      12_i64,
      17_i64,
      [first_when_statement.ref, second_when_statement.ref]
    )
    when_nodes = [condition, header, first_when_statement, second_when_statement, forged_when_body]
    AdamasV2.validate_case_arm_shape_for_spec!(
      when_revision, forged_when_body, [first_when_statement, second_when_statement], when_nodes
    )
    forged_when_arm = visibility_self_case_forged_node(
      when_revision,
      when_arena,
      5_i64,
      AdamasV2::SyntaxNodeKind::WhenArm,
      0_i64,
      17_i64,
      [header.ref, forged_when_body.ref]
    )
    when_error = expect_raises(ArgumentError) do
      AdamasV2.validate_case_arm_shape_for_spec!(
        when_revision, forged_when_arm, [header, forged_when_body], when_nodes + [forged_when_arm]
      )
    end
    when_error.message.should eq("WhenArm requires one source-owned WhenHeader and following WhenBody")

    else_source = "else 1\n  2"
    else_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "visibility-self-case-shape-spec",
        "mem://visibility-self-case/forged-else",
        "root"
      ),
      else_source.to_slice
    )
    else_arena = AdamasV2::ArenaId.create(else_revision, "forged-inline-else")
    first_else_statement = visibility_self_case_forged_node(
      else_revision, else_arena, 0_i64, AdamasV2::SyntaxNodeKind::NumberLiteral, 5_i64, 6_i64
    )
    second_else_statement = visibility_self_case_forged_node(
      else_revision, else_arena, 1_i64, AdamasV2::SyntaxNodeKind::NumberLiteral, 9_i64, 10_i64
    )
    forged_else_arm = visibility_self_case_forged_node(
      else_revision,
      else_arena,
      2_i64,
      AdamasV2::SyntaxNodeKind::ElseArm,
      0_i64,
      10_i64,
      [first_else_statement.ref, second_else_statement.ref],
      AdamasV2::SourceSpan.new(else_revision, 0_i64, 4_i64)
    )
    else_error = expect_raises(ArgumentError) do
      AdamasV2.validate_case_arm_shape_for_spec!(
        else_revision, forged_else_arm, [first_else_statement, second_else_statement],
        [first_else_statement, second_else_statement, forged_else_arm]
      )
    end
    else_error.message.should eq("ElseArm requires its exact else token and admitted direct statements")
  end
end
