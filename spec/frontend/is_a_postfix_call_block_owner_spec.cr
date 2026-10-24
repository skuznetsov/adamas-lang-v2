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
  class IsAPostfixSourceGeometryProbe
    def self.expression_consumed_end(tree : SyntaxTree, node_ref : NodeRef) : Int64?
      node = tree.resolve(node_ref)
      SyntaxSourceLayout.new(tree.revision).expression_consumed_end(node, tree.nodes)
    end

    def self.rehome_tree(
      tree : SyntaxTree,
      source : String,
    ) : SyntaxTree
      revision = SourceRevision.capture(tree.revision.unit, source.to_slice)
      arena = ArenaId.create(revision, "is-a-postfix-source-geometry-probe")
      remap_ref = ->(ref : NodeRef) { NodeRef.new(arena, ref.index) }
      nodes = tree.nodes.map do |node|
        span = SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
        rehome_span = ->(item : SourceSpan?) do
          item.try { |value| SourceSpan.new(revision, value.start_byte, value.end_byte) }
        end
        parameters = node.block_parameters.map do |parameter|
          BlockParameterMetadata.new(parameter.name, rehome_span.call(parameter.name_span).not_nil!)
        end
        multi_assignment = node.multi_assignment_layout.try do |layout|
          MultiAssignmentLayout.new(layout.target_count, rehome_span.call(layout.assignment_span).not_nil!)
        end
        SyntaxNode.new(
          remap_ref.call(node.ref), node.kind, span, node.name, node.value,
          node.children.map { |child| remap_ref.call(child) },
          node.call_form, rehome_span.call(node.name_span), node.path_is_absolute,
          node.is_struct, node.is_abstract, node.visibility, rehome_span.call(node.end_span),
          node.integer_literal, parameters, rehome_span.call(node.header_span),
          multi_assignment, node.external_parameter_name
        )
      end
      SyntaxTree.new(revision, arena, remap_ref.call(tree.root), nodes)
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
    consumed_end = AdamasV2::IsAPostfixSourceGeometryProbe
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

  it "admits a direct IsA expression statement in a do/end block" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume do\n      value.is_a?(Item)\n    end\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "direct-is-a-do-end")
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    block = tree.nodes.find(&.kind.block?).not_nil!
    is_a_postfix_descendant?(tree, block.ref, predicate.ref).should be_true
  end

  it "admits IsA in a postfix condition nested in another do/end block statement" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume do\n      result = (act if value.is_a?(Item))\n    end\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "nested-postfix-control")
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    predicate = predicates.first
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    is_a_postfix_descendant?(tree, wrapper.children.last, predicate.ref).should be_true
  end

  it "admits the frozen complete Yield parser source with both IsA uses" do
    source = File.read(File.join(__DIR__, "fixtures/is_a_owner/yield_statement_parser.cr"))
    result = is_a_postfix_call_block_parse(source, "yield-statement-parser-whole-file")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(2)
    predicates.each do |predicate|
      start = predicate.span.start_byte.to_i
      finish = predicate.span.end_byte.to_i
      String.new(tree.revision.bytes[start...finish]).should contain("is_a?")
    end
  end

  it "admits source-owned IsA expressions in public, private, and protected method bodies" do
    {
      {"public", "class IsAMethodOwnerProbe\n  def check(value)\n    value.is_a?(Item)\n  end\nend\n"},
      {"private", "class IsAMethodOwnerProbe\n  private def check(value)\n    value.is_a?(Item)\n  end\nend\n"},
      {"protected", "class IsAMethodOwnerProbe\n  protected def check(value)\n    value.is_a?(Item)\n  end\nend\n"},
    }.each do |label, source|
      tree = is_a_postfix_block_complete!(source, "method-visibility-#{label}")
      tree.nodes.count(&.kind.is_a_predicate?).should eq(1)
    end
  end

  it "rejects a source-forged postfix keyword through the shared control shape guard" do
    source = "class IsAPostfixCallBlockProbe\n  def check(value)\n" +
             "    consume { act if value.is_a?(Item) }\n  end\nend\n"
    tree = is_a_postfix_block_complete!(source, "brace-source-forgery-base")
    AdamasV2::IsAPostfixSourceGeometryProbe.rehome_tree(tree, source).nodes.size.should eq(tree.nodes.size)
    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    tree.resolve(wrapper.children[0]).name.should eq("consume")

    forged_source = source.sub(" if ", " xx ")
    forged_source.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      AdamasV2::IsAPostfixSourceGeometryProbe.rehome_tree(tree, forged_source)
    end
    error.message.should eq("if requires a validated postfix or legacy block layout")
  end
end
