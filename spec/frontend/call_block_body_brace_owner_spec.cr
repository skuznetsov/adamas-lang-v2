require "../spec_helper"

private def call_block_body_brace_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("call-block-body-brace-spec", "mem://call-block-body-brace/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def call_block_body_brace_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def call_block_body_brace_probe(
  body : String,
  outer_call : String = "@receiver.work()",
  method_header : String = "def run",
) : String
  indented_body = body.split("\n").map { |line| "      #{line}" }.join("\n")
  "class BraceCallBlockProbe\n  #{method_header}\n    #{outer_call} do\n#{indented_body}\n    end\n  end\nend\n"
end

private def call_block_body_brace_refusal(
  source : String,
  label : String,
  expected_issue_source : String? = nil,
) : AdamasV2::ParseResult
  result = call_block_body_brace_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  if expected_issue_source
    issue = result.issue.not_nil!
    span = issue.range.as(AdamasV2::SourceSpan)
    call_block_body_brace_text(result.revision, span).should eq(expected_issue_source)
  end
  result
end

private class ForgedBraceCallBlockBuilder
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-brace-call-block", "mem://forged-brace-call-block", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "forged-brace-call-block")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(text : String, occurrence : Int32 = 0) : AdamasV2::SourceSpan
    start = -1
    cursor = 0
    occurrence.times do
      cursor = @source.index(text, cursor).not_nil! + text.bytesize
    end
    start = @source.index(text, cursor).not_nil!.to_i64
    AdamasV2::SourceSpan.new(@revision, start, start + text.bytesize.to_i64)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
    block_parameters : Array(AdamasV2::BlockParameterMetadata) = [] of AdamasV2::BlockParameterMetadata,
    header_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, nil, children, call_form, name_span,
      false, false, false, nil, end_span, nil, block_parameters, header_span
    )
    ref
  end

  def nodes : Array(AdamasV2::SyntaxNode)
    @nodes.dup
  end
end

