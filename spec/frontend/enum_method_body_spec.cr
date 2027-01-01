require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def enum_method_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("enum-method-spec", "mem://enum-method/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def enum_method_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def enum_method_body(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  enum_node = tree.nodes.find(&.kind.enum_def?).not_nil!
  body_ref = enum_node.children.last
  body = tree.resolve(body_ref)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
  body.ref.should eq(body_ref)
  tree.nodes.count { |node| node.children.includes?(body_ref) }.should eq(1)
  body
end

private def enum_method_assert_method_shape(
  result : AdamasV2::ParseResult,
  method : AdamasV2::SyntaxNode,
  expected_name : String,
) : Nil
  tree = result.tree.not_nil!
  method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  method.name.should eq(expected_name)
  method.children.size.should eq(2)
  signature = tree.resolve(method.children[0])
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  body = tree.resolve(method.children[1])
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  method.end_span.should_not be_nil
  method.end_span.not_nil!.validate_for!(result.revision)
  enum_method_text(result, method.end_span.not_nil!).should eq("end")
  method.span.validate_for!(result.revision)
end

describe "enum method-body grammar" do
  it "keeps all shared macro forms as ordered direct EnumBody syntax" do
    source = "enum RootTemplateControls\n" +
             "  Before = 1\n" +
             "  {% 2 %}\n" +
             "  {{ 3 }}\n" +
             "  {% if feature_enabled %}\n    HiddenIf = 4\n  {% else %}\n    HiddenElse = 5\n  {% end %}\n" +
             "  {% unless feature_disabled %}\n    HiddenUnless = 6\n  {% end %}\n" +
             "  {% for item in items %}\n    HiddenFor = item\n  {% end %}\n" +
             "  {% begin %}\n    HiddenBegin = 7\n  {% end %}\n" +
             "  After = 8\nend\n" +
             "lib FfiTemplateControls\n" +
             "  enum Options : UInt32\n" +
             "    Before = 1\n" +
             "    {% 2 %}\n" +
             "    {{ 3 }}\n" +
             "    {% if feature_enabled %}\n      HiddenFfi = 4\n    {% end %}\n" +
             "    After = 5\n" +
             "  end\n" +
             "end\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    enums = tree.nodes.select(&.kind.enum_def?)
    enums.size.should eq(2)

    root_body = tree.resolve(enums[0].children.last)
    root_body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    root_children = root_body.children.map { |ref| tree.resolve(ref) }
    root_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MacroExpression,
      AdamasV2::SyntaxNodeKind::MacroOutputExpression,
      AdamasV2::SyntaxNodeKind::MacroTemplateIf,
      AdamasV2::SyntaxNodeKind::MacroTemplateUnless,
      AdamasV2::SyntaxNodeKind::MacroTemplateFor,
      AdamasV2::SyntaxNodeKind::MacroTemplateBegin,
      AdamasV2::SyntaxNodeKind::EnumMember,
    ])
    root_children.first.name.should eq("Before")
    root_children.last.name.should eq("After")
    root_children[3].children.size.should eq(3)
    tree.resolve(root_children[3].children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateElse)
    root_children[4].kind.macro_template_unless?.should be_true
    root_children[5].kind.macro_template_for?.should be_true
    root_children[6].kind.macro_template_begin?.should be_true
    root_children.each do |child|
      child.span.validate_for!(result.revision)
      enum_method_text(result, child.span).should_not be_empty
    end

    lib_node = tree.nodes.find(&.kind.lib_def?).not_nil!
    lib_body = tree.resolve(lib_node.children.last)
    lib_body.kind.should eq(AdamasV2::SyntaxNodeKind::LibBody)
    ffi_enum = enums[1]
    lib_body.children.should contain(ffi_enum.ref)
    ffi_body = tree.resolve(ffi_enum.children.last)
    ffi_body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    ffi_children = ffi_body.children.map { |ref| tree.resolve(ref) }
    ffi_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MacroExpression,
      AdamasV2::SyntaxNodeKind::MacroOutputExpression,
      AdamasV2::SyntaxNodeKind::MacroTemplateIf,
      AdamasV2::SyntaxNodeKind::EnumMember,
    ])
    tree.nodes.select(&.kind.enum_member?).map(&.name).should eq(["Before", "After", "Before", "After"])
  end

  it "keeps declaration annotations as source-owned EnumBody siblings" do
    source = <<-CR
      enum RootAnnotations
        @[BeforeBare]
        @[SecondBeforeBare]
        Bare
        @[BeforeValue]
        Valued = 7
        @[SameLineBare] InlineBare
        @[SameLineFirst] @[SameLineSecond] InlineValue = 8
        @[Orphan]
      end

      enum AdjacentAnnotations
        @[BeforeMethod] def callback
          2
        end
        @[AfterMethod]
        AfterMethod = 3
        {{ 4 }}
        @[AfterMacro]
        AfterMacro = 5
      end

      module NestedAnnotationOwner
        enum NestedAnnotations
          @[NestedTag]
          NestedBare
        end
      end

      lib LibAnnotationOwner
        enum Options : UInt32
          @[Deprecated("Removed from LibSSL.")]
          REMOVED = 0
        end
      end
    CR
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    root_enum = tree.nodes.find do |node|
      node.kind.enum_def? && enum_method_text(result, tree.resolve(node.children.first).span) == "RootAnnotations"
    end.not_nil!
    root_body = tree.resolve(root_enum.children.last)
    root_body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    root_children = root_body.children.map { |ref| tree.resolve(ref) }
    root_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::Annotation,
    ])
    expected_texts = [
      "@[BeforeBare]", "@[SecondBeforeBare]", "Bare", "@[BeforeValue]", "Valued = 7",
      "@[SameLineBare]", "InlineBare", "@[SameLineFirst]", "@[SameLineSecond]",
      "InlineValue = 8", "@[Orphan]",
    ]
    root_children.each_with_index do |child, index|
      child.span.validate_for!(result.revision)
      enum_method_text(result, child.span).should eq(expected_texts[index])
    end
    root_children.select(&.kind.annotation?).each do |annotation_node|
      annotation_node.children.size.should eq(1)
      tree.resolve(annotation_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end

    bare = root_children[2]
    bare.name.should eq("Bare")
    bare.children.should be_empty
    valued = root_children[4]
    valued.name.should eq("Valued")
    valued.children.size.should eq(1)
    valued_value = tree.resolve(valued.children.first)
    valued_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    enum_method_text(result, valued_value.span).should eq("7")
    inline_bare = root_children[6]
    inline_bare.name.should eq("InlineBare")
    inline_value = root_children[9]
    inline_value.name.should eq("InlineValue")
    tree.resolve(inline_value.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    root_enum.end_span.should_not be_nil
    root_enum.end_span.not_nil!.validate_for!(result.revision)
    enum_method_text(result, root_enum.end_span.not_nil!).should eq("end")
    root_enum.span.end_byte.should eq(root_enum.end_span.not_nil!.end_byte)
    root_body.span.end_byte.should eq(root_children.last.span.end_byte)
    root_body.span.end_byte.should be < root_enum.end_span.not_nil!.start_byte

    adjacent_enum = tree.nodes.find do |node|
      node.kind.enum_def? && enum_method_text(result, tree.resolve(node.children.first).span) == "AdjacentAnnotations"
    end.not_nil!
    adjacent_body = tree.resolve(adjacent_enum.children.last)
    adjacent_children = adjacent_body.children.map { |ref| tree.resolve(ref) }
    adjacent_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::MethodDef,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MacroOutputExpression,
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
    ])
    adjacent_children.map { |child| enum_method_text(result, child.span) }.should eq([
      "@[BeforeMethod]", "def callback\n      2\n    end", "@[AfterMethod]", "AfterMethod = 3",
      "{{ 4 }}", "@[AfterMacro]", "AfterMacro = 5",
    ])
    callback_method = adjacent_children[1]
    enum_method_assert_method_shape(result, callback_method, "callback")
    after_method_annotation = adjacent_children[2]
    callback_end = callback_method.end_span.not_nil!
    enum_method_text(result, callback_end).should eq("end")
    String.new(result.revision.bytes[callback_end.end_byte.to_i...after_method_annotation.span.start_byte.to_i]).should eq("\n    ")
    macro_output = adjacent_children[4]
    after_macro_annotation = adjacent_children[5]
    String.new(result.revision.bytes[macro_output.span.end_byte.to_i...after_macro_annotation.span.start_byte.to_i]).should eq("\n    ")

    nested_enum = tree.nodes.find do |node|
      node.kind.enum_def? && enum_method_text(result, tree.resolve(node.children.first).span) == "NestedAnnotations"
    end.not_nil!
    nested_body = tree.resolve(nested_enum.children.last)
    nested_children = nested_body.children.map { |ref| tree.resolve(ref) }
    nested_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
    ])
    nested_children.map { |child| enum_method_text(result, child.span) }.should eq(["@[NestedTag]", "NestedBare"])
    enum_method_text(result, nested_enum.end_span.not_nil!).should eq("end")

    lib_node = tree.nodes.find(&.kind.lib_def?).not_nil!
    lib_enum = tree.nodes.find do |node|
      node.kind.enum_def? && enum_method_text(result, tree.resolve(node.children.first).span) == "Options"
    end.not_nil!
    lib_body = tree.resolve(lib_enum.children.last)
    lib_children = lib_body.children.map { |ref| tree.resolve(ref) }
    lib_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Annotation,
      AdamasV2::SyntaxNodeKind::EnumMember,
    ])
    lib_children.map { |child| enum_method_text(result, child.span) }.should eq([
      "@[Deprecated(\"Removed from LibSSL.\")]", "REMOVED = 0",
    ])
    tree.resolve(lib_node.children.last).children.should contain(lib_enum.ref)
    enum_method_text(result, lib_enum.end_span.not_nil!).should eq("end")
  end

  it "keeps multiple direct receiver-free methods under one ordered EnumBody" do
    source = "enum EmptyMethods\n  def first\n    1\n  end\n  def second\n    2\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    body = enum_method_body(tree)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    body.children.size.should eq(2)
    methods = body.children.map { |ref| tree.resolve(ref) }
    methods.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::MethodDef])
    methods.each_with_index do |method, index|
      enum_method_assert_method_shape(result, method, index == 0 ? "first" : "second")
    end
    enum_method_text(result, methods[0].span).should eq("def first\n    1\n  end")
    enum_method_text(result, methods[1].span).should eq("def second\n    2\n  end")
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "preserves interleaved method and member order" do
    source = "enum Interleaved\n  def first\n    1\n  end\n  Ready\n  def second\n    2\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    enum_node = tree.resolve(tree.root)
    enum_node.kind.should eq(AdamasV2::SyntaxNodeKind::EnumDef)
    body = enum_method_body(tree)
    enum_node.children.last.should eq(body.ref)
    children = body.children.map { |ref| tree.resolve(ref) }
    children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::MethodDef,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MethodDef,
    ])
    children[0].name.should eq("first")
    children[1].name.should eq("Ready")
    children[2].name.should eq("second")
    enum_method_assert_method_shape(result, children[0], "first")
    enum_method_assert_method_shape(result, children[2], "second")
    enum_method_text(result, children[0].span).should eq("def first\n    1\n  end")
    enum_method_text(result, children[2].span).should eq("def second\n    2\n  end")
    children.each do |child|
      tree.nodes.count { |node| node.children.includes?(child.ref) }.should eq(1)
      child.span.validate_for!(result.revision)
    end
  end

  it "admits the shared SelfType result and parameter headers" do
    result_source = "enum SelfResult\n  def duplicate : self\n    1\n  end\nend\n"
    result = enum_method_parse(result_source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    result_tree = result.tree.not_nil!
    result_method = result_tree.resolve(enum_method_body(result_tree).children.first)
    enum_method_assert_method_shape(result, result_method, "duplicate")
    result_signature = result_tree.resolve(result_method.children.first)
    result_signature.children.size.should eq(1)
    result_type = result_tree.resolve(result_signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    enum_method_text(result, result_type.span).should eq("self")

    parameter_source = "enum SelfParameter\n  def accept(value : self)\n    value\n  end\nend\n"
    parameter_result = enum_method_parse(parameter_source)
    parameter_result.status.should eq(AdamasV2::ParseStatus::Complete), parameter_result.issue.try(&.message)
    parameter_result.issue.should be_nil
    parameter_tree = parameter_result.tree.not_nil!
    parameter_method = parameter_tree.resolve(enum_method_body(parameter_tree).children.first)
    enum_method_assert_method_shape(parameter_result, parameter_method, "accept")
    parameter_signature = parameter_tree.resolve(parameter_method.children.first)
    parameter_signature.children.size.should eq(1)
    parameter = parameter_tree.resolve(parameter_signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    restriction = parameter_tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    enum_method_text(parameter_result, restriction.span).should eq("self")
  end

  it "preserves an external method-parameter name inside the enum method owner" do
    source = "enum ExternalParameter\n  def accept(external value : Int32)\n    value\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method = tree.resolve(enum_method_body(tree).children.first)
    enum_method_assert_method_shape(result, method, "accept")
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    external_name = parameter.external_parameter_name.not_nil!
    external_name.name.should eq("external")
    external_name.span.validate_for!(result.revision)
    enum_method_text(result, external_name.span).should eq("external")
  end

  it "keeps NominalBody and EnumBody paired with their matching owners" do
    source = "class WrongOwner\n  def work\n    1\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    forged_body = AdamasV2::SyntaxNode.new(
      body.ref,
      AdamasV2::SyntaxNodeKind::EnumBody,
      body.span,
      nil,
      nil,
      body.children
    )
    forged_nodes = tree.nodes.map { |node| node.ref == body.ref ? forged_body : node }

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(result.revision, tree.arena_id, tree.root, forged_nodes)
    end

    enum_source = "enum WrongOwner\n  def work\n    1\n  end\nend\n"
    enum_result = enum_method_parse(enum_source)
    enum_result.status.should eq(AdamasV2::ParseStatus::Complete), enum_result.issue.try(&.message)
    enum_tree = enum_result.tree.not_nil!
    enum_body = enum_tree.nodes.find(&.kind.enum_body?).not_nil!
    forged_nominal_body = AdamasV2::SyntaxNode.new(
      enum_body.ref,
      AdamasV2::SyntaxNodeKind::NominalBody,
      enum_body.span,
      nil,
      nil,
      enum_body.children
    )
    forged_enum_nodes = enum_tree.nodes.map { |node| node.ref == enum_body.ref ? forged_nominal_body : node }

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(enum_result.revision, enum_tree.arena_id, enum_tree.root, forged_enum_nodes)
    end
  end

  it "preserves enum member and method source order when the two captured helpers coexist" do
    source = "enum SyntaxNodeKind\n  Return\n  Break\n  Next\n\n  def control_transfer? : Bool\n    in?(SyntaxNodeKind::Return, SyntaxNodeKind::Break, SyntaxNodeKind::Next)\n  end\n\n  def control_transfer_keyword : String?\n    return \"return\" if return?\n    return \"break\" if break?\n    return \"next\" if next?\n    nil\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    body = enum_method_body(tree)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    body_children = body.children.map { |ref| tree.resolve(ref) }
    body_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MethodDef,
      AdamasV2::SyntaxNodeKind::MethodDef,
    ])
    body_children.first(3).map(&.name).should eq(["Return", "Break", "Next"])
    methods = body_children.select(&.kind.method_def?)
    methods.map(&.name).should eq(["control_transfer?", "control_transfer_keyword"])
    methods.each_with_index do |method, index|
      enum_method_assert_method_shape(result, method, index == 0 ? "control_transfer?" : "control_transfer_keyword")
      parent_occurrences = tree.nodes.count { |candidate| candidate.children.includes?(method.ref) }
      parent_occurrences.should eq(1)
    end
    tree.nodes.count(&.kind.return?).should eq(3)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "reads a self receiver method as an enum member" do
    source = "enum ReceiverMethod\n  def self.build(value : Int32) : ReceiverMethod\n    value\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.resolve(enum_method_body(tree).children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
      AdamasV2::SyntaxNodeKind::MethodSignature,
      AdamasV2::SyntaxNodeKind::MethodBody,
    ])
  end

  it "keeps a method with another receiver tree-free" do
    result = enum_method_parse("enum ReceiverMethod\n  A\n\n  def ReceiverMethod.build\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
  end

  it "admits valued EnumMembers while preserving bare-member shape" do
    source = "enum AssignedMember\n  Ready = 1\n  Bare\nend\nmodule NestedValues\n  enum Nested\n    ModuleValue = 2 | 4\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    body = enum_method_body(tree)
    body.children.size.should eq(2)
    assigned, bare = body.children.map { |ref| tree.resolve(ref) }
    assigned.kind.should eq(AdamasV2::SyntaxNodeKind::EnumMember)
    assigned.name.should eq("Ready")
    assigned.children.size.should eq(1)
    assigned.name_span.should_not be_nil
    enum_method_text(result, assigned.name_span.not_nil!).should eq("Ready")
    enum_method_text(result, assigned.span).should eq("Ready = 1")
    value = tree.resolve(assigned.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    enum_method_text(result, value.span).should eq("1")

    bare.kind.should eq(AdamasV2::SyntaxNodeKind::EnumMember)
    bare.name.should eq("Bare")
    bare.children.should be_empty
    enum_method_text(result, bare.span).should eq("Bare")

    nested_member = tree.nodes.find { |node| node.kind.enum_member? && node.name == "ModuleValue" }.not_nil!
    nested_member.children.size.should eq(1)
    enum_method_text(result, nested_member.span).should eq("ModuleValue = 2 | 4")
    nested_value = tree.resolve(nested_member.children.first)
    nested_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    nested_value.call_form.should eq(AdamasV2::CallForm::Operator)
    nested_value.name.should eq("|")
    nested_body = tree.nodes.find { |node| node.kind.enum_body? && node.children.includes?(nested_member.ref) }.not_nil!
    tree.nodes.count { |node| node.children.includes?(nested_body.ref) }.should eq(1)

    measured_values = {
      {"grouped-comparison", "enum GroupedComparison\n  Value = (1 == 2)\nend\n", "ExpressionsParen", "(1 == 2)"},
      {"prefix-if", "enum PrefixIf\n  Value = if true\n    1\n  else\n    2\n  end\nend\n", "If", "if true\n    1\n  else\n    2\n  end"},
      {"prefix-unless", "enum PrefixUnless\n  Value = unless false\n    1\n  else\n    2\n  end\nend\n", "Unless", "unless false\n    1\n  else\n    2\n  end"},
      {"prefix-while", "enum PrefixWhile\n  Value = while false\n    1\n  end\nend\n", "While", "while false\n    1\n  end"},
      {"prefix-until", "enum PrefixUntil\n  Value = until true\n    1\n  end\nend\n", "Until", "until true\n    1\n  end"},
      {"call-brace-block", "enum BraceBlock\n  Value = make_value { 1 }\nend\n", "CallWithBlock", "make_value { 1 }"},
      {"call-do-block", "enum DoBlock\n  Value = make_value do\n    1\n  end\nend\n", "CallWithBlock", "make_value do\n    1\n  end"},
    }
    measured_values.each do |(label, measured_source, expected_kind, expected_value_text)|
      measured_result = enum_method_parse(measured_source)
      measured_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{measured_result.issue.try(&.message)}"
      next unless measured_result.status.complete?
      measured_tree = measured_result.tree.not_nil!
      measured_member = measured_tree.nodes.find(&.kind.enum_member?).not_nil!
      measured_member.children.size.should eq(1), label
      measured_value = measured_tree.resolve(measured_member.children.first)
      measured_value.kind.to_s.should eq(expected_kind), label
      enum_method_text(measured_result, measured_value.span).should eq(expected_value_text), label
      if expected_kind == "ExpressionsParen"
        inner = measured_tree.resolve(measured_value.children.first)
        inner.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        inner.name.should eq("==")
      elsif expected_kind == "CallWithBlock"
        measured_value.children.size.should eq(2), label
        callee = measured_tree.resolve(measured_value.children[0])
        callee.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
        callee.name.should eq("make_value"), label
        block = measured_tree.resolve(measured_value.children[1])
        block.kind.should eq(AdamasV2::SyntaxNodeKind::Block), label
        block.children.size.should eq(1), label
      end
    end

    layout_values = {
      {"horizontal", "enum HorizontalEquals\n  Value   =   1\nend\n", "Value   =   1"},
      {"newline-after-equals", "enum NewlineEquals\n  Value =\n    1\nend\n", "Value =\n    1"},
      {"comment-after-equals", "enum CommentEquals\n  Value = # rhs follows\n    1\nend\n", "Value = # rhs follows\n    1"},
      {"crlf-after-equals", "enum CRLFEquals\r\n  Value =\r\n    1\r\nend\r\n", "Value =\r\n    1"},
    }
    layout_values.each do |(label, layout_source, expected_member_text)|
      layout_result = enum_method_parse(layout_source)
      layout_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{layout_result.issue.try(&.message)}"
      next unless layout_result.status.complete?
      layout_tree = layout_result.tree.not_nil!
      layout_member = layout_tree.nodes.find(&.kind.enum_member?).not_nil!
      enum_method_text(layout_result, layout_member.span).should eq(expected_member_text), label
      layout_member.children.size.should eq(1), label
      layout_value = layout_tree.resolve(layout_member.children.first)
      layout_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
      enum_method_text(layout_result, layout_value.span).should eq("1"), label
    end

    binding_sources = {
      {"root", "x = 7\nenum ScopeProbe\n  Inherited = x\n  Bound = (y = 1)\n  Later = y\nend\ny\n"},
      {"module", "module M\n  enum E\n    A = (y = 1)\n  end\n  y\nend\n"},
    }
    binding_sources.each do |(label, source_with_binding)|
      binding_result = enum_method_parse(source_with_binding)
      binding_result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{binding_result.issue.try(&.message)}"
      binding_tree = binding_result.tree.not_nil!
      binding_enum = binding_tree.nodes.find(&.kind.enum_def?).not_nil!
      binding_body = binding_tree.resolve(binding_enum.children.last)
      binding_members = binding_body.children.map { |reference| binding_tree.resolve(reference) }
      if label == "root"
        inherited_value = binding_tree.resolve(binding_members[0].children.first)
        inherited_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        inherited_value.name.should eq("x")
      end
      grouped_member = binding_members.find { |member| member.name == (label == "root" ? "Bound" : "A") }.not_nil!
      grouped_assignment = binding_tree.resolve(grouped_member.children.first)
      grouped_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen), label
      assignment = binding_tree.resolve(grouped_assignment.children.first)
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign), label
      assignment_target = binding_tree.resolve(assignment.children.first)
      assignment_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      assignment_target.name.should eq("y"), label
      if label == "root"
        later_value = binding_tree.resolve(binding_members[2].children.first)
        later_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        later_value.name.should eq("y")
        external_binding = binding_tree.nodes.find do |node|
          node.kind.var? && node.name == "y" && node.span.start_byte > binding_enum.span.end_byte
        end.not_nil!
        external_binding.name.should eq("y")
      else
        module_node = binding_tree.nodes.find(&.kind.module_def?).not_nil!
        module_body = binding_tree.resolve(module_node.children.last)
        module_body.children.size.should eq(2)
        same_module_binding = binding_tree.resolve(module_body.children.last)
        same_module_binding.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        same_module_binding.name.should eq("y")
      end
    end
  end

  it "rejects a source-owned valued EnumMember detached from its EnumDef" do
    result = enum_method_parse("enum DetachedValue\n  Ready = 1\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    member = enum_method_body(tree).children.map { |ref| tree.resolve(ref) }.first
    member.children.size.should eq(1)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, member.ref, "detached-valued-enum-member") do |node|
        node
      end
    end
    error.message.should eq("valued EnumMember requires a direct source-owned EnumBody/EnumDef owner")
  end

  it "rejects malformed methods, enum boundaries, and unadmitted initializer forms" do
    sources = {
      {"malformed-method", "enum MalformedHeader\n  def broken(value : Int32\n    value\n  end\nend\n"},
      {"missing-method-and-enum-ends", "enum MissingEnd\n  def value\n    1\n  end\n"},
      {"enum-end-cannot-close-template", "enum TruncatedTemplate\n  {% if true %}\n    Hidden = 1\nend\n"},
      {"enum-end-cannot-close-annotation", "enum TruncatedAnnotation\n  @[Tag\nend\n"},
      {"missing-enum-end-after-orphan-annotation", "enum MissingAnnotationEnd\n  @[Orphan]\n"},
      {"missing-separator-after-enum-member", "enum AdjacentMembers\n  A B\nend\n"},
      {"missing-separator-before-enum-annotation", "enum AdjacentAnnotation\n  A @[Tag]\nend\n"},
      {"macro-output-and-annotation-without-separator", "enum MacroAnnotationAdjacency\n  {{ 4 }} @[AfterMacro]\nend\n"},
      {"bare-equality", "enum BareEquality\n  Value = 1 == 2\nend\n"},
      {"bare-comparison", "enum BareComparison\n  Value = 1 < 2\nend\n"},
      {"bare-boolean", "enum BareBoolean\n  Value = true && false\nend\n"},
      {"bare-postfix-if", "enum BarePostfixIf\n  Value = 1 if true\nend\n"},
      {"missing-value", "enum MissingValue\n  Value =\nend\n"},
      {"empty-value-before-semicolon", "enum EmptySemicolon\n  Value = ; 1\nend\n"},
      {"missing-enum-end", "enum MissingEnumEnd\n  Value = 1\n"},
      {"newline-before-equals", "enum NewlineBeforeEquals\n  Value\n    = 1\nend\n"},
      {"comment-before-equals", "enum CommentBeforeEquals\n  Value # lhs comment\n    = 1\nend\n"},
    }
    sources.each do |(label, source)|
      result = enum_method_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end
end
