require "../spec_helper"

private def union_type_syntax_result(case_id : String, source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("union-type-syntax-red", "mem://union-type-syntax/#{case_id}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def union_type_syntax_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def union_type_syntax_complete(result : AdamasV2::ParseResult) : AdamasV2::SyntaxTree?
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree
end

private def union_type_syntax_expect_node(
  tree : AdamasV2::SyntaxTree,
  kind : String,
  source_text : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.to_s == kind && union_type_syntax_text(tree, node) == source_text
  end.not_nil!
end

private def union_type_syntax_assert_span(
  tree : AdamasV2::SyntaxTree,
  source : String,
  node : AdamasV2::SyntaxNode,
  expected : String,
  expected_start_byte : Int64? = nil,
) : Nil
  node.span.validate_for!(tree.revision)
  union_type_syntax_text(tree, node).should eq(expected)
  node.span.end_byte.should eq(node.span.start_byte + expected.bytesize)
  source.index(expected).should_not be_nil
  node.span.start_byte.should eq(expected_start_byte || source.index(expected).not_nil!.to_i64)
end

private def union_type_syntax_assert_union(
  tree : AdamasV2::SyntaxTree,
  source : String,
  union_text : String,
  arm_texts : Array(String),
  arm_kinds : Array(String),
  arm_start_bytes : Array(Int64)? = nil,
) : AdamasV2::SyntaxNode
  union = union_type_syntax_expect_node(tree, "UnionType", union_text)
  union_type_syntax_assert_span(tree, source, union, union_text)
  union.children.size.should eq(arm_texts.size)
  arm_texts.size.should eq(arm_kinds.size)
  if starts = arm_start_bytes
    starts.size.should eq(arm_texts.size)
  end
  arm_texts.each_with_index do |arm_text, index|
    arm = tree.resolve(union.children[index])
    arm.kind.to_s.should eq(arm_kinds[index])
    start_byte = arm_start_bytes ? arm_start_bytes.not_nil![index] : nil
    union_type_syntax_assert_span(tree, source, arm, arm_text, start_byte)
  end
  union
end

private def union_type_syntax_assert_parameter_type(
  tree : AdamasV2::SyntaxTree,
  source : String,
  name : String,
  parameter_kind : String,
  type_text : String,
) : AdamasV2::SyntaxNode
  parameter = tree.nodes.find do |node|
    node.kind.to_s == parameter_kind && node.name == name
  end.not_nil!
  parameter.children.size.should eq(1)
  type = tree.resolve(parameter.children.first)
  union_type_syntax_assert_span(tree, source, type, type_text)
  type
end

private def union_type_syntax_expect_unsupported(case_id : String, source : String) : Nil
  result = union_type_syntax_result(case_id, source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
end

private def union_type_syntax_expect_rejected(
  case_id : String,
  source : String,
  expected_issue_start : Int64? = nil,
  expected_issue_end : Int64? = nil,
) : Nil
  result = union_type_syntax_result(case_id, source)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
  result.tree.should be_nil

  if start_byte = expected_issue_start
    issue = result.issue.not_nil!
    span = issue.range.as?(AdamasV2::SourceSpan).not_nil!
    span.validate_for!(result.revision)
    span.start_byte.should eq(start_byte)
    span.end_byte.should eq(expected_issue_end.not_nil!)
  end
end

describe "measured union and grouped type syntax" do
  it "admits a flat Path Union in a receiver-free nominal MethodSignature result" do
    source = "struct PinnedCrystalProfilePaths\n  def load(target : String) : PinnedCrystalSourceEnvironment | PinnedProfileRefusal\n    target\n  end\nend\n"
    result = union_type_syntax_result("nominal_method_result_path_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "load" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.method_signature?.should be_true
    result_type = tree.resolve(signature.children.last)
    result_type.kind.to_s.should eq("UnionType")
    result_type.ref.should eq(union_type_syntax_assert_union(
      tree,
      source,
      "PinnedCrystalSourceEnvironment | PinnedProfileRefusal",
      ["PinnedCrystalSourceEnvironment", "PinnedProfileRefusal"],
      ["Path", "Path"]
    ).ref)
    signature.children.last.should eq(result_type.ref)
    method.children.first.should eq(signature.ref)
    method.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["MethodSignature", "MethodBody"])
  end

  it "admits a zero-parameter class method result Union" do
    source = "class C\n  def f() : Int32 | String\n  end\nend\n"
    result = union_type_syntax_result("zero_parameter_nominal_result_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    union = tree.resolve(signature.children.last)
    union.ref.should eq(union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"]).ref)
    signature.children.last.should eq(union.ref)
    method.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["MethodSignature", "MethodBody"])
  end

  it "continues a root TypeAlias Union after the pipe while retaining ordered arm spans" do
    source = "alias UnionRoot = Path |\n  String\n"
    tree = union_type_syntax_complete(union_type_syntax_result("root_alias_pipe_newline", source)).not_nil!
    declaration = tree.nodes.find { |node| node.kind.to_s == "TypeAlias" }.not_nil!
    declaration.children.size.should eq(2)
    union_type_syntax_assert_union(
      tree,
      source,
      "Path |\n  String",
      ["Path", "String"],
      ["Path", "Path"]
    ).ref.should eq(tree.resolve(declaration.children.last).ref)
  end

  it "continues a private module TypeAlias across a comment and line break" do
    source = "module UnionOwner\n  private alias Local = Path | # continue\n    String\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("private_module_alias_pipe_comment", source)).not_nil!
    declaration = tree.nodes.find { |node| node.kind.to_s == "TypeAlias" }.not_nil!
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.children.should eq([declaration.ref])
    wrapper.visibility.to_s.downcase.should eq("private")
    union = tree.resolve(declaration.children.last)
    union_type_syntax_assert_union(
      tree,
      source,
      "Path | # continue\n    String",
      ["Path", "String"],
      ["Path", "Path"]
    ).ref.should eq(union.ref)
  end

  it "continues multiline unions in formal and result type slots" do
    formal_source = "def run(value : Path |\n\n  String)\n  value\nend\n"
    formal_tree = union_type_syntax_complete(union_type_syntax_result("formal_pipe_blank_lines", formal_source)).not_nil!
    formal = formal_tree.nodes.find { |node| node.kind.to_s == "MethodParameter" && node.name == "value" }.not_nil!
    formal_type = formal_tree.resolve(formal.children.first)
    union_type_syntax_assert_union(
      formal_tree,
      formal_source,
      "Path |\n\n  String",
      ["Path", "String"],
      ["Path", "Path"]
    ).ref.should eq(formal_type.ref)

    result_source = "def run(value : Path) : Path | # result continuation\n  String\n  value\nend\n"
    result_tree = union_type_syntax_complete(union_type_syntax_result("result_pipe_comment_line", result_source)).not_nil!
    function = result_tree.resolve(result_tree.root)
    signature = result_tree.resolve(function.children.first)
    result_type = result_tree.resolve(signature.children.last)
    union_type_syntax_assert_union(
      result_tree,
      result_source,
      "Path | # result continuation\n  String",
      ["Path", "String"],
      ["Path", "Path"],
      [
        result_source.index("Path | # result continuation\n  String").not_nil!.to_i64,
        result_source.index("String").not_nil!.to_i64,
      ]
    ).ref.should eq(result_type.ref)
  end

  it "rejects missing union arms and semicolons without publishing a partial tree" do
    union_type_syntax_expect_rejected(
      "alias_missing_union_rhs",
      "alias Broken = Path |\n",
      22_i64,
      22_i64
    )
    union_type_syntax_expect_rejected(
      "alias_next_declaration_is_not_a_union_arm",
      "alias Broken = Path |\nalias Next = String\n"
    )
    union_type_syntax_expect_rejected(
      "alias_semicolon_after_union_pipe",
      "alias UnionSemicolon = Path |; String\n",
      29_i64,
      30_i64
    )
  end

  it "does not move a union pipe across a line break before the separator" do
    union_type_syntax_expect_unsupported(
      "alias_newline_before_pipe",
      "alias UnionBefore = Path\n  | String\n"
    )
  end

  it "admits direct private and protected result Union wrappers already owned by the nominal corridor" do
    {
      {"private", "class C\n  private def f() : Int32 | String\n  end\nend\n"},
      {"protected", "class C\n  protected def f() : Int32 | String\n  end\nend\n"},
    }.each do |visibility, source|
      result = union_type_syntax_result("#{visibility}_nominal_result_union", source)
      tree = union_type_syntax_complete(result)
      next unless tree

      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
      wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? }.not_nil!
      wrapper.children.should eq([method.ref])
      wrapper.visibility.to_s.downcase.should eq(visibility)
      signature = tree.resolve(method.children.first)
      union = tree.resolve(signature.children.last)
      union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"]).ref.should eq(union.ref)
    end
  end

  it "admits recursive Generic results under existing private and protected wrappers" do
    {
      {"private", "class C\n  private def f() : Array(Int32)\n  end\nend\n"},
      {"protected", "class C\n  protected def f() : Array(Int32)\n  end\nend\n"},
    }.each do |visibility, source|
      tree = union_type_syntax_complete(union_type_syntax_result("#{visibility}_generic_result", source)).not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
      wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
      wrapper.children.should eq([method.ref])
      wrapper.visibility.to_s.downcase.should eq(visibility)
      signature = tree.resolve(method.children.first)
      generic = tree.resolve(signature.children.last)
      generic.kind.to_s.should eq("GenericType")
      generic.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
      union_type_syntax_assert_span(tree, source, generic, "Array(Int32)")
    end
  end

  it "keeps the earlier direct nominal getter union as ordered Path arms" do
    source = "struct IntegerLiteralPayload\n  getter value : Int64 | UInt64\nend\n"
    result = union_type_syntax_result("prior_nominal_getter_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree

    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    declaration = tree.resolve(getter.children.first)
    declaration.kind.to_s.should eq("TypeDeclaration")
    declaration.children.size.should eq(2)
    type = tree.resolve(declaration.children.last)
    union_type_syntax_assert_span(tree, source, type, "Int64 | UInt64")
    type.kind.to_s.should eq("UnionType")
    type.children.map { |child| tree.resolve(child).kind.to_s }.should eq(["Path", "Path"])
    ["Int64", "UInt64"].each_with_index do |arm_text, index|
      union_type_syntax_assert_span(tree, source, tree.resolve(type.children[index]), arm_text)
    end
  end

  it "preserves Path arms and exact spans for a direct typed getter" do
    source = "struct C\n  getter value : Path | String\nend\n"
    result = union_type_syntax_result("nominal_typed_getter_path_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    declaration = tree.resolve(getter.children.first)
    type = tree.resolve(declaration.children.last)

    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    union_type_syntax_assert_union(tree, source, "Path | String", ["Path", "String"], ["Path", "Path"])
    type.ref.should eq(union_type_syntax_expect_node(tree, "UnionType", "Path | String").ref)
  end

  it "keeps three union arms ordered in an explicit-result function parameter" do
    source = "def f(value : Int32 | Bool | String) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_three_arm_union_parameter", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    type = union_type_syntax_assert_parameter_type(tree, source, "value", "Parameter", "Int32 | Bool | String")
    type.kind.to_s.should eq("UnionType")
    type.children.size.should eq(3)
    ["Int32", "Bool", "String"].each_with_index do |arm_text, index|
      arm = tree.resolve(type.children[index])
      arm.kind.to_s.should eq("Path")
      union_type_syntax_assert_span(tree, source, arm, arm_text)
    end
  end

  it "keeps a Path arm beside a nilable Path arm" do
    source = "def f(path : Path | String?) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_path_nilable_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    type = union_type_syntax_assert_parameter_type(tree, source, "path", "Parameter", "Path | String?")
    type.kind.to_s.should eq("UnionType")
    type.children.size.should eq(2)
    path = tree.resolve(type.children[0])
    nullable = tree.resolve(type.children[1])
    path.kind.to_s.should eq("Path")
    union_type_syntax_assert_span(tree, source, path, "Path")
    nullable.kind.to_s.should eq("NilableType")
    union_type_syntax_assert_span(tree, source, nullable, "String?")
    nullable.children.size.should eq(1)
    string = tree.resolve(nullable.children.first)
    string.kind.to_s.should eq("Path")
    union_type_syntax_assert_span(tree, source, string, "String")
  end

  it "preserves each nested grouping around a union" do
    source = "def f(value : ((Int32 | String))) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_nested_union_groups", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    outer = union_type_syntax_assert_parameter_type(tree, source, "value", "Parameter", "((Int32 | String))")
    outer.kind.to_s.should eq("GroupedType")
    outer.children.size.should eq(1)
    inner = tree.resolve(outer.children.first)
    inner.kind.to_s.should eq("GroupedType")
    union_type_syntax_assert_span(tree, source, inner, "(Int32 | String)")
    inner.children.size.should eq(1)
    union = tree.resolve(inner.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
    union.ref.should eq(union_type_syntax_expect_node(tree, "UnionType", "Int32 | String").ref)
  end

  it "preserves nilable and grouping precedence at each level" do
    source = "def f(value : ((Int32 | String)?)?) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_grouped_nilable_groups", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    outer_nilable = union_type_syntax_assert_parameter_type(tree, source, "value", "Parameter", "((Int32 | String)?)?")
    outer_nilable.kind.to_s.should eq("NilableType")
    outer_nilable.children.size.should eq(1)
    outer_group = tree.resolve(outer_nilable.children.first)
    outer_group.kind.to_s.should eq("GroupedType")
    union_type_syntax_assert_span(tree, source, outer_group, "((Int32 | String)?)")
    inner_nilable = tree.resolve(outer_group.children.first)
    inner_nilable.kind.to_s.should eq("NilableType")
    union_type_syntax_assert_span(tree, source, inner_nilable, "(Int32 | String)?")
    inner_group = tree.resolve(inner_nilable.children.first)
    inner_group.kind.to_s.should eq("GroupedType")
    union_type_syntax_assert_span(tree, source, inner_group, "(Int32 | String)")
    union = tree.resolve(inner_group.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
  end

  it "keeps grouping around a nullable singleton" do
    source = "def f(value : (Int32?)) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_grouped_nilable_singleton", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    group = union_type_syntax_assert_parameter_type(tree, source, "value", "Parameter", "(Int32?)")
    group.kind.to_s.should eq("GroupedType")
    group.children.size.should eq(1)
    nullable = tree.resolve(group.children.first)
    nullable.kind.to_s.should eq("NilableType")
    union_type_syntax_assert_span(tree, source, nullable, "Int32?")
    path = tree.resolve(nullable.children.first)
    path.kind.to_s.should eq("Path")
    union_type_syntax_assert_span(tree, source, path, "Int32")
  end

  it "allows an ordered union recursively inside an existing nominal Generic root" do
    source = "class C\n  def f(values : Array(Int32 | String))\n  end\nend\n"
    result = union_type_syntax_result("nominal_generic_union_parameter", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    application = union_type_syntax_assert_parameter_type(tree, source, "values", "MethodParameter", "Array(Int32 | String)")
    application.kind.to_s.should eq("GenericType")
    application.children.size.should eq(2)
    base = tree.resolve(application.children.first)
    base.kind.to_s.should eq("Path")
    union_type_syntax_assert_span(tree, source, base, "Array")
    union = tree.resolve(application.children.last)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
  end

  it "preserves grouped and nilable union arguments under a Generic root" do
    source = "class C\n  def f(values : Array((Int32 | String)?)?)\n  end\nend\n"
    result = union_type_syntax_result("nominal_grouped_nilable_generic_parameter", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    outer = union_type_syntax_assert_parameter_type(tree, source, "values", "MethodParameter", "Array((Int32 | String)?)?")
    outer.kind.to_s.should eq("NilableType")
    application = tree.resolve(outer.children.first)
    application.kind.to_s.should eq("GenericType")
    application.children.size.should eq(2)
    argument = tree.resolve(application.children.last)
    argument.kind.to_s.should eq("NilableType")
    union_type_syntax_assert_span(tree, source, argument, "(Int32 | String)?")
    group = tree.resolve(argument.children.first)
    group.kind.to_s.should eq("GroupedType")
    union_type_syntax_assert_span(tree, source, group, "(Int32 | String)")
    union = tree.resolve(group.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
  end

  it "allows a union under an existing typed getter Generic root" do
    source = "class C\n  getter values : Array(Int32 | String)\nend\n"
    result = union_type_syntax_result("nominal_typed_getter_generic_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    getter = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    getter.children.size.should eq(1)
    declaration = tree.resolve(getter.children.first)
    declaration.kind.to_s.should eq("TypeDeclaration")
    declaration.children.size.should eq(2)
    application = tree.resolve(declaration.children.last)
    union_type_syntax_assert_span(tree, source, application, "Array(Int32 | String)")
    application.kind.to_s.should eq("GenericType")
    application.children.size.should eq(2)
    union = tree.resolve(application.children.last)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
  end

  it "admits the measured bare union on a direct nominal instance-variable parameter" do
    source = "class C\n  def f(@value : Int32 | String)\n  end\nend\n"
    result = union_type_syntax_result("ivar_method_parameter_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.name.should eq("value")
    parameter.name_span.should_not be_nil
    name_span = parameter.name_span.not_nil!
    union_type_syntax_assert_span(tree, source, parameter, "@value : Int32 | String")
    union_type_syntax_assert_span(tree, source, tree.resolve(parameter.children.first), "Int32 | String")
    name_span.validate_for!(tree.revision)
    String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("@value")
    parameter.children.size.should eq(1)
    union = tree.resolve(parameter.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
  end

  it "admits a grouped nilable union on a direct nominal instance-variable parameter" do
    source = "class C\n  def f(@value : (Int32 | String)?)\n  end\nend\n"
    result = union_type_syntax_result("nominal_ivar_grouped_nilable_union", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.name.should eq("value")
    parameter.name_span.should_not be_nil
    name_span = parameter.name_span.not_nil!
    String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("@value")
    parameter.children.size.should eq(1)
    nullable = tree.resolve(parameter.children.first)
    nullable.kind.to_s.should eq("NilableType")
    union_type_syntax_assert_span(tree, source, nullable, "(Int32 | String)?")
    group = tree.resolve(nullable.children.first)
    group.kind.to_s.should eq("GroupedType")
    union_type_syntax_assert_span(tree, source, group, "(Int32 | String)")
    union = tree.resolve(group.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
  end

  it "keeps nominal method logical OR as an expression node" do
    source = "class C\n  def f(left : Bool, right : Bool) : Bool\n    left || right\n  end\nend\n"
    result = union_type_syntax_result("nominal_method_logical_or_control", source)
    tree = union_type_syntax_complete(result)
    next unless tree
    logical_or = union_type_syntax_expect_node(tree, "Or", "left || right")
    logical_or.children.size.should eq(2)
    ["left", "right"].each_with_index do |name, index|
      child = tree.resolve(logical_or.children[index])
      child.kind.to_s.should eq("Var")
      child.name.should eq(name)
      start = logical_or.span.start_byte + (index == 0 ? 0_i64 : "left || ".bytesize.to_i64)
      child.span.validate_for!(result.revision)
      child.span.start_byte.should eq(start)
      child.span.end_byte.should eq(start + name.bytesize.to_i64)
      source.byte_slice(start.to_i32, name.bytesize).should eq(name)
    end
    tree.nodes.count { |node| node.kind.to_s == "UnionType" }.should eq(0)
  end
end

describe "union owner and composition boundaries" do
  it "admits a Generic recursively nested below a top-level parameter Union" do
    source = "def f(values : Array(Int32 | String) | Nil) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_generic_nested_under_union", source)
    tree = union_type_syntax_complete(result).not_nil!
    type = union_type_syntax_assert_parameter_type(tree, source, "values", "Parameter", "Array(Int32 | String) | Nil")
    union_type_syntax_assert_union(tree, source, "Array(Int32 | String) | Nil", ["Array(Int32 | String)", "Nil"], ["GenericType", "Path"])
    generic = tree.resolve(type.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
    tree.resolve(generic.children.last).kind.to_s.should eq("UnionType")
  end

  it "admits grouped Generic composition in an existing function parameter slot" do
    source = "def f(values : ((Array(Int32 | String)))) : Int32\n  1\nend\n"
    result = union_type_syntax_result("top_result_generic_nested_under_group", source)
    tree = union_type_syntax_complete(result).not_nil!
    outer = union_type_syntax_assert_parameter_type(tree, source, "values", "Parameter", "((Array(Int32 | String)))")
    outer.kind.to_s.should eq("GroupedType")
    inner = tree.resolve(outer.children.first)
    inner.kind.to_s.should eq("GroupedType")
    generic = tree.resolve(inner.children.first)
    generic.kind.to_s.should eq("GenericType")
    tree.resolve(generic.children.last).kind.to_s.should eq("UnionType")
  end

  it "admits SelfType as an arm in a nominal Union parameter slot" do
    source = "class C\n  def f(value : self | Int32)\n  end\nend\n"
    result = union_type_syntax_result("nominal_self_union_parameter", source)
    tree = union_type_syntax_complete(result).not_nil!
    parameter_type = union_type_syntax_assert_parameter_type(tree, source, "value", "MethodParameter", "self | Int32")
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union = union_type_syntax_assert_union(
      tree,
      source,
      "self | Int32",
      ["self", "Int32"],
      ["SelfType", "Path"]
    )
    union.children.first.should eq(parameter_type.children.first)
    self_type = tree.resolve(union.children.first)
    self_type.value.should eq("self")
  end

  it "admits a recursive result Union on a receiver-qualified nominal method" do
    source = "class C\n  def self.f() : Int32 | String\n    1\n  end\nend\n"
    result = union_type_syntax_result("receiver_method_union_result", source)
    tree = union_type_syntax_complete(result).not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
    tree.resolve(signature.children.last).kind.to_s.should eq("UnionType")
  end

  it "admits Grouped, Nilable, and Generic children in existing nominal result slots" do
    cases = [
      {"class C\n  def f() : (Int32 | String)\n  end\nend\n", "(Int32 | String)", "GroupedType"},
      {"class C\n  def f() : Int32 | String?\n  end\nend\n", "Int32 | String?", "UnionType"},
      {"class C\n  def f() : Int32 | Array(String)\n  end\nend\n", "Int32 | Array(String)", "UnionType"},
      {"class C\n  def f() : Array(Int32 | String)\n  end\nend\n", "Array(Int32 | String)", "GenericType"},
    ]
    cases.each_with_index do |row, index|
      source, type_text, type_kind = row
      tree = union_type_syntax_complete(union_type_syntax_result("nominal_recursive_result_#{index}", source)).not_nil!
      type = union_type_syntax_expect_node(tree, type_kind, type_text)
      union_type_syntax_assert_span(tree, source, type, type_text)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
      method.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
        "MethodSignature", "MethodBody",
      ])
      signature = tree.resolve(method.children.first)
      signature.kind.method_signature?.should be_true
      signature.children.last.should eq(type.ref)
      if type_kind == "UnionType"
        type.children.size.should eq(2)
        type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(
          index == 1 ? ["Path", "NilableType"] : ["Path", "GenericType"]
        )
      elsif type_kind == "GroupedType"
        tree.resolve(type.children.first).kind.to_s.should eq("UnionType")
      else
        tree.resolve(type.children.last).kind.to_s.should eq("UnionType")
      end
    end
  end

  it "admits a Generic recursively nested below an instance-variable Union" do
    source = "class C\n  def f(@value : Array(Int32 | String) | Nil)\n  end\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("nominal_ivar_generic_nested_under_union", source)).not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    union_type_syntax_assert_span(tree, source, parameter, "@value : Array(Int32 | String) | Nil")
    union = tree.resolve(parameter.children.first)
    union.kind.to_s.should eq("UnionType")
    union.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["GenericType", "Path"])
    generic = tree.resolve(union.children.first)
    tree.resolve(generic.children.last).kind.to_s.should eq("UnionType")
  end

  it "admits a Union in an explicit free-function result slot" do
    source = "def f() : Int32 | String\n  1\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("top_result_union_return_type", source)).not_nil!
    function = tree.resolve(tree.root)
    signature = tree.resolve(function.children.first)
    result_type = tree.resolve(signature.children.last)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
    result_type.kind.to_s.should eq("UnionType")
  end

  it "admits a Union in an existing Property TypeDeclaration" do
    source = "class C\n  property value : Int32 | String\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("property_union_declaration", source)).not_nil!
    property = tree.nodes.find { |node| node.kind.call? && node.name == "property" }.not_nil!
    declaration = tree.resolve(property.children.first)
    declaration.kind.to_s.should eq("TypeDeclaration")
    type = tree.resolve(declaration.children.last)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
    type.kind.to_s.should eq("UnionType")
  end

  it "admits a Nilable arm in a stored-field Union" do
    source = "class C\n  @value : Int32? | String\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("stored_field_nullable_union_declaration", source)).not_nil!
    declaration = tree.nodes.find(&.kind.type_declaration?).not_nil!
    union = tree.resolve(declaration.children.last)
    union_type_syntax_assert_union(tree, source, "Int32? | String", ["Int32?", "String"], ["NilableType", "Path"])
    tree.resolve(union.children.first).kind.to_s.should eq("NilableType")
  end

  it "keeps NilableCast targets outside direct parameter Union admission" do
    source = "class C\n  def f(value : Int32) : Int32\n    value.as?(Int32 | String)\n  end\nend\n"
    union_type_syntax_expect_unsupported("cast_union_target", source)
  end

  it "admits a recursive Union in a receiver-qualified method parameter" do
    source = "class C\n  def self.f(value : Int32 | String) : Int32\n    1\n  end\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("receiver_method_union_parameter", source)).not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children[1])
    parameter = tree.resolve(signature.children.first)
    union_type_syntax_assert_union(tree, source, "Int32 | String", ["Int32", "String"], ["Path", "Path"])
    tree.resolve(parameter.children.first).kind.to_s.should eq("UnionType")
  end

  it "admits a recursive Union in a defaulted ordinary nominal parameter" do
    source = "class C\n  def f(value : Int32 | String = 1)\n  end\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("nominal_defaulted_union_parameter", source)).not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    tree.resolve(parameter.children.first).kind.to_s.should eq("UnionType")
    tree.resolve(parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end

  it "admits recursive Union parameters beneath existing visibility wrappers" do
    source = "class C\n  private def f(value : Int32 | String)\n  end\nend\n"
    tree = union_type_syntax_complete(union_type_syntax_result("private_method_union_parameter", source)).not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.children.should eq([method.ref])
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    tree.resolve(parameter.children.first).kind.to_s.should eq("UnionType")
  end
end
