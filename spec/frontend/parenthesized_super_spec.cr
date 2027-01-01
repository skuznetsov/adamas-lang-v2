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
          super(1, 2,)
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
    positional.span.end_byte.should eq(source.index("super(1, 2,)").not_nil!.to_i64 + "super(1, 2,)".bytesize)
  end

  it "keeps a spaced grouped super operand in command-call form" do
    source = "class Parent\n  def f\n    super (1)\n  end\nend\n"
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(1)
    grouped = tree.resolve(call.children.first)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    parenthesized_super_text(result.revision, grouped.span).should eq("(1)")
    parenthesized_super_text(result.revision, call.span).should eq("super (1)")
  end

  it "keeps empty or comma-list spaced operands tree-free" do
    sources = [
      {"class Parent\n  def f\n    super ()\n  end\nend\n", "empty grouped operand"},
      {"class Parent\n  def f\n    super (1, 2,)\n  end\nend\n", "comma-list grouped operand"},
    ]
    sources.each do |test_case|
      result = parenthesized_super_parse(test_case[0])
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), test_case[1]
      result.tree.should be_nil
    end
  end

  it "keeps a newline or comment before grouped syntax as a separate expression" do
    sources = [
      "class Parent < Base\n  def f\n    super\n    (1)\n  end\nend\n",
      "class Parent < Base\n  def f\n    super # comment\n    (1)\n  end\nend\n",
    ]
    sources.each do |source|
      result = parenthesized_super_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      method = tree.nodes.find! { |node| node.kind.method_def? && node.name == "f" }
      body = tree.resolve(method.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      body.children.size.should eq(1)
      expressions = tree.resolve(body.children.first)
      expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
      expressions.children.size.should eq(2)
      call = tree.resolve(expressions.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("super")
      call.call_form.should eq(AdamasV2::CallForm::Implicit)
      grouped = tree.resolve(expressions.children.last)
      grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      parenthesized_super_text(result.revision, grouped.span).should eq("(1)")
    end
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

  it "parses bare, nested, and command super forms through the common Call grammar" do
    source = <<-CRYSTAL
      class Child < Parent
        def forward
          super
        end

        def nested(value)
          result = outer(super(value))
          result
        end

        def command(value)
          super value
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "super" }
    calls.size.should eq(3)
    expected = [
      {"super", AdamasV2::CallForm::Implicit, 0},
      {"super(value)", AdamasV2::CallForm::ParenthesizedDirect, 1},
      {"super value", AdamasV2::CallForm::ImplicitArguments, 1},
    ]
    calls.sort_by(&.span.start_byte).each_with_index do |call, index|
      spelling, form, child_count = expected[index]
      call.call_form.should eq(form)
      call.children.size.should eq(child_count)
      start = source.index(spelling).not_nil!.to_i64
      call.span.start_byte.should eq(start)
      call.span.end_byte.should eq(start + spelling.bytesize)
      parenthesized_super_text(result.revision, call.span).should eq(spelling)
      call.name_span.should_not be_nil
      parenthesized_super_text(result.revision, call.name_span.not_nil!).should eq("super")
    end
  end

  it "distinguishes tight signed super arguments from spaced binary operators" do
    source = <<-CRYSTAL
      class Child < Parent
        def signed
          super +1
          super -1
          super + 1
          super - 1
        end
      end
      CRYSTAL
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tight = [
      {"super +1", "+1"},
      {"super -1", "-1"},
    ]
    tight.each do |spelling, signed_value|
      call_start = source.index(spelling).not_nil!.to_i64
      call = tree.nodes.find! do |node|
        node.kind.call? && node.name == "super" && node.span.start_byte == call_start
      end
      call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      call.children.size.should eq(1)
      argument = tree.resolve(call.children.first)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      argument.value.should eq(signed_value)
      argument.span.start_byte.should eq(call_start + "super ".bytesize)
      argument.span.end_byte.should eq(call_start + spelling.bytesize)
      parenthesized_super_text(result.revision, argument.span).should eq(signed_value)
    end

    [{"+", "super + 1"}, {"-", "super - 1"}].each do |operator, spelling|
      expression_start = source.index(spelling).not_nil!.to_i64
      expression = tree.nodes.find! do |node|
        node.kind.call? && node.name == operator && node.span.start_byte == expression_start
      end
      expression.children.size.should eq(2)
      receiver = tree.resolve(expression.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      receiver.name.should eq("super")
      receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
      receiver.children.should be_empty
      right = tree.resolve(expression.children.last)
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      right.value.should eq("1")
      parenthesized_super_text(result.revision, expression.span).should eq(spelling)
    end
  end

  it "keeps tight super signs as binary operators in macro expressions" do
    [{"+", "super +1", "1"}, {"-", "super -1", "1"}, {"+", "super +1.25", "1.25"}].each do |operator, spelling, value|
      source = "macro probe\n  {% #{spelling} %}\nend\n"
      result = parenthesized_super_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      expression_start = source.index(spelling).not_nil!.to_i64
      expression = tree.nodes.find do |node|
        node.kind.call? && node.name == operator && node.span.start_byte == expression_start
      end
      node_summary = tree.nodes.map do |node|
        "#{node.kind}/#{node.name || "-"}@#{node.span.start_byte}..#{node.span.end_byte}"
      end.join(" | ")
      expression.should_not be_nil, node_summary
      expression = expression.not_nil!
      expression.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      expression.name.should eq(operator)
      expression.children.size.should eq(2)
      left = tree.resolve(expression.children.first)
      left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      left.name.should eq("super")
      right = tree.resolve(expression.children.last)
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      right.value.should eq(value)
      parenthesized_super_text(result.revision, expression.span).should eq(spelling)
    end
  end

  it "preserves super named and block arguments as ordinary Call children" do
    cases = [
      {"named plus block argument", "class Child < Parent\n  def forward(block)\n    super(key: 1, &block)\n  end\nend\n", AdamasV2::CallForm::ParenthesizedDirect, ["NamedArgument", "BlockArgument"] of String},
    ]

    cases.each do |label, source, form, child_kinds|
      result = parenthesized_super_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      call = tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
      call.call_form.should eq(form), label
      call.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(child_kinds), label
      spelling = "super(key: 1, &block)"
      start = source.index(spelling).not_nil!.to_i64
      call.span.start_byte.should eq(start), label
      call.span.end_byte.should eq(start + spelling.bytesize), label
      parenthesized_super_text(result.revision, call.span).should eq(spelling), label
    end
  end

  it "keeps attached brace, do, and shorthand blocks on the super Call" do
    cases = [
      {"brace", "class Child < Parent\n  def forward\n    super() { 1 }\n  end\nend\n", "super() { 1 }"},
      {"do", "class Child < Parent\n  def forward\n    super do\n      1\n    end\n  end\nend\n", "super do\n      1\n    end"},
      {"shorthand", "class Child < Parent\n  def forward\n    super(&.foo)\n  end\nend\n", "super(&.foo)"},
    ]

    cases.each do |label, source, spelling|
      result = parenthesized_super_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      call = tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
      call.name.should eq("super")
      if label != "shorthand"
        wrapper = tree.nodes.find! do |node|
          node.kind.call_with_block? && node.children.size == 2 &&
            tree.resolve(node.children.first).ref == call.ref
        end
        block = tree.resolve(wrapper.children.last)
        block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
        block.children.size.should eq(1)
        body = tree.resolve(block.children.first)
        body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        body.value.should eq("1")
        parenthesized_super_text(result.revision, wrapper.span).should eq(spelling), label
        parenthesized_super_text(result.revision, block.span).should eq(
          label == "brace" ? "{ 1 }" : "do\n      1\n    end"
        ), label
      else
        call.children.size.should eq(1)
      end
      start = source.index(spelling).not_nil!.to_i64
      call.span.start_byte.should eq(start), label
    end
  end

  it "distinguishes syntax-only root and self super calls from dispatch semantics" do
    root_source = "super()\n"
    root_result = parenthesized_super_parse(root_source)
    root_result.status.should eq(AdamasV2::ParseStatus::Complete), root_result.issue.try(&.message)
    root_call = root_result.tree.not_nil!.nodes.find! { |node| node.kind.call? && node.name == "super" }
    root_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    parenthesized_super_text(root_result.revision, root_call.span).should eq("super()")

    self_source = "class Child < Parent\n  def forward\n    self.super()\n  end\nend\n"
    self_result = parenthesized_super_parse(self_source)
    self_result.status.should eq(AdamasV2::ParseStatus::Complete), self_result.issue.try(&.message)
    self_tree = self_result.tree.not_nil!
    self_call = self_tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
    self_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    self_call.children.size.should eq(1)
    receiver = self_tree.resolve(self_call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("self")
    parenthesized_super_text(self_result.revision, self_call.span).should eq("self.super()")

    self_method_source = "class Child < Parent\n  def self.forward\n    super()\n  end\nend\n"
    self_method_result = parenthesized_super_parse(self_method_source)
    self_method_result.status.should eq(AdamasV2::ParseStatus::Complete), self_method_result.issue.try(&.message)
    self_method_call = self_method_result.tree.not_nil!.nodes.find! do |node|
      node.kind.call? && node.name == "super"
    end
    self_method_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    parenthesized_super_text(self_method_result.revision, self_method_call.span).should eq("super()")

    top_level_method_source = "def forward\n  super()\nend\n"
    top_level_method_result = parenthesized_super_parse(top_level_method_source)
    top_level_method_result.status.should eq(AdamasV2::ParseStatus::Complete), top_level_method_result.issue.try(&.message)
    top_level_method_call = top_level_method_result.tree.not_nil!.nodes.find! do |node|
      node.kind.call? && node.name == "super"
    end
    top_level_method_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    parenthesized_super_text(top_level_method_result.revision, top_level_method_call.span).should eq("super()")
  end

  it "preserves macro super as Var when bare and Call when explicit" do
    source = "macro probe(value)\n  {% super %}\n  {% super() %}\n  {% super value %}\nend\n"
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "super" }.sort_by(&.span.start_byte)
    calls.size.should eq(2)
    calls[0].call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    calls[0].children.should be_empty
    calls[1].call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    calls[1].children.size.should eq(1)
    argument = tree.resolve(calls[1].children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq("value")
    tree.nodes.any? { |node| node.kind.var? && node.name == "super" }.should be_true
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

  it "keeps explicit super calls source-owned inside Proc literal bodies" do
    source = "class C\n  def f\n    callback = -> { super() }\n  end\nend\n"
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find!(&.kind.proc_literal?)
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.should be_empty
    call.span.start_byte.should be >= proc_literal.span.start_byte
    call.span.end_byte.should be <= proc_literal.span.end_byte
    parenthesized_super_text(result.revision, call.span).should eq("super()")
  end

  it "keeps parenthesized super source-owned inside control-body statements" do
    source = "class C\n  def f\n    if true\n      super()\n    end\n  end\nend\n"
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find!(&.kind.if?)
    control.children.size.should eq(3)
    tree.resolve(control.children.first).kind.bool_literal?.should be_true
    call = tree.resolve(control.children[1])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("super")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    parenthesized_super_text(result.revision, call.span).should eq("super()")
    call.span.start_byte.should eq(source.index("super()").not_nil!.to_i64)
    parenthesized_super_text(result.revision, control.span).should eq("if true\n      super()\n    end")
  end

  it "passes an untyped block formal on to super" do
    source = "class C\n  def f(&block)\n    super(&block)\n  end\nend\n"
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    {formal.name, formal.children.size}.should eq({"block", 0})
    tree.nodes.count { |node| node.kind.var? && node.name == "block" }.should eq(1)
  end

  it "preserves a source-owned splat argument in a parenthesized super call" do
    source = "class C\n  def f(args : Array(Int32))\n    super(*args)\n  end\nend\n"
    result = parenthesized_super_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("args")

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("super")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)

    splat = tree.resolve(call.children.first)
    splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
    splat.children.size.should eq(1)
    splat_start = source.index("*args").not_nil!.to_i64
    splat.span.start_byte.should eq(splat_start)
    splat.span.end_byte.should eq(splat_start + "*args".bytesize)
    parenthesized_super_text(result.revision, splat.span).should eq("*args")

    argument = tree.resolve(splat.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq("args")
    argument.span.start_byte.should eq(splat_start + 1)
    argument.span.end_byte.should eq(splat.span.end_byte)
    parenthesized_super_text(result.revision, argument.span).should eq("args")
  end

  it "accepts super as the operand of splats, prefixes and receivers" do
    [
      "def f\n  g(*super)\nend",
      "def f\n  g(super, 1)\nend",
      "def f\n  !super\nend",
      "def f\n  super.g(k: 1)\nend",
      "def f\n  a[super]\nend",
      "def f\n  ->{ super }\nend",
    ].each do |source|
      result = parenthesized_super_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      calls = result.tree.not_nil!.nodes.select { |node| node.kind.call? && node.name == "super" }
      calls.size.should eq(1), source
    end
  end
end
