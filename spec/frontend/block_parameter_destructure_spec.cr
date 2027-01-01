require "../spec_helper"

private def block_parameter_destructure_parse(
  source : String,
  label : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "block-parameter-destructure",
      "mem://block-parameter-destructure/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def block_parameter_destructure_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = block_parameter_destructure_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def block_parameter_destructure_refused!(source : String, label : String) : AdamasV2::ParseResult
  result = block_parameter_destructure_parse(source, label)
  unless result.status == AdamasV2::ParseStatus::Rejected || result.status == AdamasV2::ParseStatus::Unsupported
    fail "#{label}: expected a tree-free refusal, got #{result.status}: #{result.issue.try(&.message)}"
  end
  result.issue.should_not be_nil
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def block_parameter_destructure_line_offset(source : String, name : String, indent : String = "  ") : Int64
  marker = "\n#{indent}#{name}\n"
  source.byte_index(marker).not_nil!.to_i64 + 1 + indent.bytesize
end

private def block_parameter_destructure_node_at(
  tree : AdamasV2::SyntaxTree,
  name : String,
  start_byte : Int64,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.span.start_byte == start_byte && node.span.end_byte == start_byte + name.bytesize
  end.not_nil!
end

private def block_parameter_destructure_block(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find(&.kind.block?).not_nil!
end

describe "recursive call-block parameter destructuring" do
  it "parses the resolver's destructured do-block parameters and binds each leaf" do
    source = "pairs.each do |(root_id, relative_path)|\n  root_id\n  relative_path\nend\n"
    tree = block_parameter_destructure_complete!(source, "resolver-shape")
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.block?).should eq(1)

    parameters = block_parameter_destructure_block(tree).block_parameters
    parameters.size.should eq(1)
    group = parameters.first
    group.tuple?.should be_true
    group.source_span.start_byte.should eq(source.byte_index("(root_id").not_nil!.to_i64)
    group.source_span.end_byte.should eq(source.byte_index(")|").not_nil!.to_i64 + 1)
    group.children.map(&.name).should eq(["root_id", "relative_path"])
    group.named_leaves.map(&.name).should eq(["root_id", "relative_path"])

    {"root_id", "relative_path"}.each do |name|
      offset = block_parameter_destructure_line_offset(source, name)
      node = block_parameter_destructure_node_at(tree, name, offset)
      node.kind.var?.should be_true
      node.name.should eq(name)
    end
  end

  it "binds recursive nested leaves, a discard leaf, and a mixed top-level sibling" do
    source = "records.each do |(root_id, (relative_path, _)), suffix|\n  root_id\n  relative_path\n  suffix\nend\n"
    tree = block_parameter_destructure_complete!(source, "nested-mixed-discard")

    {"root_id", "relative_path", "suffix"}.each do |name|
      node = block_parameter_destructure_node_at(
        tree,
        name,
        block_parameter_destructure_line_offset(source, name)
      )
      node.kind.var?.should be_true
      node.name.should eq(name)
    end
    tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false

    top_level = block_parameter_destructure_block(tree).block_parameters
    top_level.size.should eq(2)
    outer = top_level.first
    outer.tuple?.should be_true
    outer.source_span.start_byte.should eq(source.byte_index("(root_id").not_nil!.to_i64)
    close_marker = ")), suffix|"
    outer.source_span.end_byte.should eq(
      source.byte_index(close_marker).not_nil!.to_i64 + 2
    )
    outer.children.size.should eq(2)
    outer.children.first.tuple?.should be_false
    outer.children.first.name.should eq("root_id")
    outer.children.last.tuple?.should be_true
    outer.children.last.children.map(&.name).should eq(["relative_path", "_"])
    outer.children.last.children.last.discard?.should be_true
    outer.named_leaves.map(&.name).should eq(["root_id", "relative_path"])
    top_level.last.name.should eq("suffix")
  end

  it "binds the same recursive formal shape in brace blocks" do
    source = "records.each { |((root_id, relative_path), suffix)|\n  root_id\n  relative_path\n  suffix\n}\n"
    tree = block_parameter_destructure_complete!(source, "nested-brace")
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.block?).should eq(1)
    {"root_id", "relative_path", "suffix"}.each do |name|
      node = block_parameter_destructure_node_at(
        tree,
        name,
        block_parameter_destructure_line_offset(source, name)
      )
      node.kind.var?.should be_true
    end
  end

  it "binds recursive do and brace formals in a nominal method without leaking them" do
    source = "class RecordSet\n  def visit(records)\n    records.each do |(do_left, do_right)|\n      do_left\n    end\n    records.each { |(brace_left, brace_right)| brace_left }\n    do_left\n  end\nend\n"
    tree = block_parameter_destructure_complete!(source, "nominal-method-do-brace")
    blocks = tree.nodes.select(&.kind.block?)
    blocks.size.should eq(2)
    blocks.each do |block|
      parameters = block.block_parameters
      parameters.size.should eq(1)
      parameters.first.tuple?.should be_true
      parameters.first.named_leaves.size.should eq(2)
    end

    {"do_left", "brace_left"}.each do |name|
      tree.nodes.any? { |node| node.kind.var? && node.name == name }.should be_true
    end
    after_block = source.byte_index("\n    do_left\n").not_nil!.to_i64 + "\n    ".bytesize
    after_reference = block_parameter_destructure_node_at(tree, "do_left", after_block)
    after_reference.kind.call?.should be_true
  end

  it "accepts a one-name group and measured nested trailing commas" do
    one_name = "items.each do |(a)|\n  a\nend\n"
    one_name_tree = block_parameter_destructure_complete!(one_name, "one-name-group")
    one_name_node = block_parameter_destructure_node_at(
      one_name_tree, "a", block_parameter_destructure_line_offset(one_name, "a")
    )
    one_name_node.kind.var?.should be_true
    one_name_group = block_parameter_destructure_block(one_name_tree).block_parameters.first
    one_name_group.tuple?.should be_true
    one_name_group.children.map(&.name).should eq(["a"])
    one_name_group.named_leaves.map(&.name).should eq(["a"])

    trailing = "items.each do |((a, (b, _),),)|\n  a\n  b\nend\n"
    trailing_tree = block_parameter_destructure_complete!(trailing, "nested-trailing-commas")
    trailing_group = block_parameter_destructure_block(trailing_tree).block_parameters.first
    trailing_group.tuple?.should be_true
    trailing_group.children.size.should eq(1)
    trailing_group.children.first.tuple?.should be_true
    trailing_group.named_leaves.map(&.name).should eq(["a", "b"])
    {"a", "b"}.each do |name|
      node = block_parameter_destructure_node_at(
        trailing_tree,
        name,
        block_parameter_destructure_line_offset(trailing, name)
      )
      node.kind.var?.should be_true
    end
  end

  it "parses nested formal groups within budget and refuses beyond a low nesting budget" do
    depth = 24
    formal = String.build do |io|
      depth.times { io << '(' }
      io << "leaf"
      depth.times { io << ')' }
    end
    source = "items.each do |#{formal}|\n  leaf\nend\n"

    tree = block_parameter_destructure_complete!(source, "nested-formal-near-limit")
    parameter = block_parameter_destructure_block(tree).block_parameters.first
    observed_depth = 0
    current = parameter
    while current.tuple?
      observed_depth += 1
      children = current.children
      children.size.should eq(1)
      current = children.first
    end
    observed_depth.should eq(depth)
    current.name.should eq("leaf")
    current.name_span.start_byte.should eq(source.byte_index("leaf").not_nil!.to_i64)

    limited = block_parameter_destructure_parse(
      source,
      "nested-formal-low-budget",
      AdamasV2::ParseBudget.new(max_nesting: 2)
    )
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    limited.root.should be_nil
    limited.tree.should be_nil
  end

  it "accepts the measured newline and opener-comment layouts" do
    comment_after_open = "items.each do |(\n  # after opener\n  a, b)|\n  a\n  b\nend\n"
    comment_tree = block_parameter_destructure_complete!(comment_after_open, "comment-after-open")
    {"a", "b"}.each do |name|
      block_parameter_destructure_node_at(
        comment_tree,
        name,
        block_parameter_destructure_line_offset(comment_after_open, name)
      ).kind.var?.should be_true
    end

    newline_before_delimiters = "items.each do |(a\n, b\n)|\n  a\n  b\nend\n"
    newline_tree = block_parameter_destructure_complete!(newline_before_delimiters, "newline-before-delimiters")
    {"a", "b"}.each do |name|
      block_parameter_destructure_node_at(
        newline_tree,
        name,
        block_parameter_destructure_line_offset(newline_before_delimiters, name)
      ).kind.var?.should be_true
    end
  end

  it "keeps destructured bindings local while allowing captured outer locals" do
    source = "captured = 1\npairs.each do |(root_id, relative_path)|\n  captured\n  root_id\n  relative_path\nend\ncaptured\nroot_id\n"
    tree = block_parameter_destructure_complete!(source, "scope-and-capture")

    captured_body = block_parameter_destructure_node_at(
      tree, "captured", block_parameter_destructure_line_offset(source, "captured")
    )
    captured_body.kind.var?.should be_true
    captured_after = block_parameter_destructure_node_at(
      tree, "captured", source.rindex("captured").not_nil!.to_i64
    )
    captured_after.kind.var?.should be_true

    root_body = block_parameter_destructure_node_at(
      tree, "root_id", block_parameter_destructure_line_offset(source, "root_id")
    )
    root_body.kind.var?.should be_true
    root_after = block_parameter_destructure_node_at(tree, "root_id", source.rindex("root_id").not_nil!.to_i64)
    root_after.kind.call?.should be_true
  end

  it "rejects duplicate names across nested and sibling groups without publishing a tree" do
    source = "items.each do |(a, b), a|\n  a\nend\n"
    block_parameter_destructure_refused!(source, "duplicate-across-groups")
  end

  it "keeps empty, unterminated, and out-of-slice formal forms tree-free" do
    [
      {"empty-group", "items.each do |()|\n  nil\nend\n"},
      {"missing-close", "pairs.each do |(root_id, relative_path|\n  root_id\nend\n"},
      {"splat-leaf", "pairs.each do |(root_id, *relative_path)|\n  root_id\nend\n"},
      {"typed-leaf", "pairs.each do |(root_id : Int32, relative_path)|\n  root_id\nend\n"},
      {"default-leaf", "pairs.each do |(root_id = fallback, relative_path)|\n  root_id\nend\n"},
    ].each do |label, source|
      block_parameter_destructure_refused!(source, label)
    end
  end

  it "keeps discard leaves unreadable in the body" do
    source = "pairs.each do |(_, relative_path)|\n  _\nend\n"
    result = block_parameter_destructure_refused!(source, "body-discard-unreadable")
    # Crystal parses such a read and refuses it only later.
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("'_' as a value is outside the parser slice")
  end
end
