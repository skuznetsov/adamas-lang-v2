require "../spec_helper"

private def proc_body_begin_rescue_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-body-begin-rescue", "mem://proc-body-begin-rescue/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_body_begin_rescue_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def proc_body_begin_rescue_tree!(result : AdamasV2::ParseResult, label : String) : AdamasV2::SyntaxTree
  issue = result.issue.try { |item| "#{item.message} at #{item.range.start_byte}..#{item.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def proc_body_begin_rescue_unsupported!(source : String, label : String) : AdamasV2::ParseResult
  result = proc_body_begin_rescue_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result
end

private def proc_body_begin_rescue_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      node.span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span
    )
    yield rebuilt
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def proc_body_begin_rescue_rebind_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  proc_body_begin_rescue_rebind_tree_with(tree, source, label) { |node| node }
end

private def proc_body_begin_rescue_rebind_tree_with(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
      node.integer_literal,
      node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(
          parameter.name,
          AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
        )
      end,
      node.header_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
    )
    yield rebuilt
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def proc_body_begin_rescue_replace_byte(source : String, index : Int32, replacement : Char) : String
  String.build do |io|
    io << source[0...index]
    io << replacement
    io << source[index + 1..]
  end
end

private def proc_body_begin_rescue_replace_text(source : String, original : String, replacement : String) : String
  original.bytesize.should eq(replacement.bytesize)
  index = source.index(original).not_nil!.to_i
  String.build do |io|
    io << source[0...index]
    io << replacement
    io << source[index + original.bytesize..]
  end
end

