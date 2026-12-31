require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def proc_owner_guard_parse(
  source : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-owner-guard", "mem://proc-owner-guard/donor", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def proc_owner_guard_span(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def proc_owner_guard_rebind_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, proc_owner_guard_span(revision, parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      proc_owner_guard_span(revision, node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| proc_owner_guard_span(revision, span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| proc_owner_guard_span(revision, span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| proc_owner_guard_span(revision, span) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def proc_owner_guard_subtree(
  tree : AdamasV2::SyntaxTree,
  target : AdamasV2::SyntaxNode,
  label : String,
) : AdamasV2::SyntaxTree
  selected = [] of Int32
  pending = [target.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if selected.includes?(index)

    selected << index
    tree.nodes[index].children.each { |child| pending << child.index.to_i32 }
  end
  selected.sort!

  arena = AdamasV2::ArenaId.create(tree.revision, label)
  remap = {} of Int32 => Int32
  selected.each_with_index { |old_index, new_index| remap[old_index] = new_index.to_i32 }
  nodes = selected.map do |old_index|
    node = tree.nodes[old_index]
    ref = AdamasV2::NodeRef.new(arena, remap[old_index].to_i64)
    children = node.children.map do |child|
      AdamasV2::NodeRef.new(arena, remap[child.index.to_i32].to_i64)
    end
    AdamasV2::SyntaxNode.new(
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
  end
  root = AdamasV2::NodeRef.new(arena, remap[target.ref.index.to_i32].to_i64)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private class ProcOwnerForgedTreeBuilder
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("proc-owner-forgery", "mem://proc-owner-forgery/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, label)
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(text : String, occurrence : Int32 = 0) : AdamasV2::SourceSpan
    cursor = 0
    occurrence.times do
      cursor = @source.index(text, cursor).not_nil! + text.bytesize
    end
    start_byte = @source.index(text, cursor).not_nil!.to_i64
    AdamasV2::SourceSpan.new(@revision, start_byte, start_byte + text.bytesize.to_i64)
  end

  def span_between(start_byte : Int32, end_byte : Int32) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte.to_i64, end_byte.to_i64)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, nil, children, call_form, name_span,
      false, false, false, nil, end_span
    )
    ref
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

describe "Proc-literal source shape and ownership validators" do
  it "rejects an inferred Proc parameter when sealing under the Crystal profile" do
    source = "consume(1, ->(x) { x })"
    result = proc_owner_guard_parse(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end
  end

  it "admits a source-authentic typed parameter without whitespace after the colon" do
    parsed = proc_owner_guard_parse("->(value:Int32){value}")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.any?(&.kind.proc_literal_parameter?).should be_true
  end

  it "rejects a source-correct parameter list whose separator is not a comma" do
    source = "->(left : Int32, right : Bool) { left }"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    bytes = tree.revision.bytes
    bytes[source.index(',').not_nil!] = ';'.ord.to_u8
    error = expect_raises(ArgumentError) do
      proc_owner_guard_rebind_tree(tree, String.new(bytes), "proc-bad-parameter-delimiter")
    end
    error.message.not_nil!.should contain("ProcLiteral requires an exact arrow, optional typed parameters, and an ordered delimited body")
  end

  it "rejects a comma forged as a statement separator in an ordered body" do
    source = "->(value : Int32) { first = value\nfirst }"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    bytes = tree.revision.bytes
    separator = source.index('\n').not_nil!
    bytes[separator] = ','.ord.to_u8
    error = expect_raises(ArgumentError) do
      proc_owner_guard_rebind_tree(tree, String.new(bytes), "proc-bad-body-gap")
    end
    error.message.not_nil!.should contain("ProcLiteralBody requires ordered source-owned statements inside exact delimiters")
  end

  it "rejects Arrow, Parameter, and Body helpers detached as independent roots" do
    parsed = proc_owner_guard_parse("->(value : Int32) { value }")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    helper_names = {
      "ProcLiteralArrow"     => "ProcLiteral helper nodes require their exact ProcLiteral parent and slot",
      "ProcLiteralParameter" => "ProcLiteral helper nodes require their exact ProcLiteral parent and slot",
      "ProcLiteralBody"      => "ProcLiteral helper nodes require their exact ProcLiteral parent and slot",
    }

    helper_names.each do |kind_name, expected_message|
      helper = tree.nodes.find { |node| node.kind.to_s == kind_name }.not_nil!
      error = expect_raises(ArgumentError) do
        proc_owner_guard_subtree(tree, helper, "orphan-#{kind_name}")
      end
      error.message.not_nil!.should contain(expected_message)
    end
  end

  it "rejects a valid helper node owned by an unrelated MethodBody" do
    builder = ProcOwnerForgedTreeBuilder.new("->", "helper-under-method-body")
    arrow = builder.append(AdamasV2::SyntaxNodeKind::ProcLiteralArrow, builder.span("->"))
    body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, builder.span("->"), [arrow])
    error = expect_raises(ArgumentError) { builder.finish(body) }
    error.message.not_nil!.should contain("ProcLiteral helper nodes require their exact ProcLiteral parent and slot")
  end

  it "admits a source-authentic Proc call argument inside a method-owned do block" do
    source = "class ProcOwnerCallBlockProbe\n  def run\n    @receiver.process() do\n      consume(->(value : Int32) { value })\n    end\n  end\nend\n"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    call = tree.resolve(block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("consume")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)

    literal = tree.resolve(call.children.first)
    literal.kind.proc_literal?.should be_true
    literal.children.map { |ref| tree.resolve(ref).kind.to_s }
      .should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
    parameter = tree.resolve(literal.children[1])
    parameter.name.should eq("value")
    body = tree.resolve(literal.children.last)
    body.children.size.should eq(1)
    read = tree.resolve(body.children.first)
    read.kind.var?.should be_true
    read.name.should eq("value")
    String.new(tree.revision.bytes[wrapper.span.start_byte.to_i...wrapper.span.end_byte.to_i]).should eq(
      "@receiver.process() do\n      consume(->(value : Int32) { value })\n    end"
    )
  end

  it "replays bound-local checks for array elements inside a Proc body" do
    source = "->(item : Int32) { consume([item]) }"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    array = tree.nodes.find(&.kind.nonempty_array_literal?).not_nil!
    array.children.size.should eq(1)
    item = tree.resolve(array.children.first)
    item.kind.var?.should be_true
    item.name.should eq("item")
    String.new(tree.revision.bytes[item.span.start_byte.to_i...item.span.end_byte.to_i]).should eq("item")

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-array-bound-local-call") do |node|
        if node.ref == item.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Call,
            node.span,
            "item",
            nil,
            [] of AdamasV2::NodeRef,
            call_form: AdamasV2::CallForm::Implicit,
            name_span: node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("implicit Call for bound local item must be a Var")
  end

  it "keeps nested Proc literals outside typed declaration initializer ownership" do
    source = <<-CRYSTAL
      class ProcLiteralInitializerFence
        @callback : Proc(Int32, Int32) = @receiver.process { ->(value : Int32) { value } }
      end
    CRYSTAL
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    parsed.tree.should be_nil
    parsed.root.should be_nil
    issue = parsed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("ProcLiteral is outside an admitted expression owner")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(parsed.revision)
    span.start_byte.should eq(source.index("->").not_nil!.to_i64)
    String.new(parsed.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
      .should eq("->(value : Int32) { value }")
  end
end
