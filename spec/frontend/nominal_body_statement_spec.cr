require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def nominal_body_statement_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nominal-body-statement", "mem://nominal-body-statement", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nominal_body_named_nodes(
  tree : AdamasV2::SyntaxTree,
  name : String,
  kind : AdamasV2::SyntaxNodeKind? = nil,
) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select do |node|
    node.name == name && (kind.nil? || node.kind == kind.not_nil!)
  end
end

private def nominal_body_statement_slice(node : AdamasV2::SyntaxNode, tree : AdamasV2::SyntaxTree) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def nominal_body_rebind_tree_revision(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  &mutate : AdamasV2::SyntaxNode, AdamasV2::SourceRevision -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes
  refs = Hash(Int64, AdamasV2::NodeRef).new
  spans = Hash(Int64, AdamasV2::SourceSpan).new

  nodes.each do |node|
    refs[node.ref.index] = AdamasV2::NodeRef.new(arena, node.ref.index)
    start_byte = node.span.start_byte
    end_byte = node.span.end_byte
    if node.kind.call? && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
      if name_span = node.name_span
        end_byte = name_span.end_byte
      end
    elsif node.kind.assign? && node.children.size == 2
      rhs = spans[node.children.last.index]
      end_byte = rhs.end_byte
    elsif node.kind.nominal_body? && !node.children.empty?
      last_member = spans[node.children.last.index]
      end_byte = last_member.end_byte
    end
    spans[node.ref.index] = AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  end

  rebound_nodes = nodes.map do |node|
    original = yield node, revision
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index],
      original.kind,
      spans[node.ref.index],
      original.name,
      original.value,
      original.children.map { |child| refs[child.index] },
      original.call_form,
      original.name_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      original.integer_literal,
      original.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(
          parameter.name,
          AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
        )
      end,
      original.header_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) }
    )
  end

  root = refs[tree.root.index]
  AdamasV2::SyntaxTree.new(revision, arena, root, rebound_nodes)
end

