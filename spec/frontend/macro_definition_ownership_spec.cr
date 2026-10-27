require "spec"
require "set"
require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def macro_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-definition-ownership", "mem://macro-definition-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def macro_ownership_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = macro_ownership_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.tree.not_nil!
end

private def macro_ownership_copy(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef = node.ref,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  external_parameter_name : AdamasV2::ExternalParameterNameMetadata? = node.external_parameter_name,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  multi_assignment_layout : AdamasV2::MultiAssignmentLayout? = node.multi_assignment_layout,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref,
    kind,
    span,
    name,
    value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    block_parameters,
    header_span,
    multi_assignment_layout,
    external_parameter_name: external_parameter_name,
    float_literal: node.float_literal
  )
end

private def macro_ownership_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte + delta, span.end_byte + delta)
end

private def macro_ownership_shifted_node(
  node : AdamasV2::SyntaxNode,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SyntaxNode
  external_name = node.external_parameter_name.try do |metadata|
    AdamasV2::ExternalParameterNameMetadata.new(
      metadata.name,
      macro_ownership_shift_span(metadata.span, revision, delta)
    )
  end
  block_parameters = node.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(
      parameter.name,
      macro_ownership_shift_span(parameter.name_span, revision, delta)
    )
  end
  layout = node.multi_assignment_layout.try do |value|
    AdamasV2::MultiAssignmentLayout.new(
      value.target_count,
      macro_ownership_shift_span(value.assignment_span, revision, delta)
    )
  end
  macro_ownership_copy(
    node,
    span: macro_ownership_shift_span(node.span, revision, delta),
    name_span: node.name_span.try { |value| macro_ownership_shift_span(value, revision, delta) },
    end_span: node.end_span.try { |value| macro_ownership_shift_span(value, revision, delta) },
    header_span: node.header_span.try { |value| macro_ownership_shift_span(value, revision, delta) },
    external_parameter_name: external_name,
    block_parameters: block_parameters,
    multi_assignment_layout: layout
  )
end

private def macro_ownership_subtree_refs(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef) : Set(AdamasV2::NodeRef)
  refs = Set(AdamasV2::NodeRef).new
  pending = [root]
  until pending.empty?
    ref = pending.pop
    next unless refs.add?(ref)
    tree.resolve(ref).children.each { |child| pending << child }
  end
  refs
end

private def macro_ownership_macro!(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  matches = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroDef }
  matches.size.should eq(1)
  matches.first
end

private def macro_ownership_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroVar }
end

private def macro_ownership_quoted_variable_claim(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  macro_node = macro_ownership_macro!(tree)
  body = tree.resolve(macro_node.children[1])
  quoted_text = body.children.map { |ref| tree.resolve(ref) }.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText &&
      source[node.span.start_byte.to_i...node.span.end_byte.to_i] == "\"%buffer\""
  end.not_nil!

  variable_start = source.index("%buffer", quoted_text.span.start_byte.to_i).not_nil!.to_i64
  variable_end = variable_start + "%buffer".bytesize
  prefix_span = AdamasV2::SourceSpan.new(tree.revision, quoted_text.span.start_byte, variable_start)
  variable_span = AdamasV2::SourceSpan.new(tree.revision, variable_start, variable_end)
  name_span = AdamasV2::SourceSpan.new(tree.revision, variable_start + 1, variable_end)
  suffix_span = AdamasV2::SourceSpan.new(tree.revision, variable_end, quoted_text.span.end_byte)

  original_nodes = tree.nodes
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  remapped = Hash(Int64, AdamasV2::NodeRef).new
  original_nodes.each_with_index do |node, index|
    inserted_after_text = node.ref.index > quoted_text.ref.index
    offset = inserted_after_text ? 2_i64 : 0_i64
    remapped[node.ref.index] = AdamasV2::NodeRef.new(arena, node.ref.index + offset)
  end
  variable_ref = AdamasV2::NodeRef.new(arena, quoted_text.ref.index + 1)
  suffix_ref = AdamasV2::NodeRef.new(arena, quoted_text.ref.index + 2)

  variable = macro_ownership_copy(
    quoted_text,
    ref: variable_ref,
    kind: AdamasV2::SyntaxNodeKind::MacroVar,
    span: variable_span,
    name: "buffer",
    value: nil,
    children: [] of AdamasV2::NodeRef,
    name_span: name_span,
    end_span: nil
  )
  suffix = macro_ownership_copy(
    quoted_text,
    ref: suffix_ref,
    span: suffix_span
  )

  rebuilt = [] of AdamasV2::SyntaxNode
  original_nodes.each do |node|
    children = [] of AdamasV2::NodeRef
    node.children.each do |child|
      if node.ref == body.ref && child == quoted_text.ref
        children << remapped.fetch(child.index) { raise "missing remapped child" }
        children << variable_ref
        children << suffix_ref
      else
        children << remapped.fetch(child.index) { raise "missing remapped child" }
      end
    end
    ref = remapped.fetch(node.ref.index) { raise "missing remapped node" }
    if node.ref == quoted_text.ref
      rebuilt << macro_ownership_copy(node, ref: ref, span: prefix_span)
      rebuilt << variable
      rebuilt << suffix
    else
      rebuilt << macro_ownership_copy(node, ref: ref, children: children)
    end
  end

  root = remapped.fetch(tree.root.index) { raise "missing remapped root" }
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, rebuilt)
end

