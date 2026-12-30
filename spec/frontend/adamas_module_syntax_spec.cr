require "../spec_helper"

private def adamas_module_parse(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("module-syntax", "mem://module-syntax/main.adm", "root"), source.to_slice)
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "experimental Adamas module syntax" do
  it "parses explicit imports as source-owned Require nodes with the full statement span" do
    source = "import \"./digits\"\n"
    result = adamas_module_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    imports = tree.nodes.select(&.kind.require?)
    imports.size.should eq(1)
    imports.first.value.should eq("./digits")
    imports.first.span.start_byte.should eq(0_i64)
    imports.first.span.end_byte.should eq("import \"./digits\"".bytesize.to_i64)
    tree.has_module_exports?.should be_false
  end

  it "parses only typed root export def declarations and owns the export prefix" do
    source = "export def twice(n : Int32) : Int32 no alloc\n  n + n\nend\n"
    result = adamas_module_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.nodes.find(&.kind.function_def?).not_nil!
    definition.name.should eq("twice")
    definition.span.start_byte.should eq(0_i64)
    definition.span.end_byte.should eq(source.rstrip.bytesize.to_i64)
    tree.module_export?(definition).should be_true
    tree.has_module_exports?.should be_true
    forged = AdamasV2::SyntaxNode.new(
      definition.ref,
      definition.kind,
      definition.span,
      name: definition.name,
      value: definition.value,
      name_span: definition.name_span,
      children: definition.children,
    )
    tree.module_export?(forged).should be_false
  end

  it "keeps directives contextual and preserves require behavior" do
    assignment = adamas_module_parse("import = 3\nexport = 4\n")
    assignment.status.complete?.should be_true, assignment.issue.try(&.message)
    assignment.tree.not_nil!.nodes.none?(&.kind.require?).should be_true
    assignment.tree.not_nil!.nodes.none?(&.kind.function_def?).should be_true

    crystal_require = adamas_module_parse("require \"./digits\"\n", AdamasV2::SourceLanguageProfile::Crystal)
    crystal_require.status.complete?.should be_true, crystal_require.issue.try(&.message)
    crystal_require.tree.not_nil!.nodes.select(&.kind.require?).map(&.value).should eq(["./digits"])
  end

  it "rejects nested directives, async or fun exports, and untyped exports" do
    {
      "module Box\n  import \"./digits\"\nend",
      "import \"./\#{digits}\"",
      "module Box\n  export def twice(n : Int32) : Int32\n    n + n\n  end\nend",
      "def outer() : Int32\n  export def inner() : Int32\n    1\n  end\n  2\nend",
      "export fun start() : Int32\n  0\nend",
      "export async def start() : Int32\n  0\nend",
      "async export def start() : Int32\n  0\nend",
      "export def untyped(n)\n  n\nend",
    }.each do |source|
      adamas_module_parse(source).tree.should be_nil, source
    end

    adamas_module_parse("export def twice(n : Int32) : Int32\n  n + n\nend", AdamasV2::SourceLanguageProfile::Crystal).tree.should be_nil
  end

  it "does not authenticate prefix-looking text in comments or strings" do
    source = "# export def commented() : Int32\n\"import \\\"./digits\\\"\"\n"
    result = adamas_module_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.none?(&.kind.require?).should be_true
    tree.nodes.none?(&.kind.function_def?).should be_true
  end

  it "rejects reconstructed definitions and imports that drop their source prefixes" do
    exported = adamas_module_parse("export def twice(n : Int32) : Int32\n  n + n\nend").tree.not_nil!
    export_node = exported.nodes.find(&.kind.function_def?).not_nil!
    export_nodes = exported.nodes
    export_nodes[export_node.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      export_node.ref,
      export_node.kind,
      AdamasV2::SourceSpan.new(exported.revision, "export ".bytesize.to_i64, export_node.span.end_byte),
      name: export_node.name,
      value: export_node.value,
      name_span: export_node.name_span,
      children: export_node.children,
      end_span: export_node.end_span,
    )
    expect_raises(ArgumentError, "export def must own its prefix") do
      AdamasV2::SyntaxTree.new(exported.revision, exported.arena_id, exported.root, export_nodes,
        language_profile: exported.language_profile)
    end

    imported = adamas_module_parse("import \"./digits\"\n").tree.not_nil!
    import_node = imported.nodes.find(&.kind.require?).not_nil!
    import_nodes = imported.nodes
    import_nodes[import_node.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      import_node.ref,
      import_node.kind,
      AdamasV2::SourceSpan.new(imported.revision, "import ".bytesize.to_i64, import_node.span.end_byte),
      name: import_node.name,
      value: import_node.value,
      children: import_node.children,
    )
    expect_raises(ArgumentError, "Require requires one source-matching plain path") do
      AdamasV2::SyntaxTree.new(imported.revision, imported.arena_id, imported.root, import_nodes,
        language_profile: imported.language_profile)
    end

    quoted = adamas_module_parse("\"import \\\"./digits\\\"\"\n").tree.not_nil!
    quoted_root = quoted.resolve(quoted.root)
    quoted_nodes = quoted.nodes
    quoted_nodes[quoted.root.index.to_i32] = AdamasV2::SyntaxNode.new(
      quoted_root.ref,
      AdamasV2::SyntaxNodeKind::Require,
      quoted_root.span,
      name: nil,
      value: "./digits",
      children: [] of AdamasV2::NodeRef,
    )
    expect_raises(ArgumentError, "Require requires one source-matching plain path") do
      AdamasV2::SyntaxTree.new(quoted.revision, quoted.arena_id, quoted.root, quoted_nodes,
        language_profile: quoted.language_profile)
    end
  end

  it "authenticates import-only root statement sequences" do
    source = "import \"./digits\"\n42\n"
    parsed = adamas_module_parse(source).tree.not_nil!
    import_span = AdamasV2::SourceSpan.new(parsed.revision, 0_i64, "import \"./digits\"".bytesize.to_i64)
    root_ref = AdamasV2::NodeRef.new(parsed.arena_id, 0_i64)
    forged_root = AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Require,
      import_span,
      name: nil,
      value: "./digits",
      children: [] of AdamasV2::NodeRef,
    )
    expect_raises(ArgumentError, "module imports require a source-authenticated root statement sequence") do
      AdamasV2::SyntaxTree.new(parsed.revision, parsed.arena_id, root_ref, [forged_root],
        language_profile: parsed.language_profile)
    end

    comment = "# import \"./digits\"\n"
    commented = adamas_module_parse(comment).tree.not_nil!
    comment_root_ref = AdamasV2::NodeRef.new(commented.arena_id, 0_i64)
    forged_comment_root = AdamasV2::SyntaxNode.new(
      comment_root_ref,
      AdamasV2::SyntaxNodeKind::Require,
      AdamasV2::SourceSpan.new(commented.revision, 0_i64, comment.bytesize.to_i64),
      name: nil,
      value: "./digits",
      children: [] of AdamasV2::NodeRef,
    )
    expect_raises(ArgumentError, "Require requires one source-matching plain path and no children/name") do
      AdamasV2::SyntaxTree.new(commented.revision, commented.arena_id, comment_root_ref, [forged_comment_root],
        language_profile: commented.language_profile)
    end
  end
end
