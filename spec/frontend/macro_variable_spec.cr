require "../spec_helper"

private def macro_variable_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-variable", "mem://macro-variable/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def macro_variable_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = macro_variable_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.tree.not_nil!
end

private def macro_variable_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroVar }
end

private def macro_variable_span!(span : AdamasV2::SourceSpan, start_byte : Int64, end_byte : Int64)
  span.start_byte.should eq(start_byte)
  span.end_byte.should eq(end_byte)
end

describe "macro variables" do
  it "preserves exact names, spans, and ordered index expressions" do
    cases = [
      {"bare", "macro expand(buffer)\nleft %buffer right\nend\n", [] of String, false},
      {"empty-index", "macro expand(buffer)\n%buffer{}\nend\n", [] of String, true},
      {"single-index", "macro expand(buffer)\n%buffer{0}\nend\n", ["0"], true},
      {"comma-indexes", "macro expand(buffer)\n%buffer{0, 1}\nend\n", ["0", "1"], true},
      {"nested-comma-index", "macro expand(buffer)\n%buffer{pick(0, 1), other}\nend\n", ["pick(0, 1)", "other"], true},
      {"command-call-index", "macro expand(buffer)\n%buffer{pick 0, 1}\nend\n", ["pick 0, 1"], true},
    ]
    cases.each do |label, source, expected_indexes, indexed|
      tree = macro_variable_complete!(source, label)
      variables = macro_variable_nodes(tree)
      variables.size.should eq(1), label
      variable = variables.first

      start = source.index("%buffer").not_nil!.to_i64
      name_start = start + 1
      name_end = name_start + "buffer".bytesize
      variable.name.should eq("buffer")
      variable.span.start_byte.should eq(start)
      macro_variable_span!(variable.name_span.not_nil!, name_start, name_end)

      variable.children.size.should eq(expected_indexes.size), label
      expected_indexes.each_with_index do |expression, index|
        child = tree.resolve(variable.children[index])
        expression_start = source.index(expression, start.to_i).not_nil!.to_i64
        macro_variable_span!(child.span, expression_start, expression_start + expression.bytesize)
        if label == "command-call-index"
          child.kind.call?.should be_true
          child.name.should eq("pick")
          child.children.size.should eq(2)
          tree.resolve(child.children[0]).value.should eq("0")
          tree.resolve(child.children[1]).value.should eq("1")
        end
      end

      if indexed
        close_start = source.index("}", start.to_i).not_nil!.to_i64
        variable.span.end_byte.should eq(close_start + 1)
        macro_variable_span!(variable.end_span.not_nil!, close_start, close_start + 1)
      else
        variable.span.end_byte.should eq(name_end)
        variable.end_span.should be_nil
      end
    end
  end

  it "accepts Pin index trivia positions and keeps the following expression outside the macro" do
    cases = {
      "newline-before-close"       => {"macro expand(buffer)\n%buffer{0\n}\nend\noutside\n", 1},
      "newline-before-comma"       => {"macro expand(buffer)\n%buffer{0\n,1}\nend\noutside\n", 2},
      "newline-before-final-close" => {"macro expand(buffer)\n%buffer{0,1\n}\nend\noutside\n", 2},
      "horizontal-after-comma"     => {"macro expand(buffer)\n%buffer{0, 1}\nend\noutside\n", 2},
      "comment-before-close"       => {"macro expand(buffer)\n%buffer{0 # c\n}\nend\noutside\n", 1},
      "comment-before-comma"       => {"macro expand(buffer)\n%buffer{0 # c\n,1}\nend\noutside\n", 2},
      "crlf-before-close"          => {"macro expand(buffer)\r\n%buffer{0\r\n}\r\nend\r\noutside\r\n", 1},
    }

    cases.each do |label, options|
      source = options[0]
      expected_count = options[1]
      tree = macro_variable_complete!(source, label)
      variables = macro_variable_nodes(tree)
      variables.size.should eq(1), label
      variables.first.children.size.should eq(expected_count)
      tree.nodes.any? { |node| node.kind.call? && node.name == "outside" }.should be_true, label
    end
  end

  it "keeps a string-interpolation brace inside one index before scanning the next" do
    interpolation = "\"" + "#" + "{value}\""
    source = "macro expand(buffer)\n%buffer{" + interpolation + ", pick(0, 1)}\nend\noutside\n"
    tree = macro_variable_complete!(source, "nested-interpolation-index")
    variable = macro_variable_nodes(tree).first
    variable.children.size.should eq(2)

    first = tree.resolve(variable.children[0])
    first.kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
    first.span.start_byte.should eq(source.index(interpolation).not_nil!.to_i64)
    first.span.end_byte.should eq(first.span.start_byte + interpolation.bytesize)

    second = tree.resolve(variable.children[1])
    second.kind.call?.should be_true
    second.name.should eq("pick")
    close_start = source.rindex("}").not_nil!.to_i64
    macro_variable_span!(variable.end_span.not_nil!, close_start, close_start + 1)
    tree.nodes.any? { |node| node.kind.call? && node.name == "outside" }.should be_true
  end

  it "rejects whitespace in Pin-forbidden positions and malformed index lists" do
    rejected = {
      "space-after-open"            => "macro expand(buffer)\n%buffer{ 0}\nend\n",
      "newline-after-open"          => "macro expand(buffer)\n%buffer{\n0}\nend\n",
      "newline-after-comma"         => "macro expand(buffer)\n%buffer{0,\n1}\nend\n",
      "comment-newline-after-comma" => "macro expand(buffer)\n%buffer{0,# c\n1}\nend\n",
      "crlf-after-comma"            => "macro expand(buffer)\n%buffer{0,\r\n1}\nend\n",
      "missing-comma"               => "macro expand(buffer)\n%buffer{0 1}\nend\n",
      "semicolon-after-expression"  => "macro expand(buffer)\n%buffer{0;}\nend\n",
      "truncated-open"              => "macro expand(buffer)\n%buffer{\nend\n",
      "truncated-expression"        => "macro expand(buffer)\n%buffer{0\nend\n",
    }

    rejected.each do |label, source|
      result = macro_variable_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil
    end
  end

  it "uses the complete Pin identifier token and does not absorb suffix punctuation" do
    cases = {
      "contextual-type"       => {"%type", "type"},
      "contextual-for"        => {"%for", "for"},
      "unicode-name"          => {"%café", "café"},
      "unicode-start"         => {"%\u{00A0}buffer", "\u{00A0}buffer"},
      "question-suffix"       => {"%buffer?", "buffer"},
      "bang-suffix"           => {"%buffer!", "buffer"},
      "question-before-brace" => {"%buffer?{0}", "buffer"},
      "bang-before-brace"     => {"%buffer!{0}", "buffer"},
      "space-before-brace"    => {"%buffer {0}", "buffer"},
    }

    cases.each do |label, parts|
      marker = parts[0]
      expected_name = parts[1]
      source = "macro expand(buffer)\n#{marker}\nend\n"
      tree = macro_variable_complete!(source, label)
      variables = macro_variable_nodes(tree)
      variables.size.should eq(1), label
      variable = variables.first
      marker_start = source.index(marker).not_nil!.to_i64
      name_start = marker_start + 1
      name_end = name_start + expected_name.bytesize
      variable.name.should eq(expected_name)
      macro_variable_span!(variable.span, marker_start, name_end)
      macro_variable_span!(variable.name_span.not_nil!, name_start, name_end)
      variable.end_span.should be_nil
      variable.children.should be_empty
    end
  end

  it "matches Pin's C1 and nonbreaking-space identifier boundaries" do
    c1_lower_after_sigil = "macro expand(buffer)\n%\u{0080}buffer\nend\n"
    lower_text_tree = macro_variable_complete!(c1_lower_after_sigil, "c1-lower-after-sigil")
    macro_variable_nodes(lower_text_tree).should be_empty

    c1_after_sigil = "macro expand(buffer)\n%\u{009F}buffer\nend\n"
    text_tree = macro_variable_complete!(c1_after_sigil, "c1-after-sigil")
    macro_variable_nodes(text_tree).should be_empty

    c1_lower_after_name = "macro expand(buffer)\n%buffer\u{0080}\nend\n"
    lower_rejected = macro_variable_parse(c1_lower_after_name, "c1-lower-after-name")
    lower_rejected.status.should_not eq(AdamasV2::ParseStatus::Complete)
    lower_rejected.tree.should be_nil

    c1_after_name = "macro expand(buffer)\n%buffer\u{009F}\nend\n"
    rejected = macro_variable_parse(c1_after_name, "c1-after-name")
    rejected.status.should_not eq(AdamasV2::ParseStatus::Complete)
    rejected.tree.should be_nil
  end

  it "keeps escaped text, quoted raw text, and percent literals outside MacroVar nodes" do
    cases = {
      "escaped"                => "macro expand(buffer)\n\\%buffer\nend\n",
      "quoted"                 => "macro expand(buffer)\n\"%buffer\"\nend\n",
      "command-literal"        => "macro expand(buffer)\n%x{0}\nend\n",
      "word-literal"           => "macro expand(buffer)\n%w{a b}\nend\n",
      "quoted-percent-literal" => "macro expand(buffer)\n%q{0}\nend\n",
    }

    cases.each do |label, source|
      tree = macro_variable_complete!(source, label)
      macro_variable_nodes(tree).should be_empty, label
    end
  end

  it "recognizes MacroVar inside a raw host-string interpolation" do
    host_open = "#" + "{"
    source = "macro expand(buffer)\n\"" + host_open + "%buffer}\"\nend\n"
    result = macro_variable_parse(source, "raw-string-interpolation")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    variables = macro_variable_nodes(tree)
    variables.size.should eq(1)
    variable = variables.first
    variable.name.should eq("buffer")
    variable_start = source.byte_index("%buffer").not_nil!.to_i64
    variable_end = variable_start + "%buffer".bytesize
    macro_variable_span!(variable.span, variable_start, variable_end)
    macro_variable_span!(variable.name_span.not_nil!, variable_start + 1, variable_end)
    variable.children.should be_empty
    variable.end_span.should be_nil

    macro_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroDef }.not_nil!
    body = tree.resolve(macro_node.children[1])
    parts = body.children.map { |ref| tree.resolve(ref) }
    parts.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::MacroTemplateText,
      AdamasV2::SyntaxNodeKind::MacroVar,
      AdamasV2::SyntaxNodeKind::MacroTemplateText,
    ])
    raw_text = parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map do |node|
        node.span.validate_for!(tree.revision)
        String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
      end
    raw_text.should eq(["\n\"" + host_open, "}\"\n"])
  end
end
