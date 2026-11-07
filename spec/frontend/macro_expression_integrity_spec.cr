require "../spec_helper"

private def macro_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-expression-integrity", "mem://macro-expression-integrity/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def macro_expression_source_only_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-expression-integrity", "mem://macro-expression-integrity/source-only/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "source-only-#{label}")
  root = AdamasV2::NodeRef.new(arena, 0_i64)
  nop = AdamasV2::SyntaxNode.new(
    root,
    AdamasV2::SyntaxNodeKind::Nop,
    AdamasV2::SourceSpan.new(revision, 0_i64, 0_i64),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, root, [nop])
end

private def macro_expression_expect_incomplete_marker_scan(source : String, label : String) : Nil
  error = expect_raises(ArgumentError) do
    macro_expression_source_only_tree(source, label)
  end
  error.message.should eq("macro ownership requires a complete scanner pass"), label
end

private def macro_expression_expect_forged_wrapper_without_openers(label : String) : Nil
  source = " item "
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-expression-integrity", "mem://macro-expression-integrity/forged/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-wrapper-#{label}")
  child_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  root = AdamasV2::NodeRef.new(arena, 1_i64)
  child = AdamasV2::SyntaxNode.new(
    child_ref,
    AdamasV2::SyntaxNodeKind.parse("Var"),
    AdamasV2::SourceSpan.new(revision, 1_i64, 5_i64),
    "item",
    nil,
    [] of AdamasV2::NodeRef,
    nil,
    AdamasV2::SourceSpan.new(revision, 1_i64, 5_i64)
  )
  wrapper = AdamasV2::SyntaxNode.new(
    root,
    AdamasV2::SyntaxNodeKind.parse("MacroOutputExpression"),
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    nil,
    nil,
    [child_ref]
  )
  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, root, [child, wrapper])
  end
end

private def macro_expression_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = macro_expression_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def macro_expression_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  node.span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def macro_expression_find!(tree : AdamasV2::SyntaxTree, kind_name : String) : AdamasV2::SyntaxNode
  matches = tree.nodes.select { |node| node.kind.to_s == kind_name }
  matches.size.should eq(1), "expected one #{kind_name} node"
  matches.first
end

private def macro_expression_expect_no_tree(source : String, label : String) : AdamasV2::ParseResult
  result = macro_expression_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil, label
  result.issue.should_not be_nil, label
  result
end

private def macro_expression_expect_unsupported(source : String, label : String) : Nil
  result = macro_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
end

private def macro_expression_copy(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  value : String? = node.value,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  end_span : AdamasV2::SourceSpan? = node.end_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    name,
    value,
    children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout
  )
end

private def macro_expression_tree_nodes_with(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  nodes = tree.nodes
  nodes[replacement.ref.index.to_i32] = replacement
  nodes
end

private def macro_expression_shifted_byte(byte : Int64, threshold : Int64, delta : Int64) : Int64
  byte >= threshold ? byte + delta : byte
end

private def macro_expression_shifted_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
  threshold : Int64,
  delta : Int64,
) : AdamasV2::SourceSpan?
  return nil unless span
  AdamasV2::SourceSpan.new(
    revision,
    macro_expression_shifted_byte(span.not_nil!.start_byte, threshold, delta),
    macro_expression_shifted_byte(span.not_nil!.end_byte, threshold, delta)
  )
end

