require "../spec_helper"

private def is_a_postfix_call_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("is-a-postfix-call-block", "mem://is-a-postfix-call-block/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def is_a_postfix_descendant?(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef, target : AdamasV2::NodeRef) : Bool
  pending = [root.index.to_i32]
  seen = Array(Bool).new(tree.nodes.size, false)
  until pending.empty?
    index = pending.pop
    next if seen[index]
    seen[index] = true
    node = tree.nodes[index]
    return true if node.ref == target
    node.children.each { |child| pending << child.index.to_i32 }
  end
  false
end

private def is_a_postfix_block_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = is_a_postfix_call_block_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

module AdamasV2
  class IsAPostfixCallBlockOwnerProbe
    def self.expression_consumed_end(tree : SyntaxTree, node_ref : NodeRef) : Int64?
      node = tree.resolve(node_ref)
      SyntaxSourceLayout.new(tree.revision).expression_consumed_end(node, tree.nodes)
    end

    def self.first_unadmitted(
      revision : SourceRevision,
      nodes : Array(SyntaxNode),
      root : NodeRef,
      brace_routes : Array(Bool),
      _common_routes : Array(Bool),
    ) : SyntaxNode?
      IsAPredicateOwnershipValidator.new(
        revision, nodes, root, brace_routes, _common_routes
      ).first_unadmitted
    end

    def self.call_block_route_masks(tree : SyntaxTree) : {Array(Bool), Array(Bool)}
      parents = Array(Int32).new(tree.nodes.size, -1)
      tree.nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end
      owner = CallBlockOwnerValidator.new(
        tree.revision,
        tree.nodes,
        tree.root,
        CallBlockSourceShapeValidator.new(tree.revision, SyntaxSourceLayout.new(tree.revision), tree.nodes)
      )
      brace_routes = owner.validate_ownership!(parents)
      {brace_routes, owner.common_owner_route_mask}
    end

    def self.rehome_with_control_token(
      tree : SyntaxTree,
      source : String,
    ) : {SourceRevision, Array(SyntaxNode)}
      revision = SourceRevision.capture(tree.revision.unit, source.to_slice)
      nodes = tree.nodes.map do |node|
        span = SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
        rehome_span = ->(item : SourceSpan?) do
          item.try { |value| SourceSpan.new(revision, value.start_byte, value.end_byte) }
        end
        parameters = node.block_parameters.map do |parameter|
          BlockParameterMetadata.new(parameter.name, rehome_span.call(parameter.name_span).not_nil!)
        end
        SyntaxNode.new(
          node.ref, node.kind, span, node.name, node.value, node.children,
          node.call_form, rehome_span.call(node.name_span), node.path_is_absolute,
          node.is_struct, node.is_abstract, node.visibility, rehome_span.call(node.end_span),
          node.integer_literal, parameters, rehome_span.call(node.header_span),
          node.multi_assignment_layout, node.external_parameter_name
        )
      end
      {revision, nodes}
    end
  end
end

describe "IsAPredicate ownership in common CallWithBlock postfix conditions" do
  it "admits source-authenticated postfix if and unless conditions in do/end blocks" do
    {
      {"if", "consume do\n  act if value.is_a?(Item)\nend", AdamasV2::SyntaxNodeKind::If},
      {"unless", "consume do\n  act unless value.is_a?(Item)\nend", AdamasV2::SyntaxNodeKind::Unless},
    }.each do |label, body, expected_kind|
      source = "class IsAPostfixCallBlockProbe\n  def check(value)\n    #{body}\n  end\nend\n"
      tree = is_a_postfix_block_complete!(source, "do-end-#{label}")
      predicates = tree.nodes.select(&.kind.is_a_predicate?)
      predicates.size.should eq(1)
      predicate = predicates.first
      control = tree.nodes.find { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless) }.not_nil!
      control.kind.should eq(expected_kind)
      control.children.size.should eq(3)
      is_a_postfix_descendant?(tree, control.children[0], predicate.ref).should be_true
      block = tree.nodes.find(&.kind.block?).not_nil!
      block.children.should contain(control.ref)
      wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
      wrapper.children.size.should eq(2)
      wrapper.children[1].should eq(block.ref)
      tree.resolve(wrapper.children[0]).name.should eq("consume")
    end
  end

  it "admits an IsA nested through mixed And/Or condition nodes" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value, ready, other)\n" +
             "    consume do\n      act if ready && value.is_a?(Item) || other\n    end\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "mixed-and-or-condition")
    predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    is_a_postfix_descendant?(tree, condition.ref, predicate.ref).should be_true
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.should contain(control.ref)
  end

  it "admits a direct postfix statement among multiple do/end block statements" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume do\n      prepare\n      act if value.is_a?(Item)\n      finish\n    end\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "multi-statement-do-end")
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    control = tree.nodes.find(&.kind.if?).not_nil!
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.size.should eq(3)
    block.children[1].should eq(control.ref)
    is_a_postfix_descendant?(tree, control.children[0], predicate.ref).should be_true
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.last.should eq(block.ref)
    tree.resolve(wrapper.children[0]).name.should eq("consume")
  end

  it "preserves the V51 loop break-unless condition through its common block owner" do
    source = "class IsAPostfixCallBlockProbe\n  def skip_argument_layout\n" +
             "    loop do\n      item = next_item\n" +
             "      break unless item.is_a?(ParseTrivia) && item.kind.newline?\n" +
             "      consume\n    end\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "v51-loop-break-unless")
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    control = tree.nodes.find(&.kind.unless?).not_nil!
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    is_a_postfix_descendant?(tree, condition.ref, predicate.ref).should be_true
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.size.should eq(3)
    block.children[1].should eq(control.ref)
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.last.should eq(block.ref)
    tree.resolve(wrapper.children[0]).name.should eq("loop")
  end

  it "authenticates a postfix condition after an adjacent transfer payload delimiter" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    loop do\n      break(1) unless value.is_a?(Item)\n    end\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "consumed-break-payload-delimiter")
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    transfer = tree.nodes.find(&.kind.break?).not_nil!
    consumed_end = AdamasV2::IsAPostfixCallBlockOwnerProbe
      .expression_consumed_end(tree, transfer.ref).not_nil!
    consumed_end.should eq(transfer.span.end_byte + 1)
    control = tree.nodes.find(&.kind.unless?).not_nil!
    is_a_postfix_descendant?(tree, control.children[0], predicate.ref).should be_true
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.should contain(control.ref)
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    tree.resolve(wrapper.children[0]).name.should eq("loop")
  end

  it "preserves the historical brace route for a nested postfix control" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume { result = (act if value.is_a?(Item)) }\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "brace-nested-postfix-control")
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children[0]).name.should eq("consume")
    is_a_postfix_descendant?(tree, wrapper.children[1], predicate.ref).should be_true
  end

  it "keeps a direct IsA block statement tree-free Unsupported" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume do\n      value.is_a?(Item)\n    end\n  end\nend\n"
    result = is_a_postfix_call_block_parse(source, "direct-is-a-do-end")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "rejects IsA in a postfix condition when that control is nested in another statement" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume do\n      result = (act if value.is_a?(Item))\n    end\n  end\nend\n"
    result = is_a_postfix_call_block_parse(source, "nested-postfix-control")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should contain("IsAPredicate is outside an admitted expression/type owner")
    predicate_start = source.index("value.is_a?(Item)").not_nil!.to_i64
    issue.range.start_byte.should eq(predicate_start)
    issue.range.end_byte.should eq(predicate_start + "value.is_a?(Item)".bytesize.to_i64)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "rejects a source-forged postfix keyword even when the CallWithBlock route is supplied" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume { act if value.is_a?(Item) }\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "brace-source-forgery-base")
    brace_routes, common_routes = AdamasV2::IsAPostfixCallBlockOwnerProbe.call_block_route_masks(tree)
    brace_routes.any?.should be_true
    common_routes.any?.should be_true
    AdamasV2::IsAPostfixCallBlockOwnerProbe.first_unadmitted(
      tree.revision, tree.nodes, tree.root, brace_routes, common_routes
    ).should be_nil
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    tree.resolve(wrapper.children[0]).name.should eq("consume")

    forged_source = source.sub(" if ", " xx ")
    forged_source.bytesize.should eq(source.bytesize)
    revision, forged_nodes = AdamasV2::IsAPostfixCallBlockOwnerProbe.rehome_with_control_token(
      tree, forged_source
    )
    offender = AdamasV2::IsAPostfixCallBlockOwnerProbe.first_unadmitted(
      revision, forged_nodes, tree.root, brace_routes, common_routes
    )
    offender.should_not be_nil
    offender.not_nil!.kind.should eq(AdamasV2::SyntaxNodeKind::IsAPredicate)
  end
end
