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

  it "returns Unsupported without publishing a tree for profile-excluded signatures" do
    sources = [
      {"generic-parameter", "class DirectSelfCaseProbe\n  def self.route(values : Array(Int32)) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"generic-nilable-parameter", "class DirectSelfCaseProbe\n  def self.route(values : Array(Int32)?) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"generic-result", "class DirectSelfCaseProbe\n  def self.route : Array(Int32)\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"generic-nilable-result", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Array(Int32)?\n    case value\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"union-parameter", "class DirectSelfCaseProbe\n  def self.route(value : Int32 | String) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"grouped-parameter", "class DirectSelfCaseProbe\n  def self.route(value : (Int32 | String)) : Int32\n    case 1\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"union-result", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32 | String\n    case value\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"grouped-result", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : (Int32 | String)\n    case value\n    when 1\n      1\n    else\n      0\n    end\n  end\nend\n"},
    ]

    sources.each do |label, source|
      direct_self_case_assert_unsupported(source, label)
    end
  end

  it "returns a source-located Unsupported result for receiver-root If and Unless Case entry" do
    sources = [
      {"root-if", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    if value == 1\n      case value\n      when 1\n        1\n      else\n        0\n      end\n    end\n  end\nend\n"},
      {"root-unless", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    unless value == 1\n      case value\n      when 1\n        1\n      else\n        0\n      end\n    end\n  end\nend\n"},
    ]

    sources.each do |label, source|
      issue = direct_self_case_assert_unsupported(source, label)
      direct_self_case_source_at(source, issue.range.as(AdamasV2::SourceSpan)).should eq("case")
    end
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

  it "keeps Case in a receiver method call-block outside the direct-self admission route" do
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

    direct_self_case_assert_unsupported(source, "receiver-call-block-case")
  end

  it "does not let a receiver Case arm's If or Unless grant a nested Case" do
    sources = [
      {"arm-if-nested-case", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    case value\n    when 0\n      if value == 1\n        case value\n        when 2\n          2\n        else\n          0\n        end\n      end\n    else\n      0\n    end\n  end\nend\n"},
      {"arm-unless-nested-case", "class DirectSelfCaseProbe\n  def self.route(value : Int32) : Int32\n    case value\n    when 0\n      unless value == 1\n        case value\n        when 2\n          2\n        else\n          0\n        end\n      end\n    else\n      0\n    end\n  end\nend\n"},
    ]

    sources.each do |label, source|
      issue = direct_self_case_assert_unsupported(source, label)
      direct_self_case_source_at(source, issue.range.as(AdamasV2::SourceSpan)).should eq("case")
    end
  end
end
