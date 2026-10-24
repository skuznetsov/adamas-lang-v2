require "../spec_helper"

private def contextual_name_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("contextual-name-grammar", "mem://contextual-name-grammar/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def contextual_name_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def contextual_name_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = contextual_name_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), detail
  result.tree.should_not be_nil
  result
end

private def contextual_name_refused!(source : String, label : String) : AdamasV2::ParseResult
  result = contextual_name_parse(source, label)
  result.status.complete?.should be_false, label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  result.issue.should_not be_nil, label
  result
end

private def contextual_keyword_method_names : Array(String)
  [
    "abstract", "alias", "alignof", "annotation", "asm", "begin", "break", "case", "class", "def",
    "do", "else", "elsif", "end", "ensure", "enum", "extend", "false", "for", "fun", "if", "in",
    "include", "instance_alignof", "instance_sizeof", "lib", "macro", "module", "next", "nil", "of",
    "offsetof", "out", "pointerof", "private", "protected", "require", "rescue", "return", "select",
    "self", "sizeof", "struct", "super", "then", "true", "type", "typeof", "uninitialized", "union",
    "unless", "until", "verbatim", "when", "while", "with", "yield",
  ]
end

private def contextual_name_assert_method_name!(
  source : String,
  label : String,
  expected_name : String,
  has_self_receiver : Bool,
) : Nil
  result = contextual_name_complete!(source, label)
  tree = result.tree.not_nil!
  definitions = tree.nodes.select do |node|
    node.kind.method_def? && node.name == expected_name
  end
  definitions.size.should eq(1), label
  definition = definitions.first
  name_span = definition.name_span.not_nil!
  contextual_name_text(result, name_span).should eq(expected_name), label

  if has_self_receiver
    definition.children.size.should eq(3), label
    tree.resolve(definition.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver), label
  else
    definition.children.size.should eq(2), label
  end

  body = tree.resolve(definition.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody), label
  tree.nodes.any? { |node| node.kind.number_literal? && node.value == "1" }.should be_true, label
end

private def contextual_name_assert_root_keyword_parameter!(name : String, label : String) : Nil
  source = "def use_keyword_parameter(#{name})\n  1\nend\nuse_keyword_parameter(1)\n"
  result = contextual_name_complete!(source, label)
  tree = result.tree.not_nil!
  method = tree.nodes.find { |node| node.kind.method_def? && node.name == "use_keyword_parameter" }.not_nil!
  signature = tree.resolve(method.children.first)
  parameter = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_parameter?).not_nil!
  parameter.name.should eq(name), label
  parameter.name_span.should_not be_nil, label
  contextual_name_text(result, parameter.name_span.not_nil!).should eq(name), label
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody), label
  tree.nodes.any? { |node| node.kind.number_literal? && node.value == "1" }.should be_true, label
end

