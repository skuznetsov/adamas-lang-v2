require "../spec_helper"

private def direct_self_case_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("direct-self-case-spec", "mem://direct-self-case/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def direct_self_case_assert_unsupported(source : String, label : String) : AdamasV2::ParseIssue
  result = direct_self_case_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue
end

private def direct_self_case_source_at(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def direct_self_case_assert_root_control_case(
  source : String,
  label : String,
  expected_kind : AdamasV2::SyntaxNodeKind,
) : Nil
  result = direct_self_case_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!
  tree.nodes.count(&.kind.case?).should eq(1)

  method = tree.nodes.find { |node| node.kind.method_def? && node.name == "route" }.not_nil!
  method.children.size.should eq(3)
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
  control.kind.should eq(expected_kind)
  control.children.size.should eq(3)
  case_node = tree.resolve(control.children[1])
  case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
  direct_self_case_source_at(source, case_node.span).should start_with("case value")
  ending = case_node.end_span.not_nil!
  direct_self_case_source_at(source, ending).should eq("end")
  case_node.span.end_byte.should eq(ending.end_byte)
end

describe "bounded direct-self Case body admission" do
  it "admits direct and nested Case statements in the typed receiver method corridor" do
    source = <<-CRYSTAL
      class DirectSelfCaseProbe
        def self.route(value : Int32) : Int32
          case value
          when 0
            case value
            when 1
              42
            else
              43
            end
          else
            case value
            when 2
              44
            else
              0
            end
          end
        end
      end
      CRYSTAL

    result = direct_self_case_parse(source, "direct-and-nested")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(3)
    tree.nodes.find(&.kind.method_self_receiver?).should_not be_nil
  end

  it "preserves receiver-free Case-under-control behavior" do
    source = <<-CRYSTAL
      class ReceiverFreeCaseProbe
        def route(value : Int32) : Int32
          if value == 0
            case value
            when 0
              41
            else
              0
            end
          end
        end
      end
      CRYSTAL

    result = direct_self_case_parse(source, "receiver-free-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count(&.kind.case?).should eq(1)
  end

  it "preserves the existing direct-self IsAPredicate signature route" do
    source = <<-CRYSTAL
      class DirectSelfCaseIsAProbe
        def self.integer?(receiver : DirectSelfCaseIsAProbe) : Bool
          receiver.is_a?(Int32)
        end
      end
      CRYSTAL

    result = direct_self_case_parse(source, "existing-is-a")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count(&.kind.is_a_predicate?).should eq(1)
  end

  it "admits Nilable Path parameter and result annotations in the bounded Case route" do
    source = <<-CRYSTAL
      class DirectSelfCaseNilableProbe
        def self.route(value : Int32?) : Int32?
          case value
          when 1
            42
          else
            0
          end
        end
      end
      CRYSTAL

    result = direct_self_case_parse(source, "nilable-path-parameter-and-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count(&.kind.case?).should eq(1)
  end

  it "admits the generic-parameter signature route with a source-owned Case" do
    source = "class DirectSelfCaseProbe\n  def self.route(values : Array(Int32)) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"
    result = direct_self_case_parse(source, "generic-parameter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "route" }.not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    direct_self_case_source_at(source, method.span).should contain("Array(Int32)")
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    tree.nodes.count(&.kind.case?).should eq(1)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    direct_self_case_source_at(source, case_node.span).should start_with("case 1")
    direct_self_case_source_at(source, case_node.end_span.not_nil!).should eq("end")
  end

  it "admits recursive type signatures with source-owned receiver Cases" do
    sources = [
      {"generic-nilable-parameter", "class DirectSelfCaseProbe\n  def self.route(values : Array(Int32)?) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "Array(Int32)?", AdamasV2::SyntaxNodeKind::NilableType},
      {"generic-result", "class DirectSelfCaseProbe\n  def self.route : Array(Int32)\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "Array(Int32)", AdamasV2::SyntaxNodeKind::GenericType},
      {"generic-nilable-result", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Array(Int32)?\n    case value\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "Array(Int32)?", AdamasV2::SyntaxNodeKind::NilableType},
      {"union-parameter", "class DirectSelfCaseProbe\n  def self.route(value : Int32 | String) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "Int32 | String", AdamasV2::SyntaxNodeKind::UnionType},
      {"grouped-parameter", "class DirectSelfCaseProbe\n  def self.route(value : (Int32 | String)) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "(Int32 | String)", AdamasV2::SyntaxNodeKind::GroupedType},
      {"union-result", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32 | String\n    case value\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "Int32 | String", AdamasV2::SyntaxNodeKind::UnionType},
      {"grouped-result", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : (Int32 | String)\n    case value\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n", "(Int32 | String)", AdamasV2::SyntaxNodeKind::GroupedType},
    ]

    sources.each do |label, source, type_source, type_kind|
      result = direct_self_case_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.issue.should be_nil
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "route" }.not_nil!
      method.children.size.should eq(3)
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      signature = tree.resolve(method.children[1])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      method_body = tree.resolve(method.children.last)
      method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      method_body.children.size.should eq(1)
      case_node = tree.resolve(method_body.children.first)
      case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
      ending = case_node.end_span.not_nil!
      direct_self_case_source_at(source, ending).should eq("end")
      case_node.span.end_byte.should eq(ending.end_byte)

      type_node = tree.nodes.find do |node|
        node.kind == type_kind && direct_self_case_source_at(source, node.span) == type_source
      end
      type_node.should_not be_nil, label
      type_node.not_nil!.span.start_byte.should eq(source.index(type_source).not_nil!.to_i64)
    end
  end

  it "admits Case beneath a root If in a receiver method" do
    source = "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    if value == 1\n      case value\n      when 1\n        1\n      else\n        0\n      end\n    end\n  end\nend\n"
    direct_self_case_assert_root_control_case(source, "root-if", AdamasV2::SyntaxNodeKind::If)
  end

  it "admits Case beneath a root Unless in a receiver method" do
    source = "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    unless value == 1\n      case value\n      when 1\n        1\n      else\n        0\n      end\n    end\n  end\nend\n"
    direct_self_case_assert_root_control_case(source, "root-unless", AdamasV2::SyntaxNodeKind::Unless)
  end

  it "admits the bounded visibility-wrapped receiver Case route" do
    source = <<-CRYSTAL
      class DirectSelfCaseProbe
        private def self.route(value : Int32) : Int32
          case value
          when 1
            1
          else
            0
          end
        end
      end
      CRYSTAL

    result = direct_self_case_parse(source, "visibility-wrapped-receiver-case")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(1)
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    method = tree.resolve(wrapper.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  end

  it "admits Case as an expression in a receiver method call-block body" do
    source = <<-CRYSTAL
      class DirectSelfCaseProbe
        def self.route(value : Int32) : Int32
          value.tap do
            case value
            when 1
              1
            else
              0
            end
          end
        end
      end
      CRYSTAL

    result = direct_self_case_parse(source, "receiver-call-block-case")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(1)
    block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("tap")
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
    case_node.span.start_byte.should eq(source.index("case value").not_nil!.to_i64)
    case_node.span.end_byte.should eq(case_node.end_span.not_nil!.end_byte)
  end

  it "parses nested Cases in receiver-method Case-arm control bodies" do
    sources = [
      {"arm-if-nested-case", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    case value\n    when 0\n      if value == 1\n        case value\n        when 2\n          2\n        else\n          0\n        end\n      end\n    else\n      0\n    end\n  end\nend\n"},
      {"arm-unless-nested-case", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    case value\n    when 0\n      unless value == 1\n        case value\n        when 2\n          2\n        else\n          0\n        end\n      end\n    else\n      0\n    end\n  end\nend\n"},
    ]

    sources.each do |label, source|
      result = direct_self_case_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      cases = tree.nodes.select(&.kind.case?).sort_by(&.span.start_byte)
      cases.size.should eq(2)
      cases.each do |case_node|
        direct_self_case_source_at(source, case_node.span).should start_with("case value")
        ending = case_node.end_span.not_nil!
        direct_self_case_source_at(source, ending).should eq("end")
      end
    end
  end
end
