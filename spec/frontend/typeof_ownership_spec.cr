require "spec"
require "set"
require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def typeof_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typeof-ownership", "mem://typeof-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def typeof_ownership_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = typeof_ownership_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.tree.not_nil!
end

private def typeof_ownership_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    node.name,
    node.value,
    children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end

private def typeof_ownership_shift_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte + delta, span.end_byte + delta)
end

private def typeof_ownership_shifted_node(
  node : AdamasV2::SyntaxNode,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SyntaxNode
  external_name = node.external_parameter_name.try do |metadata|
    AdamasV2::ExternalParameterNameMetadata.new(
      metadata.name,
      typeof_ownership_shift_span(metadata.span, revision, delta)
    )
  end
  block_parameters = node.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(
      parameter.name,
      typeof_ownership_shift_span(parameter.name_span, revision, delta)
    )
  end
  layout = node.multi_assignment_layout.try do |value|
    AdamasV2::MultiAssignmentLayout.new(
      value.target_count,
      typeof_ownership_shift_span(value.assignment_span, revision, delta)
    )
  end
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    typeof_ownership_shift_span(node.span, revision, delta),
    node.name,
    node.value,
    node.children,
    node.call_form,
    node.name_span.try { |span| typeof_ownership_shift_span(span, revision, delta) },
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span.try { |span| typeof_ownership_shift_span(span, revision, delta) },
    node.integer_literal,
    block_parameters,
    node.header_span.try { |span| typeof_ownership_shift_span(span, revision, delta) },
    layout,
    external_parameter_name: external_name,
    float_literal: node.float_literal
  )
end

private def typeof_ownership_subtree_refs(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef) : Set(AdamasV2::NodeRef)
  refs = Set(AdamasV2::NodeRef).new
  pending = [root]
  until pending.empty?
    ref = pending.pop
    next unless refs.add?(ref)
    tree.resolve(ref).children.each { |child| pending << child }
  end
  refs
end

private def typeof_ownership_node(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  nodes = tree.nodes.select { |node| node.kind.to_s == "TypeOf" }
  nodes.size.should eq(1)
  nodes.first
end

describe "typeof source ownership" do
  it "rejects a TypeOf subtree transplanted onto identical keyword bytes in comments and strings" do
    source = <<-CR
      typeof(hidden_call())
      # typeof(hidden_call())
      "typeof(hidden_call())"
    CR
    tree = typeof_ownership_complete!(source, "typeof-decoys")
    wrapper = typeof_ownership_node(tree)
    refs = typeof_ownership_subtree_refs(tree, wrapper.ref)
    targets = [
      source.index("# typeof").not_nil!.to_i64 + 2_i64,
      source.index("\"typeof").not_nil!.to_i64 + 1_i64,
    ]

    targets.each_with_index do |target, index|
      delta = target - wrapper.span.start_byte
      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, wrapper.ref, "typeof-decoy-#{index}") do |node|
          refs.includes?(node.ref) ? typeof_ownership_shifted_node(node, tree.revision, delta) : node
        end
      end
      error.message.not_nil!.should contain("TypeOf requires an exact source-owned typeof(...) frame and ordered operands")
    end
  end

  it "rejects a TypeOf span that borrows the closing parenthesis from a later occurrence" do
    source = "typeof(first())\ntypeof(second())\n"
    tree = typeof_ownership_complete!(source, "typeof-borrowed-close")
    wrappers = tree.nodes.select { |node| node.kind.to_s == "TypeOf" }.sort_by(&.span.start_byte)
    wrappers.size.should eq(2)
    first, second = wrappers
    borrowed = AdamasV2::SourceSpan.new(tree.revision, first.span.start_byte, second.span.end_byte)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, first.ref, "typeof-borrowed-close") do |node|
        node.ref == first.ref ? typeof_ownership_copy(node, span: borrowed) : node
      end
    end
    error.message.not_nil!.should contain("TypeOf requires an exact source-owned typeof(...) frame and ordered operands")
  end

  it "rejects omitted or reordered operands even when their spans remain source-valid" do
    source = "typeof(first(), second())\n"
    tree = typeof_ownership_complete!(source, "typeof-operand-order")
    wrapper = typeof_ownership_node(tree)
    wrapper.children.size.should eq(2)

    [wrapper.children[0...1], wrapper.children.reverse].each_with_index do |children, index|
      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "typeof-operand-order-#{index}") do |node|
          node.ref == wrapper.ref ? typeof_ownership_copy(node, children: children) : node
        end
      end
      if index == 0
        error.message.not_nil!.should contain("TypeOf requires an exact source-owned typeof(...) frame and ordered operands")
      else
        error.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")
      end
    end
  end

  it "authenticates copied local bindings inside TypeOf type slots and restores sibling scope" do
    cases = [
      {
        "nominal-type-slot",
        "class Scope\n  item : typeof(local = 1, local)\n  local\nend\n",
      },
      {
        "method-type-slot",
        "def method_scope\n  item : typeof(local = 1, local)\n  local\nend\n",
      },
      {
        "proc-type-slot",
        "callback = ->(seed : Int32) {\n  item : typeof(self, local = 1, local)\n  local\n}\n",
      },
    ]

    cases.each do |label, source|
      tree = typeof_ownership_complete!(source, "typeof-binding-#{label}")
      wrapper = typeof_ownership_node(tree)
      operands = wrapper.children.map { |ref| tree.resolve(ref) }
      is_proc = label == "proc-type-slot"
      operands.size.should eq(is_proc ? 3 : 2), label
      if is_proc
        operands.first.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
        operands.first.name.should eq("self"), label
        operands[1].kind.should eq(AdamasV2::SyntaxNodeKind::Assign), label
      else
        operands.first.kind.should eq(AdamasV2::SyntaxNodeKind::Assign), label
      end
      bound_read = operands.last
      bound_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      bound_read.name.should eq("local"), label
      sibling_read = tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit &&
          node.name == "local" && node.span.start_byte > wrapper.span.end_byte
      end
      sibling_read.should_not be_nil, label

      inside_as_call = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "typeof-bound-read-as-call-#{label}") do |node|
          if node.ref == bound_read.ref
            typeof_ownership_copy(
              node,
              kind: AdamasV2::SyntaxNodeKind::Call,
              call_form: AdamasV2::CallForm::Implicit,
              name_span: node.span
            )
          else
            node
          end
        end
      end
      inside_as_call.message.not_nil!.should contain("bound local local")

      # Existing method-body replay does not authenticate ordinary sibling
      # Call/Var classification; keep the inverse graft to strict scopes.
      unless label == "method-type-slot"
        sibling_as_var = nil.as(ArgumentError?)
        begin
          SyntaxTreeMutationHelpers.rebase_reachable(tree, "typeof-unbound-sibling-as-var-#{label}") do |node|
            if node.ref == sibling_read.not_nil!.ref
              typeof_ownership_copy(
                node,
                kind: AdamasV2::SyntaxNodeKind::Var,
                call_form: nil,
                name_span: nil
              )
            else
              node
            end
          end
        rescue error : ArgumentError
          sibling_as_var = error
        end
        sibling_as_var.should_not be_nil, "#{label}: Call→Var sibling graft must be rejected"
        sibling_as_var.not_nil!.message.not_nil!.should contain("unbound local local")
      end
    end
  end
end