describe "contextual names through the public Parser" do
  it "routes admitted contextual names through ordinary parenthesized and command calls" do
    names = ["for", "of", "out", "type", "uninitialized", "union", "verbatim"]
    names.each_with_index do |name, index|
      call_cases = [
        {role: "parenthesized", source: "#{name}(1)", form: AdamasV2::CallForm::ParenthesizedDirect},
        {role: "command", source: "#{name} 1", form: AdamasV2::CallForm::ImplicitArguments},
      ]
      call_cases.each do |call_case|
        source = call_case[:source]
        label = "contextual-call-#{index}-#{call_case[:role]}"
        result = contextual_name_complete!(source, label)
        tree = result.tree.not_nil!
        calls = tree.nodes.select do |node|
          node.kind.call? && node.name == name && node.call_form == call_case[:form]
        end
        calls.size.should eq(1), label

        call = calls.first
        name_span = call.name_span.not_nil!
        contextual_name_text(result, name_span).should eq(name), label
        name_span.start_byte.should eq(0), label
        name_span.end_byte.should eq(name.bytesize.to_i64), label
        call.children.size.should eq(1), label
        argument = tree.resolve(call.children.first)
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
        argument.value.should eq("1"), label
        contextual_name_text(result, call.span).should eq(source), label
        call.span.start_byte.should eq(0), label
        call.span.end_byte.should eq(source.bytesize.to_i64), label
      end
    end
  end

  it "keeps unbound root atoms as implicit Calls and binds assignments and later reads as Vars" do
    names = ["for", "of", "out", "type", "uninitialized", "union", "verbatim"]
    names.each_with_index do |name, index|
      source = "#{name}\n#{name} = 1\n#{name}\n"
      result = contextual_name_complete!(source, "root-atom-#{index}")
      tree = result.tree.not_nil!

      calls = tree.nodes.select do |node|
        node.kind.call? && node.name == name && node.call_form.try(&.implicit?) == true
      end
      calls.size.should eq(1), name
      call_name = calls.first.name_span.not_nil!
      contextual_name_text(result, call_name).should eq(name)

      assignments = tree.nodes.select(&.kind.assign?)
      assignments.size.should eq(1), name
      assignment = assignments.first
      assignment.children.size.should eq(2), name
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), name
      target.name.should eq(name), name
      contextual_name_text(result, target.span).should eq(name)

      reads = tree.nodes.select { |node| node.kind.var? && node.name == name }
      reads.size.should eq(2), name
      reads.each { |read| contextual_name_text(result, read.span).should eq(name) }
      reads.map(&.span.start_byte).sort.should eq([
        source.index("#{name} =").not_nil!.to_i64,
        source.rindex(name).not_nil!.to_i64,
      ].sort), name
    end
  end

  it "admits the seven ordinary contextual names in method-body assignment and read roles" do
    names = ["for", "of", "out", "type", "uninitialized", "union", "verbatim"]
    names.each_with_index do |name, index|
      source = <<-CRYSTAL
        class ContextualMethodLocal
          def read
            #{name} = 1
            #{name}
          end
        end
        CRYSTAL
      result = contextual_name_complete!(source, "method-assignment-#{index}")
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
      tree.resolve(method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      assignment = tree.nodes.find(&.kind.assign?).not_nil!
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), name
      target.name.should eq(name), name
      contextual_name_text(result, target.span).should eq(name)
      reads = tree.nodes.select { |node| node.kind.var? && node.name == name }
      reads.size.should eq(2), name
      reads.each { |read| contextual_name_text(result, read.span).should eq(name) }
    end
  end

  it "keeps unbound root names as Calls and binds later assignment reads as Vars" do
    source = "type\ntype = 1\ntype\n"
    result = contextual_name_complete!(source, "root-type-binding")
    tree = result.tree.not_nil!

    calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "type" && node.call_form.try(&.implicit?) == true
    end
    calls.size.should eq(1)
    contextual_name_text(result, calls.first.name_span.not_nil!).should eq("type")
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    reads = tree.nodes.select { |node| node.kind.var? && node.name == "type" }
    reads.size.should eq(2)
    reads.each { |node| contextual_name_text(result, node.span).should eq("type") }
  end

  it "admits the seven measured names as typed locals in a method-body statement slot" do
    names = ["for", "of", "out", "type", "uninitialized", "union", "verbatim"]
    names.each_with_index do |name, index|
      source = <<-CRYSTAL
        class ContextualTypedLocalHost
          def value
            #{name} : Int32 = 1
            #{name}
          end
        end
        CRYSTAL
      result = contextual_name_complete!(source, "typed-local-#{index}")
      tree = result.tree.not_nil!
      declarations = tree.nodes.select(&.kind.typed_local_declaration?)
      declarations.size.should eq(1), name
      declaration = declarations.first
      target = tree.resolve(declaration.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), name
      target.name.should eq(name), name
      contextual_name_text(result, target.span).should eq(name)
      tree.resolve(declaration.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      tree.resolve(declaration.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      reads = tree.nodes.select { |node| node.kind.var? && node.name == name }
      reads.size.should eq(2), name
      reads.each { |read| contextual_name_text(result, read.span).should eq(name) }
    end
  end

  it "admits contextual typed locals at root and in a nested control body" do
    root = contextual_name_complete!("type : Int32 = 1\ntype\n", "typed-local-root-owner")
    root_tree = root.tree.not_nil!
    root_declaration = root_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    root_target = root_tree.resolve(root_declaration.children.first)
    root_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    root_target.name.should eq("type")
    contextual_name_text(root, root_target.span).should eq("type")
    root_reads = root_tree.nodes.select { |node| node.kind.var? && node.name == "type" }
    root_reads.size.should eq(2)
    root_reads.each { |node| contextual_name_text(root, node.span).should eq("type") }

    for_source = "for : Int32 = 1\nfor\n"
    for_result = contextual_name_complete!(for_source, "typed-local-root-for")
    for_tree = for_result.tree.not_nil!
    for_declaration = for_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    for_target = for_tree.resolve(for_declaration.children.first)
    for_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    for_target.name.should eq("for")

    nested = <<-CRYSTAL
      class ContextualTypedLocalGuard
        def value
          if true
            type : Int32 = 1
            type
          end
        end
      end
      CRYSTAL
    nested_result = contextual_name_complete!(nested, "typed-local-nested-owner")
    nested_tree = nested_result.tree.not_nil!
    nested_declaration = nested_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    nested_target = nested_tree.resolve(nested_declaration.children.first)
    nested_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nested_target.name.should eq("type")
    contextual_name_text(nested_result, nested_target.span).should eq("type")
    nested_reads = nested_tree.nodes.select { |node| node.kind.var? && node.name == "type" }
    nested_reads.size.should eq(2)
    nested_reads.each { |node| contextual_name_text(nested_result, node.span).should eq("type") }
  end

  it "admits type assignment and bound reads in existing Proc-literal and nominal-body owners" do
    proc_source = "->(seed : Int32) { type = begin\n seed\nrescue error : Fault\n seed\nend; type }"
    proc_result = contextual_name_complete!(proc_source, "proc-body-type-local")
    proc_tree = proc_result.tree.not_nil!
    proc_literal = proc_tree.nodes.find(&.kind.proc_literal?).not_nil!
    proc_body = proc_tree.resolve(proc_literal.children.last)
    proc_body.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralBody)
    proc_body.children.size.should eq(2)
    proc_assignment = proc_tree.resolve(proc_body.children.first)
    proc_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    proc_target = proc_tree.resolve(proc_assignment.children.first)
    proc_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    proc_target.name.should eq("type")
    contextual_name_text(proc_result, proc_target.span).should eq("type")
    proc_value = proc_tree.resolve(proc_assignment.children.last)
    proc_value.kind.should eq(AdamasV2::SyntaxNodeKind::ExceptionHandler)
    proc_tail = proc_tree.resolve(proc_body.children.last)
    proc_tail.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    proc_tail.name.should eq("type")
    contextual_name_text(proc_result, proc_tail.span).should eq("type")
    proc_reads = proc_tree.nodes.select { |node| node.kind.var? && node.name == "type" }
    proc_reads.size.should eq(2)
    proc_reads.each { |node| contextual_name_text(proc_result, node.span).should eq("type") }

    nominal_source = "class ContextualNominalLocal\n  type = 1\n  type\nend\n"
    nominal_result = contextual_name_complete!(nominal_source, "nominal-body-type-local")
    nominal_tree = nominal_result.tree.not_nil!
    nominal_body = nominal_tree.nodes.find(&.kind.nominal_body?).not_nil!
    nominal_body.children.size.should eq(2)
    nominal_assignment = nominal_tree.resolve(nominal_body.children.first)
    nominal_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    nominal_target = nominal_tree.resolve(nominal_assignment.children.first)
    nominal_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nominal_target.name.should eq("type")
    contextual_name_text(nominal_result, nominal_target.span).should eq("type")
    nominal_reads = nominal_tree.nodes.select { |node| node.kind.var? && node.name == "type" }
    nominal_reads.size.should eq(2)
    nominal_reads.each { |node| contextual_name_text(nominal_result, node.span).should eq("type") }
  end

  it "admits all measured keyword method names at root, nominal, and nominal self-qualified sites" do
    names = contextual_keyword_method_names
    names.size.should eq(57)

    names.each_with_index do |name, index|
      root_source = "def #{name}\n  1\nend\n"
      contextual_name_assert_method_name!(root_source, "root-def-name-#{index}", name, false)

      nominal_source = "class KeywordNameOwner\n  def #{name}\n    1\n  end\nend\n"
      contextual_name_assert_method_name!(nominal_source, "nominal-def-name-#{index}", name, false)

      receiver_source = "class KeywordNameOwner\n  def self.#{name} : Int32\n    1\n  end\nend\n"
      contextual_name_assert_method_name!(receiver_source, "nominal-self-def-name-#{index}", name, true)
    end
  end

  it "refuses the five pseudo-method names in all measured definition roles" do
    names = ["as", "as?", "is_a?", "nil?", "responds_to?"]
    names.each_with_index do |name, index|
      contextual_name_refused!("def #{name}\n  1\nend\n", "root-pseudo-def-#{index}")
      contextual_name_refused!("class PseudoNameOwner\n  def #{name}\n    1\n  end\nend\n", "nominal-pseudo-def-#{index}")
      contextual_name_refused!("class PseudoNameOwner\n  def self.#{name} : Int32\n    1\n  end\nend\n", "nominal-self-pseudo-def-#{index}")
    end
  end

  it "uses bare def self as a method name and a dot to introduce a receiver" do
    source = "def self\n  1\nend\n"
    result = contextual_name_complete!(source, "bare-def-self-name")
    tree = result.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "self" }.not_nil!
    definition.children.size.should eq(2)
    contextual_name_text(result, definition.name_span.not_nil!).should eq("self")
    tree.nodes.select(&.kind.method_self_receiver?).should be_empty

    contextual_name_refused!("def self.type\n  1\nend\n", "root-receiver-qualified-def-deferred")
  end

  it "admits the measured 20 keyword names in root untyped parameter headers" do
    names = [
      "annotation", "as", "as?", "do", "else", "elsif", "ensure", "for", "is_a?", "nil?", "of",
      "rescue", "responds_to?", "super", "then", "type", "uninitialized", "union", "verbatim", "when",
    ]
    names.each_with_index do |name, index|
      contextual_name_assert_root_keyword_parameter!(name, "root-untyped-parameter-#{index}")
    end
  end

  it "binds the six ordinary contextual parameter reads without widening header-only roles" do
    names = ["for", "of", "type", "uninitialized", "union", "verbatim"]
    names.each_with_index do |name, index|
      source = "def use_keyword_parameter(#{name})\n  #{name}\nend\nuse_keyword_parameter(1)\n"
      result = contextual_name_complete!(source, "ordinary-parameter-read-#{index}")
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "use_keyword_parameter" }.not_nil!
      signature = tree.resolve(method.children.first)
      parameter = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_parameter?).not_nil!
      parameter.name.should eq(name)
      contextual_name_text(result, parameter.name_span.not_nil!).should eq(name)
      reads = tree.nodes.select { |node| node.kind.var? && node.name == name }
      reads.size.should eq(1), name
      contextual_name_text(result, reads.first.span).should eq(name)
    end
  end

  it "does not admit out as an untyped parameter or reinterpret dedicated body forms as Vars" do
    contextual_name_refused!(
      "def use_keyword_parameter(out)\n  1\nend\nuse_keyword_parameter(1)\n",
      "out-invalid-parameter"
    )

    {"nil?", "rescue", "ensure"}.each_with_index do |name, index|
      source = "def use_keyword_parameter(#{name})\n  #{name}\nend\nuse_keyword_parameter(1)\n"
      result = contextual_name_parse(source, "dedicated-parameter-body-#{index}")
      if result.status.complete?
        tree = result.tree.not_nil!
        tree.nodes.select { |node| node.kind.var? && node.name == name }.should be_empty, name
      else
        result.tree.should be_nil, name
      end
    end
  end

  it "keeps an unbound parameter-default name as a Call and prior bindings visible to later defaults" do
    source = <<-CRYSTAL
      class ProgressiveParameterScope
        def read(first = first, second = first)
          second
        end
      end
      CRYSTAL
    result = contextual_name_complete!(source, "progressive-parameter-defaults")
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameters = signature.children.map { |ref| tree.resolve(ref) }.select(&.kind.method_parameter?)
    parameters.size.should eq(2)
    first_default = tree.resolve(tree.resolve(parameters.first.children.first).children.first)
    first_default.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    first_default.name.should eq("first")
    second_default = tree.resolve(tree.resolve(parameters.last.children.first).children.first)
    second_default.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    second_default.name.should eq("first")
    body_read = tree.nodes.find { |node| node.kind.var? && node.name == "second" }.not_nil!
    contextual_name_text(result, body_read.span).should eq("second")
  end

  it "admits type in a typed root parameter and keeps its binding in a typed FunctionDef" do
    source = "def invoke(type : Int32) : Int32\n  type\nend\n"
    result = contextual_name_complete!(source, "typed-root-parameter")
    tree = result.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::FunctionDef && node.name == "invoke" }.not_nil!
    signature = tree.resolve(definition.children.first)
    parameter = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.parameter?).not_nil!
    parameter.name.should eq("type")
    contextual_name_text(result, parameter.name_span.not_nil!).should eq("type")
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    body_read = tree.nodes.find { |node| node.kind.var? && node.name == "type" }.not_nil!
    contextual_name_text(result, body_read.span).should eq("type")
  end

  it "admits type in a typed nominal method parameter" do
    source = <<-CRYSTAL
      class ContextualNameBox
        def read(type : Int32)
          type
        end
      end
      CRYSTAL
    result = contextual_name_complete!(source, "typed-nominal-parameter")
    tree = result.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
    signature = tree.resolve(definition.children.first)
    parameter = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_parameter?).not_nil!
    parameter.name.should eq("type")
    contextual_name_text(result, parameter.name_span.not_nil!).should eq("type")
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    body_read = tree.nodes.find { |node| node.kind.var? && node.name == "type" }.not_nil!
    contextual_name_text(result, body_read.span).should eq("type")
  end

  it "admits type as a typed root FunctionDef name without changing its end span" do
    source = "def type() : Int32\n  1\nend\n"
    result = contextual_name_complete!(source, "root-function-name")
    tree = result.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::FunctionDef }.not_nil!
    definition.name.should eq("type")
    contextual_name_text(result, definition.name_span.not_nil!).should eq("type")
    definition.span.validate_for!(result.revision)
    contextual_name_text(result, definition.span).should eq("def type() : Int32\n  1\nend")
    definition.span.end_byte.should eq(source.rindex("end").not_nil!.to_i64 + 3)
  end

  it "rejects a contextual self-initializer without exposing a partial tree" do
    source = "type = type\n"
    result = contextual_name_parse(source, "rhs-before-binding")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    range = issue.range.as(AdamasV2::SourceSpan)
    contextual_name_text(result, range).should eq("type")
    range.start_byte.should eq(source.rindex("type").not_nil!.to_i64)
  end

  it "keeps structural keyword boundaries ahead of generic atom fallback" do
    {"do", "when", "rescue"}.each_with_index do |spelling, index|
      contextual_name_refused!("#{spelling}\n", "standalone-boundary-#{index}")
    end

    source = "def end\n  if true\n    1\n  else\n    2\n  end\nend\n"
    result = contextual_name_complete!(source, "method-name-and-body-boundaries")
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "end" }.not_nil!
    contextual_name_text(result, method.name_span.not_nil!).should eq("end")
    tree.nodes.any?(&.kind.if?).should be_true
  end

  it "keeps contextual method and parameter roles distinct from a real elsif chain" do
    source = "def elsif(do)\n  if true\n    for(1)\n  elsif false\n    2\n  else\n    3\n  end\nend\n"
    result = contextual_name_complete!(source, "contextual-name-elsif-composition")
    tree = result.tree.not_nil!

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "elsif" }.not_nil!
    contextual_name_text(result, method.name_span.not_nil!).should eq("elsif")
    signature = tree.resolve(method.children.first)
    parameter = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_parameter?).not_nil!
    parameter.name.should eq("do")
    contextual_name_text(result, parameter.name_span.not_nil!).should eq("do")

    body = tree.resolve(method.children.last)
    body.kind.method_body?.should be_true
    body.children.size.should eq(1)
    root_if = tree.resolve(body.children.first)
    root_if.kind.if?.should be_true
    tree.if_chain_member?(root_if.ref).should be_true
    contextual_name_text(result, root_if.span).should start_with("if true")

    call = tree.resolve(root_if.children[1])
    call.kind.call?.should be_true
    call.name.should eq("for")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    contextual_name_text(result, call.name_span.not_nil!).should eq("for")
    contextual_name_text(result, call.span).should eq("for(1)")
    call.children.size.should eq(1)
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("1")

    elsif_if = tree.resolve(root_if.children[2])
    elsif_if.kind.if?.should be_true
    tree.if_chain_member?(elsif_if.ref).should be_true
    contextual_name_text(result, elsif_if.span).should start_with("elsif false")
    tree.resolve(elsif_if.children[1]).value.should eq("2")
    tree.resolve(elsif_if.children[2]).value.should eq("3")
    elsif_end = elsif_if.end_span.not_nil!
    root_end = root_if.end_span.not_nil!
    elsif_end.should eq(root_end)
    contextual_name_text(result, root_end).should eq("end")

    tree.nodes.select { |node| node.kind.var? && node.name == "do" }.should be_empty
  end

  it "indexes contextual typed formals under every admitted comparison operator header" do
    {"==", "!=", "<", "<=", ">", ">="}.each_with_index do |operator, operator_index|
      {"", "self."}.each do |receiver|
        {"do", "other"}.each do |parameter_name|
          source = <<-CRYSTAL
            class ContextualOperatorBox
              def #{receiver}#{operator}(#{parameter_name} : Int32) : Bool
                if true
                  true
                elsif false
                  false
                else
                  false
                end
              end
            end
            CRYSTAL
          label = "operator-header-#{operator_index}-#{receiver}-#{parameter_name}"
          result = contextual_name_complete!(source, label)
          tree = result.tree.not_nil!

          method = tree.nodes.find { |node| node.kind.method_def? && node.name == operator }.not_nil!
          method_name = method.name_span.not_nil!
          contextual_name_text(result, method_name).should eq(operator), label
          method_start = source.index("def #{receiver}#{operator}").not_nil!.to_i64
          operator_offset = "def #{receiver}".bytesize.to_i64
          method_name.start_byte.should eq(method_start + operator_offset), label
          method.children.size.should eq(receiver.empty? ? 2 : 3), label

          signature_index = receiver.empty? ? 0 : 1
          signature = tree.resolve(method.children[signature_index])
          parameter = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_parameter?).not_nil!
          parameter.name.should eq(parameter_name), label
          parameter_name_span = parameter.name_span.not_nil!
          contextual_name_text(result, parameter_name_span).should eq(parameter_name), label
          contextual_name_text(result, parameter.span).should eq("#{parameter_name} : Int32"), label
          restriction = tree.resolve(parameter.children.first)
          restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
          contextual_name_text(result, restriction.span).should eq("Int32"), label

          return_type = signature.children.map { |ref| tree.resolve(ref) }.find do |node|
            node.kind.path? && contextual_name_text(result, node.span) == "Bool"
          end.not_nil!
          contextual_name_text(result, return_type.span).should eq("Bool"), label

          body = tree.resolve(method.children.last)
          body.kind.method_body?.should be_true, label
          body_if = tree.resolve(body.children.first)
          body_if.kind.if?.should be_true, label
          tree.if_chain_member?(body_if.ref).should be_true, label
          contextual_name_text(result, body_if.span).should start_with("if true"), label
          elsif_if = tree.resolve(body_if.children[2])
          elsif_if.kind.if?.should be_true, label
          tree.if_chain_member?(elsif_if.ref).should be_true, label
          contextual_name_text(result, elsif_if.span).should start_with("elsif false"), label
          contextual_name_text(result, body_if.end_span.not_nil!).should eq("end"), label
          elsif_if.end_span.should eq(body_if.end_span), label
          tree.nodes.select { |node| node.kind.var? && node.name == "do" }.should be_empty, label
        end
      end
    end
  end
end