describe "macro declaration source ownership" do
  it "rejects dropped or duplicated template intervals" do
    source = "macro intervals(value)\n  literal\n  {{value}}\n  trailing\nend\n"
    tree = macro_ownership_complete!(source, "template-intervals")
    macro_node = macro_ownership_macro!(tree)
    body = tree.resolve(macro_node.children[1])
    text = body.children.map { |ref| tree.resolve(ref) }
      .find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }.not_nil!
    output = body.children.map { |ref| tree.resolve(ref) }
      .find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }.not_nil!

    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "unchanged-template-rebase") { |node| node }
    unchanged_macro = macro_ownership_macro!(unchanged)
    unchanged_macro.name.should be_nil
    unchanged.resolve(unchanged_macro.children[0]).name.should eq("intervals")
    unchanged.resolve(unchanged_macro.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "drop-template-text") do |node|
        if node.ref == body.ref
          macro_ownership_copy(node, children: node.children.reject { |ref| ref == text.ref })
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "duplicate-template-output") do |node|
        if node.ref == body.ref
          macro_ownership_copy(node, children: node.children + [output.ref])
        else
          node
        end
      end
    end
  end

  it "rejects a complete macro subtree rebased onto identical bytes inside a comment" do
    source = <<-CR
      # macro copied(value) {{value}} end
      macro copied(value) {{value}} end
    CR
    tree = macro_ownership_complete!(source, "comment-transplant")
    macro_node = macro_ownership_macro!(tree)
    fake_start = source.index("# macro copied").not_nil!.to_i64 + 2
    delta = fake_start - macro_node.span.start_byte
    refs = macro_ownership_subtree_refs(tree, macro_node.ref)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-in-comment") do |node|
        refs.includes?(node.ref) ? macro_ownership_shifted_node(node, tree.revision, delta) : node
      end
    end
    error.message.to_s.downcase.should contain("macro")
  end

  it "rejects a macro subtree grafted under an ordinary method body string" do
    source = <<-CR
      module Probe
        macro grafted() literal end

        def host
          "macro grafted() literal end"
        end
      end
    CR
    tree = macro_ownership_complete!(source, "method-string-graft")
    macro_node = macro_ownership_macro!(tree)
    macro_node.kind.should eq(AdamasV2::SyntaxNodeKind::MacroDef)
    macro_signature = tree.resolve(macro_node.children[0])
    macro_signature.name.should eq("grafted")
    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "unchanged-method-string-graft") { |node| node }
    macro_ownership_macro!(unchanged).name.should be_nil
    host = tree.nodes.find { |node| node.kind.method_def? && node.name == "host" }.not_nil!
    method_body = tree.resolve(host.children.last)
    string = method_body.children.map { |ref| tree.resolve(ref) }
      .find(&.kind.string_literal?).not_nil!
    target_start = source.index("macro grafted", string.span.start_byte.to_i).not_nil!.to_i64
    delta = target_start - macro_node.span.start_byte
    macro_parent = tree.nodes.find { |node| node.children.includes?(macro_node.ref) }.not_nil!
    refs = macro_ownership_subtree_refs(tree, macro_node.ref)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "method-body-macro-graft") do |node|
        if node.ref == method_body.ref
          children = node.children.map { |ref| ref == string.ref ? macro_node.ref : ref }
          macro_ownership_copy(node, children: children)
        elsif node.ref == macro_parent.ref
          macro_ownership_copy(node, children: node.children.reject { |ref| ref == macro_node.ref })
        elsif refs.includes?(node.ref)
          macro_ownership_shifted_node(node, tree.revision, delta)
        else
          node
        end
      end
    end
  end

  it "does not let a forged end skip the first macro terminator to a later sibling end" do
    source = "module Probe\n  macro sample\n    {{1}}\n  end\n  def later\n    2\n  end\nend\n"
    tree = macro_ownership_complete!(source, "outer-end-steering")
    macro_node = macro_ownership_macro!(tree)
    template = tree.resolve(macro_node.children[1])
    later = tree.nodes.find { |node| node.kind.method_def? && node.name == "later" }.not_nil!
    later_end = later.end_span.not_nil!
    last_text = template.children.map { |ref| tree.resolve(ref) }
      .find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText && node.span.end_byte == macro_node.end_span.not_nil!.start_byte }.not_nil!
    extended_template = AdamasV2::SourceSpan.new(tree.revision, template.span.start_byte, later_end.start_byte)
    extended_text = AdamasV2::SourceSpan.new(tree.revision, last_text.span.start_byte, later_end.start_byte)
    extended_macro = AdamasV2::SourceSpan.new(tree.revision, macro_node.span.start_byte, later_end.end_byte)
    macro_parent = tree.nodes.find { |node| node.children.includes?(macro_node.ref) }.not_nil!
    macro_parent.children.should contain(later.ref)

    valid_rebase = SyntaxTreeMutationHelpers.rebase_reachable(tree, "valid-macro-end-rebase") { |node| node }
    macro_ownership_macro!(valid_rebase).end_span.should eq(macro_node.end_span)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "steer-macro-end-to-later-sibling-end") do |node|
        if node.ref == macro_parent.ref
          macro_ownership_copy(node, children: node.children.reject { |ref| ref == later.ref })
        elsif node.ref == macro_node.ref
          macro_ownership_copy(node, span: extended_macro, end_span: later_end)
        elsif node.ref == template.ref
          macro_ownership_copy(node, span: extended_template)
        elsif node.ref == last_text.ref
          macro_ownership_copy(node, span: extended_text)
        else
          node
        end
      end
    end
    error.message.to_s.downcase.should contain("macro")
  end

  it "authenticates the entire macro-variable name token" do
    source = "macro copy(bufferExtra)\n%bufferExtra\nend\n"
    tree = macro_ownership_complete!(source, "macro-variable-name-endpoint")
    variable = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroVar }.not_nil!
    variable.name.should eq("bufferExtra")
    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-name-valid-rebase") { |node| node }
    unchanged.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroVar && node.name == "bufferExtra" }.should be_true

    prefix_end = variable.name_span.not_nil!.start_byte + "buffer".bytesize
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-name-prefix-forgery") do |node|
        if node.ref == variable.ref
          macro_ownership_copy(
            node,
            name: "buffer",
            name_span: AdamasV2::SourceSpan.new(tree.revision, variable.name_span.not_nil!.start_byte, prefix_end)
          )
        else
          node
        end
      end
    end
  end

  it "does not replay a variable marker from quoted raw macro text" do
    source = "macro copy(buffer)\n{{1}}\"%buffer\"{{2}}\nend\n"
    tree = macro_ownership_complete!(source, "macro-variable-quoted-context")
    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-quoted-context-valid-rebase") { |node| node }
    macro_ownership_macro!(unchanged)

    error = expect_raises(ArgumentError) do
      macro_ownership_quoted_variable_claim(tree, source, "macro-variable-quoted-context-forgery")
    end
    error.message.to_s.downcase.should contain("macrovar")
  end

  it "rejects omission or text relabelling of an authored macro variable" do
    source = "macro copy(buffer)\n%buffer\nend\n"
    tree = macro_ownership_complete!(source, "macro-variable-omission")
    macro_node = macro_ownership_macro!(tree)
    body = tree.resolve(macro_node.children[1])
    variable = macro_ownership_nodes(tree).first
    text = body.children.map { |ref| tree.resolve(ref) }
      .find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }.not_nil!

    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-ownership-valid-rebase") { |node| node }
    unchanged.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroVar }.should be_true

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-omitted") do |node|
        if node.ref == body.ref
          macro_ownership_copy(node, children: node.children.reject { |ref| ref == variable.ref })
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-relabelled-as-text") do |node|
        if node.ref == variable.ref
          macro_ownership_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::MacroTemplateText,
            name: nil,
            value: source[variable.span.start_byte.to_i...variable.span.end_byte.to_i],
            name_span: nil
          )
        else
          node
        end
      end
    end
    text.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateText)
  end

  it "binds index children and the closing brace to the source-authored macro variable" do
    source = "macro copy(buffer)\n%buffer{0, 1}\nend\n"
    tree = macro_ownership_complete!(source, "macro-variable-index-ownership")
    variable = macro_ownership_nodes(tree).first
    variable.children.size.should eq(2)
    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-index-valid-rebase") { |node| node }
    unchanged.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroVar }.not_nil!.end_span.should eq(variable.end_span)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-index-order-forgery") do |node|
        if node.ref == variable.ref
          macro_ownership_copy(node, children: node.children.reverse)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-index-child-omission") do |node|
        if node.ref == variable.ref
          macro_ownership_copy(node, children: node.children[0, 1])
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "macro-variable-index-close-forgery") do |node|
        if node.ref == variable.ref
          macro_ownership_copy(node, end_span: nil)
        else
          node
        end
      end
    end
  end
end
