require "../spec_helper"
require "digest/sha256"

private def common_call_block_entry_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-entry", "mem://common-call-block-entry/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_call_block_entry_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = common_call_block_entry_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.should_not be_nil
  result
end

private def common_call_block_entry_tree_free!(source : String, label : String) : AdamasV2::ParseResult
  result = common_call_block_entry_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.issue.should_not be_nil
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def common_call_block_entry_text(
  result : AdamasV2::ParseResult,
  range : AdamasV2::SourceSpan | AdamasV2::RawByteRange,
) : String
  range.validate_for!(result.revision)
  String.new(result.revision.bytes[range.start_byte.to_i...range.end_byte.to_i])
end

private def common_call_block_entry_wrapper!(
  tree : AdamasV2::SyntaxTree,
  owner_name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call_with_block? && node.children.size == 2 &&
      tree.resolve(node.children.first).kind.call? && tree.resolve(node.children.first).name == owner_name
  end.not_nil!
end

describe "common call-block statement entry" do
  it "admits the measured root typed-array call-block with exact owners and spans" do
    source = "values.each do\n  [] of Int32\nend\n"
    result = common_call_block_entry_complete!(source, "root-typed-array")
    tree = result.tree.not_nil!
    wrapper = common_call_block_entry_wrapper!(tree, "each")
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)

    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    common_call_block_entry_text(result, call.span).should eq("values.each")
    common_call_block_entry_text(result, wrapper.span).should eq("values.each do\n  [] of Int32\nend")
    common_call_block_entry_text(result, block.span).should eq("do\n  [] of Int32\nend")
    block.children.size.should eq(1)

    array = tree.resolve(block.children.first)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    common_call_block_entry_text(result, array.span).should eq("[] of Int32")
    array.children.size.should eq(1)
    tree.resolve(array.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "attaches a root do-block after a string-literal receiver" do
    source = "\"text\".each do |item|\n  item\nend\n"
    result = common_call_block_entry_complete!(source, "root-string-receiver")
    tree = result.tree.not_nil!
    wrapper = common_call_block_entry_wrapper!(tree, "each")
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)

    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.children.size.should eq(1)
    common_call_block_entry_text(result, tree.resolve(call.children.first).span).should eq("\"text\"")
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    tree.resolve(block.children.first).name.should eq("item")
  end

  it "attaches a root statement call-block to the selected if-body, not its condition" do
    source = "if ready\n  work do |item|\n    item\n  end\nelse\n  fallback\nend\n"
    result = common_call_block_entry_complete!(source, "root-if-body")
    tree = result.tree.not_nil!
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    wrapper = common_call_block_entry_wrapper!(tree, "work")

    common_call_block_entry_text(result, if_node.span).should eq(source.rstrip)
    if_node.children.size.should eq(3)
    tree.resolve(if_node.children[1]).ref.should eq(wrapper.ref)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    tree.resolve(block.children.first).name.should eq("item")
  end

  it "nests block parameter scopes, preserves outer reads, and restores names after each block" do
    source = "values.each do |outer|\n  values.each do |inner|\n    outer\n    inner\n  end\n  outer\nend\ninner\nouter\n"
    result = common_call_block_entry_complete!(source, "root-nested-parameter-scope")
    tree = result.tree.not_nil!
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(2)
    outer_block = tree.nodes.find { |node| node.kind.block? && node.block_parameters.map(&.name) == ["outer"] }.not_nil!
    inner_block = tree.nodes.find { |node| node.kind.block? && node.block_parameters.map(&.name) == ["inner"] }.not_nil!

    tree.nodes.count { |node| node.kind.var? && node.name == "outer" }.should eq(2)
    tree.nodes.count { |node| node.kind.var? && node.name == "inner" }.should eq(1)
    final_inner = source.rindex("inner").not_nil!.to_i64
    final_outer = source.rindex("outer").not_nil!.to_i64
    tree.nodes.any? { |node| node.kind.call? && node.name == "inner" && node.span.start_byte == final_inner }.should be_true
    tree.nodes.any? { |node| node.kind.call? && node.name == "outer" && node.span.start_byte == final_outer }.should be_true
    outer_block.children.size.should eq(2)
    inner_block.children.size.should eq(2)
  end

  it "attaches a root local-assignment RHS call-block and retains the later binding" do
    source = "result = values.each do |item|\n  item\nend\nresult\n"
    result = common_call_block_entry_complete!(source, "root-assignment-rhs")
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.first).name == "result"
    end.not_nil!
    target = tree.resolve(assignment.children.first)
    rhs = tree.resolve(assignment.children.last)
    target.kind.var?.should be_true
    rhs.kind.call_with_block?.should be_true
    common_call_block_entry_text(result, rhs.span).should eq("values.each do |item|\n  item\nend")
    block = tree.resolve(rhs.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    final_read_start = source.rindex("result").not_nil!.to_i64
    tree.nodes.any? do |node|
      node.kind.var? && node.name == "result" && node.span.start_byte == final_read_start
    end.should be_true
  end

  [{"zero-argument", "helper()", 0}, {"one-argument", "helper(1)", 1}].each do |label, call_text, argument_count|
    it "admits root ParenthesizedDirect #{label} calls as do-block owners" do
      source = "#{call_text} do |item|\n  item\nend\n"
      result = common_call_block_entry_complete!(source, "root-parenthesized-#{label}")
      tree = result.tree.not_nil!
      wrapper = common_call_block_entry_wrapper!(tree, "helper")
      call = tree.resolve(wrapper.children.first)
      block = tree.resolve(wrapper.children.last)

      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.children.size.should eq(argument_count)
      call.name_span.should_not be_nil
      common_call_block_entry_text(result, call.name_span.not_nil!).should eq("helper")
      common_call_block_entry_text(result, call.span).should eq(call_text)
      block.block_parameters.map(&.name).should eq(["item"])
      block.children.size.should eq(1)
      tree.resolve(block.children.first).name.should eq("item")
    end
  end

  it "preserves typed free-function and nominal-method callback bodies" do
    source = "def build(value : Int32) : Int32\n  helper() do |item|\n    item\n  end\nend\nclass Example\n  def run(value : Int32) : Int32\n    values.each do |item|\n      value\n    end\n  end\nend\n"
    result = common_call_block_entry_complete!(source, "typed-function-and-method-hosts")
    tree = result.tree.not_nil!

    function = tree.nodes.find { |node| node.kind.function_def? && node.name == "build" }.not_nil!
    function_body = tree.resolve(function.children.last)
    function_body.kind.function_body?.should be_true
    function_body.children.size.should eq(1)
    tree.resolve(function_body.children.first).kind.call_with_block?.should be_true

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.method_body?.should be_true
    method_body.children.size.should eq(1)
    method_wrapper = tree.resolve(method_body.children.first)
    method_wrapper.kind.call_with_block?.should be_true
    method_block = tree.resolve(method_wrapper.children.last)
    method_block.block_parameters.map(&.name).should eq(["item"])
    tree.resolve(method_block.children.first).kind.var?.should be_true
    tree.resolve(method_block.children.first).name.should eq("value")
  end

  it "admits a root callback Next with exact CallWithBlock, Block, and transfer edges" do
    source = "work do\n  next\nend\n"
    Digest::SHA256.hexdigest(source).should eq("3adbc9b07c91fceb4a381f91ad658ba56bc5e7b73db6abe740ea66a44a464203")
    result = common_call_block_entry_complete!(source, "root-callback-next-pin-measured")
    tree = result.tree.not_nil!
    wrapper = tree.resolve(result.root.not_nil!)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.ref.should eq(tree.root), "root resolves immutably"
    wrapper.children.size.should eq(2)

    call_ref, block_ref = wrapper.children
    call = tree.resolve(call_ref)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("work")
    call.children.should be_empty
    common_call_block_entry_text(result, call.span).should eq("work")

    block = tree.resolve(block_ref)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    common_call_block_entry_text(result, block.span).should eq("do\n  next\nend")

    transfer_ref = block.children.first
    transfer = tree.resolve(transfer_ref)
    transfer.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    transfer.children.should be_empty
    transfer.ref.should eq(tree.resolve(transfer_ref).ref)
    transfer_start = source.index("next").not_nil!.to_i64
    transfer.span.start_byte.should eq(transfer_start)
    transfer.span.end_byte.should eq(transfer_start + "next".bytesize)
    common_call_block_entry_text(result, transfer.span).should eq("next")

    common_call_block_entry_text(result, wrapper.span).should eq(source.rstrip)
    tree.resolve(call_ref).ref.should eq(call_ref)
    tree.resolve(block_ref).ref.should eq(block_ref)
    tree.resolve(transfer_ref).ref.should eq(transfer_ref)
  end

  it "admits bare and payload Return forms in a root callback body" do
    [
      {"bare", "return", 0},
      {"payload", "return 1", 1},
    ].each do |label, body, payload_count|
      source = "work do\n  #{body}\nend\n"
      result = common_call_block_entry_complete!(source, "root-callback-return-#{label}")
      tree = result.tree.not_nil!
      wrapper = common_call_block_entry_wrapper!(tree, "work")
      block = tree.resolve(wrapper.children.last)
      block.children.size.should eq(1)
      return_node = tree.resolve(block.children.first)
      return_node.kind.should eq(AdamasV2::SyntaxNodeKind::Return)
      return_node.children.size.should eq(payload_count)
      if payload_count == 1
        payload = tree.resolve(return_node.children.first)
        payload.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        common_call_block_entry_text(result, payload.span).should eq("1")
      end
    end
  end

  it "keeps Yield as a source-owned syntax node in a root callback" do
    source = "work do\n  yield\nend\n"
    result = common_call_block_entry_complete!(source, "root-callback-yield-syntax")
    tree = result.tree.not_nil!
    wrapper = common_call_block_entry_wrapper!(tree, "work")
    block = tree.resolve(wrapper.children.last)
    block.children.size.should eq(1)
    yield_node = tree.resolve(block.children.first)
    yield_node.kind.should eq(AdamasV2::SyntaxNodeKind::Yield)
    yield_node.children.should be_empty
    common_call_block_entry_text(result, yield_node.span).should eq("yield")
  end

  it "admits bare and explicit super calls inside an ordinary callback block" do
    [
      {"bare", "work do\n  super\nend\n", AdamasV2::CallForm::Implicit},
      {"parenthesized", "work do\n  super()\nend\n", AdamasV2::CallForm::ParenthesizedDirect},
    ].each do |label, source, form|
      result = common_call_block_entry_complete!(source, "root-callback-super-#{label}")
      tree = result.tree.not_nil!
      wrapper = common_call_block_entry_wrapper!(tree, "work")
      block = tree.resolve(wrapper.children.last)
      block.children.size.should eq(1), label
      call = tree.resolve(block.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
      call.name.should eq("super"), label
      call.call_form.should eq(form), label
      call.children.should be_empty, label
      spelling = label == "bare" ? "super" : "super()"
      common_call_block_entry_text(result, call.span).should eq(spelling), label
    end
  end

  unsupported = [
    {"nested-private-definition", "work do\n  private def hidden\n    1\n  end\nend\n"},
    {"root-cvar-compound-assignment", "@@mutex.synchronize do\n  @@counter += 1_u64\nend\n"},
  ] of Tuple(String, String)

  unsupported.each do |label, source|
    it "keeps #{label} outside the ordinary callback profile" do
      result = common_call_block_entry_tree_free!(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
    end
  end

  it "does not turn a do after a while condition into a call-block suffix" do
    source = "while ready do\n  1\nend\n"
    common_call_block_entry_tree_free!(source, "while-condition-do-boundary")
  end
end
