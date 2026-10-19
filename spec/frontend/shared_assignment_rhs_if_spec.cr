require "../spec_helper"

private def shared_assignment_rhs_if_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("shared-assignment-rhs-if-#{label}", "mem://shared-assignment-rhs-if/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def shared_assignment_rhs_if_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def shared_assignment_rhs_if_method(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.method_def? && node.name == name }.not_nil!
end

private def shared_assignment_rhs_if_assert_signature!(
  result : AdamasV2::ParseResult,
  method_name : String,
  parameter_names : Array(String),
  result_type_text : String?,
  receiver : Bool = false,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  method = shared_assignment_rhs_if_method(tree, method_name)
  signature = method.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_signature?).not_nil!
  method_children = method.children.map { |ref| tree.resolve(ref) }
  method_children.any?(&.kind.method_self_receiver?).should eq(receiver)

  parameters = signature.children.map { |ref| tree.resolve(ref) }.select(&.kind.method_parameter?)
  parameters.map { |parameter| parameter.name.not_nil! }.should eq(parameter_names)
  if expected_result = result_type_text
    result_type = tree.resolve(signature.children.last)
    shared_assignment_rhs_if_text(result, result_type.span).should eq(expected_result)
  else
    signature.children.size.should eq(parameters.size)
  end
  method
end

private def shared_assignment_rhs_if_assert_value!(
  result : AdamasV2::ParseResult,
  target_name : String,
  condition_name : String,
  then_text : String,
  then_kind : String,
  else_text : String,
  else_kind : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  assignments = tree.nodes.select do |node|
    next false unless node.kind.assign? && node.children.size == 2

    target = tree.resolve(node.children.first)
    value = tree.resolve(node.children.last)
    target.kind.var? && target.name == target_name && value.kind.if?
  end
  assignments.size.should eq(1), target_name
  assignment = assignments.first
  target = tree.resolve(assignment.children.first)
  target.kind.var?.should be_true
  target.name.should eq(target_name)

  conditional = tree.resolve(assignment.children.last)
  conditional.children.size.should eq(3)
  tree.assignment_rhs_if_member?(conditional.ref).should be_true
  condition, then_value, else_value = conditional.children.map { |ref| tree.resolve(ref) }
  condition.kind.var?.should be_true
  condition.name.should eq(condition_name)
  then_value.kind.to_s.should eq(then_kind)
  else_value.kind.to_s.should eq(else_kind)
  then_value.kind.expressions?.should be_false
  else_value.kind.expressions?.should be_false
  shared_assignment_rhs_if_text(result, then_value.span).should eq(then_text)
  shared_assignment_rhs_if_text(result, else_value.span).should eq(else_text)
  shared_assignment_rhs_if_text(result, conditional.span).should start_with("if #{condition_name}")
  shared_assignment_rhs_if_text(result, conditional.span).should end_with("end")
  conditional.end_span.should_not be_nil
  shared_assignment_rhs_if_text(result, conditional.end_span.not_nil!).should eq("end")
  shared_assignment_rhs_if_text(result, assignment.span).should start_with("#{target_name} = if #{condition_name}")
  conditional
end

private def shared_assignment_rhs_if_complete(source : String, label : String) : AdamasV2::ParseResult
  result = shared_assignment_rhs_if_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  result.tree.should_not be_nil
  result.root.should_not be_nil
  result
end

describe "shared assignment RHS prefix If publication" do
  it "publishes receiver-free Array-returning methods in both class and module bodies" do
    source = <<-CRYSTAL
      class ClassArrayAssignment
        def discover(flag : Bool, files : Array(Int32)) : Array(Int32)
          class_refs = if flag
            files
          else
            [] of Int32
          end
          class_refs
        end
      end

      module ModuleArrayAssignment
        def discover_module(flag : Bool, files : Array(Int32)) : Array(Int32)
          module_refs = if flag
            files
          else
            [] of Int32
          end
          module_refs
        end
      end
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "class-module-receiver-free")
    tree = result.tree.not_nil!

    {"discover", "discover_module"}.each do |name|
      method = shared_assignment_rhs_if_assert_signature!(result, name, ["flag", "files"], "Array(Int32)")
      signature = method.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_signature?).not_nil!
      result_type = tree.resolve(signature.children.last)
      result_type.kind.generic_type?.should be_true
      result_type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
      target_name = name == "discover" ? "class_refs" : "module_refs"
      value_if = shared_assignment_rhs_if_assert_value!(
        result, target_name, "flag", "files", "Var", "[] of Int32", "ArrayLiteral"
      )
      value_if.span.validate_for!(result.revision)
    end

    class_owner = tree.nodes.find(&.kind.class_def?).not_nil!
    class_body = tree.resolve(class_owner.children.last)
    class_body.children.should contain(shared_assignment_rhs_if_method(tree, "discover").ref)
    module_owner = tree.nodes.find(&.kind.module_def?).not_nil!
    module_body = tree.resolve(module_owner.children.last)
    module_body.children.should contain(shared_assignment_rhs_if_method(tree, "discover_module").ref)
  end

  it "publishes a self receiver method with a recursive generic result and bound parameter reads" do
    source = <<-CRYSTAL
      class SelfGenericArrayAssignment
        def self.discover(flag : Bool, files : Array(Int32)) : Array(Int32)
          refs = if flag
            files
          else
            [] of Int32
          end
          refs
        end
      end
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "self-generic-result")
    tree = result.tree.not_nil!
    method = shared_assignment_rhs_if_assert_signature!(
      result, "discover", ["flag", "files"], "Array(Int32)", receiver: true
    )
    tree.resolve(method.children.first).kind.method_self_receiver?.should be_true
    conditional = shared_assignment_rhs_if_assert_value!(
      result, "refs", "flag", "files", "Var", "[] of Int32", "ArrayLiteral"
    )
    condition = tree.resolve(conditional.children.first)
    signature = method.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_signature?).not_nil!
    signature_parameter_names = signature.children.map { |ref| tree.resolve(ref) }
      .select(&.kind.method_parameter?).map { |parameter| parameter.name.not_nil! }
    signature_parameter_names.should contain(condition.name.not_nil!)
  end

  it "keeps the same assignment shape beneath private and protected wrappers" do
    source = <<-CRYSTAL
      class VisibilityAssignment
        private def hidden(flag : Bool) : Int32
          hidden_value = if flag
            1
          else
            2
          end
        end

        protected def visible(flag : Bool) : Int32
          protected_value = if flag
            3
          else
            4
          end
        end
      end
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "visibility-wrappers")
    tree = result.tree.not_nil!

    {"hidden" => {"hidden_value", "1", "2", "private"}, "visible" => {"protected_value", "3", "4", "protected"}}.each do |method_name, row|
      target, then_text, else_text, visibility = row
      method = shared_assignment_rhs_if_assert_signature!(result, method_name, ["flag"], "Int32")
      wrapper = tree.nodes.find do |node|
        node.kind.visibility_modifier? && node.children == [method.ref]
      end.not_nil!
      wrapper.visibility.to_s.downcase.should eq(visibility)
      tree.resolve(wrapper.children.first).ref.should eq(method.ref)
      shared_assignment_rhs_if_assert_value!(
        result, target, "flag", then_text, "NumberLiteral", else_text, "NumberLiteral"
      )
    end
  end

  it "publishes a nested assignment value If within an existing method-control body" do
    source = <<-CRYSTAL
      class NestedControlAssignment
        def choose(nested : Bool, flag : Bool) : Int32
          if nested
            selected = if flag
              1
            else
              2
            end
          else
            3
          end
        end
      end
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "method-control-nesting")
    tree = result.tree.not_nil!
    shared_assignment_rhs_if_assert_signature!(result, "choose", ["nested", "flag"], "Int32")
    conditional = shared_assignment_rhs_if_assert_value!(
      result, "selected", "flag", "1", "NumberLiteral", "2", "NumberLiteral"
    )

    outer = tree.nodes.find do |node|
      node.kind.if? && shared_assignment_rhs_if_text(result, node.span).starts_with?("if nested")
    end.not_nil!
    outer.children.size.should eq(3)
    tree.resolve(outer.children.first).name.should eq("nested")
    outer_then = tree.resolve(outer.children[1])
    outer_then.kind.assign?.should be_true
    outer_then.children.last.should eq(conditional.ref)
    tree.resolve(outer.children.last).integer_literal.not_nil!.value.should eq(3_i64)
  end

  it "publishes a bound callback parameter read inside an assignment value If" do
    source = <<-CRYSTAL
      class CallbackAssignment
        def each_value(items : Array(Int32), flag : Bool) : Int32
          items.each do |item|
            selected = if flag
              item
            else
              0
            end
          end
          0
        end
      end
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "callback-body-assignment")
    tree = result.tree.not_nil!
    shared_assignment_rhs_if_assert_signature!(result, "each_value", ["items", "flag"], "Int32")
    conditional = shared_assignment_rhs_if_assert_value!(
      result, "selected", "flag", "item", "Var", "0", "NumberLiteral"
    )
    tree.resolve(conditional.children[1]).name.should eq("item")

    call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call_with_block.children.size.should eq(2)
    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("each")
    block = tree.resolve(call_with_block.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    block.end_span.should_not be_nil
    shared_assignment_rhs_if_text(result, block.end_span.not_nil!).should eq("end")
  end

  it "publishes a direct Proc statement whose body contains an assignment value If" do
    source = <<-CRYSTAL
      class ProcAssignment
        def choose(seed : Int32)
          ->(flag : Bool) {
            selected = if flag
              1
            else
              2
            end
            selected
          }
        end
      end
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "direct-proc-assignment")
    tree = result.tree.not_nil!
    method = shared_assignment_rhs_if_assert_signature!(result, "choose", ["seed"], nil)
    method_body = tree.resolve(method.children.last)
    method_body.children.size.should eq(1)
    proc_literal = tree.resolve(method_body.children.first)
    proc_literal.kind.proc_literal?.should be_true
    proc_literal.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody",
    ])
    parameter = tree.resolve(proc_literal.children[1])
    parameter.name.should eq("flag")
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(2)
    body_assignment = tree.resolve(body.children.first)
    body_assignment.kind.assign?.should be_true
    body_assignment.children.last.should eq(
      shared_assignment_rhs_if_assert_value!(
        result, "selected", "flag", "1", "NumberLiteral", "2", "NumberLiteral"
      ).ref
    )
    tree.resolve(body.children.last).name.should eq("selected")
  end

  it "publishes an assignment value If inside a top-level Proc body" do
    source = <<-CRYSTAL
      ->(flag : Bool) {
        selected = if flag
          1
        else
          2
        end
      }
      CRYSTAL
    result = shared_assignment_rhs_if_complete(source, "top-level-proc-body")
    tree = result.tree.not_nil!

    proc_literal = tree.resolve(result.root.not_nil!)
    proc_literal.kind.proc_literal?.should be_true
    proc_literal.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody",
    ])
    parameter = tree.resolve(proc_literal.children[1])
    parameter.name.should eq("flag")
    body = tree.resolve(proc_literal.children.last)
    body.children.size.should eq(1)
    body_assignment = tree.resolve(body.children.first)
    body_assignment.kind.assign?.should be_true
    body_assignment.children.last.should eq(
      shared_assignment_rhs_if_assert_value!(
        result, "selected", "flag", "1", "NumberLiteral", "2", "NumberLiteral"
      ).ref
    )
  end

  it "keeps a strict Proc local initializer from reading its own If-assigned value" do
    source = <<-CRYSTAL
      ->(flag : Bool) {
        value = if flag
          value
        else
          1
        end
      }
      CRYSTAL
    result = shared_assignment_rhs_if_parse(source, "proc-self-read")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    issue.message.should eq("value is read before initialization")
    read_start = source.index("    value\n").not_nil! + "    ".bytesize
    span = issue.range.as(AdamasV2::SourceSpan)
    span.start_byte.should eq(read_start.to_i64)
    span.end_byte.should eq(read_start.to_i64 + "value".bytesize.to_i64)
    shared_assignment_rhs_if_text(result, span).should eq("value")
    result.tree.should be_nil
    result.root.should be_nil
  end
end
