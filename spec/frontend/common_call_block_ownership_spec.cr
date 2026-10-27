require "../spec_helper"

private def common_call_block_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-ownership-spec", "mem://common-call-block-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_call_block_ownership_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = common_call_block_ownership_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private class ForgedNestedDoCommandOwner
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(
    @tree : AdamasV2::SyntaxTree,
    @wrapper_ref : AdamasV2::NodeRef,
  )
    @arena = AdamasV2::ArenaId.create(@tree.revision, "forged-nested-do-command-owner")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def build : AdamasV2::SyntaxTree
    root = clone_node(@tree.root)
    AdamasV2::SyntaxTree.new(@tree.revision, @arena, root, @nodes)
  end

  private def clone_node(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    return forge_outer_call(ref) if ref == @wrapper_ref

    node = @tree.resolve(ref)
    children = node.children.map { |child| clone_node(child) }
    append_node(node, node.span, children)
  end

  # Rewrites `execute left, right do ... end` as an outer command Call whose
  # final argument owns the do/end CallWithBlock. Crystal attaches that do/end
  # to the command call itself; this tree is the precedence-confusion attack.
  private def forge_outer_call(wrapper_ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    wrapper = @tree.resolve(wrapper_ref)
    call = @tree.resolve(wrapper.children.first)
    block = @tree.resolve(wrapper.children.last)
    arguments = call.children
    raise ArgumentError.new("forgery requires a nonempty command argument list") if arguments.empty?

    forged_arguments = [] of AdamasV2::NodeRef
    arguments.each_with_index do |argument_ref, index|
      argument = @tree.resolve(argument_ref)
      cloned_argument = clone_node(argument_ref)
      if index == arguments.size - 1
        cloned_block = clone_node(block.ref)
        nested_span = AdamasV2::SourceSpan.new(@tree.revision, argument.span.start_byte, block.span.end_byte)
        cloned_argument = append_minimal(
          AdamasV2::SyntaxNodeKind::CallWithBlock,
          nested_span,
          [cloned_argument, cloned_block]
        )
      end
      forged_arguments << cloned_argument
    end

    forged_span = AdamasV2::SourceSpan.new(@tree.revision, call.span.start_byte, block.span.end_byte)
    append_node(call, forged_span, forged_arguments)
  end

  private def append_node(
    original : AdamasV2::SyntaxNode,
    span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef),
  ) : AdamasV2::NodeRef
    append(
      original.kind,
      span,
      children,
      original.name,
      original.value,
      original.call_form,
      original.name_span,
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span,
      original.integer_literal,
      original.block_parameters,
      original.header_span
    )
  end

  private def append_minimal(
    kind : AdamasV2::SyntaxNodeKind,
    span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef),
  ) : AdamasV2::NodeRef
    append(kind, span, children, nil, nil, nil, nil, false, false, false, nil, nil, nil,
      ([] of AdamasV2::BlockParameterMetadata), nil)
  end

  private def append(
    kind : AdamasV2::SyntaxNodeKind,
    span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef),
    name : String?,
    value : String?,
    call_form : AdamasV2::CallForm?,
    name_span : AdamasV2::SourceSpan?,
    path_is_absolute : Bool,
    is_struct : Bool,
    is_abstract : Bool,
    visibility : AdamasV2::DeclarationVisibility?,
    end_span : AdamasV2::SourceSpan?,
    integer_literal : AdamasV2::IntegerLiteralPayload?,
    block_parameters : Array(AdamasV2::BlockParameterMetadata),
    header_span : AdamasV2::SourceSpan?,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, span, name, value, children, call_form, name_span,
      path_is_absolute, is_struct, is_abstract, visibility, end_span,
      integer_literal, block_parameters, header_span
    )
    ref
  end
end

