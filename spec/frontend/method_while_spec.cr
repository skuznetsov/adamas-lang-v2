require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def method_while_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-while", "mem://method-while/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_while_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def method_while_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  kind : AdamasV2::SyntaxNodeKind,
  end_span : AdamasV2::SourceSpan?,
  span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span || node.span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def method_while_assert_forged_outer_end_gap_rejected!(tree : AdamasV2::SyntaxTree) : Nil
  loops = tree.nodes.select(&.kind.while?).sort_by(&.span.start_byte)
  loops.size.should eq(2)
  outer = loops.first
  inner = loops.last
  inner_end = inner.span.end_byte
  inner_end_start = inner_end - "end".bytesize.to_i64
  String.new(tree.revision.bytes[inner_end_start.to_i...inner_end.to_i]).should eq("end")
  inner.end_span.should be_nil
  outer.end_span.should be_nil
  original_children = outer.children
  forged_span = AdamasV2::SourceSpan.new(tree.revision, outer.span.start_byte, inner_end)

  expect_raises(ArgumentError) do
    SyntaxTreeMutationHelpers.rebase_reachable(tree, "method-while-forged-end-gap") do |node|
      if node.ref == outer.ref
        forged = method_while_copy_node(node, node.children, node.kind, node.end_span, forged_span)
        forged.children.should eq(original_children)
        forged
      else
        node
      end
    end
  end
end

private def method_while_assert_unrepresented_end_gap_rejected!(tree : AdamasV2::SyntaxTree) : Nil
  loop_node = tree.nodes.find!(&.kind.while?)
  method_node = tree.nodes.find!(&.kind.method_def?)
  method_body = tree.resolve(method_node.children.last)
  method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  expressions = tree.resolve(method_body.children.first)
  expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
  expressions.children.size.should eq(2)
  expressions.children.first.should eq(loop_node.ref)
  trailing = tree.resolve(expressions.children.last)
  trailing.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

  gap_start = loop_node.span.end_byte.to_i
  gap_end = trailing.span.start_byte.to_i
  bytes = tree.revision.bytes.dup
  newline_end = gap_start + 1
  String.new(bytes[gap_start...newline_end]).should eq("\n")
  inserted_end = "end "
  (newline_end + inserted_end.bytesize).should be <= gap_end
  inserted_end.to_slice.each_with_index { |byte, index| bytes[newline_end + index] = byte }
  forged_revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-while-forged-gap", "mem://method-while/forged-gap", "root"),
    bytes
  )

  arena = AdamasV2::SyntaxArenaBuilder.new(forged_revision, AdamasV2::ParseBudget.new)
  refs = [] of AdamasV2::NodeRef
  tree.nodes.each do |node|
    node.multi_assignment_layout.should be_nil
    node.external_parameter_name.should be_nil
    children = node.children.map { |child| refs[child.index.to_i] }
    span = AdamasV2::SourceSpan.new(forged_revision, node.span.start_byte, node.span.end_byte)
    name_span = node.name_span.try { |candidate| AdamasV2::SourceSpan.new(forged_revision, candidate.start_byte, candidate.end_byte) }
    end_span = node.end_span.try { |candidate| AdamasV2::SourceSpan.new(forged_revision, candidate.start_byte, candidate.end_byte) }
    header_span = node.header_span.try { |candidate| AdamasV2::SourceSpan.new(forged_revision, candidate.start_byte, candidate.end_byte) }
    refs << arena.append(
      node.kind,
      span,
      name: node.name,
      value: node.value,
      children: children,
      call_form: node.call_form,
      name_span: name_span,
      path_is_absolute: node.path_is_absolute,
      is_struct: node.is_struct,
      is_abstract: node.is_abstract,
      visibility: node.visibility,
      end_span: end_span,
      integer_literal: node.integer_literal,
      block_parameters: node.block_parameters,
      header_span: header_span
    )
  end

  forged_loop = arena.node_for(refs[loop_node.ref.index.to_i])
  forged_loop.children.map(&.index).should eq(loop_node.children.map(&.index))
  forged_expressions = arena.node_for(refs[expressions.ref.index.to_i])
  forged_expressions.children.map(&.index).should eq(expressions.children.map(&.index))
  String.new(forged_revision.bytes[gap_start...gap_start + "\nend ".bytesize]).should eq("\nend ")

  error = expect_raises(ArgumentError) do
    arena.finish(refs[tree.root.index.to_i])
  end
  error.message.not_nil!.should eq("Expressions nodes require multiple source-separated children and no payload")
