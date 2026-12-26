require "../spec_helper"

private def parse_payload_match(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("payload-match", "mem://payload-match", "root"), source.to_slice)
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

describe "Adamas payload match syntax" do
  it "preserves field types, constructor arguments, patterns and guards" do
    source = <<-ADM
      enum Inner
        Done
      end
      enum Packet
        Data(code : Int32, ready : Bool)
        Wrap(inner : Inner)
        Done
      end
      def read(x : Packet) : Int32
        y = Packet::Wrap(Inner::Done)
        match x
        when Packet::Data(code, _) if code > 0 then code
        when Packet::Wrap(Inner::Done) then 1
        else
          0
        end
      end
      ADM
    result = parse_payload_match(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.enum_payload_field?).should eq(3)
    tree.nodes.count(&.kind.variant_application?).should eq(3)
    tree.nodes.count { |node| node.kind.when_header? && node.value == "guard" }.should eq(1)
    tree.nodes.count(&.kind.wildcard_pattern?).should eq(1)
  end

  it "keeps payload syntax out of the Crystal profile and preserves generic applications" do
    parse_payload_match("enum P\n Data(x : Int32)\nend", AdamasV2::SourceLanguageProfile::Crystal).status.complete?.should be_false
    result = parse_payload_match("x = Array(Int32)")
    result.status.complete?.should be_true, result.issue.try(&.message)
    result.tree.not_nil!.nodes.any?(&.kind.generic_application?).should be_true
  end

  it "keeps guard and body boundaries inside nested control flow" do
    source = <<-ADM
      enum Packet
        Data(code : Int32)
      end
      def read(x : Packet) : Int32
        if true
          match x
          when Packet::Data(code) if code > 0
            if code > 1
              code
            else
              1
            end
          else
            0
          end
        else
          0
        end
      end
      ADM
    result = parse_payload_match(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count { |node| node.kind.when_header? && node.value == "guard" }.should eq(1)
  end

  it "reports malformed payloads, guards and wildcard expressions without raising" do
    prefix = "enum Packet\n Data(code : Int32)\nend\n"
    sources = [
      "enum Packet\n Data()\nend",
      "enum Packet\n Data(code :)\nend",
      "enum Packet\n Data(code : Int32, )\nend",
      prefix + "Packet::Data()",
      prefix + "Packet::Data(_)",
      prefix + "::Packet::Data(1)",
      prefix + "match x\nwhen Packet::Data(_) if\n 1\nend",
      prefix + "match x\nwhen Packet::Data(_) if then 1\nend",
      prefix + "match x\nwhen Packet::Data(_ + 1) then 1\nend",
      prefix + "match x\nwhen _ then 1\nend",
      prefix + "match x\nwhen Packet::Data(_) if # comment\n 1\nend",
    ]
    sources.each do |source|
      result = parse_payload_match(source)
      result.status.complete?.should be_false, source
      result.issue.should_not be_nil
    end
  end

  it "preserves qualified generic applications with unrelated owners" do
    result = parse_payload_match("x = Foo::Bar(Int32)")
    result.status.complete?.should be_true, result.issue.try(&.message)
    result.tree.not_nil!.nodes.any?(&.kind.generic_application?).should be_true
  end

  it "rejects forged payload fields and guard metadata" do
    result = parse_payload_match("enum P\n Data(code : Int32)\nend\nmatch x\nwhen P::Data(_) if true then 1\nend")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    [AdamasV2::SyntaxNodeKind::EnumPayloadField, AdamasV2::SyntaxNodeKind::WhenHeader,
     AdamasV2::SyntaxNodeKind::WildcardPattern].each do |kind|
      nodes = tree.nodes.dup
      index = nodes.index { |node| node.kind == kind }.not_nil!
      node = nodes[index]
      nodes[index] = AdamasV2::SyntaxNode.new(
        node.ref, node.kind, node.span,
        kind.enum_payload_field? ? "forged" : node.name,
        kind.when_header? ? nil : (kind.wildcard_pattern? ? "forged" : node.value),
        node.children, call_form: node.call_form, name_span: node.name_span,
        path_is_absolute: node.path_is_absolute, is_struct: node.is_struct,
        is_abstract: node.is_abstract, visibility: node.visibility,
        end_span: node.end_span, integer_literal: node.integer_literal,
        block_parameters: node.block_parameters, header_span: node.header_span,
        multi_assignment_layout: node.multi_assignment_layout,
        external_parameter_name: node.external_parameter_name, float_literal: node.float_literal,
        regex_options: node.regex_options,
      )
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes, language_profile: tree.language_profile)
      end
    end
  end
end

describe "Adamas match constructor disambiguation" do
  it "recognizes a forward enum and ignores lookalikes in comments and strings" do
    result = parse_payload_match(<<-ADM)
      # enum Fake
      text = "enum Generic"
      g = Generic::Item(Int32)
      f = Fake::Item(Int32)
      def get() : Int32
        match Event::Data(42)
        when Event::Data(n) then n
        end
      end
      enum Event
        Data(n : Int32)
      end
      ADM
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.variant_application?).should eq(2)
    tree.nodes.count(&.kind.generic_application?).should eq(2)
  end
end
