require "../spec_helper"

private def begin_rescue_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("begin-rescue-expression-spec", "mem://begin-rescue-expression/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def begin_rescue_expression_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def begin_rescue_expression_tree!(result : AdamasV2::ParseResult) : AdamasV2::SyntaxTree
  issue = result.issue.try do |item|
    "#{item.message} at #{item.range.start_byte}..#{item.range.end_byte}"
  end
  result.status.should eq(AdamasV2::ParseStatus::Complete), issue
  result.tree.should_not be_nil
  result.tree.not_nil!
end

private def begin_rescue_expression_unsupported(source : String, label : String) : AdamasV2::ParseResult
  result = begin_rescue_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.tree.should be_nil
  result
end

describe "bounded Begin/rescue expressions" do
  it "keeps arbitrary binders and flat Path alternatives with Crystal's persistent local binding" do
    source = <<-CRYSTAL
      class BeginRescueBindingProbe
        def run
          probe = Client
          begin
            probe.check
          rescue first: Fault::Primary | Fault::Fallback
            return first
          rescue second: Fault::Secondary
            return first
          rescue third: Fault::Third | Fault::Fourth | Fault::Fifth
            return third
          end
          tail_first = first
          tail_second = second
          tail_third = third
        end
      end
      CRYSTAL

    tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(source, "binders-and-types"))
    begin_node = tree.nodes.find(&.kind.begin_rescue?).not_nil!
    begin_node.children.size.should eq(4)
    begin_node.header_span.try { |span| begin_rescue_expression_slice(source, span) }.should eq("begin")
    ending = begin_node.end_span.not_nil!
    begin_rescue_expression_slice(source, ending).should eq("end")
    begin_node.span.start_byte.should eq(begin_node.header_span.not_nil!.start_byte)
    begin_node.span.end_byte.should eq(ending.end_byte)

    protected_node = tree.resolve(begin_node.children.first)
    protected_node.kind.call?.should be_true
    arms = begin_node.children[1..].map { |ref| tree.resolve(ref) }
    arms.map(&.name).should eq(["first", "second", "third"] of String?)
    arms.map do |arm|
      list = tree.resolve(arm.children.first)
      list.kind.rescue_type_list?.should be_true
      list.children.size
    end.should eq([2, 1, 3])
    arms.map do |arm|
      list = tree.resolve(arm.children.first)
      list.children.map do |type_ref|
        type = tree.resolve(type_ref)
        type.kind.path?.should be_true
        begin_rescue_expression_slice(source, type.span)
      end
    end.should eq([
      ["Fault::Primary", "Fault::Fallback"],
      ["Fault::Secondary"],
      ["Fault::Third", "Fault::Fourth", "Fault::Fifth"],
    ])

    arms.each do |arm|
      binder = arm.name.not_nil!
      begin_rescue_expression_slice(source, arm.name_span.not_nil!).should eq(binder)
      header = arm.header_span.not_nil!
      begin_rescue_expression_slice(source, header)[0, 6].should eq("rescue")
      body = tree.resolve(arm.children[1])
      body.kind.return?.should be_true
      value = tree.resolve(body.children.first)
      value.kind.var?.should be_true
      value.name.should eq(binder) if binder != "second"
    end

    second_return = tree.resolve(arms[1].children[1])
    tree.resolve(second_return.children.first).name.should eq("first")
    {"tail_first" => "first", "tail_second" => "second", "tail_third" => "third"}.each do |target, value_name|
      assignment = tree.nodes.find do |node|
        next false unless node.kind.assign? && node.children.size == 2
        tree.resolve(node.children.first).name == target
      end.not_nil!
      value = tree.resolve(assignment.children[1])
      value.kind.var?.should be_true
      value.name.should eq(value_name)
    end
  end

  it "admits a complete assignment RHS only in a method-owned do callback" do
    source = <<-CRYSTAL
      class BeginRescueCallbackProbe
        def run
          clients = Clients
          clients.each do
            result = begin
              clients.lookup(key: 7)
            rescue first: Domain::Primary | Domain::Fallback
              return first
            rescue second: Domain::Secondary
              return first
            end
            result
          end
        end
      end
      CRYSTAL

    tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(source, "callback-assignment"))
    begin_node = tree.nodes.find(&.kind.begin_rescue?).not_nil!
    parent = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children[1]).ref == begin_node.ref
    end.not_nil!
    tree.resolve(parent.children.first).name.should eq("result")
    protected_node = tree.resolve(begin_node.children.first)
    protected_node.kind.call?.should be_true
    protected_node.name.should eq("lookup")
    protected_node.children.any? { |ref| tree.resolve(ref).kind.named_argument? }.should be_true
  end

  it "admits only the measured postfix Unless(Return) protected form" do
    source = <<-CRYSTAL
      class BeginRescuePostfixReturnProbe
        def run
          ready = false
          begin
            return nil unless ready
          rescue problem: Domain::Primary | Domain::Fallback
            return problem
          end
        end
      end
      CRYSTAL

    tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(source, "protected-unless-return"))
    begin_node = tree.nodes.find(&.kind.begin_rescue?).not_nil!
    protected_node = tree.resolve(begin_node.children.first)
    protected_node.kind.unless?.should be_true
    protected_node.end_span.should be_nil
    return_body = tree.resolve(protected_node.children[1])
    return_body.kind.return?.should be_true
    value = tree.resolve(return_body.children.first)
    value.kind.nil_literal?.should be_true
    arm = tree.resolve(begin_node.children[1])
    tree.resolve(tree.resolve(arm.children[1]).children.first).name.should eq("problem")
  end

  it "preserves the measured Return boundaries used by Begin body continuations" do
    source = <<-CRYSTAL
      class BeginRescueReturnBoundaryProbe
        def run
          ready = true
          begin
            return (nil) unless ready
          rescue empty: Fault::Empty
            return # comment
          rescue wrapped: Fault::Wrapped
            return (wrapped)
          end
        end
      end
      CRYSTAL

    tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(source, "return-boundaries"))
    begin_node = tree.nodes.find(&.kind.begin_rescue?).not_nil!
    protected_node = tree.resolve(begin_node.children.first)
    protected_node.kind.unless?.should be_true
    protected_return = tree.resolve(protected_node.children[1])
    protected_return.kind.return?.should be_true
    protected_value = tree.resolve(protected_return.children.first)
    protected_value.kind.expressions_paren?.should be_true
    tree.resolve(protected_value.children.first).kind.nil_literal?.should be_true

    empty_arm = tree.resolve(begin_node.children[1])
    empty_return = tree.resolve(empty_arm.children[1])
    empty_return.kind.return?.should be_true
    empty_return.children.should be_empty
    begin_rescue_expression_slice(source, empty_return.span).should eq("return")

    wrapped_arm = tree.resolve(begin_node.children[2])
    wrapped_return = tree.resolve(wrapped_arm.children[1])
    wrapped_return.kind.return?.should be_true
    wrapped_value = tree.resolve(wrapped_return.children.first)
    wrapped_value.kind.expressions_paren?.should be_true
    wrapped_var = tree.resolve(wrapped_value.children.first)
    wrapped_var.kind.var?.should be_true
    wrapped_var.name.should eq("wrapped")

    rescue_postfix = <<-CRYSTAL
      class BeginRescueReturnPostfixBoundaryProbe
        def run
          begin
            work
          rescue problem: Fault::Primary
            return # comment
            unless ready
          end
        end
      end
      CRYSTAL
    unsupported = begin_rescue_expression_unsupported(rescue_postfix, "rescue-return-postfix-boundary")
    unsupported.issue.not_nil!.range.start_byte.should eq(rescue_postfix.byte_index("unless").not_nil!.to_i64)

    condition_gap = <<-CRYSTAL
      class BeginRescueUnlessConditionBoundaryProbe
        def run
          ready = true
          begin
            return (nil) unless # comment
              ready
          rescue problem: Fault::Primary
            return problem
          end
        end
      end
      CRYSTAL
    rejected = begin_rescue_expression_parse(condition_gap, "unless-condition-comment-boundary")
    rejected.status.should eq(AdamasV2::ParseStatus::Rejected)
    rejected.tree.should be_nil
    rejected.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
  end

  it "does not treat Begin-like text in strings or comments as syntax" do
    source = <<-CRYSTAL
      class BeginRescueTextProbe
        def run
          # begin rescue hidden: Int32
          "begin rescue hidden: Int32 end"
        end
      end
      CRYSTAL

    tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(source, "text-only"))
    tree.nodes.any?(&.kind.begin_rescue?).should be_false
  end

  it "keeps malformed explicit BeginRescue constructor trees as ArgumentError" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("begin-rescue-constructor-spec", "mem://begin-rescue-constructor", "root"),
      "begin\nend".to_slice
    )
    span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
    arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    protected_node = arena.append(AdamasV2::SyntaxNodeKind::Nop, span.call(6_i64, 6_i64))
    begin_node = arena.append(
      AdamasV2::SyntaxNodeKind::BeginRescue,
      span.call(0_i64, 9_i64),
      children: [protected_node],
      end_span: span.call(6_i64, 9_i64),
      header_span: span.call(0_i64, 5_i64)
    )

    error = expect_raises(ArgumentError) { arena.finish(begin_node) }
    error.message.not_nil!.should contain("BeginRescue requires")
  end

  it "returns tree-free Unsupported for unadmitted owners, headers, bodies, and nested blocks" do
    valid_arm = "rescue item: Fault::Primary\n  return item\n"
    method_prefix = "class RejectedBeginRescueProbe\n  def run\n"
    method_suffix = "  end\nend\n"
    cases = {
      "top-level"                          => "begin\n  work\n  #{valid_arm}end\n",
      "assignment-outside-callback"        => method_prefix + "    value = begin\n      work\n      #{valid_arm}    end\n" + method_suffix,
      "receiver-free-callback"             => method_prefix + "    transact do\n      value = begin\n        work\n        #{valid_arm}      end\n      value\n    end\n" + method_suffix,
      "bare-rescue"                        => method_prefix + "    begin\n      work\n    rescue\n      return 1\n    end\n" + method_suffix,
      "untyped-rescue"                     => method_prefix + "    begin\n      work\n    rescue item\n      return item\n    end\n" + method_suffix,
      "missing-rescue"                     => method_prefix + "    begin\n      work\n    end\n" + method_suffix,
      "nested-begin"                       => method_prefix + "    begin\n      begin\n        work\n      end\n      #{valid_arm}    end\n" + method_suffix,
      "else-arm"                           => method_prefix + "    begin\n      work\n      #{valid_arm}    else\n      return 1\n    end\n" + method_suffix,
      "ensure-arm"                         => method_prefix + "    begin\n      work\n      #{valid_arm}    ensure\n      return 1\n    end\n" + method_suffix,
      "multiple-body-statements"           => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary\n      return item\n      item\n    end\n" + method_suffix,
      "non-path-rescue-type"               => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary | nil\n      return item\n    end\n" + method_suffix,
      "postfix-rescue-return"              => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary\n      return item if ready\n    end\n" + method_suffix,
      "ordinary-postfix-protected-control" => method_prefix + "    begin\n      work unless ready\n      #{valid_arm}    end\n" + method_suffix,
      "protected-call-block"               => method_prefix + "    begin\n      work do\n        1\n      end\n      #{valid_arm}    end\n" + method_suffix,
    }

    cases.each do |label, source|
      begin_rescue_expression_unsupported(source, label)
    end
  end
end