private def forged_brace_call_block_tree(
  source : String,
  assignment_under_consume : Bool,
  method_owner : Bool = true,
  direct_assignment : Bool = false,
  nominal_owner : Bool = true,
) : AdamasV2::SyntaxTree
  builder = ForgedBraceCallBlockBuilder.new(source)
  receiver = builder.append(AdamasV2::SyntaxNodeKind::Var, builder.span("receiver"), name: "receiver")
  nil_argument = builder.append(AdamasV2::SyntaxNodeKind::NilLiteral, builder.span("nil"))
  mark_name = builder.span("mark")
  mark_call_span = builder.span("mark(nil)")
  mark = builder.append(
    AdamasV2::SyntaxNodeKind::Call, mark_call_span, [nil_argument],
    name: "mark", call_form: AdamasV2::CallForm::ParenthesizedDirect, name_span: mark_name
  )
  predicate_name = builder.span("predicate")
  predicate_call_span = builder.span("predicate()")
  predicate = builder.append(
    AdamasV2::SyntaxNodeKind::Call, predicate_call_span,
    name: "predicate", call_form: AdamasV2::CallForm::ParenthesizedDirect, name_span: predicate_name
  )
  brace = builder.span("{ |token| predicate() }")
  brace_close = AdamasV2::SourceSpan.new(builder.revision, brace.end_byte - 1, brace.end_byte)
  header = builder.span("|token|")
  parameter = AdamasV2::BlockParameterMetadata.new("token", builder.span("token"))
  brace_block = builder.append(
    AdamasV2::SyntaxNodeKind::Block, brace, [predicate], end_span: brace_close,
    block_parameters: [parameter], header_span: header
  )
  inner_wrapper_span = AdamasV2::SourceSpan.new(builder.revision, mark_call_span.start_byte, brace.end_byte)
  inner_wrapper = builder.append(
    AdamasV2::SyntaxNodeKind::CallWithBlock, inner_wrapper_span, [mark, brace_block]
  )

  inner_statement = if assignment_under_consume
                      "consume(closing = mark(nil) { |token| predicate() })"
                    elsif direct_assignment
                      "closing = mark(nil) { |token| predicate() }"
                    else
                      "consume(mark(nil) { |token| predicate() })"
                    end
  statement_node = if assignment_under_consume || direct_assignment
                     target = builder.append(AdamasV2::SyntaxNodeKind::Var, builder.span("closing"), name: "closing")
                     assignment = builder.append(
                       AdamasV2::SyntaxNodeKind::Assign,
                       builder.span("closing = mark(nil) { |token| predicate() }"),
                       [target, inner_wrapper]
                     )
                     if assignment_under_consume
                       builder.append(
                         AdamasV2::SyntaxNodeKind::Call, builder.span(inner_statement), [assignment],
                         name: "consume", call_form: AdamasV2::CallForm::ParenthesizedDirect,
                         name_span: builder.span("consume")
                       )
                     else
                       assignment
                     end
                   else
                     consume = builder.append(
                       AdamasV2::SyntaxNodeKind::Call, builder.span(inner_statement), [inner_wrapper],
                       name: "consume", call_form: AdamasV2::CallForm::ParenthesizedDirect,
                       name_span: builder.span("consume")
                     )
                     consume
                   end

  outer_block_span = builder.span("do\n  #{inner_statement}\nend")
  outer_end = builder.span("end")
  outer_block = builder.append(
    AdamasV2::SyntaxNodeKind::Block, outer_block_span, [statement_node], end_span: outer_end
  )
  work_name = builder.span("work")
  work_call_span = AdamasV2::SourceSpan.new(builder.revision, builder.span("receiver").start_byte, work_name.end_byte + 2)
  work_call = builder.append(
    AdamasV2::SyntaxNodeKind::Call, work_call_span, [receiver],
    name: "work", call_form: AdamasV2::CallForm::ReceiverParenthesized, name_span: work_name
  )
  root_span = AdamasV2::SourceSpan.new(builder.revision, work_call_span.start_byte, outer_block_span.end_byte)
  root = builder.append(
    AdamasV2::SyntaxNodeKind::CallWithBlock, root_span, [work_call, outer_block]
  )
  tree_root = root
  if method_owner
    method_name = builder.span("run")
    signature = builder.append(
      AdamasV2::SyntaxNodeKind::MethodSignature,
      builder.span("()")
    )
    method_body = builder.append(
      AdamasV2::SyntaxNodeKind::MethodBody, root_span, [root]
    )
    method_end = builder.span("end", 1)
    method_def = builder.append(
      AdamasV2::SyntaxNodeKind::MethodDef,
      AdamasV2::SourceSpan.new(builder.revision, builder.span("def").start_byte, method_end.end_byte),
      [signature, method_body],
      name: "run",
      name_span: method_name,
      end_span: method_end
    )
    tree_root = method_def
    if nominal_owner
      owner_name = "BraceCallBlockProbe"
      owner_name_span = builder.span(owner_name)
      owner_segment = builder.append(
        AdamasV2::SyntaxNodeKind::PathSegment,
        owner_name_span,
        name: owner_name
      )
      owner_path = builder.append(
        AdamasV2::SyntaxNodeKind::Path,
        owner_name_span,
        [owner_segment]
      )
      method_start = builder.span("def").start_byte
      nominal_body_span = AdamasV2::SourceSpan.new(builder.revision, method_start, method_end.end_byte)
      nominal_body = builder.append(
        AdamasV2::SyntaxNodeKind::NominalBody,
        nominal_body_span,
        [method_def]
      )
      class_end = builder.span("end", 2)
      tree_root = builder.append(
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::SourceSpan.new(builder.revision, builder.span("class").start_byte, class_end.end_byte),
        [owner_path, nominal_body],
        end_span: class_end
      )
    end
  end
  AdamasV2::SyntaxTree.new(builder.revision, builder.arena, tree_root, builder.nodes)
end

