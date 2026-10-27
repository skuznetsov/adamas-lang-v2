require "../spec_helper"

private def visibility_macro_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-macro-declaration-spec", "mem://visibility-macro-declaration-spec", "root"),
    source.to_slice,
  )
end

private def visibility_macro_parse(source : String) : AdamasV2::ParseResult
  AdamasV2::Parser.new(visibility_macro_revision(source)).parse
end

private def visibility_macro_rebased_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  visibility_override : AdamasV2::DeclarationVisibility? = nil,
) : AdamasV2::SyntaxTree
  revision = visibility_macro_revision(source)
  arena = AdamasV2::ArenaId.create(revision, "visibility-macro-rebase")
  original_nodes = tree.nodes
  refs = original_nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  span_on_revision = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  rebased_nodes = original_nodes.map do |node|
    external_name = node.external_parameter_name.try do |metadata|
      AdamasV2::ExternalParameterNameMetadata.new(metadata.name, span_on_revision.call(metadata.span))
    end
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_on_revision.call(parameter.name_span))
    end
    visibility = if node.kind.visibility_modifier? && visibility_override
                   visibility_override
                 else
                   node.visibility
                 end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      span_on_revision.call(node.span),
      node.name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
      node.call_form,
      node.name_span.try { |span| span_on_revision.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      visibility,
      node.end_span.try { |span| span_on_revision.call(span) },
      node.integer_literal,
      block_parameters,
      node.header_span.try { |span| span_on_revision.call(span) },
      node.multi_assignment_layout,
      external_name,
      node.float_literal,
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], rebased_nodes)
end

private def visibility_macro_forged_splat_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  revision = visibility_macro_revision(source)
  original_nodes = tree.nodes
  parameter_index = original_nodes.index { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroParameter } ||
                    raise ArgumentError.new("test fixture requires an ordinary macro parameter")
  star_start = source.index("*rest").not_nil!.to_i64
  name_start = star_start + 1
  name_end = name_start + "rest".bytesize
  arena = AdamasV2::ArenaId.create(revision, "visibility-macro-splat-forgery")

  reachable = [] of Int32
  pending = [tree.root.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if reachable.includes?(index)
    reachable << index
    original_nodes[index].children.each do |child|
      pending << child.index.to_i32 unless index == parameter_index
    end
  end

  retained = reachable.sort
  index_map = {} of Int32 => Int32
  retained.each_with_index { |old_index, new_index| index_map[old_index] = new_index.to_i32 }
  span_on_revision = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  forged_nodes = retained.map do |old_index|
    node = original_nodes[old_index]
    replacement = old_index == parameter_index
    span = replacement ? AdamasV2::SourceSpan.new(revision, star_start, name_end) : span_on_revision.call(node.span)
    children = if replacement
                 [] of AdamasV2::NodeRef
               else
                 node.children.map { |child| AdamasV2::NodeRef.new(arena, index_map[child.index.to_i32]) }
               end
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_on_revision.call(parameter.name_span))
    end
    external_name = node.external_parameter_name.try do |metadata|
      AdamasV2::ExternalParameterNameMetadata.new(metadata.name, span_on_revision.call(metadata.span))
    end
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, index_map[old_index]),
      replacement ? AdamasV2::SyntaxNodeKind::MacroSplatParameter : node.kind,
      span,
      replacement ? "rest" : node.name,
      node.value,
      children,
      node.call_form,
      replacement ? AdamasV2::SourceSpan.new(revision, name_start, name_end) : node.name_span.try { |s| span_on_revision.call(s) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |s| span_on_revision.call(s) },
      node.integer_literal,
      block_parameters,
      node.header_span.try { |s| span_on_revision.call(s) },
      node.multi_assignment_layout,
      external_name,
      node.float_literal,
    )
  end

  AdamasV2::SyntaxTree.new(
    revision,
    arena,
    AdamasV2::NodeRef.new(arena, index_map[tree.root.index.to_i32]),
    forged_nodes,
  )
