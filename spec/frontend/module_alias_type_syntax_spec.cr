require "../spec_helper"

module AdamasV2
  # Keep the production source-layout guard private while exercising its
  # TypeAlias decision against caller-supplied source and syntax nodes.
  def self.module_alias_type_syntax_layout_valid_for_spec?(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
  ) : Bool
    SyntaxSourceLayout.new(revision).valid_type_alias_layout?(node, children)
  end
end

private def module_alias_syntax_result(source : String, key : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("module-alias-type-syntax-spec", "mem://module-alias-type-syntax/#{key}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def module_alias_syntax_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def module_alias_syntax_assert_span(
  tree : AdamasV2::SyntaxTree,
  source : String,
  node : AdamasV2::SyntaxNode,
  expected : String,
  label : String,
) : Nil
  node.span.validate_for!(tree.revision)
  module_alias_syntax_text(tree, node).should eq(expected), label
  node.span.end_byte.should eq(node.span.start_byte + expected.bytesize.to_i64), label
  source.index(expected).should_not be_nil, label
  node.span.start_byte.should eq(source.index(expected).not_nil!.to_i64), label
end

private def module_alias_syntax_assert_path(
  tree : AdamasV2::SyntaxTree,
  source : String,
  ref : AdamasV2::NodeRef,
  spelling : String,
  label : String,
) : AdamasV2::SyntaxNode
  path = tree.resolve(ref)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
  path.path_is_absolute.should be_false, label
  path.children.map { |segment| tree.resolve(segment).name.not_nil! }.should eq([spelling]), label
  module_alias_syntax_assert_span(tree, source, path, spelling, label)
  path
end

private def module_alias_syntax_assert_complete_alias(
  source : String,
  key : String,
  expected_name : String,
  expected_rhs_kind : String,
  expected_rhs_text : String,
  expected_arms : Array(String) = [] of String,
) : AdamasV2::SyntaxTree
  result = module_alias_syntax_result(source, key)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!
  module_aliases = tree.nodes.select { |node| node.kind.to_s == "TypeAlias" }
  module_aliases.size.should eq(1)
  declaration = module_aliases.first
  declaration.children.size.should eq(2)
  declaration_text = "alias #{expected_name} = #{expected_rhs_text}"
  module_alias_syntax_assert_span(tree, source, declaration, declaration_text, key)

  name = module_alias_syntax_assert_path(tree, source, declaration.children.first, expected_name, key)
  name.children.size.should eq(1), key
  rhs = tree.resolve(declaration.children.last)
  rhs.kind.to_s.should eq(expected_rhs_kind), key
  module_alias_syntax_assert_span(tree, source, rhs, expected_rhs_text, key)

  if expected_rhs_kind == "Path"
    expected_arms.should be_empty, key
    module_alias_syntax_assert_path(tree, source, rhs.ref, expected_rhs_text, key)
  elsif expected_rhs_kind == "SelfType"
    expected_arms.should be_empty, key
    rhs.children.should be_empty, key
    rhs.value.should eq("self"), key
  else
    expected_rhs_kind.should eq("UnionType"), key
    rhs.children.size.should eq(expected_arms.size), key
    rhs.children.map { |arm| tree.resolve(arm).kind.to_s }.should eq(Array(String).new(expected_arms.size, "Path")), key
    expected_arms.each_with_index do |arm, index|
      module_alias_syntax_assert_path(tree, source, rhs.children[index], arm, key)
    end
  end

  owner = tree.resolve(tree.root)
  owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef), key
  owner.children.last?.should_not be_nil, key
  body = tree.resolve(owner.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), key
  body.children.should eq([declaration.ref]), key
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |node, parent|
    node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
  end
  alias_parent_index = parents[declaration.ref.index.to_i32]
  alias_parent_index.should eq(body.ref.index.to_i32), key
  tree.nodes[parents[body.ref.index.to_i32]].kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef), key
  tree
end

private def module_alias_syntax_expect_denied(source : String, key : String) : Nil
  result = module_alias_syntax_result(source, key)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), key
  result.tree.should be_nil, key
  result.issue.should_not be_nil, key
end

