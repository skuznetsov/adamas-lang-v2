require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def character_owner_parse(source : String, label : String)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("character-owner-#{label}", "mem://character-owner/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def character_owner_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  span.validate_for!(revision)
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def character_owner_clone(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  name : String?,
  value : String?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    name,
    value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def character_owner_clone_with_children(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def character_owner_replace(tree : AdamasV2::SyntaxTree, replacement : AdamasV2::SyntaxNode) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def character_owner_default_tree
  source = <<-CRYSTAL
    class CharacterDefaultProbe
      def echo(value : Char = '!') : Char
        value
      end
    end
    CRYSTAL
  revision, result = character_owner_parse(source, "default")
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  parameter = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "value" }.not_nil!
  parameter.children.size.should eq(2)
  restriction = tree.resolve(parameter.children.first)
  restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  character_owner_text(revision, restriction.span).should eq("Char")
  default = tree.resolve(parameter.children.last)
  default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  default.children.size.should eq(1)
  value = tree.resolve(default.children.first)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
  value.name.should be_nil
  value.value.should eq("!")
  character_owner_text(revision, parameter.span).should eq("value : Char = '!'")
  character_owner_text(revision, default.span).should eq("= '!'")
  character_owner_text(revision, value.span).should eq("'!'")
  value.span.end_byte.should eq(value.span.start_byte + 3)
  {revision, tree, parameter, restriction, default, value}
end

describe "source-owned Char literal placement in method defaults" do
  it "admits a receiver-free Char default with exact source spans and raw scalar payload" do
    _revision, tree, _parameter, _restriction, _default, _value = character_owner_default_tree
    rebased = SyntaxTreeMutationHelpers.rebase_reachable(tree, "character-default-identity") { |node| node }
    rebased.nodes.size.should eq(tree.nodes.size)
    rebased.nodes.map(&.kind).should eq(tree.nodes.map(&.kind))
    rebased.nodes.map(&.span).should eq(tree.nodes.map(&.span))
    rebased.nodes.map { |node| node.children.map { |child| child.index } }.should eq(
      tree.nodes.map { |node| node.children.map { |child| child.index } }
    )
    metadata = ->(nodes : Array(AdamasV2::SyntaxNode)) do
      nodes.map do |node|
        {
          node.kind,
          node.span,
          node.name,
          node.value,
          node.call_form,
          node.name_span,
          node.path_is_absolute,
          node.is_struct,
          node.is_abstract,
          node.visibility,
          node.end_span,
          node.integer_literal,
          node.block_parameters.map { |parameter| {parameter.name, parameter.name_span} },
          node.header_span,
        }
      end
    end
    metadata.call(rebased.nodes).should eq(metadata.call(tree.nodes))
  end

  it "does not treat default initializer compatibility as parser typechecking" do
    source = <<-CRYSTAL
      class CharacterDefaultSyntaxOnlyProbe
        def echo(value : Int32 = '!') : Int32
          value
        end
      end
      CRYSTAL
    _revision, result = character_owner_parse(source, "int32-annotation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "value" }.not_nil!
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    default = tree.resolve(parameter.children.last)
    char = tree.resolve(default.children.first)
    char.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
    character_owner_text(result.revision, char.span).should eq("'!'")
  end

  it "rejects a Char leaf with forged name metadata or kind" do
    _revision, tree, _parameter, restriction, _default, value = character_owner_default_tree

    named = character_owner_clone(value, value.kind, "forged", value.value)
    expect_raises(ArgumentError) { character_owner_replace(tree, named) }

    type_slot_leaf = character_owner_clone(
      restriction,
      AdamasV2::SyntaxNodeKind::CharLiteral,
      nil,
      "!"
    )
    expect_raises(ArgumentError) { character_owner_replace(tree, type_slot_leaf) }
  end

  it "rejects a source-authenticated Char leaf in a MethodParameter restriction slot" do
    _revision, tree, parameter, _restriction, _default, value = character_owner_default_tree
    forged_parameter = character_owner_clone_with_children(parameter, [value.ref])

    expect_raises(
      ArgumentError,
      "method parameters require an exact name, restriction, optional source-owned default, and source layout"
    ) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "character-restriction-slot-mutant") do |node|
        node.ref == parameter.ref ? forged_parameter : node
      end
    end
  end

  it "rejects a typed value parameter reissued as an instance-variable parameter" do
    _revision, tree, parameter, _restriction, _default, _value = character_owner_default_tree
    forged_owner = character_owner_clone(
      parameter,
      AdamasV2::SyntaxNodeKind::InstanceVariableParameter,
      parameter.name,
      parameter.value
    )
    expect_raises(ArgumentError) { character_owner_replace(tree, forged_owner) }
  end

  it "projects a receiver Char default with source-owned literal spans" do
    source = <<-CRYSTAL
      class ReceiverCharacterDefaultProbe
        def self.echo(value : Char = '!') : Char
          value
        end
      end
      CRYSTAL
    revision, result = character_owner_parse(source, "receiver-default")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "echo" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    value = tree.resolve(default.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
    character_owner_text(revision, default.span).should eq("= '!'")
    character_owner_text(revision, value.span).should eq("'!'")
  end

  it "owns a Char argument of a command like a String argument" do
    char_source = <<-CRYSTAL
      class CharacterCommandProbe
        def run
          emit '!'
        end
      end
      CRYSTAL
    revision, result = character_owner_parse(char_source, "command-char")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    char_call = tree.nodes.find! { |node| node.kind.call? && node.name == "emit" }
    char_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    argument = tree.resolve(char_call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::CharLiteral)
    character_owner_text(revision, argument.span).should eq("'!'")

    string_source = <<-CRYSTAL
      class CharacterCommandProbe
        def run
          emit "ok"
        end
      end
      CRYSTAL
    _string_revision, string_result = character_owner_parse(string_source, "command-string")
    string_result.status.should eq(AdamasV2::ParseStatus::Complete), string_result.issue.try(&.message)
    string_tree = string_result.tree.not_nil!
    call = string_tree.nodes.find { |node| node.kind.call? && node.name == "emit" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    call.children.size.should eq(1)
    argument = string_tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    argument.value.should eq("ok")
  end
end