end

describe "visibility-wrapped macro declarations" do
  it "keeps the visibility wrapper and macro declaration as separate source owners" do
    source = "private      macro hidden(first, second)\n  {{ first }}\nend\nafter = 1\n"
    result = visibility_macro_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    wrapper = tree.resolve(root.children[0])
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    wrapper.span.start_byte.should eq(0_i64)
    wrapper.children.size.should eq(1)

    macro_node = tree.resolve(wrapper.children.first)
    macro_node.kind.should eq(AdamasV2::SyntaxNodeKind::MacroDef)
    macro_node.span.start_byte.should eq(source.index("macro").not_nil!.to_i64)
    wrapper.span.end_byte.should eq(macro_node.span.end_byte)
    macro_node.end_span.not_nil!.start_byte.should eq(source.index("end").not_nil!.to_i64)
    macro_node.children.size.should eq(2)

    signature = tree.resolve(macro_node.children[0])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MacroSignature)
    signature.name.should eq("hidden")
    signature.name_span.not_nil!.start_byte.should eq(source.index("hidden").not_nil!.to_i64)
    signature.children.map { |reference| tree.resolve(reference).name }.compact.should eq(["first", "second"])

    template = tree.resolve(macro_node.children[1])
    template.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    template.children.map { |reference| tree.resolve(reference).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MacroTemplateText,
      AdamasV2::SyntaxNodeKind::MacroTemplateOutput,
      AdamasV2::SyntaxNodeKind::MacroTemplateText,
    ])
    tree.resolve(root.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
  end

  it "keeps named macro splats as source-owned formals" do
    cases = [
      {"adjacent", "private macro collect(*bytes, chunk_pos)\nend\n", "*bytes", "bytes", "chunk_pos"},
      {"space", "private macro collect(* bytes, chunk_pos)\nend\n", "* bytes", "bytes", "chunk_pos"},
      {"tab", "private macro collect(*\tbytes, chunk_pos)\nend\n", "*\tbytes", "bytes", "chunk_pos"},
      {"contextual name", "macro collect(*type)\nend\n", "*type", "type", nil},
    ]

    cases.each do |label, source, splat_spelling, parameter_name, following_name|
      result = visibility_macro_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      signature = tree.nodes.find { |node| node.kind.macro_signature? }.not_nil!
      signature.children.size.should eq(following_name ? 2 : 1)
      splat = tree.resolve(signature.children[0])
      splat.kind.should eq(AdamasV2::SyntaxNodeKind::MacroSplatParameter)
      splat.name.should eq(parameter_name)
      splat.span.start_byte.should eq(source.index(splat_spelling).not_nil!.to_i64)
      splat.span.end_byte.should eq(splat.name_span.not_nil!.end_byte)
      splat.name_span.not_nil!.start_byte.should eq(source.index(parameter_name).not_nil!.to_i64)
      if following_name
        tree.resolve(signature.children[1]).name.should eq(following_name)
      end

      if label == "adjacent"
        rebased = visibility_macro_rebased_tree(tree, source)
        rebased_splat = rebased.nodes.find { |node| node.kind.macro_splat_parameter? }.not_nil!
        rebased_splat.span.start_byte.should eq(source.index("*bytes").not_nil!.to_i64)
        forged = source.sub("*bytes", "?bytes")
        forged.bytesize.should eq(source.bytesize)
        expect_raises(ArgumentError) do
          visibility_macro_rebased_tree(tree, forged)
        end
      end
    end

    source = "macro collect(*rest     )\nend\n"
    parsed = visibility_macro_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    rebased = visibility_macro_rebased_tree(tree, source)
    rebased.nodes.find { |node| node.kind.macro_splat_parameter? }.not_nil!.name.should eq("rest")

    forged_source = source.sub("*rest     ", "*restExtra")
    forged_source.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      visibility_macro_rebased_tree(tree, forged_source)
    end
    error.message.not_nil!.should contain("MacroSplatParameter")
  end

  it "rejects named-splat claims that do not own an unqualified formal slot" do
    interpolated = "macro collect(value = \"" + '#' + "{left, *rest}\")\nend\n"
    targets = [
      {"direct default", "macro collect(value = other *rest)\nend\n"},
      {"nested delimiter", "macro collect(value = (other *rest))\nend\n"},
      {"interpolation", interpolated},
      {"own default", "macro collect(*rest = 1)\nend\n"},
      {"own type", "macro collect(*rest : Int32)\nend\n"},
    ]
    short_baseline = "macro collect(value = 1)\nend\n"

    targets.each do |label, target_source|
      padding = target_source.bytesize - short_baseline.bytesize
      padding.should be >= 0, label
      baseline_source = "macro collect(value = 1#{" " * padding})\nend\n"
      baseline_source.bytesize.should eq(target_source.bytesize), label
      baseline = visibility_macro_parse(baseline_source)
      baseline.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{baseline.issue.try(&.message)}"

      error = expect_raises(ArgumentError) do
        visibility_macro_forged_splat_tree(baseline.tree.not_nil!, target_source)
      end
      error.message.not_nil!.should contain("MacroSplatParameter"), label
    end

    valid = visibility_macro_parse("macro collect(value = \"a,b\", *rest)\nend\n")
    valid.status.should eq(AdamasV2::ParseStatus::Complete), valid.issue.try(&.message)
    valid_signature = valid.tree.not_nil!.nodes.find { |node| node.kind.macro_signature? }.not_nil!
    valid_signature.children.map { |reference| valid.tree.not_nil!.resolve(reference).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MacroParameter,
      AdamasV2::SyntaxNodeKind::MacroSplatParameter,
    ])

    interpolated_source = "macro collect(value = \"" + '#' + "{left}\", *rest)\nend\n"
    interpolated = visibility_macro_parse(interpolated_source)
    interpolated.status.should eq(AdamasV2::ParseStatus::Complete), interpolated.issue.try(&.message)
    interpolated_signature = interpolated.tree.not_nil!.nodes.find { |node| node.kind.macro_signature? }.not_nil!
    interpolated_signature.children.map do |reference|
      interpolated.tree.not_nil!.resolve(reference).kind
    end.should eq([
      AdamasV2::SyntaxNodeKind::MacroParameter,
      AdamasV2::SyntaxNodeKind::MacroSplatParameter,
    ])
  end

  it "preserves default and splat ordering in bare macro signatures" do
    before_splat = visibility_macro_parse("macro collect(first = 1, *rest)\nend\n")
    before_splat.status.should eq(AdamasV2::ParseStatus::Complete), before_splat.issue.try(&.message)
    before_tree = before_splat.tree.not_nil!
    before_signature = before_tree.nodes.find { |node| node.kind.macro_signature? }.not_nil!
    before_signature.children.map { |reference| before_tree.resolve(reference).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MacroParameter,
      AdamasV2::SyntaxNodeKind::MacroSplatParameter,
    ])
    before_parameter = before_tree.resolve(before_signature.children.first)
    before_parameter.child_count.should eq(1)

    after_splat = visibility_macro_parse("macro collect(*rest, later = 1)\nend\n")
    after_splat.status.should eq(AdamasV2::ParseStatus::Complete), after_splat.issue.try(&.message)
    after_tree = after_splat.tree.not_nil!
    after_signature = after_tree.nodes.find { |node| node.kind.macro_signature? }.not_nil!
    after_signature.children.map { |reference| after_tree.resolve(reference).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MacroSplatParameter,
      AdamasV2::SyntaxNodeKind::MacroParameter,
    ])
    after_tree.resolve(after_signature.children.last).child_count.should eq(1)
  end

  it "keeps double-splat macro formals outside the represented slice" do
    result = visibility_macro_parse("private macro collect(**rest)\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
  end

  it "keeps malformed named-splat boundaries tree-free" do
    cases = [
      {"own default", "private macro collect(*rest = 1)\nend\n"},
      {"own type", "private macro collect(*rest : Int32)\nend\n"},
      {"duplicate", "private macro collect(*first, *second)\nend\n"},
      {"newline", "private macro collect(*\nrest, chunk_pos)\nend\n"},
      {"CRLF", "private macro collect(*\r\nrest, chunk_pos)\r\nend\r\n"},
      {"comment LF", "private macro collect(* # comment\nrest, chunk_pos)\nend\n"},
      {"comment CRLF", "private macro collect(* # comment\r\nrest, chunk_pos)\r\nend\r\n"},
    ]

    cases.each do |label, source|
      result = visibility_macro_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, label
    end
  end

  it "admits a protected macro in a nominal body and preserves a following member" do
    source = "module Host\n  protected macro hidden()\n  end\n  def after\n    1\n  end\nend\n"
    result = visibility_macro_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    wrappers = result.tree.not_nil!.nodes.select { |node| node.kind.visibility_modifier? }
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    macro_node = result.tree.not_nil!.resolve(wrapper.children.first)
    macro_node.kind.should eq(AdamasV2::SyntaxNodeKind::MacroDef)
    macro_node.span.start_byte.should eq(source.index("macro").not_nil!.to_i64)
  end

  it "accepts newline and comment separators between macro and its name" do
    cases = [
      {"bare LF", "macro\nplain()\nend\n"},
      {"bare comment LF", "macro # comment\ncommented()\nend\n"},
      {"bare comment CRLF", "macro # comment\r\ncrlf()\r\nend\r\n"},
      {"private LF", "private macro\nvisible_lf()\nend\n"},
      {"protected comment CRLF", "protected macro # comment\r\nvisible_crlf()\r\nend\r\n"},
    ]

    cases.each do |label, source|
      result = visibility_macro_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should_not be_nil
    end
  end

  it "rejects a semicolon as the macro-name separator" do
    result = visibility_macro_parse("macro; separated()\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end

  it "rejects line breaks and comment lines between visibility and macro" do
    cases = [
      {"root LF", "private\nmacro hidden()\nend\n"},
      {"root CRLF", "protected\r\nmacro hidden()\r\nend\r\n"},
      {"root comment LF", "private # comment\nmacro hidden()\nend\n"},
      {"root comment CRLF", "protected # comment\r\nmacro hidden()\r\nend\r\n"},
      {"nominal comment LF", "module Host\n  protected # comment\n  macro hidden()\n  end\nend\n"},
    ]

    cases.each do |label, source|
      result = visibility_macro_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
    end
  end

  it "rejects a macro declaration inside a method without publishing a tree" do
    result = visibility_macro_parse("def build\n  private macro hidden()\n  end\nend\n")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.should be_nil
  end

  it "revalidates modifier gaps and metadata after source rebasing" do
    source = "module Host\n  protected      macro hidden()\n  end\nend\n"
    parsed = visibility_macro_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    rebased = visibility_macro_rebased_tree(tree, source)
    rebased.nodes.find { |node| node.kind.visibility_modifier? }.not_nil!.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)

    gap_cases = [
      {"LF", "\n     "},
      {"CRLF", "\r\n    "},
      {"comment LF", " #x\n  "},
      {"comment CRLF", " #x\r\n "},
    ]
    gap_cases.each do |label, gap|
      mutated = source.sub("protected      macro", "protected#{gap}macro")
      mutated.bytesize.should eq(source.bytesize), label
      error = expect_raises(ArgumentError) do
        visibility_macro_rebased_tree(tree, mutated)
      end
      error.message.not_nil!.should contain("VisibilityModifier"), label
    end

    error = expect_raises(ArgumentError) do
      visibility_macro_rebased_tree(tree, source, AdamasV2::DeclarationVisibility::Private)
    end
    error.message.not_nil!.should contain("VisibilityModifier")
  end
end
