require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def proc_predicate_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-predicate-call", "mem://proc-predicate-call/#{label}", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_predicate_binding_copy(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  name : String? = node.name,
  children : Array(AdamasV2::NodeRef) = node.children,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    name,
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
    node.external_parameter_name,
    node.float_literal,
    regex_options: node.regex_options,
  )
end

describe "Proc body implicit predicate calls" do
  {"ready?", "commit!"}.each do |call_name|
    it "preserves the exact source-owned implicit Call for #{call_name}" do
      source = "-> { #{call_name} }"
      result = proc_predicate_binding_parse(source, call_name)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      call = tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == call_name
      end.not_nil!
      call.children.should be_empty
      call.name_span.should eq(call.span)
      call.span.start_byte.should eq(source.index(call_name).not_nil!.to_i64)
      String.new(result.revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i]).should eq(call_name)
    end
  end

  it "rejects a malformed forged call name while keeping bound locals classified as Vars" do
    source = "-> { ready? }"
    result = proc_predicate_binding_parse(source, "forged-name")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "ready?" }.not_nil!

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-malformed-call-name") do |node|
        if node.ref == call.ref
          proc_predicate_binding_copy(node, name: "ready??")
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty

    bound_source = "->(ready : Bool) { ready }"
    bound_result = proc_predicate_binding_parse(bound_source, "bound-local-control")
    bound_result.status.should eq(AdamasV2::ParseStatus::Complete), bound_result.issue.try(&.message)
    bound_tree = bound_result.tree.not_nil!
    local = bound_tree.nodes.find { |node| node.kind.var? && node.name == "ready" }.not_nil!

    bound_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(bound_tree, "forged-bound-local-call") do |node|
        if node.ref == local.ref
          proc_predicate_binding_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::Call,
            children: [] of AdamasV2::NodeRef,
            call_form: AdamasV2::CallForm::Implicit,
            name_span: node.span,
          )
        else
          node
        end
      end
    end
    bound_error.message.not_nil!.should contain("implicit Call for bound local ready must be a Var")
  end
end
