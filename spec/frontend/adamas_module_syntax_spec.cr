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

  it "authenticates direct root export structs, payload enums, aliases, and fallible defs" do
    source = <<-ADM
      export struct Buffer
        getter value : Int32

        def initialize(@value : Int32)
        end
      end
      export enum Packet
        Data(code : Int32)
        Done
      end
      export alias Code = Int32
      export def decode(code : Int32) : Int32 fails Error no alloc
        code
      end
      ADM
    result = adamas_module_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!

    exports = tree.nodes.select { |node| tree.module_export?(node) }
    exports.size.should eq(4)
    exports.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::ClassDef,
      AdamasV2::SyntaxNodeKind::EnumDef,
      AdamasV2::SyntaxNodeKind::TypeAlias,
      AdamasV2::SyntaxNodeKind::MethodDef,
    ])
    exports.each do |node|
      String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]).should start_with("export ")
    end
    exports.first.is_struct.should be_true
    packet = exports[1]
    packet.children.map { |ref| tree.resolve(ref).kind }.should contain(AdamasV2::SyntaxNodeKind::EnumBody)
    packet_body = tree.resolve(packet.children.last)
    tree.resolve(packet_body.children.first).name.should eq("Data")

    decoder = exports.last
    signature = tree.resolve(decoder.children.first)
    signature.children.map { |ref| tree.resolve(ref).kind }.should contain(AdamasV2::SyntaxNodeKind::FailureRestriction)
    signature.children.map { |ref| tree.resolve(ref).kind }.should contain(AdamasV2::SyntaxNodeKind::NoAllocRestriction)

    forged = AdamasV2::SyntaxNode.new(
      exports.first.ref,
      exports.first.kind,
      exports.first.span,
      name: exports.first.name,
      value: exports.first.value,
      is_struct: exports.first.is_struct,
      children: exports.first.children,
      end_span: exports.first.end_span,
    )
    tree.module_export?(forged).should be_false
  end

  it "authenticates exported async workers with nonfallible and fallible signatures" do
    source = <<-ADM
      export	async  def start() : Int32 no alloc
        0
      end
      export async def decode(code : Int32) : Int32 fails Error no alloc
        code
      end
      async def local() : Int32 no alloc
        1
      end
      ADM
    result = adamas_module_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!

    start = tree.nodes.find { |node| node.name == "start" }.not_nil!
    decode = tree.nodes.find { |node| node.name == "decode" }.not_nil!
    local = tree.nodes.find { |node| node.name == "local" }.not_nil!
    {start, decode}.each do |worker|
      tree.module_export?(worker).should be_true
      tree.adamas_async_worker?(worker.name).should be_true
      String.new(tree.revision.bytes[worker.span.start_byte.to_i...worker.span.end_byte.to_i]).should start_with("export")
    end
    tree.module_export?(local).should be_false
    tree.adamas_async_worker?(local.name).should be_true

    signature = tree.resolve(decode.children.first)
    signature.children.map { |ref| tree.resolve(ref).kind }.should contain(AdamasV2::SyntaxNodeKind::FailureRestriction)
    signature.children.map { |ref| tree.resolve(ref).kind }.should contain(AdamasV2::SyntaxNodeKind::NoAllocRestriction)

    forged = AdamasV2::SyntaxNode.new(start.ref, start.kind, start.span,
      name: start.name, value: start.value, name_span: start.name_span, children: start.children)
    tree.module_export?(forged).should be_false
  end

  it "keeps experimental exports direct, exact, and limited to the declared kinds" do
    {
      "export class Hidden\nend",
      "export module Hidden\nend",
      "export fun start() : Int32\n  0\nend",
      "private export alias Hidden = Int32",
      "protected export struct Hidden\nend",
      "def outer() : Int32\n  export alias Inner = Int32\n  1\nend",
      "module Box\n  export enum Hidden\n  end\nend",
      "module Box\n  export async def start() : Int32\n    0\n  end\nend",
      "def outer() : Int32\n  export async def start() : Int32\n    0\n  end\n  1\nend",
    }.each do |source|
      adamas_module_parse(source).tree.should be_nil, source
    end

    commented = adamas_module_parse("# export struct Hidden\n\"export alias Fake = Int32\"\n")
    commented.status.complete?.should be_true, commented.issue.try(&.message)
    commented.tree.not_nil!.has_module_exports?.should be_false

    crystal = adamas_module_parse("export struct Buffer\nend", AdamasV2::SourceLanguageProfile::Crystal)
    crystal.tree.should be_nil
  end

  it "parses imported enum variants without resolving another file" do
    source = <<-ADM
      import "./types"
      def decode(right : Slice(UInt8)) : PacketError
        PacketError::BadByte(right[1])
      end
      ADM
    result = adamas_module_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    variant = result.tree.not_nil!.nodes.find(&.kind.variant_application?).not_nil!
    variant.children.size.should eq(2)
    result.tree.not_nil!.resolve(variant.children.first).kind.path?.should be_true

    late = adamas_module_parse("def decode(x : Int32) : PacketError\n  PacketError::BadByte(x)\nend\nimport \"./types\"")
    late.tree.try(&.nodes.any?(&.kind.variant_application?)).should_not be_true
    imported_generic = adamas_module_parse("import \"./types\"\nalias Box = Outer::Inner(Int32)\n")
    imported_generic.tree.not_nil!.nodes.any?(&.kind.generic_type?).should be_true

    crystal_generic = adamas_module_parse(
      "alias Box = Outer::Inner(Int32)\n",
      AdamasV2::SourceLanguageProfile::Crystal
    )
    crystal_generic.status.complete?.should be_true, crystal_generic.issue.try(&.message)
    crystal_generic.tree.not_nil!.nodes.any?(&.kind.generic_type?).should be_true
  end

  it "parses the hosted module report declarations and imported consumers" do
    fixture_root = File.expand_path("../native/fixtures/hosted_scheduler/module_reports", __DIR__)
    {"types.adm", "decoder.adm", "main.adm"}.each do |name|
      source = File.read(File.join(fixture_root, name))
      result = adamas_module_parse(source)
      result.status.complete?.should be_true, "#{name}: #{result.issue.try(&.message)}"
    end
  end

  it "refuses reconstructed exports even when a nested declaration owns the full prefix" do
    {"enum Hidden\n  end", "struct Hidden\n  end", "alias Hidden = Int32"}.each do |declaration|
      prefix = "module Box\n  "
      source = prefix + "export " + declaration + "\nend"
      plain = adamas_module_parse(source.sub("export ", "       ")).tree.not_nil!
      revision = AdamasV2::SourceRevision.capture(plain.revision.unit, source.to_slice)
      arena = AdamasV2::ArenaId.create(revision, "nested-export")
      ref = ->(old : AdamasV2::NodeRef) { AdamasV2::NodeRef.new(arena, old.index) }
      copy = ->(span : AdamasV2::SourceSpan) { AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) }
      nodes = plain.nodes.map do |node|
        span = copy.call(node.span)
        if span.start_byte == prefix.bytesize + "export ".bytesize
          span = AdamasV2::SourceSpan.new(revision, prefix.bytesize.to_i64, span.end_byte)
        end
        AdamasV2::SyntaxNode.new(ref.call(node.ref), node.kind, span, node.name, node.value,
          node.children.map { |child| ref.call(child) }, name_span: node.name_span.try { |s| copy.call(s) },
          is_struct: node.is_struct, end_span: node.end_span.try { |s| copy.call(s) })
      end
      expect_raises(ArgumentError, "module export requires a direct") do
        AdamasV2::SyntaxTree.new(revision, arena, ref.call(plain.root), nodes, language_profile: plain.language_profile)
      end
    end
  end

  it "rejects exported declarations that detach the export prefix" do
    {
      "export struct Buffer\nend"                                                 => AdamasV2::SyntaxNodeKind::ClassDef,
      "export enum Packet\n  Done\nend"                                           => AdamasV2::SyntaxNodeKind::EnumDef,
      "export alias Code = Int32"                                                 => AdamasV2::SyntaxNodeKind::TypeAlias,
      "export def decode(code : Int32) : Int32 fails Error no alloc\n  code\nend" => AdamasV2::SyntaxNodeKind::MethodDef,
    }.each do |source, kind|
      tree = adamas_module_parse(source).tree.not_nil!
      original = tree.nodes.find { |node| tree.module_export?(node) && node.kind == kind }.not_nil!
      detached_start = original.span.start_byte + "export ".bytesize
      nodes = tree.nodes
      nodes[original.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
        original.ref,
        original.kind,
        AdamasV2::SourceSpan.new(tree.revision, detached_start, original.span.end_byte),
        name: original.name,
        value: original.value,
        name_span: original.name_span,
        children: original.children,
        is_struct: original.is_struct,
        end_span: original.end_span,
      )
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes,
          language_profile: tree.language_profile)
      end
    end
  end

  it "rejects a reconstructed exported async worker that drops either prefix" do
    tree = adamas_module_parse("export async def start() : Int32 no alloc\n  0\nend").tree.not_nil!
    original = tree.nodes.find { |node| node.name == "start" }.not_nil!
    {"export ".bytesize, "export async ".bytesize}.each do |detached_bytes|
      nodes = tree.nodes
      nodes[original.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
        original.ref,
        original.kind,
        AdamasV2::SourceSpan.new(tree.revision, detached_bytes.to_i64, original.span.end_byte),
        name: original.name,
        value: original.value,
        name_span: original.name_span,
        children: original.children,
        end_span: original.end_span,
      )
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes,
          language_profile: tree.language_profile)
      end
    end

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes,
        language_profile: AdamasV2::SourceLanguageProfile::Crystal)
    end
    adamas_module_parse("export async def start() : Int32 no alloc\n  0\nend",
      AdamasV2::SourceLanguageProfile::Crystal).tree.should be_nil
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

  it "rejects nested directives, reversed prefixes, fun exports and untyped exports" do
    {
      "module Box\n  import \"./digits\"\nend",
      "import \"./\#{digits}\"",
      "module Box\n  export def twice(n : Int32) : Int32\n    n + n\n  end\nend",
      "def outer() : Int32\n  export def inner() : Int32\n    1\n  end\n  2\nend",
      "export fun start() : Int32\n  0\nend",
      "async export def start() : Int32\n  0\nend",
      "export async fun start() : Int32\n  0\nend",
      "private export async def start() : Int32\n  0\nend",
      "export async def untyped(n)\n  n\nend",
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
