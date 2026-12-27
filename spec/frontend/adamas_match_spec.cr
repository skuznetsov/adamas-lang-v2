require "../spec_helper"

private def parse_adamas_match(
  source : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-match", "mem://adamas-match", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def match_source_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def match_with_value(node : AdamasV2::SyntaxNode, value : String?) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, node.span, node.name, value, node.children,
    call_form: node.call_form, name_span: node.name_span,
    path_is_absolute: node.path_is_absolute, is_struct: node.is_struct,
    is_abstract: node.is_abstract, visibility: node.visibility,
    end_span: node.end_span, integer_literal: node.integer_literal,
    block_parameters: node.block_parameters, header_span: node.header_span,
    multi_assignment_layout: node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name, float_literal: node.float_literal,
    regex_options: node.regex_options,
  )
end

describe "Experimental Adamas contextual match syntax" do
  it "binds an error payload only within the match arm and its guard" do
    result = parse_adamas_match("match read()\nwhen error(reason) if reason > 0 then reason\nelse 0\nend\nreason")
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.var? && node.name == "reason" }.should eq(2)
    tree.resolve(tree.resolve(tree.root).children.last).kind.call?.should be_true

    ordinary = parse_adamas_match("case read()\nwhen error(reason) then reason\nend")
    ordinary.status.complete?.should be_true, ordinary.issue.try(&.message)
    ordinary.tree.not_nil!.nodes.any? { |node| node.kind.var? && node.name == "reason" }.should be_false
  end

  it "keeps an ok wildcard outside the admitted pattern syntax" do
    result = parse_adamas_match("match read()\nwhen ok(_) then 1\nelse 0\nend")
    result.status.complete?.should be_false
    result.tree.should be_nil
  end

  it "restores payload bindings across method arms and after the match" do
    source = <<-ADM
      enum Packet
        Data(code : Int32)
        Done
      end
      def inspect(packet : Packet)
        code = 9
        match packet
        when Packet::Data(code) if code > 0
          f = -> { code }
          typeof(code)
          a, b = code, 1
        when Packet::Done then code
        end
        code
      end
      ADM
    result = parse_adamas_match(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    reads = tree.nodes.select { |node| node.kind.var? && node.name == "code" }
    reads.size.should be >= 5
  end

  it "keeps ordinary case binding replay unchanged" do
    result = parse_adamas_match("code = 4\ncase true\nwhen true\n typeof(code)\n a, b = code, 1\nelse 0\nend")
    result.status.complete?.should be_true, result.issue.try(&.message)
    result.tree.not_nil!.nodes.find!(&.kind.case?).value.should be_nil
  end

  {"f = -> { code }", "typeof(code)", "a, b = code, 1"}.each do |expression|
    it "replays the payload binding in #{expression}" do
      source = <<-ADM
        enum Packet
          Data(code : Int32)
          Done
        end
        match packet
        when Packet::Data(code)
          #{expression}
        when Packet::Done then 0
        end
        code
        ADM
      result = parse_adamas_match(source)
      result.status.complete?.should be_true, result.issue.try(&.message)
      tree = result.tree.not_nil!
      outside = tree.resolve(tree.resolve(tree.root).children.last)
      outside.kind.call?.should be_true
      outside.name.should eq("code")
    end
  end

  it "uses the Case shape for expression, assignment, method, and nested matches" do
    source = <<-ADM
      def choose(x : Bool) : Int32
        result = match x
        when true then 1
        when false
          match x
          when false then 2
          else
            3
          end
        else
          4
        end
        result
      end
      ADM
    result = parse_adamas_match(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    matches = tree.nodes.select(&.kind.case?)
    matches.size.should eq(2)
    matches.each do |node|
      node.value.should eq("match")
      match_source_text(tree, node.span).starts_with?("match x").should be_true
      match_source_text(tree, node.end_span.not_nil!).should eq("end")
      subject = tree.resolve(node.children.first)
      subject.name.should eq("x")
      match_source_text(tree, subject.span).should eq("x")
      tree.resolve(node.children.last).kind.else_arm?.should be_true
    end
    outer = matches.max_by { |node| node.span.end_byte - node.span.start_byte }
    assignment = tree.nodes.find { |node| node.kind.assign? && node.children.last? == outer.ref }.not_nil!
    tree.resolve(assignment.children.first).name.should eq("result")
    inner = matches.min_by { |node| node.span.end_byte - node.span.start_byte }
    tree.nodes.any? { |node| node.kind.when_body? && node.children.includes?(inner.ref) }.should be_true
  end

  it "retains ordinary when conditions and explicit failure syntax" do
    source = <<-ADM
      def read() : Int32 fails E
        match read_value()
        when ok(value) then value + 1
        when Foo::A, Foo::B then fail => E::X
        else
          0
        end
      end
      ADM
    result = parse_adamas_match(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    node = tree.nodes.find(&.kind.case?).not_nil!
    node.value.should eq("match")
    headers = tree.nodes.select(&.kind.when_header?)
    headers.size.should eq(2)
    first = tree.resolve(headers.first.children.first)
    first.kind.call?.should be_true
    first.name.should eq("ok")
    headers.last.children.map { |ref| match_source_text(tree, tree.resolve(ref).span) }.should eq(["Foo::A", "Foo::B"])
    tree.nodes.count(&.kind.failure_return?).should eq(1)
  end

  it "parses Boolean and signed and unsigned integer conditions with their source payloads" do
    source = <<-ADM
      match x
      when true, false then 0
      when -12_i32, 4294967295_u32, 18446744073709551615_u64 then 1
      else
        2
      end
      ADM
    result = parse_adamas_match(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    headers = tree.nodes.select(&.kind.when_header?)
    headers.first.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::BoolLiteral, AdamasV2::SyntaxNodeKind::BoolLiteral,
    ])
    numeric = headers.last.children.map { |ref| tree.resolve(ref) }
    numeric.all? { |node| !node.integer_literal.nil? }.should be_true
    numeric.map { |node| match_source_text(tree, node.span) }.should eq(["-12_i32", "4294967295_u32", "18446744073709551615_u64"])
  end

  it "leaves ordinary case and names unmarked, including receiver and direct calls" do
    source = <<-ADM
      def use(match : Int32) : Int32
        match = 1
        match(2)
        receiver.match(3)
        case match
        when 1 then match
        else
          0
        end
      end
      ADM
    result = parse_adamas_match(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.select(&.kind.case?).size.should eq(1)
    tree.nodes.find(&.kind.case?).not_nil!.value.should be_nil
    tree.nodes.count { |node| node.kind.call? && node.name == "match" }.should eq(2)
  end

  it "does not reinterpret Crystal-profile identifiers as match syntax" do
    source = "match x\nwhen true then 1\nelse\n  0\nend"
    result = parse_adamas_match(source, AdamasV2::SourceLanguageProfile::Crystal)
    result.status.complete?.should be_false
    result.tree.should be_nil
    ordinary = parse_adamas_match("match = 1\nmatch(2)\nreceiver.match(3)", AdamasV2::SourceLanguageProfile::Crystal)
    ordinary.status.complete?.should be_true, ordinary.issue.try(&.message)
    ordinary.tree.not_nil!.nodes.none?(&.kind.case?).should be_true
  end

  it "rejects forged match metadata and cross-profile trees" do
    result = parse_adamas_match("match x\nwhen true then 1\nend")
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    node = tree.nodes.find(&.kind.case?).not_nil!
    [nil, "case", "other"].each do |value|
      forged = tree.nodes.map { |candidate| candidate.ref == node.ref ? match_with_value(candidate, value) : candidate }
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged, language_profile: tree.language_profile)
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end

    ordinary = parse_adamas_match("case x\nwhen true then 1\nend").tree.not_nil!
    forged = ordinary.nodes.map { |candidate| candidate.kind.case? ? match_with_value(candidate, "match") : candidate }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(ordinary.revision, ordinary.arena_id, ordinary.root, forged, language_profile: ordinary.language_profile)
    end
  end
end

describe "Experimental Adamas match lookahead" do
  it "leaves the following when to its enclosing case after an ordinary variable expression" do
    {"match + 1", "match - 1", "match * 2", "match != 0", "match < 2", "match > 1", "match && true", "match || false", "f(match)"}.each do |expression|
      source = "match = 1\ncase 1\nwhen 1\n #{expression}\nwhen 2 then 0\nend"
      parsed = parse_adamas_match(source)
      parsed.status.complete?.should be_true, "#{expression}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      tree.nodes.select(&.kind.case?).map(&.value).should eq([nil])
      tree.nodes.count(&.kind.when_arm?).should eq(2)
    end
  end

  it "allows comments before the first arm and a grouped subject" do
    source = "match (1 + 2) # group\n\n # first arm follows\n when 3 then 4\n else 5\nend"
    parsed = parse_adamas_match(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    parsed.tree.not_nil!.nodes.find!(&.kind.case?).value.should eq("match")
  end
end

describe "Experimental Adamas match inside control flow" do
  value = "match x\nwhen 1 then 2\nelse 3\nend"
  {
    "a while body"        => "while x < 5\n#{value}\nx += 1\nend",
    "an until assignment" => "until x > 1\nx = #{value}\nend",
    "a loop condition"    => "while match x\nwhen 1 then true\nelse false\nend\nx += 1\nend",
    "the first if arm"    => "if x == 1\n#{value}\nelsif x == 2\n3\nelse 4\nend",
    "the last elsif arm"  => "if x == 1\n2\nelsif x == 2\n#{value}\nelse 4\nend",
    "the final else"      => "if x == 1\n2\nelsif x == 2\n3\nelse\n#{value}\nend",
    "a negated subject"   => "while x < 2\nmatch !false\nwhen true then 2\nelse 3\nend\nx += 1\nend",
    "a word operator"     => "while x < 2 and match x\nwhen 1 then true\nelse false\nend\nx += 1\nend",
  }.each do |label, body|
    it "keeps the enclosing end and the match end separate in #{label}" do
      source = "def step(x : Int32)\n#{body}\nend"
      parsed = parse_adamas_match(source)
      parsed.status.complete?.should be_true, parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      matches = tree.nodes.select(&.kind.case?)
      matches.map(&.value).should eq(["match"])
      match_source_text(tree, matches.first.end_span.not_nil!).should eq("end")
      outer = tree.nodes.find! { |node| node.kind.while? || node.kind.until? || node.kind.if? }
      outer.span.end_byte.should be > matches.first.span.end_byte
    end
  end

  it "keeps ordinary variables and calls named match out of the loop frame stack" do
    source = "match = 1\nwhile match < 2\ntext.match(1)\nmatch = match + 1\nend"
    parsed = parse_adamas_match(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    parsed.tree.not_nil!.nodes.any?(&.kind.case?).should be_false
  end
end