describe "ordinary statements in nominal bodies" do
  it "admits local assignment, bound reads, reassignment, and the ordinary expression frontier" do
    source = <<-CR
      module LocalStatements
        value = 1
        value = value
        value
        value + 2
        value < 3
        (value)
        invoke(3)
        implicit_name
        4
        true
        nil
        'c'
        "text"
        !false
      end
      CR
    result = nominal_body_statement_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    values = nominal_body_named_nodes(tree, "value", AdamasV2::SyntaxNodeKind::Var)
    values.size.should eq(7)
    values.map { |node| nominal_body_statement_slice(node, tree) }.uniq.should eq(["value"])

    invoke = nominal_body_named_nodes(tree, "invoke", AdamasV2::SyntaxNodeKind::Call).first.not_nil!
    invoke.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    implicit = nominal_body_named_nodes(tree, "implicit_name", AdamasV2::SyntaxNodeKind::Call).first.not_nil!
    implicit.call_form.should eq(AdamasV2::CallForm::Implicit)
    nominal_body_named_nodes(tree, "<", AdamasV2::SyntaxNodeKind::Call).first.not_nil!.call_form.should eq(AdamasV2::CallForm::Operator)
  end

  it "carries lexical locals through nested and reopened nominal bodies" do
    source = <<-CR
      module SharedLocals
        outer = 1
        class Nested
          inner = outer
        end
        after_nested = inner
      end
      module SharedLocals
        after_reopen = after_nested
      end
      CR
    result = nominal_body_statement_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    ["outer", "inner", "after_nested", "after_reopen"].each do |name|
      nominal_body_named_nodes(tree, name, AdamasV2::SyntaxNodeKind::Var).should_not be_empty, name
    end
  end

  it "binds an initialized typed local before a later nominal-body read" do
    source = "module Guarded\n  local : Int32 = 1\n  local\nend\n"
    result = nominal_body_statement_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    target, type, initializer = declaration.children.map { |reference| tree.resolve(reference) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("local")
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    initializer.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    initializer.value.should eq("1")
    nominal_body_statement_slice(declaration, tree).should eq("local : Int32 = 1")

    local_reads = nominal_body_named_nodes(tree, "local", AdamasV2::SyntaxNodeKind::Var)
    local_reads.size.should eq(2)
    later_read = local_reads.find { |node| node.span.start_byte >= declaration.span.end_byte }.not_nil!
    nominal_body_statement_slice(later_read, tree).should eq("local")
  end

  it "isolates method defaults and locals from nominal-body bindings" do
    source = <<-CR
      module IsolatedLocals
        outer = 1
        def scope(arg : Int32 = outer)
          local = arg
          local
        end
        after = local
      end
      CR
    result = nominal_body_statement_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nominal_body_named_nodes(tree, "outer", AdamasV2::SyntaxNodeKind::Call).should_not be_empty
    nominal_body_named_nodes(tree, "arg", AdamasV2::SyntaxNodeKind::Var).should_not be_empty
    nominal_body_named_nodes(tree, "local", AdamasV2::SyntaxNodeKind::Var).should_not be_empty
    nominal_body_named_nodes(tree, "local", AdamasV2::SyntaxNodeKind::Call).should_not be_empty
  end

  it "rejects fresh self-initialization but accepts a bound self-reassignment" do
    fresh = nominal_body_statement_parse("module FreshLocal\n  value = value\nend\n")
    fresh.status.should eq(AdamasV2::ParseStatus::Rejected)
    fresh.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    fresh.tree.should be_nil
    fresh.root.should be_nil

    bound = nominal_body_statement_parse("module BoundLocal\n  value = 1\n  value = value\nend\n")
    bound.status.should eq(AdamasV2::ParseStatus::Complete), bound.issue.try(&.message)
    nominal_body_named_nodes(bound.tree.not_nil!, "value", AdamasV2::SyntaxNodeKind::Var).size.should eq(3)
  end

  it "classifies property and getter spellings as locals after assignment without changing command forms" do
    source = <<-CR
      module NameCollision
        property declared : Int32
        getter counted : Int32
        declared
        counted
        property = 1
        property
        getter = 2
        getter
        getter()
        seed = 3
        property value = seed
        value
        property copy = 4
        copy
      end
      CR
    result = nominal_body_statement_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nominal_body_named_nodes(tree, "property", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
    nominal_body_named_nodes(tree, "getter", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
    property_command = nominal_body_named_nodes(tree, "property", AdamasV2::SyntaxNodeKind::Call).first.not_nil!
    property_command.call_form.should eq(AdamasV2::CallForm::NominalProperty)
    getter_call = nominal_body_named_nodes(tree, "getter", AdamasV2::SyntaxNodeKind::Call).first.not_nil!
    getter_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    explicit_getter = tree.nodes.find do |node|
      node.kind.call? && node.name == "getter" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    nominal_body_statement_slice(explicit_getter, tree).should eq("getter()")
    nominal_body_named_nodes(tree, "seed", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
    nominal_body_named_nodes(tree, "value", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
    nominal_body_named_nodes(tree, "copy", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
    nominal_body_named_nodes(tree, "declared", AdamasV2::SyntaxNodeKind::Call).size.should eq(1)
    nominal_body_named_nodes(tree, "counted", AdamasV2::SyntaxNodeKind::Call).size.should eq(1)
  end

  it "uses bound property and getter spellings throughout ordinary expressions" do
    source = <<-CR
      module BoundCommandNames
        property = 1
        property + 2
        getter = 3
        identity(getter)
        getter + 4
      end
      CR
    result = nominal_body_statement_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nominal_body_named_nodes(tree, "property", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
    nominal_body_named_nodes(tree, "getter", AdamasV2::SyntaxNodeKind::Var).size.should eq(3)
    identity = nominal_body_named_nodes(tree, "identity", AdamasV2::SyntaxNodeKind::Call).first.not_nil!
    identity.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
  end

  it "keeps a bound local visible in an untyped property reassignment initializer" do
    result = nominal_body_statement_parse(<<-CR)
      module PropertyReassignment
        value = 1
        property value = value
        value
      end
      CR

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    nominal_body_named_nodes(result.tree.not_nil!, "value", AdamasV2::SyntaxNodeKind::Var).size.should eq(4)
  end

  it "rejects a fresh untyped property self-initializer before publishing a tree" do
    result = nominal_body_statement_parse(<<-CR)
      module FreshPropertyLocal
        property value = value
      end
      CR

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps suffix Property targets outside the typed parser boundary" do
    result = nominal_body_statement_parse(<<-CR)
      module SuffixPropertyName
        property answer? = true
      end
      CR

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits the same ordinary local statement surface in a struct body" do
    result = nominal_body_statement_parse(<<-CR)
      struct StructLocalStatements
        value = 1
        value
      end
      CR

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    nominal_body_named_nodes(result.tree.not_nil!, "value", AdamasV2::SyntaxNodeKind::Var).size.should eq(2)
  end

  it "uses the existing empty binding scope for class-variable plain assignment RHS only" do
    result = nominal_body_statement_parse(<<-CR)
      class ClassVariableScope
        value = 1
        @@cached = value
        @@next += value
      end
      CR

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    plain = tree.nodes.find do |node|
      if node.kind.assign? && node.children.size == 2
        target = tree.resolve(node.children[0])
        target.kind.class_variable? && target.name == "@@cached"
      else
        false
      end
    end.not_nil!
    plain_rhs = tree.resolve(plain.children[1])
    plain_rhs.kind.call?.should be_true
    plain_rhs.call_form.should eq(AdamasV2::CallForm::Implicit)
    plain_rhs.name.should eq("value")

    compound = tree.nodes.find do |node|
      if node.kind.op_assign? && node.children.size == 2
        target = tree.resolve(node.children[0])
        target.kind.class_variable? && target.name == "@@next"
      else
        false
      end
    end.not_nil!
    compound_rhs = tree.resolve(compound.children[1])
    compound_rhs.kind.var?.should be_true
    compound_rhs.name.should eq("value")
  end

  it "seeds nominal validation from locals introduced by a root control expression" do
    result = nominal_body_statement_parse(<<-CR)
      if true
        outer_value = 1
      else
        outer_value = 2
      end
      module RootControlBinding
        property inner_value = outer_value
      end
      CR

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    values = nominal_body_named_nodes(result.tree.not_nil!, "outer_value", AdamasV2::SyntaxNodeKind::Var)
    values.size.should eq(3)
  end

  it "rejects a forged implicit read of the local being initialized but preserves explicit calls" do
    source = "module InitializingCallMutation\n  value = value()\nend\n"
    result = nominal_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    parsed_tree = result.tree.not_nil!
    parsed_tree.nodes.any? do |node|
      node.kind.call? && node.name == "value" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.should be_true

    revised_source = source.sub("value()", "value  ")
    error = expect_raises(ArgumentError) do
      nominal_body_rebind_tree_revision(parsed_tree, revised_source, "nominal-initializer-call-flip") do |node, revision|
        if node.kind.call? && node.name == "value" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
          name_span = node.name_span.not_nil!
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Call,
            AdamasV2::SourceSpan.new(revision, name_span.start_byte, name_span.end_byte),
            node.name,
            nil,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            AdamasV2::SourceSpan.new(revision, name_span.start_byte, name_span.end_byte)
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.includes?("initializing").should be_true
  end

  it "rejects a source-valid mutation that flips a bound local read into an implicit call" do
    source = "module BoundMutation\n  value = 1\n  value\nend\n"
    result = nominal_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    read_start = source.rindex("value").not_nil!.to_i64

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "nominal-bound-read-flip") do |node|
        if node.kind.var? && node.name == "value" && node.span.start_byte == read_start
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Call,
            node.span,
            node.name,
            nil,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty
    error.message.not_nil!.includes?("bound local").should be_true
  end

  it "rejects a source-valid mutation that flips an unbound implicit call into a local read" do
    source = "module UnboundMutation\n  missing_name\nend\n"
    result = nominal_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "nominal-unbound-call-flip") do |node|
        if node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "missing_name"
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Var,
            node.span,
            node.name,
            nil,
            ([] of AdamasV2::NodeRef)
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty
    error.message.not_nil!.includes?("unbound local").should be_true
  end

  it "admits omitted and explicit-empty Proc formals as direct nominal members" do
    sources = [
      {"module-omitted", "module ModuleOmittedProc\n  -> { 1 }\nend\n", "ModuleDef", false, "-> { 1 }", ["ProcLiteralArrow", "ProcLiteralBody"]},
      {"module-empty", "module ModuleEmptyProc\n  ->() { 1 }\nend\n", "ModuleDef", false, "->() { 1 }", ["ProcLiteralArrow", "ProcLiteralBody"]},
      {"class-omitted", "class ClassOmittedProc\n  -> { 1 }\nend\n", "ClassDef", false, "-> { 1 }", ["ProcLiteralArrow", "ProcLiteralBody"]},
      {"class-empty", "class ClassEmptyProc\n  ->() { 1 }\nend\n", "ClassDef", false, "->() { 1 }", ["ProcLiteralArrow", "ProcLiteralBody"]},
      {"struct-omitted", "struct StructOmittedProc\n  -> { 1 }\nend\n", "ClassDef", true, "-> { 1 }", ["ProcLiteralArrow", "ProcLiteralBody"]},
      {"struct-empty", "struct StructEmptyProc\n  ->() { 1 }\nend\n", "ClassDef", true, "->() { 1 }", ["ProcLiteralArrow", "ProcLiteralBody"]},
      {"typed-control", "class TypedProcControl\n  ->(value : Int32) { value }\nend\n", "ClassDef", false, "->(value : Int32) { value }", ["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"]},
    ]

    sources.each do |entry|
      label, source, expected_owner_kind, expected_struct, expected_literal_text, expected_children = entry
      result = nominal_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.issue.should be_nil, label
      tree = result.tree.not_nil!
      owner = tree.nodes.find! { |node| node.kind.to_s == expected_owner_kind && node.is_struct == expected_struct }
      nominal_body = owner.children.map { |child| tree.resolve(child) }.find!(&.kind.nominal_body?)
      nominal_body.children.size.should eq(1), label

      literal = tree.resolve(nominal_body.children.first)
      literal.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteral), label
      literal_children = literal.children.map { |child| tree.resolve(child) }
      literal_children.map(&.kind.to_s).should eq(expected_children), label
      nominal_body_statement_slice(literal, tree).should eq(expected_literal_text), label

      arrow = literal_children.first
      arrow.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralArrow), label
      nominal_body_statement_slice(arrow, tree).should eq("->"), label
      body = literal_children.last
      body.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralBody), label
      if label == "typed-control"
        nominal_body_statement_slice(body, tree).should eq("{ value }")
      else
        nominal_body_statement_slice(body, tree).should eq("{ 1 }")
      end
      (literal.span.start_byte == arrow.span.start_byte).should be_true, label
      (literal.span.end_byte == body.span.end_byte).should be_true, label
      literal_children.select { |child| child.kind.to_s == "ProcLiteralParameter" }.size.should eq(label == "typed-control" ? 1 : 0), label
    end
  end

  it "keeps control and owner-sensitive statements Unsupported without a malformed-tree escape" do
    [
      "module Guarded\n  if true\n    1\n  end\nend\n",
      "module Guarded\n  while false\n  end\nend\n",
      "module Guarded\n  return 1\nend\n",
      "module Guarded\n  value += 1\nend\n",
      "module Guarded\n  value = 1\n  value += 1\nend\n",
      "module Guarded\n  invoke do\n    1\n  end\nend\n",
    ].each do |source|
      result = nominal_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil, source
      result.root.should be_nil, source
    end
  end

  it "refuses a bare discard read without publishing a tree" do
    result = nominal_body_statement_parse("module Guarded\n  _\nend\n")

    # Crystal parses such a read and refuses it only later.
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.message.should eq("'_' as a value is outside the parser slice")
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "preserves the nominal require pre-handler as Rejected" do
    result = nominal_body_statement_parse("module RequireGuard\n  require \"json\"\nend\n")

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    result.issue.not_nil!.message.not_nil!.should eq("require is not allowed in a nominal declaration body")
    result.tree.should be_nil
  end
end