end

describe "method-body while boundary" do
  it "keeps nested method-level if and while nodes source-owned with ordered children" do
    source = <<-CRYSTAL
      class MethodWhileProbe
        def run
          i = 0
          total = 0
          while i < 3
            if i == 1
              j = 0
              while j < 2
                total = total + 1
                j = j + 1
              end
            else
              total = total + i
            end
            i = i + 1
          end
          total
        end
      end
      CRYSTAL

    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loops = tree.nodes.select(&.kind.while?).sort_by(&.span.start_byte)
    loops.size.should eq(2)

    outer = loops.first
    outer.children.size.should eq(2)
    outer_condition = tree.resolve(outer.children[0])
    outer_condition.kind.call?.should be_true
    outer_body = tree.resolve(outer.children[1])
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    outer_body.children.size.should eq(2)
    conditional = tree.resolve(outer_body.children[0])
    conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    conditional.children.size.should eq(3)

    then_body = tree.resolve(conditional.children[1])
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    then_body.children.size.should eq(2)
    then_body.children.last.should eq(loops.last.ref)
    inner = tree.resolve(then_body.children.last)
    inner.children.size.should eq(2)
    tree.resolve(inner.children[0]).kind.call?.should be_true
    inner_body = tree.resolve(inner.children[1])
    inner_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    inner_body.children.size.should eq(2)

    outer_text = "while i < 3\n      if i == 1\n        j = 0\n        while j < 2\n          total = total + 1\n          j = j + 1\n        end\n      else\n        total = total + i\n      end\n      i = i + 1\n    end"
    inner_text = "while j < 2\n          total = total + 1\n          j = j + 1\n        end"
    method_while_source_text(result, outer.span).should eq(outer_text)
    method_while_source_text(result, inner.span).should eq(inner_text)
    outer.span.start_byte.should eq(source.index("while i < 3").not_nil!.to_i64)
    inner.span.start_byte.should eq(source.index("while j < 2").not_nil!.to_i64)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "admits direct, if-nested, and unless-nested While inside do blocks with source-owned spans" do
    sources = [
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              while false
                1
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              if true
                while false
                  1
                end
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              unless false
                while false
                  1
                end
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
    ]

    sources.each do |source|
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.call_with_block?).should eq(1)
      tree.nodes.count(&.kind.while?).should eq(2)
      call_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
      block = tree.resolve(call_block.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      loop_node = tree.nodes.find do |candidate|
        candidate.kind.while? && candidate.span.start_byte >= block.span.start_byte && candidate.span.end_byte <= block.span.end_byte
      end.not_nil!
      loop_node.children.size.should eq(2)
      condition = tree.resolve(loop_node.children.first)
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      condition.value.should eq("false")
      loop_body = tree.resolve(loop_node.children.last)
      loop_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      loop_body.value.should eq("1")
      (loop_node.span.start_byte >= block.span.start_byte).should be_true
      (loop_node.span.end_byte <= block.span.end_byte).should be_true
      method_while_source_text(result, loop_node.span).should start_with("while false")
      loop_end_start = loop_node.span.end_byte - "end".bytesize.to_i64
      loop_end = AdamasV2::SourceSpan.new(result.revision, loop_end_start, loop_node.span.end_byte)
      method_while_source_text(result, loop_end).should eq("end")
      method_while_source_text(result, block.end_span.not_nil!).should eq("end")
      outside_loop = tree.nodes.find do |candidate|
        candidate.kind.while? && candidate.ref != loop_node.ref
      end.not_nil!
      outside_loop.span.start_byte.should be > call_block.span.end_byte
    end
  end

  it "restores method-level while admission after an ordinary do block" do
    source = <<-CRYSTAL
      class MethodWhileCallBlockResumeProbe
        def run
          loop do
            1
          end
          i = 0
          while i < 1
            i = i + 1
          end
          i
        end
      end
      CRYSTAL

    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.while?).should eq(1)
    call_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    tree.nodes.find(&.kind.while?).not_nil!.span.start_byte.should be > call_block.span.end_byte
  end

  it "accepts a physical semicolon as a method-body while separator" do
    source = "class MethodWhileSemicolonProbe\n  def run\n    while false; 1; end\n    7\n  end\nend\n"
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop = tree.nodes.find(&.kind.while?).not_nil!
    method_while_source_text(result, loop.span).should eq("while false; 1; end")
    tree.resolve(loop.children[0]).kind.bool_literal?.should be_true
    tree.resolve(loop.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "admits direct, nested, elsif, source-extracted, and nonfinal-method Returns through ordinary method While bodies" do
    expected_returns = {
      "return_while_direct"           => 1,
      "return_while_nested"           => 2,
      "return_while_elsif"            => 2,
      "return_while_lex_scan_witness" => 1,
      "return_while_nonfinal_method"  => 1,
    }

    expected_returns.each do |name, expected_count|
      source = File.read(File.join(__DIR__, "fixtures/parser_source_span_full_file", "#{name}.cr"))
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      returns = tree.nodes.select(&.kind.return?)
      returns.size.should eq(expected_count)
      returns.each do |node|
        method_while_source_text(result, node.span).should start_with("return")
      end
      tree.nodes.count(&.kind.while?).should be > 0
    end
  end

  it "rejects value-required Return slots and parses callback and Proc-body Returns in While" do
    value_required_sources = [
      <<-CRYSTAL,
        class ReturnWhileConditionRefusalProbe
          def run : Int32
            while return 1
              0
            end
            0
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileAssignmentRhsRefusalProbe
          def run : Int32
            value = 0
            while true
              value = return 1
            end
            value
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileOpAssignRhsRefusalProbe
          def run : Int32
            value = 0
            while true
              value += return 1
            end
            value
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class ReturnWhileCallArgumentRefusalProbe
          def run : Int32
            value = 0
            while true
              consume(return value)
            end
            value
          end
        end
        CRYSTAL
    ]

    value_required_sources.each do |source|
      result = method_while_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    end

    measured_owner_sources = [
      {
        "callback",
        <<-CRYSTAL,
          class ReturnWhileCallbackRefusalProbe
            def run : Int32
              while true
                consume do
                  return 1
                end
              end
              0
            end
          end
          CRYSTAL
        "return 1",
      },
      {
        "proc",
        <<-CRYSTAL,
          class ReturnWhileProcRefusalProbe
            def run : Int32
              while true
                callback = ->(value : Int32) { return value }
              end
              0
            end
          end
          CRYSTAL
        "return value",
      },
    ]

    measured_owner_sources.each do |label, source, expected_return|
      result = method_while_parse(source)
      if label == "proc"
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        result.issue.should be_nil
        tree = result.tree.not_nil!
        loop_node = tree.nodes.find!(&.kind.while?)
        assignment = tree.nodes.find do |node|
          node.kind.assign? && node.children.size == 2 &&
            tree.resolve(node.children.first).name == "callback"
        end.not_nil!
        assignment.span.start_byte.should be > loop_node.span.start_byte
        assignment.span.end_byte.should be < loop_node.span.end_byte
        tree.resolve(assignment.children.first).name.should eq("callback")
        proc = tree.resolve(assignment.children.last)
        proc.kind.to_s.should eq("ProcLiteral")
        proc_children = proc.children.map { |ref| tree.resolve(ref) }
        proc_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])
        parameter = proc_children[1]
        parameter.name.should eq("value")
        body = proc_children.last
        body.children.size.should eq(1)
        returned = tree.resolve(body.children.first)
        returned.kind.return?.should be_true
        method_while_source_text(result, returned.span).should eq(expected_return)
        returned.children.size.should eq(1)
        value = tree.resolve(returned.children.first)
        value.kind.var?.should be_true
        value.name.should eq("value")
        method_while_source_text(result, value.span).should eq("value")
        next
      end

      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.issue.should be_nil
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.while?).should eq(1), label
      returns = tree.nodes.select(&.kind.return?)
      returns.size.should eq(1), label
      returned = returns.first
      method_while_source_text(result, returned.span).should eq(expected_return), label
      returned.span.validate_for!(result.revision)
      tree.nodes.any?(&.kind.call_with_block?).should be_true
    end
  end

  it "rejects If/Unless kind mutations when their source opener disagrees" do
    source = <<-CRYSTAL
      class ReturnWhileControlSourceProbe
        def run(flag : Bool)
          while true
            if flag
              return 1
            end
            unless flag
              return 2
            end
          end
        end
      end
      CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    controls = tree.nodes.select { |node| node.kind.if? || node.kind.unless? }
    controls.size.should eq(2)

    controls.each do |control|
      original_kind = control.kind
      forged_kind = original_kind.if? ? AdamasV2::SyntaxNodeKind::Unless : AdamasV2::SyntaxNodeKind::If
      method_while_source_text(result, control.span).should start_with(original_kind.if? ? "if" : "unless")
      expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-#{original_kind}") do |node|
          if node.ref == control.ref
            forged = method_while_copy_node(node, node.children, forged_kind, node.end_span)
            forged.children.should eq(control.children)
            forged
          else
            node
          end
        end
      end
    end
  end

  it "rejects malformed While edges and callable-kind mutations through SyntaxTree construction" do
    source = <<-CRYSTAL
      class ReturnWhileNearestOwnerProbe
        def run
          while true
            return 1
          end
        end
      end
      CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop_node = tree.nodes.find!(&.kind.while?)
    method_node = tree.nodes.find!(&.kind.method_def?)

    # Swapping source-ordered condition/body edges keeps both refs unique and
    # reachable; SyntaxTree must reject the forged ownership/slot relationship.
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-while-edge-order") do |node|
        if node.ref == loop_node.ref
          children = node.children.reverse
          method_while_copy_node(node, children, node.kind, node.end_span)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-callable-kind") do |node|
        if node.ref == method_node.ref
          method_while_copy_node(
            node, node.children, AdamasV2::SyntaxNodeKind::FunctionDef, node.end_span
          )
        else
          node
        end
      end
    end
  end

  it "rejects a forged While end that hides a control token between method statements" do
    fixture = "spec/frontend/fixtures/parser_source_span_full_file/return_while_forged_end_gap.cr"
    source = File.read(fixture)
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    method_while_assert_forged_outer_end_gap_rejected!(result.tree.not_nil!)
  end

  it "rejects an unrepresented end in the generic MethodBody Expressions separator" do
    source = <<-CRYSTAL
      class MethodWhileHiddenEndSeparatorProbe
        def run : Int32
          while true
            return 1
          end
                    0
        end
      end
      CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    method_while_assert_unrepresented_end_gap_rejected!(result.tree.not_nil!)
  end

  it "accepts complete comment and semicolon separators on the Return statement route" do
    source = <<-CRYSTAL
      class ReturnWhileSeparatorProbe
        def run : Int32
          while true
            return 1; 2
          end # loop end
          # method statement separator
          3
        end
      end
    CRYSTAL
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count(&.kind.return?).should eq(1)
  end
end