describe "direct ModuleDef type-alias syntax" do
  it "admits a single-Path alias as the sole direct NominalBody member" do
    source = "module AdamasV2\n  alias LocalRequirePath = LocalRequireTarget\nend\n"
    module_alias_syntax_assert_complete_alias(
      source,
      "single_path",
      "LocalRequirePath",
      "Path",
      "LocalRequireTarget"
    )
  end

  it "admits the production-shaped flat Path union with exact owner, arm order, and spans" do
    source = "module AdamasV2\n  alias LocalRequirePathResult = LocalRequireTarget | LocalRequirePathFailure\nend\n"
    module_alias_syntax_assert_complete_alias(
      source,
      "production_path_union",
      "LocalRequirePathResult",
      "UnionType",
      "LocalRequireTarget | LocalRequirePathFailure",
      ["LocalRequireTarget", "LocalRequirePathFailure"]
    )
  end

  it "admits a source-owned SelfType as a common TypeAlias RHS" do
    source = "module AliasOwner\n  alias Local = self\nend\n"
    module_alias_syntax_assert_complete_alias(source, "self_type_rhs", "Local", "SelfType", "self")
  end

  it "keeps a TypeAlias direct and ordered between sibling class declarations" do
    source = "module AliasOwner\n  class Before\n  end\n  alias Result = A | B\n  class After\n  end\nend\n"
    result = module_alias_syntax_result(source, "alias_between_class_siblings")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!

    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    owner.children.last.should eq(body.ref)
    body.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::ClassDef,
      AdamasV2::SyntaxNodeKind::TypeAlias,
      AdamasV2::SyntaxNodeKind::ClassDef,
    ])

    before = tree.resolve(body.children[0])
    after = tree.resolve(body.children[2])
    before_name = tree.resolve(tree.resolve(before.children.first).children.first).name.not_nil!
    after_name = tree.resolve(tree.resolve(after.children.first).children.first).name.not_nil!
    before_name.should eq("Before")
    after_name.should eq("After")
    module_alias_syntax_assert_span(tree, source, before, "class Before\n  end", "before_class_sibling")
    module_alias_syntax_assert_span(tree, source, after, "class After\n  end", "after_class_sibling")

    declaration = tree.resolve(body.children[1])
    module_alias_syntax_assert_span(tree, source, declaration, "alias Result = A | B", "sibling_alias")
    declaration.children.size.should eq(2)
    name = tree.resolve(declaration.children[0])
    name.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    name.path_is_absolute.should be_false
    name.children.size.should eq(1)
    tree.resolve(name.children.first).name.not_nil!.should eq("Result")
    rhs = tree.resolve(declaration.children[1])
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    rhs.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    arm_a = tree.resolve(rhs.children[0])
    arm_b = tree.resolve(rhs.children[1])
    arm_a.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["A"])
    arm_b.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["B"])
    rhs_start = source.index("A | B").not_nil!.to_i64
    arm_a.span.start_byte.should eq(rhs_start)
    arm_a.span.end_byte.should eq(rhs_start + 1)
    arm_b.span.start_byte.should eq(rhs_start + 4)
    arm_b.span.end_byte.should eq(rhs_start + 5)
  end

  it "preserves absolute and qualified Path arms in source order" do
    source = "module AliasPaths\n  alias Result = ::Types::Left | Types::Nested::Right\nend\n"
    result = module_alias_syntax_result(source, "absolute_qualified_alias_union")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)

    declaration = tree.resolve(body.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeAlias)
    declaration.children.size.should eq(2)
    name = tree.resolve(declaration.children.first)
    name.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    name.path_is_absolute.should be_false
    name.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["Result"])
    rhs = tree.resolve(declaration.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    rhs.children.size.should eq(2)

    absolute = tree.resolve(rhs.children[0])
    absolute.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    absolute.path_is_absolute.should be_true
    absolute.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["Types", "Left"])
    qualified = tree.resolve(rhs.children[1])
    qualified.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    qualified.path_is_absolute.should be_false
    qualified.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["Types", "Nested", "Right"])

    rhs_start = source.index("::Types::Left | Types::Nested::Right").not_nil!.to_i64
    module_alias_syntax_assert_span(tree, source, declaration, "alias Result = ::Types::Left | Types::Nested::Right", "absolute_alias")
    module_alias_syntax_assert_span(tree, source, absolute, "::Types::Left", "absolute_path_arm")
    module_alias_syntax_assert_span(tree, source, qualified, "Types::Nested::Right", "qualified_path_arm")
    absolute.span.start_byte.should eq(rhs_start)
    absolute.span.end_byte.should eq(rhs_start + "::Types::Left".bytesize)
    qualified.span.start_byte.should eq(rhs_start + "::Types::Left | ".bytesize)
    qualified.span.end_byte.should eq(rhs_start + "::Types::Left | Types::Nested::Right".bytesize)

    absolute_segments = absolute.children.map { |ref| tree.resolve(ref) }
    absolute_segments.map { |segment| segment.name.not_nil! }.should eq(["Types", "Left"])
    absolute_segments[0].span.start_byte.should eq(rhs_start + 2)
    absolute_segments[0].span.end_byte.should eq(rhs_start + 7)
    absolute_segments[1].span.start_byte.should eq(rhs_start + 9)
    absolute_segments[1].span.end_byte.should eq(rhs_start + 13)
    qualified_start = rhs_start + "::Types::Left | ".bytesize
    qualified_segments = qualified.children.map { |ref| tree.resolve(ref) }
    qualified_segments.map { |segment| segment.name.not_nil! }.should eq(["Types", "Nested", "Right"])
    qualified_segments[0].span.start_byte.should eq(qualified_start)
    qualified_segments[0].span.end_byte.should eq(qualified_start + 5)
    qualified_segments[1].span.start_byte.should eq(qualified_start + 7)
    qualified_segments[1].span.end_byte.should eq(qualified_start + 13)
    qualified_segments[2].span.start_byte.should eq(qualified_start + 15)
    qualified_segments[2].span.end_byte.should eq(qualified_start + 20)
  end

  it "authenticates aliases under abstract ClassDef owners from the full source prefix" do
    {
      {"abstract_direct", "abstract class AliasOwner\n  alias Local = Path\nend\n", false},
      {"abstract_private", "abstract class AliasOwner\n  private alias Local = Path\nend\n", true},
    }.each do |key, source, visible|
      result = module_alias_syntax_result(source, key)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef), key
      owner.is_abstract.should be_true, key
      body = tree.resolve(owner.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), key
      declaration = tree.resolve(body.children.first)
      if visible
        declaration.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier), key
        declaration.visibility.should eq(AdamasV2::DeclarationVisibility::Private), key
        declaration = tree.resolve(declaration.children.first)
      end
      declaration.kind.to_s.should eq("TypeAlias"), key
      module_alias_syntax_assert_span(tree, source, owner, source.lines.first + "\n  alias Local = Path\nend", key) unless visible
    end
  end

  it "admits one shared alias declaration under root, module, class, and struct owners" do
    cases = [
      {"root", "alias RootType = RootTarget\n", false},
      {"root_private", "private alias RootType = RootTarget\n", true},
      {"module", "module AliasOwner\n  alias Local = Path\nend\n", false},
      {"module_protected", "module AliasOwner\n  protected alias Local = Path\nend\n", true},
      {"class", "class AliasOwner\n  alias Local = Path\nend\n", false},
      {"class_private", "class AliasOwner\n  private alias Local = Path\nend\n", true},
      {"struct", "struct AliasOwner\n  alias Local = Path\nend\n", false},
      {"struct_protected", "struct AliasOwner\n  protected alias Local = Path\nend\n", true},
    ]

    cases.each do |key, source, wrapped|
      result = module_alias_syntax_result(source, "shared_owner_#{key}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      declaration = tree.nodes.find { |node| node.kind.to_s == "TypeAlias" }.not_nil!
      declaration.children.size.should eq(2), key
      module_alias_syntax_assert_path(tree, source, declaration.children.first, key.starts_with?("root") ? "RootType" : "Local", key)
      module_alias_syntax_assert_span(tree, source, declaration, key.starts_with?("root") ? "alias RootType = RootTarget" : "alias Local = Path", key)
      rhs = tree.resolve(declaration.children.last)
      rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Path), key

      member = if wrapped
                 wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
                 wrapper.children.should eq([declaration.ref]), key
                 wrapper.span.end_byte.should eq(declaration.span.end_byte), key
                 module_alias_syntax_assert_span(
                   tree,
                   source,
                   wrapper,
                   "#{key.includes?("protected") ? "protected" : "private"} #{String.new(source.to_slice[declaration.span.start_byte.to_i...declaration.span.end_byte.to_i])}",
                   key
                 )
                 wrapper
               else
                 declaration
               end

      if key.starts_with?("root")
        tree.root.should eq(member.ref), key
      else
        owner = tree.resolve(tree.root)
        expected_owner = key.starts_with?("module") ? AdamasV2::SyntaxNodeKind::ModuleDef : AdamasV2::SyntaxNodeKind::ClassDef
        owner.kind.should eq(expected_owner), key
        owner.is_struct.should eq(key.starts_with?("struct")), key
        body = tree.resolve(owner.children.last)
        body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), key
        body.children.should eq([member.ref]), key
      end
    end
  end

  it "authenticates aliases as direct children of the root Expressions list" do
    source = "alias First = A\nalias Second = B\n"
    result = module_alias_syntax_result(source, "root_expressions_aliases")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    aliases = root.children.map { |ref| tree.resolve(ref) }
    aliases.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::TypeAlias, AdamasV2::SyntaxNodeKind::TypeAlias])
    aliases.map { |node| tree.resolve(node.children.first).children.map { |ref| tree.resolve(ref).name.not_nil! }.first }
      .should eq(["First", "Second"])
    module_alias_syntax_assert_span(tree, source, aliases[0], "alias First = A", "first_root_alias")
    module_alias_syntax_assert_span(tree, source, aliases[1], "alias Second = B", "second_root_alias")
  end

  it "does not admit aliases outside measured root and nominal declaration slots" do
    cases = [
      {"enum", "enum AliasOwner : UInt8\n  alias Local = %RHS%\nend\n"},
      {"enum_private", "enum AliasOwner : UInt8\n  private alias Local = %RHS%\nend\n"},
      {"enum_private", "enum AliasOwner : UInt8\n  private alias Local = %RHS%\nend\n"},
      {"method", "module AliasOwner\n  def run\n    alias Local = %RHS%\n  end\nend\n"},
      {"control", "module AliasOwner\n  if true\n    alias Local = %RHS%\n  end\nend\n"},
    ]
    rhs_forms = [{"path", "Path"}, {"flat_union", "Path | String"}]

    rhs_forms.each_with_index do |rhs, rhs_index|
      cases.each_with_index do |row, case_index|
        source = row[1].gsub("%RHS%", rhs[1])
        module_alias_syntax_expect_denied(source, "non_module_owner_#{row[0]}_#{rhs[0]}_#{rhs_index}_#{case_index}")
      end
    end
  end

  it "admits recursive types in existing direct ModuleAlias RHS slots" do
    cases = [
      {"generic", "Array(Path)", "GenericType", ["Path", "Path"] of String},
      {"nilable", "Path?", "NilableType", ["Path"] of String},
      {"grouped", "(Path | String)", "GroupedType", ["UnionType"] of String},
      {"nested_union_arm", "A | (B | C)", "UnionType", ["Path", "GroupedType"] of String},
    ]
    cases.each do |key, rhs_text, rhs_kind, child_kinds|
      source = "module AliasOwner\n  alias Local = #{rhs_text}\nend\n"
      result = module_alias_syntax_result(source, "recursive_rhs_#{key}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef), key
      body = tree.resolve(owner.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody), key
      body.children.size.should eq(1), key
      declaration = tree.resolve(body.children.first)
      declaration.kind.to_s.should eq("TypeAlias"), key
      declaration.children.size.should eq(2), key
      module_alias_syntax_assert_path(tree, source, declaration.children.first, "Local", key)
      rhs = tree.resolve(declaration.children.last)
      rhs.kind.to_s.should eq(rhs_kind), key
      module_alias_syntax_assert_span(tree, source, declaration, "alias Local = #{rhs_text}", key)
      module_alias_syntax_assert_span(tree, source, rhs, rhs_text, key)
      rhs.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(child_kinds), key
      if key == "generic"
        rhs.children.each do |ref|
          tree.resolve(ref).kind.should eq(AdamasV2::SyntaxNodeKind::Path), key
        end
      elsif key == "nilable"
        tree.resolve(rhs.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path), key
      elsif key == "grouped"
        nested = tree.resolve(rhs.children.first)
        nested.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"]), key
      else
        nested_group = tree.resolve(rhs.children.last)
        nested_union = tree.resolve(nested_group.children.first)
        nested_union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType), key
        nested_union.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"]), key
      end
    end
  end

  it "keeps alias names unqualified and rejects unsupported RHS forms" do
    cases = [
      {"qualified_name", "module AliasOwner\n  alias Nested::Local = Path\nend\n"},
      {"absolute_name", "module AliasOwner\n  alias ::Local = Path\nend\n"},
      {"double_pipe_rhs", "module AliasOwner\n  alias Local = Path || String\nend\n"},
      {"triple_pipe_rhs", "module AliasOwner\n  alias Local = Path ||| String\nend\n"},
    ]

    cases.each_with_index do |row, index|
      module_alias_syntax_expect_denied(row[1], "unsupported_alias_form_#{row[0]}_#{index}")
    end
  end

  it "refuses mutated equals delimiters and admits the measured proc-arrow RHS" do
    donor = "module AliasOwner\n  alias Local = Path\nend\n"
    {
      {"double_equals", "== "},
      {"fat_arrow", "=> "},
      {"match_operator", "=~"},
    }.each_with_index do |row, index|
      mutated = donor.sub("= ", row[1])
      mutated.should_not eq(donor), row[0]
      module_alias_syntax_expect_denied(mutated, "mutated_alias_delimiter_#{row[0]}_#{index}")
    end

    proc_rhs = donor.sub(" = Path", " = Int32 -> String")
    proc_rhs.should_not eq(donor)
    result = module_alias_syntax_result(proc_rhs, "measured_proc_arrow_rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    aliases = tree.nodes.select { |node| node.kind.type_alias? }
    aliases.size.should eq(1)
    declaration = aliases.first
    module_alias_syntax_assert_span(tree, proc_rhs, declaration, "alias Local = Int32 -> String", "proc_arrow_declaration")
    declaration.children.size.should eq(2)
    module_alias_syntax_assert_path(tree, proc_rhs, declaration.children.first, "Local", "proc_arrow_name")

    rhs = tree.resolve(declaration.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    module_alias_syntax_assert_span(tree, proc_rhs, rhs, "Int32 -> String", "proc_arrow_rhs")
    rhs.children.size.should eq(2)
    inputs = tree.resolve(rhs.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.size.should eq(1)
    module_alias_syntax_assert_path(tree, proc_rhs, inputs.children.first, "Int32", "proc_arrow_input")
    module_alias_syntax_assert_path(tree, proc_rhs, rhs.children.last, "String", "proc_arrow_output")
    rhs.header_span.should_not be_nil
    arrow_span = rhs.header_span.not_nil!
    arrow_start = proc_rhs.index("->").not_nil!.to_i64
    arrow_span.start_byte.should eq(arrow_start)
    arrow_span.end_byte.should eq(arrow_start + "->".bytesize.to_i64)
    String.new(tree.revision.bytes[arrow_span.start_byte.to_i...arrow_span.end_byte.to_i]).should eq("->")

    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.should eq([declaration.ref])
  end

  it "rejects same-width forged equals-to-match source geometry in the TypeAlias layout guard" do
    source = "module AliasOwner\n  alias Local = Path\nend\n"
    result = module_alias_syntax_result(source, "match_source_geometry_donor")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    declaration = tree.nodes.find { |node| node.kind.to_s == "TypeAlias" }.not_nil!
    children = declaration.children.map { |child| tree.resolve(child) }
    AdamasV2.module_alias_type_syntax_layout_valid_for_spec?(tree.revision, declaration, children)
      .should be_true

    # Transplant the original two-byte `= ` corridor into same-width `=~`;
    # every source offset remains stable, so refusal is specifically the
    # layout guard rejecting the operator role/trivia geometry.
    operator_offset = source.index("= ").not_nil!
    mutated_source = source.sub("= ", "=~")
    mutated_source.bytesize.should eq(source.bytesize)
    mutated_source.byte_slice(operator_offset, 2).should eq("=~")
    mutated_source.byte_slice(0, operator_offset).should eq(source.byte_slice(0, operator_offset))
    mutated_source.byte_slice(operator_offset + 2, source.bytesize - operator_offset - 2)
      .should eq(source.byte_slice(operator_offset + 2, source.bytesize - operator_offset - 2))
    revision = AdamasV2::SourceRevision.capture(tree.revision.unit, mutated_source.to_slice)
    AdamasV2.module_alias_type_syntax_layout_valid_for_spec?(revision, declaration, children)
      .should be_false
  end

  it "preserves getter unions and admits a recursive free-function result union" do
    getter_source = "struct AliasGetterControl\n  getter value : Int32 | String\nend\n"
    getter_result = module_alias_syntax_result(getter_source, "getter_union_control")
    getter_result.status.should eq(AdamasV2::ParseStatus::Complete), getter_result.issue.try(&.message)
    getter_tree = getter_result.tree.not_nil!
    getter_tree.nodes.any? { |node| node.kind.to_s == "UnionType" }.should be_true
    getter_tree.nodes.any? { |node| node.kind.to_s == "TypeAlias" }.should be_false

    function_source = "def alias_default_control() : Int32 | String\n  1\nend\n"
    function_result = module_alias_syntax_result(function_source, "free_function_result_union")
    function_result.status.should eq(AdamasV2::ParseStatus::Complete), function_result.issue.try(&.message)
    function_tree = function_result.tree.not_nil!
    function = function_tree.resolve(function_tree.root)
    function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    function.name.should eq("alias_default_control")
    signature = function_tree.resolve(function.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    result_type = function_tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    result_type.children.map { |ref| function_tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
    module_alias_syntax_assert_span(function_tree, function_source, result_type, "Int32 | String", "free_function_result")
  end
end
