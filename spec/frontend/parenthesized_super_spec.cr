require "../spec_helper"

private def parenthesized_super_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("parenthesized-super", "mem://parenthesized-super/constructor", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def parenthesized_super_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "parenthesized super direct statements" do
  it "parses constructor super arguments as the sole MethodBody Call" do
    source = <<-CRYSTAL
      class Child < Parent
        def initialize(id, span)
          super(id, span)
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "initialize" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)

    signature_start = source.index("def initialize(id, span)").not_nil!.to_i64
    id_parameter_start = signature_start + "def initialize(".bytesize
    span_parameter_start = id_parameter_start + "id, ".bytesize
    parameter_starts = [id_parameter_start, span_parameter_start]
    ["id", "span"].each_with_index do |expected_name, index|
      parameter = tree.resolve(signature.children[index])
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
      parameter.name.should eq(expected_name)
      name_span = parameter.name_span.not_nil!
      name_span.start_byte.should eq(parameter_starts[index])
      name_span.end_byte.should eq(name_span.start_byte + expected_name.bytesize)
      parenthesized_super_text(result.revision, name_span).should eq(expected_name)
    end

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("super")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(2)

    call_start = source.index("super(id, span)").not_nil!.to_i64
    call_end = call_start + "super(id, span)".bytesize
    call.span.start_byte.should eq(call_start)
    call.span.end_byte.should eq(call_end)
    parenthesized_super_text(result.revision, call.span).should eq("super(id, span)")
    name_span = call.name_span.not_nil!
    name_span.start_byte.should eq(call_start)
    name_span.end_byte.should eq(call_start + "super".bytesize)
    parenthesized_super_text(result.revision, name_span).should eq("super")

    argument_starts = [call_start + "super(".bytesize, call_start + "super(id, ".bytesize]
    ["id", "span"].each_with_index do |expected_name, index|
      argument = tree.resolve(call.children[index])
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      argument.name.should eq(expected_name)
      argument.span.start_byte.should eq(argument_starts[index])
      argument.span.end_byte.should eq(argument_starts[index] + expected_name.bytesize)
      parenthesized_super_text(result.revision, argument.span).should eq(expected_name)
    end
  end

  it "admits explicit zero-argument and positional calls with complete outer trivia" do
    source = <<-CRYSTAL
      class Parent
        def value
          1
        end
      end

      class Child < Parent
        def empty
          # a complete leading comment is an outer statement separator
          super()
          # and a complete trailing comment is also permitted
        end

        def positional
          super (1, 2,)
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "super" }
    calls.size.should eq(2)
    calls.each do |call|
      parent = tree.nodes.find { |candidate| candidate.kind.method_body? && candidate.children == [call.ref] }
      parent.should_not be_nil
    end
    calls.find { |call| call.children.empty? }.should_not be_nil
    positional = calls.find! { |call| !call.children.empty? }
    positional.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    positional.children.size.should eq(2)
    positional.children.map { |ref| tree.resolve(ref).value.not_nil! }.should eq(["1", "2"])
    positional.span.end_byte.should eq(source.index("super (1, 2,)").not_nil!.to_i64 + "super (1, 2,)".bytesize)
  end

  it "accepts repeated LexItem-style constructor forwarding in one nominal owner" do
    source = <<-CRYSTAL
      class Child < Parent
        def token(id, span, kind, value)
          super(id, span)
        end

        def trivia(id, span, kind)
          super(id, span)
        end

        def unsupported(id, span, kind)
          super(id, span)
        end

        def error(id, span, diagnostic)
          super(id, span)
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "super" }
    calls.size.should eq(4)
    calls.each do |call|
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.children.size.should eq(2)
      body = tree.nodes.find! { |candidate| candidate.kind.method_body? && candidate.children == [call.ref] }
      body.children.should eq([call.ref])
    end
    ["token", "trivia", "unsupported", "error"].each do |method_name|
      tree.nodes.any? { |node| node.kind.method_def? && node.name == method_name }.should be_true
    end
  end

  it "supports direct calls in module, struct, and abstract class owners with complete header trivia" do
    source = <<-CRYSTAL
      module M # complete nominal-member separator
        def scan
          # complete MethodBody separator
          super()
        end
      end

      struct S
        def scan
          super()
        end
      end

      abstract # abstract-class header trivia
      class A
        def scan
          super()
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "super" }
    calls.size.should eq(3)
    calls.each do |call|
      body = tree.nodes.find! { |candidate| candidate.kind.method_body? && candidate.children == [call.ref] }
      body.children.should eq([call.ref])
    end
    module_owner = tree.nodes.find(&.kind.module_def?).not_nil!
    module_owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    module_path = tree.resolve(module_owner.children.first)
    module_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    module_path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }.should eq(["M"])

    struct_owner = tree.nodes.find { |node| node.kind.class_def? && node.is_struct }.not_nil!
    struct_owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    struct_owner.is_struct.should be_true
    struct_owner.is_abstract.should be_false
    struct_path = tree.resolve(struct_owner.children.first)
    struct_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    struct_path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }.should eq(["S"])

    abstract_owner = tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
    abstract_owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    abstract_owner.is_struct.should be_false
    abstract_owner.is_abstract.should be_true
    abstract_path = tree.resolve(abstract_owner.children.first)
    abstract_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    abstract_path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }.should eq(["A"])
  end

  it "preserves ordinary receiver super calls with sibling statements" do
    source = <<-CRYSTAL
      class C
        def self.f(receiver : C) : C
          1
          receiver.super()
        end

        def self.g(receiver : C) : C
          2
          receiver.super()
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "super" }
    calls.size.should eq(2)
    calls.each do |call|
      call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      expressions = tree.nodes.find! do |candidate|
        candidate.kind.expressions? && candidate.children.size == 2 && candidate.children.last == call.ref
      end
      tree.resolve(expressions.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      body = tree.nodes.find! { |candidate| candidate.kind.method_body? && candidate.children == [expressions.ref] }
      body.children.should eq([expressions.ref])
    end
  end

  it "admits a source-owned block argument in a direct super call" do
    source = <<-CRYSTAL
      class Child < Parent
        def forward(handler : Int32)
          super(&handler)
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find! { |node| node.kind.method_def? && node.name == "forward" }
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("super")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)

    argument = tree.resolve(call.children.first)
    argument.kind.to_s.should eq("BlockArgument")
    call_start = source.index("super(&handler)").not_nil!.to_i64
    marker_start = call_start + "super(".bytesize
    argument.span.start_byte.should eq(marker_start)
    argument.span.end_byte.should eq(marker_start + "&handler".bytesize)
    argument.children.size.should eq(1)
    operand = tree.resolve(argument.children.first)
    operand.kind.var?.should be_true
    operand.name.should eq("handler")
    operand.span.start_byte.should eq(marker_start + 1)
    operand.span.end_byte.should eq(marker_start + "&handler".bytesize)
  end

  it "admits direct super statements in private and protected nominal methods" do
    cases = [
      {
        "private class method",
        "class PrivateChild < Parent\n  private def forward(value : String)\n    super(value)\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::DeclarationVisibility::Private,
        "forward",
        "super(value)",
      },
      {
        "protected class constructor",
        "class SHA256 < BaseDigest\n  protected def initialize(ctx : String)\n    super(\"SHA256\", ctx)\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::DeclarationVisibility::Protected,
        "initialize",
        "super(\"SHA256\", ctx)",
      },
      {
        "private module method",
        "module PrivateMethods\n  private def forward(value : String)\n    super(value)\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::ModuleDef,
        AdamasV2::DeclarationVisibility::Private,
        "forward",
        "super(value)",
      },
      {
        "protected module method",
        "module ProtectedMethods\n  protected def forward(value : String)\n    super(value)\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::ModuleDef,
        AdamasV2::DeclarationVisibility::Protected,
        "forward",
        "super(value)",
      },
    ]

    parsed = cases.map do |row|
      {row[0], row[1], parenthesized_super_parse(row[1])}
    end
    failures = parsed.compact_map do |entry|
      if entry[2].status != AdamasV2::ParseStatus::Complete
        label = entry[0]
        result = entry[2]
        "#{label}: #{result.status} (#{result.issue.try(&.message)})"
      end
    end
    failures.should be_empty

    parsed.each_with_index do |entry, index|
      label = entry[0]
      source = entry[1]
      result = entry[2]
      expected = cases[index]
      owner_kind = expected[2]
      visibility = expected[3]
      method_name = expected[4]
      call_source = expected[5]
      result.status.should eq(AdamasV2::ParseStatus::Complete), label
      tree = result.tree.not_nil!

      owner = tree.nodes.find { |node| node.kind == owner_kind }.not_nil!
      nominal_body = tree.resolve(owner.children.last)
      nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
      wrapper = tree.nodes.find do |node|
        node.kind.visibility_modifier? && node.children == [method.ref]
      end.not_nil!
      wrapper.visibility.should eq(visibility)
      visibility_text = visibility.private? ? "private" : "protected"
      wrapper_start = source.index("#{visibility_text} def").not_nil!.to_i64
      wrapper.span.start_byte.should eq(wrapper_start)
      method_start = source.index("def #{method_name}").not_nil!.to_i64
      method_end = source.index("\n  end\n", method_start).not_nil!.to_i64 + "\n  end".bytesize
      method.span.start_byte.should eq(method_start)
      method.span.end_byte.should eq(method_end)
      wrapper.span.end_byte.should eq(method.span.end_byte)
      parenthesized_super_text(result.revision, wrapper.span).should eq(source[wrapper_start.to_i...method_end.to_i])
      parenthesized_super_text(result.revision, method.span).should eq(source[method_start.to_i...method_end.to_i])

      body = tree.resolve(method.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      body.children.size.should eq(1)
      call = tree.resolve(body.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("super")
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.span.start_byte.should eq(source.index(call_source).not_nil!.to_i64)
      call.span.end_byte.should eq(call.span.start_byte + call_source.bytesize)
      parenthesized_super_text(result.revision, call.span).should eq(call_source)
    end
  end

  it "keeps unsupported super forms tree-free" do
    sources = [
      {"class C\n  def f\n    super\n  end\nend\n", "bare forwarding"},
      {"class C\n  def f\n    super 1\n  end\nend\n", "command form"},
      {"class C\n  def f(*args)\n    super(*args)\n  end\nend\n", "splat argument"},
      {"class C\n  def f(&block)\n    super(&block)\n  end\nend\n", "untyped method block formal"},
      {"class C\n  def f\n    super() { 1 }\n  end\nend\n", "attached block"},
      {"class C\n  def f(value = super())\n  end\nend\n", "default-argument context"},
      {"class C\n  def f\n    1\n    super()\n  end\nend\n", "sibling statement"},
      {"class C\n  def f\n    x = super()\n  end\nend\n", "value context"},
      {"class C\n  def f\n    outer(super())\n  end\nend\n", "nested argument"},
      {"class C\n  def f\n    super(key: 1)\n  end\nend\n", "named argument"},
      {"class C\n  def f\n    super # comment\n    ()\n  end\nend\n", "comment between name and paren"},
      {"class C\n  def f\n    super\n    ()\n  end\nend\n", "newline between name and paren"},
      {"class C\n  def self.f\n    super()\n  end\nend\n", "receiver-qualified method"},
      {"class C\n  def f\n    callback = -> { super() }\n  end\nend\n", "Proc body"},
      {"def f\n  super()\nend\n", "top-level method"},
      {"class C\n  def f\n    if true\n      super()\n    end\n  end\nend\n", "control body"},
      {"super()\n", "top-level call"},
    ]

    sources.each do |source, label|
      result = parenthesized_super_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil
    end
  end
end
