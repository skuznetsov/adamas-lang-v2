require "../spec_helper"

private def macro_definition_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-definition", "mem://macro-definition/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def macro_definition_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = macro_definition_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def macro_definition_rejected!(source : String, label : String) : Nil
  result = macro_definition_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{detail}"
  result.issue.should_not be_nil, label
  result.tree.should be_nil, label
end

private def macro_definition_nodes(tree : AdamasV2::SyntaxTree, kind : AdamasV2::SyntaxNodeKind) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind == kind }
end

private def macro_definition_node_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  node.span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def macro_definition_parent_with_children!(
  tree : AdamasV2::SyntaxTree,
  child_refs : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    child_refs.all? { |child_ref| node.children.includes?(child_ref) }
  end.not_nil!
end

private def macro_template_for_source(header : String) : String
  "macro each(values)\n  {% for#{header} %}\n    {{values}}\n  {% end %}\nend\n"
end

describe "macro declarations" do
  it "isolates root macro parameters and template variables from the following sibling" do
    tree = macro_definition_complete!(<<-CRYSTAL, "root-macro-scope")
      macro root_scope(value = 7, derived = value)
        {{value}}
        {{derived}}
        {{body_only}}
      end

      def after
        value
        derived
        body_only
      end
    CRYSTAL

    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    macro_node.child_count.should eq(2)
    signature = tree.resolve(macro_node.children[0])
    body = tree.resolve(macro_node.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MacroSignature)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    signature.name.should eq("root_scope")

    parameters = signature.children.map { |ref| tree.resolve(ref) }
    parameters.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::MacroParameter,
      AdamasV2::SyntaxNodeKind::MacroParameter,
    ])
    parameters.map { |parameter| parameter.name.not_nil! }.should eq(["value", "derived"])
    parameters[0].child_count.should eq(1)
    tree.resolve(parameters[0].children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    parameters[1].child_count.should eq(1)
    default_derived = tree.resolve(parameters[1].children[0])
    default_derived.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    default_derived.name.should eq("value")

    outputs = body.children.map { |ref| tree.resolve(ref) }
      .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }
    outputs.size.should eq(3)
    outputs.map do |output|
      output.child_count.should eq(1)
      expression = tree.resolve(output.children[0])
      expression.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      expression.name.not_nil!
    end.should eq(["value", "derived", "body_only"])

    following = tree.nodes.find do |node|
      node.name == "after" && node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef)
    end.not_nil!
    parent = macro_definition_parent_with_children!(tree, [macro_node.ref, following.ref])
    siblings = parent.children
    (siblings.index(macro_node.ref).not_nil! + 1).should eq(siblings.index(following.ref).not_nil!)

    following_calls = tree.nodes.select do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit &&
        ["value", "derived", "body_only"].includes?(node.name || "")
    end
    following_calls.map { |node| node.name.not_nil! }.should eq(["value", "derived", "body_only"])
  end

  it "keeps branch-local generated definitions and the following sibling inside their scopes" do
    tree = macro_definition_complete!(<<-CRYSTAL, "branch-local-generated-definitions")
      module Probe
        macro choose(flag)
          {% if flag %}
            def left
          {% else %}
            def right
          {% end %}
        end

        def after
          :after
        end
      end
    CRYSTAL
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    signature = tree.resolve(macro_node.children[0])
    body = tree.resolve(macro_node.children[1])
    signature.name.should eq("choose")
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)

    template_if = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateIf).first
    template_if.child_count.should eq(3)
    condition = tree.resolve(template_if.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    condition.name.should eq("flag")
    then_body = tree.resolve(template_if.children[1])
    alternate = tree.resolve(template_if.children[2])
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    alternate.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateElse)
    alternate.child_count.should eq(1)
    else_body = tree.resolve(alternate.children[0])
    else_body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)

    literal_text = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .sort_by(&.span.start_byte)
    literal_text.should_not be_empty
    literal_text.each do |text|
      text.child_count.should eq(0)
      text.name.should be_nil
      text.value.should be_nil
    end
    literal_bytes = literal_text.map { |text| macro_definition_node_text(tree, text) }.join
    literal_bytes.should contain("def left")
    literal_bytes.should contain("def right")

    following = tree.nodes.find do |node|
      node.name == "after" && node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef)
    end.not_nil!
    parent = macro_definition_parent_with_children!(tree, [macro_node.ref, following.ref])
    siblings = parent.children
    (siblings.index(macro_node.ref).not_nil! + 1).should eq(siblings.index(following.ref).not_nil!)
  end

  it "preserves begin controls inside both macro template branches" do
    tree = macro_definition_complete!(<<-CRYSTAL, "begin-controls-in-template-branches")
      macro choose(flag)
        {% if flag %}
          {% begin %}then{% end %}
        {% else %}
          {% begin %}else{% end %}
        {% end %}
      end
    CRYSTAL

    begins = tree.nodes.select { |node| node.kind.to_s == "MacroTemplateBegin" }
      .sort_by(&.span.start_byte)
    begins.size.should eq(2)
    {"{% begin %}then{% end %}", "{% begin %}else{% end %}"}.each_with_index do |expected, index|
      begin_node = begins[index]
      macro_definition_node_text(tree, begin_node).should eq(expected)
      begin_node.children.size.should eq(1)
      begin_body = tree.resolve(begin_node.children.first)
      begin_body.kind.to_s.should eq("MacroTemplateBody")
      body_start = "{% begin %}".bytesize
      body_end = expected.bytesize - "{% end %}".bytesize
      macro_definition_node_text(tree, begin_body).should eq(expected[body_start...body_end])
      begin_node.end_span.should_not be_nil
      begin_node.end_span.not_nil!.end_byte.should eq(begin_node.span.end_byte)
    end
  end

  it "does not treat one plain end after a template branch as a shared generated-definition end" do
    macro_definition_rejected!(<<-CRYSTAL, "branch-shared-generated-end")
      module Probe
        macro choose(flag)
          {% if flag %}
            def left
          {% else %}
            def right
          {% end %}
          end
        end
      end
    CRYSTAL
  end

  it "accepts nested declarations with literal body text and following siblings" do
    tree = macro_definition_complete!(<<-CRYSTAL, "nested-included-and-sibling")
      module Probe
        module Node
          macro included
            property previous : ::Pointer(self) = ::Pointer(self).null
            property next : ::Pointer(self) = ::Pointer(self).null
          end
        end

        def after : Int32
          1
        end
      end
    CRYSTAL
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    signature = tree.resolve(macro_node.children[0])
    signature.name.should eq("included")
    body = tree.resolve(macro_node.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    body_text = body.children.map { |ref| tree.resolve(ref) }
      .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(tree, node) }.join
    body_text.should contain("property previous")
    body_text.should contain("property next")
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef && node.name == "after" }.size.should eq(1)
  end

  it "accepts parenthesized parameters, defaults, and the keyword separator" do
    tree = macro_definition_complete!(<<-CRYSTAL, "header-parameters")
      module Probe
        macro header(value = 1, *, types, immutable = false)
          {{value}}
          {{types}}
          {{immutable}}
        end

        def after
          :after
        end
      end
    CRYSTAL
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    signature = tree.resolve(macro_node.children[0])
    signature.name.should eq("header")
    parameters = signature.children.map { |ref| tree.resolve(ref) }
    parameters.map { |parameter| parameter.name.not_nil! }.should eq(["value", "types", "immutable"])
    parameters.map(&.child_count).should eq([1, 0, 1])
    default_value = tree.resolve(parameters[0].children[0])
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    immutable_default = tree.resolve(parameters[2].children[0])
    immutable_default.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef && node.name == "after" }.size.should eq(1)
  end

  it "requires a separator after an unparenthesized macro name" do
    macro_definition_rejected!("macro pick value\nend\n", "unparenthesized-header-value")
    macro_definition_rejected!("macro pick end\n", "unparenthesized-header-end")
  end

  it "keeps a following parenthesis in template text across a header separator" do
    sources = [
      {"macro pick\n(value)\nend\n", "newline-parenthesis-text", true},
      {"macro pick # header comment\n(value)\nend\n", "comment-parenthesis-text", true},
      {"macro pick() (value)\nend\n", "parenthesized-same-line-text", false},
      {"macro pick; (value); end\n", "semicolon-boundary-text", true},
    ]

    sources.each do |source, label, header_gap|
      tree = macro_definition_complete!(source, label)
      macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
      signature = tree.resolve(macro_node.children[0])
      body = tree.resolve(macro_node.children[1])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MacroSignature)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
      (body.span.start_byte > signature.span.end_byte).should eq(header_gap)
      body_text = body.children.map { |ref| tree.resolve(ref) }
        .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
        .map { |node| macro_definition_node_text(tree, node) }.join
      body_text.should contain("(value)")
    end
  end

  it "distinguishes a no-parentheses header comment from comments inside template text" do
    header_tree = macro_definition_complete!("macro pick # {{value}}\nend\n", "header-comment-marker")
    header_definition = macro_definition_nodes(header_tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    header_signature = header_tree.resolve(header_definition.children[0])
    header_body = header_tree.resolve(header_definition.children[1])
    header_signature.span.end_byte.should eq(header_signature.name_span.not_nil!.end_byte)
    header_body.span.start_byte.should be > header_signature.span.end_byte
    macro_definition_nodes(header_tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput).should be_empty
    macro_definition_node_text(header_tree, header_body).should eq("")

    body_tree = macro_definition_complete!("macro pick\n# {{value}}\nend\n", "template-comment-marker")
    body_definition = macro_definition_nodes(body_tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body_template = body_tree.resolve(body_definition.children[1])
    macro_definition_node_text(body_tree, body_template).should contain("# ")
    outputs = macro_definition_nodes(body_tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput)
    outputs.size.should eq(1)
    body_tree.resolve(outputs.first.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    parenthesized_tree = macro_definition_complete!("macro pick() # {{value}}\nend\n", "parenthesized-header-comment-marker")
    macro_definition_nodes(parenthesized_tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput).size.should eq(1)
  end

  it "treats same-line text after a parenthesized signature as template text" do
    sources = [
      {"macro pick() : Int32\nend\n", ": Int32"},
      {"macro pick() forall T\nend\n", "forall T"},
      {"macro pick() .call\nend\n", ".call"},
    ]

    sources.each do |source, template_text|
      tree = macro_definition_complete!(source, "parenthesized-template-tail-#{template_text}")
      macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
      signature = tree.resolve(macro_node.children[0])
      body = tree.resolve(macro_node.children[1])
      signature.span.end_byte.should eq(body.span.start_byte)
      macro_definition_node_text(tree, body).should contain(template_text)
    end
  end

  it "keeps nested definition and control end tokens inside the literal macro body" do
    tree = macro_definition_complete!(<<-CRYSTAL, "nested-definition-and-control")
      module Probe
        macro build
          def nested
            if ready
              :yes
            else
              :no
            end
          end
        end

        def after
          :after
        end
      end
    CRYSTAL
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body = tree.resolve(macro_node.children[1])
    literal = body.children.map { |ref| tree.resolve(ref) }
      .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(tree, node) }.join
    literal.should contain("def nested")
    literal.should contain("if ready")
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef && node.name == "nested" }.should be_empty
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef && node.name == "after" }.size.should eq(1)
  end

  it "recognizes output markers in quoted and commented source and preserves literal end decoys" do
    tree = macro_definition_complete!(<<-CRYSTAL, "quoted-comment-and-end-decoys")
      module Probe
        macro fragments
          "quoted {{ quoted_value }}" # inline comment {{ inline_comment_value }} end
          # comment {{ comment_value }} end
          %q(end)
          <<-DOC
          end
          DOC
        end

        def after
          :after
        end
      end
    CRYSTAL
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body = tree.resolve(macro_node.children[1])
    literal = body.children.map { |ref| tree.resolve(ref) }
      .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(tree, node) }.join
    literal.should contain("\"quoted ")
    literal.should contain("# inline comment ")
    literal.should contain("# comment ")
    literal.should contain("%q(end)")
    literal.should_not contain("quoted_value")
    literal.should_not contain("inline_comment_value")
    literal.should_not contain("comment_value")
    outputs = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput)
      .sort_by(&.span.start_byte)
    outputs.size.should eq(3)
    outputs.map do |output|
      output.child_count.should eq(1)
      expression = tree.resolve(output.children[0])
      expression.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      expression.name.not_nil!
    end.should eq(["quoted_value", "inline_comment_value", "comment_value"])
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef && node.name == "after" }.size.should eq(1)
  end

  it "keeps binary operators in template outputs inside generated strings and comments" do
    tree = macro_definition_complete!(<<-CRYSTAL, "binary-template-outputs-in-generated-text")
      module Probe
        macro expressions(value)
          "quoted {{ value + 1 }}"
          # comment {{ value + 1 }}
        end
      end
    CRYSTAL
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body = tree.resolve(macro_node.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    body_nodes = body.children.map { |ref| tree.resolve(ref) }
    outputs = body_nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }
    outputs.size.should eq(2)

    quoted_output = outputs[0]
    quoted_index = body_nodes.index(quoted_output).not_nil!
    quoted_text = body_nodes[quoted_index - 1]
    quoted_text.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateText)
    macro_definition_node_text(tree, quoted_text).should contain("\"quoted ")

    comment_output = outputs[1]
    comment_index = body_nodes.index(comment_output).not_nil!
    comment_text = body_nodes[comment_index - 1]
    comment_text.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateText)
    macro_definition_node_text(tree, comment_text).should contain("# comment ")

    outputs.each do |output|
      output.child_count.should eq(1)
      binary = tree.resolve(output.children[0])
      binary.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      binary.call_form.should eq(AdamasV2::CallForm::Operator)
      binary.name.should eq("+")
      binary.children.size.should eq(2)
      macro_definition_node_text(tree, binary).should eq("value + 1")

      left = tree.resolve(binary.children[0])
      left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      left.name.should eq("value")
      right = tree.resolve(binary.children[1])
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      macro_definition_node_text(tree, right).should eq("1")
    end
  end

  it "keeps escaped and interpolated strings in template output expressions" do
    marker = "#" + "{"
    source = "macro strings(value)\n  {{ \"line\\n\" }}\n  {{ \"" + marker + "value}\" }}\nend\n"
    tree = macro_definition_complete!(source, "template-output-strings")
    outputs = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput)
      .sort_by(&.span.start_byte)
    outputs.size.should eq(2)

    escaped = tree.resolve(outputs[0].children[0])
    escaped.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    escaped.value.should eq("line\n")
    macro_definition_node_text(tree, escaped).should eq("\"line\\n\"")

    interpolated = tree.resolve(outputs[1].children[0])
    interpolated.kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
    macro_definition_node_text(tree, interpolated).should eq("\"" + marker + "value}\"")
    interpolated.children.size.should eq(1)
    interpolation = tree.resolve(interpolated.children[0])
    interpolation.kind.should eq(AdamasV2::SyntaxNodeKind::StringInterpolationExpression)
    interpolation.children.size.should eq(1)
    value = tree.resolve(interpolation.children[0])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    value.name.should eq("value")
  end

  it "preserves raw host interpolation around nested macro output in the pinned base64 shape" do
    host_open = "#" + "{"
    macro_open = "{" + "{"
    macro_close = "}" + "}"
    simple_body = "\n  text = \"before " + host_open + "value} after\"\n"
    simple_source = "macro simple(value)" + simple_body + "end\n"
    simple_tree = macro_definition_complete!(simple_source, "raw-host-interpolation")
    simple_macro = macro_definition_nodes(simple_tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    simple_body_node = simple_tree.resolve(simple_macro.children[1])
    simple_body_node.children.map { |ref| simple_tree.resolve(ref) }
      .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(simple_tree, node) }.join.should eq(simple_body)
    macro_definition_nodes(simple_tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput).should be_empty

    base64_body = "\n  raise Base64::Error.new(\"Unexpected byte 0x" +
                  host_open + macro_open + "byte" + macro_close + ".to_s(16)} at " +
                  host_open + macro_open + "chunk_pos" + macro_close + " + " +
                  macro_open + "i" + macro_close + "}" + "\") if %decoded == 255_u8\n"
    base64_source = "macro decode(byte, chunk_pos, i, decoded)" + base64_body + "end\n"
    tree = macro_definition_complete!(base64_source, "base64-host-interpolation")
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body = tree.resolve(macro_node.children[1])
    parts = body.children.map { |ref| tree.resolve(ref) }
    outputs = parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }
    outputs.size.should eq(3)
    outputs.map do |output|
      output.child_count.should eq(1)
      expression = tree.resolve(output.children[0])
      expression.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      expression.name
    end.should eq(["byte", "chunk_pos", "i"])
    macro_vars = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroVar)
    macro_vars.map { |node| node.name.not_nil! }.should eq(["decoded"])
    raw_text = parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(tree, node) }.join
    raw_text.should eq(
      base64_body.gsub(macro_open + "byte" + macro_close, "")
        .gsub(macro_open + "chunk_pos" + macro_close, "")
        .gsub(macro_open + "i" + macro_close, "")
        .gsub("%decoded", "")
    )
  end

  it "keeps nested macro output markers visible in raw quote and heredoc modes" do
    host_open = "#" + "{"
    macro_open = "{" + "{"
    modes = [
      {"double-quoted", "\n  text = \"raw " + host_open + macro_open + "byte}}.to_s}\"\n"},
      {"percent-q", "\n  text = %q{raw " + host_open + macro_open + "byte}}.to_s}}\n"},
      {"percent-Q", "\n  text = %Q{raw " + host_open + macro_open + "byte}}.to_s}}\n"},
      {"single-quoted", "\n  text = 'raw " + host_open + macro_open + "byte}}.to_s}'\n"},
      {"single-quoted-heredoc", "\n  text = <<-'TEXT'\n    raw " + host_open + macro_open + "byte}}.to_s}\n  TEXT\n"},
      {"escaped-marker", "\n  text = \"raw \\" + host_open + macro_open + "byte}}.to_s}\"\n"},
    ]

    modes.each do |label, body_source|
      source = "macro quote(byte)" + body_source + "end\n"
      tree = macro_definition_complete!(source, "host-quote-#{label}")
      macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
      body = tree.resolve(macro_node.children[1])
      parts = body.children.map { |ref| tree.resolve(ref) }
      outputs = parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }
      outputs.size.should eq(1), label
      output = outputs.first
      marker_start = source.byte_index("{{byte}}").not_nil!.to_i64
      output.span.start_byte.should eq(marker_start)
      output.span.end_byte.should eq(marker_start + "{{byte}}".bytesize)
      expression = tree.resolve(output.children.first)
      expression.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      expression.name.should eq("byte")
      parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
        .map { |node| macro_definition_node_text(tree, node) }.join
        .should eq(body_source.gsub("{{byte}}", "")), label
    end
  end

  it "keeps nested host braces, comments, newlines, and a later macro marker in raw text" do
    host_open = "#" + "{"
    macro_open = "{" + "{"
    nested_body = "  text = \"outer " + host_open +
                  "call({\"key\" => \"}\", \"inner\" => \"x" + host_open + "value}\"})} after " +
                  host_open + macro_open + "byte}}.to_s} end\"\n"
    nested_source = "macro nested(value, byte)\n" + nested_body + "end\n"
    nested_tree = macro_definition_complete!(nested_source, "nested-host-before-macro-output")
    nested_macro = macro_definition_nodes(nested_tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    nested_template = nested_tree.resolve(nested_macro.children[1])
    nested_parts = nested_template.children.map { |ref| nested_tree.resolve(ref) }
    nested_outputs = nested_parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }
    nested_outputs.size.should eq(1)
    nested_tree.resolve(nested_outputs.first.children.first).name.should eq("byte")
    nested_parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(nested_tree, node) }.join
      .should eq(("\n" + nested_body).gsub("{{byte}}", ""))

    comment_body = "  text = \"before " + host_open +
                   "begin # host comment\n  call({\"key\" => \"}\"})\nend} after\"\n"
    comment_source = "macro comment\n" + comment_body + "end\n"
    comment_tree = macro_definition_complete!(comment_source, "host-comment-newline-brace")
    comment_macro = macro_definition_nodes(comment_tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    comment_template = comment_tree.resolve(comment_macro.children[1])
    comment_parts = comment_template.children.map { |ref| comment_tree.resolve(ref) }
    comment_parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(comment_tree, node) }.join.should eq(comment_body)
    comment_parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }.should be_empty

    regex_body = "\n  text = \"raw " + host_open + " /}/ + %buffer } after " +
                 host_open + macro_open + "byte" + "}" + "}" + ".to_s} end\"\n"
    regex_source = "macro regex(byte)" + regex_body + "end\n"
    regex_tree = macro_definition_complete!(regex_source, "host-regex-brace-before-output")
    regex_macro = macro_definition_nodes(regex_tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    regex_template = regex_tree.resolve(regex_macro.children[1])
    regex_parts = regex_template.children.map { |ref| regex_tree.resolve(ref) }
    regex_outputs = regex_parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateOutput }
    regex_outputs.size.should eq(1)
    regex_marker = regex_source.byte_index("{{byte}}").not_nil!.to_i64
    regex_outputs.first.span.start_byte.should eq(regex_marker)
    regex_outputs.first.span.end_byte.should eq(regex_marker + "{{byte}}".bytesize)
    regex_parts.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(regex_tree, node) }.join
      .should eq(regex_body.gsub(macro_open + "byte" + "}" + "}", ""))
  end

  it "rejects unterminated host and nested macro interpolation without publishing a tree" do
    host_open = "#" + "{"
    macro_open = "{" + "{"
    malformed = {
      {"missing-host-close", "macro bad(value)\n  text = \"before " + host_open + "value\"\nend\n"},
      {"missing-outer-quote", "macro bad(value)\n  text = \"before " + host_open + "value}\nend\n"},
      {"missing-macro-output-close", "macro bad(byte)\n  text = \"raw " + host_open + macro_open + "byte}.to_s}\"\nend\n"},
      {"bare-end-at-host-depth-zero", "macro bad\n  text = \"" + host_open + " end}\"\nend\n"},
    }

    malformed.each do |label, source|
      result = macro_definition_parse(source, "unterminated-#{label}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.issue.should_not be_nil, label
      result.tree.should be_nil, label
    end
  end

  it "does not accept heredoc text after a host close as a terminator on the same line" do
    host_open = "#" + "{"
    malformed_source = "macro probe\n  text = <<-'TEXT'\n" + host_open + "\n}TEXT\nend\n"
    malformed = macro_definition_parse(malformed_source, "heredoc-terminator-after-host-close")
    malformed.status.should_not eq(AdamasV2::ParseStatus::Complete)
    malformed.issue.should_not be_nil
    malformed.tree.should be_nil

    valid_source = "macro probe\n  text = <<-'TEXT'\n" + host_open + "value}\nTEXT\nend\n"
    tree = macro_definition_complete!(valid_source, "heredoc-terminator-on-next-line")
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body = tree.resolve(macro_node.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    macro_definition_node_text(tree, body).should contain("TEXT\n")
  end

  it "accepts nested template if/else and for controls" do
    tree = macro_definition_complete!(<<-CRYSTAL, "template-controls")
      module Probe
        macro branches(flag, values)
          {% if flag %}
            {{values}}
          {% else %}
            {% for value, index in values %}
              {{value}}
            {% end %}
          {% end %}
        end

        def after
          :after
        end
      end
    CRYSTAL
    template_if = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateIf).first
    template_if.child_count.should eq(3)
    template_for = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateFor).first
    template_for.name.should be_nil
    template_for.name_span.should be_nil
    template_for.child_count.should eq(4)
    template_binder = tree.resolve(template_for.children[0])
    template_binder.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateForVariable)
    template_binder.name.should eq("value")
    template_binder.span.should eq(template_binder.name_span.not_nil!)
    template_binder.name_span.not_nil!.validate_for!(tree.revision)
    macro_definition_node_text(tree, template_binder).should eq("value")
    second_binder = tree.resolve(template_for.children[1])
    second_binder.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateForVariable)
    second_binder.name.should eq("index")
    second_binder.span.should eq(second_binder.name_span.not_nil!)
    macro_definition_node_text(tree, second_binder).should eq("index")
    iterable = tree.resolve(template_for.children[2])
    iterable.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    iterable.name.should eq("values")
    tree.resolve(template_for.children[3]).kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput).size.should eq(2)

    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    following = tree.nodes.find { |node| node.kind.method_def? && node.name == "after" }.not_nil!
    siblings = macro_definition_parent_with_children!(tree, [macro_node.ref, following.ref]).children
    (siblings.index(macro_node.ref).not_nil! + 1).should eq(siblings.index(following.ref).not_nil!)
  end

  it "preserves declaration unless branches around a nested template if" do
    tree = macro_definition_complete!(<<-CRYSTAL, "nested-unless-if-template")
      macro choose(flag, ready)
        {% unless flag %}primary{% if ready %}yes{% else %}no{% end %}{% else %}alternate{% end %}
      end

      def after
        :after
      end
    CRYSTAL

    unless_node = tree.nodes.find { |node| node.kind.to_s == "MacroTemplateUnless" }.not_nil!
    unless_node.children.size.should eq(3)
    condition = tree.resolve(unless_node.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    condition.name.should eq("flag")

    primary = tree.resolve(unless_node.children[1])
    primary.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    primary_text = macro_definition_node_text(tree, primary)
    primary_text.should eq("primary{% if ready %}yes{% else %}no{% end %}")

    nested_if = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateIf }.not_nil!
    macro_definition_node_text(tree, nested_if).should eq("{% if ready %}yes{% else %}no{% end %}")
    nested_if.children.size.should eq(3)
    nested_condition = tree.resolve(nested_if.children[0])
    nested_condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nested_condition.name.should eq("ready")
    tree.resolve(nested_if.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    nested_else = tree.resolve(nested_if.children[2])
    nested_else.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateElse)
    nested_else.children.size.should eq(1)
    tree.resolve(nested_else.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)

    alternate = tree.resolve(unless_node.children[2])
    alternate.kind.to_s.should eq("MacroTemplateElse")
    alternate.children.size.should eq(1)
    alternate_body = tree.resolve(alternate.children.first)
    alternate_body.kind.to_s.should eq("MacroTemplateBody")
    macro_definition_node_text(tree, alternate_body).should eq("alternate")
    unless_node.end_span.should_not be_nil
    macro_definition_node_text(tree, unless_node).should eq(
      "{% unless flag %}primary{% if ready %}yes{% else %}no{% end %}{% else %}alternate{% end %}"
    )
    close = unless_node.end_span.not_nil!
    String.new(tree.revision.bytes[close.start_byte.to_i...close.end_byte.to_i]).should eq("%}")

    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    following = tree.nodes.find do |node|
      node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef) && node.name == "after"
    end.not_nil!
    siblings = macro_definition_parent_with_children!(tree, [macro_node.ref, following.ref]).children
    (siblings.index(macro_node.ref).not_nil! + 1).should eq(siblings.index(following.ref).not_nil!)
  end

  it "preserves measured escaped line continuations in if elsif and else headers" do
    continuation = "\\" + "\n"
    source = "macro branch(flag, other)\n" +
             "{% if flag %}yes{% elsif " + continuation + "other " + continuation +
             "%}maybe{% else " + continuation + "%}no{% end " + continuation + "%}\n" +
             "end\n"
    tree = macro_definition_complete!(source, "if-elsif-else-line-continuations")
    conditional = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateIf &&
        macro_definition_node_text(tree, node).starts_with?("{% if flag %}")
    end.not_nil!
    macro_definition_node_text(tree, conditional).should eq(
      "{% if flag %}yes{% elsif " + continuation + "other " + continuation +
      "%}maybe{% else " + continuation + "%}no{% end " + continuation + "%}"
    )
    conditional.children.size.should eq(3)
    condition = tree.resolve(conditional.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    condition.name.should eq("flag")
  end

  it "preserves exact ordered binder tokens and accepts the pinned header separators" do
    positives = [
      {"single", " byte in values", ["byte"]},
      {"multiple", " byte, i in values", ["byte", "i"]},
      {"three", " byte, i, value in values", ["byte", "i", "value"]},
      {"duplicates", " byte, byte in values", ["byte", "byte"]},
      {"underscore", " _, i in values", ["_", "i"]},
      {"keywords", " if, in, end, self, true, nil, for in values", ["if", "in", "end", "self", "true", "nil", "for"]},
      {"suffixes", " byte?, byte! in values", ["byte?", "byte!"]},
      {"unicode", " café, ítem in values", ["café", "ítem"]},
      {"horizontal", "\tbyte \t,\ti\tin\tvalues", ["byte", "i"]},
      {"backslash-lf-after-for", " \\\n  byte, i in values", ["byte", "i"]},
      {"backslash-crlf-after-for", " \\\r\n  byte, i in values", ["byte", "i"]},
      {"backslash-lf-after-comma", " byte, \\\n  i in values", ["byte", "i"]},
      {"backslash-crlf-after-comma", " byte, \\\r\n  i in values", ["byte", "i"]},
      {"backslash-lf-before-in", " byte, i \\\n in values", ["byte", "i"]},
      {"backslash-crlf-before-in", " byte, i \\\r\n in values", ["byte", "i"]},
      {"backslash-lf-after-in", " byte, i in \\\n  values", ["byte", "i"]},
      {"backslash-crlf-after-in", " byte, i in \\\r\n  values", ["byte", "i"]},
      {"backslash-lf-before-close", " byte, i in values \\\n", ["byte", "i"]},
      {"backslash-crlf-before-close", " byte, i in values \\\r\n", ["byte", "i"]},
      {"comment-lf-before-close", " byte, i in values # note\n", ["byte", "i"]},
    ]

    positives.each do |label, header, expected_names|
      source = macro_template_for_source(header)
      tree = macro_definition_complete!(source, "template-for-#{label}")
      template_for = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateFor).first
      template_for.name.should be_nil
      template_for.name_span.should be_nil
      template_for.child_count.should eq(expected_names.size + 2)

      binders = template_for.children[0, expected_names.size].map { |ref| tree.resolve(ref) }
      binders.map(&.kind).should eq(Array.new(expected_names.size, AdamasV2::SyntaxNodeKind::MacroTemplateForVariable))
      binders.map { |binder| binder.name.not_nil! }.should eq(expected_names)

      cursor = source.index("{% for").not_nil! + "{% for".bytesize
      binders.each_with_index do |binder, index|
        name = expected_names[index]
        span = binder.name_span.not_nil!
        binder.span.should eq(span)
        span.validate_for!(tree.revision)
        macro_definition_node_text(tree, binder).should eq(name)
        authored_start = source.byte_index(name, cursor).not_nil!.to_i64
        span.start_byte.should eq(authored_start)
        span.end_byte.should eq(authored_start + name.bytesize)
        cursor = span.end_byte.to_i
      end

      iterable = tree.resolve(template_for.children[expected_names.size])
      iterable.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      iterable.name.should eq("values")
      body = tree.resolve(template_for.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateBody)
    end
  end

  it "rejects malformed multi-binder headers and plain newline boundaries" do
    negatives = [
      {"missing-comma", " byte i in values"},
      {"missing-in", " byte, i values"},
      {"trailing-comma", " byte, i, "},
      {"uppercase-in", " byte, i IN values"},
      {"uppercase-binder", " Byte, i in values"},
      {"uppercase-unicode-binder", " Δ, i in values"},
      {"newline-after-for", "\n    byte, i in values"},
      {"comment-newline-after-for", " # comment\n    byte, i in values"},
      {"newline-after-comma", " byte,\n    i in values"},
      {"comment-newline-after-comma", " byte, # comment\n    i in values"},
      {"newline-before-in", " byte, i\n    in values"},
      {"comment-newline-before-in", " byte, i # comment\n    in values"},
      {"newline-after-in", " byte, i in\n    values"},
      {"comment-newline-after-in", " byte, i in # comment\n    values"},
    ]

    negatives.each do |label, header|
      result = macro_definition_parse(macro_template_for_source(header), "template-for-#{label}")
      detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{detail}"
      result.tree.should be_nil, label
    end
  end

  it "keeps a close marker inside an embedded line comment from ending the expression" do
    source = <<-CRYSTAL
      macro comment_marker
        {% value = 1 # decoy %}
        value %}
      end
    CRYSTAL
    tree = macro_definition_complete!(source, "template-expression-comment-close")

    wrappers = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateExpression)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.child_count.should eq(1)
    expression_close = source.index("%}", source.index("value %}").not_nil!).not_nil! + 2
    wrapper.span.end_byte.should eq(expression_close.to_i64)
    macro_definition_node_text(tree, wrapper).should contain("# decoy %}")
    macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateOutput).size.should eq(0)
  end

  it "keeps escaped template control markers as literal body text" do
    source = <<-CRYSTAL
      module Probe
        macro escaped
          \\{% if flag %}
            literal body
          \\{% end %}
        end

        def after
          :after
        end
      end
    CRYSTAL
    source.should contain("\\{% if flag %}")
    source.should contain("\\{% end %}")
    source.should_not contain("\\\\{%")
    tree = macro_definition_complete!(source, "escaped-control-markers")
    macro_node = macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroDef).first
    body = tree.resolve(macro_node.children[1])
    text = body.children.map { |ref| tree.resolve(ref) }
      .select { |node| node.kind == AdamasV2::SyntaxNodeKind::MacroTemplateText }
      .map { |node| macro_definition_node_text(tree, node) }.join
    text.should contain("\\{% if flag %}")
    text.should contain("\\{% end %}")
    macro_definition_nodes(tree, AdamasV2::SyntaxNodeKind::MacroTemplateIf).should be_empty
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef && node.name == "after" }.size.should eq(1)
  end

  it "rejects a declaration whose macro end is missing" do
    macro_definition_rejected!(<<-CRYSTAL, "missing-end")
      module Probe
        macro missing
          property value
      end
    CRYSTAL
  end

  it "rejects typed restrictions in macro parameters" do
    macro_definition_rejected!(<<-CRYSTAL, "typed-parameter-restriction")
      module Probe
        macro restricted(value : Int32)
        end
      end
    CRYSTAL
  end

  it "rejects a result type in a macro header" do
    macro_definition_rejected!(<<-CRYSTAL, "result-type")
      module Probe
        macro result : Int32
        end
      end
    CRYSTAL
  end

  it "rejects a receiver in a macro header" do
    macro_definition_rejected!(<<-CRYSTAL, "receiver-header")
      module Probe
        macro Probe.receiver
        end
      end
    CRYSTAL
  end
end
