require "../spec_helper"

private def common_typed_local_parse(source : String, label : String)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-typed-local", "mem://common-typed-local/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def common_typed_local_text(revision : AdamasV2::SourceRevision, node : AdamasV2::SyntaxNode) : String
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def common_typed_local_declaration(
  tree : AdamasV2::SyntaxTree,
  source : String,
  target_name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::TypedLocalDeclaration &&
      node.children.size >= 2 &&
      tree.resolve(node.children.first).kind.to_s == "Var" &&
      tree.resolve(node.children.first).name == target_name
  end.not_nil!
end

private def common_typed_local_reference(
  tree : AdamasV2::SyntaxTree,
  source : String,
  name : String,
  kind : String,
  start_byte : Int64,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.to_s == kind &&
      node.name == name &&
      node.span.start_byte == start_byte &&
      common_typed_local_text(tree.revision, node) == name
  end.not_nil!
end

private def common_typed_local_assert_reference(
  tree : AdamasV2::SyntaxTree,
  source : String,
  name : String,
  kind : String,
  start_byte : Int32,
)
  common_typed_local_reference(tree, source, name, kind, start_byte.to_i64)
end

describe "typed locals in the shared expression grammar" do
  it "keeps bare ternary separator colons out of typed-local lookahead" do
    ["flag ? value : other", "flag ? 0 : value"].each_with_index do |source, index|
      revision, result = common_typed_local_parse(source, "ternary-bare-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      ternaries = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Ternary }
      ternaries.size.should eq(1)
      common_typed_local_text(revision, ternaries.first).should eq(source)
    end

    [
      "flag ? (value : Int32 = 1) : 0",
      "flag ? 0 : (value : Int32 = 1)",
      "flag ? consume(value : Int32 = 1) : 0",
    ].each_with_index do |source, index|
      _revision, result = common_typed_local_parse(source, "ternary-typed-local-#{index}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    end
  end

  it "preserves source-owned target, type, initializer, and later binding in a receiver method" do
    source = "class TypedLocalReceiverProbe\n  def self.from_scan_checkpoint\n    string_opening : Int32? = nil\n    string_opening\n  end\nend\n"
    revision, result = common_typed_local_parse(source, "receiver-initialized")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "string_opening")
    declaration.children.size.should eq(3)
    common_typed_local_text(revision, declaration).should eq("string_opening : Int32? = nil")

    target = tree.resolve(declaration.children[0])
    target.name.should eq("string_opening")
    common_typed_local_text(revision, target).should eq("string_opening")

    type = tree.resolve(declaration.children[1])
    type.kind.to_s.should eq("NilableType")
    common_typed_local_text(revision, type).should eq("Int32?")

    initializer = tree.resolve(declaration.children[2])
    initializer.kind.to_s.should eq("NilLiteral")
    common_typed_local_text(revision, initializer).should eq("nil")

    later_start = source.rindex("string_opening").not_nil!
    common_typed_local_assert_reference(tree, source, "string_opening", "Var", later_start)
  end

  it "admits a typed local without an initializer and installs its binding" do
    source = "class TypedLocalNoInitializerProbe\n  def read\n    later : Int32\n    later = 1\n    later\n  end\nend\n"
    revision, result = common_typed_local_parse(source, "no-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "later")
    declaration.children.size.should eq(2)
    common_typed_local_text(revision, declaration).should eq("later : Int32")
    tree.resolve(declaration.children[0]).kind.to_s.should eq("Var")
    tree.resolve(declaration.children[1]).kind.to_s.should eq("Path")
    later_start = source.rindex("later").not_nil!
    common_typed_local_assert_reference(tree, source, "later", "Var", later_start)
  end

  it "parses a fresh initializer before installing the typed-local binding" do
    source = "class TypedLocalInitializerOrderProbe\n  def read\n    fresh : Int32 = fresh\n    fresh\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "fresh-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "fresh")
    declaration.children.size.should eq(3)
    rhs_start = source.index("= fresh").not_nil! + "= ".bytesize
    common_typed_local_assert_reference(tree, source, "fresh", "Call", rhs_start)
    later_start = source.rindex("fresh").not_nil!
    common_typed_local_assert_reference(tree, source, "fresh", "Var", later_start)
  end

  it "accepts an initializer adjacent to equals and a target adjacent to colon" do
    source = "class TypedLocalTightGapProbe\n  def read\n    compact: Int32=1\n    compact\n  end\nend\n"
    revision, result = common_typed_local_parse(source, "tight-gaps")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "compact")
    declaration.children.size.should eq(3)
    common_typed_local_text(revision, declaration).should eq("compact: Int32=1")
    later_start = source.rindex("compact").not_nil!
    common_typed_local_assert_reference(tree, source, "compact", "Var", later_start)
  end

  it "accepts multiline type and initializer gaps" do
    source = "class TypedLocalMultilineProbe\n  def read\n    multiline :\n      Int32 =\n        1\n    multiline\n  end\nend\n"
    revision, result = common_typed_local_parse(source, "multiline-gaps")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "multiline")
    declaration.children.size.should eq(3)
    common_typed_local_text(revision, declaration).should eq("multiline :\n      Int32 =\n        1")
    later_start = source.rindex("multiline").not_nil!
    common_typed_local_assert_reference(tree, source, "multiline", "Var", later_start)
  end

  it "lets a postfix condition read the newly bound local" do
    source = "class TypedLocalPostfixConditionProbe\n  def read\n    postfix_value : Int32 = 1 if postfix_value > 0\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "postfix-condition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    condition_start = source.index("postfix_value >").not_nil!
    common_typed_local_assert_reference(tree, source, "postfix_value", "Var", condition_start)
  end

  it "binds a nominal postfix declaration before its condition and later reads" do
    source = "class NominalTypedPostfixProbe\n  value : Int32 = 1 if value\n  value\nend\n"
    _revision, result = common_typed_local_parse(source, "nominal-postfix-order")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    control = tree.nodes.find do |node|
      node.kind.if? && node.children.size == 3 && node.children[1] == declaration.ref
    end.not_nil!
    condition_start = source.index("if value").not_nil! + "if ".bytesize
    tree.resolve(control.children[0]).kind.to_s.should eq("Var")
    common_typed_local_assert_reference(tree, source, "value", "Var", condition_start)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Var", later_start)
  end

  it "keeps a previously bound local in Var form through its annotation initializer" do
    source = "class TypedLocalExistingBindingProbe\n  def read\n    bound = 1\n    bound : Int32 = bound\n    bound\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "previously-bound")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "bound")
    declaration.children.size.should eq(3)
    rhs_start = source.index("= bound", source.index("bound :").not_nil!).not_nil! + "= ".bytesize
    common_typed_local_assert_reference(tree, source, "bound", "Var", rhs_start)
    later_start = source.rindex("bound").not_nil!
    common_typed_local_assert_reference(tree, source, "bound", "Var", later_start)
  end

  it "allows a repeated typed declaration of an already bound local" do
    source = "class TypedLocalRepeatedBindingProbe\n  def read\n    repeated : Int32 = 1\n    repeated : Int32 = repeated\n    repeated\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "repeated-binding")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declarations = tree.nodes.select do |node|
      node.kind == AdamasV2::SyntaxNodeKind::TypedLocalDeclaration &&
        tree.resolve(node.children.first).name == "repeated"
    end
    declarations.size.should eq(2)
    second_initializer = source.index("= repeated", source.index("repeated :", source.index("repeated :").not_nil! + 1).not_nil!).not_nil! + "= ".bytesize
    common_typed_local_assert_reference(tree, source, "repeated", "Var", second_initializer)
    later_start = source.rindex("repeated").not_nil!
    common_typed_local_assert_reference(tree, source, "repeated", "Var", later_start)
  end

  it "does not bind a declaration at the direct root of a call argument" do
    source = "class TypedLocalDirectArgumentProbe\n  def read\n    consume(value : Int32)\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "direct-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(2)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Call", later_start)
  end

  it "leaves a named-value declaration at the exact argument root unbound" do
    source = "class TypedLocalNamedArgumentProbe\n  def read\n    consume(key: value : Int32 = 1)\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "named-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Call", later_start)
  end

  it "leaves a Yield positional declaration at its exact argument root unbound" do
    source = "class TypedLocalYieldArgumentProbe\n  def read\n    yield(value : Int32 = 1)\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "yield-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Call", later_start)
  end

  it "does not bind a declaration at the direct root of an index argument" do
    source = "class TypedLocalIndexArgumentProbe\n  def read\n    receiver[value : Int32 = 1]\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "index-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Call", later_start)
  end

  it "binds a declaration nested below a grouped index argument root" do
    source = "class TypedLocalGroupedIndexArgumentProbe\n  def read\n    receiver[(value : Int32 = 1)]\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "grouped-index-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Var", later_start)
  end

  it "binds a parenthesized declaration nested inside a call argument" do
    source = "class TypedLocalParenthesizedArgumentProbe\n  def read\n    consume((value : Int32))\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "parenthesized-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(2)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Var", later_start)
  end

  it "leaves a declaration at the direct root of a command argument unbound" do
    source = "class TypedLocalCommandArgumentProbe\n  def read\n    consume value : Int32=1\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "command-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Call", later_start)
  end

  it "binds a declaration grouped at the root of a command argument" do
    source = "class TypedLocalGroupedCommandArgumentProbe\n  def read\n    consume (value : Int32=1)\n    value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "grouped-command-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("value").not_nil!
    common_typed_local_assert_reference(tree, source, "value", "Var", later_start)
  end

  it "lets an If declaration inside an argument bind in the surrounding scope" do
    source = "class TypedLocalIfArgumentProbe\n  def read\n    consume(if true\n      branch_value : Int32 = 1\n    end)\n    branch_value\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "if-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "branch_value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("branch_value").not_nil!
    common_typed_local_assert_reference(tree, source, "branch_value", "Var", later_start)
  end

  it "keeps callback body declarations in their copied lexical scope" do
    callback_source = "class TypedLocalCallbackScopeProbe\n  def read\n    work do\n      callback_value : Int32 = 1\n    end\n    callback_value\n  end\nend\n"
    _callback_revision, callback_result = common_typed_local_parse(callback_source, "callback-scope")
    callback_result.status.should eq(AdamasV2::ParseStatus::Complete), callback_result.issue.try(&.message)
    callback_tree = callback_result.tree.not_nil!
    common_typed_local_declaration(callback_tree, callback_source, "callback_value").children.size.should eq(3)
    callback_start = callback_source.rindex("callback_value").not_nil!
    common_typed_local_assert_reference(callback_tree, callback_source, "callback_value", "Call", callback_start)
  end

  it "keeps Proc body declarations in their copied lexical scope" do
    proc_source = "class TypedLocalProcScopeProbe\n  def read\n    ->(seed : Int32) { proc_value : Int32 = 1; proc_value }\n    proc_value\n  end\nend\n"
    _proc_revision, proc_result = common_typed_local_parse(proc_source, "proc-scope")
    proc_result.status.should eq(AdamasV2::ParseStatus::Complete), proc_result.issue.try(&.message)
    proc_tree = proc_result.tree.not_nil!
    common_typed_local_declaration(proc_tree, proc_source, "proc_value").children.size.should eq(3)
    outside_start = proc_source.rindex("proc_value").not_nil!
    common_typed_local_assert_reference(proc_tree, proc_source, "proc_value", "Call", outside_start)
  end

  it "admits a root typed local without claiming runtime validity" do
    source = "root_value : Int32 = 1\nroot_value\n"
    _revision, result = common_typed_local_parse(source, "root-local")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    declaration = common_typed_local_declaration(tree, source, "root_value")
    declaration.children.size.should eq(3)
    later_start = source.rindex("root_value").not_nil!
    common_typed_local_assert_reference(tree, source, "root_value", "Var", later_start)
  end

  it "rejects malformed annotation syntax without publishing a tree" do
    source = "class TypedLocalMalformedProbe\n  def read\n    value : = 1\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "malformed-annotation")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "distinguishes adjacent named-tuple labels from spaced typed-local tuple elements" do
    named_tuple_source = "class TypedLocalNamedTupleProbe\n  def read\n    {value: Int32}\n  end\nend\n"
    _revision, named_tuple_result = common_typed_local_parse(named_tuple_source, "adjacent-named-tuple")
    named_tuple_result.status.should eq(AdamasV2::ParseStatus::Unsupported), named_tuple_result.issue.try(&.message)
    named_tuple_result.issue.not_nil!.message.should eq("named tuples are outside the ordinary brace-literal slice")
    named_tuple_result.tree.should be_nil

    tuple_source = "class TypedLocalTupleElementProbe\n  def read\n    {value : Int32}\n  end\nend\n"
    _revision, tuple_result = common_typed_local_parse(tuple_source, "spaced-typed-local-tuple")
    tuple_result.status.should eq(AdamasV2::ParseStatus::Complete), tuple_result.issue.try(&.message)

    tree = tuple_result.tree.not_nil!
    tuple = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::TupleLiteral && common_typed_local_text(tree.revision, node) == "{value : Int32}"
    end.not_nil!
    tuple.children.size.should eq(1)
    declaration = tree.resolve(tuple.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypedLocalDeclaration)
    tree.resolve(declaration.children.first).name.should eq("value")
  end

  it "admits typed locals as array elements and hash keys or values" do
    source = "class TypedLocalLiteralChildProbe\n  def read\n    [array_item : Int32]\n    {hash_key : Int32 => 1}\n    {1 => hash_value : Int32}\n  end\nend\n"
    _revision, result = common_typed_local_parse(source, "literal-children")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    array = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral &&
        common_typed_local_text(tree.revision, node) == "[array_item : Int32]"
    end.not_nil!
    array_element = tree.resolve(array.children.first)
    array_element.kind.should eq(AdamasV2::SyntaxNodeKind::TypedLocalDeclaration)
    tree.resolve(array_element.children.first).name.should eq("array_item")

    key_hash = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral &&
        common_typed_local_text(tree.revision, node) == "{hash_key : Int32 => 1}"
    end.not_nil!
    key_hash.children.size.should eq(2)
    key = tree.resolve(key_hash.children[0])
    key.kind.should eq(AdamasV2::SyntaxNodeKind::TypedLocalDeclaration)
    tree.resolve(key.children.first).name.should eq("hash_key")

    value_hash = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral &&
        common_typed_local_text(tree.revision, node) == "{1 => hash_value : Int32}"
    end.not_nil!
    value_hash.children.size.should eq(2)
    value = tree.resolve(value_hash.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::TypedLocalDeclaration)
    tree.resolve(value.children.first).name.should eq("hash_value")
  end
end
