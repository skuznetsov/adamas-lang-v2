require "../spec_helper"

private def regex_literal_ownership_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("regex-literal-ownership", "mem://regex-literal-ownership/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
  tree
end

private def regex_literal_ownership_copy(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef = node.ref,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  regex_options : String? = node.regex_options,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref,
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
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    node.external_parameter_name,
    node.float_literal,
    regex_options
  )
end

private def regex_literal_ownership_regex(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  regexes = tree.nodes.select { |node| node.kind.to_s == "RegexLiteral" }
  regexes.size.should eq(1)
  regexes.first
end

private def regex_literal_ownership_rejects(
  tree : AdamasV2::SyntaxTree,
  nodes : Array(AdamasV2::SyntaxNode),
  label : String,
) : Nil
  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
  error.message.not_nil!.should_not be_empty, label
end

private def regex_literal_ownership_opaque_decoy(source : String, label : String, literal_start : Int64) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("regex-literal-ownership", "mem://regex-literal-ownership/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "opaque-regex-decoy-#{label}")
  span = ->(start_byte : Int64, end_byte : Int64) {
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  }
  text_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  regex_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(
      text_ref,
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      span.call(literal_start + 1, literal_start + 2),
      nil,
      "a",
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      regex_ref,
      AdamasV2::SyntaxNodeKind.parse("RegexLiteral"),
      span.call(literal_start, literal_start + 4),
      nil,
      nil,
      [text_ref],
      regex_options: "i"
    ),
    AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Expressions,
      span.call(0_i64, source.bytesize.to_i64),
      nil,
      nil,
      [regex_ref]
    ),
  ] of AdamasV2::SyntaxNode

  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def regex_literal_ownership_detached_regex(
  source : String,
  label : String,
  literal_start : Int64,
  text_value : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("regex-literal-ownership", "mem://regex-literal-ownership/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "detached-regex-#{label}")
  span = ->(start_byte : Int64, end_byte : Int64) {
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  }
  text_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  regex_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(
      text_ref,
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      span.call(literal_start + 1, literal_start + 1 + text_value.bytesize.to_i64),
      nil,
      text_value,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      regex_ref,
      AdamasV2::SyntaxNodeKind.parse("RegexLiteral"),
      span.call(literal_start, literal_start + text_value.bytesize.to_i64 + 2),
      nil,
      nil,
      [text_ref],
      regex_options: ""
    ),
  ] of AdamasV2::SyntaxNode

  AdamasV2::SyntaxTree.new(revision, arena, regex_ref, nodes)
end

private def regex_literal_ownership_forged_command_tree(
  source : String,
  label : String,
  regex_start : Int64,
  regex_end : Int64,
  text_start : Int64?,
  text_value : String,
  options : String = "",
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("regex-literal-ownership", "mem://regex-literal-ownership/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-command-regex-#{label}")
  span = ->(start_byte : Int64, end_byte : Int64) {
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  }
  nodes = [] of AdamasV2::SyntaxNode
  next_index = 0_i64
  regex_children = [] of AdamasV2::NodeRef

  if text_start
    text_ref = AdamasV2::NodeRef.new(arena, next_index)
    regex_children << text_ref
    nodes << AdamasV2::SyntaxNode.new(
      text_ref,
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      span.call(text_start, text_start + text_value.bytesize.to_i64),
      nil,
      text_value,
      [] of AdamasV2::NodeRef
    )
    next_index += 1
  end

  regex_ref = AdamasV2::NodeRef.new(arena, next_index)
  nodes << AdamasV2::SyntaxNode.new(
    regex_ref,
    AdamasV2::SyntaxNodeKind.parse("RegexLiteral"),
    span.call(regex_start, regex_end),
    nil,
    nil,
    regex_children,
    regex_options: options
  )
  next_index += 1

  call_ref = AdamasV2::NodeRef.new(arena, next_index)
  nodes << AdamasV2::SyntaxNode.new(
    call_ref,
    AdamasV2::SyntaxNodeKind::Call,
    span.call(0_i64, regex_end),
    "consume",
    nil,
    [regex_ref],
    AdamasV2::CallForm::ImplicitArguments,
    span.call(0_i64, "consume".bytesize.to_i64)
  )
  next_index += 1

  AdamasV2::SyntaxTree.new(revision, arena, call_ref, nodes)
end

describe "regex literal source ownership" do
  it "accepts the unchanged tree before checking source-backed metadata and text" do
    tree = regex_literal_ownership_tree("pattern = /a/imx\n", "valid-flags")
    regex = regex_literal_ownership_regex(tree)
    regex.regex_options.should eq("imx")
    regex.span.validate_for!(tree.revision)

    forged_options = tree.nodes
    forged_options[regex.ref.index.to_i32] = regex_literal_ownership_copy(regex, regex_options: "xmi")
    regex_literal_ownership_rejects(tree, forged_options, "reordered option bytes")

    text = tree.resolve(regex.children.first)
    forged_text = tree.nodes
    forged_text[text.ref.index.to_i32] = regex_literal_ownership_copy(text, value: "forged")
    regex_literal_ownership_rejects(tree, forged_text, "text payload no longer matches authored pattern")
  end

  it "copies authored regex options on construction and access" do
    tree = regex_literal_ownership_tree("pattern = /a/imx\n", "copied-options")
    regex = regex_literal_ownership_regex(tree)
    input_options = String.build do |builder|
      builder << 'i' << 'm' << 'x'
    end
    detached = regex_literal_ownership_copy(regex, regex_options: input_options)

    input_options.to_unsafe[0] = 'x'.ord.to_u8
    detached.regex_options.should eq("imx")

    exposed_options = detached.regex_options.not_nil!
    exposed_options.to_unsafe[1] = 'z'.ord.to_u8
    detached.regex_options.should eq("imx")
  end

  it "does not reclassify an ordinary quoted string as a regex literal" do
    tree = regex_literal_ownership_tree("pattern = \"/a/i\"\n", "ordinary-string")
    strings = tree.nodes.select { |node| node.kind.string_literal? }
    strings.size.should eq(1)
    string = strings.first

    forged = tree.nodes
    forged[string.ref.index.to_i32] = regex_literal_ownership_copy(
      string,
      kind: AdamasV2::SyntaxNodeKind.parse("RegexLiteral"),
      regex_options: "i"
    )
    regex_literal_ownership_rejects(tree, forged, "quoted string bytes are not slash-regex delimiters")
  end

  it "rejects regex-shaped bytes owned by a comment or quoted string" do
    {
      {"comment", "# /a/i\n", 2_i64},
      {"quoted-text", "\"/a/i\"\n", 1_i64},
    }.each do |label, source, start_byte|
      error = expect_raises(ArgumentError) do
        regex_literal_ownership_opaque_decoy(source, label, start_byte)
      end
      error.message.not_nil!.should_not be_empty, label
    end
  end

  it "requires an omitted raw MacroDef owner for detached regex source" do
    standalone = regex_literal_ownership_detached_regex(
      "pattern = /real/\n",
      "standalone-detached",
      10_i64,
      "real"
    )
    standalone_regex = standalone.resolve(standalone.root)
    standalone_regex.kind.to_s.should eq("RegexLiteral")
    standalone_regex.span.start_byte.should eq(10_i64)
    standalone_regex.span.end_byte.should eq(16_i64)

    raw_macro = "macro ignored\n  raw = /real/\nend\n"
    error = expect_raises(ArgumentError) do
      regex_literal_ownership_detached_regex(raw_macro, "omitted-macro-owner", 22_i64, "real")
    end
    error.message.not_nil!.should_not be_empty

    {
      {"private-macro-owner", "private macro ignored\n  raw = /real/\nend\n"},
      {"protected-macro-owner", "protected macro ignored\n  raw = /real/\nend\n"},
    }.each do |label, source|
      literal_start = source.index("/real/").not_nil!.to_i64
      expect_raises(ArgumentError) do
        regex_literal_ownership_detached_regex(source, label, literal_start, "real")
      end
    end

    comment_lookalike = regex_literal_ownership_detached_regex(
      "# macro ignored\npattern = /real/\n",
      "macro-comment-lookalike",
      26_i64,
      "real"
    )
    comment_lookalike.resolve(comment_lookalike.root).kind.to_s.should eq("RegexLiteral")

    identifier_lookalike = regex_literal_ownership_detached_regex(
      "macro_name = /real/\n",
      "macro-identifier-lookalike",
      13_i64,
      "real"
    )
    identifier_lookalike.resolve(identifier_lookalike.root).kind.to_s.should eq("RegexLiteral")
  end

  it "does not treat keyword member and method names as macro owners" do
    receiver_tree = regex_literal_ownership_tree(
      "receiver.macro\npattern = /real/\n",
      "keyword-member-macro-lookalike"
    )
    regex_literal_ownership_regex(receiver_tree).span.start_byte.should eq(25_i64)

    method_tree = regex_literal_ownership_tree(
      "def macro\n  /real/\nend\n",
      "keyword-method-macro-lookalike"
    )
    regex_literal_ownership_regex(method_tree).span.start_byte.should eq(12_i64)
  end

  it "rejects a forged regex command argument after a bound local" do
    source = "consume = nil\nconsume /pattern/\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("regex-literal-ownership", "mem://regex-literal-ownership/bound-head", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "bound-local-regex-command-forgery")
    span = ->(start_byte : Int64, end_byte : Int64) {
      AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
    }

    target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    nil_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    assignment_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    text_ref = AdamasV2::NodeRef.new(arena, 3_i64)
    regex_ref = AdamasV2::NodeRef.new(arena, 4_i64)
    call_ref = AdamasV2::NodeRef.new(arena, 5_i64)
    root_ref = AdamasV2::NodeRef.new(arena, 6_i64)

    nodes = [
      AdamasV2::SyntaxNode.new(
        target_ref,
        AdamasV2::SyntaxNodeKind::Var,
        span.call(0_i64, 7_i64),
        "consume",
        nil,
        [] of AdamasV2::NodeRef
      ),
      AdamasV2::SyntaxNode.new(
        nil_ref,
        AdamasV2::SyntaxNodeKind::NilLiteral,
        span.call(10_i64, 13_i64),
        nil,
        nil,
        [] of AdamasV2::NodeRef
      ),
      AdamasV2::SyntaxNode.new(
        assignment_ref,
        AdamasV2::SyntaxNodeKind::Assign,
        span.call(0_i64, 13_i64),
        nil,
        nil,
        [target_ref, nil_ref]
      ),
      AdamasV2::SyntaxNode.new(
        text_ref,
        AdamasV2::SyntaxNodeKind::StringInterpolationText,
        span.call(23_i64, 30_i64),
        nil,
        "pattern",
        [] of AdamasV2::NodeRef
      ),
      AdamasV2::SyntaxNode.new(
        regex_ref,
        AdamasV2::SyntaxNodeKind.parse("RegexLiteral"),
        span.call(22_i64, 31_i64),
        nil,
        nil,
        [text_ref],
        regex_options: ""
      ),
      AdamasV2::SyntaxNode.new(
        call_ref,
        AdamasV2::SyntaxNodeKind::Call,
        span.call(14_i64, 31_i64),
        "consume",
        nil,
        [regex_ref],
        AdamasV2::CallForm::ImplicitArguments,
        span.call(14_i64, 21_i64)
      ),
      AdamasV2::SyntaxNode.new(
        root_ref,
        AdamasV2::SyntaxNodeKind::Expressions,
        span.call(0_i64, 31_i64),
        nil,
        nil,
        [assignment_ref, call_ref]
      ),
    ] of AdamasV2::SyntaxNode

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
    end
    error.message.not_nil!.should eq("command regex argument follows a bound local")
  end

  it "accepts the manually built unbound slash regex command control" do
    tree = regex_literal_ownership_forged_command_tree(
      "consume /pattern/\n",
      "unbound-command-control",
      8_i64,
      17_i64,
      9_i64,
      "pattern"
    )
    call = tree.resolve(tree.root)
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.name.should eq("consume")
    regex = tree.resolve(call.children.first)
    regex.kind.to_s.should eq("RegexLiteral")
    regex.span.start_byte.should eq(8_i64)
    regex.span.end_byte.should eq(17_i64)
  end

  it "rejects slash prefixes forbidden for command regex arguments" do
    {
      {"empty-regex-command", "consume //\n", 8_i64, 10_i64, nil, ""},
      {"equals-prefix-command", "consume /=x/\n", 8_i64, 12_i64, 9_i64, "=x"},
      {"slash-space-prefix-command", "consume / pattern/\n", 8_i64, 18_i64, 9_i64, " pattern"},
    }.each do |label, source, regex_start, regex_end, text_start, text_value|
      expect_raises(ArgumentError) do
        regex_literal_ownership_forged_command_tree(
          source,
          label,
          regex_start,
          regex_end,
          text_start,
          text_value
        )
      end
    end
  end
end
