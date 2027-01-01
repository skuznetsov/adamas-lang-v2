require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def method_block_proc_delimiter_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-block-proc-delimiter-#{label}", "mem://method-block-proc-delimiter/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_block_proc_delimiter_tree(source : String, label : String) : AdamasV2::SyntaxTree
  result = method_block_proc_delimiter_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}; range=#{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def method_block_proc_delimiter_unsupported(source : String, label : String) : Nil
  result = method_block_proc_delimiter_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def method_block_proc_delimiter_rejected(source : String, label : String) : Nil
  result = method_block_proc_delimiter_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should_not eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def method_block_proc_delimiter_source(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def method_block_proc_delimiter_copy_span(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, span, node.name, node.value, node.children, node.call_form,
    node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, node.end_span, node.integer_literal, node.block_parameters,
    node.header_span, node.multi_assignment_layout
  )
end

describe "LF after a method block Proc output" do
  it "keeps a bare common type restriction before the LF signature close" do
    source = "class CallbackHost\n def invoke(&callback : NodeRef\n) : Int32\n  callback\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "bare-path-restriction-lf-close")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)

    formal = tree.resolve(signature.children.first)
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    formal.name.should eq("callback")
    formal.children.size.should eq(1)
    restriction = tree.resolve(formal.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, restriction.span).should eq("NodeRef")
    method_block_proc_delimiter_source(tree, formal.span).should eq("&callback : NodeRef")
    formal.span.end_byte.should eq(restriction.span.end_byte)
    tree.revision.byte_at(restriction.span.end_byte).should eq('\n'.ord.to_u8)
    tree.revision.byte_at(restriction.span.end_byte + 1).should eq(')'.ord.to_u8)

    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, result_type.span).should eq("Int32")
    result_type.ref.should_not eq(restriction.ref)

    body = tree.resolve(method.children.last)
    body_use = tree.resolve(body.children.first)
    body_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_use.name.should eq("callback")

    blank_line_source = "class CallbackHost\n def invoke(&callback : NodeRef\n\n  ) : Int32\n  callback\n end\nend\n"
    blank_line_tree = method_block_proc_delimiter_tree(blank_line_source, "bare-path-restriction-blank-line-close")
    blank_line_method = blank_line_tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    blank_line_signature = blank_line_tree.resolve(blank_line_method.children.first)
    blank_line_formal = blank_line_tree.resolve(blank_line_signature.children.first)
    blank_line_formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    blank_line_restriction = blank_line_tree.resolve(blank_line_formal.children.first)
    blank_line_restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(blank_line_tree, blank_line_formal.span).should eq("&callback : NodeRef")
    blank_line_formal.span.end_byte.should eq(blank_line_restriction.span.end_byte)
    blank_line_tree.revision.byte_at(blank_line_restriction.span.end_byte).should eq('\n'.ord.to_u8)
    close_start = blank_line_source.index(')').not_nil!.to_i64
    blank_line_source[blank_line_restriction.span.end_byte.to_i...close_start.to_i].should eq("\n\n  ")
    body = blank_line_tree.resolve(blank_line_method.children.last)
    body_use = blank_line_tree.resolve(body.children.first)
    body_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_use.name.should eq("callback")
  end

  it "keeps the named Proc formal and Path output before LF and the signature close" do
    source = "class CallbackHost\n def invoke(&callback : StatementContext -> NodeRef\n) : Int32\n  callback\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "named-path-output-lf-close")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)

    formal = tree.resolve(signature.children.first)
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    formal.name.should eq("callback")
    method_block_proc_delimiter_source(tree, formal.span).should eq("&callback : StatementContext -> NodeRef")
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    method_block_proc_delimiter_source(tree, proc_type.span).should eq("StatementContext -> NodeRef")
    inputs = tree.resolve(proc_type.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.size.should eq(1)
    input = tree.resolve(inputs.children.first)
    input.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, input.span).should eq("StatementContext")
    method_block_proc_delimiter_source(tree, formal.span).should eq("&callback : StatementContext -> NodeRef")
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, output.span).should eq("NodeRef")
    formal.span.end_byte.should eq(output.span.end_byte)
    proc_type.span.end_byte.should eq(output.span.end_byte)
    tree.revision.byte_at(output.span.end_byte).should eq('\n'.ord.to_u8)
    tree.revision.byte_at(output.span.end_byte + 1).should eq(')'.ord.to_u8)

    result_type = tree.resolve(signature.children.last)
    method_block_proc_delimiter_source(tree, result_type.span).should eq("Int32")
    method_block_proc_delimiter_source(tree, signature.span).should eq("(&callback : StatementContext -> NodeRef\n) : Int32")
    signature.span.end_byte.should eq(result_type.span.end_byte)

    body = tree.resolve(method.children.last)
    body_reference = tree.resolve(body.children.first)
    body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_reference.name.should eq("callback")
  end

  it "keeps an anonymous module-owned formal unbound across the LF delimiter" do
    source = "module CallbackHost\n def invoke(& : -> Int32\n) : Int32\n  callback\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "anonymous-path-output-lf-close")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = tree.resolve(signature.children.first)
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    formal.name.should be_nil
    formal.name_span.should be_nil
    method_block_proc_delimiter_source(tree, formal.span).should eq("& : -> Int32")
    proc_type = tree.resolve(formal.children.first)
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    formal.span.end_byte.should eq(output.span.end_byte)
    tree.revision.byte_at(output.span.end_byte).should eq('\n'.ord.to_u8)
    tree.revision.byte_at(output.span.end_byte + 1).should eq(')'.ord.to_u8)

    body = tree.resolve(method.children.last)
    callback_offset = source.rindex("callback").not_nil!.to_i64
    callback_use = tree.nodes.find { |node| node.span.start_byte == callback_offset }.not_nil!
    callback_use.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    callback_use.call_form.should eq(AdamasV2::CallForm::Implicit)
    body.children.should contain(callback_use.ref)
    tree.nodes.count { |node| node.kind.var? && node.name == "callback" }.should eq(0)
  end

  it "keeps typed ordinary and one-input block bindings across the LF delimiter" do
    source = "class CallbackHost\n def invoke(context : Int32, &consume : StatementContext -> Bool\n) : Int32\n  context\n  consume\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "ordinary-and-block-formals-lf")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameters = signature.children.map { |ref| tree.resolve(ref) }
    parameters.size.should eq(3)
    ordinary_parameter = parameters[0]
    ordinary_parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    ordinary_parameter.name.should eq("context")
    ordinary_parameter.children.size.should eq(1)
    ordinary_type = tree.resolve(ordinary_parameter.children.first)
    ordinary_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, ordinary_type.span).should eq("Int32")
    block_formal = parameters[1]
    block_formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    block_formal.name.should eq("consume")
    proc_type = tree.resolve(block_formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    inputs.children.size.should eq(1)
    input = tree.resolve(inputs.children.first)
    input.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, input.span).should eq("StatementContext")
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, output.span).should eq("Bool")
    tree.revision.byte_at(output.span.end_byte).should eq('\n'.ord.to_u8)
    tree.revision.byte_at(output.span.end_byte + 1).should eq(')'.ord.to_u8)

    {"context", "consume"}.each do |name|
      use_offset = source.rindex(name).not_nil!.to_i64
      use = tree.nodes.find do |node|
        node.kind.var? && node.name == name && node.span.start_byte == use_offset
      end
      use.should_not be_nil, "#{name} must remain bound across the signature delimiter"
    end
  end

  it "keeps a recursive GenericType Proc output before the LF signature close" do
    source = "class CallbackHost\n def invoke(&callback : -> Array(NodeRef)\n) : Int32\n  callback\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "composed-proc-output-lf-close")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)

    formal = tree.resolve(signature.children.first)
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    formal.name.should eq("callback")
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    inputs = tree.resolve(proc_type.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.should be_empty
    inputs.span.start_byte.should eq(proc_type.header_span.not_nil!.start_byte)
    inputs.span.end_byte.should eq(proc_type.header_span.not_nil!.start_byte)

    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    method_block_proc_delimiter_source(tree, output.span).should eq("Array(NodeRef)")
    output_children = output.children.map { |ref| tree.resolve(ref) }
    output_children.size.should eq(2)
    output_children.first.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, output_children.first.span).should eq("Array")
    output_children.last.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, output_children.last.span).should eq("NodeRef")
    formal.span.end_byte.should eq(output.span.end_byte)
    proc_type.span.end_byte.should eq(output.span.end_byte)
    tree.revision.byte_at(output.span.end_byte).should eq('\n'.ord.to_u8)
    tree.revision.byte_at(output.span.end_byte + 1).should eq(')'.ord.to_u8)

    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_block_proc_delimiter_source(tree, result_type.span).should eq("Int32")
    method_block_proc_delimiter_source(tree, signature.span).should eq("(&callback : -> Array(NodeRef)\n) : Int32")
    signature.span.end_byte.should eq(result_type.span.end_byte)
    body = tree.resolve(method.children.last)
    callback_use = tree.resolve(body.children.first)
    callback_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    callback_use.name.should eq("callback")
  end

  it "admits a wildcard Proc output before the LF signature close and keeps the omitted output refused" do
    source = "class CallbackHost\n def invoke(& : -> _\n) : Int32\n  1\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "anonymous-wildcard-output-lf")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = tree.resolve(signature.children.first)
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    inputs = tree.resolve(proc_type.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.should be_empty
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
    method_block_proc_delimiter_source(tree, output.span).should eq("_")
    tree.revision.byte_at(output.span.end_byte).should eq('\n'.ord.to_u8)

    method_block_proc_delimiter_unsupported(
      "class CallbackHost\n def invoke(&callback : Int32 ->\n) : Int32\n  callback\n end\nend\n",
      "omitted-output-lf"
    )
    mixed = method_block_proc_delimiter_tree(
      "class CallbackHost\n def invoke(value, &callback : Int32 -> Bool\n) : Int32\n  callback\n end\nend\n",
      "untyped-ordinary-before-block-formal-lf"
    )
    mixed.nodes.find(&.kind.method_parameter?).not_nil!.children.should be_empty
  end

  it "rejects a missing close and keeps block-formal finality enforced" do
    method_block_proc_delimiter_rejected(
      "class CallbackHost\n def invoke(&callback : -> NodeRef\n",
      "missing-signature-close-after-lf"
    )

    method_block_proc_delimiter_rejected(
      "class CallbackHost\n def invoke(&callback : -> NodeRef, value : Int32\n) : Int32\n  1\n end\nend\n",
      "block-formal-not-final-after-lf"
    )
    method_block_proc_delimiter_rejected(
      "class CallbackHost\n def invoke(&callback : -> NodeRef, &other : -> NodeRef\n) : Int32\n  1\n end\nend\n",
      "duplicate-block-formal-after-lf"
    )
  end

  it "keeps distinct host and layout exclusions as typed Unsupported controls" do
    method_block_proc_delimiter_unsupported(
      "def invoke(&callback : -> NodeRef\n) : Int32\n callback\nend\n",
      "free-function-block-formal"
    )
    method_block_proc_delimiter_unsupported(
      "class CallbackHost\n def invoke(&callback : -> NodeRef\r\n) : Int32\n  callback\n end\nend\n",
      "crlf-before-signature-close"
    )
    method_block_proc_delimiter_unsupported(
      "class CallbackHost\n def invoke(&callback : -> NodeRef # output comment\n) : Int32\n  callback\n end\nend\n",
      "comment-before-close"
    )
    method_block_proc_delimiter_unsupported(
      "class CallbackHost\n def invoke(&callback : ->\nNodeRef) : Int32\n  callback\n end\nend\n",
      "newline-inside-proc-type"
    )
  end

  it "rejects formal, Proc, and signature spans that absorb or omit delimiters" do
    source = "class CallbackHost\n def invoke(&callback : -> NodeRef\n) : Int32\n  callback\n end\nend\n"
    tree = method_block_proc_delimiter_tree(source, "span-forgery-donor")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = tree.resolve(signature.children.first)
    proc_type = tree.resolve(formal.children.first)
    close_byte = source.index(")").not_nil!.to_i64

    formal_end = AdamasV2::SourceSpan.new(tree.revision, formal.span.start_byte, formal.span.end_byte + 1)
    formal_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "formal-span-swallowed-lf") do |node|
        node.ref == formal.ref ? method_block_proc_delimiter_copy_span(node, formal_end) : node
      end
    end
    formal_error.message.should eq("MethodBlockParameter requires an exact named or anonymous typed Proc source shape")

    proc_end = AdamasV2::SourceSpan.new(tree.revision, proc_type.span.start_byte, proc_type.span.end_byte + 1)
    proc_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-span-swallowed-lf") do |node|
        if node.ref == proc_type.ref
          method_block_proc_delimiter_copy_span(node, proc_end)
        elsif node.ref == formal.ref
          formal_after_proc = AdamasV2::SourceSpan.new(tree.revision, formal.span.start_byte, formal.span.end_byte + 1)
          method_block_proc_delimiter_copy_span(node, formal_after_proc)
        else
          node
        end
      end
    end
    proc_error.message.should eq("ProcType requires ordered common-type inputs, an exact arrow, and an optional common-type or WildcardType output")

    signature_before_close = AdamasV2::SourceSpan.new(tree.revision, signature.span.start_byte, close_byte)
    before_close_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "signature-ended-before-close") do |node|
        node.ref == signature.ref ? method_block_proc_delimiter_copy_span(node, signature_before_close) : node
      end
    end
    before_close_error.message.should eq("syntax child span must be contained in its parent")

    signature_after_result = AdamasV2::SourceSpan.new(tree.revision, signature.span.start_byte, signature.span.end_byte + 1)
    suffix_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "signature-swallowed-body-separator") do |node|
        node.ref == signature.ref ? method_block_proc_delimiter_copy_span(node, signature_after_result) : node
      end
    end
    suffix_error.message.should eq("MethodSignature requires source-ordered parameters and an optional result type")
  end
end
