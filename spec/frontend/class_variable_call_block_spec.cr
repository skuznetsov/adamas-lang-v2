require "../spec_helper"
require "digest/sha256"

private def class_variable_call_block_parse(source : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("class-variable-call-block", "mem://class-variable-call-block/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def class_variable_call_block_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = class_variable_call_block_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should_not be_nil
  result
end

private def class_variable_call_block_unsupported!(source : String, label : String) : Nil
  result = class_variable_call_block_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def class_variable_call_block_unsupported_at_do!(source : String, label : String) : Nil
  result = class_variable_call_block_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  do_start = source.index("loop do").not_nil! + "loop ".bytesize
  issue.range.start_byte.should eq(do_start)
  issue.range.end_byte.should eq(do_start + "do".bytesize)
  String.new(result.revision.bytes[issue.range.start_byte.to_i...issue.range.end_byte.to_i]).should eq("do")
end

private def class_variable_call_block_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan | AdamasV2::RawByteRange) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def class_variable_call_block_assert_write_shape!(
  result : AdamasV2::ParseResult,
  source : String,
  target_name : String,
  operator : String,
  value_spelling : String,
  parent_kind : AdamasV2::SyntaxNodeKind,
  parent_slot : Int32,
  outer_local : String? = nil,
) : Nil
  tree = result.tree.not_nil!
  write = tree.nodes.find(&.kind.op_assign?).not_nil!
  write.name.should eq(operator)
  write.children.size.should eq(2)
  class_variable = tree.resolve(write.children.first)
  class_variable.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
  class_variable.name.should eq(target_name)
  value = tree.resolve(write.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  class_variable_call_block_text(result.revision, value.span).should eq(value_spelling)
  class_variable_call_block_text(result.revision, write.span).should eq("#{target_name} #{operator}= #{value_spelling}")
  class_variable_call_block_text(result.revision, write.name_span.not_nil!).should eq("#{operator}=")
  write_start = source.index("#{target_name} #{operator}= #{value_spelling}").not_nil!
  write.span.start_byte.should eq(write_start)
  value.span.start_byte.should eq(write_start + target_name.bytesize + operator.bytesize + 3)
  write.name_span.not_nil!.start_byte.should eq(write_start + target_name.bytesize + 1)
  write.name_span.not_nil!.end_byte.should eq(write.name_span.not_nil!.start_byte + operator.bytesize + 1)

  parent = tree.nodes.find { |node| node.children.includes?(write.ref) }.not_nil!
  parent.kind.should eq(parent_kind)
  parent.children[parent_slot].should eq(write.ref)
  if parent.kind.assign?
    parent.children.size.should eq(2)
    target = tree.resolve(parent.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  block = if parent.kind.block?
            parent
          else
            tree.nodes.find { |node| node.kind.block? && node.children.includes?(parent.ref) }.not_nil!
          end
  call_with_block = tree.nodes.find do |node|
    node.kind.call_with_block? && node.children.size == 2 && node.children.last == block.ref
  end.not_nil!
  call_with_block.children.size.should eq(2)
  call_with_block.children.last.should eq(block.ref)
  call = tree.resolve(call_with_block.children.first)
  call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  call.name.should eq("synchronize")
  call.call_form.should eq(AdamasV2::CallForm::Receiver)
  class_variable_call_block_text(result.revision, call.name_span.not_nil!).should eq("synchronize")
  class_variable_call_block_text(result.revision, block.end_span.not_nil!).should eq("end")
  block.end_span.not_nil!.end_byte.should eq(block.span.end_byte)
  block.end_span.not_nil!.start_byte.should eq(block.span.end_byte - 3)

  if name = outer_local
    outer_assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        tree.resolve(node.children.first).kind.var? &&
        tree.resolve(node.children.first).name == name &&
        tree.resolve(node.children.last).kind.call_with_block?
    end.not_nil!
    outer_target = tree.resolve(outer_assignment.children.first)
    outer_target.name.should eq(name)
    outer_call_with_block = tree.resolve(outer_assignment.children.last)
    outer_call_with_block.children.size.should eq(2)
    tree.resolve(outer_call_with_block.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  end
end

private def class_variable_call_block_assert_implicit_do_shape!(
  result : AdamasV2::ParseResult,
  multi_statement_body : Bool,
  receiver_bearing : Bool = false,
) : Nil
  tree = result.tree.not_nil!
  tree.nodes.count(&.kind.call_with_block?).should eq(1)
  call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
  call = tree.resolve(call_with_block.children.first)
  block = tree.resolve(call_with_block.children.last)

  call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  call.call_form.should eq(AdamasV2::CallForm::Implicit)
  call.name.should eq("loop")
  call.children.should be_empty
  call.name_span.should eq(call.span)
  class_variable_call_block_text(result.revision, call.span).should eq("loop")
  class_variable_call_block_text(result.revision, block.end_span.not_nil!).should eq("end")
  call_with_block.span.start_byte.should eq(call.span.start_byte)
  call_with_block.span.end_byte.should eq(block.span.end_byte)

  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method.children.size.should eq(receiver_bearing ? 3 : 2)
  body_slot = if receiver_bearing
                tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
                tree.resolve(method.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
                2
              else
                tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
                1
              end
  method_body = tree.resolve(method.children[body_slot])
  method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  method_body.children.size.should eq(1)
  body_statement = tree.resolve(method_body.children.first)
  if multi_statement_body
    body_statement.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    body_statement.children.size.should eq(2)
    body_statement.children.last.should eq(call_with_block.ref)
  else
    body_statement.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    body_statement.ref.should eq(call_with_block.ref)
  end
end

describe "class-variable compound assignment in receiver-call blocks" do
  it "admits the measured ordinal outer local initializer with exact write and suffix spans" do
    source = "class A\n def f\n  ordinal = @@mutex.synchronize do\n   @@next_ordinal += 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "source_revision_outer_local_block_rhs")
    class_variable_call_block_assert_write_shape!(result, source, "@@next_ordinal", "+", "1_u64", AdamasV2::SyntaxNodeKind::Block, 0, "ordinal")
  end

  it "admits the measured nonce outer local initializer" do
    source = "class A\n def f\n  nonce = @@mutex.synchronize do\n   @@next_nonce += 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "scalar_ir_outer_local_block_rhs")
    class_variable_call_block_assert_write_shape!(result, source, "@@next_nonce", "+", "1_u64", AdamasV2::SyntaxNodeKind::Block, 0, "nonce")
  end

  it "admits a direct plus assignment in the receiver block" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   @@counter += 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "direct plus assignment")
    class_variable_call_block_assert_write_shape!(result, source, "@@counter", "+", "1_u64", AdamasV2::SyntaxNodeKind::Block, 0)
  end

  it "admits a direct minus assignment in the receiver block" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   @@counter -= 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "block_body_minus")
    class_variable_call_block_assert_write_shape!(result, source, "@@counter", "-", "1_u64", AdamasV2::SyntaxNodeKind::Block, 0)
  end

  it "admits a direct star assignment in the receiver block" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   @@counter *= 2_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "block_body_star")
    class_variable_call_block_assert_write_shape!(result, source, "@@counter", "*", "2_u64", AdamasV2::SyntaxNodeKind::Block, 0)
  end

  it "admits exactly one block-local initializer around the compound assignment" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   value = @@counter += 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "block_local_initializer_rhs")
    class_variable_call_block_assert_write_shape!(result, source, "@@counter", "+", "1_u64", AdamasV2::SyntaxNodeKind::Assign, 1)
  end

  it "admits a nested receiver-call block with a bare inner statement" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   @@mutex.synchronize do\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "nested_receiver_call_block")
    class_variable_call_block_assert_write_shape!(result, source, "@@counter", "+", "1_u64", AdamasV2::SyntaxNodeKind::Block, 0)
    result.tree.not_nil!.nodes.count(&.kind.call_with_block?).should eq(2)
  end

  it "admits a nested receiver-call block with one inner local initializer" do
    source = "class A\n def f\n  result = @@mutex.synchronize do\n   inner = @@mutex.synchronize do\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "nested local receiver-call block")
    class_variable_call_block_assert_write_shape!(result, source, "@@counter", "+", "1_u64", AdamasV2::SyntaxNodeKind::Block, 0, "result")
    result.tree.not_nil!.nodes.count(&.kind.call_with_block?).should eq(2)
    result.tree.not_nil!.nodes.count(&.kind.assign?).should eq(2)
  end

  it "admits the same call-block corridor in a class receiver method" do
    source = "class A\n def self.f : Int32\n  result = @@mutex.synchronize do\n   @@counter += 1_u64\n  end\n end\nend\n"
    class_variable_call_block_complete!(source, "class receiver method")
  end

  it "admits the same call-block corridor in a module receiver method" do
    source = "module A\n def self.f : Int32\n  result = @@mutex.synchronize do\n   @@counter += 1_u64\n  end\n end\nend\n"
    class_variable_call_block_complete!(source, "module receiver method")
  end

  it "allows an outer private class without wrapping its direct method owner" do
    source = "private class A\n def f\n  result = @@mutex.synchronize do\n   @@counter += 1_u64\n  end\n end\nend\n"
    class_variable_call_block_complete!(source, "outer private class")
  end

  it "admits the call-block statement beneath the existing MethodBody Expressions wrapper" do
    source = "class A\n def f\n  2\n  @@mutex.synchronize do\n   @@counter += 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "MethodBody Expressions call-block")
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    body = tree.resolve(method.children.last)
    body.children.size.should eq(1)
    expressions = tree.resolve(body.children.first)
    expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    expressions.children.size.should eq(2)
    tree.resolve(expressions.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
  end

  it "keeps a direct MethodBody class-variable write as an existing control" do
    direct_method = class_variable_call_block_parse("class A\n def f\n  @@counter += 1_u64\n end\nend\n")
    direct_method.status.should eq(AdamasV2::ParseStatus::Complete)
  end

  it "keeps a direct MethodBody local initializer as an existing control" do
    local_method = class_variable_call_block_parse("class A\n def f\n  value = @@counter += 1_u64\n end\nend\n")
    local_method.status.should eq(AdamasV2::ParseStatus::Complete)
  end

  it "keeps a direct nominal class-variable write as an existing control" do
    nominal = class_variable_call_block_parse("class A\n @@counter += 1_u64\nend\n")
    nominal.status.should eq(AdamasV2::ParseStatus::Complete)
  end

  it "keeps an OpAssign in a receiver call argument outside the block statement corridor" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   consume(@@counter += 1_u64)\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "call argument")
  end

  it "keeps an OpAssign in an if body outside the block statement corridor" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   if true\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "if body")
  end

  it "keeps an OpAssign in an unless body outside the block statement corridor" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   unless false\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "unless body")
  end

  it "keeps a receiver-call block nested under an if body outside the corridor" do
    source = "class A\n def f\n  if true\n   @@mutex.synchronize do\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "call-block under if")
  end

  it "keeps a receiver-call block nested under an unless body outside the corridor" do
    source = "class A\n def f\n  unless false\n   @@mutex.synchronize do\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "call-block under unless")
  end

  it "keeps an OpAssign in an ordinary parenthesized expression outside statement entry" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   (@@counter += 1_u64)\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "parenthesized expression")
  end

  it "publishes a plain class-variable assignment inside an admitted receiver block" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   @@counter = 1_u64\n  end\n end\nend\n"
    result = class_variable_call_block_complete!(source, "plain-class-variable-assignment")
    tree = result.tree.not_nil!

    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    call_with_block = tree.resolve(method_body.children.first)
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(call_with_block.children.first)
    block = tree.resolve(call_with_block.children.last)
    call.name.should eq("synchronize")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    receiver.name.should eq("@@mutex")

    assignment = tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@counter")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt64)
    class_variable_call_block_text(result.revision, target.span).should eq("@@counter")
    class_variable_call_block_text(result.revision, value.span).should eq("1_u64")
    class_variable_call_block_text(result.revision, assignment.span).should eq("@@counter = 1_u64")
    class_variable_call_block_text(result.revision, call_with_block.span).should eq("@@mutex.synchronize do\n   @@counter = 1_u64\n  end")
  end

  it "keeps a visibility-wrapped method outside the direct nominal method endpoint" do
    source = "class A\n private def f\n  @@mutex.synchronize do\n   @@counter += 1_u64\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "visibility-wrapped method")
  end

  it "keeps a top-level receiver-call block outside the nominal method grammar" do
    source = "@@mutex.synchronize do\n @@counter += 1_u64\nend\n"
    class_variable_call_block_unsupported!(source, "top-level call block")
  end

  it "keeps a nested method definition tree-free inside a call block" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   def inner\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    class_variable_call_block_unsupported!(source, "nested method definition")
  end

  it "rejects a nested class definition inside a method-owned call block" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   class B\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    result = class_variable_call_block_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    class_start = source.index("class B").not_nil!.to_i64
    issue.range.start_byte.should eq(class_start)
    issue.range.end_byte.should eq(class_start + "class".bytesize)
    class_variable_call_block_text(result.revision, issue.range).should eq("class")
  end

  it "refuses the end keyword as a compound-assignment call operand" do
    source = "class A\n def f\n  @@mutex.synchronize do\n   @@counter +=\n  end\n end\nend\n"
    result = class_variable_call_block_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end_start = source.index("end", source.index("@@counter +=").not_nil!).not_nil!.to_i64
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(end_start)
    range.end_byte.should eq(end_start + 3)
  end

  it "rejects a truly missing compound-assignment operand at end of file" do
    source = "class A\n def f\n  @@counter +="
    result = class_variable_call_block_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "preserves self-initialization when a block reads an outer name before its assignment" do
    source = "class A\n def f\n  value = @@mutex.synchronize do\n   value\n  end\n end\nend\n"
    result = class_variable_call_block_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps a block-local binding from leaking to a later method-body initializer" do
    source = "class A\n def f\n  result = @@mutex.synchronize do\n   local = 1_u64\n  end\n  local = local\n end\nend\n"
    result = class_variable_call_block_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps the existing parser budget defaults" do
    defaults = AdamasV2::ParseBudget.new
    defaults.max_nesting.should eq(128)
    defaults.max_nodes.should eq(100_000)
    defaults.max_ast_depth.should eq(256)
  end

  it "fails closed at the existing nesting budget for nested call-blocks" do
    nested = "class A\n def f\n  @@mutex.synchronize do\n   @@mutex.synchronize do\n    @@counter += 1_u64\n   end\n  end\n end\nend\n"
    limited = class_variable_call_block_parse(nested, AdamasV2::ParseBudget.new(max_nesting: 1))
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    limited.tree.should be_nil
    limited.root.should be_nil
  end

  it "preserves node budget behavior on a valid direct write" do
    source = "class A\n @@counter += 1_u64\nend\n"
    node_limited = class_variable_call_block_parse(source, AdamasV2::ParseBudget.new(max_nodes: 1))
    node_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    node_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    node_limited.tree.should be_nil
  end

  it "preserves published AST-depth budget behavior on a valid direct write" do
    source = "class A\n @@counter += 1_u64\nend\n"
    depth_limited = class_variable_call_block_parse(source, AdamasV2::ParseBudget.new(max_ast_depth: 2))
    depth_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    depth_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    depth_limited.tree.should be_nil
  end

  it "admits a zero-argument implicit call block as a singleton MethodBody statement" do
    source = "class LoopOwner\n  def run : Int32\n    loop do\n      1\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "direct implicit singleton do block")
    class_variable_call_block_assert_implicit_do_shape!(result, false)
  end

  it "admits the same implicit call block directly inside the MethodBody Expressions wrapper" do
    source = "class LoopOwner\n  def run : Int32\n    2\n    loop do\n      1\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "direct implicit multi-statement do block")
    class_variable_call_block_assert_implicit_do_shape!(result, true)
  end

  it "admits an implicit do block in a source-authentic private method" do
    source = "class LoopOwner\n  private def run : Int32\n    loop do\n      1\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "private direct implicit do block")
    class_variable_call_block_assert_implicit_do_shape!(result, false)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    wrapper.children.size.should eq(1)
    tree.resolve(wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  end

  it "admits an implicit do block in a source-authentic protected method" do
    source = "class LoopOwner\n  protected def run : Int32\n    loop do\n      1\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "protected direct implicit do block")
    class_variable_call_block_assert_implicit_do_shape!(result, false)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    wrapper.children.size.should eq(1)
    tree.resolve(wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  end

  it "admits the measured explicit-self method do block" do
    source = "class LoopOwner\n  def self.run : Int32\n    loop do\n      1\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "explicit-self direct implicit do block")
    class_variable_call_block_assert_implicit_do_shape!(result, false, receiver_bearing: true)
  end

  it "admits visibility-modified explicit-self methods with exact block ownership" do
    sources = [
      "class LoopOwner\n  private def self.run : Int32\n    loop do\n      1\n    end\n  end\nend\n",
      "class LoopOwner\n  protected def self.run : Int32\n    loop do\n      1\n    end\n  end\nend\n",
    ]
    sources.each_with_index do |source, index|
      result = class_variable_call_block_complete!(source, "visibility-modified receiver method do position #{index}")
      class_variable_call_block_assert_implicit_do_shape!(result, false, receiver_bearing: true)
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
      expected_visibility = index == 0 ? AdamasV2::DeclarationVisibility::Private : AdamasV2::DeclarationVisibility::Protected
      wrapper.visibility.should eq(expected_visibility)
      wrapper.children.size.should eq(1)
      tree.resolve(wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    end
  end

  it "admits a measured nested if receiver block while retaining visibility controls" do
    method_headers = [
      "def run : Int32",
      "private def run : Int32",
      "protected def run : Int32",
    ]
    positive_if = "if true\n      1\n    else\n      2\n    end"
    nested_if = "if true\n      loop do\n        1\n      end\n    else\n      2\n    end"

    method_headers.each_with_index do |method_header, method_index|
      positive_source = "class LoopOwner\n  #{method_header}\n    #{positive_if}\n  end\nend\n"
      class_variable_call_block_complete!(positive_source, "nested if baseline #{method_index}")
    end

    positive_source = "class LoopOwner\n  def run : Int32\n    #{nested_if}\n  end\nend\n"
    result = class_variable_call_block_complete!(positive_source, "nested if with receiver block")
    tree = result.tree.not_nil!
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    if_node.children.size.should eq(3)
    tree.resolve(if_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    then_branch = tree.resolve(if_node.children[1])
    then_branch.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.resolve(if_node.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    class_variable_call_block_text(result.revision, then_branch.span).should eq("loop do\n        1\n      end")

    method_headers[1..].each_with_index do |method_header, method_index|
      source = "class LoopOwner\n  #{method_header}\n    #{nested_if}\n  end\nend\n"
      result = class_variable_call_block_complete!(source, "visibility-modified nested if do position #{method_index}")
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.call_with_block?).should eq(1)
      if_node = tree.nodes.find(&.kind.if?).not_nil!
      if_node.children.size.should eq(3)
      tree.resolve(if_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      tree.resolve(if_node.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      tree.resolve(if_node.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    end

    baseline_source = "class LoopOwner\n  def run : Int32\n    #{positive_if}\n  end\nend\n"
    class_variable_call_block_complete!(baseline_source, "nested if baseline")
  end

  it "parses bounded method while statements with nested control and local updates" do
    method_headers = [
      "def run : Int32",
      "private def run : Int32",
      "protected def run : Int32",
    ]
    method_headers.each_with_index do |method_header, method_index|
      source = "class LoopOwner\n  #{method_header}\n    i = 0\n    total = 0\n    while i < 3\n      if i < 2\n        total = total + i\n      end\n      i = i + 1\n    end\n    total\n  end\nend\n"
      result = class_variable_call_block_complete!(source, "method while position #{method_index}")
      tree = result.tree.not_nil!
      loop_node = tree.nodes.find(&.kind.while?).not_nil!
      loop_node.children.size.should eq(2)
      loop_node.span.start_byte.should eq(source.index("while i").not_nil!.to_i64)
      class_variable_call_block_text(result.revision, loop_node.span).should eq(
        "while i < 3\n      if i < 2\n        total = total + i\n      end\n      i = i + 1\n    end"
      )
      tree.resolve(loop_node.children[0]).kind.call?.should be_true
      body = tree.resolve(loop_node.children[1])
      body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
      body.children.size.should eq(2)
      tree.resolve(body.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::If)
      tree.resolve(body.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      tree.nodes.each { |node| node.span.validate_for!(result.revision) }
    end

    tail_source = "class LoopOwner\n  def run\n    while false\n      1\n    end\n  end\nend\n"
    tail_result = class_variable_call_block_complete!(tail_source, "method-tail while remains NoValue")
    tail_tree = tail_result.tree.not_nil!
    method = tail_tree.nodes.find(&.kind.method_def?).not_nil!
    method_body = tail_tree.resolve(method.children.last)
    method_body.children.size.should eq(1)
    tail_tree.resolve(method_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::While)
  end

  it "restores the method return path after a while body" do
    source = "class LoopOwner\n  def run : Int32\n    i = 0\n    while i < 1\n      i = i + 1\n    end\n    return i\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "return after method while")
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    body = tree.resolve(method.children.last)
    body.children.size.should eq(1)
    expressions = tree.resolve(body.children.first)
    expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    expressions.children.size.should eq(3)
    tree.resolve(expressions.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::While)
    tree.resolve(expressions.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Return)
  end

  it "admits break, next, and return in method while bodies while preserving rescue refusal" do
    {"break", "next"}.each_with_index do |statement, index|
      source = "class LoopOwner\n  def run : Int32\n    while true\n      #{statement}\n    end\n    1\n  end\nend\n"
      result = class_variable_call_block_complete!(source, "while body #{statement}")
      tree = result.tree.not_nil!
      loop_node = tree.nodes.find(&.kind.while?).not_nil!
      body = tree.resolve(loop_node.children[1])
      transfer = tree.nodes.find { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next) }.not_nil!
      transfer.kind.should eq(index == 0 ? AdamasV2::SyntaxNodeKind::Break : AdamasV2::SyntaxNodeKind::Next)
      if body.kind.expressions?
        body.children.should contain(transfer.ref)
      else
        body.ref.should eq(transfer.ref)
      end
      class_variable_call_block_text(result.revision, transfer.span).should eq(statement)
    end

    {"rescue"}.each do |statement|
      source = "class LoopOwner\n  def run : Int32\n    while true\n      #{statement}\n    end\n    1\n  end\nend\n"
      class_variable_call_block_unsupported!(source, "while body #{statement}")
    end

    direct_return = "class LoopOwner\n  def run : Int32\n    while true\n      return 1\n    end\n    1\n  end\nend\n"
    direct_result = class_variable_call_block_complete!(direct_return, "while body return")
    direct_tree = direct_result.tree.not_nil!
    direct_loop = direct_tree.nodes.find(&.kind.while?).not_nil!
    direct_body = direct_tree.resolve(direct_loop.children[1])
    direct_returns = direct_tree.nodes.select(&.kind.return?)
    direct_returns.size.should eq(1)
    direct_return_node = direct_returns.first
    (direct_return_node.span.start_byte >= direct_body.span.start_byte).should be_true
    (direct_return_node.span.end_byte <= direct_body.span.end_byte).should be_true
    class_variable_call_block_text(direct_result.revision, direct_return_node.span).should eq("return 1")

    nested_return = "class LoopOwner\n  def run : Int32\n    while true\n      if true\n        return 1\n      end\n    end\n    2\n  end\nend\n"
    nested_result = class_variable_call_block_complete!(nested_return, "return nested inside method while")
    nested_tree = nested_result.tree.not_nil!
    nested_loop = nested_tree.nodes.find(&.kind.while?).not_nil!
    nested_body = nested_tree.resolve(nested_loop.children[1])
    nested_returns = nested_tree.nodes.select(&.kind.return?)
    nested_returns.size.should eq(1)
    nested_return_node = nested_returns.first
    (nested_return_node.span.start_byte >= nested_body.span.start_byte).should be_true
    (nested_return_node.span.end_byte <= nested_body.span.end_byte).should be_true
    class_variable_call_block_text(nested_result.revision, nested_return_node.span).should eq("return 1")
  end

  it "publishes an empty method While body as a Nop at its own end anchor" do
    source = "class LoopOwner\n  def run\n    while false\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "empty method while body")
    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    loop_node.children.size.should eq(2)
    tree.resolve(loop_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    body = tree.resolve(loop_node.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    body.children.should be_empty
    ending_start = loop_node.span.end_byte - "end".bytesize.to_i64
    ending = AdamasV2::SourceSpan.new(result.revision, ending_start, loop_node.span.end_byte)
    class_variable_call_block_text(result.revision, ending).should eq("end")
    body.span.start_byte.should eq(ending_start)
    body.span.end_byte.should eq(ending_start)
  end

  it "preserves Var classification for a local with the same spelling as the implicit call" do
    source = "class LoopOwner\n  def run : Int32\n    loop = 1\n    loop\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "bound loop local without do")
    tree = result.tree.not_nil!
    tree.nodes.any? { |node| node.kind.var? && node.name == "loop" }.should be_true
    tree.nodes.any? { |node| node.kind.call? && node.name == "loop" }.should be_false
  end

  it "does not promote a bound local to an implicit Call when do follows" do
    source = "class LoopOwner\n  def run : Int32\n    loop = 1\n    loop do\n      1\n    end\n  end\nend\n"
    class_variable_call_block_unsupported!(source, "bound local cannot receive the direct implicit-call grant")
  end

  it "admits a receiver call block containing a nested implicit loop block" do
    source = "class LoopOwner\n  def run : Int32\n    @@mutex.synchronize do\n      loop do\n        1\n      end\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "nested receiver and implicit call blocks")
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.call_with_block?).should eq(2)
    outer = tree.nodes.find do |node|
      node.kind.call_with_block? && tree.resolve(node.children.first).name == "synchronize"
    end.not_nil!
    outer_call = tree.resolve(outer.children.first)
    outer_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    outer_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    tree.resolve(outer_call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    outer_block = tree.resolve(outer.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    outer_block.children.size.should eq(1)
    nested_call_block = tree.resolve(outer_block.children.first)
    nested_call_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.resolve(nested_call_block.children.first).name.should eq("loop")
    class_variable_call_block_text(result.revision, outer_block.end_span.not_nil!).should eq("end")
  end

  it "attaches an implicit loop block to a prefix condition without taking the branch" do
    source = "class LoopOwner\n  def run : Int32\n    if loop do\n      1\n    end\n      2\n    end\n  end\nend\n"
    result = class_variable_call_block_complete!(source, "implicit loop block in if condition")
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    control.children.size.should eq(3)

    condition = tree.resolve(control.children[0])
    condition.kind.call_with_block?.should be_true
    condition.children.size.should eq(2)
    call = tree.resolve(condition.children[0])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("loop")
    block = tree.resolve(condition.children[1])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    tree.resolve(block.children.first).value.should eq("1")

    branch = tree.resolve(control.children[1])
    branch.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    branch.value.should eq("2")
    class_variable_call_block_text(result.revision, block.end_span.not_nil!).should eq("end")
    class_variable_call_block_text(result.revision, control.end_span.not_nil!).should eq("end")
    block.span.end_byte.should be < branch.span.start_byte
    block.end_span.not_nil!.end_byte.should be < control.end_span.not_nil!.start_byte
  end

  it "admits measured assignment, unary, and parenthesized direct call block expressions" do
    assignment_source = "class LoopOwner\n  def run : Int32\n    result = loop do\n      1\n    end\n  end\nend\n"
    assignment_result = class_variable_call_block_complete!(assignment_source, "assignment RHS block")
    assignment_tree = assignment_result.tree.not_nil!
    assignment = assignment_tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    assignment_tree.resolve(assignment.children.first).name.should eq("result")
    assignment_value = assignment_tree.resolve(assignment.children.last)
    assignment_value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    class_variable_call_block_text(assignment_result.revision, assignment.span).should eq("result = loop do\n      1\n    end")

    unary_source = "class LoopOwner\n  def run : Int32\n    !loop do\n      1\n    end\n  end\nend\n"
    unary_result = class_variable_call_block_complete!(unary_source, "unary operand block")
    unary_tree = unary_result.tree.not_nil!
    unary = unary_tree.nodes.find(&.kind.not?).not_nil!
    unary.children.size.should eq(1)
    unary_tree.resolve(unary.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    class_variable_call_block_text(unary_result.revision, unary.span).should eq("!loop do\n      1\n    end")

    argument_source = "class LoopOwner\n  def run : Int32\n    consume(1) do\n      1\n    end\n  end\nend\n"
    argument_result = class_variable_call_block_complete!(argument_source, "parenthesized direct call block")
    argument_tree = argument_result.tree.not_nil!
    wrapper = argument_tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    call = argument_tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("consume")
    call.children.size.should eq(1)
    argument = argument_tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    class_variable_call_block_text(argument_result.revision, argument.span).should eq("1")
    block = argument_tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    body = argument_tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    class_variable_call_block_text(argument_result.revision, body.span).should eq("1")
    class_variable_call_block_text(argument_result.revision, wrapper.span).should eq(
      "consume(1) do\n      1\n    end"
    )
  end

  it "keeps a missing enclosing method or nominal terminator tree-free" do
    source = "class LoopOwner\n  def run : Int32\n    loop do\n      1\n    end\n"
    result = class_variable_call_block_parse(source)
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits the full operator-assignment source with its exact local generic initializer shape" do
    source_path = "src/adamas_v2/frontend/class_variable_op_assignment_ownership_validator.cr"
    source_bytes = File.read(source_path).to_slice.dup
    source_bytes.size.should eq(9300)
    Digest::SHA256.hexdigest(source_bytes).should eq("315202d0c9afdd273813978ae0e015a3000af8874386dfcbb4edd6814b13e743")

    old_do_start = 4019
    old_do_end = 4021
    String.new(source_bytes[old_do_start - 5...old_do_end]).should eq("loop do")
    String.new(source_bytes[old_do_start...old_do_end]).should eq("do")

    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("class-variable-op-assignment-source-regression", "file://#{source_path}", "root"),
      source_bytes
    )
    result = AdamasV2::Parser.new(revision).parse

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        tree.resolve(node.children.first).name == "parent_index"
    end.not_nil!
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("parent_index")

    rhs = tree.resolve(assignment.children.last)
    rhs.kind.call?.should be_true
    rhs.name.should eq("new")
    rhs.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    rhs.children.size.should eq(3)
    class_variable_call_block_text(revision, rhs.span).should eq("Array(Int32).new(nodes.size, -1)")

    receiver = tree.resolve(rhs.children.first)
    receiver.kind.generic_application?.should be_true
    receiver.span.start_byte.should eq(1237_i64)
    receiver.span.end_byte.should eq(1249_i64)
    class_variable_call_block_text(revision, receiver.span).should eq("Array(Int32)")
  end

  it "admits a generic initializer at the class-variable assignment value slot" do
    source = "class Owner\n  def run\n    @@items = Array(Int32).new(0)\n  end\nend\n"
    result = class_variable_call_block_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@items")
    constructor = tree.resolve(assignment.children.last)
    constructor.kind.call?.should be_true
    constructor.name.should eq("new")
    constructor.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    receiver = tree.resolve(constructor.children.first)
    receiver.kind.generic_application?.should be_true
    class_variable_call_block_text(result.revision, receiver.span).should eq("Array(Int32)")
  end

  it "admits the source-authenticated receiver-free loop method after the earlier transfer guard" do
    source_path = "src/adamas_v2/frontend/class_variable_op_assignment_ownership_validator.cr"
    source_bytes = File.read(source_path).to_slice.dup
    source_bytes.size.should eq(9300)
    Digest::SHA256.hexdigest(source_bytes).should eq("315202d0c9afdd273813978ae0e015a3000af8874386dfcbb4edd6814b13e743")

    method_start_marker = "    private def admitted_method_body_for_op_assignment(index : Int32) : Int32?\n"
    method_end_marker = "    private def method_body_for_statement(statement_index : Int32) : Int32?\n"
    source_text = String.new(source_bytes)
    method_start = source_text.index(method_start_marker).not_nil!
    method_end = source_text.index(method_end_marker, method_start).not_nil!
    method_start.should eq(3899)
    method_end.should eq(4735)
    method_source = source_bytes[method_start...method_end]
    method_source.size.should eq(836)
    Digest::SHA256.hexdigest(method_source).should eq("907075a59f8e5e9186913f399321293528910f866d19551216fc947c6ed850a4")

    source = "class Probe\n#{String.new(method_source)}end\n"
    source.bytesize.should eq(852)
    Digest::SHA256.hexdigest(source).should eq("1e603302f37c7cb1fd83a39f4f58412b94ab2c8a8af6b05d97ae33a8a64a24a3")
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("class-variable-op-assignment-loop-frontier", "mem://class-variable-op-assignment-loop-frontier/spec", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    result.tree.should_not be_nil
    result.root.should_not be_nil
    class_variable_call_block_assert_implicit_do_shape!(result, true)

    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_body = tree.resolve(method.children.last)
    statements = tree.resolve(method_body.children.first)
    initializer = tree.resolve(statements.children.first)
    initializer.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    class_variable_call_block_text(revision, initializer.span).should eq("statement_index = index")
    loop_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(loop_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(7)
    class_variable_call_block_text(revision, block.end_span.not_nil!).should eq("end")

    conditional = tree.nodes.find do |node|
      node.kind.if? && node.children.size == 3 && tree.resolve(node.children.first).kind.assign?
    end.not_nil!
    condition = tree.resolve(conditional.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    class_variable_call_block_text(revision, condition.span).should eq("method_body_index = method_body_for_statement(statement_index)")
  end
end
