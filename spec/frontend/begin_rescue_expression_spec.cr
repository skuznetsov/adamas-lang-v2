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

private def begin_rescue_expression_tree!(
  result : AdamasV2::ParseResult,
  label : String? = nil,
) : AdamasV2::SyntaxTree
  issue = result.issue.try do |item|
    "#{item.message} at #{item.range.start_byte}..#{item.range.end_byte}"
  end
  diagnostic = label ? "#{label}: #{issue}" : issue
  result.status.should eq(AdamasV2::ParseStatus::Complete), diagnostic
  result.tree.should_not be_nil
  result.tree.not_nil!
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
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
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
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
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
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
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
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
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
    malformed = begin_rescue_expression_parse(rescue_postfix, "rescue-return-postfix-boundary")
    malformed.status.should eq(AdamasV2::ParseStatus::Rejected)
    malformed.tree.should be_nil
    malformed.root.should be_nil
    malformed.issue.should_not be_nil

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
    # Crystal goes on to the next line here; this parser does not yet.
    refused = begin_rescue_expression_parse(condition_gap, "unless-condition-comment-boundary")
    refused.status.should eq(AdamasV2::ParseStatus::Unsupported)
    refused.tree.should be_nil
    refused.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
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
    tree.nodes.any? { |node| node.kind.to_s == "ExceptionHandler" }.should be_false
  end

  it "keeps malformed explicit ExceptionHandler constructor trees as ArgumentError" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("begin-rescue-constructor-spec", "mem://begin-rescue-constructor", "root"),
      "begin\nend".to_slice
    )
    span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
    arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    protected_node = arena.append(AdamasV2::SyntaxNodeKind::Nop, span.call(6_i64, 6_i64))
    begin_node = arena.append(
      AdamasV2::SyntaxNodeKind::ExceptionHandler,
      span.call(0_i64, 9_i64),
      children: [protected_node],
      end_span: span.call(6_i64, 9_i64),
      header_span: span.call(0_i64, 5_i64)
    )

    error = expect_raises(ArgumentError) { arena.finish(begin_node) }
    error.message.not_nil!.should contain("ExceptionHandler requires")
  end

  it "admits common rescue clauses and supported control bodies" do
    method_prefix = "class SharedBeginRescueProbe\n  def run\n"
    method_suffix = "  end\nend\n"
    cases = {
      "bare-rescue"                        => method_prefix + "    begin\n      work\n    rescue\n      return 1\n    end\n" + method_suffix,
      "binder-only-rescue"                 => method_prefix + "    begin\n      work\n    rescue item\n      return item\n    end\n" + method_suffix,
      "else-arm"                           => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary\n      return item\n    else\n      return 1\n    end\n" + method_suffix,
      "ensure-arm"                         => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary\n      return item\n    ensure\n      cleanup\n    end\n" + method_suffix,
      "multiple-body-statements"           => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary\n      first = item\n      second = item\n    end\n" + method_suffix,
      "postfix-rescue-return"              => method_prefix + "    begin\n      work\n    rescue item: Fault::Primary\n      return item if ready\n    end\n" + method_suffix,
      "ordinary-postfix-protected-control" => method_prefix + "    begin\n      work unless ready\n    rescue item: Fault::Primary\n      return item\n    end\n" + method_suffix,
    }

    cases.each do |label, source|
      tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(source, label), label)
      handlers = tree.nodes.select { |node| node.kind.to_s == "ExceptionHandler" }
      handlers.size.should eq(1), label
      handler = handlers.first
      rescue_arms = handler.children[1..].map { |ref| tree.resolve(ref) }.select(&.kind.rescue_arm?)
      rescue_arms.size.should eq(1), label
      arm = rescue_arms.first

      case label
      when "bare-rescue"
        arm.name.should be_nil
        arm.children.size.should eq(1)
      when "binder-only-rescue"
        arm.name.should eq("item")
        arm.children.size.should eq(1)
      when "else-arm"
        tree.resolve(handler.children.last).kind.to_s.should eq("ExceptionElseArm")
      when "ensure-arm"
        tree.resolve(handler.children.last).kind.to_s.should eq("ExceptionEnsureArm")
      when "multiple-body-statements"
        body = tree.resolve(arm.children.last)
        body.kind.expressions?.should be_true
        body.children.size.should eq(2)
      when "ordinary-postfix-protected-control"
        tree.resolve(handler.children.first).kind.unless?.should be_true
      end
    end
  end

  it "admits source-owned Begin expressions at root, method, callback, and nested positions" do
    root_source = "begin\n  1\nrescue\n  2\nend\n"
    root_tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(root_source, "root-begin-rescue"))
    root_handler = root_tree.nodes[root_tree.root.index.to_i32]
    root_handler.kind.exception_handler?.should be_true
    root_handler.span.start_byte.should eq(0)
    root_handler.span.end_byte.should eq(root_source.bytesize.to_i64 - 1)
    begin_rescue_expression_slice(root_source, root_handler.header_span.not_nil!).should eq("begin")
    begin_rescue_expression_slice(root_source, root_handler.end_span.not_nil!).should eq("end")

    method_source = <<-CRYSTAL
      class BeginRescueExpressionOwnerProbe
        def run
          value = begin
            work
          rescue item: Fault::Primary
            item
          end
          value
        end
      end
      CRYSTAL
    method_result = begin_rescue_expression_parse(method_source, "method-assignment-begin")
    method_tree = begin_rescue_expression_tree!(method_result, "method-assignment-begin")
    assignment = method_tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && method_tree.resolve(node.children.last).kind.exception_handler?
    end.not_nil!
    method_body = method_tree.nodes.find(&.kind.method_body?).not_nil!
    method_statements = method_body.children.map { |reference| method_tree.resolve(reference) }.flat_map do |node|
      if node.kind.expressions?
        node.children.map { |reference| method_tree.resolve(reference) }
      else
        [node]
      end
    end
    method_statements.map(&.kind.to_s).should eq(["Assign", "Var"])
    method_statements.first.ref.should eq(assignment.ref)
    method_statements.last.name.should eq("value")
    method_tree.resolve(assignment.children.first).name.should eq("value")
    method_handler = method_tree.resolve(assignment.children.last)
    begin_rescue_expression_slice(method_source, method_handler.header_span.not_nil!).should eq("begin")
    begin_rescue_expression_slice(method_source, method_handler.end_span.not_nil!).should eq("end")
    arm = method_tree.resolve(method_handler.children.last)
    arm.name.should eq("item")
    begin_rescue_expression_slice(method_source, arm.name_span.not_nil!).should eq("item")
    method_tree.resolve(arm.children.last).name.should eq("item")

    callback_source = <<-CRYSTAL
      class BeginRescueCallbackOwnerProbe
        def run
          transact do
            value = begin
              work
            rescue error: Fault
              error
            end
            value
          end
        end
      end
      CRYSTAL
    callback_result = begin_rescue_expression_parse(callback_source, "callback-assignment-begin")
    callback_tree = begin_rescue_expression_tree!(callback_result, "callback-assignment-begin")
    callback_handler = callback_tree.nodes.find(&.kind.exception_handler?).not_nil!
    callback_assignment = callback_tree.nodes.find do |node|
      node.kind.assign? && node.children.last? == callback_handler.ref
    end.not_nil!
    block = callback_tree.nodes.find(&.kind.block?).not_nil!
    block.children.should contain(callback_assignment.ref)
    begin_rescue_expression_slice(callback_source, callback_handler.header_span.not_nil!).should eq("begin")
    begin_rescue_expression_slice(callback_source, callback_handler.end_span.not_nil!).should eq("end")

    nested_source = <<-CRYSTAL
      def run
        begin
          begin
            work
          end
        rescue outer: Fault
          outer
        end
      end
      CRYSTAL
    nested_tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(nested_source, "nested-plain-begin"))
    outer_handler = nested_tree.nodes.find(&.kind.exception_handler?).not_nil!
    inner_begin = nested_tree.resolve(outer_handler.children.first)
    inner_begin.kind.begin_expression?.should be_true
    inner_begin.children.size.should eq(1)
    begin_rescue_expression_slice(nested_source, inner_begin.header_span.not_nil!).should eq("begin")
    begin_rescue_expression_slice(nested_source, inner_begin.end_span.not_nil!).should eq("end")
    begin_rescue_expression_slice(nested_source, outer_handler.header_span.not_nil!).should eq("begin")
    begin_rescue_expression_slice(nested_source, outer_handler.end_span.not_nil!).should eq("end")

    empty_source = "begin\nend\n"
    empty_tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(empty_source, "root-empty-begin"))
    empty_begin = empty_tree.nodes[empty_tree.root.index.to_i32]
    empty_begin.kind.begin_expression?.should be_true
    empty_begin.children.size.should eq(1)
    empty_body = empty_tree.resolve(empty_begin.children.first)
    empty_body.kind.nop?.should be_true
    empty_body.span.start_byte.should eq(empty_body.span.end_byte)
    begin_rescue_expression_slice(empty_source, empty_begin.header_span.not_nil!).should eq("begin")
    begin_rescue_expression_slice(empty_source, empty_begin.end_span.not_nil!).should eq("end")

    multiple_source = <<-CRYSTAL
      def run
        begin
          first
          second
        end
      end
      CRYSTAL
    multiple_tree = begin_rescue_expression_tree!(begin_rescue_expression_parse(multiple_source, "method-multiple-begin"))
    multiple_method_body = multiple_tree.nodes.find(&.kind.method_body?).not_nil!
    multiple_begin = multiple_tree.resolve(multiple_method_body.children.first)
    multiple_begin.kind.begin_expression?.should be_true
    multiple_begin.children.size.should eq(1)
    multiple_body = multiple_tree.resolve(multiple_begin.children.first)
    multiple_body.kind.expressions?.should be_true
    multiple_body.children.size.should eq(2)
    multiple_tree.resolve(multiple_body.children[0]).name.should eq("first")
    multiple_tree.resolve(multiple_body.children[1]).name.should eq("second")
  end

  it "rejects malformed clause order without publishing a partial Begin tree" do
    source = "def run\n  begin\n    work\n  else\n    2\n  end\nend\n"
    result = begin_rescue_expression_parse(source, "else-without-rescue")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
  end

  it "admits a protected call block with a typed rescue and source-owned delimiters" do
    valid_arm = "rescue item: Fault::Primary\n  return item\n"
    method_prefix = "class RejectedBeginRescueProbe\n  def run\n"
    method_suffix = "  end\nend\n"
    source = method_prefix + "    begin\n      work do\n        1\n      end\n      #{valid_arm}    end\n" + method_suffix
    result = begin_rescue_expression_parse(source, "protected-call-block")
    tree = begin_rescue_expression_tree!(result, "protected-call-block")
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["CallWithBlock", "RescueArm"])

    method = tree.nodes.find { |node| node.kind.to_s == "MethodDef" && node.name == "run" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.children.should eq([handler.ref])
    method_body.span.start_byte.should eq(handler.span.start_byte)
    method_body.span.end_byte.should eq(handler.span.end_byte)

    header = handler.header_span.not_nil!
    ending = handler.end_span.not_nil!
    begin_rescue_expression_slice(source, header).should eq("begin")
    begin_rescue_expression_slice(source, ending).should eq("end")
    header.start_byte.should eq(source.byte_index("begin").not_nil!.to_i64)
    ending.start_byte.should eq(
      source.byte_index("  return item\n    end").not_nil!.to_i64 + "  return item\n    ".bytesize.to_i64
    )
    handler.span.start_byte.should eq(header.start_byte)
    handler.span.end_byte.should eq(ending.end_byte)
    method_end = method.end_span.not_nil!
    begin_rescue_expression_slice(source, method_end).should eq("end")
    method_end.start_byte.should eq(source.byte_index("  end\nend").not_nil!.to_i64 + "  ".bytesize.to_i64)
    handler.span.end_byte.should be < method_end.start_byte

    protected_call = tree.resolve(handler.children.first)
    protected_call.kind.call_with_block?.should be_true
    protected_call.children.size.should eq(2)
    call = tree.resolve(protected_call.children.first)
    call.kind.call?.should be_true
    call.name.should eq("work")
    block = tree.resolve(protected_call.children.last)
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    number = tree.resolve(block.children.first)
    number.kind.number_literal?.should be_true
    begin_rescue_expression_slice(source, number.span).should eq("1")

    arm = tree.resolve(handler.children.last)
    arm.name.should eq("item")
    begin_rescue_expression_slice(source, arm.name_span.not_nil!).should eq("item")
    arm.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["RescueTypeList", "Return"])
    types = tree.resolve(arm.children.first)
    type = tree.resolve(types.children.first)
    type.kind.path?.should be_true
    begin_rescue_expression_slice(source, type.span).should eq("Fault::Primary")
    body = tree.resolve(arm.children.last)
    body.kind.return?.should be_true
    value = tree.resolve(body.children.first)
    value.kind.var?.should be_true
    value.name.should eq("item")
  end

  it "rejects lowercase nil in a rescue type union as syntax without a tree" do
    source = <<-CR
      class RejectedBeginRescueProbe
        def run
          begin
            work
          rescue item: Fault::Primary | nil
            return item
          end
        end
      end
      CR
    result = begin_rescue_expression_parse(source, "lowercase-nil-rescue-union")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.should_not be_nil
  end

  it "accepts begin blocks with handlers as operands outside a proc literal" do
    [
      "f(*begin\n1\nrescue\n2\nend)",
      "f(begin\n1\nrescue x : A\nx\nend)",
      "!begin\n1\nensure\n2\nend",
      "a[begin\n1\nrescue\n2\nend]",
      "begin\n1\nrescue\n2\nend.b(k: 1)",
    ].each do |source|
      result = begin_rescue_expression_parse(source, "handler-operand")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      result.tree.not_nil!.nodes.count(&.kind.exception_handler?).should eq(1), source
    end
  end
end