private def proc_body_begin_rescue_replace_node(
  node : AdamasV2::SyntaxNode,
  name : String?,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def proc_body_begin_rescue_replace_classification(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  call_form : AdamasV2::CallForm?,
  name : String?,
  name_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    name,
    node.value,
    node.children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

describe "Begin/rescue as a typed Proc assignment RHS" do
  it "admits the CLI-shaped named protected call and ordinary raise expression" do
    source = <<-CRYSTAL
      ->(options : CompileCommandOptions) {
        source_provider = begin
          FileSourceProvider.new(
            project_root: options.project_root,
            workspace_id: "adamas-product-cli",
            resolution_root_id: "adamas-product-cli"
          )
        rescue error : File::Error | ArgumentError
          raise ProjectRootUnavailable.new("project root is missing or is not a directory")
        end
      }
      CRYSTAL

    result = proc_body_begin_rescue_parse(source, "product-cli-shape")
    tree = proc_body_begin_rescue_tree!(result, "product-cli-shape")
    proc_node = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_node.children.last)
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)

    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("source_provider")
    proc_body_begin_rescue_text(result, target.span).should eq("source_provider")

    begin_node = tree.resolve(assignment.children.last)
    begin_node.kind.to_s.should eq("ExceptionHandler")
    begin_node.children.size.should eq(2)
    proc_body_begin_rescue_text(result, begin_node.header_span.not_nil!).should eq("begin")
    proc_body_begin_rescue_text(result, begin_node.end_span.not_nil!).should eq("end")

    protected_call = tree.resolve(begin_node.children.first)
    protected_call.kind.call?.should be_true
    protected_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    protected_call.name.should eq("new")
    protected_call.children.size.should eq(4)
    receiver = tree.resolve(protected_call.children.first)
    receiver.kind.path?.should be_true
    proc_body_begin_rescue_text(result, receiver.span).should eq("FileSourceProvider")

    named = protected_call.children[1..].map { |ref| tree.resolve(ref) }
    named.map(&.kind.named_argument?).should eq([true, true, true])
    named.map(&.name).should eq(["project_root", "workspace_id", "resolution_root_id"] of String?)
    named.map { |argument| proc_body_begin_rescue_text(result, argument.name_span.not_nil!) }
      .should eq(["project_root", "workspace_id", "resolution_root_id"])
    named.each { |argument| argument.children.size.should eq(1) }
    proc_body_begin_rescue_text(result, tree.resolve(named[0].children.first).span).should eq("options.project_root")

    arm = tree.resolve(begin_node.children.last)
    arm.kind.rescue_arm?.should be_true
    arm.name.should eq("error")
    proc_body_begin_rescue_text(result, arm.name_span.not_nil!).should eq("error")
    type_list = tree.resolve(arm.children.first)
    type_list.kind.rescue_type_list?.should be_true
    type_list.children.map { |ref| proc_body_begin_rescue_text(result, tree.resolve(ref).span) }
      .should eq(["File::Error", "ArgumentError"])

    raise_call = tree.resolve(arm.children.last)
    raise_call.kind.call?.should be_true
    raise_call.name.should eq("raise")
    raise_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    raise_call.children.size.should eq(1)
    exception_call = tree.resolve(raise_call.children.first)
    exception_call.kind.call?.should be_true
    exception_call.name.should eq("new")
    exception_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    exception_type = tree.resolve(exception_call.children.first)
    exception_type.kind.path?.should be_true
    proc_body_begin_rescue_text(result, exception_type.span).should eq("ProjectRootUnavailable")
  end

  it "admits a source-owned Begin/rescue expression directly in a typed Proc body" do
    source = "->(seed : Int32) { begin\nseed\nrescue error : Fault\nerror\nend }"
    result = proc_body_begin_rescue_parse(source, "direct-proc-begin")
    tree = proc_body_begin_rescue_tree!(result, "direct-proc-begin")

    proc_node = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_node.children.last)
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)
    handler = tree.resolve(body.children.first)
    handler.kind.exception_handler?.should be_true
    handler.children.size.should eq(2)
    proc_body_begin_rescue_text(result, handler.header_span.not_nil!).should eq("begin")
    proc_body_begin_rescue_text(result, handler.end_span.not_nil!).should eq("end")

    protected_value = tree.resolve(handler.children.first)
    protected_value.kind.var?.should be_true
    protected_value.name.should eq("seed")
    proc_body_begin_rescue_text(result, protected_value.span).should eq("seed")

    rescue_arm = tree.resolve(handler.children.last)
    rescue_arm.kind.rescue_arm?.should be_true
    rescue_arm.name.should eq("error")
    proc_body_begin_rescue_text(result, rescue_arm.name_span.not_nil!).should eq("error")
    rescue_value = tree.resolve(rescue_arm.children.last)
    rescue_value.kind.var?.should be_true
    rescue_value.name.should eq("error")
    proc_body_begin_rescue_text(result, rescue_value.span).should eq("error")
  end

  it "admits grouped and nested Begin/rescue assignment values with Proc bindings" do
    grouped_source = "->(seed : Int32) { value = (begin\nwork\nrescue error : Fault\nerror\nend) }"
    grouped_result = proc_body_begin_rescue_parse(grouped_source, "grouped-proc-begin-rhs")
    grouped_tree = proc_body_begin_rescue_tree!(grouped_result, "grouped-proc-begin-rhs")
    grouped_proc = grouped_tree.nodes.find(&.kind.proc_literal?).not_nil!
    grouped_body = grouped_tree.resolve(grouped_proc.children.last)
    assignment = grouped_tree.resolve(grouped_body.children.first)
    assignment.kind.assign?.should be_true
    grouped_value = grouped_tree.resolve(assignment.children.last)
    grouped_value.kind.expressions_paren?.should be_true
    grouped_handler = grouped_tree.resolve(grouped_value.children.first)
    grouped_handler.kind.exception_handler?.should be_true
    grouped_arm = grouped_tree.resolve(grouped_handler.children.last)
    grouped_arm.name.should eq("error")
    grouped_error = grouped_tree.resolve(grouped_arm.children.last)
    grouped_error.kind.var?.should be_true
    grouped_error.name.should eq("error")
    proc_body_begin_rescue_text(grouped_result, grouped_error.span).should eq("error")

    nested_source = "->(seed : Int32) { value = begin\nbegin\nwork\nrescue nested : Fault\nnested\nend\nrescue outer : Fault\nouter\nend }"
    nested_result = proc_body_begin_rescue_parse(nested_source, "nested-proc-begin-rhs")
    nested_tree = proc_body_begin_rescue_tree!(nested_result, "nested-proc-begin-rhs")
    nested_proc = nested_tree.nodes.find(&.kind.proc_literal?).not_nil!
    nested_body = nested_tree.resolve(nested_proc.children.last)
    nested_assignment = nested_tree.resolve(nested_body.children.first)
    nested_assignment.kind.assign?.should be_true
    outer = nested_tree.resolve(nested_assignment.children.last)
    outer.kind.exception_handler?.should be_true
    inner = nested_tree.resolve(outer.children.first)
    inner.kind.exception_handler?.should be_true
    nested_arm = nested_tree.resolve(inner.children.last)
    nested_arm.name.should eq("nested")
    outer_arm = nested_tree.resolve(outer.children.last)
    outer_arm.name.should eq("outer")
    nested_tree.resolve(nested_arm.children.last).name.should eq("nested")
    nested_tree.resolve(outer_arm.children.last).name.should eq("outer")
  end

  it "admits a method-owned Proc with a source-owned Begin/rescue body" do
    source = "def check\n  ->(item : Int32) {\n    begin\n      item\n    rescue\n      0\n    end\n  }\nend\n"
    result = proc_body_begin_rescue_parse(source, "method-owned-proc-begin")
    tree = proc_body_begin_rescue_tree!(result, "method-owned-proc-begin")

    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.method_body?.should be_true
    method_body.children.size.should eq(1)
    proc = tree.resolve(method_body.children.first)
    proc.kind.proc_literal?.should be_true
    proc_body = tree.resolve(proc.children.last)
    proc_body.kind.proc_literal_body?.should be_true
    proc_body.children.size.should eq(1)
    handler = tree.resolve(proc_body.children.first)
    handler.kind.exception_handler?.should be_true
    proc_body_begin_rescue_text(result, handler.header_span.not_nil!).should eq("begin")
    proc_body_begin_rescue_text(result, handler.end_span.not_nil!).should eq("end")
    arm = tree.resolve(handler.children.last)
    arm.kind.rescue_arm?.should be_true
    value = tree.resolve(arm.children.last)
    value.kind.number_literal?.should be_true
    proc_body_begin_rescue_text(result, value.span).should eq("0")
  end

  it "keeps unrepresented Proc Begin assignment routes tree-free Unsupported" do
    excluded_sources = [
      {"op-assignment-rhs", "->(seed : Int32) { value = 1; value += begin\nwork\nrescue error : Fault\nerror\nend }"},
      {"nonlocal-assignment-target", "->(seed : Int32) { @value = begin\nwork\nrescue error : Fault\nerror\nend }"},
    ]

    excluded_sources.each do |entry|
      label, source = entry
      proc_body_begin_rescue_unsupported!(source, label)
    end
  end

  it "admits a source-owned named call in a typed Proc rescue arm" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        value = begin
          work
        rescue error : Fault
          FileSourceProvider.new(
            project_root: seed,
            workspace_id: "workspace",
            resolution_root_id: "root"
          )
        end
      }
      CRYSTAL
    result = proc_body_begin_rescue_parse(source, "rescue-arm-named-call")
    tree = proc_body_begin_rescue_tree!(result, "rescue-arm-named-call")

    proc_node = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_node.children.last)
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)

    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("value")
    proc_body_begin_rescue_text(result, target.span).should eq("value")

    handler = tree.resolve(assignment.children.last)
    handler.kind.exception_handler?.should be_true
    handler.children.size.should eq(2)
    proc_body_begin_rescue_text(result, handler.header_span.not_nil!).should eq("begin")
    proc_body_begin_rescue_text(result, handler.end_span.not_nil!).should eq("end")

    protected_call = tree.resolve(handler.children.first)
    protected_call.kind.call?.should be_true
    protected_call.name.should eq("work")
    protected_call.call_form.should eq(AdamasV2::CallForm::Implicit)

    arm = tree.resolve(handler.children.last)
    arm.kind.rescue_arm?.should be_true
    arm.name.should eq("error")
    proc_body_begin_rescue_text(result, arm.name_span.not_nil!).should eq("error")
    type_list = tree.resolve(arm.children.first)
    type_list.kind.rescue_type_list?.should be_true
    type_list.children.size.should eq(1)
    proc_body_begin_rescue_text(result, tree.resolve(type_list.children.first).span).should eq("Fault")

    call = tree.resolve(arm.children.last)
    call.kind.call?.should be_true
    call.name.should eq("new")
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.children.size.should eq(4)
    call_text = "FileSourceProvider.new(\n      project_root: seed,\n      workspace_id: \"workspace\",\n      resolution_root_id: \"root\"\n    )"
    call_start = source.index("FileSourceProvider.new").not_nil!.to_i64
    call.span.start_byte.should eq(call_start)
    call.span.end_byte.should eq(call_start + call_text.bytesize.to_i64)
    proc_body_begin_rescue_text(result, call.span).should eq(call_text)

    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    proc_body_begin_rescue_text(result, receiver.span).should eq("FileSourceProvider")
    named = call.children[1..].map { |ref| tree.resolve(ref) }
    named.map(&.kind.named_argument?).should eq([true, true, true])
    named.map(&.name).should eq(["project_root", "workspace_id", "resolution_root_id"] of String?)
    named.each { |argument| tree.named_call_argument_member?(argument.ref).should be_true }
    named.map { |argument| proc_body_begin_rescue_text(result, argument.name_span.not_nil!) }
      .should eq(["project_root", "workspace_id", "resolution_root_id"])

    seed = tree.resolve(named.first.children.first)
    seed.kind.var?.should be_true
    seed.name.should eq("seed")
    proc_body_begin_rescue_text(result, seed.span).should eq("seed")
  end

  it "admits a root typed Proc with a direct named call and bound parameter value" do
    source = "->(seed : Int32) { FileSourceProvider.new(project_root: seed, workspace_id: \"workspace\", resolution_root_id: \"root\") }"
    result = proc_body_begin_rescue_parse(source, "standalone-proc-named-call")
    tree = proc_body_begin_rescue_tree!(result, "standalone-proc-named-call")
    proc_node = tree.nodes.find(&.kind.proc_literal?).not_nil!
    proc_children = proc_node.children.map { |ref| tree.resolve(ref) }
    proc_children.map(&.kind.proc_literal_parameter?).should eq([false, true, false])
    parameter = proc_children[1]
    parameter.name.should eq("seed")
    parameter.children.size.should eq(1)
    parameter_type = tree.resolve(parameter.children.first)
    parameter_type.kind.path?.should be_true
    proc_body_begin_rescue_text(result, parameter_type.span).should eq("Int32")

    body = proc_children.last
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("new")
    call.children.size.should eq(4)

    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    proc_body_begin_rescue_text(result, receiver.span).should eq("FileSourceProvider")

    named = call.children[1..].map { |ref| tree.resolve(ref) }
    named.map(&.kind.named_argument?).should eq([true, true, true])
    named.map(&.name).should eq(["project_root", "workspace_id", "resolution_root_id"] of String?)
    named.each { |argument| tree.named_call_argument_member?(argument.ref).should be_true }

    seed = tree.resolve(named.first.children.first)
    seed.kind.var?.should be_true
    seed.name.should eq("seed")
    proc_body_begin_rescue_text(result, seed.span).should eq("seed")
  end

  it "restores rescue-only names after Proc scope while keeping them ordered inside it" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        value = begin
          error
        rescue error : Fault
          error
        rescue later : OtherFault
          error
        end
        error
      }
      error
      CRYSTAL
    result = proc_body_begin_rescue_parse(source, "rescue-name-scope-restoration")
    tree = proc_body_begin_rescue_tree!(result, "rescue-name-scope-restoration")
    proc_body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    assignment = tree.resolve(proc_body.children.first)
    begin_node = tree.resolve(assignment.children.last)
    protected_node = tree.resolve(begin_node.children.first)
    protected_node.kind.call?.should be_true
    protected_node.call_form.should eq(AdamasV2::CallForm::Implicit)
    protected_node.name.should eq("error")
    tree.resolve(begin_node.children[1]).kind.rescue_arm?.should be_true
    tree.resolve(tree.resolve(begin_node.children[1]).children.last).kind.var?.should be_true
    tree.resolve(tree.resolve(begin_node.children[2]).children.last).kind.var?.should be_true
    tail = tree.resolve(proc_body.children.last)
    tail.kind.var?.should be_true
    tail.name.should eq("error")
    outside = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "error" &&
        proc_body_begin_rescue_text(result, node.span) == "error" && node.span.start_byte > proc_body.span.end_byte
    end.not_nil!
    outside.name_span.should_not be_nil
  end

  it "binds a rescue name that shadows its still-initializing assignment target" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        fresh = begin
          produce
        rescue fresh : Fault
          fresh
        end
        fresh
      }
      CRYSTAL

    result = proc_body_begin_rescue_parse(source, "rescue-binds-assignment-target")
    tree = proc_body_begin_rescue_tree!(result, "rescue-binds-assignment-target")
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("fresh")

    begin_node = tree.resolve(assignment.children.last)
    protected_call = tree.resolve(begin_node.children.first)
    protected_call.kind.call?.should be_true
    protected_call.call_form.should eq(AdamasV2::CallForm::Implicit)
    arm = tree.resolve(begin_node.children.last)
    arm.name.should eq("fresh")
    arm_body = tree.resolve(arm.children.last)
    arm_body.kind.var?.should be_true
    arm_body.name.should eq("fresh")
    after = tree.resolve(body.children.last)
    after.kind.var?.should be_true
    after.name.should eq("fresh")
  end

  it "binds a later rescue name only from its own arm onward" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        value = begin
          0
        rescue first : Fault
          0
        rescue value : Fault
          value
        end
        value
      }
      CRYSTAL

    result = proc_body_begin_rescue_parse(source, "later-rescue-binder")
    tree = proc_body_begin_rescue_tree!(result, "later-rescue-binder")
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.last).kind.to_s == "ExceptionHandler"
    end.not_nil!
    begin_node = tree.resolve(assignment.children.last)
    begin_node.children.size.should eq(3)
    first_arm = tree.resolve(begin_node.children[1])
    later_arm = tree.resolve(begin_node.children[2])
    first_arm.name.should eq("first")
    later_arm.name.should eq("value")
    tree.resolve(later_arm.children.last).kind.var?.should be_true
    tree.resolve(later_arm.children.last).name.should eq("value")
    tree.resolve(tree.nodes.find(&.kind.proc_literal_body?).not_nil!.children.last).kind.var?.should be_true

    invalid_source = <<-CRYSTAL
      ->(seed : Int32) {
        value = begin
          0
        rescue first : Fault
          value
        rescue value : Fault
          value
        end
        value
      }
      CRYSTAL
    rejected = proc_body_begin_rescue_parse(invalid_source, "later-binder-unavailable-earlier")
    rejected.status.should eq(AdamasV2::ParseStatus::Rejected), rejected.issue.try(&.message)
    rejected.tree.should be_nil
    rejected.root.should be_nil
    rejected.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "admits GenericApplication and IsAPredicate only on the exact protected and arm expression routes" do
    sources = [
      {"generic-protected", "->(seed : Int32) { value = begin\n  Array(Int32)\nrescue error : Fault\n  seed.is_a?(Int32)\nend }", "GenericApplication", "IsAPredicate"},
      {"predicate-protected", "->(seed : Int32) { value = begin\n  seed.is_a?(Int32)\nrescue error : Fault\n  Array(Int32)\nend }", "IsAPredicate", "GenericApplication"},
    ]

    sources.each do |entry|
      label, source, protected_kind, arm_kind = entry
      result = proc_body_begin_rescue_parse(source, label)
      tree = proc_body_begin_rescue_tree!(result, label)
      assignment = tree.nodes.find do |node|
        node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.last).kind.to_s == "ExceptionHandler"
      end.not_nil!
      begin_node = tree.resolve(assignment.children.last)
      tree.resolve(begin_node.children.first).kind.to_s.should eq(protected_kind)
      arm = tree.resolve(begin_node.children.last)
      arm.kind.rescue_arm?.should be_true
      tree.resolve(arm.children.last).kind.to_s.should eq(arm_kind)
    end
  end

  it "admits a source-owned GenericApplication in a named value inside Proc begin/rescue" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        result = begin
          FileSourceProvider.new(project_root: Array(Int32), workspace_id: "workspace", resolution_root_id: "root")
        rescue error : Fault
          error
        end
      }
      CRYSTAL
    result = proc_body_begin_rescue_parse(source, "generic-named-value")
    tree = proc_body_begin_rescue_tree!(result, "generic-named-value")

    proc_node = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_node.children.last)
    body.kind.proc_literal_body?.should be_true
    body.children.size.should eq(1)

    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    handler = tree.resolve(assignment.children.last)
    handler.kind.exception_handler?.should be_true
    handler.children.size.should eq(2)

    protected_call = tree.resolve(handler.children.first)
    protected_call.kind.call?.should be_true
    protected_call.name.should eq("new")
    protected_call.children.size.should eq(4)
    project_root = tree.resolve(protected_call.children[1])
    project_root.kind.named_argument?.should be_true
    project_root.name.should eq("project_root")
    project_root.children.size.should eq(1)

    generic = tree.resolve(project_root.children.first)
    generic.kind.generic_application?.should be_true
    generic_source = "Array(Int32)"
    generic_start = source.index(generic_source).not_nil!.to_i64
    generic.span.start_byte.should eq(generic_start)
    generic.span.end_byte.should eq(generic_start + generic_source.bytesize.to_i64)
    proc_body_begin_rescue_text(result, generic.span).should eq(generic_source)
    proc_body_begin_rescue_text(result, project_root.span).should eq("project_root: #{generic_source}")

    rescue_arm = tree.resolve(handler.children.last)
    rescue_arm.kind.rescue_arm?.should be_true
  end

  it "admits a source-owned IsAPredicate in a named argument value" do
    source = "->(seed : Int32) {\n  result = begin\n    FileSourceProvider.new(project_root: seed.is_a?(Int32), workspace_id: \"workspace\", resolution_root_id: \"root\")\n  rescue error : Fault\n    error\n  end\n}\n"
    result = proc_body_begin_rescue_parse(source, "predicate-named-value")
    tree = proc_body_begin_rescue_tree!(result, "predicate-named-value")
    predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    predicate_text = "seed.is_a?(Int32)"
    predicate_start = source.index(predicate_text).not_nil!.to_i64
    predicate.span.start_byte.should eq(predicate_start)
    predicate.span.end_byte.should eq(predicate_start + predicate_text.bytesize.to_i64)
    proc_body_begin_rescue_text(result, predicate.span).should eq(predicate_text)
    parent = tree.nodes.find do |node|
      node.kind.named_argument? && node.children.first? == predicate.ref
    end.not_nil!
    parent.name.should eq("project_root")
    parent.children.size.should eq(1)
    parent.children.first.should eq(predicate.ref)
    proc_body_begin_rescue_text(result, parent.span).should eq("project_root: #{predicate_text}")
  end

  it "authenticates Begin assignment ownership, rescue source bytes, and exact-source rebuilds" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        value = begin
          work
        rescue first : Fault | ArgumentError
          first
        rescue second : OtherFault
          second
        end
      }
      CRYSTAL
    result = proc_body_begin_rescue_parse(source, "begin-rescue-source-auth")
    tree = proc_body_begin_rescue_tree!(result, "begin-rescue-source-auth")

    # Rebuilding in a fresh arena and rebinding to an identical source revision
    # are controls: the forged cases below must fail for the intended proof.
    proc_body_begin_rescue_rebuild_tree(tree, "begin-rescue-rebuild-control") { |node| node }
    proc_body_begin_rescue_rebind_tree(tree, source, "begin-rescue-rebind-control")

    binder_start = source.index("first : Fault").not_nil!.to_i
    changed_source = proc_body_begin_rescue_replace_byte(source, binder_start, 'o')
    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebind_tree(tree, changed_source, "begin-rescue-renamed-binder")
    end
    error.message.not_nil!.should contain("RescueArm requires an exact rescue header, optional binder/type list, and one body")

    rescue_arm = tree.nodes.find(&.kind.rescue_arm?).not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebuild_tree(tree, "begin-rescue-forged-binder") do |node|
        if node.ref.index == rescue_arm.ref.index
          proc_body_begin_rescue_replace_node(node, "other", node.children)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("RescueArm requires an exact rescue header, optional binder/type list, and one body")

    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebuild_tree(tree, "begin-rescue-reordered-arms") do |node|
        if node.ref.index == begin_node.ref.index
          proc_body_begin_rescue_replace_node(node, node.name, [node.children.first] + node.children[1..].reverse)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")

    type_list = tree.nodes.find(&.kind.rescue_type_list?).not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebuild_tree(tree, "begin-rescue-reordered-types") do |node|
        if node.ref.index == type_list.ref.index
          proc_body_begin_rescue_replace_node(node, node.name, node.children.reverse)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")

    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.last).kind.to_s == "ExceptionHandler"
    end.not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebuild_tree(tree, "begin-rescue-assignment-slot-swap") do |node|
        if node.ref.index == assignment.ref.index
          proc_body_begin_rescue_replace_node(node, node.name, node.children.reverse)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")
  end

  it "keeps assignment RHS self-initialization visible before rescue binding, with a prebound control" do
    fresh_source = "->(seed : Int32) { fresh = begin\n  fresh\nrescue error : Fault\n  error\nend }"
    fresh = proc_body_begin_rescue_parse(fresh_source, "fresh-rhs-self-read")
    fresh.status.should eq(AdamasV2::ParseStatus::Rejected), fresh.issue.try(&.message)
    fresh.tree.should be_nil
    fresh.root.should be_nil
    fresh.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)

    prebound_source = <<-CRYSTAL
      ->(seed : Int32) {
        fresh = 1
        fresh = begin
          fresh
        rescue error : Fault
          error
        end
        fresh
      }
      CRYSTAL
    result = proc_body_begin_rescue_parse(prebound_source, "prebound-rhs-self-read")
    tree = proc_body_begin_rescue_tree!(result, "prebound-rhs-self-read")
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    assignment = tree.resolve(body.children[1])
    assignment.kind.assign?.should be_true
    begin_node = tree.resolve(assignment.children.last)
    protected_expression = tree.resolve(begin_node.children.first)
    protected_expression.kind.var?.should be_true
    protected_expression.name.should eq("fresh")
    after = tree.resolve(body.children.last)
    after.kind.var?.should be_true
    after.name.should eq("fresh")
  end

  it "replays bound-local classifications through protected and rescue expressions" do
    source = <<-CRYSTAL
      ->(seed : Int32) {
        value = 0
        value = begin
          value
        rescue value : Fault
          value
        end
        value
      }
      CRYSTAL
    result = proc_body_begin_rescue_parse(source, "begin-rescue-binding-forgery")
    tree = proc_body_begin_rescue_tree!(result, "begin-rescue-binding-forgery")
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.last).kind.to_s == "ExceptionHandler"
    end.not_nil!
    begin_node = tree.resolve(assignment.children.last)
    protected_read = tree.resolve(begin_node.children.first)
    protected_read.kind.var?.should be_true
    arm = tree.resolve(begin_node.children.last)
    arm_read = tree.resolve(arm.children.last)
    arm_read.kind.var?.should be_true

    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebuild_tree(tree, "begin-rescue-forged-bound-call") do |node|
        if node.ref.index == arm_read.ref.index
          # Keep the Call structurally source-valid so only binding replay rejects it.
          proc_body_begin_rescue_replace_classification(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            AdamasV2::CallForm::Implicit,
            node.name,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding:")

    unbound_source = <<-CRYSTAL
      ->(seed : Int32) {
        value = begin
          unbound
        rescue error : Fault
          error
        end
      }
      CRYSTAL
    unbound_result = proc_body_begin_rescue_parse(unbound_source, "begin-rescue-unbound-call-forgery")
    unbound_tree = proc_body_begin_rescue_tree!(unbound_result, "begin-rescue-unbound-call-forgery")
    unbound_call = unbound_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "unbound"
    end.not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_begin_rescue_rebuild_tree(unbound_tree, "begin-rescue-forged-unbound-var") do |node|
        if node.ref.index == unbound_call.ref.index
          proc_body_begin_rescue_replace_classification(
            node,
            AdamasV2::SyntaxNodeKind::Var,
            nil,
            node.name,
            nil
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding:")
  end

  it "admits source-valid expression-bodied rescue calls in methods and callbacks" do
    method_source = <<-CRYSTAL
      class ProcRescueMethodBoundary
        def run
          begin
            work
          rescue error : Fault
            raises error
          end
        end
      end
      CRYSTAL
    method_tree = proc_body_begin_rescue_tree!(
      proc_body_begin_rescue_parse(method_source, "method-expression-rescue"),
      "method-expression-rescue"
    )
    method_handler = method_tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    method_handler.children.size.should eq(2)
    method_arm = method_tree.resolve(method_handler.children[1])
    method_arm.kind.rescue_arm?.should be_true
    method_call = method_tree.resolve(method_arm.children.last)
    method_call.kind.call?.should be_true
    method_call.name.should eq("raises")
    method_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    method_call.children.size.should eq(1)
    method_argument = method_tree.resolve(method_call.children.first)
    method_argument.kind.var?.should be_true
    method_argument.name.should eq("error")

    callback_source = <<-CRYSTAL
      class ProcRescueCallbackBoundary
        def run
          clients.each do
            result = begin
              work
            rescue error : Fault
              raises error
            end
          end
        end
      end
      CRYSTAL
    callback_tree = proc_body_begin_rescue_tree!(
      proc_body_begin_rescue_parse(callback_source, "callback-expression-rescue"),
      "callback-expression-rescue"
    )
    callback_handler = callback_tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    callback_handler.children.size.should eq(2)
    callback_arm = callback_tree.resolve(callback_handler.children[1])
    callback_arm.kind.rescue_arm?.should be_true
    callback_call = callback_tree.resolve(callback_arm.children.last)
    callback_call.kind.call?.should be_true
    callback_call.name.should eq("raises")
    callback_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    callback_call.children.size.should eq(1)
    callback_argument = callback_tree.resolve(callback_call.children.first)
    callback_argument.kind.var?.should be_true
    callback_argument.name.should eq("error")
  end

  it "admits source-valid ordinary calls in method and callback rescue bodies" do
    method_source = <<-CRYSTAL
      class ProcBeginLegacyReturnOwner
        def run
          begin
            work
          rescue error : Fault
            return
          end
        end
      end
      CRYSTAL
    callback_source = <<-CRYSTAL
      class ProcBeginLegacyCallbackReturnOwner
        def run
          clients.each do
            result = begin
              work
            rescue error : Fault
              return
            end
          end
        end
      end
      CRYSTAL
    sources = [{"method", method_source}, {"callback", callback_source}]

    sources.each do |entry|
      label, source = entry
      result = proc_body_begin_rescue_parse(source, "common-#{label}-return-control")
      tree = proc_body_begin_rescue_tree!(result, "common-#{label}-return-control")
      proc_body_begin_rescue_rebuild_tree(tree, "common-#{label}-return-rebuild") { |node| node }
      proc_body_begin_rescue_rebind_tree(tree, source, "common-#{label}-return-rebind")

      mutated_source = proc_body_begin_rescue_replace_text(source, "return", "worker")
      source_result = proc_body_begin_rescue_parse(mutated_source, "common-#{label}-ordinary-call-source")
      source_tree = proc_body_begin_rescue_tree!(
        source_result,
        "common-#{label}-ordinary-call-source"
      )
      source_call = source_tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "worker"
      end.not_nil!
      proc_body_begin_rescue_text(source_result, source_call.span).should eq("worker")

      rebound_tree = proc_body_begin_rescue_rebind_tree_with(
        tree,
        mutated_source,
        "common-#{label}-ordinary-call-rebind"
      ) do |node|
        if node.kind.return?
          proc_body_begin_rescue_replace_classification(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            AdamasV2::CallForm::Implicit,
            "worker",
            node.span
          )
        else
          node
        end
      end

      {source_tree, rebound_tree}.each do |valid_tree|
        handler = valid_tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
        handler.children.size.should eq(2)
        arm = valid_tree.resolve(handler.children.last)
        body = valid_tree.resolve(arm.children.last)
        body.kind.call?.should be_true
        body.call_form.should eq(AdamasV2::CallForm::Implicit)
        body.name.should eq("worker")
      end
    end
  end
end
