require "../spec_helper"

private def case_when_while_body_parse(label : String, source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-while-body-spec", "mem://case-while-body/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_when_while_body_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def case_when_while_assert_nominal_name_path(
  tree : AdamasV2::SyntaxTree,
  owner : AdamasV2::SyntaxNode,
  source : String,
  expected_names : Array(String),
) : Nil
  owner.children.should_not be_empty
  path = tree.resolve(owner.children.first)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.path_is_absolute.should be_false
  path.children.size.should eq(expected_names.size)
  path.span.validate_for!(tree.revision)

  names = [] of String
  path.children.each_with_index do |segment_ref, index|
    segment = tree.resolve(segment_ref)
    segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    segment.name.should_not be_nil
    name = segment.name.not_nil!
    names << name
    segment.span.validate_for!(tree.revision)
    case_when_while_body_text(source, segment.span).should eq(expected_names[index])
  end
  names.should eq(expected_names)
  case_when_while_body_text(source, path.span).should eq(expected_names.join("::"))
end

private def case_when_while_body_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, node.span, node.name, node.value, children, node.call_form,
    node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, node.end_span, node.integer_literal, node.block_parameters,
    node.header_span
  )
end

describe "Case in an ordinary method While body" do
  it "admits a direct Case under the While body of a private nominal method" do
    source = "module CaseWhileBodyProbe\n  private class Scanner\n    private def scan\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("direct-private-method", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    loop_node.children.size.should eq(2)
    condition = tree.resolve(loop_node.children[0])
    condition.kind.bool_literal?.should be_true
    body = tree.resolve(loop_node.children[1])
    body.kind.case?.should be_true
    case_when_while_body_text(source, body.span).should start_with("case")
    body.end_span.should_not be_nil
    case_when_while_body_text(source, body.end_span.not_nil!).should eq("end")
    tree.nodes.count(&.kind.break?).should eq(1)
  end

  it "admits Case in a generic control nested in a While body" do
    source = "module CaseWhileNestedControlProbe\n  private class Scanner\n    private def scan\n      while true\n        if true\n          case 1\n          when 1\n            break\n          end\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("nested-if-body", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    control = tree.resolve(loop_node.children[1])
    control.kind.if?.should be_true
    nested_case = tree.resolve(control.children[1])
    nested_case.kind.case?.should be_true
    case_when_while_body_text(source, nested_case.span).should start_with("case 1")
  end

  it "composes a While-body Case grant with a nested Case-arm grant" do
    source = "module CaseWhileNestedArmProbe\n  def scan\n    while true\n      case 1\n      when 1\n        if true\n          case 1\n          when 1\n            break\n          end\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("nested-case-arm", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(2)
    while_node = tree.nodes.find(&.kind.while?).not_nil!
    outer_case = tree.resolve(while_node.children[1])
    outer_case.kind.case?.should be_true
    inner_case = tree.nodes.find { |node| node.kind.case? && node.ref != outer_case.ref }.not_nil!
    case_when_while_body_text(source, inner_case.span).should start_with("case 1")
    tree.nodes.count(&.kind.break?).should eq(1)
  end

  it "rejects a source-order-invalid If grafted into a While body" do
    source = "module CaseWhileForgedIfOwnerProbe\n  def scan\n    if true\n      case 1\n      when 1\n        1\n      end\n    end\n    while true\n      1\n    end\n  end\nend\n"
    result = case_when_while_body_parse("forged-if-owner", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes.dup

    while_index = nodes.index(&.kind.while?).not_nil!
    while_node = nodes[while_index]
    if_index = nodes.index(&.kind.if?).not_nil!
    if_node = nodes[if_index]
    nodes[while_index] = case_when_while_body_copy_node(
      while_node,
      [while_node.children[0], if_node.ref]
    )

    method_body = nodes.find(&.kind.method_body?).not_nil!
    body_index = method_body.children.first.index.to_i32
    body = nodes[body_index]
    nodes[body_index] = case_when_while_body_copy_node(
      body,
      body.children.reject { |child| child == if_node.ref }
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
    message = error.message
    message.should_not be_nil
    message.not_nil!.should_not be_empty
  end

  it "admits Case under a While nested in an outer If body" do
    source = "module CaseWhileIfNestingProbe\n  def scan\n    if true\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("if-while-case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer_if = tree.nodes.find(&.kind.if?).not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    outer_if.children[1].should eq(loop_node.ref)
    case_node = tree.resolve(loop_node.children[1])
    case_node.kind.case?.should be_true
    case_when_while_body_text(source, case_node.span).should start_with("case 1")
  end

  it "admits Case under a nested While body" do
    source = "module CaseWhileNestedLoopProbe\n  def scan\n    while true\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("nested-while-case", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loops = tree.nodes.select(&.kind.while?).sort_by(&.span.start_byte)
    loops.size.should eq(2)
    outer_loop = loops.first
    nested_loop = tree.resolve(outer_loop.children[1])
    nested_loop.kind.while?.should be_true
    case_node = tree.resolve(nested_loop.children[1])
    case_node.kind.case?.should be_true
    case_when_while_body_text(source, outer_loop.span).should start_with("while true")
    case_when_while_body_text(source, case_node.span).should start_with("case 1")
  end

  it "preserves direct Break and Next while admitting Case in a multi-statement While body" do
    source = "module CaseWhileMultipleProbe\n  private class Scanner\n    private def scan\n      while true\n        counter = 1\n        break\n        next\n        case counter\n        when 1\n          break\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("multi-statement-body", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    body = tree.resolve(loop_node.children[1])
    body.kind.expressions?.should be_true
    body_children = body.children.map { |child| tree.resolve(child) }
    body_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
      AdamasV2::SyntaxNodeKind::Case,
    ])
    tree.nodes.count(&.kind.break?).should eq(2)
    tree.nodes.count(&.kind.next?).should eq(1)
  end

  it "accepts a semicolon separator between the direct Case and While closers" do
    source = "module CaseWhileSemicolonProbe\n  private class Scanner\n    private def scan\n      while true\n        case 1\n        when 1\n          break\n        end; end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("semicolon-separator", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    body = tree.resolve(loop_node.children[1])
    body.kind.case?.should be_true
    body.end_span.should_not be_nil
    case_when_while_body_text(source, body.end_span.not_nil!).should eq("end")
  end

  it "admits a direct While between sibling statements in a ModuleDef method body" do
    source = "module CaseWhileModuleSiblingsProbe\n  def scan\n    before = 1\n    while true\n      case 1\n      when 1\n        break\n      end\n    end\n    after = 2\n  end\nend\n"
    result = case_when_while_body_parse("module-method-siblings", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    method_statements = tree.resolve(method_body.children.first)
    method_statements.kind.expressions?.should be_true
    children = method_statements.children.map { |child| tree.resolve(child) }
    children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::While,
      AdamasV2::SyntaxNodeKind::Assign,
    ])
    tree.resolve(children[1].children[1]).kind.case?.should be_true
  end

  it "keeps an admitted GenericApplication sibling before a direct While" do
    source = "module CaseWhileGenericSiblingProbe\n  def scan\n    Set(Int64)\n    while true\n      case 1\n      when 1\n        break\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("generic-method-sibling", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    method_statements = tree.resolve(method_body.children.first)
    method_statements.kind.expressions?.should be_true
    children = method_statements.children.map { |child| tree.resolve(child) }
    children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::GenericApplication,
      AdamasV2::SyntaxNodeKind::While,
    ])
    case_when_while_body_text(source, children.first.span).should eq("Set(Int64)")
    tree.resolve(children.last.children[1]).kind.case?.should be_true
  end

  it "keeps an admitted TupleLiteral sibling before a direct Case in a While body" do
    source = "module CaseWhileTupleSiblingProbe\n  def scan\n    while true\n      {1, 2}\n      case 1\n      when 1\n        break\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("tuple-while-sibling", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    body = tree.resolve(loop_node.children[1])
    body.kind.expressions?.should be_true
    children = body.children.map { |child| tree.resolve(child) }
    children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::TupleLiteral,
      AdamasV2::SyntaxNodeKind::Case,
    ])
    case_when_while_body_text(source, children.first.span).should eq("{1, 2}")
    case_when_while_body_text(source, children.last.span).should start_with("case")
    body.children.last.should eq(children.last.ref)
  end

  it "preserves existing semicolon separators around a direct While method statement" do
    source = "module CaseWhileMethodSemicolonProbe\n  def scan\n    before = 1; while true\n      case 1\n      when 1\n        break\n      end\n    end; after = 2\n  end\nend\n"
    result = case_when_while_body_parse("method-sibling-semicolons", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    method_statements = tree.resolve(method_body.children.first)
    method_statements.kind.expressions?.should be_true
    children = method_statements.children.map { |child| tree.resolve(child) }
    children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::While,
      AdamasV2::SyntaxNodeKind::Assign,
    ])
    tree.resolve(children[1].children[1]).kind.case?.should be_true
  end

  it "admits a While-owned Case in a receiver-qualified method without a result restriction" do
    source = "module CaseWhileReceiverProbe\n  private class Scanner\n    private def self.scan\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("receiver-method", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    module_owner = tree.nodes.find(&.kind.module_def?).not_nil!
    module_owner.children.size.should eq(2)
    case_when_while_assert_nominal_name_path(tree, module_owner, source, ["CaseWhileReceiverProbe"])
    module_body = tree.resolve(module_owner.children.last)
    module_body.kind.nominal_body?.should be_true
    class_wrapper = module_body.children.map { |ref| tree.resolve(ref) }.find do |node|
      node.kind.visibility_modifier? && node.visibility == AdamasV2::DeclarationVisibility::Private &&
        node.children.size == 1 && tree.resolve(node.children.first).kind.class_def?
    end.not_nil!
    class_owner = tree.resolve(class_wrapper.children.first)
    class_wrapper.children.should eq([class_owner.ref])
    class_owner.children.size.should eq(2)
    case_when_while_assert_nominal_name_path(tree, class_owner, source, ["Scanner"])
    class_body = tree.resolve(class_owner.children.last)
    class_body.kind.nominal_body?.should be_true
    case_when_while_body_text(source, class_wrapper.span).should eq(
      "private class Scanner\n    private def self.scan\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end\n  end"
    )

    method_wrapper = class_body.children.map { |ref| tree.resolve(ref) }.find do |node|
      node.kind.visibility_modifier? && node.visibility == AdamasV2::DeclarationVisibility::Private &&
        node.children.size == 1 && tree.resolve(node.children.first).kind.method_def?
    end.not_nil!
    method = tree.resolve(method_wrapper.children.first)
    method_wrapper.children.should eq([method.ref])
    method.name.should eq("scan")
    method.visibility.should be_nil
    method.children.size.should eq(3)
    method_receiver = tree.resolve(method.children[0])
    method_receiver.kind.method_self_receiver?.should be_true
    case_when_while_body_text(source, method_receiver.span).should eq("self")
    signature = tree.resolve(method.children[1])
    signature.kind.method_signature?.should be_true
    signature.children.should be_empty
    method_body = tree.resolve(method.children[2])
    method_body.kind.method_body?.should be_true
    method_body.children.size.should eq(1)

    loop_node = tree.resolve(method_body.children.first)
    loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    loop_node.children.size.should eq(2)
    condition = tree.resolve(loop_node.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    condition.value.should eq("true")
    case_node = tree.resolve(loop_node.children[1])
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_node.children.size.should eq(2)
    subject = tree.resolve(case_node.children[0])
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    subject.value.should eq("1")
    when_arm = tree.resolve(case_node.children[1])
    when_arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
    when_arm.children.size.should eq(2)
    when_header = tree.resolve(when_arm.children[0])
    when_header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
    when_header.children.size.should eq(1)
    when_condition = tree.resolve(when_header.children.first)
    when_condition.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    when_condition.value.should eq("1")
    when_body = tree.resolve(when_arm.children[1])
    when_body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
    when_body.children.size.should eq(1)
    break_node = tree.resolve(when_body.children.first)
    break_node.kind.should eq(AdamasV2::SyntaxNodeKind::Break)

    case_when_while_body_text(source, method_wrapper.span).should eq(
      "private def self.scan\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end"
    )
    case_when_while_body_text(source, loop_node.span).should eq(
      "while true\n        case 1\n        when 1\n          break\n        end\n      end"
    )
    case_when_while_body_text(source, case_node.span).should eq("case 1\n        when 1\n          break\n        end")
    case_node.end_span.should_not be_nil
    case_when_while_body_text(source, case_node.end_span.not_nil!).should eq("end")
    case_when_while_body_text(source, when_arm.span).should eq("when 1\n          break")
    case_when_while_body_text(source, when_header.span).should eq("when 1")
    case_when_while_body_text(source, when_body.span).should eq("break")
    case_when_while_body_text(source, break_node.span).should eq("break")
  end

  it "admits a callback While with structured Case and Break ownership" do
    source = "module CaseWhileCallbackProbe\n  private class Scanner\n    private def scan\n      invoke do\n        while true\n          case 1\n          when 1\n            break\n          end\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("callback-owner", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.while?).should eq(1)
    tree.nodes.count(&.kind.case?).should eq(1)
    tree.nodes.count(&.kind.break?).should eq(1)
    call_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(call_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    loop_node = tree.resolve(block.children.first)
    loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    loop_body = tree.resolve(loop_node.children.last)
    loop_body.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    loop_body.end_span.should_not be_nil
    case_when_while_body_text(source, loop_body.end_span.not_nil!).should eq("end")
    (loop_node.span.start_byte >= block.span.start_byte).should be_true
    (loop_node.span.end_byte <= block.span.end_byte).should be_true
    loop_end_start = loop_node.span.end_byte - "end".bytesize.to_i64
    loop_end = AdamasV2::SourceSpan.new(result.revision, loop_end_start, loop_node.span.end_byte)
    case_when_while_body_text(source, loop_end).should eq("end")
    case_when_while_body_text(source, block.end_span.not_nil!).should eq("end")
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "rejects a Case grafted into the While condition slot" do
    source = "module CaseWhileConditionGraftProbe\n  private class Scanner\n    private def scan\n      while true\n        case 1\n        when 1\n          break\n        end\n      end\n    end\n  end\nend\n"
    result = case_when_while_body_parse("condition-slot-graft", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = tree.nodes.dup
    loop_index = nodes.index(&.kind.while?).not_nil!
    loop_node = nodes[loop_index]
    swapped = [loop_node.children[1], loop_node.children[0]]
    nodes[loop_index] = case_when_while_body_copy_node(loop_node, swapped)
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
    message = error.message
    message.should_not be_nil
    message.not_nil!.should_not be_empty
  end
end
