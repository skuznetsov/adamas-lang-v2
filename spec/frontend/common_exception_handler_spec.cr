require "../spec_helper"

private def common_exception_handler_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-exception-handler-spec", "mem://common-exception-handler/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_exception_handler_tree!(result : AdamasV2::ParseResult) : AdamasV2::SyntaxTree
  issue = result.issue.try do |item|
    "#{item.code}: #{item.message} at #{item.range.start_byte}..#{item.range.end_byte}"
  end
  result.status.should eq(AdamasV2::ParseStatus::Complete), issue
  result.issue.should be_nil
  result.tree.should_not be_nil
  result.tree.not_nil!
end

private def common_exception_handler_source_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_exception_handler_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  expected_changes : Int32 = 1,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  mutation_count = 0
  nodes = tree.nodes.map do |node|
    mutated = yield node
    mutation_count += 1 unless mutated.object_id == node.object_id
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = mutated.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
      mutated.kind,
      mutated.span,
      mutated.name,
      mutated.value,
      children,
      mutated.call_form,
      mutated.name_span,
      mutated.path_is_absolute,
      mutated.is_struct,
      mutated.is_abstract,
      mutated.visibility,
      mutated.end_span,
      mutated.integer_literal,
      mutated.block_parameters,
      mutated.header_span,
      mutated.multi_assignment_layout,
      mutated.external_parameter_name,
      mutated.float_literal
    )
    rebuilt
  end
  if expected_changes == 0
    mutation_count.should eq(0)
  else
    mutation_count.should be >= expected_changes
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def common_exception_handler_method(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  method = tree.nodes.find do |node|
    node.kind.to_s == "MethodDef" && node.name == name
  end.not_nil!
  method.children.size.should eq(2)
  method
end

private def common_exception_handler_method_body(
  tree : AdamasV2::SyntaxTree,
  method : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode
  body = tree.resolve(method.children.last)
  body.kind.to_s.should eq("MethodBody")
  body.children.size.should eq(1)
  handler = tree.resolve(body.children.first)
  handler.kind.to_s.should eq("ExceptionHandler")
  handler.header_span.should be_nil
  handler.end_span.should be_nil
  handler
end

private def common_exception_handler_arm_body(
  tree : AdamasV2::SyntaxTree,
  arm : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode
  arm.kind.to_s.should eq("RescueArm")
  arm.children.should_not be_empty
  first = tree.resolve(arm.children.first)
  body_ref = first.kind.to_s == "RescueTypeList" ? arm.children.last : arm.children.first
  tree.resolve(body_ref)
end

describe "common explicit and implicit exception handlers" do
  it "parses typed, unbound, binder-only, and ordered catch-all rescue arms" do
    source = <<-CR
      class CommonExceptionHandlerProbe
        def typed_unbound
          work
        rescue Fault
          fallback
        end

        def typed_binder
          work
        rescue exception : Socket::Error | IO::Error
          exception
        end

        def binder_only
          work
        rescue exception
          exception
        end

        def ordered
          work
        rescue FirstFault
          first_fallback
        rescue
          catch_all_fallback
        end

        def binder_catchall_last
          work
        rescue FirstFault
          first_fallback
        rescue exception
          exception
        end
      end
      CR

    result = common_exception_handler_parse(source, "arm-shapes")
    tree = common_exception_handler_tree!(result)

    typed_unbound = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "typed_unbound"))
    typed_unbound.children.size.should eq(2)
    unbound_arm = tree.resolve(typed_unbound.children[1])
    unbound_arm.name.should be_nil
    unbound_arm.name_span.should be_nil
    unbound_arm.children.size.should eq(2)
    unbound_types = tree.resolve(unbound_arm.children.first)
    unbound_types.kind.to_s.should eq("RescueTypeList")
    unbound_types.children.size.should eq(1)
    common_exception_handler_source_text(result.revision, tree.resolve(unbound_types.children.first).span).should eq("Fault")
    common_exception_handler_arm_body(tree, unbound_arm).kind.to_s.should eq("Call")

    typed_binder = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "typed_binder"))
    typed_binder.children.size.should eq(2)
    typed_arm = tree.resolve(typed_binder.children[1])
    typed_arm.name.should eq("exception")
    common_exception_handler_source_text(result.revision, typed_arm.name_span.not_nil!).should eq("exception")
    typed_arm.children.size.should eq(2)
    types = tree.resolve(typed_arm.children.first)
    types.kind.to_s.should eq("RescueTypeList")
    types.children.map { |ref| common_exception_handler_source_text(result.revision, tree.resolve(ref).span) }.should eq([
      "Socket::Error",
      "IO::Error",
    ])
    typed_body = common_exception_handler_arm_body(tree, typed_arm)
    typed_body.kind.to_s.should eq("Var")
    typed_body.name.should eq("exception")

    binder_only = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "binder_only"))
    binder_arm = tree.resolve(binder_only.children[1])
    binder_arm.name.should eq("exception")
    common_exception_handler_source_text(result.revision, binder_arm.name_span.not_nil!).should eq("exception")
    binder_arm.children.size.should eq(1)
    binder_body = common_exception_handler_arm_body(tree, binder_arm)
    binder_body.kind.to_s.should eq("Var")
    binder_body.name.should eq("exception")

    ordered = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "ordered"))
    ordered.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "RescueArm", "RescueArm"])
    ordered_arms = ordered.children[1..].map { |ref| tree.resolve(ref) }
    typed = ordered_arms[0]
    catch_all = ordered_arms[1]
    typed.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["RescueTypeList", "Call"])
    catch_all.name.should be_nil
    catch_all.children.size.should eq(1)
    common_exception_handler_arm_body(tree, catch_all).kind.to_s.should eq("Call")

    binder_catchall = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "binder_catchall_last"))
    binder_catchall.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "RescueArm", "RescueArm"])
    typed_last_arms = binder_catchall.children[1..].map { |ref| tree.resolve(ref) }
    typed_last_arms[0].children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["RescueTypeList", "Call"])
    typed_last_arms[1].name.should eq("exception")
    typed_last_arms[1].children.size.should eq(1)
    common_exception_handler_arm_body(tree, typed_last_arms[1]).kind.to_s.should eq("Var")
  end

  it "keeps handler clauses ordered and leaves the method end owned by MethodDef" do
    source = <<-CR
      class CommonExceptionHandlerClauses
        def all_clauses
          work
        rescue exception : Fault
          recover
        else
          succeed
        ensure
          cleanup
        end
      end
      CR

    result = common_exception_handler_parse(source, "all-clauses")
    tree = common_exception_handler_tree!(result)
    method = common_exception_handler_method(tree, "all_clauses")
    handler = common_exception_handler_method_body(tree, method)
    method_body = tree.resolve(method.children.last)
    method_body.kind.to_s.should eq("MethodBody")
    method_body.children.should eq([handler.ref])
    method_body.span.start_byte.should eq(handler.span.start_byte)
    method_body.span.end_byte.should eq(handler.span.end_byte)
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Call",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])

    arm = tree.resolve(handler.children[1])
    arm.name.should eq("exception")
    common_exception_handler_source_text(result.revision, arm.header_span.not_nil!).should start_with("rescue")

    otherwise = tree.resolve(handler.children[2])
    otherwise.children.size.should eq(1)
    common_exception_handler_source_text(result.revision, otherwise.header_span.not_nil!).should eq("else")
    otherwise_body = tree.resolve(otherwise.children.first)
    otherwise_body.kind.to_s.should eq("Call")

    ensure_arm = tree.resolve(handler.children[3])
    ensure_arm.children.size.should eq(1)
    common_exception_handler_source_text(result.revision, ensure_arm.header_span.not_nil!).should eq("ensure")
    tree.resolve(ensure_arm.children.first).kind.to_s.should eq("Call")

    method_end = method.end_span.not_nil!
    common_exception_handler_source_text(result.revision, method_end).should eq("end")
    handler.span.end_byte.should eq(method_end.start_byte)
    method.span.end_byte.should eq(method_end.end_byte)
    handler.end_span.should be_nil
    handler.header_span.should be_nil
  end

  it "composes an ensure-body multi-assignment inside an explicit handler expression slot" do
    source = <<-CR
      class CommonExceptionHandlerExpressionMultiAssignment
        def direct(value)
          @cleanup_left, @cleanup_right = value, value + 1
        end

        def wrapped(value)
          result = begin
            @protected_left, @protected_right = value, value + 1
            work(value)
          rescue Fault
            @rescue_left, @rescue_right = value, value + 1
            recover(value)
          else
            @else_left, @else_right = value, value + 1
            succeed(value)
          ensure
            @cleanup_left, @cleanup_right = value, value + 1
          end
          result
        end
      end
    CR
    result = common_exception_handler_parse(source, "expression-slot-ensure-multi-assignment")
    tree = common_exception_handler_tree!(result)

    direct = common_exception_handler_method(tree, "direct")
    direct_body = tree.resolve(direct.children.last)
    direct_multi = tree.resolve(direct_body.children.first)
    direct_multi.kind.multi_assign?.should be_true
    direct_multi.multi_assignment_layout.not_nil!.target_count.should eq(2)

    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        tree.resolve(node.children.last).kind.exception_handler?
    end.not_nil!
    tree.resolve(assignment.children.first).name.should eq("result")
    handler = tree.resolve(assignment.children.last)
    handler.kind.exception_handler?.should be_true
    common_exception_handler_source_text(result.revision, handler.header_span.not_nil!).should eq("begin")
    common_exception_handler_source_text(result.revision, handler.end_span.not_nil!).should eq("end")
    common_exception_handler_source_text(result.revision, handler.span).should start_with("begin")
    common_exception_handler_source_text(result.revision, handler.span).should end_with("end")
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Expressions",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])

    protected_body = tree.resolve(handler.children.first)
    protected_body.kind.expressions?.should be_true
    protected_body.children.size.should eq(2)
    tree.resolve(protected_body.children.first).kind.multi_assign?.should be_true
    tree.resolve(protected_body.children.last).name.should eq("work")
    rescue_arm = tree.resolve(handler.children[1])
    rescue_body = common_exception_handler_arm_body(tree, rescue_arm)
    rescue_body.kind.expressions?.should be_true
    rescue_body.children.size.should eq(2)
    tree.resolve(rescue_body.children.first).kind.multi_assign?.should be_true
    tree.resolve(rescue_body.children.last).name.should eq("recover")
    else_arm = tree.resolve(handler.children[2])
    else_body = tree.resolve(else_arm.children.first)
    else_body.kind.expressions?.should be_true
    else_body.children.size.should eq(2)
    tree.resolve(else_body.children.first).kind.multi_assign?.should be_true
    tree.resolve(else_body.children.last).name.should eq("succeed")
    ensure_arm = tree.resolve(handler.children[3])
    ensure_body = tree.resolve(ensure_arm.children.first)
    ensure_body.kind.multi_assign?.should be_true
    ensure_body.multi_assignment_layout.not_nil!.target_count.should eq(2)
    ensure_body.children[0...2].map { |ref| tree.resolve(ref).name }.should eq(["@cleanup_left", "@cleanup_right"] of String?)
    common_exception_handler_source_text(result.revision, ensure_body.span)
      .should eq("@cleanup_left, @cleanup_right = value, value + 1")
    common_exception_handler_rebuild_tree(tree, "expression-slot-ensure-multi-assignment-valid-control", expected_changes: 0) do |node|
      node
    end

    direct_body = tree.resolve(direct.children.last)
    direct_body.children.size.should eq(1)
    direct_multi.ref.should_not eq(ensure_body.ref)
    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "multi-assignment-cross-method-transplant", expected_changes: 2) do |node|
        if node.ref == direct_body.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            node.name,
            node.value,
            [ensure_body.ref],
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
        elsif node.ref == ensure_arm.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            node.name,
            node.value,
            [direct_multi.ref],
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
        else
          node
        end
      end
    end
  end

  it "keeps method-tail handler clause bodies as multi-assignment members" do
    source = <<-CR
      class CommonExceptionHandlerMethodTailMultiAssignment
        def recover(value)
          work(value)
        rescue Fault
          @rescue_left, @rescue_right = value, value + 1
          recover(value)
        else
          @else_left, @else_right = value, value + 1
          succeed(value)
        ensure
          @cleanup_left, @cleanup_right = value, value + 1
        end
      end
    CR
    result = common_exception_handler_parse(source, "method-tail-multi-assignment")
    tree = common_exception_handler_tree!(result)
    method = common_exception_handler_method(tree, "recover")
    handler = common_exception_handler_method_body(tree, method)
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Call",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])
    handler.children[1..].each do |arm_ref|
      arm = tree.resolve(arm_ref)
      arm_body = arm.kind.rescue_arm? ? common_exception_handler_arm_body(tree, arm) : tree.resolve(arm.children.first)
      if arm_body.kind.expressions?
        arm_body.children.size.should eq(2)
        tree.resolve(arm_body.children.first).kind.multi_assign?.should be_true
        tree.resolve(arm_body.children.last).kind.call?.should be_true
      else
        arm.kind.exception_ensure_arm?.should be_true
        arm_body.kind.multi_assign?.should be_true
        arm_body.multi_assignment_layout.not_nil!.target_count.should eq(2)
      end
    end
    handler.header_span.should be_nil
    handler.end_span.should be_nil
    common_exception_handler_rebuild_tree(tree, "method-tail-multi-assignment-valid-control", expected_changes: 0) do |node|
      node
    end
  end

  it "preserves empty local body anchors and multi-statement clause boundaries" do
    source = <<-CR
      class CommonExceptionHandlerEmptyBodies
        def empty_protected
        rescue
        end

        def empty_rescue
          work
        rescue Fault
        end

        def empty_else
          work
        rescue Fault
          fallback
        else
        end

        def empty_ensure
          work
        ensure
        end

        def multiple
          before
          work
        rescue Socket::Error | IO::Error
          first_recovery
          second_recovery
        else
          first_success
          second_success
        ensure
          first_cleanup
          second_cleanup
        end
      end
      CR

    result = common_exception_handler_parse(source, "empty-and-multiple")
    tree = common_exception_handler_tree!(result)

    protected_handler = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "empty_protected"))
    empty_protected = tree.resolve(protected_handler.children.first)
    empty_protected.kind.to_s.should eq("Nop")
    empty_protected.span.start_byte.should eq(empty_protected.span.end_byte)
    empty_protected_rescue = tree.resolve(protected_handler.children[1])
    empty_protected_rescue_body = common_exception_handler_arm_body(tree, empty_protected_rescue)
    empty_protected_rescue_body.kind.to_s.should eq("Nop")
    empty_protected_rescue_body.span.start_byte.should eq(empty_protected_rescue_body.span.end_byte)

    empty_rescue = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "empty_rescue"))
    rescue_body = common_exception_handler_arm_body(tree, tree.resolve(empty_rescue.children[1]))
    rescue_body.kind.to_s.should eq("Nop")
    rescue_body.span.start_byte.should eq(rescue_body.span.end_byte)

    empty_else_handler = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "empty_else"))
    empty_else = tree.resolve(empty_else_handler.children.last)
    empty_else.kind.to_s.should eq("ExceptionElseArm")
    empty_else_body = tree.resolve(empty_else.children.first)
    empty_else_body.kind.to_s.should eq("Nop")
    empty_else_body.span.start_byte.should eq(empty_else_body.span.end_byte)

    empty_ensure_handler = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "empty_ensure"))
    empty_ensure = tree.resolve(empty_ensure_handler.children.last)
    empty_ensure.kind.to_s.should eq("ExceptionEnsureArm")
    empty_ensure_body = tree.resolve(empty_ensure.children.first)
    empty_ensure_body.kind.to_s.should eq("Nop")
    empty_ensure_body.span.start_byte.should eq(empty_ensure_body.span.end_byte)

    multiple = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "multiple"))
    multiple.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Expressions",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])
    protected_body = tree.resolve(multiple.children.first)
    protected_body.children.size.should eq(2)
    rescue_body = common_exception_handler_arm_body(tree, tree.resolve(multiple.children[1]))
    rescue_body.kind.to_s.should eq("Expressions")
    rescue_body.children.size.should eq(2)
    else_body = tree.resolve(tree.resolve(multiple.children[2]).children.first)
    else_body.kind.to_s.should eq("Expressions")
    else_body.children.size.should eq(2)
    ensure_body = tree.resolve(tree.resolve(multiple.children[3]).children.first)
    ensure_body.kind.to_s.should eq("Expressions")
    ensure_body.children.size.should eq(2)
  end

  it "admits a typed top-level method-tail handler through FunctionDef" do
    source = <<-CR
      def recover() : Int32
        work
      rescue Fault
        1
      end
      CR

    result = common_exception_handler_parse(source, "typed-top-level-method")
    tree = common_exception_handler_tree!(result)
    handlers = tree.nodes.select { |node| node.kind.to_s == "ExceptionHandler" }
    handlers.size.should eq(1)
    handler = handlers.first
    handler.header_span.should be_nil
    handler.end_span.should be_nil
    method = tree.nodes.find { |node| node.kind.to_s == "FunctionDef" && node.name == "recover" }.not_nil!
    method.children.size.should eq(2)
    body = tree.resolve(method.children.last)
    body.kind.to_s.should eq("FunctionBody")
    body.children.should eq([handler.ref])
    body.span.start_byte.should eq(handler.span.start_byte)
    body.span.end_byte.should eq(handler.span.end_byte)
    method.end_span.should be_nil
    function_text = common_exception_handler_source_text(result.revision, method.span)
    function_text.should eq(source.chomp('\n'))
    function_text.ends_with?("\nend").should be_true
    handler.span.end_byte.should eq(method.span.end_byte - 3)
  end

  it "keeps nested explicit rescue, a following sibling, and the outer method rescue in separate scopes" do
    source = <<-CR
      class NestedSiblingOuterRescue
        def recover
          begin
            work
          rescue InnerError
            inside
          end
          after
        rescue OuterError
          outside
        end
      end
      CR

    result = common_exception_handler_parse(source, "nested-sibling-outer-rescue")
    tree = common_exception_handler_tree!(result)
    outer = common_exception_handler_method_body(tree, common_exception_handler_method(tree, "recover"))
    outer.children.size.should eq(2)

    protected_body = tree.resolve(outer.children.first)
    protected_body.kind.to_s.should eq("Expressions")
    protected_body.children.size.should eq(2)
    inner = tree.resolve(protected_body.children.first)
    inner.kind.to_s.should eq("ExceptionHandler")
    inner.header_span.should_not be_nil
    inner.end_span.should_not be_nil
    common_exception_handler_source_text(result.revision, inner.header_span.not_nil!).should eq("begin")
    common_exception_handler_source_text(result.revision, inner.end_span.not_nil!).should eq("end")
    tree.resolve(protected_body.children.last).name.should eq("after")

    outer_arm = tree.resolve(outer.children.last)
    outer_arm.kind.to_s.should eq("RescueArm")
    outer_arm.children.size.should eq(2)
    outer_types = tree.resolve(outer_arm.children.first)
    outer_types.kind.to_s.should eq("RescueTypeList")
    common_exception_handler_source_text(result.revision, tree.resolve(outer_types.children.first).span).should eq("OuterError")
  end

  it "keeps generic rescue annotations and colon-newline headers unsupported without misclassifying them as syntax errors" do
    generic = common_exception_handler_parse(<<-CR, "generic-rescue-type")
      class GenericRescueType
        def recover
          work
        rescue exception : Generic(Int32)
          fallback
        end
      end
      CR
    generic.status.should eq(AdamasV2::ParseStatus::Unsupported), generic.issue.try(&.message)
    generic.tree.should be_nil
    generic.issue.should_not be_nil

    newline_after_colon = common_exception_handler_parse(<<-CR, "rescue-type-colon-newline")
      class RescueTypeColonNewline
        def recover
          work
        rescue exception :
          Fault
          fallback
        end
      end
      CR
    newline_after_colon.status.should eq(AdamasV2::ParseStatus::Unsupported), newline_after_colon.issue.try(&.message)
    newline_after_colon.tree.should be_nil
    newline_after_colon.issue.should_not be_nil
  end

  it "preserves a capitalized Nil rescue type as an ordered Path alternative" do
    source = <<-CR
      class RescueUppercaseNilUnionProbe
        def run
          begin
            work
          rescue item: Fault::Primary | Nil
            return item
          end
        end
      end
      CR
    result = common_exception_handler_parse(source, "uppercase-nil-rescue-union")
    tree = common_exception_handler_tree!(result)
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "RescueArm"])
    arm = tree.resolve(handler.children.last)
    arm.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["RescueTypeList", "Return"])
    types = tree.resolve(arm.children.first)
    types.children.map { |ref| tree.resolve(ref).kind.path? }.should eq([true, true])
    types.children.map { |ref| common_exception_handler_source_text(result.revision, tree.resolve(ref).span) }.should eq([
      "Fault::Primary",
      "Nil",
    ])
  end

  it "rejects rescue type expressions that Pin does not admit" do
    cases = {
      "typeof"       => "class RescueTypeofProbe\n  def run\n    begin\n      work\n    rescue error: typeof(1)\n      fallback\n    end\n  end\nend\n",
      "self"         => "class RescueSelfProbe\n  def run\n    begin\n      work\n    rescue error: self\n      fallback\n    end\n  end\nend\n",
      "union-typeof" => "class RescueUnionTypeofProbe\n  def run\n    begin\n      work\n    rescue error: Fault | typeof(1)\n      fallback\n    end\n  end\nend\n",
    }
    cases.each do |label, source|
      result = common_exception_handler_parse(source, "rescue-type-syntax-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken), label
      issue.range.validate_for!(result.revision)
      expected_text = case label
                      when "self"
                        "self"
                      else
                        "typeof"
                      end
      String.new(result.revision.bytes[issue.range.start_byte.to_i...issue.range.end_byte.to_i]).should eq(expected_text)
    end
  end

  it "does not mistake a suffix rescue or ensure for a clause out of order" do
    # Crystal reads the first body of each row, and the second one is an error there.
    {
      {"a\nensure\n  b rescue nil", "a\nensure\n  b\nrescue\n  c", "rescue cannot follow else or ensure"},
      {"a\nrescue\n  b rescue nil", "a\nrescue\n  b; rescue\n  c", "a catch-all rescue must be the final rescue arm"},
      {"a\nensure\n  b ensure c", "a\nensure\n  b # c\nensure\n  d", "ensure may appear only once"},
    }.each do |suffix, clause, message|
      unread = common_exception_handler_parse("def q\n  #{suffix}\nend\n", "suffix-handler")
      unread.status.should eq(AdamasV2::ParseStatus::Unsupported), suffix
      unread.issue.not_nil!.message.should match(/\Aa suffix (rescue|ensure) is outside the parser slice\z/)
      refused = common_exception_handler_parse("def q\n  #{clause}\nend\n", "clause-out-of-order")
      {refused.status, refused.issue.not_nil!.message}.should eq({AdamasV2::ParseStatus::Rejected, message})
    end
  end

  it "rejects an unowned bare top-level rescue header" do
    bare_rescue = common_exception_handler_parse("work\nrescue Fault\n  fallback\n", "bare-top-level-rescue")
    bare_rescue.status.should_not eq(AdamasV2::ParseStatus::Complete)
    bare_rescue.tree.should be_nil
  end

  it "keeps literal/comment/symbol keyword decoys outside the handler and preserves following method statements" do
    source = <<-CR
      class CommonExceptionHandlerSourceScope
        def run
          text = "begin rescue Fault else ensure end"
          marker = :rescue
          # rescue Fault else ensure
          begin
            work
          rescue Fault
            recover
          end
          after
        end
      end
      CR

    result = common_exception_handler_parse(source, "literal-decoys-and-following-statement")
    tree = common_exception_handler_tree!(result)
    handlers = tree.nodes.select { |node| node.kind.to_s == "ExceptionHandler" }
    handlers.size.should eq(1)
    handler = handlers.first
    header = handler.header_span.not_nil!
    ending = handler.end_span.not_nil!
    common_exception_handler_source_text(result.revision, header).should eq("begin")
    common_exception_handler_source_text(result.revision, ending).should eq("end")
    handler.span.start_byte.should eq(header.start_byte)
    handler.span.end_byte.should eq(ending.end_byte)

    method = common_exception_handler_method(tree, "run")
    method_body = tree.resolve(method.children.last)
    method_body.kind.to_s.should eq("MethodBody")
    method_body.children.size.should eq(1)
    statements = tree.resolve(method_body.children.first)
    statements.kind.to_s.should eq("Expressions")
    statements.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Assign",
      "Assign",
      "ExceptionHandler",
      "Call",
    ])
    statements.children[2].should eq(handler.ref)
    tree.resolve(statements.children.last).name.should eq("after")
    method_end = method.end_span.not_nil!
    common_exception_handler_source_text(result.revision, method_end).should eq("end")
    handler.span.end_byte.should be < method_end.start_byte
  end

  it "keeps binder-only catch-all rescue last" do
    source = <<-CR
      def invalid() : Int32
        work
      rescue exception
        exception
      rescue Fault
        1
      end
      CR

    result = common_exception_handler_parse(source, "binder-catchall-not-last")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
  end

  it "revalidates rebuilt handler ownership and rejects a method end borrowed as begin end" do
    source = <<-CR
      class CommonExceptionHandlerDelimiterOwner
        def run
          begin
            work
          rescue Fault
            recover
          end
        end
      end
      CR

    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "delimiter-owner"))
    common_exception_handler_rebuild_tree(tree, "delimiter-owner-rebuild-control", expected_changes: 0) { |node| node }

    method = common_exception_handler_method(tree, "run")
    method_end = method.end_span.not_nil!
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    explicit_end = handler.end_span.not_nil!
    common_exception_handler_source_text(tree.revision, explicit_end).should eq("end")
    common_exception_handler_source_text(tree.revision, method_end).should eq("end")
    explicit_end.start_byte.should_not eq(method_end.start_byte)

    # Extend only the body-owned ancestry so the forged handler remains locally
    # contained and ordered. The definition's own end is the only borrowed fact.
    parents = {} of Int32 => Int32
    tree.nodes.each do |parent|
      parent.children.each { |child| parents[child.index.to_i32] = parent.ref.index.to_i32 }
    end
    body_ancestry = [] of Int32
    current = handler.ref.index.to_i32
    loop do
      body_ancestry << current
      parent = parents[current]?
      break unless parent
      break if parent == method.ref.index.to_i32
      current = parent
    end

    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "borrowed-method-end") do |node|
        if body_ancestry.includes?(node.ref.index.to_i32)
          expanded = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, method_end.end_byte)
          ending = node.kind.to_s == "ExceptionHandler" ? method_end : node.end_span
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            expanded,
            node.name,
            node.value,
            node.children,
            node.call_form,
            node.name_span,
            node.path_is_absolute,
            node.is_struct,
            node.is_abstract,
            node.visibility,
            ending,
            node.integer_literal,
            node.block_parameters,
            node.header_span
          )
        else
          node
        end
      end
    end
  end

  it "rejects an implicit handler borrowing its rescue body's nested if end" do
    source = <<-CR
      class CommonExceptionHandlerRescueIfEndDonation
        def recover
          work
        rescue OuterFault
          if ready
            recover
          end
        end
      end
      CR

    result = common_exception_handler_parse(source, "rescue-if-end-donation")
    tree = common_exception_handler_tree!(result)
    method = common_exception_handler_method(tree, "recover")
    method_body = tree.resolve(method.children.last)
    method_body.kind.to_s.should eq("MethodBody")
    method_body.children.size.should eq(1)
    handler = tree.resolve(method_body.children.first)
    handler.kind.to_s.should eq("ExceptionHandler")
    handler.header_span.should be_nil
    handler.end_span.should be_nil
    method_body.span.should eq(handler.span)
    common_exception_handler_rebuild_tree(tree, "rescue-if-end-rebuild-control", expected_changes: 0) { |node| node }

    rescue_arm = tree.resolve(handler.children.last)
    rescue_body = common_exception_handler_arm_body(tree, rescue_arm)
    rescue_body.kind.if?.should be_true
    if_end = rescue_body.end_span.not_nil!
    method_end = method.end_span.not_nil!
    common_exception_handler_source_text(result.revision, if_end).should eq("end")
    common_exception_handler_source_text(result.revision, method_end).should eq("end")
    if_end.start_byte.should be < method_end.start_byte
    handler.span.end_byte.should eq(method_end.start_byte)
    rescue_body.span.end_byte.should eq(if_end.end_byte)

    # Locally preserve the implicit handler/body extent and ordinary parent
    # containment, but truncate both at the nested If's own end token. Only the
    # method definition owns the later closing `end` for this handler.
    borrowed_span = AdamasV2::SourceSpan.new(tree.revision, handler.span.start_byte, if_end.end_byte)
    (borrowed_span.end_byte < handler.span.end_byte).should be_true
    error = expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "borrowed-rescue-if-end", expected_changes: 2) do |node|
        if node.ref == handler.ref || node.ref == method_body.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            borrowed_span,
            node.name,
            node.value,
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
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("exception handler requires exact source-owned delimiters and body regions")
    error.message.not_nil!.should contain("unadmitted")
  end

  it "does not let an ordinary MethodBody borrow MethodDef's closing end" do
    source = <<-CR
      class CommonExceptionHandlerOrdinaryMethodBody
        def run
          work
        end
      end
      CR

    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "ordinary-method-body-end"))
    method = common_exception_handler_method(tree, "run")
    method_end = method.end_span.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.to_s.should eq("MethodBody")
    body.children.size.should eq(1)
    body.span.end_byte.should be < method_end.end_byte

    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "ordinary-method-body-borrows-end") do |node|
        if node.ref == body.ref
          expanded = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, method_end.end_byte)
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            expanded,
            node.name,
            node.value,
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
        else
          node
        end
      end
    end
  end

  it "does not let an ordinary FunctionBody borrow FunctionDef's closing end" do
    source = <<-CR
      def plain() : Int32
        1
      end
      CR

    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "ordinary-function-body-end"))
    function = tree.nodes.find { |node| node.kind.to_s == "FunctionDef" && node.name == "plain" }.not_nil!
    function.children.size.should eq(2)
    body = tree.resolve(function.children.last)
    body.kind.to_s.should eq("FunctionBody")
    body.children.size.should eq(1)
    body.span.end_byte.should be < function.span.end_byte

    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "ordinary-function-body-borrows-end") do |node|
        if node.ref == body.ref
          expanded = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, function.span.end_byte)
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            expanded,
            node.name,
            node.value,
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
        else
          node
        end
      end
    end
  end

  it "does not admit handler clauses as ordinary Expressions children" do
    source = <<-CR
      class CommonExceptionHandlerClauseAuthority
        def run
          begin
            work
          rescue Fault
            recover
          else
            succeed
          ensure
            cleanup
          end
        end
      end
      CR

    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "clause-authority"))
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    children = handler.children.map { |ref| tree.resolve(ref) }
    children.map(&.kind.to_s).should eq([
      "Call",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])
    expressions_span = AdamasV2::SourceSpan.new(
      tree.revision,
      children.first.span.start_byte,
      children.last.span.end_byte
    )

    # Keep all real clause wrappers and their source spans, but remove the
    # handler node that grants them source ownership. The clause keywords are
    # not expression-statement separators, so an Expressions parent cannot
    # inherit that authority.
    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "clauses-under-expressions") do |node|
        if node.ref == handler.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Expressions,
            expressions_span,
            nil,
            nil,
            node.children,
            nil,
            nil,
            false,
            false,
            false,
            nil,
            nil,
            nil,
            [] of AdamasV2::BlockParameterMetadata,
            nil
          )
        else
          node
        end
      end
    end
  end

  it "rejects an empty protected-body Nop moved onto the begin header" do
    source = <<-CR
      class CommonExceptionHandlerEmptyAnchor
        def run
          begin
          rescue Fault
          end
        end
      end
      CR

    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "empty-anchor"))
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    protected_body = tree.resolve(handler.children.first)
    protected_body.kind.to_s.should eq("Nop")
    protected_body.span.start_byte.should eq(protected_body.span.end_byte)

    header = handler.header_span.not_nil!
    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "nop-on-begin-header") do |node|
        if node.ref == protected_body.ref
          misplaced = AdamasV2::SourceSpan.new(tree.revision, header.start_byte, header.start_byte)
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            misplaced,
            node.name,
            node.value,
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
        else
          node
        end
      end
    end
  end

  it "rejects reordered else and ensure clause wrappers in a rebuilt tree" do
    source = <<-CR
      class CommonExceptionHandlerClauseOrder
        def run
          begin
            work
          rescue Fault
            recover
          else
            succeed
          ensure
            cleanup
          end
        end
      end
      CR

    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "clause-order"))
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "Call",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])

    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "reordered-handler-clauses") do |node|
        if node.ref == handler.ref
          children = node.children
          reordered = [children[0], children[1], children[3], children[2]]
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            node.name,
            node.value,
            reordered,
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
        else
          node
        end
      end
    end
  end

  it "keeps method-tail clauses outside a nested if/else and then clause" do
    source = <<-CR
      class NominalIfThenOuterClauses
        def recover
          if condition
            work
          else
            alternate
          end
        rescue Error
          fallback
        else
          success
        ensure
          cleanup
        end
      end
      CR
    result = common_exception_handler_parse(source, "nested-if-then-outer-clauses")
    tree = common_exception_handler_tree!(result)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "recover" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.method_body?.should be_true
    method_body.children.size.should eq(1)
    handler = tree.resolve(method_body.children.first)
    handler.kind.to_s.should eq("ExceptionHandler")
    handler.header_span.should be_nil
    handler.end_span.should be_nil
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "If",
      "RescueArm",
      "ExceptionElseArm",
      "ExceptionEnsureArm",
    ])
    if_node = tree.resolve(handler.children.first)
    common_exception_handler_source_text(result.revision, if_node.span).should eq(
      "if condition\n      work\n    else\n      alternate\n    end"
    )
  end

  it "keeps an explicit nested begin handler separate from the method-tail handler" do
    source = <<-CR
      class NominalExplicitThenOuterRescue
        def recover
          begin
            work
          rescue InnerError
            inside
          end
        rescue OuterError
          outside
        end
      end
      CR
    result = common_exception_handler_parse(source, "nested-explicit-begin-and-method-tail")
    tree = common_exception_handler_tree!(result)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "recover" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.children.size.should eq(1)
    outer = tree.resolve(method_body.children.first)
    outer.kind.to_s.should eq("ExceptionHandler")
    outer.header_span.should be_nil
    outer.end_span.should be_nil
    inner = tree.resolve(outer.children.first)
    inner.kind.to_s.should eq("ExceptionHandler")
    common_exception_handler_source_text(result.revision, inner.header_span.not_nil!).should eq("begin")
    common_exception_handler_source_text(result.revision, inner.end_span.not_nil!).should eq("end")
    inner.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "RescueArm"])
    outer.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["ExceptionHandler", "RescueArm"])
    tree.nodes.count { |node| node.kind.to_s == "ExceptionHandler" }.should eq(2)
  end

  it "authenticates typed rescue-binder reads in an implicit do-block handler" do
    source = <<-CR
      class CommonExceptionHandlerDoBlockBinder
        def run
          consume do |item|
            work(item)
          rescue error : Exception
            recover(error, item)
          end
        end
      end
      CR
    tree = common_exception_handler_tree!(common_exception_handler_parse(source, "do-block-binder"))
    tree.nodes.count { |node| node.kind.to_s == "ExceptionHandler" }.should eq(1)
    binder_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "error"
    end.not_nil!
    common_exception_handler_source_text(tree.revision, binder_read.span).should eq("error")

    common_exception_handler_rebuild_tree(tree, "do-block-binder-valid-control", expected_changes: 0) do |node|
      node
    end

    expect_raises(ArgumentError) do
      common_exception_handler_rebuild_tree(tree, "do-block-binder-read-as-call") do |node|
        if node.ref == binder_read.ref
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
  end
end