describe "ParenthesizedDirect brace blocks in direct CallBlockBody assignments" do
  it "preserves the ordered call argument, one parameter, one body call, and exact brace spans" do
    {
      {"right-brace", "current_marker(\"}\") { |token| token.kind.right_brace? }", "\"}\"", "token.kind.right_brace?", "}"},
      {"right-bracket", "current_marker(\"]\") { |token| token.kind.right_bracket? }", "\"]\"", "token.kind.right_bracket?", "}"},
    }.each do |label, expression, argument_source, body_source, ending_source|
      source = call_block_body_brace_probe("closing = #{expression}")
      result = call_block_body_brace_parse(source, label)
      detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.start_byte}..#{issue.range.end_byte}" }
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
      tree = result.tree.not_nil!

      brace_wrapper = tree.nodes.find do |node|
        next false unless node.kind.call_with_block? && node.children.size == 2
        block = tree.resolve(node.children.last)
        call_block_body_brace_text(result.revision, block.span).starts_with?("{")
      end.not_nil!
      call = tree.resolve(brace_wrapper.children.first)
      block = tree.resolve(brace_wrapper.children.last)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.name.should eq("current_marker")
      call.children.size.should eq(1)
      call_block_body_brace_text(result.revision, call.span).should eq("current_marker(#{argument_source})")
      call_block_body_brace_text(result.revision, tree.resolve(call.children.first).span).should eq(argument_source)

      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      call_block_body_brace_text(result.revision, block.span).should start_with("{")
      call_block_body_brace_text(result.revision, block.end_span.not_nil!).should eq(ending_source)
      block.block_parameters.map(&.name).should eq(["token"])
      call_block_body_brace_text(result.revision, block.header_span.not_nil!).should eq("|token|")
      block.children.size.should eq(1)
      body = tree.resolve(block.children.first)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call_block_body_brace_text(result.revision, body.span).should eq(body_source)

      assignment = tree.nodes.find do |node|
        node.kind.assign? && node.children.size == 2 && node.children.last == brace_wrapper.ref
      end.not_nil!
      tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      outer_block = tree.nodes.find do |node|
        node.kind.block? && node.children.includes?(assignment.ref) &&
          call_block_body_brace_text(result.revision, AdamasV2::SourceSpan.new(result.revision, node.span.start_byte, node.span.start_byte + 2)) == "do"
      end.not_nil!
      outer_wrapper = tree.nodes.find do |node|
        node.kind.call_with_block? && node.children.size == 2 && node.children.last == outer_block.ref
      end.not_nil!
      tree.resolve(outer_wrapper.children.first).receiver_call_block_owner?.should be_true
    end
  end

  it "also preserves the already-admitted childless implicit outer do owner" do
    source = call_block_body_brace_probe(
      "closing = current_marker(\"}\") { |token| token.kind.right_brace? }",
      "work"
    )
    result = call_block_body_brace_parse(source, "childless-implicit-outer-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.size == 2 &&
        call_block_body_brace_text(result.revision, tree.resolve(node.children.last).span).starts_with?("do")
    end.not_nil!
    owner = tree.resolve(outer.children.first)
    owner.call_form.should eq(AdamasV2::CallForm::Implicit)
    owner.children.should be_empty
  end

  it "preserves brace assignment under receiver-free and direct-self nominal methods" do
    {
      {"receiver-free-public", "def run", false},
      {"receiver-free-private", "private def run", true},
      {"receiver-free-protected", "protected def run", true},
      {"direct-self-public", "def self.run : Int32", false},
      {"direct-self-private", "private def self.run : Int32", true},
      {"direct-self-protected", "protected def self.run : Int32", true},
    }.each do |label, method_header, visibility_wrapped|
      source = call_block_body_brace_probe(
        "closing = current_marker(\"}\") { |token| token.kind.right_brace? }",
        "@receiver.work()",
        method_header
      )
      result = call_block_body_brace_parse(source, label)
      detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.start_byte}..#{issue.range.end_byte}" }
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.method_body?).should eq(1)
      tree.nodes.any?(&.kind.visibility_modifier?).should eq(visibility_wrapped)
      tree.nodes.any? do |node|
        node.kind.assign? && node.children.size == 2 &&
          tree.resolve(node.children.last).kind.call_with_block?
      end.should be_true
    end
  end

  it "admits grouped RHS, nested arguments, and prefix conditions as common expressions" do
    wrapper_source = "current_marker(\"}\") { |token| token.kind.right_brace? }"
    cases = {
      {"grouped-rhs", "closing = (#{wrapper_source})", :grouped},
      {"rhs-call-argument", "closing = consume(#{wrapper_source})", :argument},
      {
        "prefix-condition",
        "if #{wrapper_source}\n  closing = fallback()\nend",
        :condition,
      },
    }

    cases.each do |label, statement, role|
      source = call_block_body_brace_probe(statement)
      result = call_block_body_brace_parse(source, label)
      detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.start_byte}..#{issue.range.end_byte}" }
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
      result.issue.should be_nil
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find do |node|
        node.kind.call_with_block? && call_block_body_brace_text(result.revision, node.span) == wrapper_source
      end.not_nil!
      wrapper.children.size.should eq(2)
      call = tree.resolve(wrapper.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("current_marker")
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.children.size.should eq(1)
      call_block_body_brace_text(result.revision, call.span).should eq("current_marker(\"}\")")
      block = tree.resolve(wrapper.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      call_block_body_brace_text(result.revision, block.span).should eq(
        "{ |token| token.kind.right_brace? }"
      )
      block.block_parameters.map(&.name).should eq(["token"])
      call_block_body_brace_text(result.revision, block.header_span.not_nil!).should eq("|token|")
      call_block_body_brace_text(result.revision, block.end_span.not_nil!).should eq("}")
      block.children.size.should eq(1)
      body = tree.resolve(block.children.first)
      body.kind.call?.should be_true
      body.name.should eq("right_brace?")
      call_block_body_brace_text(result.revision, body.span).should eq("token.kind.right_brace?")

      case role
      when :grouped
        assignment = tree.nodes.find(&.kind.assign?).not_nil!
        grouped = tree.resolve(assignment.children.last)
        grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        grouped.children.should eq([wrapper.ref])
        call_block_body_brace_text(result.revision, grouped.span).should eq("(#{wrapper_source})")
      when :argument
        consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
        consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
        consume.children.should eq([wrapper.ref])
        call_block_body_brace_text(result.revision, consume.span).should eq("consume(#{wrapper_source})")
      when :condition
        conditional = tree.nodes.find(&.kind.if?).not_nil!
        conditional.children.size.should eq(3)
        tree.resolve(conditional.children.first).ref.should eq(wrapper.ref)
        expected_statement = "if #{wrapper_source}\n        closing = fallback()\n      end"
        call_block_body_brace_text(result.revision, conditional.span).should eq(expected_statement)
      end
    end

    default_source = "class BraceCallBlockProbe\n  def run(value = current_marker(\"}\") { |token| token.kind.right_brace? })\n    value\n  end\nend\n"
    default_result = call_block_body_brace_parse(default_source, "method-default")
    default_result.status.should eq(AdamasV2::ParseStatus::Complete), default_result.issue.try(&.message)
    default_result.issue.should be_nil
    default_tree = default_result.tree.not_nil!
    method = default_tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method.children.size.should eq(2)
    signature = default_tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parameter = default_tree.nodes.find do |node|
      node.kind.method_parameter? && node.name == "value"
    end.not_nil!
    signature.children.should contain(parameter.ref)
    parameter.children.size.should eq(1)
    default_value = default_tree.resolve(parameter.children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default_value.children.size.should eq(1)
    default_wrapper = default_tree.resolve(default_value.children.first)
    default_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_block_body_brace_text(default_result.revision, default_wrapper.span).should eq(wrapper_source)
    default_start = default_source.index(wrapper_source).not_nil!.to_i64
    default_source.bytesize.should eq(121)
    default_start.should eq(44)
    default_wrapper.span.start_byte.should eq(default_start)
    default_wrapper.span.end_byte.should eq(default_start + wrapper_source.bytesize)
    default_wrapper.span.end_byte.should eq(99)
    default_value.span.start_byte.should eq(default_source.index("= #{wrapper_source}").not_nil!.to_i64)
    default_value.span.end_byte.should eq(default_wrapper.span.end_byte)
    call_block_body_brace_text(default_result.revision, default_value.span).should eq("= #{wrapper_source}")
    default_call = default_tree.resolve(default_wrapper.children.first)
    default_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    default_call.name.should eq("current_marker")
    call_block_body_brace_text(default_result.revision, default_call.span).should eq("current_marker(\"}\")")
    default_block = default_tree.resolve(default_wrapper.children.last)
    default_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    default_block.span.start_byte.should eq(64)
    default_block.span.end_byte.should eq(99)
    call_block_body_brace_text(default_result.revision, default_block.span).should eq(
      "{ |token| token.kind.right_brace? }"
    )
    default_header = default_block.header_span.not_nil!
    default_header.start_byte.should eq(default_source.index("|token|").not_nil!.to_i64)
    call_block_body_brace_text(default_result.revision, default_header).should eq("|token|")
    default_end = default_block.end_span.not_nil!
    default_end.start_byte.should eq(default_source.rindex("}").not_nil!.to_i64)
    call_block_body_brace_text(default_result.revision, default_end).should eq("}")
  end

  it "attaches brace blocks to zero-argument and ordered two-argument calls" do
    {
      {"zero-call-arguments", "current_marker() { |token| predicate() }", [] of String},
      {"two-call-arguments", "current_marker(\"}\", \"]\") { |token| predicate() }", ["\"}\"", "\"]\""]},
    }.each do |label, expression, expected_arguments|
      source = call_block_body_brace_probe("closing = #{expression}")
      result = call_block_body_brace_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find do |node|
        node.kind.call_with_block? && call_block_body_brace_text(result.revision, node.span).starts_with?("current_marker(")
      end.not_nil!
      wrapper.children.size.should eq(2)
      call = tree.resolve(wrapper.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.name.should eq("current_marker")
      call.children.size.should eq(expected_arguments.size)
      call.children.each_with_index do |argument_ref, index|
        call_block_body_brace_text(result.revision, tree.resolve(argument_ref).span).should eq(expected_arguments[index])
      end
      block = tree.resolve(wrapper.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      block.block_parameters.map(&.name).should eq(["token"])
      call_block_body_brace_text(result.revision, block.header_span.not_nil!).should eq("|token|")
      call_block_body_brace_text(result.revision, block.end_span.not_nil!).should eq("}")
      block.children.size.should eq(1)
      body = tree.resolve(block.children.first)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      body.name.should eq("predicate")
      call_block_body_brace_text(result.revision, body.span).should eq("predicate()")
    end
  end

  it "keeps explicit empty and typed block parameters unsupported" do
    {
      {"empty-header", "current_marker(nil) {|| predicate() }"},
      {"typed-parameter", "current_marker(nil) { |token : Token| predicate() }"},
    }.each do |label, expression|
      call_block_body_brace_refusal(call_block_body_brace_probe("closing = #{expression}"), label)
    end
  end

  it "admits measured two-name headers and a single-call multiline body on the preserved route" do
    cases = [
      {"two-parameters", "current_marker(nil) { |token, other| predicate() }", ["token", "other"]},
      {"multiline-header", "current_marker(nil) { |token,\n other| predicate() }", ["token", "other"]},
      {"multiline-body", "current_marker(nil) { |token|\n predicate()\n}", ["token"]},
    ]

    cases.each do |label, expression, expected_parameters|
      source = call_block_body_brace_probe("closing = #{expression}")
      result = call_block_body_brace_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find do |node|
        next false unless node.kind.call_with_block? && node.children.size == 2
        call_block_body_brace_text(result.revision, tree.resolve(node.children.last).span).starts_with?("{")
      end.not_nil!
      call = tree.resolve(wrapper.children.first)
      call.kind.call?.should be_true
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.name.should eq("current_marker")
      block = tree.resolve(wrapper.children.last)
      block.block_parameters.map(&.name).should eq(expected_parameters)
      block.children.size.should eq(1)
      body = tree.resolve(block.children.first)
      body.kind.call?.should be_true
      body.name.should eq("predicate")
    end
  end

  it "publishes generic block bodies and retains malformed-close refusals" do
    {
      {
        "variable-body",
        "current_marker(nil) { |token| token }",
        :variable,
      },
      {
        "literal-body",
        "current_marker(nil) { |token| 1 }",
        :literal,
      },
      {"empty-body", "current_marker(nil) { |token| }", :empty},
      {"nested-brace-body", "current_marker(nil) { |token| nested(nil) { |inner| predicate() } }", :nested},
      {"multiple-body-statements", "current_marker(nil) { |token| predicate(); other() }", :multiple},
    }.each do |label, expression, shape|
      source = call_block_body_brace_probe("closing = #{expression}")
      result = call_block_body_brace_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find do |node|
        node.kind.call_with_block? && call_block_body_brace_text(result.revision, node.span).starts_with?("current_marker(nil)")
      end.not_nil!
      call = tree.resolve(wrapper.children.first)
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.name.should eq("current_marker")
      call.children.size.should eq(1)
      call_block_body_brace_text(result.revision, tree.resolve(call.children.first).span).should eq("nil")
      block = tree.resolve(wrapper.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      call_block_body_brace_text(result.revision, wrapper.span).should eq(expression)
      call_block_body_brace_text(result.revision, block.end_span.not_nil!).should eq("}")
      case shape
      when :variable
        block.children.size.should eq(1)
        body = tree.resolve(block.children.first)
        body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        body.name.should eq("token")
      when :literal
        block.children.size.should eq(1)
        body = tree.resolve(block.children.first)
        body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        body.value.should eq("1")
      when :empty
        block.children.should be_empty
      when :nested
        block.children.size.should eq(1)
        nested = tree.resolve(block.children.first)
        nested.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
        nested_call = tree.resolve(nested.children.first)
        nested_call.name.should eq("nested")
        nested_call.children.size.should eq(1)
        tree.resolve(nested.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      when :multiple
        block.children.size.should eq(2)
        body_calls = block.children.map { |ref| tree.resolve(ref) }
        body_calls.map(&.name).should eq(["predicate", "other"])
        body_calls.each { |body| body.kind.should eq(AdamasV2::SyntaxNodeKind::Call) }
      end
    end

    {
      {"wrong-close", "current_marker(nil) { |token| predicate() ]"},
      {"extra-close", "current_marker(nil) { |token| predicate() }}"},
    }.each do |label, expression|
      result = call_block_body_brace_refusal(call_block_body_brace_probe("closing = #{expression}"), label)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "rejects a missing brace at the enclosing method end with an owned source diagnostic" do
    source = call_block_body_brace_probe("closing = current_marker(nil) { |token| predicate()")
    result = call_block_body_brace_parse(source, "missing-close")

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    issue.message.should eq("unexpected keyword end")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    span.start_byte.should eq(122_i64)
    span.end_byte.should eq(125_i64)
    call_block_body_brace_text(result.revision, span).should eq("end")
  end

  it "rejects newline and comment separators between the call and brace in an admitted outer body" do
    [
      {"newline", "current_marker(nil)\n{ |token| predicate() }"},
      {"comment", "current_marker(nil) # separated\n{ |token| predicate() }"},
    ].each do |label, expression|
      source = call_block_body_brace_probe("closing = #{expression}")
      result = call_block_body_brace_refusal(source, "separator-#{label}")
      span = result.issue.not_nil!.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      brace_start = source.index("{").not_nil!.to_i64
      header_end = source.index("|token|", brace_start.to_i).not_nil!.to_i64 + "|token|".bytesize.to_i64
      span.start_byte.should be >= brace_start
      span.start_byte.should be <= header_end
      span.end_byte.should be > span.start_byte
    end
  end

  it "admits a ParenthesizedDirect nested do block inside an authenticated method block" do
    source = call_block_body_brace_probe(
      "closing = current_marker(\"}\") do\n  predicate()\nend"
    )
    result = call_block_body_brace_parse(source, "parenthesized-direct-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(2)
    outer = wrappers.find do |wrapper|
      tree.resolve(wrapper.children.first).name == "work"
    end.not_nil!
    outer_call = tree.resolve(outer.children.first)
    outer_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    outer_block = tree.resolve(outer.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    outer_block.children.size.should eq(1)

    assignment = tree.resolve(outer_block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("closing")
    nested = tree.resolve(assignment.children.last)
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    inner_call = tree.resolve(nested.children.first)
    inner_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    inner_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    inner_call.name.should eq("current_marker")
    inner_call.children.size.should eq(1)
    argument = tree.resolve(inner_call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    call_block_body_brace_text(result.revision, argument.span).should eq("\"}\"")
    inner_block = tree.resolve(nested.children.last)
    inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    inner_block.block_parameters.should be_empty
    inner_block.children.size.should eq(1)
    body_call = tree.resolve(inner_block.children.first)
    body_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_call.name.should eq("predicate")
    call_block_body_brace_text(result.revision, body_call.span).should eq("predicate()")
    call_block_body_brace_text(result.revision, inner_block.end_span.not_nil!).should eq("end")
    call_block_body_brace_text(result.revision, outer_block.end_span.not_nil!).should eq("end")
  end

  it "authenticates a source-authentic brace call block under a nested argument owner" do
    source = "class BraceCallBlockProbe\ndef run()\nreceiver.work() do\n  consume(mark(nil) { |token| predicate() })\nend\nend\nend\n"
    tree = forged_brace_call_block_tree(source, false)
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    nominal = tree.resolve(root.children.last)
    nominal.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    method = tree.resolve(nominal.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    outer = tree.resolve(method_body.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    outer_block = tree.resolve(outer.children.last)
    consume = tree.resolve(outer_block.children.first)
    consume.name.should eq("consume")
    consume.children.size.should eq(1)
    inner = tree.resolve(consume.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_block_body_brace_text(tree.revision, inner.span).should eq("mark(nil) { |token| predicate() }")
    tree.resolve(inner.children.first).children.size.should eq(1)
    tree.resolve(inner.children.last).block_parameters.map(&.name).should eq(["token"])
  end

  it "authenticates a source-authentic assignment argument under consume" do
    source = "class BraceCallBlockProbe\ndef run()\nreceiver.work() do\n  consume(closing = mark(nil) { |token| predicate() })\nend\nend\nend\n"
    tree = forged_brace_call_block_tree(source, true)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    outer = tree.resolve(body.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    consume = tree.resolve(tree.resolve(outer.children.last).children.first)
    consume.name.should eq("consume")
    assignment = tree.resolve(consume.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    inner = tree.resolve(assignment.children.last)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_block_body_brace_text(tree.revision, inner.span).should eq("mark(nil) { |token| predicate() }")
    tree.resolve(assignment.children.first).name.should eq("closing")
  end

  it "authenticates a source-authentic root call-block without a MethodBody ancestor" do
    source = "receiver.work() do\n  closing = mark(nil) { |token| predicate() }\nend\n"
    tree = forged_brace_call_block_tree(source, false, method_owner: false, direct_assignment: true)
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(root.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("work")
    call_block_body_brace_text(tree.revision, call.span).should eq("receiver.work()")
    block = tree.resolve(root.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    inner = tree.resolve(assignment.children.last)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_block_body_brace_text(tree.revision, inner.span).should eq("mark(nil) { |token| predicate() }")
  end

  it "authenticates a source-authentic call-block under a root MethodDef" do
    source = "def run()\nreceiver.work() do\n  closing = mark(nil) { |token| predicate() }\nend\nend\n"
    tree = forged_brace_call_block_tree(source, false, direct_assignment: true, nominal_owner: false)
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    root.name.should eq("run")
    body = tree.resolve(root.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    outer = tree.resolve(body.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    block = tree.resolve(outer.children.last)
    block.children.size.should eq(1)
    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    tree.resolve(assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
  end

  it "parses a root receiver do call with its own Block child" do
    source = "receiver.work() do\n  closing = mark(nil) { |token| predicate() }\nend\n"
    result = call_block_body_brace_parse(source, "top-level-no-method-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(root.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("work")
    call.children.size.should eq(1)
    call_block_body_brace_text(result.revision, call.span).should eq("receiver.work()")
    block = tree.resolve(root.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    inner = tree.resolve(assignment.children.last)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_block_body_brace_text(result.revision, root.span).should eq(source.rstrip)
  end
end