private class ForgedCallBlockBodyMutation
  @revision : AdamasV2::SourceRevision
  @arena : AdamasV2::ArenaId

  def initialize(
    @tree : AdamasV2::SyntaxTree,
    @source : String,
    @label : String,
    @block_ref : AdamasV2::NodeRef,
    @block_children : Array(AdamasV2::NodeRef)? = nil,
    @end_span_override : AdamasV2::SourceSpan? = nil,
  )
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-call-block-body", "mem://forged-call-block-body/#{@label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "forged-call-block-body-#{@label}")
  end

  def build : AdamasV2::SyntaxTree
    nodes = @tree.nodes.map do |node|
      children = if node.ref == @block_ref && @block_children
                   @block_children.not_nil!.map { |ref| remap_ref(ref) }
                 else
                   node.children.map { |ref| remap_ref(ref) }
                 end
      ending = if node.ref == @block_ref && @end_span_override
                 rebase_span(@end_span_override.not_nil!)
               else
                 rebase_optional_span(node.end_span)
               end
      parameters = node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(parameter.name, rebase_span(parameter.name_span))
      end
      AdamasV2::SyntaxNode.new(
        remap_ref(node.ref), node.kind, rebase_span(node.span), node.name, node.value,
        children, node.call_form, rebase_optional_span(node.name_span),
        node.path_is_absolute, node.is_struct, node.is_abstract, node.visibility,
        ending, node.integer_literal, parameters, rebase_optional_span(node.header_span)
      )
    end
    AdamasV2::SyntaxTree.new(@revision, @arena, remap_ref(@tree.root), nodes)
  end

  private def remap_ref(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    AdamasV2::NodeRef.new(@arena, ref.index)
  end

  private def rebase_span(span : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, span.start_byte, span.end_byte)
  end

  private def rebase_optional_span(span : AdamasV2::SourceSpan?) : AdamasV2::SourceSpan?
    span.try { |value| rebase_span(value) }
  end
end

describe "common call-block owner source geometry" do
  it "admits ordinary comma-separated command arguments" do
    source = "class Owner\n def run\n  execute left, right\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "ordinary-command-arguments")
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "execute" && node.call_form.try(&.implicit_arguments?)
    end.not_nil!
    call.children.size.should eq(2)
    call.children.map { |ref| tree.resolve(ref).name }.should eq(["left", "right"])
  end

  it "keeps explicit grouping as a command-argument boundary" do
    source = "class Owner\n def run\n  execute left, (right) do |item|\n   item\n  end\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "grouped-command-argument")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    owner.children.size.should eq(2)
    tree.resolve(owner.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  end

  it "does not let a newline authenticate a call-to-do source gap" do
    source = "foo\ndo\nend"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-call-do-line-gap", "mem://forged-call-do-line-gap", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-call-do-line-gap")
    call_span = AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64)
    block_span = AdamasV2::SourceSpan.new(revision, 4_i64, 10_i64)
    end_span = AdamasV2::SourceSpan.new(revision, 7_i64, 10_i64)
    call_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    block_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    wrapper_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    call = AdamasV2::SyntaxNode.new(
      call_ref, AdamasV2::SyntaxNodeKind::Call, call_span, "foo", nil,
      ([] of AdamasV2::NodeRef), AdamasV2::CallForm::Implicit, call_span
    )
    block = AdamasV2::SyntaxNode.new(
      block_ref, AdamasV2::SyntaxNodeKind::Block, block_span, nil, nil,
      ([] of AdamasV2::NodeRef), nil, nil, false, false, false, nil, end_span
    )
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref, AdamasV2::SyntaxNodeKind::CallWithBlock,
      AdamasV2::SourceSpan.new(revision, call_span.start_byte, block_span.end_byte),
      nil, nil, [call_ref, block_ref]
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, wrapper_ref, [call, block, wrapper])
    end
    error.message.should eq("CallWithBlock requires one source-owned Call and Block with exact delimiter spans and no metadata")
  end

  {
    {"right-command-argument", "class Owner\n def run\n  execute left, right do |item|\n   item\n  end\n end\nend\n"},
    {"receiver-command-argument", "class Owner\n def run\n  foo receiver.work do |item|\n   item\n  end\n end\nend\n"},
  }.each do |label, source|
    it "rejects a do/end block forged onto the final argument of #{label}" do
      tree = common_call_block_ownership_complete!(source, label)
      wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
      owner = tree.resolve(wrapper.children.first)
      owner.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)

      expect_raises(ArgumentError) do
        ForgedNestedDoCommandOwner.new(tree, wrapper.ref).build
      end
    end
  end

  it "authenticates the order and statement separator of a multi-statement brace body" do
    source = "class Owner\n def run\n  receiver.work(item) { |item|\n   first()\n   second()\n  }\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "multi-statement-brace-body")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.size.should eq(2)
    first = tree.resolve(block.children[0])
    second = tree.resolve(block.children[1])
    first.name.should eq("first")
    second.name.should eq("second")

    expect_raises(ArgumentError) do
      ForgedCallBlockBodyMutation.new(tree, source, "reordered-brace-body", block.ref, block.children.reverse).build
    end

    bytes = source.to_slice.dup
    separator = first.span.end_byte
    bytes[separator.to_i].should eq('\n'.ord.to_u8)
    bytes[separator.to_i] = ' '.ord.to_u8
    expect_raises(ArgumentError) do
      ForgedCallBlockBodyMutation.new(tree, String.new(bytes), "missing-brace-body-separator", block.ref).build
    end
  end

  it "does not let an inner end token close a brace block" do
    source = "class Owner\n def run\n  receiver.work(item) { |item|\n   if item\n    first()\n   end\n   second()\n  }\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "brace-inner-end-donor")
    block = tree.nodes.find(&.kind.block?).not_nil!
    inner_end = tree.nodes.find { |node| node.kind.if? && node.end_span }.not_nil!.end_span.not_nil!

    expect_raises(ArgumentError) do
      ForgedCallBlockBodyMutation.new(tree, source, "brace-inner-end-donor", block.ref, end_span_override: inner_end).build
    end
  end

  it "uses source order when a multi-statement brace body introduces then reads a local" do
    source = "class Owner\n def run\n  receiver.work(item) { |item|\n   local = item\n   local\n  }\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "brace-local-bind-before-read")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.size.should eq(2)

    assignment = tree.resolve(block.children[0])
    assignment.kind.assign?.should be_true
    target = tree.resolve(assignment.children[0])
    target.kind.var?.should be_true
    target.name.should eq("local")
    assigned_value = tree.resolve(assignment.children[1])
    assigned_value.kind.var?.should be_true
    assigned_value.name.should eq("item")

    read = tree.resolve(block.children[1])
    read.kind.var?.should be_true
    read.name.should eq("local")
  end

  it "shadows and then restores an outer local around a brace block parameter" do
    source = "class Owner\n def run\n  local = 1\n  receiver.work(item) { |local|\n   local\n  }\n  local\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "brace-parameter-shadow-restoration")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.block_parameters.map(&.name).should eq(["local"])

    shadowed_read = tree.resolve(block.children.first)
    shadowed_read.kind.var?.should be_true
    shadowed_read.name.should eq("local")

    final_read_start = source.rindex("local").not_nil!.to_i64
    restored_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "local" && node.span.start_byte == final_read_start
    end.not_nil!
    restored_read.name.should eq("local")
  end

  it "still rejects a brace-body read of the local being initialized" do
    source = "class Owner\n def run\n  receiver.work(item) { |item|\n   local = local\n  }\n end\nend\n"
    result = common_call_block_ownership_parse(source, "brace-self-initialization")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps a local call-block assignment inside an authenticated case arm" do
    source = "class Owner\n def run\n  case true\n  when true\n   local = String.build do |io|\n    io << \"x\"\n   end\n  else\n   local = \"\"\n  end\n  local\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "case-arm-local-call-block-assignment")

    case_node = tree.nodes.find(&.kind.case?).not_nil!
    when_arm = tree.resolve(case_node.children[1])
    when_arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
    when_body = tree.resolve(when_arm.children.last)
    when_body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
    assignment = tree.resolve(when_body.children.first)
    assignment.kind.assign?.should be_true
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("local")
    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.call_with_block?.should be_true
  end

  it "keeps a local brace call-block assignment inside an authenticated case arm" do
    source = "class Owner\n def run\n  case true\n  when true\n   local = String.build { |io|\n    io << \"x\"\n   }\n  else\n   local = \"\"\n  end\n  local\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "case-arm-local-brace-call-block-assignment")

    case_node = tree.nodes.find(&.kind.case?).not_nil!
    when_arm = tree.resolve(case_node.children[1])
    when_body = tree.resolve(when_arm.children.last)
    assignment = tree.resolve(when_body.children.first)
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("local")
    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.call_with_block?.should be_true
    block = tree.resolve(call_with_block.children.last)
    block.kind.block?.should be_true
    block.end_span.try { |ending| tree.revision.byte_at(ending.start_byte) }.should eq('}'.ord.to_u8)
  end

  it "keeps an instance-variable assignment RHS call block on its source-owned route" do
    source = "class Owner\n def run(parameters)\n  @block_parameters = parameters.map do |parameter|\n   parameter\n  end\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "instance-variable-call-block-assignment")

    assignment = tree.nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2
      tree.resolve(node.children.first).kind.instance_variable?
    end.not_nil!
    target = tree.resolve(assignment.children.first)
    target.name.should eq("@block_parameters")
    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.call_with_block?.should be_true
    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("map")
    block = tree.resolve(call_with_block.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["parameter"])
  end

  it "keeps an instance-variable assignment RHS brace call block on its source-owned route" do
    source = "class Owner\n def run(parameters)\n  @block_parameters = parameters.map { |parameter|\n   parameter\n  }\n end\nend\n"
    tree = common_call_block_ownership_complete!(source, "instance-variable-brace-call-block-assignment")

    assignment = tree.nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2
      tree.resolve(node.children.first).kind.instance_variable?
    end.not_nil!
    target = tree.resolve(assignment.children.first)
    target.name.should eq("@block_parameters")
    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.call_with_block?.should be_true
    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("map")
    block = tree.resolve(call_with_block.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["parameter"])
  end

  it "keeps do-block rescue, else, and ensure clauses inside the block scope" do
    source = <<-CR
      class ImplicitDoHandlerProbe
        def run
          seed = 1
          consume do |item|
            if ready
              begin
                work(item)
              end
            end
          rescue error : Exception
            recover(error, item)
          else
            succeed(item)
          ensure
            cleanup(item)
          end
          seed
          item
        end
      end
      CR

    tree = common_call_block_ownership_complete!(source, "do-rescue-else-ensure")
    call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("consume")

    block = tree.resolve(call_with_block.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    handler = tree.resolve(block.children.first)
    handler.kind.to_s.should eq("ExceptionHandler")
    handler.header_span.should be_nil
    handler.end_span.should be_nil
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "If",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])

    block_end = block.end_span.not_nil!
    (block_end.end_byte - block_end.start_byte).should eq(3)
    block.span.end_byte.should eq(block_end.end_byte)
    handler.span.end_byte.should eq(block_end.start_byte)
    trailing_seed_index = source.rindex("seed").not_nil!
    source[0...trailing_seed_index].rindex("end").not_nil!.to_i64.should eq(block_end.start_byte)

    rescue_arm = tree.resolve(handler.children[1])
    rescue_arm.name.should eq("error")
    rescue_arm.children.size.should eq(2)
    rescue_body = tree.resolve(rescue_arm.children.last)
    rescue_body.kind.call?.should be_true
    protected_if = tree.resolve(handler.children.first)
    protected_if.kind.if?.should be_true
    tree.nodes.count { |node| node.kind.var? && node.name == "item" }.should eq(4)
    tree.nodes.count { |node| node.kind.var? && node.name == "error" }.should eq(1)

    trailing_seed = trailing_seed_index.to_i64
    tree.nodes.any? do |node|
      node.kind.var? && node.name == "seed" && node.span.start_byte == trailing_seed
    end.should be_true

    trailing_item = source.rindex("item").not_nil!.to_i64
    tree.nodes.find { |node| node.span.start_byte == trailing_item }.not_nil!.kind.call?.should be_true
  end

  it "admits an ensure-only do-block handler and keeps the block end on Block" do
    source = <<-CR
      class EnsureOnlyDoHandlerProbe
        def run
          consume do |entry|
            work(entry)
          ensure
            cleanup(entry)
          end
        end
      end
      CR

    tree = common_call_block_ownership_complete!(source, "do-ensure-only")
    call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(call_with_block.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["entry"])
    block.children.size.should eq(1)
    handler = tree.resolve(block.children.first)
    handler.kind.to_s.should eq("ExceptionHandler")
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "ExceptionEnsureArm"])
    block.end_span.should_not be_nil
    handler.end_span.should be_nil
    tree.nodes.count { |node| node.kind.var? && node.name == "entry" }.should eq(2)
  end

  it "rejects direct brace rescue and ensure suffixes while preserving explicit begin inside braces" do
    brace_suffixes = {
      "rescue" => "receiver.work(item) { |item|\n  work(item)\nrescue error : Exception\n  recover(error, item)\n}\n",
      "ensure" => "receiver.work(item) { |item|\n  work(item)\nensure\n  cleanup(item)\n}\n",
    }
    brace_suffixes.each do |label, source|
      result = common_call_block_ownership_parse(source, "brace-implicit-#{label}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.issue.should_not be_nil, label
      result.root.should be_nil, label
      result.tree.should be_nil, label
    end

    explicit_source = <<-CR
      class ExplicitBeginInsideBraceProbe
        def run
          receiver.work(item) { |item|
            begin
              work(item)
            rescue error : Exception
              recover(error, item)
            ensure
              cleanup(item)
            end
          }
        end
      end
      CR
    tree = common_call_block_ownership_complete!(explicit_source, "explicit-begin-inside-brace")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.size.should eq(1)
    handler = tree.resolve(block.children.first)
    handler.kind.to_s.should eq("ExceptionHandler")
    header = handler.header_span.not_nil!
    String.new(explicit_source.to_slice[header.start_byte.to_i...header.end_byte.to_i]).should eq("begin")
    ending = handler.end_span.not_nil!
    String.new(explicit_source.to_slice[ending.start_byte.to_i...ending.end_byte.to_i]).should eq("end")
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Call",
      "RescueArm",
      "ExceptionEnsureArm",
    ])
  end

  it "rejects a detached do-block handler and a block end borrowed from its nested If" do
    source = <<-CR
      class DoHandlerOwnerForgeryProbe
        def run
          receiver.work do |item|
            work(item)
          rescue error : Exception
            if ready
              recover(error, item)
            end
          end
        end
      end
      CR
    tree = common_call_block_ownership_complete!(source, "do-handler-owner-forgery")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block.children.size.should eq(1)
    tree.resolve(block.children.first).kind.to_s.should eq("ExceptionHandler")
    nested_if_end = tree.nodes.find(&.kind.if?).not_nil!.end_span.not_nil!
    block_end = block.end_span.not_nil!
    nested_if_end.start_byte.should_not eq(block_end.start_byte)

    ForgedCallBlockBodyMutation.new(tree, source, "do-handler-owner-control", block.ref).build
    expect_raises(ArgumentError) do
      ForgedCallBlockBodyMutation.new(
        tree,
        source,
        "do-handler-detached",
        block.ref,
        [] of AdamasV2::NodeRef
      ).build
    end
    expect_raises(ArgumentError) do
      ForgedCallBlockBodyMutation.new(
        tree,
        source,
        "do-handler-borrowed-end",
        block.ref,
        end_span_override: nested_if_end
      ).build
    end
  end
end
