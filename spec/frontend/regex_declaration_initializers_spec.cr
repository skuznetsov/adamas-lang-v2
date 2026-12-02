require "../spec_helper"

private def regex_declaration_initializer_parse(
  source : String,
  profile : AdamasV2::SourceLanguageProfile,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("regex-declaration-initializer", "mem://regex-declaration-initializer", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "regex literals in declaration initializers" do
  cases = [
    {"untyped parameter", "def h(x = ", "/a/", ")\n  x\nend\n", AdamasV2::SyntaxNodeKind::ParameterDefault},
    {"typed parameter", "def h(x : Regex = ", "%r(a)", ", y = 1)\n  x\nend\n", AdamasV2::SyntaxNodeKind::ParameterDefault},
    {"nominal method parameter", "class C\n  def h(x : Regex = ", "/a/i", ")\n    x\n  end\nend\n", AdamasV2::SyntaxNodeKind::ParameterDefault},
    {"typed Property", "class C\n  property x : Regex = ", "/a/", "\nend\n", AdamasV2::SyntaxNodeKind::TypeDeclaration},
    {"typed instance variable", "class C\n  @x : Regex = ", "/a/i", "\nend\n", AdamasV2::SyntaxNodeKind::TypeDeclaration},
    {"continued instance variable initializer", "class C\n  @x : Regex =\n    ", "//", "\nend\n", AdamasV2::SyntaxNodeKind::TypeDeclaration},
    {"typed local", "x : Regex = ", "/a/i", "\nx\n", AdamasV2::SyntaxNodeKind::TypedLocalDeclaration},
    {"mismatched local initializer type", "x : Int32 = ", "/a/", "\nx\n", AdamasV2::SyntaxNodeKind::TypedLocalDeclaration},
  ]

  profiles = [AdamasV2::SourceLanguageProfile::Crystal, AdamasV2::SourceLanguageProfile::ExperimentalAdamas]
  profiles.each do |profile|
    cases.each do |label, prefix, literal, suffix, owner_kind|
      it "keeps the exact regex child for #{label} in #{profile}" do
        result = regex_declaration_initializer_parse("#{prefix}#{literal}#{suffix}", profile)
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        tree = result.tree.not_nil!
        regexes = tree.nodes.select(&.kind.regex_literal?)
        regexes.size.should eq(1)
        regex = regexes.first
        regex.span.start_byte.should eq(prefix.bytesize.to_i64)
        regex.span.end_byte.should eq((prefix.bytesize + literal.bytesize).to_i64)
        owner = tree.nodes.find { |node| node.kind == owner_kind && node.children.last? == regex.ref }.not_nil!
        owner.span.end_byte.should eq(regex.span.end_byte)
      end
    end

    [
      {"def h(x = 1..3)\n  x\nend\n", "1..3", "method parameter default"},
      {"class C\n  property x : String = \"a\#{1}\"\nend\n", %q("a#{1}"), "typed Property initializer"},
    ].each do |source, expression, owner|
      it "reports a bounded refusal for an unadmitted #{owner} in #{profile}" do
        result = regex_declaration_initializer_parse(source, profile)
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
        result.tree.should be_nil
        issue = result.issue.not_nil!
        issue.message.should contain(owner)
        span = issue.range.as(AdamasV2::SourceSpan)
        String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(expression)
      end
    end
  end
end
