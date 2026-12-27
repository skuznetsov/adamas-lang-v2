require "../spec_helper"

private def async_declaration_parse(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("async-syntax", "mem://async-syntax/main.adm", "root"), source.to_slice)
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "experimental Adamas async declarations" do
  it "authenticates ordinary and fallible async workers separately from C exports" do
    source = <<-ADM
      # π async def pretend() : Int32
      async\tdef one() : Int32 no alloc
        1
      end
      async   def two(i : Int32) -> Int32 fails Int32 no alloc
        i
      end
      def other() : Int32
        1
      end
      fun start() : Int32 no alloc
        0
      end
      ADM
    result = async_declaration_parse(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.root_c_exports.map(&.name).should eq(["start"])
    tree.adamas_async_worker?("one").should be_true
    tree.adamas_async_worker?("two").should be_true
    {"pretend", "other", "start"}.each { |name| tree.adamas_async_worker?(name).should be_false }
    worker = tree.nodes.find { |node| node.name == "one" }.not_nil!
    worker.span.should eq(tree.first_async_worker_span)
    worker.span.start_byte.should eq(source.lines.first.bytesize + 1)
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end
  end

  it "does not let a reconstructed definition discard the prefix" do
    {"", " fails Int32"}.each do |suffix|
      tree = async_declaration_parse("async def one() : Int32#{suffix}\n  1\nend").tree.not_nil!
      nodes = tree.nodes
      node = nodes.last
      span = AdamasV2::SourceSpan.new(tree.revision, 6_i64, node.span.end_byte)
      nodes[-1] = AdamasV2::SyntaxNode.new(node.ref, node.kind, span,
        name: node.name, value: nil, name_span: node.name_span, children: node.children, end_span: node.end_span)
      expect_raises(ArgumentError, "async def must own its prefix") do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes, language_profile: tree.language_profile)
      end
    end
  end

  it "keeps async contextual, including across statement separators" do
    {"async = 1\nasync", "def async() : Int32\n  1\nend\nasync()", "async # separate statement\ndef plain() : Int32\n  1\nend"}.each do |source|
      {AdamasV2::SourceLanguageProfile::Crystal, AdamasV2::SourceLanguageProfile::ExperimentalAdamas}.each do |profile|
        result = async_declaration_parse(source, profile)
        result.status.complete?.should be_true, result.issue.try(&.message)
        result.tree.not_nil!.first_async_worker_span.should be_nil
      end
    end
  end

  it "refuses the marker in Crystal and outside typed Adamas root definitions" do
    worker = "async def fetch() : Int32\n  1\nend"
    async_declaration_parse(worker, AdamasV2::SourceLanguageProfile::Crystal).tree.should be_nil
    {"async fun start() : Int32\n  0\nend", "async def missing()\n  1\nend", "async #{worker}",
     "class Reader\n  #{worker}\nend", "def outer() : Int32\n  #{worker}\nend"}.each do |source|
      async_declaration_parse(source).tree.should be_nil, source
    end
  end
end
