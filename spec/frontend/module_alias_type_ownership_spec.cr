require "../spec_helper"

module AdamasV2
  # Keep the production ownership validator private while allowing focused
  # tests to submit the actual revision, nodes, and parent index.
  def self.module_alias_type_ownership_validate_for_spec!(
    revision : SourceRevision,
    root : NodeRef,
    nodes : Array(SyntaxNode),
    parent_index : Array(Int32),
  ) : Nil
    TypeAliasOwnershipValidator.new(revision, root, nodes).validate_ownership!(parent_index)
  end
end

private def module_alias_owner_result(source : String, key : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("module-alias-type-owner-spec", "mem://module-alias-type-owner/#{key}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def module_alias_owner_clone(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  children : Array(AdamasV2::NodeRef) = node.children,
  is_struct : Bool = node.is_struct,
  is_abstract : Bool = node.is_abstract,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    is_struct,
    is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def module_alias_owner_parent_index(nodes : Array(AdamasV2::SyntaxNode)) : Array(Int32)
  parent_index = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |node, parent|
    node.children.each do |child|
      parent_index[child.index.to_i32] = parent.to_i32
    end
  end
  parent_index
end

private def module_alias_owner_validator_accepts?(
  revision : AdamasV2::SourceRevision,
  root : AdamasV2::NodeRef,
  nodes : Array(AdamasV2::SyntaxNode),
) : Bool
  AdamasV2.module_alias_type_ownership_validate_for_spec!(
    revision, root, nodes, module_alias_owner_parent_index(nodes)
  )
  true
rescue ArgumentError
  false
end

private def module_alias_owner_visibility_transplant(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  nodes = tree.nodes
  body = nodes.find(&.kind.nominal_body?).not_nil!
  declaration = nodes.find { |node| node.kind.to_s == "TypeAlias" }.not_nil!
  wrapper_ref = AdamasV2::NodeRef.new(tree.arena_id, nodes.size.to_i64)
  wrapper = AdamasV2::SyntaxNode.new(
    wrapper_ref,
    AdamasV2::SyntaxNodeKind::VisibilityModifier,
    declaration.span,
    nil,
    nil,
    [declaration.ref],
    visibility: AdamasV2::DeclarationVisibility::Private
  )
  transplanted = nodes.map do |node|
    node.ref == body.ref ? module_alias_owner_clone(node, children: [wrapper_ref]) : node
  end
  transplanted << wrapper
  transplanted
end

private def module_alias_owner_retype_tree(
  tree : AdamasV2::SyntaxTree,
  owner_kind : AdamasV2::SyntaxNodeKind,
  body_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::NominalBody,
  is_struct : Bool = false,
  source_prefix : String? = nil,
) : AdamasV2::SyntaxTree
  source = String.new(tree.revision.bytes)
  if prefix = source_prefix
    prefix.bytesize.should eq("module".bytesize)
    source.starts_with?("module ").should be_true
    source = prefix + source.byte_slice("module".bytesize, source.bytesize - "module".bytesize)
  end
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "module-alias-owner-forgery")
  owner = tree.nodes.find(&.kind.module_def?).not_nil!
  body = tree.resolve(owner.children.last)
  nodes = tree.nodes.map do |node|
    mapped_kind = if node.ref == owner.ref
                    owner_kind
                  elsif node.ref == body.ref
                    body_kind
                  else
                    node.kind
                  end
    mapped_struct = node.ref == owner.ref ? is_struct : node.is_struct
    mapped_ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    mapped_children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    remap_span = ->(span : AdamasV2::SourceSpan?) do
      span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
    end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end
    AdamasV2::SyntaxNode.new(
      mapped_ref,
      mapped_kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      mapped_children,
      node.call_form,
      remap_span.call(node.name_span),
      node.path_is_absolute,
      mapped_struct,
      node.is_abstract,
      node.visibility,
      remap_span.call(node.end_span),
      node.integer_literal,
      parameters,
      remap_span.call(node.header_span)
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def module_alias_owner_expect_denied(source : String, key : String) : Nil
  result = module_alias_owner_result(source, key)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), key
  result.tree.should be_nil, key
  result.issue.should_not be_nil, key
end

describe "ModuleDef TypeAlias ownership" do
  it "validates root and visibility slots independently from nominal body members" do
    {
      {"root", "alias Local = Target\n"},
      {"root_private", "private alias Local = Target\n"},
      {"root_expressions", "alias First = A\nalias Local = Target\n"},
      {"module_private", "module AliasOwner\n  private alias Local = Target\nend\n"},
      {"class", "class AliasOwner\n  alias Local = Target\nend\n"},
      {"struct_protected", "struct AliasOwner\n  protected alias Local = Target\nend\n"},
    }.each do |key, source|
      result = module_alias_owner_result(source, "owner_slot_#{key}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      module_alias_owner_validator_accepts?(tree.revision, tree.root, tree.nodes).should be_true, key
    end
  end

  it "keeps source-authenticated Path and flat-union donors under their direct ModuleDef owner" do
    {
      {"Path", "module AliasOwner\n  alias Local = LocalRequireTarget\nend\n"},
      {"UnionType", "module AliasOwner\n  alias Local = LocalRequireTarget | LocalRequirePathFailure\nend\n"},
    }.each_with_index do |row, index|
      result = module_alias_owner_result(row[1], "donor_#{row[0]}_#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      declarations = tree.nodes.select { |node| node.kind.to_s == "TypeAlias" }
      declarations.size.should eq(1)
      declaration = declarations.first
      rhs = tree.resolve(declaration.children.last)
      rhs.kind.to_s.should eq(row[0])
      body = tree.nodes.find(&.kind.nominal_body?).not_nil!
      body.children.should eq([declaration.ref])
      owner = tree.nodes.find(&.kind.module_def?).not_nil!
      owner.children.last.should eq(body.ref)
    end
  end

  it "authenticates abstract ClassDef aliases against both source-prefix words" do
    {
      {"abstract_class", "abstract class AliasOwner\n  alias Local = Target\nend\n", true},
      {"plain_class", "class AliasOwner\n  alias Local = Target\nend\n", false},
    }.each do |key, source, is_abstract|
      parsed = module_alias_owner_result(source, "abstract_owner_#{key}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      owner = tree.nodes.find(&.kind.class_def?).not_nil!
      owner.is_abstract.should eq(is_abstract), key
      module_alias_owner_validator_accepts?(tree.revision, tree.root, tree.nodes).should be_true, key

      forged_nodes = tree.nodes.map do |node|
        if node.ref == owner.ref
          module_alias_owner_clone(node, is_abstract: !is_abstract)
        else
          node
        end
      end
      module_alias_owner_validator_accepts?(tree.revision, tree.root, forged_nodes).should be_false, key
    end
  end

  it "accepts source-matching direct ClassDef and Struct owners for both Path and union aliases" do
    {
      {"Path", "module AliasOwner\n  alias Local = LocalRequireTarget\nend\n"},
      {"UnionType", "module AliasOwner\n  alias Local = LocalRequireTarget | LocalRequirePathFailure\nend\n"},
    }.each_with_index do |row, index|
      parsed = module_alias_owner_result(row[1], "class_owner_donor_#{row[0]}_#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      tree.nodes.any? { |node| node.kind.to_s == "TypeAlias" && tree.resolve(node.children.last).kind.to_s == row[0] }.should be_true

      class_tree = module_alias_owner_retype_tree(
        tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        is_struct: false,
        source_prefix: "class "
      )
      module_alias_owner_validator_accepts?(class_tree.revision, class_tree.root, class_tree.nodes).should be_true
      struct_tree = module_alias_owner_retype_tree(
        tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        is_struct: true,
        source_prefix: "struct"
      )
      module_alias_owner_validator_accepts?(struct_tree.revision, struct_tree.root, struct_tree.nodes).should be_true
    end
  end

  it "refuses TypeAlias donor trees retyped beneath EnumBody, method, control, or visibility owners" do
    {
      {"Path", "module AliasOwner\n  alias Local = LocalRequireTarget\nend\n"},
      {"UnionType", "module AliasOwner\n  alias Local = LocalRequireTarget | LocalRequirePathFailure\nend\n"},
    }.each_with_index do |row, index|
      parsed = module_alias_owner_result(row[1], "non_nominal_owner_donor_#{row[0]}_#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!

      forbidden_owners = [
        {AdamasV2::SyntaxNodeKind::EnumDef, AdamasV2::SyntaxNodeKind::EnumBody, "enum  "},
        {AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::NominalBody, nil},
        {AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::NominalBody, nil},
        {AdamasV2::SyntaxNodeKind::VisibilityModifier, AdamasV2::SyntaxNodeKind::NominalBody, nil},
      ]
      forbidden_owners.each_with_index do |owner_row, owner_index|
        expect_raises(ArgumentError) do
          module_alias_owner_retype_tree(
            tree,
            owner_row[0],
            owner_row[1],
            source_prefix: owner_row[2]
          )
        end
      end
    end
  end

  it "enforces every TypeAlias owner law directly for both Path and union RHS nodes" do
    {
      {"Path", "module AliasOwner\n  alias Local = LocalRequireTarget\nend\n"},
      {"UnionType", "module AliasOwner\n  alias Local = LocalRequireTarget | LocalRequirePathFailure\nend\n"},
    }.each_with_index do |row, index|
      parsed = module_alias_owner_result(row[1], "direct_owner_validator_#{row[0]}_#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      module_alias_owner_validator_accepts?(tree.revision, tree.root, tree.nodes).should be_true

      forbidden_owner_kinds = [
        AdamasV2::SyntaxNodeKind::EnumDef,
        AdamasV2::SyntaxNodeKind::MethodDef,
        AdamasV2::SyntaxNodeKind::If,
        AdamasV2::SyntaxNodeKind::VisibilityModifier,
      ]
      forbidden_owner_kinds.each_with_index do |kind, owner_index|
        owner = tree.nodes.find(&.kind.module_def?).not_nil!
        nodes = tree.nodes.map { |node| node.ref == owner.ref ? module_alias_owner_clone(node, kind: kind) : node }
        module_alias_owner_validator_accepts?(tree.revision, tree.root, nodes).should be_false,
          "TypeAlias with #{row[0]} RHS was accepted beneath #{kind} (case #{owner_index})"
      end

      module_owner = tree.nodes.find(&.kind.module_def?).not_nil!
      struct_nodes = tree.nodes.map do |node|
        node.ref == module_owner.ref ? module_alias_owner_clone(node, kind: AdamasV2::SyntaxNodeKind::ClassDef, is_struct: true) : node
      end
      module_alias_owner_validator_accepts?(tree.revision, tree.root, struct_nodes).should be_false,
        "TypeAlias with #{row[0]} RHS was accepted beneath a Struct"

      module_alias_owner_validator_accepts?(tree.revision, tree.root, module_alias_owner_visibility_transplant(tree)).should be_false,
        "TypeAlias with #{row[0]} RHS was accepted as a visibility-wrapped member"

      body = tree.nodes.find(&.kind.nominal_body?).not_nil!
      nodes = tree.nodes.map do |node|
        node.ref == body.ref ? module_alias_owner_clone(node, kind: AdamasV2::SyntaxNodeKind::EnumBody) : node
      end
      module_alias_owner_validator_accepts?(tree.revision, tree.root, nodes).should be_false,
        "TypeAlias with #{row[0]} RHS was accepted in EnumBody"

      nodes = tree.nodes.map do |node|
        node.ref == body.ref ? module_alias_owner_clone(node, children: [] of AdamasV2::NodeRef) : node
      end
      module_alias_owner_validator_accepts?(tree.revision, tree.root, nodes).should be_false,
        "unparented TypeAlias with #{row[0]} RHS was accepted without a direct body slot"
    end
  end

  it "preserves the getter Path-union admission and admits a Default result Union" do
    getter_source = "struct AliasGetterControl\n  getter value : Int32 | String\nend\n"
    getter_result = module_alias_owner_result(getter_source, "getter_control")
    getter_result.status.should eq(AdamasV2::ParseStatus::Complete), getter_result.issue.try(&.message)
    getter_tree = getter_result.tree.not_nil!
    getter_tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_true
    getter_tree.nodes.any? { |node| node.kind.to_s == "TypeAlias" }.should be_false

    default_source = "def alias_default_control() : Int32 | String\n  1\nend\n"
    default_result = module_alias_owner_result(default_source, "default_control")
    default_result.status.should eq(AdamasV2::ParseStatus::Complete), default_result.issue.try(&.message)
    default_tree = default_result.tree.not_nil!
    function = default_tree.nodes.find do |node|
      node.kind.to_s == "FunctionDef" && node.name == "alias_default_control"
    end.not_nil!
    signature = function.children.map { |ref| default_tree.resolve(ref) }
      .find { |node| node.kind.to_s == "FunctionSignature" }.not_nil!
    union = default_tree.nodes.find { |node| node.kind.to_s == "UnionType" }.not_nil!
    signature.children.includes?(union.ref).should be_true
    String.new(default_result.revision.bytes[union.span.start_byte.to_i...union.span.end_byte.to_i])
      .should eq("Int32 | String")
    union.children.map do |ref|
      arm = default_tree.resolve(ref)
      {arm.kind.to_s, String.new(default_result.revision.bytes[arm.span.start_byte.to_i...arm.span.end_byte.to_i])}
    end.should eq([{"Path", "Int32"}, {"Path", "String"}])
  end

  it "keeps parser aliases tree-free outside the measured root and nominal owners" do
    {
      {"enum", "enum AliasOwner : UInt8\n  alias Local = Path\nend\n"},
      {"method", "module AliasOwner\n  def run\n    alias Local = Path\n  end\nend\n"},
      {"control", "module AliasOwner\n  if true\n    alias Local = Path\n  end\nend\n"},
    }.each_with_index do |row, index|
      module_alias_owner_expect_denied(row[1], "parser_owner_denial_#{row[0]}_#{index}")
    end
  end
end
