require "../spec_helper"

private def block_parameter_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("block-parameter", "mem://block-parameter/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def block_parameter_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = block_parameter_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def block_parameter_unsupported!(source : String, label : String) : Nil
  result = block_parameter_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def block_parameter_copy_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  header_span : AdamasV2::SourceSpan? = node.header_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, kind, span, node.name, node.value, node.children, node.call_form,
    node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, end_span, node.integer_literal, block_parameters, header_span
  )
end

private def block_parameter_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  nodes[ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "call-attached do-block parameters" do
  it "keeps a parameterless ordinary receiver block in the existing grammar" do
    source = "class BlockProbe\n def each_value\n  @values.each do\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "parameterless-ordinary-receiver")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "attaches a parameterless block to a postfix-unless condition" do
    source = "class BlockProbe\n def all_bytes?\n  false unless @values.all? do\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "parameterless-postfix-unless")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "attaches a parameterless block to a postfix-if condition" do
    source = "class BlockProbe\n def all_bytes?\n  true if @values.all? do\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "parameterless-postfix-if")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "attaches a parameterless block to a Return postfix condition" do
    source = "class BlockProbe\n def first_valid\n  return 0 if @values.all? do\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "parameterless-return-postfix-if")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "parses a named parameter on an ordinary receiver call" do
    source = "class BlockProbe\n def each_value\n  @values.each do |value|\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "ordinary-receiver")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "parses a named parameter on a postfix unless condition" do
    source = "class BlockProbe\n def all_bytes?\n  false unless @values.all? do |byte|\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "postfix-unless")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "keeps a one-formal discard in the specialized postfix brace route" do
    source = "class PostfixDiscardControl\n  def initialize(@values : Array(Int32)); end\n  def run : Bool\n    false unless @values.all? { |_| true }\n    true\n  end\nend\n"
    tree = block_parameter_complete!(source, "specialized-postfix-discard")

    tree.nodes.count(&.kind.unless?).should eq(1)
    call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call_with_block.children.size.should eq(2)
    call = tree.resolve(call_with_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("all?")
    block = tree.resolve(call_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["_"])
    header_start = source.index("|_|").not_nil!.to_i64
    {block.block_parameters.first.name_span.start_byte, block.block_parameters.first.name_span.end_byte}.should eq(
      {header_start + 1, header_start + 2}
    )
    {block.header_span.not_nil!.start_byte, block.header_span.not_nil!.end_byte}.should eq(
      {header_start, header_start + 3}
    )
    block.children.size.should eq(1)
    tree.resolve(block.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
  end

  it "parses a named parameter on a postfix if condition" do
    source = "class BlockProbe\n def all_bytes?\n  true if @values.all? do |byte|\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "postfix-if")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "parses a named parameter on a Return postfix condition" do
    source = "class BlockProbe\n def first_valid\n  return 0 if @values.all? do |byte|\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "return-postfix-if")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "stores ordered source-owned names separately from the block body children" do
    source = "class Pair\n def values\n  @values.each do |first, second|\n   first\n   second\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "ordered-metadata")
    block = tree.nodes.find(&.kind.block?).not_nil!
    parameters = block.block_parameters

    parameters.map(&.name).should eq(["first", "second"])
    parameters.map do |parameter|
      {parameter.name_span.start_byte, parameter.name_span.end_byte}
    end.should eq([
      {source.index("first").not_nil!.to_i64, source.index("first").not_nil!.to_i64 + 5},
      {source.index("second").not_nil!.to_i64, source.index("second").not_nil!.to_i64 + 6},
    ])
    header_start = source.index("|first").not_nil!.to_i64
    header_end = source.index("|\n", header_start.to_i + 1).not_nil!.to_i64 + 1
    block.header_span.should_not be_nil
    {block.header_span.not_nil!.start_byte, block.header_span.not_nil!.end_byte}.should eq({header_start, header_end})
    block.children.size.should eq(2)
    body = block.children.map { |ref| tree.resolve(ref) }
    body.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var])
    body.map(&.name).should eq(["first", "second"])

    parameters.clear
    block.block_parameters.map(&.name).should eq(["first", "second"])
  end

  it "keeps a discard formal source-owned without binding a readable local" do
    source = "class HashProbe\n def normalize\n  @hash.transform_keys! { |k, _| yield(k) }\n end\nend\n"
    tree = block_parameter_complete!(source, "discard-parameter-transform-keys")
    block = tree.nodes.find(&.kind.block?).not_nil!
    parameters = block.block_parameters

    parameters.map(&.name).should eq(["k", "_"])
    header_start = source.index("|k, _|").not_nil!.to_i64
    parameters.map do |parameter|
      {parameter.name_span.start_byte, parameter.name_span.end_byte}
    end.should eq([{header_start + 1, header_start + 2}, {header_start + 4, header_start + 5}])
    {block.header_span.not_nil!.start_byte, block.header_span.not_nil!.end_byte}.should eq(
      {header_start, header_start + 6}
    )

    block.children.size.should eq(1)
    tree.resolve(block.children.first).kind.yield?.should be_true
    tree.nodes.count(&.kind.yield?).should eq(1)
    key_read = tree.nodes.find { |node| node.kind.var? && node.name == "k" }.not_nil!
    String.new(tree.revision.bytes[key_read.span.start_byte.to_i...key_read.span.end_byte.to_i]).should eq("k")
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
    tree.nodes.any? { |node| node.kind.call? && node.name == "_" }.should be_false
  end

  ["do", "brace"].each do |delimiter|
    it "keeps repeated discard formals in source order for #{delimiter} blocks" do
      block_source = if delimiter == "do"
                       "@values.each do |_, _|\n   1\n  end"
                     else
                       "@values.each { |_, _|\n   1\n  }"
                     end
      source = "class RepeatedDiscardProbe\n def run\n  #{block_source}\n end\nend\n"
      tree = block_parameter_complete!(source, "repeated-discard-#{delimiter}")
      block = tree.nodes.find(&.kind.block?).not_nil!
      parameters = block.block_parameters

      parameters.map(&.name).should eq(["_", "_"])
      header_start = source.index("|_, _|").not_nil!.to_i64
      parameters.map do |parameter|
        {parameter.name_span.start_byte, parameter.name_span.end_byte}
      end.should eq([{header_start + 1, header_start + 2}, {header_start + 4, header_start + 5}])
      {block.header_span.not_nil!.start_byte, block.header_span.not_nil!.end_byte}.should eq(
        {header_start, header_start + 6}
      )
      block.children.size.should eq(1)
      tree.resolve(block.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
      tree.nodes.any? { |node| node.kind.call? && node.name == "_" }.should be_false
    end
  end

  it "keeps discard assignment separate from unreadable discard references" do
    assignment_source = "class DiscardAssignmentProbe\n def run\n  @values.each { |key, _| _ = 2 }\n end\nend\n"
    tree = block_parameter_complete!(assignment_source, "discard-assignment")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.block_parameters.map(&.name).should eq(["key", "_"])
    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.to_s.should eq("DiscardTarget")
    String.new(tree.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i]).should eq("_")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("2")
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false

    [
      {"direct-read", "class DiscardReadProbe\n def run\n  @values.each { |key, _| _ }\n end\nend\n"},
      {"read-after-assignment", "class DiscardReadProbe\n def run\n  @values.each { |key, _| _ = 2; _ }\n end\nend\n"},
    ].each do |label, source|
      result = block_parameter_parse(source, "discard-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
      issue.message.should eq("discard target is not readable as an expression")
      range = issue.range.as(AdamasV2::SourceSpan)
      read_start = source.rindex("_").not_nil!.to_i64
      {range.start_byte, range.end_byte}.should eq({read_start, read_start + 1})
      String.new(result.revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq("_")
    end
  end

  ["item", "for", "of", "type", "uninitialized", "union", "verbatim"].each do |name|
    ["do", "brace"].each do |delimiter|
      it "binds #{name} as a source-owned #{delimiter}-block parameter" do
        block_source = if delimiter == "do"
                         "@values.each do |#{name}|\n   #{name}\n  end"
                       else
                         "@values.each { |#{name}|\n   #{name}\n  }"
                       end
        source = "class ContextualBlockProbe\n def run\n  #{block_source}\n end\nend\n"
        tree = block_parameter_complete!(source, "contextual-#{name}-#{delimiter}")
        block = tree.nodes.find(&.kind.block?).not_nil!
        parameters = block.block_parameters

        parameters.map(&.name).should eq([name])
        parameter = parameters.first
        header_start = source.index("|#{name}|").not_nil!.to_i64
        {parameter.name_span.start_byte, parameter.name_span.end_byte}.should eq(
          {header_start + 1, header_start + 1 + name.bytesize}
        )
        {block.header_span.not_nil!.start_byte, block.header_span.not_nil!.end_byte}.should eq(
          {header_start, header_start + name.bytesize + 2}
        )

        block.children.size.should eq(1)
        body_read = tree.resolve(block.children.first)
        body_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        body_read.name.should eq(name)
        body_start = source.rindex(name).not_nil!.to_i64
        {body_read.span.start_byte, body_read.span.end_byte}.should eq(
          {body_start, body_start + name.bytesize}
        )
        String.new(tree.revision.bytes[body_read.span.start_byte.to_i...body_read.span.end_byte.to_i]).should eq(name)
      end
    end
  end

  it "shadows an outer binding only inside the block and does not leak a new name" do
    source = "class ScopeProbe\n def values(item : Int32)\n  @values.each do |item, fresh, _|\n   item\n   fresh\n  end\n  item\n  fresh\n end\nend\n"
    tree = block_parameter_complete!(source, "scope-shadow-restore")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.block_parameters.map(&.name).should eq(["item", "fresh", "_"])
    body = block.children.map { |ref| tree.resolve(ref) }
    body.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var])
    body.map(&.name).should eq(["item", "fresh"])

    item_reads = tree.nodes.select { |node| node.kind.var? && node.name == "item" }
    fresh_reads = tree.nodes.select { |node| node.kind.var? && node.name == "fresh" }
    item_reads.size.should eq(2)  # block body, then the restored method parameter
    fresh_reads.size.should eq(1) # the block body only
    tree.nodes.any? { |node| node.kind.call? && node.name == "fresh" }.should be_true
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
  end

  it "supports nested lexical capture while restoring the outer block binding" do
    source = "class NestedProbe\n def values\n  @values.each do |outer, _|\n   @values.each do |inner, _|\n    outer\n    inner\n   end\n   outer\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "nested-capture")
    # Arena nodes are appended postorder. Sort by source position so this
    # checks authored outer-to-inner order rather than allocation order.
    blocks = tree.nodes.select(&.kind.block?).sort_by(&.span.start_byte)
    blocks.size.should eq(2)
    blocks.map { |block| block.block_parameters.map(&.name) }.should eq([["outer", "_"], ["inner", "_"]])
    tree.nodes.count { |node| node.kind.var? && node.name == "outer" }.should eq(2)
    tree.nodes.count { |node| node.kind.var? && node.name == "inner" }.should eq(1)
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
  end

  it "copies parameter names and metadata arrays on ingress and egress" do
    source = "class CopyProbe\n def run\n  @values.each do |item|\n   item\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "metadata-copy")
    block = tree.nodes.find(&.kind.block?).not_nil!
    original = block.block_parameters.first

    caller_name = String.new("item".to_slice)
    detached = AdamasV2::BlockParameterMetadata.new(caller_name, original.name_span)
    caller_name.to_unsafe[0] = 0x78_u8
    detached.name.should eq("item")
    detached_name = detached.name
    detached_name.to_unsafe[0] = 0x78_u8
    detached.name.should eq("item")

    ingress = [detached]
    copied_node = block_parameter_copy_node(block, block_parameters: ingress)
    ingress.clear
    copied_node.block_parameters.map(&.name).should eq(["item"])
    egress = copied_node.block_parameters
    egress.clear
    copied_node.block_parameters.map(&.name).should eq(["item"])
    egress_name = copied_node.block_parameters.first.name
    egress_name.to_unsafe[0] = 0x78_u8
    copied_node.block_parameters.first.name.should eq("item")
  end

  it "binds a block parameter on a local-assignment RHS and restores the assignment binding" do
    source = "class AssignmentScope\n def values\n  fresh = @values.each do |fresh|\n   fresh\n  end\n  fresh\n end\nend\n"
    tree = block_parameter_complete!(source, "assignment-rhs-shadow")
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    block = tree.resolve(call_with_block.children.last)
    block.block_parameters.map(&.name).should eq(["fresh"])
    body_read = tree.resolve(block.children.first)
    body_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_read.name.should eq("fresh")
    fresh_vars = tree.nodes.select { |node| node.kind.var? && node.name == "fresh" }
    fresh_vars.size.should eq(3) # assignment target, block read, restored post-assignment read
    fresh_vars.any? { |node| node.ref == assignment.children.first }.should be_true
    post_assignment_read = fresh_vars.find do |node|
      node.ref != assignment.children.first && node.span.start_byte > assignment.span.end_byte
    end
    post_assignment_read.should_not be_nil
    post_assignment_read.not_nil!.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "preserves named call blocks as statements inside prefix-control bodies" do
    source = "class PrefixBody\n def each_value\n  if true\n   @values.each do |value|\n    value\n   end\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "prefix-control-body-statement")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.block_parameters.map(&.name).should eq(["value"])
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
  end

  it "binds a call block in a compound condition and at the top level" do
    compound = "class RootGuard\n def run\n  false if true && @values.all? do |value|\n   value\n  end\n end\nend\n"
    compound_tree = block_parameter_complete!(compound, "compound-condition-block")
    conditional = compound_tree.nodes.find(&.kind.if?).not_nil!
    condition = compound_tree.resolve(conditional.children.first)
    condition.kind.and?.should be_true
    condition.children.size.should eq(2)
    compound_tree.resolve(condition.children.first).kind.bool_literal?.should be_true
    wrapper = compound_tree.resolve(condition.children.last)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    call = compound_tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("all?")
    block = compound_tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["value"])
    block.children.size.should eq(1)
    value = compound_tree.resolve(block.children.first)
    value.kind.var?.should be_true
    value.name.should eq("value")
    String.new(compound_tree.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("value")

    top_level = "@values.each do |value|\n value\nend\n"
    tree = block_parameter_complete!(top_level, "top-level-call-block")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("each")
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["value"])
    parameter = block.block_parameters.first
    String.new(tree.revision.bytes[parameter.name_span.start_byte.to_i...parameter.name_span.end_byte.to_i]).should eq("value")
    block.children.size.should eq(1)
    read = tree.resolve(block.children.first)
    read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    read.name.should eq("value")
    read.span.start_byte.should eq(top_level.rindex("value").not_nil!.to_i64)
    String.new(tree.revision.bytes[read.span.start_byte.to_i...read.span.end_byte.to_i]).should eq("value")
    wrapper.span.start_byte.should eq(call.span.start_byte)
    wrapper.span.end_byte.should eq(block.span.end_byte)
  end

  it "rejects malformed, duplicate, reserved, and empty named headers without a tree" do
    [
      {"duplicate", "class Bad\n def run\n  @values.each do |item, item|\n   item\n  end\n end\nend\n"},
      {"reserved", "class Bad\n def run\n  @values.each do |if|\n   1\n  end\n end\nend\n"},
      {"empty-header", "class Bad\n def run\n  @values.each do ||\n   1\n  end\n end\nend\n"},
      {"suffix", "class Bad\n def run\n  @values.each do |item? |\n   1\n  end\n end\nend\n"},
      {"typed", "class Bad\n def run\n  @values.each do |item : Int32|\n   1\n  end\n end\nend\n"},
      {"splat", "class Bad\n def run\n  @values.each do |*items|\n   1\n  end\n end\nend\n"},
      {"unpack", "class Bad\n def run\n  @values.each do |(item, other)|\n   1\n  end\n end\nend\n"},
      {"unterminated", "class Bad\n def run\n  @values.each do |item\n   1\n  end\n end\nend\n"},
    ].each do |label, source|
      block_parameter_unsupported!(source, "invalid-header-#{label}")
    end
  end

  ["out", "class", "end"].each do |name|
    ["do", "brace"].each do |delimiter|
      it "keeps #{name} outside the #{delimiter}-block formal slice" do
        block = if delimiter == "do"
                  "@values.each do |#{name}|\n   1\n  end"
                else
                  "@values.each { |#{name}|\n   1\n  }"
                end
        source = "class ContextualBlockProbe\n def run\n  #{block}\n end\nend\n"
        block_parameter_unsupported!(source, "refused-#{name}-#{delimiter}")
      end
    end
  end

  ["do", "brace"].each do |delimiter|
    it "rejects a duplicate contextual block formal in #{delimiter} syntax" do
      block = if delimiter == "do"
                "@values.each do |for, for|\n   for\n  end"
              else
                "@values.each { |for, for|\n   for\n  }"
              end
      source = "class ContextualBlockProbe\n def run\n  #{block}\n end\nend\n"
      result = block_parameter_parse(source, "duplicate-contextual-#{delimiter}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      result.issue.not_nil!.message.should eq("duplicate call-block parameter name")
    end
  end

  it "rejects foreign and misplaced metadata when publishing a SyntaxTree" do
    source = "class Forgery\n def run\n  @values.each do |item|\n   item\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "metadata-forgery")
    block = tree.nodes.find(&.kind.block?).not_nil!

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("foreign", "mem://foreign/block-metadata", "root"),
      source.to_slice
    )
    foreign_parameter = AdamasV2::BlockParameterMetadata.new(
      "item",
      AdamasV2::SourceSpan.new(foreign_revision, block.block_parameters.first.name_span.start_byte, block.block_parameters.first.name_span.end_byte)
    )
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, block.ref, block_parameter_copy_node(block, block_parameters: [foreign_parameter]))
    end

    foreign_header = AdamasV2::SourceSpan.new(
      foreign_revision,
      block.header_span.not_nil!.start_byte,
      block.header_span.not_nil!.end_byte
    )
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, block.ref, block_parameter_copy_node(block, header_span: foreign_header))
    end

    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, tree.root, block_parameter_copy_node(tree.resolve(tree.root), block_parameters: block.block_parameters))
    end

    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, tree.root, block_parameter_copy_node(tree.resolve(tree.root), header_span: block.header_span))
    end

    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, block.ref, block_parameter_copy_node(block, block_parameters: [] of AdamasV2::BlockParameterMetadata))
    end

    original = block.block_parameters.first
    forged_name = AdamasV2::BlockParameterMetadata.new("fresh", original.name_span)
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, block.ref, block_parameter_copy_node(block, block_parameters: [forged_name]))
    end

    duplicate = AdamasV2::BlockParameterMetadata.new(original.name, original.name_span)
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(tree, block.ref, block_parameter_copy_node(block, block_parameters: [original, duplicate]))
    end

    pair_source = "class PairForgery\n def run\n  @values.each do |first, second|\n   first\n   second\n  end\n end\nend\n"
    pair_tree = block_parameter_complete!(pair_source, "metadata-order-forgery")
    pair_block = pair_tree.nodes.find(&.kind.block?).not_nil!
    pair_parameters = pair_block.block_parameters
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(pair_tree, pair_block.ref, block_parameter_copy_node(pair_block, block_parameters: pair_parameters.reverse))
    end
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(pair_tree, pair_block.ref, block_parameter_copy_node(pair_block, block_parameters: [pair_parameters.first]))
    end

    discard_source = "class DiscardForgery\n def run\n  @values.each do |key, _|\n   key\n  end\n end\nend\n"
    discard_tree = block_parameter_complete!(discard_source, "metadata-discard-forgery")
    discard_block = discard_tree.nodes.find(&.kind.block?).not_nil!
    discard_parameters = discard_block.block_parameters
    forged_discard_name = AdamasV2::BlockParameterMetadata.new("fresh", discard_parameters.last.name_span)
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(
        discard_tree,
        discard_block.ref,
        block_parameter_copy_node(discard_block, block_parameters: [discard_parameters.first, forged_discard_name])
      )
    end

    repeated_discard_source = "class RepeatedDiscardForgery\n def run\n  @values.each do |_, _|\n   1\n  end\n end\nend\n"
    repeated_discard_tree = block_parameter_complete!(repeated_discard_source, "metadata-repeated-discard-order-forgery")
    repeated_discard_block = repeated_discard_tree.nodes.find(&.kind.block?).not_nil!
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(
        repeated_discard_tree,
        repeated_discard_block.ref,
        block_parameter_copy_node(repeated_discard_block, block_parameters: repeated_discard_block.block_parameters.reverse)
      )
    end

    comment_source = "class CommentForgery\n def run\n  @values.each do # |item|\n   1\n  end\n end\nend\n"
    comment_tree = block_parameter_complete!(comment_source, "metadata-comment-forgery")
    comment_block = comment_tree.nodes.find(&.kind.block?).not_nil!
    comment_header_start = comment_source.index("|item|").not_nil!.to_i64
    comment_name_start = comment_header_start + 1
    comment_parameters = [AdamasV2::BlockParameterMetadata.new(
      "item",
      AdamasV2::SourceSpan.new(comment_tree.revision, comment_name_start, comment_name_start + 4)
    )]
    comment_header = AdamasV2::SourceSpan.new(comment_tree.revision, comment_header_start, comment_header_start + 6)
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(comment_tree, comment_block.ref, block_parameter_copy_node(comment_block, block_parameters: comment_parameters, header_span: comment_header))
    end

    actual_header_source = "class CommentEndForgery\n def run\n  @values.each do |item| # |item|\n   item\n  end\n end\nend\n"
    actual_header_tree = block_parameter_complete!(actual_header_source, "metadata-comment-end-anchor")
    actual_header_block = actual_header_tree.nodes.find(&.kind.block?).not_nil!
    real_opening = actual_header_source.index("|item|").not_nil!.to_i64
    comment_closing = actual_header_source.rindex("|item|").not_nil!.to_i64 + 6
    forged_comment_end = AdamasV2::SourceSpan.new(actual_header_tree.revision, real_opening, comment_closing)
    expect_raises(ArgumentError) do
      block_parameter_rebuild_tree(
        actual_header_tree,
        actual_header_block.ref,
        block_parameter_copy_node(actual_header_block, header_span: forged_comment_end)
      )
    end

    end_comment_source = "class CommentEndForgery\n def run\n  @values.each do |item|\n   item\n  end # fake end\n end\nend\n"
    end_comment_tree = block_parameter_complete!(end_comment_source, "metadata-comment-end-span")
    end_comment_block = end_comment_tree.nodes.find(&.kind.block?).not_nil!
    fake_end_start = end_comment_source.index("# fake end").not_nil!.to_i64 + "# fake ".bytesize
    forged_end = AdamasV2::SourceSpan.new(end_comment_tree.revision, fake_end_start, fake_end_start + 3)
    expect_raises(ArgumentError, "Block requires ordered body statements and exact source-owned delimiter spans") do
      block_parameter_rebuild_tree(
        end_comment_tree,
        end_comment_block.ref,
        block_parameter_copy_node(end_comment_block, end_span: forged_end)
      )
    end
  end

  it "preserves parameterless call blocks" do
    source = "class BlockProbe\n def each_value\n  @values.each do\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "parameterless")
    tree.nodes.count(&.kind.block?).should eq(1)
  end

  it "attaches a named block to a prefix-if condition and preserves the outer branch" do
    source = "class BlockProbe\n def each_value\n  if @values.all? do |value|\n   value\n  end\n   1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "prefix-if-condition-block")
    control = tree.nodes.find(&.kind.if?).not_nil!
    control.children.size.should eq(3)

    condition = tree.resolve(control.children[0])
    condition.kind.call_with_block?.should be_true
    condition.children.size.should eq(2)
    call = tree.resolve(condition.children[0])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("all?")
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    receiver.name.should eq("@values")

    block = tree.resolve(condition.children[1])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["value"])
    block.children.size.should eq(1)
    value_read = tree.resolve(block.children.first)
    value_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    value_read.name.should eq("value")
    parameter = block.block_parameters.first
    String.new(tree.revision.bytes[parameter.name_span.start_byte.to_i...parameter.name_span.end_byte.to_i])
      .should eq("value")

    branch = tree.resolve(control.children[1])
    branch.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    branch.value.should eq("1")
    String.new(tree.revision.bytes[block.end_span.not_nil!.start_byte.to_i...block.end_span.not_nil!.end_byte.to_i])
      .should eq("end")
    String.new(tree.revision.bytes[control.end_span.not_nil!.start_byte.to_i...control.end_span.not_nil!.end_byte.to_i])
      .should eq("end")
    block.end_span.not_nil!.end_byte.should be < control.end_span.not_nil!.start_byte
  end

  it "publishes an instance-variable write in a visibility-wrapped receiver block" do
    source = "class Box\n private def self.bump : Int32\n  @@outer.synchronize do |value|\n   @value = 1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "visibility-receiver-block-ivar-write")

    class_def = tree.nodes.find(&.kind.class_def?).not_nil!
    nominal_body = tree.resolve(class_def.children.last)
    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    nominal_body.children.should eq([visibility.ref])
    visibility.children.size.should eq(1)
    method = tree.resolve(visibility.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("bump")
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)

    call_with_block = tree.resolve(method_body.children.first)
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(call_with_block.children.first)
    call.name.should eq("synchronize")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    receiver.name.should eq("@@outer")
    block = tree.resolve(call_with_block.children.last)
    block.block_parameters.map(&.name).should eq(["value"])
    parameter_span = block.block_parameters.first.name_span
    String.new(tree.revision.bytes[parameter_span.start_byte.to_i...parameter_span.end_byte.to_i]).should eq("value")

    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@value")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    String.new(tree.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i]).should eq("@value")
    String.new(tree.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")
    String.new(tree.revision.bytes[assignment.span.start_byte.to_i...assignment.span.end_byte.to_i]).should eq("@value = 1")
    String.new(tree.revision.bytes[call_with_block.span.start_byte.to_i...call_with_block.span.end_byte.to_i])
      .should eq("@@outer.synchronize do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[block.span.start_byte.to_i...block.span.end_byte.to_i])
      .should eq("do |value|\n   @value = 1\n  end")
  end

  it "admits an instance-variable assignment in a Return postfix call-block condition" do
    source = "class Box\n private def self.bump : Int32\n  return 1 if @@outer.all? do |value|\n   @value = 1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "return-postfix-block-ivar-write")

    class_def = tree.resolve(tree.root)
    nominal_body = tree.resolve(class_def.children.last)
    visibility = tree.resolve(nominal_body.children.first)
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    method = tree.resolve(visibility.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)
    control = tree.resolve(method_body.children.first)
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    control.children.size.should eq(3)
    call_with_block = tree.resolve(control.children.first)
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(call_with_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("all?")
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    receiver.name.should eq("@@outer")
    block = tree.resolve(call_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["value"])
    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@value")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    String.new(tree.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i]).should eq("@value")
    String.new(tree.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")
    return_node = tree.resolve(control.children[1])
    return_node.kind.should eq(AdamasV2::SyntaxNodeKind::Return)
    tree.resolve(return_node.children.first).value.should eq("1")
    tree.resolve(control.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    String.new(tree.revision.bytes[control.span.start_byte.to_i...control.span.end_byte.to_i])
      .should eq("return 1 if @@outer.all? do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[call_with_block.span.start_byte.to_i...call_with_block.span.end_byte.to_i])
      .should eq("@@outer.all? do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[block.span.start_byte.to_i...block.span.end_byte.to_i])
      .should eq("do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[assignment.span.start_byte.to_i...assignment.span.end_byte.to_i])
      .should eq("@value = 1")
  end

  it "keeps ClassVariable OpAssign outside an ordinary postfix-condition block" do
    source = "class Box\n private def self.bump : Int32\n  1 unless @@outer.all? do |value|\n   @@counter += 1\n  end\n end\nend\n"
    block_parameter_unsupported!(source, "postfix-condition-block-classvar-write")
  end

  it "keeps ClassVariable OpAssign outside a Return postfix-condition block" do
    source = "class Box\n private def self.bump : Int32\n  return 1 if @@outer.all? do |value|\n   @@counter += 1\n  end\n end\nend\n"
    block_parameter_unsupported!(source, "return-postfix-condition-block-classvar-write")
  end

  it "does not admit specialized writes through nested condition blocks" do
    source = "class Box\n private def self.bump : Int32\n  return 0 unless @@outer.all? do |outer|\n   false unless @@inner.all? do |inner|\n    @@counter += 1\n   end\n  end\n end\nend\n"
    block_parameter_unsupported!(source, "nested-postfix-condition-block-classvar-write")
  end

  it "admits an instance-variable assignment in a postfix-if call-block condition" do
    source = "class Box\n private def self.bump : Int32\n  1 if @@outer.all? do |value|\n   @value = 1\n  end\n end\nend\n"
    tree = block_parameter_complete!(source, "postfix-if-condition-block-ivar-write")

    class_def = tree.resolve(tree.root)
    nominal_body = tree.resolve(class_def.children.last)
    visibility = tree.resolve(nominal_body.children.first)
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    method = tree.resolve(visibility.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)
    control = tree.resolve(method_body.children.first)
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    control.children.size.should eq(3)
    call_with_block = tree.resolve(control.children.first)
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(call_with_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("all?")
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    receiver.name.should eq("@@outer")
    block = tree.resolve(call_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["value"])
    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@value")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    String.new(tree.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i]).should eq("@value")
    String.new(tree.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")
    body_value = tree.resolve(control.children[1])
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body_value.value.should eq("1")
    tree.resolve(control.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    String.new(tree.revision.bytes[control.span.start_byte.to_i...control.span.end_byte.to_i])
      .should eq("1 if @@outer.all? do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[call_with_block.span.start_byte.to_i...call_with_block.span.end_byte.to_i])
      .should eq("@@outer.all? do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[block.span.start_byte.to_i...block.span.end_byte.to_i])
      .should eq("do |value|\n   @value = 1\n  end")
    String.new(tree.revision.bytes[assignment.span.start_byte.to_i...assignment.span.end_byte.to_i])
      .should eq("@value = 1")
  end
end
