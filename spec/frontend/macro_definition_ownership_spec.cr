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
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  external_parameter_name : AdamasV2::ExternalParameterNameMetadata? = node.external_parameter_name,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  multi_assignment_layout : AdamasV2::MultiAssignmentLayout? = node.multi_assignment_layout,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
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
end
