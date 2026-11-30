require "../spec_helper"
require "file_utils"
require "../support/toolchain_manifest"

private NOMINAL_IF_ASSIGNMENT_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NOMINAL_IF_ASSIGNMENT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def nominal_if_assignment_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nominal-if-assignment-spec", "mem://nominal-if-assignment/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nominal_if_assignment_method(body : String) : String
  "class NominalIfAssignmentGuardProbe\n  def run(image : Int32, other : Int32, items : Array(Int32)) : Int32\n#{body}\n  end\nend\n"
end

private def nominal_if_assignment_block_body(condition : String) : String
  "    if #{condition}\n      1\n    else\n      2\n    end"
end

private def nominal_if_assignment_source_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nominal_if_assignment_offsets(source : String, text : String) : Array(Int64)
  result = [] of Int64
  offset = 0
  while found = source.index(text, offset)
    result << found.to_i64
    offset = found + text.bytesize
  end
  result
end

private def nominal_if_assignment_clone(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span || node.span,
    node.name,
    node.value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span || node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def nominal_if_assignment_rebuild(
  tree : AdamasV2::SyntaxTree,
  mutate : Proc(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| mutate.call(node) }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def nominal_if_assignment_rebase_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def nominal_if_assignment_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "nominal-if-assignment-layout-forgery")
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        nominal_if_assignment_rebase_span(revision, parameter.name_span)
      )
    end
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, node.ref.index),
      node.kind,
      nominal_if_assignment_rebase_span(revision, node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| nominal_if_assignment_rebase_span(revision, span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| nominal_if_assignment_rebase_span(revision, span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| nominal_if_assignment_rebase_span(revision, span) }
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, AdamasV2::NodeRef.new(arena, tree.root.index), nodes)
end

describe "nominal block-if assignment conditions" do
  it "keeps an ordinary bound local expression condition in the block-if route" do
    result = nominal_if_assignment_parse(
      nominal_if_assignment_method(nominal_if_assignment_block_body("other"))
    )
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.var?.should be_true
    condition.name.should eq("other")
  end

  it "parses a source-owned local assignment condition and preserves branch bindings" do
    source = <<-CRYSTAL
      class NominalIfAssignmentProbe
        def run(image : Int32) : Int32
          if selected = image
            selected
          else
            selected
          end
          selected
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
    condition.kind.assign?.should be_true
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.var?.should be_true
    target.name.should eq("selected")
    value.kind.var?.should be_true
    value.name.should eq("image")
    nominal_if_assignment_source_text(result.revision, condition.span).should eq("selected = image")
    nominal_if_assignment_source_text(result.revision, control.span).should contain("if selected = image")
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")

    then_var = tree.resolve(then_body.ref)
    else_var = tree.resolve(else_body.ref)
    then_var.kind.var?.should be_true
    else_var.kind.var?.should be_true
    then_var.name.should eq("selected")
    else_var.name.should eq("selected")

    selected_vars = tree.nodes.select { |node| node.kind.var? && node.name == "selected" }
    selected_vars.map(&.span.start_byte).sort.should eq(nominal_if_assignment_offsets(source, "selected"))
  end

  it "keeps block-if assignment conditions in a typed receiver-method body" do
    source = <<-CRYSTAL
      class NominalIfAssignmentReceiverProbe
        def self.run(image : Int32) : Int32
          if selected = image
            selected
          else
            selected
          end
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    tree.resolve(method.children.first).kind.method_self_receiver?.should be_true
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.assign?.should be_true
    target = tree.resolve(condition.children.first)
    target.name.should eq("selected")
  end

  it "anchors an empty then slot at the explicit else token" do
    source = "class Probe\n  def run : Int32\n    if true\n    else\n      2\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
    condition.kind.bool_literal?.should be_true
    then_body.kind.nop?.should be_true
    else_body.kind.number_literal?.should be_true
    else_start = source.index("else").not_nil!.to_i64
    then_body.span.start_byte.should eq(else_start)
    then_body.span.end_byte.should eq(else_start)
  end

  it "keeps a multiline explicit else with a comment-owned false marker source-authentic" do
    source = <<-CRYSTAL
      class NominalIfAssignmentCommentProbe
        def run : Int32
          if true
            1
            # an else word here is only comment text
          else
            2
          end
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
    condition.kind.bool_literal?.should be_true
    then_body.kind.number_literal?.should be_true
    else_body.kind.number_literal?.should be_true
    control.span.end_byte.should eq(control.end_span.not_nil!.end_byte)
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "preserves the existing implicit-else block-if route" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    control = result.tree.not_nil!.nodes.find(&.kind.if?).not_nil!
    children = control.children.map { |ref| result.tree.not_nil!.resolve(ref) }
    children.last.kind.nop?.should be_true
    children.last.span.start_byte.should eq(control.end_span.not_nil!.start_byte)
  end

  it "preserves scalar explicit-else parsing with authentic block end metadata" do
    source = <<-CRYSTAL
      def scalar() : Int32
        if true
          1
        else
          2
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    control = result.tree.not_nil!.nodes.find(&.kind.if?).not_nil!
    end_span = control.end_span.not_nil!
    nominal_if_assignment_source_text(result.revision, end_span).should eq("end")
    control.span.end_byte.should eq(end_span.end_byte)
    nominal_if_assignment_source_text(result.revision, control.span).should contain("else")
  end

  it "rejects valid but out-of-slice assignment forms without publishing a tree" do
    cases = [
      {"compound target", "other += image", AdamasV2::ParseStatus::Unsupported, AdamasV2::ParseIssueCode::UnsupportedSyntax},
    ]

    cases.each do |label, condition, expected_status, expected_code|
      source = nominal_if_assignment_method(nominal_if_assignment_block_body(condition))
      result = nominal_if_assignment_parse(source)
      result.status.should eq(expected_status), "#{label}: #{result.issue.try(&.message)}"
      issue = result.issue.not_nil!
      issue.code.should eq(expected_code), label
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "publishes measured assignment forms in block-if condition slots" do
    cases = [
      {"discard target", "_ = image", "plain", "_ = image", "_", "image", "DiscardTarget"},
      {"instance-variable target", "@selected = image", "plain", "@selected = image", "@selected", "image", "InstanceVariable"},
      {"class-variable target", "@@selected = image", "plain", "@@selected = image", "@@selected", "image", "ClassVariable"},
      {"indexed target", "items[0] = image", "index", "items[0] = image", "items[0]", "image", "Call"},
      {"chained RHS assignment", "selected = other = image", "plain", "selected = other = image", "selected", "other = image", "Var"},
      {"parenthesized assignment", "(selected = image)", "paren", "selected = image", "selected", "image", "Var"},
      {"assignment in call argument", "identity(selected = image)", "call", "selected = image", "selected", "image", "Var"},
      {"assignment in operator operand", "image + (selected = image)", "operator", "selected = image", "selected", "image", "Var"},
    ]

    cases.each do |label, condition_source, form, assignment_source, target_source, value_source, target_kind|
      source = nominal_if_assignment_method(nominal_if_assignment_block_body(condition_source))
      result = nominal_if_assignment_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"

      tree = result.tree.not_nil!
      control = tree.nodes.find(&.kind.if?).not_nil!
      condition = tree.resolve(control.children.first)
      assignment = case form
                   when "plain"
                     condition
                   when "index"
                     condition.kind.call?.should be_true
                     condition.call_form.try(&.to_s).should eq("IndexWrite")
                     condition.name.should eq("[]=")
                     condition
                   when "paren"
                     condition.kind.to_s.should eq("ExpressionsParen")
                     condition.children.size.should eq(1)
                     tree.resolve(condition.children.first)
                   when "call"
                     condition.kind.call?.should be_true
                     condition.name.should eq("identity")
                     condition.children.size.should eq(1)
                     tree.resolve(condition.children.first)
                   when "operator"
                     condition.kind.call?.should be_true
                     condition.name.should eq("+")
                     condition.children.size.should eq(2)
                     rhs = tree.resolve(condition.children[1])
                     rhs.kind.to_s.should eq("ExpressionsParen")
                     rhs.children.size.should eq(1)
                     tree.resolve(rhs.children.first)
                   else
                     raise "unexpected assignment condition form #{form}"
                   end

      nominal_if_assignment_source_text(result.revision, condition.span).should eq(condition_source)
      nominal_if_assignment_source_text(result.revision, assignment.span).should eq(assignment_source)
      assignment_start = source.index(assignment_source, source.index("    if ").not_nil!).not_nil!.to_i64
      assignment.span.start_byte.should eq(assignment_start)
      assignment.span.end_byte.should eq(assignment_start + assignment_source.bytesize)

      if form == "index"
        assignment.children.size.should eq(3)
        receiver, index, value = assignment.children.map { |ref| tree.resolve(ref) }
        receiver.kind.to_s.should eq("Var")
        receiver.name.should eq("items")
        nominal_if_assignment_source_text(result.revision, receiver.span).should eq("items")
        index.kind.to_s.should eq("NumberLiteral")
        nominal_if_assignment_source_text(result.revision, index.span).should eq("0")
        value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        value.name.should eq("image")
        nominal_if_assignment_source_text(result.revision, value.span).should eq(value_source)
      else
        assignment.kind.assign?.should be_true
        assignment.children.size.should eq(2)
        target, value = assignment.children.map { |ref| tree.resolve(ref) }
        target.kind.to_s.should eq(target_kind)
        if target_kind == "DiscardTarget"
          target.name.should be_nil
        end
        nominal_if_assignment_source_text(result.revision, target.span).should eq(target_source)
        nominal_if_assignment_source_text(result.revision, value.span).should eq(value_source)

        if label == "chained RHS assignment"
          value.kind.assign?.should be_true
          nested_target, nested_value = value.children.map { |ref| tree.resolve(ref) }
          nested_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
          nested_target.name.should eq("other")
          nested_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
          nested_value.name.should eq("image")
          nominal_if_assignment_source_text(result.revision, nested_target.span).should eq("other")
          nominal_if_assignment_source_text(result.revision, nested_value.span).should eq("image")
        else
          value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
          value.name.should eq("image")
        end
      end

      tree.resolve(control.children[1]).kind.number_literal?.should be_true
      tree.resolve(control.children[2]).kind.number_literal?.should be_true
    end
  end

  it "rejects compound assignment anywhere in a block-if condition expression" do
    cases = [
      {"parenthesized", "(other += image)"},
      {"operator operand", "image + (other += image)"},
      {"ternary arm", "true ? image : (other += image)"},
      {"call argument", "identity(other += image)"},
      {"simple assignment RHS", "fresh = other += image"},
    ]

    cases.each do |label, condition|
      source = nominal_if_assignment_method(nominal_if_assignment_block_body(condition))
      result = nominal_if_assignment_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, label
      result.root.should be_nil, label

      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
      issue.message.should eq("compound assignment in a block-if condition is outside the admitted slice"), label
      operator = source.index("+=").not_nil!.to_i64
      span = issue.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(operator), label
      span.end_byte.should eq(operator + 2), label
    end
  end

  it "keeps ordinary ternary conditions and method-statement compound assignment admitted" do
    ternary = nominal_if_assignment_parse(
      nominal_if_assignment_method(nominal_if_assignment_block_body("other == image ? image : other"))
    )
    ternary.status.should eq(AdamasV2::ParseStatus::Complete), ternary.issue.try(&.message)
    ternary.tree.not_nil!.nodes.any?(&.kind.ternary?).should be_true
    ternary.tree.not_nil!.nodes.any?(&.kind.op_assign?).should be_false

    body = "    other += image\n#{nominal_if_assignment_block_body("other")}"
    statement = nominal_if_assignment_parse(nominal_if_assignment_method(body))
    statement.status.should eq(AdamasV2::ParseStatus::Complete), statement.issue.try(&.message)
    statement.tree.not_nil!.nodes.any?(&.kind.op_assign?).should be_true
    statement.tree.not_nil!.nodes.any?(&.kind.if?).should be_true
  end

  it "keeps malformed assignments rejected with their specific issue codes" do
    self_initialization = nominal_if_assignment_parse(
      nominal_if_assignment_method(nominal_if_assignment_block_body("fresh = fresh"))
    )
    self_initialization.status.should eq(AdamasV2::ParseStatus::Rejected), self_initialization.issue.try(&.message)
    self_initialization.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    self_initialization.tree.should be_nil
    self_initialization.root.should be_nil

    missing_end = nominal_if_assignment_parse(
      nominal_if_assignment_method("    if selected = image\n      1\n    else\n      2")
    )
    missing_end.status.should eq(AdamasV2::ParseStatus::Rejected), missing_end.issue.try(&.message)
    missing_end.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    missing_end_range = missing_end.issue.not_nil!.range.as(AdamasV2::SourceSpan)
    missing_end_range.validate_for!(missing_end.revision)
    missing_end_range.start_byte.should eq(missing_end.revision.byte_size)
    missing_end_range.end_byte.should eq(missing_end.revision.byte_size)
    missing_end.tree.should be_nil
    missing_end.root.should be_nil
  end

  it "admits a plain assignment in an existing Return value slot" do
    return_assignment = nominal_if_assignment_parse(
      nominal_if_assignment_method("    return fresh = image")
    )
    return_assignment.status.should eq(AdamasV2::ParseStatus::Complete), return_assignment.issue.try(&.message)

    tree = return_assignment.tree.not_nil!
    return_node = tree.nodes.find(&.kind.return?).not_nil!
    return_node.children.size.should eq(1)
    assignment = tree.resolve(return_node.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("fresh")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    value.name.should eq("image")
    nominal_if_assignment_source_text(return_assignment.revision, assignment.span).should eq("fresh = image")
    nominal_if_assignment_source_text(return_assignment.revision, return_node.span).should eq("return fresh = image")
  end

  it "admits a simple local assignment in a middle elsif condition slot" do
    result = nominal_if_assignment_parse(nominal_if_assignment_method(
      "    if first\n      1\n    elsif fresh = image\n      2\n    elsif other\n      3\n    else\n      4\n    end"
    ))
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    first = tree.nodes.find do |node|
      node.kind.if? && nominal_if_assignment_source_text(result.revision, node.span).starts_with?("if first")
    end.not_nil!
    middle = tree.resolve(first.children[2])
    middle.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    nominal_if_assignment_source_text(result.revision, middle.span).should start_with("elsif fresh = image")
    assignment = tree.resolve(middle.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("fresh")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    value.name.should eq("image")
    nominal_if_assignment_source_text(result.revision, assignment.span).should eq("fresh = image")
    following = tree.resolve(middle.children[2])
    following.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    nominal_if_assignment_source_text(result.revision, following.span).should start_with("elsif other")
  end

  it "admits a call-block value at a local assignment condition head" do
    source = "class Probe\n  def run(image : Int32) : Int32\n    if selected = image.each do\n      1\n    end\n      1\n    else\n      2\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    control = tree.nodes.find do |node|
      node.kind.if? && nominal_if_assignment_source_text(result.revision, node.span).starts_with?("if selected =")
    end.not_nil!
    control.children.size.should eq(3)

    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("selected")
    nominal_if_assignment_source_text(result.revision, target.span).should eq("selected")

    value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    value.children.size.should eq(2)
    call = tree.resolve(value.children[0])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("each")
    nominal_if_assignment_source_text(result.revision, call.span).should eq("image.each")
    block = tree.resolve(value.children[1])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    body = tree.resolve(block.children[0])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_if_assignment_source_text(result.revision, body.span).should eq("1")

    block_end = block.end_span.not_nil!
    nominal_if_assignment_source_text(result.revision, block_end).should eq("end")
    first_end = source.index("end", source.index("do").not_nil!).not_nil!.to_i64
    block_end.start_byte.should eq(first_end)
    outer_end = control.end_span.not_nil!
    nominal_if_assignment_source_text(result.revision, outer_end).should eq("end")
    second_end = source.index("end", (first_end + "end".bytesize).to_i).not_nil!.to_i64
    outer_end.start_byte.should eq(second_end)
    control.span.end_byte.should eq(outer_end.end_byte)

    then_branch = tree.resolve(control.children[1])
    then_branch.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_if_assignment_source_text(result.revision, then_branch.span).should eq("1")
    else_branch = tree.resolve(control.children[2])
    else_branch.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_if_assignment_source_text(result.revision, else_branch.span).should eq("2")
  end

  it "publishes assignments in admitted Unless, postfix If, and function If conditions" do
    sources = [
      {
        "class Probe\n  def run(image : Int32) : Int32\n    unless selected = image\n      1\n    end\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::Unless,
        "selected = image",
      },
      {
        "class Probe\n  def run(image : Int32) : Int32\n    1 if selected = image\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::If,
        "selected = image",
      },
      {
        "def function() : Int32\n  if selected = 1\n    1\n  else\n    2\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::If,
        "selected = 1",
      },
    ]

    sources.each do |fixture|
      source = fixture[0]
      control_kind = fixture[1]
      condition_source = fixture[2]
      result = nominal_if_assignment_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      control = tree.nodes.find do |node|
        node.kind == control_kind && !node.children.empty? && tree.resolve(node.children.first).kind.assign?
      end.not_nil!
      assignment = tree.resolve(control.children.first)
      target, value = assignment.children.map { |ref| tree.resolve(ref) }
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("selected")
      nominal_if_assignment_source_text(result.revision, assignment.span).should eq(condition_source)

      case control_kind
      when AdamasV2::SyntaxNodeKind::Unless
        value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        value.name.should eq("image")
        tree.resolve(control.children[1]).kind.number_literal?.should be_true
        tree.resolve(control.children[2]).kind.nop?.should be_true
      when AdamasV2::SyntaxNodeKind::If
        if source.starts_with?("def function")
          value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
          tree.resolve(control.children[1]).kind.number_literal?.should be_true
          tree.resolve(control.children[2]).kind.number_literal?.should be_true
          function_body = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::FunctionBody }.not_nil!
          function_body.children.should contain(control.ref)
        else
          value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
          value.name.should eq("image")
          tree.resolve(control.children[1]).kind.number_literal?.should be_true
          tree.resolve(control.children[2]).kind.nop?.should be_true
        end
      else
        raise "unexpected condition kind #{control_kind}"
      end
    end
  end

  it "admits explicit-else block unless in the nominal method-body slot" do
    source = <<-CRYSTAL
      class NominalUnlessElseCompatibilityProbe
        def run : Int32
          unless true
            1
          else
            2
          end
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.unless?).not_nil!
    condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
    condition.kind.bool_literal?.should be_true
    then_body.kind.number_literal?.should be_true
    else_body.kind.number_literal?.should be_true
    nominal_if_assignment_source_text(result.revision, control.span).should contain("unless true")
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
    control.span.end_byte.should eq(control.end_span.not_nil!.end_byte)
    nominal_if_assignment_source_text(
      result.revision,
      AdamasV2::SourceSpan.new(result.revision, then_body.span.end_byte, else_body.span.start_byte)
    ).should contain("else")
  end

  it "publishes a local assignment in an explicit-else unless condition" do
    source = "class Probe\n  def run(image : Int32) : Int32\n    unless selected = image\n      1\n    else\n      2\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.unless?).not_nil!
    assignment = tree.resolve(control.children.first)
    assignment.kind.assign?.should be_true
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.to_s.should eq("Var")
    value.kind.to_s.should eq("Var")
    nominal_if_assignment_source_text(result.revision, target.span).should eq("selected")
    nominal_if_assignment_source_text(result.revision, value.span).should eq("image")
    nominal_if_assignment_source_text(result.revision, assignment.span).should eq("selected = image")
    nominal_if_assignment_source_text(result.revision, control.span).should eq("unless selected = image\n      1\n    else\n      2\n    end")
    tree.resolve(control.children[1]).kind.number_literal?.should be_true
    tree.resolve(control.children[2]).kind.number_literal?.should be_true
  end

  it "anchors an empty unless then branch at else and accepts CRLF nesting" do
    empty_then_source = "class Probe\n  def run : Int32\n    unless true\n    else\n      2\n    end\n  end\nend\n"
    empty_then = nominal_if_assignment_parse(empty_then_source)
    empty_then.status.should eq(AdamasV2::ParseStatus::Complete), empty_then.issue.try(&.message)
    empty_tree = empty_then.tree.not_nil!
    empty_control = empty_tree.nodes.find(&.kind.unless?).not_nil!
    _, then_body, else_body = empty_control.children.map { |ref| empty_tree.resolve(ref) }
    then_body.kind.nop?.should be_true
    else_body.kind.number_literal?.should be_true
    else_start = empty_then_source.index("else").not_nil!.to_i64
    then_body.span.start_byte.should eq(else_start)
    then_body.span.end_byte.should eq(else_start)

    nested_lf = <<-CRYSTAL
      class Probe
        def run : Int32
          unless false
            unless true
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
    nested_source = nested_lf.gsub("\n", "\r\n")
    nested = nominal_if_assignment_parse(nested_source)
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    controls = nested_tree.nodes.select(&.kind.unless?)
    controls.size.should eq(2)
    controls.each do |control|
      control.end_span.should_not be_nil
      nominal_if_assignment_source_text(nested.revision, control.end_span.not_nil!).should eq("end")
    end
  end

  it "preserves no-else, postfix, and semicolon-separated unless controls" do
    no_else = nominal_if_assignment_parse("class Probe\n  def run : Int32\n    unless false\n      1\n    end\n  end\nend\n")
    no_else.status.should eq(AdamasV2::ParseStatus::Complete), no_else.issue.try(&.message)
    no_else_tree = no_else.tree.not_nil!
    no_else_control = no_else_tree.nodes.find(&.kind.unless?).not_nil!
    no_else_control.children.map { |ref| no_else_tree.resolve(ref) }.last.kind.nop?.should be_true

    postfix = nominal_if_assignment_parse("class Probe\n  def run : Int32\n    1 unless false\n  end\nend\n")
    postfix.status.should eq(AdamasV2::ParseStatus::Complete), postfix.issue.try(&.message)
    postfix_control = postfix.tree.not_nil!.nodes.find(&.kind.unless?).not_nil!
    postfix_control.end_span.should be_nil

    semicolon = nominal_if_assignment_parse("class Probe\n  def run : Int32\n    unless true; 1; else; 2; end\n  end\nend\n")
    semicolon.status.should eq(AdamasV2::ParseStatus::Complete), semicolon.issue.try(&.message)
    semicolon.tree.not_nil!.nodes.find(&.kind.unless?).should_not be_nil
  end

  it "admits an empty Unless else arm with an explicit Nop slot" do
    source = "class Probe\n  def run : Int32\n    unless true\n      1\n    else\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.unless?).not_nil!
    children = control.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(3)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    nominal_if_assignment_source_text(result.revision, children[2].span).should be_empty
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "keeps Unless elsif syntax outside the common two-arm control shape" do
    source = "class Probe\n  def run : Int32\n    unless true\n      1\n    elsif false\n      2\n    else\n      3\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits an ordinary top-level FunctionDef with an explicit Unless body" do
    source = "def function() : Int32\n  unless true\n    1\n  else\n    2\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    function = tree.nodes.find { |node| node.kind.function_def? && node.name == "function" }.not_nil!
    function.span.start_byte.should eq(0)
    nominal_if_assignment_source_text(result.revision, function.span).should eq(source.chomp('\n'))
    body = tree.resolve(function.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    body.children.size.should eq(1)
    control = tree.resolve(body.children.first)
    control.kind.unless?.should be_true
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.bool_literal?.should be_true
    condition.value.should eq("true")
    then_arm = tree.resolve(control.children[1])
    then_arm.integer_literal.not_nil!.value.should eq(1_i64)
    else_arm = tree.resolve(control.children[2])
    else_arm.integer_literal.not_nil!.value.should eq(2_i64)
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
    tree.assignment_rhs_if_member?(control.ref).should be_false
    tree.nodes.none?(&.kind.method_body?).should be_true
  end

  it "admits a Case as the explicit else body of an admitted Unless" do
    source = "class Probe\n  def run : Int32\n    unless true\n      1\n    else\n      case 1\n      when 1\n        2\n      end\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find do |node|
      node.kind.unless? && nominal_if_assignment_source_text(result.revision, node.span).starts_with?("unless true")
    end.not_nil!
    children = control.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(3)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    nominal_if_assignment_source_text(result.revision, children[2].span).should start_with("case 1")
    nominal_if_assignment_source_text(result.revision, children[2].end_span.not_nil!).should eq("end")
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "admits a Case in an explicit If else body" do
    source = <<-CRYSTAL
      class NominalIfAssignmentCaseProbe
        def run : Int32
          if true
            1
          else
            case 1
            when 1
              2
            end
          end
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    children = control.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(3)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    nominal_if_assignment_source_text(result.revision, children[2].span).should start_with("case 1")
    nominal_if_assignment_source_text(result.revision, children[2].end_span.not_nil!).should eq("end")
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "preserves the existing case-control no-else route" do
    source = <<-CRYSTAL
      class NominalIfAssignmentCasePreservationProbe
        def run : Int32
          if true
            case 1
            when 1
              2
            end
          end
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    control = result.tree.not_nil!.nodes.find(&.kind.if?).not_nil!
    children = control.children.map { |ref| result.tree.not_nil!.resolve(ref) }
    children.last.kind.nop?.should be_true
    children.last.span.start_byte.should eq(control.end_span.not_nil!.start_byte)
  end

  it "admits an empty If else arm and preserves the explicit Nop slot" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    else\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    children = control.children.map { |ref| tree.resolve(ref) }
    children.size.should eq(3)
    children[0].kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    nominal_if_assignment_source_text(result.revision, children[2].span).should be_empty
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "admits an inline value after the else keyword with an exact three-slot If" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    else 2\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find do |node|
      node.kind.if? && nominal_if_assignment_source_text(result.revision, node.span).starts_with?("if true")
    end.not_nil!
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.bool_literal?.should be_true
    condition.value.should eq("true")
    then_arm = tree.resolve(control.children[1])
    then_arm.integer_literal.not_nil!.value.should eq(1_i64)
    else_arm = tree.resolve(control.children[2])
    else_arm.integer_literal.not_nil!.value.should eq(2_i64)
    nominal_if_assignment_source_text(result.revision, else_arm.span).should eq("2")
    nominal_if_assignment_source_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "rejects an end anchor forged inside an else-branch line comment" do
    source = <<-CRYSTAL
      class NominalIfAssignmentEndProbe
        def run : Int32
          if true
            1
          else
            2
            # end is only comment text
          end
          3
        end
      end
      CRYSTAL
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    clone_mutation = ->(node : AdamasV2::SyntaxNode) do
      if node.ref == control.ref
        nominal_if_assignment_clone(node)
      else
        node
      end
    end
    nominal_if_assignment_rebuild(tree, clone_mutation).root.should eq(tree.root)

    fake_end_start = source.index("end is only comment text").not_nil!.to_i64
    fake_end_start += "end is only comment text".index("end").not_nil!.to_i64
    forged_end = AdamasV2::SourceSpan.new(result.revision, fake_end_start, fake_end_start + 3)
    forged_span = AdamasV2::SourceSpan.new(result.revision, control.span.start_byte, forged_end.end_byte)

    expect_raises(ArgumentError) do
      forged_mutation = ->(node : AdamasV2::SyntaxNode) do
        if node.ref == control.ref
          nominal_if_assignment_clone(node, forged_span, forged_end)
        else
          node
        end
      end
      nominal_if_assignment_rebuild(tree, forged_mutation)
    end
  end

  it "distinguishes authentic inline else spacing from forged If source gaps" do
    source = "class NominalIfAssignmentGapProbe\n  def run : Int32\n    if  true\n      1\n    else\n      2\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    identical = nominal_if_assignment_rebase_tree(tree, source)
    identical.root.index.should eq(tree.root.index)
    identical.nodes.size.should eq(tree.nodes.size)
    identical.resolve(identical.root).kind.class_def?.should be_true

    inline_gap_source = source.sub("else\n      2", "else       2")
    inline_gap_source.should_not eq(source)
    inline_gap_source.bytesize.should eq(source.bytesize)
    inline_gap = nominal_if_assignment_rebase_tree(tree, inline_gap_source)
    inline_gap.root.index.should eq(tree.root.index)
    inline_gap.nodes.size.should eq(tree.nodes.size)
    inline_gap.resolve(inline_gap.root).kind.class_def?.should be_true
    inline_control = inline_gap.nodes.find(&.kind.if?).not_nil!
    inline_control.ref.index.should eq(control.ref.index)
    inline_control.children.map(&.index).should eq(control.children.map(&.index))
    inline_condition, inline_then, inline_else = inline_control.children.map { |ref| inline_gap.resolve(ref) }
    inline_condition.kind.bool_literal?.should be_true
    inline_then.integer_literal.not_nil!.value.should eq(1_i64)
    inline_else.integer_literal.not_nil!.value.should eq(2_i64)
    inline_else_gap = AdamasV2::SourceSpan.new(inline_gap.revision, inline_then.span.end_byte, inline_else.span.start_byte)
    nominal_if_assignment_source_text(inline_gap.revision, inline_else_gap).should eq("\n    else       ")
    inline_end = inline_control.end_span.not_nil!
    inline_end.start_byte.should eq(control.end_span.not_nil!.start_byte)
    inline_end.end_byte.should eq(control.end_span.not_nil!.end_byte)
    inline_control.span.end_byte.should eq(inline_end.end_byte)
    nominal_if_assignment_source_text(inline_gap.revision, inline_end).should eq("end")

    same_line_else_source = source.sub("1\n    else", "1     else")
    same_line_else_source.should_not eq(source)
    same_line_else_source.bytesize.should eq(source.bytesize)
    same_line_else_tree = nominal_if_assignment_rebase_tree(tree, same_line_else_source)
    same_line_else_tree.root.index.should eq(tree.root.index)
    same_line_else_tree.nodes.size.should eq(tree.nodes.size)
    same_line_else_control = same_line_else_tree.nodes.find(&.kind.if?).not_nil!
    same_line_else_control.ref.index.should eq(control.ref.index)
    same_line_else_control.children.map(&.index).should eq(control.children.map(&.index))
    same_line_condition, same_line_then, same_line_else = same_line_else_control.children.map do |ref|
      same_line_else_tree.resolve(ref)
    end
    same_line_condition.kind.bool_literal?.should be_true
    same_line_then.integer_literal.not_nil!.value.should eq(1_i64)
    same_line_else.integer_literal.not_nil!.value.should eq(2_i64)
    same_line_gap = AdamasV2::SourceSpan.new(
      same_line_else_tree.revision,
      same_line_then.span.end_byte,
      same_line_else.span.start_byte
    )
    nominal_if_assignment_source_text(same_line_else_tree.revision, same_line_gap).should eq("     else\n      ")
    same_line_end = same_line_else_control.end_span.not_nil!
    same_line_end.start_byte.should eq(control.end_span.not_nil!.start_byte)
    same_line_end.end_byte.should eq(control.end_span.not_nil!.end_byte)
    same_line_else_control.span.end_byte.should eq(same_line_end.end_byte)
    nominal_if_assignment_source_text(same_line_else_tree.revision, same_line_end).should eq("end")

    forged_sources = [
      {"comment-owned-condition", source.sub("if  true", "if #true")},
      {"condition-to-then", source.sub("if  true\n      1", "if  true       1")},
      {"else-keyword-missing", source.sub("else\n      2", "#lse\n      2")},
      {"else-body-to-end", source.sub("2\n    end", "2     end")},
    ]
    forged_sources.each do |label, forged_source|
      forged_source.should_not eq(source)
      forged_source.bytesize.should eq(source.bytesize)
      expect_raises(ArgumentError) do
        nominal_if_assignment_rebase_tree(tree, forged_source)
      end
    end
  end

  it "source-authenticates unless-else separators and the authored end token" do
    source = "class NominalUnlessElseGapProbe\n  def run : Int32\n    unless true\n      1\n    else\n      2\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.unless?).not_nil!

    identical = nominal_if_assignment_rebase_tree(tree, source)
    identical.root.index.should eq(tree.root.index)
    identical.nodes.size.should eq(tree.nodes.size)
    identical.resolve(identical.root).kind.class_def?.should be_true

    inline_gap_source = source.sub("else\n      2", "else       2")
    inline_gap_source.should_not eq(source)
    inline_gap_source.bytesize.should eq(source.bytesize)
    inline_gap = nominal_if_assignment_rebase_tree(tree, inline_gap_source)
    inline_gap.root.index.should eq(tree.root.index)
    inline_gap.nodes.size.should eq(tree.nodes.size)
    inline_gap.resolve(inline_gap.root).kind.class_def?.should be_true
    inline_control = inline_gap.nodes.find(&.kind.unless?).not_nil!
    inline_control.ref.index.should eq(control.ref.index)
    inline_control.children.map(&.index).should eq(control.children.map(&.index))
    inline_condition, inline_then, inline_else = inline_control.children.map { |ref| inline_gap.resolve(ref) }
    inline_condition.kind.bool_literal?.should be_true
    inline_then.integer_literal.not_nil!.value.should eq(1_i64)
    inline_else.integer_literal.not_nil!.value.should eq(2_i64)
    inline_else_gap = AdamasV2::SourceSpan.new(inline_gap.revision, inline_then.span.end_byte, inline_else.span.start_byte)
    nominal_if_assignment_source_text(inline_gap.revision, inline_else_gap).should eq("\n    else       ")
    inline_end = inline_control.end_span.not_nil!
    inline_end.start_byte.should eq(control.end_span.not_nil!.start_byte)
    inline_end.end_byte.should eq(control.end_span.not_nil!.end_byte)
    inline_control.span.end_byte.should eq(inline_end.end_byte)
    nominal_if_assignment_source_text(inline_gap.revision, inline_end).should eq("end")

    same_line_else_source = source.sub("1\n    else", "1     else")
    same_line_else_source.should_not eq(source)
    same_line_else_source.bytesize.should eq(source.bytesize)
    same_line_else_tree = nominal_if_assignment_rebase_tree(tree, same_line_else_source)
    same_line_else_tree.root.index.should eq(tree.root.index)
    same_line_else_tree.nodes.size.should eq(tree.nodes.size)
    same_line_else_control = same_line_else_tree.nodes.find(&.kind.unless?).not_nil!
    same_line_else_control.ref.index.should eq(control.ref.index)
    same_line_else_control.children.map(&.index).should eq(control.children.map(&.index))
    same_line_condition, same_line_then, same_line_else = same_line_else_control.children.map do |ref|
      same_line_else_tree.resolve(ref)
    end
    same_line_condition.kind.bool_literal?.should be_true
    same_line_then.integer_literal.not_nil!.value.should eq(1_i64)
    same_line_else.integer_literal.not_nil!.value.should eq(2_i64)
    same_line_gap = AdamasV2::SourceSpan.new(
      same_line_else_tree.revision,
      same_line_then.span.end_byte,
      same_line_else.span.start_byte
    )
    nominal_if_assignment_source_text(same_line_else_tree.revision, same_line_gap).should eq("     else\n      ")
    same_line_end = same_line_else_control.end_span.not_nil!
    same_line_end.start_byte.should eq(control.end_span.not_nil!.start_byte)
    same_line_end.end_byte.should eq(control.end_span.not_nil!.end_byte)
    same_line_else_control.span.end_byte.should eq(same_line_end.end_byte)
    nominal_if_assignment_source_text(same_line_else_tree.revision, same_line_end).should eq("end")

    forged_sources = [
      source.sub("unless true\n      1", "unless true       1"),
      source.sub("else\n      2", "#lse\n      2"),
      source.sub("2\n    end", "2     end"),
    ]
    forged_sources.each do |forged_source|
      forged_source.should_not eq(source)
      forged_source.bytesize.should eq(source.bytesize)
      error = expect_raises(ArgumentError) do
        nominal_if_assignment_rebase_tree(tree, forged_source)
      end
      error.message.not_nil!.should contain("block unless requires ordered branches and its exact owned end")
    end

    comment_end_source = <<-CRYSTAL
      class NominalUnlessElseEndProbe
        def run : Int32
          unless true
            1
          else
            2
            # end is only comment text
          end
          3
        end
      end
      CRYSTAL
    comment_end = nominal_if_assignment_parse(comment_end_source)
    comment_end.status.should eq(AdamasV2::ParseStatus::Complete), comment_end.issue.try(&.message)
    comment_tree = comment_end.tree.not_nil!
    comment_control = comment_tree.nodes.find(&.kind.unless?).not_nil!
    fake_end_start = comment_end_source.index("end is only comment text").not_nil!.to_i64
    fake_end_start += "end is only comment text".index("end").not_nil!.to_i64
    forged_end = AdamasV2::SourceSpan.new(comment_end.revision, fake_end_start, fake_end_start + 3)
    forged_span = AdamasV2::SourceSpan.new(
      comment_end.revision,
      comment_control.span.start_byte,
      forged_end.end_byte
    )

    error = expect_raises(ArgumentError) do
      forged_mutation = ->(node : AdamasV2::SyntaxNode) do
        if node.ref == comment_control.ref
          nominal_if_assignment_clone(node, forged_span, forged_end)
        else
          node
        end
      end
      nominal_if_assignment_rebuild(comment_tree, forged_mutation)
    end
    error.message.not_nil!.should contain("block unless requires ordered branches and its exact owned end")
  end

  it "keeps fresh local assignment under if outside scalar lowering" do
    source = "class NominalIfAssignmentLoweringProbe\n  def run(image : Int32) : Int32\n    if selected = image\n      selected\n    else\n      selected\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition = tree.resolve(control.children.first)
    assignment_target = tree.resolve(condition.children.first)
    assignment_value = tree.resolve(condition.children.last)
    parameter = AdamasV2::ScalarParameter.new(
      "image",
      AdamasV2::ScalarValueType::Int32,
      assignment_value.span,
      assignment_value.ref
    )

    lowering = AdamasV2::ScalarLowerer.new(result.revision).lower_roots(
      tree,
      [control.ref],
      control.span,
      [parameter]
    )
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should eq(condition.span)
    assignment_target.name.should eq("selected")
  end

  it "fails closed before native output for a fresh local assigned in if" do
    source = "class NominalIfAssignmentNativeProbe\n  def run(image : Int32) : Int32\n    if selected = image\n      selected\n    else\n      selected\n    end\n  end\nend\n"
    result = nominal_if_assignment_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    output = File.join(ENV["TMPDIR"], "nominal-if-assignment-native-#{Process.pid}")
    File.exists?(output).should be_false
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.assign?.should be_true

    native = AdamasV2::NativeSliceCompiler.new(NOMINAL_IF_ASSIGNMENT_NATIVE_MANIFEST).compile(
      result.revision,
      output,
      NOMINAL_IF_ASSIGNMENT_NATIVE_TARGET,
      "debug",
      true
    )
    native.success?.should be_false
    native.executable_path.should be_nil
    native.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end
end