private def macro_expression_rebase_with_inserted_bytes(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  insertion_offset : Int64,
  inserted_bytes : Int64,
) : AdamasV2::SyntaxTree
  (source.bytesize.to_i64 - tree.revision.bytes.size.to_i64).should eq(inserted_bytes)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-expression-integrity", "mem://macro-expression-integrity/rebased/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "rebased-#{label}")
  refs = {} of Int32 => AdamasV2::NodeRef
  tree.nodes.each do |node|
    refs[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, node.ref.index)
  end
  nodes = tree.nodes.map do |node|
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      AdamasV2::SourceSpan.new(
        revision,
        macro_expression_shifted_byte(node.span.start_byte, insertion_offset, inserted_bytes),
        macro_expression_shifted_byte(node.span.end_byte, insertion_offset, inserted_bytes)
      ),
      node.name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
      node.call_form,
      macro_expression_shifted_span(node.name_span, revision, insertion_offset, inserted_bytes),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      macro_expression_shifted_span(node.end_span, revision, insertion_offset, inserted_bytes),
      node.integer_literal,
      node.block_parameters,
      macro_expression_shifted_span(node.header_span, revision, insertion_offset, inserted_bytes),
      node.multi_assignment_layout
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def macro_expression_subtree_tree(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::SyntaxNode,
  label : String,
  replacement : AdamasV2::SyntaxNode? = nil,
) : AdamasV2::SyntaxTree
  source_nodes = tree.nodes
  selected = [] of Int32
  pending = [root.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if selected.includes?(index)

    selected << index
    source_node = if replacement && replacement.not_nil!.ref.index.to_i32 == index
                    replacement.not_nil!
                  else
                    source_nodes[index]
                  end
    source_node.children.each { |child| pending << child.index.to_i32 }
  end

  ordered_indices = selected.sort
  arena = AdamasV2::ArenaId.create(tree.revision, "macro-expression-subtree-#{label}")
  refs = {} of Int32 => AdamasV2::NodeRef
  ordered_indices.each_with_index do |old_index, new_index|
    refs[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end

  nodes = ordered_indices.map do |old_index|
    node = if replacement && replacement.not_nil!.ref.index.to_i32 == old_index
             replacement.not_nil!
           else
             source_nodes[old_index]
           end
    children = node.children.map { |child| refs[child.index.to_i32] }
    AdamasV2::SyntaxNode.new(
      refs[old_index],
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
      node.header_span,
      node.multi_assignment_layout
    )
  end

  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[root.ref.index.to_i32], nodes)
end

private def macro_expression_reject_forged_tree(
  tree : AdamasV2::SyntaxTree,
  nodes : Array(AdamasV2::SyntaxNode),
  label : String,
) : Nil
  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
  error.message.should_not be_nil, label
  error.message.not_nil!.should_not be_empty, label
end

describe "macro expression wrapper source integrity" do
  it "publishes one source-owned child for control and output wrappers" do
    [
      {"control", "{% macro_name %}\n", "MacroExpression", "macro_name"},
      {"output", "{{ macro_name }}\n", "MacroOutputExpression", "macro_name"},
    ].each do |label, source, wrapper_kind, child_text|
      tree = macro_expression_complete!(source, "single-#{label}")
      wrapper = macro_expression_find!(tree, wrapper_kind)
      wrapper.children.size.should eq(1), label
      macro_expression_text(tree, wrapper).should eq(source.rstrip), label
      child = tree.resolve(wrapper.children.first)
      macro_expression_text(tree, child).should eq(child_text), label
      child.span.start_byte.should be >= wrapper.span.start_byte, label
      child.span.end_byte.should be <= wrapper.span.end_byte, label
      child.kind.var?.should be_true, label
      child.name.should eq("macro_name"), label
    end
  end

  it "shares assignment bindings with the enclosing source sequence" do
    [
      {"control", "{% macro_bound = 1 %}\nmacro_bound\n", "MacroExpression"},
      {"output", "{{ macro_bound = 1 }}\nmacro_bound\n", "MacroOutputExpression"},
    ].each do |label, source, wrapper_kind|
      tree = macro_expression_complete!(source, "binding-#{label}")
      wrapper = macro_expression_find!(tree, wrapper_kind)
      wrapper.children.size.should eq(1), label
      assignment = tree.resolve(wrapper.children.first)
      assignment.kind.assign?.should be_true, label
      assignment.children.size.should eq(2), label
      target = tree.resolve(assignment.children.first)
      target.kind.var?.should be_true, label
      target.name.should eq("macro_bound"), label
      value = tree.resolve(assignment.children.last)
      value.kind.to_s.should eq("NumberLiteral"), label
      value.value.should eq("1"), label

      following_read = tree.nodes.find do |node|
        node.kind.var? && node.name == "macro_bound" && node.span.start_byte >= wrapper.span.end_byte
      end.not_nil!
      macro_expression_text(tree, following_read).should eq("macro_bound"), label
    end
  end

  it "restores ordinary name classification after a macro wrapper" do
    source = "{% macro_only_name %}\nmacro_only_name\n"
    tree = macro_expression_complete!(source, "macro-name-mode-restoration")
    wrapper = macro_expression_find!(tree, "MacroExpression")
    macro_child = tree.resolve(wrapper.children.first)
    macro_child.kind.var?.should be_true
    macro_child.name.should eq("macro_only_name")

    following = tree.nodes.find do |node|
      node.kind.call? && node.name == "macro_only_name" && node.span.start_byte >= wrapper.span.end_byte
    end.not_nil!
    macro_expression_text(tree, following).should eq("macro_only_name")
  end

  it "keeps a control sequence inside its wrapper and preserves the following sibling" do
    source = "{% macro_sequence = 1; macro_sequence %}\nmacro_sequence\n"
    tree = macro_expression_complete!(source, "control-sequence-and-sibling")
    wrapper = macro_expression_find!(tree, "MacroExpression")
    wrapper.children.size.should eq(1)
    sequence = tree.resolve(wrapper.children.first)
    sequence.kind.to_s.should eq("Expressions")
    sequence.children.size.should eq(2)
    assignment = tree.resolve(sequence.children.first)
    assignment.kind.assign?.should be_true
    sequence_read = tree.resolve(sequence.children.last)
    sequence_read.kind.var?.should be_true
    sequence_read.name.should eq("macro_sequence")

    following_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "macro_sequence" && node.span.start_byte >= wrapper.span.end_byte
    end.not_nil!
    macro_expression_text(tree, following_read).should eq("macro_sequence")
    following_read.span.start_byte.should be > wrapper.span.end_byte
  end

  it "represents an empty control wrapper with one empty child" do
    source = "{% %}\n"
    tree = macro_expression_complete!(source, "empty-control-wrapper")
    wrapper = macro_expression_find!(tree, "MacroExpression")
    wrapper.children.size.should eq(1)
    tree.resolve(wrapper.children.first).kind.to_s.should eq("Nop")
    macro_expression_text(tree, wrapper).should eq("{% %}")
  end

  it "preserves Return, Break, and Next atoms in output and control wrappers" do
    cases = [
      {"return-value-output", "{{ return 1 }}\n", "MacroOutputExpression", "Return", "return 1", true},
      {"break-value-output", "{{ break 1 }}\n", "MacroOutputExpression", "Break", "break 1", true},
      {"next-value-output", "{{ next 1 }}\n", "MacroOutputExpression", "Next", "next 1", true},
      {"return-empty-output", "{{ return }}\n", "MacroOutputExpression", "Return", "return", false},
      {"break-empty-output", "{{ break }}\n", "MacroOutputExpression", "Break", "break", false},
      {"next-empty-output", "{{ next }}\n", "MacroOutputExpression", "Next", "next", false},
      {"return-value-control", "{% return 1 %}\n", "MacroExpression", "Return", "return 1", true},
      {"return-empty-control", "{% return %}\n", "MacroExpression", "Return", "return", false},
    ]

    cases.each do |label, source, wrapper_kind, transfer_kind, transfer_text, has_payload|
      tree = macro_expression_complete!(source, label)
      wrapper = macro_expression_find!(tree, wrapper_kind)
      wrapper.children.size.should eq(1)
      transfer = tree.resolve(wrapper.children.first)
      transfer.kind.to_s.should eq(transfer_kind), label
      macro_expression_text(tree, transfer).should eq(transfer_text), label
      transfer.children.size.should eq(has_payload ? 1 : 0), label
      if has_payload
        tree.resolve(transfer.children.first).kind.number_literal?.should be_true
      end
    end
  end

  it "rejects malformed openers, mismatched closers, and missing closes without publishing a tree" do
    [
      {"wrong-output-close", "{{ 1 %}\n"},
      {"wrong-control-close", "{% 1 }}\n"},
      {"missing-output-close-before-sibling", "{{ 1 }\n2\n"},
      {"missing-control-close-before-sibling", "{% 1 %\n2\n"},
      {"crossed-nested-delimiters", "{{ [1, {2, 3] }}\n"},
    ].each do |label, source|
      result = macro_expression_expect_no_tree(source, label)
      result.issue.not_nil!.range.validate_for!(result.revision)
    end
  end

  it "keeps output mode to one expression and refuses nested macro wrappers" do
    [
      {"output-sequence", "{{ left; right }}\n"},
      {"nested-output-in-output", "{{ {{ inner_name }} }}\n"},
      {"nested-control-in-output", "{{ {% inner_name %} }}\n"},
    ].each do |label, source|
      macro_expression_expect_no_tree(source, label)
    end
  end

  it "admits control-flow bodies but keeps context-sensitive macro type queries tree-free" do
    source = "{% if ready? %}yes{% else %}no{% end %}\n"
    tree = macro_expression_complete!(source, "control-flow-body")
    conditional = macro_expression_find!(tree, "MacroTemplateIf")
    conditional.children.size.should eq(3)
    condition = tree.resolve(conditional.children[0])
    condition.kind.to_s.should eq("Var")
    condition.name.should eq("ready?")
    macro_expression_text(tree, condition).should eq("ready?")
    then_body = tree.resolve(conditional.children[1])
    then_body.kind.to_s.should eq("MacroTemplateBody")
    macro_expression_text(tree, then_body).should eq("yes")
    alternate = tree.resolve(conditional.children[2])
    alternate.kind.to_s.should eq("MacroTemplateElse")
    alternate.children.size.should eq(1)
    else_body = tree.resolve(alternate.children.first)
    else_body.kind.to_s.should eq("MacroTemplateBody")
    macro_expression_text(tree, else_body).should eq("no")

    macro_expression_expect_unsupported("def macro_host\n  {{ @type }}\nend\n", "method-macro-type-query")
    macro_expression_expect_unsupported("def macro_host\n  {{ \"\#{@type}\" }}\nend\n", "interpolated-macro-type-query")
  end

  it "admits an assignment expression in a macro conditional header" do
    source = "{% if config_version = read_file?(config_path) %}body{% end %}\n"
    tree = macro_expression_complete!(source, "conditional-assignment-header")
    conditional = macro_expression_find!(tree, "MacroTemplateIf")
    condition = tree.resolve(conditional.children.first)
    condition.kind.assign?.should be_true
    macro_expression_text(tree, condition).should eq("config_version = read_file?(config_path)")
  end

  it "accepts text that merely spells the context-sensitive macro type name" do
    source = "{{ \"@type\" }}\n"
    tree = macro_expression_complete!(source, "macro-type-text")
    wrapper = macro_expression_find!(tree, "MacroOutputExpression")
    wrapper.children.size.should eq(1)
    literal = tree.resolve(wrapper.children.first)
    literal.kind.to_s.should eq("StringLiteral")
    macro_expression_text(tree, literal).should eq("\"@type\"")
  end

  it "requires exact wrapper ancestry for macro-contained aggregates and scalar nodes" do
    cases = [
      {"tuple", "{{ {1, 2} }}", "MacroOutputExpression", "TupleLiteral"},
      {"array", "{{ [1, 2] }}", "MacroOutputExpression", "NonemptyArrayLiteral"},
      {"hash", "{{ {1 => 2} }}", "MacroOutputExpression", "NonemptyHashLiteral"},
      {"output-number", "{{ 1 }}", "MacroOutputExpression", "NumberLiteral"},
      {"output-variable", "{{ item }}", "MacroOutputExpression", "Var"},
      {"control-number", "{% 1 %}", "MacroExpression", "NumberLiteral"},
      {"control-variable", "{% item %}", "MacroExpression", "Var"},
    ]

    cases.each do |label, source, wrapper_kind, body_kind|
      tree = macro_expression_complete!(source, "owned-#{label}")
      wrapper = macro_expression_find!(tree, wrapper_kind)
      body = tree.resolve(wrapper.children.first)
      body.kind.to_s.should eq(body_kind), label
      wrapper.span.start_byte.should eq(0_i64), label
      wrapper.span.end_byte.should eq(source.bytesize.to_i64), label

      expect_raises(ArgumentError) do
        macro_expression_subtree_tree(tree, body, "wrapperless-#{label}")
      end
    end

    empty_control = macro_expression_complete!("{% %}\n", "owned-empty-control")
    control = macro_expression_find!(empty_control, "MacroExpression")
    empty_body = empty_control.resolve(control.children.first)
    empty_body.kind.nop?.should be_true
    empty_body.span.start_byte.should eq(control.span.end_byte - 2)
    empty_body.span.end_byte.should eq(empty_body.span.start_byte)
    expect_raises(ArgumentError) do
      macro_expression_subtree_tree(empty_control, empty_body, "wrapperless-empty-control")
    end
  end

  it "keeps marker-looking text inside ordinary strings and comments outside macro ownership" do
    source = "text = \"{{ 1 }}\"\n# {{ {1, 2} }}\nvalue = [3, 4]\n"
    tree = macro_expression_complete!(source, "opaque-marker-text")
    tree.nodes.any? { |node| node.kind.macro_expression? || node.kind.macro_output_expression? }.should be_false
    tree.nodes.any? { |node| node.kind.nonempty_array_literal? }.should be_true
  end

  it "treats opener-free source as a complete empty macro inventory" do
    interpolation_open = String.build do |builder|
      builder << '#' << '{'
    end
    [
      {"close-only", "# close markers: }} and %}\nvalue = 1\n"},
      {"percent-q", "value = %q!" + interpolation_open + "yield}!\n"},
      {"percent-Q", "value = %Q!plain text!\n"},
      {"regex", "value = /plain text/\n"},
    ].each do |label, source|
      tree = macro_expression_source_only_tree(source, "opener-free-#{label}")
      tree.resolve(tree.root).kind.nop?.should be_true, label
    end
  end

  it "keeps macro marker scanning complete across pointer-to-pointer FFI types" do
    source = "{% begin %}body{% end %}\nlib PtrProbe\n  fun load(value : UInt8**)\nend\n"
    tree = macro_expression_complete!(source, "macro-pointer-to-pointer-ffi")

    macro_expression_find!(tree, "MacroTemplateBegin")
    function = macro_expression_find!(tree, "LibFunctionDecl")
    function.name.should eq("load")
  end

  it "keeps opener-looking bytes and typed openers fail-closed after unsupported scanner context" do
    [
      {"opaque-percent-q", "value = %q!{{!\n"},
      {"typed-opener-before-unsupported", "{{ item }}\nvalue = %q!plain!\n"},
      {"typed-opener-after-unsupported", "value = %q!plain!\n{{ item }}\n"},
      {"unowned-double-star", "{{ item }}\nvalue = 2 ** 3\n"},
    ].each do |label, source|
      macro_expression_expect_incomplete_marker_scan(source, "fail-closed-#{label}")
    end
  end

  it "rejects a forged macro wrapper when no opener bytes exist" do
    macro_expression_expect_forged_wrapper_without_openers("no-opener-source")
  end

  it "does not authorize a macro wrapper from regex-literal marker bytes" do
    source = "/{{ item }}/\n"
    parsed = macro_expression_complete!(source, "regex-marker-decoy")
    regexes = parsed.nodes.select { |node| node.kind.to_s == "RegexLiteral" }
    regexes.size.should eq(1)
    macro_expression_text(parsed, regexes.first).should eq("/{{ item }}/")
    parsed.nodes.any? do |node|
      node.kind.macro_expression? || node.kind.macro_output_expression?
    end.should be_false

    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("macro-expression-integrity", "mem://macro-expression-integrity/forged/regex-marker-decoy", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-regex-marker-decoy")
    child_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    root = AdamasV2::NodeRef.new(arena, 1_i64)
    child_span = AdamasV2::SourceSpan.new(revision, 4_i64, 8_i64)
    child = AdamasV2::SyntaxNode.new(
      child_ref,
      AdamasV2::SyntaxNodeKind.parse("Var"),
      child_span,
      "item",
      nil,
      [] of AdamasV2::NodeRef,
      nil,
      nil
    )
    wrapper = AdamasV2::SyntaxNode.new(
      root,
      AdamasV2::SyntaxNodeKind.parse("MacroOutputExpression"),
      AdamasV2::SourceSpan.new(revision, 1_i64, 11_i64),
      nil,
      nil,
      [child_ref]
    )

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, root, [child, wrapper])
    end
  end

  it "scans live macro output inside regex interpolation but ignores regex text markers" do
    interpolation_open = String.build do |builder|
      builder << '#' << '{'
    end
    live_macro = "{{ item }}"
    source = "pattern = /text{{ item }}" + interpolation_open + live_macro + "}/\n"

    tree = macro_expression_complete!(source, "regex-text-decoy-and-live-interpolation")
    regex = macro_expression_find!(tree, "RegexLiteral")
    macro_expression_text(tree, regex).should eq("/text{{ item }}" + interpolation_open + live_macro + "}/")
    pieces = regex.children.map { |child| tree.resolve(child) }
    pieces.map(&.kind.to_s).should eq(["StringInterpolationText", "StringInterpolationExpression"])
    pieces.first.value.should eq("text{{ item }}")

    interpolation = pieces.last
    interpolation.children.size.should eq(1)
    wrapper = tree.resolve(interpolation.children.first)
    wrapper.kind.macro_output_expression?.should be_true
    macro_expression_text(tree, wrapper).should eq(live_macro)
    wrapper.span.start_byte.should eq(source.rindex(live_macro).not_nil!.to_i64)
    wrapper.children.size.should eq(1)
    value = tree.resolve(wrapper.children.first)
    value.kind.var?.should be_true
    value.name.should eq("item")
    tree.nodes.count(&.kind.macro_output_expression?).should eq(1)

    macro_expression_expect_incomplete_marker_scan(source, "regex-live-interpolation-owner-omitted")
  end

  it "does not let candidate division calls seed both regex delimiters" do
    source = "receiver /{{ item }}/ + 2\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("macro-expression-integrity", "mem://macro-expression-integrity/forged/regex-operator-seeds", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-regex-operator-seeds")
    refs = (0_i64...7_i64).map { |index| AdamasV2::NodeRef.new(arena, index) }
    item = AdamasV2::SyntaxNode.new(
      refs[1], AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 13_i64, 17_i64),
      "item", nil, [] of AdamasV2::NodeRef
    )
    wrapper = AdamasV2::SyntaxNode.new(
      refs[2], AdamasV2::SyntaxNodeKind::MacroOutputExpression,
      AdamasV2::SourceSpan.new(revision, 10_i64, 20_i64), nil, nil, [refs[1]]
    )
    inner_division = AdamasV2::SyntaxNode.new(
      refs[3], AdamasV2::SyntaxNodeKind::Call, AdamasV2::SourceSpan.new(revision, 0_i64, 20_i64),
      "/", nil, [refs[0], refs[2]],
      call_form: AdamasV2::CallForm::Operator,
      name_span: AdamasV2::SourceSpan.new(revision, 9_i64, 10_i64)
    )
    number = AdamasV2::SyntaxNode.new(
      refs[4], AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 24_i64, 25_i64), nil, "2", [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    unary_plus = AdamasV2::SyntaxNode.new(
      refs[5], AdamasV2::SyntaxNodeKind::Call, AdamasV2::SourceSpan.new(revision, 22_i64, 25_i64),
      "+", nil, [refs[4]], call_form: AdamasV2::CallForm::Operator
    )
    outer_division = AdamasV2::SyntaxNode.new(
      refs[6], AdamasV2::SyntaxNodeKind::Call, AdamasV2::SourceSpan.new(revision, 0_i64, 25_i64),
      "/", nil, [refs[3], refs[5]],
      call_form: AdamasV2::CallForm::Operator,
      name_span: AdamasV2::SourceSpan.new(revision, 20_i64, 21_i64)
    )

    # Pin parses this source as a receiver call whose RegexLiteral argument is
    # the receiver of binary + 2. These forged operator Calls try to reinterpret
    # both regex slashes as division and use the braces inside the regex as a
    # macro wrapper. Exercise both the ordinary Var span and a forged Var that
    # absorbs the preceding source space; the scanner must consult that byte
    # even when the candidate Call claims it as part of the left operand.
    [{"receiver", 8_i64}, {"receiver ", 9_i64}].each do |variant|
      receiver = AdamasV2::SyntaxNode.new(
        refs[0], AdamasV2::SyntaxNodeKind::Var,
        AdamasV2::SourceSpan.new(revision, 0_i64, variant[1]),
        variant[0], nil, [] of AdamasV2::NodeRef
      )
      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(
          revision, arena, refs[6], [receiver, item, wrapper, inner_division, number, unary_plus, outer_division]
        )
      end
      error.message.should eq("macro expression wrapper requires one mode-correct, source-owned body")
    end
  end

  it "rejects forged wrapper modes, child ownership, source bounds, and metadata" do
    control_tree = macro_expression_complete!("{% item %}\n", "forged-control-donor")
    control = macro_expression_find!(control_tree, "MacroExpression")
    output_kind = AdamasV2::SyntaxNodeKind.parse("MacroOutputExpression")
    wrong_mode = macro_expression_copy(control, kind: output_kind)
    macro_expression_reject_forged_tree(
      control_tree,
      macro_expression_tree_nodes_with(control_tree, wrong_mode),
      "control wrapper cannot claim output mode"
    )

    output_tree = macro_expression_complete!("{{ item }}\n", "forged-output-donor")
    output = macro_expression_find!(output_tree, "MacroOutputExpression")
    control_kind = AdamasV2::SyntaxNodeKind.parse("MacroExpression")
    wrong_output_mode = macro_expression_copy(output, kind: control_kind)
    macro_expression_reject_forged_tree(
      output_tree,
      macro_expression_tree_nodes_with(output_tree, wrong_output_mode),
      "output wrapper cannot claim control mode"
    )

    body = control_tree.resolve(control.children.first)
    body.kind.var?.should be_true
    body.name.should eq("item")
    macro_expression_text(control_tree, body).should eq("item")
    counterfeit_call = macro_expression_copy(
      body,
      kind: AdamasV2::SyntaxNodeKind::Call,
      call_form: AdamasV2::CallForm::Implicit,
      name_span: body.span
    )
    macro_expression_reject_forged_tree(
      control_tree,
      macro_expression_tree_nodes_with(control_tree, counterfeit_call),
      "macro body cannot change name classification while retaining its source"
    )

    shorter = macro_expression_copy(
      control,
      span: AdamasV2::SourceSpan.new(control_tree.revision, control.span.start_byte, control.span.end_byte - 1)
    )
    macro_expression_reject_forged_tree(
      control_tree,
      macro_expression_tree_nodes_with(control_tree, shorter),
      "wrapper cannot omit its authenticated close"
    )

    metadata = macro_expression_copy(control, name: "forged-wrapper-name")
    macro_expression_reject_forged_tree(
      control_tree,
      macro_expression_tree_nodes_with(control_tree, metadata),
      "wrapper cannot carry unrelated name metadata"
    )

    sibling_tree = macro_expression_complete!("{% a %}\nb\n", "forged-child-donor")
    sibling_wrapper = macro_expression_find!(sibling_tree, "MacroExpression")
    sibling = sibling_tree.nodes.find do |node|
      node.kind.call? && node.name == "b"
    end.not_nil!
    sibling.kind.call?.should be_true
    sibling.name.should eq("b")
    macro_expression_text(sibling_tree, sibling).should eq("b")
    sibling.span.start_byte.should be > sibling_wrapper.span.end_byte
    reparented = macro_expression_copy(sibling_wrapper, children: [sibling.ref])
    macro_expression_reject_forged_tree(
      sibling_tree,
      macro_expression_tree_nodes_with(sibling_tree, reparented),
      "wrapper cannot adopt a following sibling as its child"
    )

    swallowed_sibling = macro_expression_copy(
      sibling_wrapper,
      span: AdamasV2::SourceSpan.new(
        sibling_tree.revision,
        sibling_wrapper.span.start_byte,
        sibling.span.end_byte
      )
    )
    macro_expression_reject_forged_tree(
      sibling_tree,
      macro_expression_tree_nodes_with(sibling_tree, swallowed_sibling),
      "wrapper cannot extend across a following sibling"
    )
  end

  it "source-owns a standalone macro begin body and its exact close marker" do
    source = "{% begin %}{{ hidden_call() }}\ndef generated_from_template\n  generated_call()\nend\n{% end %}\n1\n"
    tree = macro_expression_complete!(source, "standalone-macro-begin")
    begin_node = macro_expression_find!(tree, "MacroTemplateBegin")
    begin_node.children.size.should eq(1)
    body = tree.resolve(begin_node.children.first)
    body.kind.macro_template_body?.should be_true
    begin_node.span.start_byte.should eq(0_i64)
    begin_node.span.end_byte.should eq(begin_node.end_span.not_nil!.end_byte)
    closing_marker_start = source.index("{% end %}").not_nil!.to_i64
    closing_token = begin_node.end_span.not_nil!
    closing_token.start_byte.should eq(closing_marker_start + 7)
    closing_token.end_byte.should eq(closing_marker_start + 9)
    String.new(tree.revision.bytes[closing_token.start_byte.to_i...closing_token.end_byte.to_i]).should eq("%}")
    macro_expression_text(tree, body).should contain("def generated_from_template")
    tree.nodes.any? { |node| node.kind.to_s == "MacroTemplateOutput" }.should be_true
    tree.nodes.any? do |node|
      node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef) &&
        node.name == "generated_from_template"
    end.should be_false

    # A body subtree cannot stand in for its standalone begin/end owner.
    expect_raises(ArgumentError) do
      macro_expression_subtree_tree(tree, body, "standalone-begin-body-without-owner")
    end

    two_blocks = "{% begin %}first{% end %}\n{% begin %}second{% end %}\n1\n"
    paired_tree = macro_expression_complete!(two_blocks, "standalone-begin-close-donor")
    begin_nodes = paired_tree.nodes.select { |node| node.kind.to_s == "MacroTemplateBegin" }.sort_by(&.span.start_byte)
    begin_nodes.size.should eq(2)
    first = begin_nodes.first
    second = begin_nodes.last
    stolen_close = macro_expression_copy(
      first,
      span: AdamasV2::SourceSpan.new(paired_tree.revision, first.span.start_byte, second.span.end_byte),
      end_span: second.end_span
    )
    macro_expression_reject_forged_tree(
      paired_tree,
      macro_expression_tree_nodes_with(paired_tree, stolen_close),
      "standalone begin cannot borrow a later sibling's close or hide the intervening body"
    )

    donor = macro_expression_complete!("{% begin %}raw{% end %}\n1\n", "standalone-begin-source-donor")
    rebased_positive = macro_expression_rebase_with_inserted_bytes(
      donor,
      "{% begin  %}raw{% end %}\n1\n",
      "standalone-begin-horizontal-header-gap",
      8_i64,
      1_i64
    )
    macro_expression_find!(rebased_positive, "MacroTemplateBegin").kind.to_s.should eq("MacroTemplateBegin")

    [
      {"begin-header-expression", "{% begin 1 %}raw{% end %}\n1\n", 8_i64},
      {"if-control-word", "{% if true %}raw{% end %}\n1\n", 11_i64},
    ].each do |label, forged_source, insertion_offset|
      expect_raises(ArgumentError) do
        macro_expression_rebase_with_inserted_bytes(
          donor,
          forged_source,
          label,
          insertion_offset,
          2_i64
        )
      end
    end
  end

  it "does not authenticate a standalone for body without its owner" do
    source = "{% for item in items %}fun hidden() : Int32{% end %}\n1\n"
    tree = macro_expression_complete!(source, "standalone-macro-for")
    loop_node = macro_expression_find!(tree, "MacroTemplateFor")
    loop_node.children.size.should be >= 3
    body = tree.resolve(loop_node.children.last)
    body.kind.macro_template_body?.should be_true

    expect_raises(ArgumentError) do
      macro_expression_subtree_tree(tree, body, "standalone-for-body-without-owner")
    end
  end

  it "authenticates conditional opener, condition extent, and nested elsif header" do
    source = "{% if ready %}body{% end %}\n"
    tree = macro_expression_complete!(source, "conditional-source-control")
    conditional = macro_expression_find!(tree, "MacroTemplateIf")
    condition = tree.resolve(conditional.children.first)
    condition.kind.var?.should be_true
    condition.name.should eq("ready")

    # A same-source horizontal rebase is a positive control for the immutable
    # tree replay path used by the adversarial header edits below.
    rebased_positive = macro_expression_rebase_with_inserted_bytes(
      tree,
      "{%  if ready %}body{% end %}\n",
      "conditional-horizontal-opener-rebase",
      3_i64,
      1_i64
    )
    macro_expression_find!(rebased_positive, "MacroTemplateIf").kind.to_s.should eq("MacroTemplateIf")

    hidden_header = "{% if ready other %}body{% end %}\n"
    condition_end = source.byte_index("ready").not_nil!.to_i64 + "ready ".bytesize.to_i64
    expect_raises(ArgumentError) do
      macro_expression_rebase_with_inserted_bytes(
        tree,
        hidden_header,
        "conditional-hidden-header-token",
        condition_end,
        "other ".bytesize.to_i64
      )
    end

    wrong_opener_source = "{% unless ready %}body{% end %}\n"
    wrong_opener_tree = macro_expression_complete!(wrong_opener_source, "conditional-wrong-opener-control")
    unless_node = macro_expression_find!(wrong_opener_tree, "MacroTemplateUnless")
    if_kind = conditional.kind
    wrong_word = macro_expression_copy(unless_node, kind: if_kind)
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        wrong_opener_tree.revision,
        wrong_opener_tree.arena_id,
        wrong_opener_tree.root,
        macro_expression_tree_nodes_with(wrong_opener_tree, wrong_word)
      )
    end

    # Rebind the conditional to a valid same-source expression node from the
    # right side of its authored boolean condition. Pruning removes the old
    # expression subtree, so topology remains valid and source framing decides.
    binary_source = "{% if left || right %}body{% end %}\n"
    binary_tree = macro_expression_complete!(binary_source, "conditional-same-source-condition-control")
    binary_if = macro_expression_find!(binary_tree, "MacroTemplateIf")
    binary_condition = binary_tree.resolve(binary_if.children.first)
    binary_condition.kind.to_s.should eq("Or")
    right_operand = binary_tree.resolve(binary_condition.children.last)
    right_operand.kind.var?.should be_true
    right_operand.name.should eq("right")
    rebound = macro_expression_copy(
      binary_if,
      children: [right_operand.ref, binary_if.children.last]
    )
    expect_raises(ArgumentError) do
      macro_expression_subtree_tree(
        binary_tree,
        binary_tree.resolve(binary_tree.root),
        "conditional-condition-rebound-to-right-operand",
        rebound
      )
    end

    elsif_source = "{% if first %}a{% elsif second %}b{% end %}\n"
    elsif_tree = macro_expression_complete!(elsif_source, "conditional-elsif-hidden-token-control")
    elsif_condition_end = elsif_source.byte_index("second").not_nil!.to_i64 + "second ".bytesize.to_i64
    hidden_elsif = "{% if first %}a{% elsif second extra %}b{% end %}\n"
    expect_raises(ArgumentError) do
      macro_expression_rebase_with_inserted_bytes(
        elsif_tree,
        hidden_elsif,
        "conditional-hidden-elsif-token",
        elsif_condition_end,
        "extra ".bytesize.to_i64
      )
    end
  end
end
