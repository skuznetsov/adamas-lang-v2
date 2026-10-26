require "../spec_helper"

private def assignment_entry_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-entry", "mem://assignment-entry/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def assignment_entry_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = assignment_entry_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.should_not be_nil
  result
end

private def assignment_entry_text(
  result : AdamasV2::ParseResult,
  range : AdamasV2::SourceSpan | AdamasV2::RawByteRange,
) : String
  range.validate_for!(result.revision)
  String.new(result.revision.bytes[range.start_byte.to_i...range.end_byte.to_i])
end

private def assignment_entry_node!(
  result : AdamasV2::ParseResult,
  kind : AdamasV2::SyntaxNodeKind,
  source_text : String,
) : AdamasV2::SyntaxNode
  result.tree.not_nil!.nodes.find do |node|
    node.kind == kind && assignment_entry_text(result, node.span) == source_text
  end.not_nil!
end

private def assignment_entry_assignment!(
  result : AdamasV2::ParseResult,
  target_text : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  tree.nodes.find do |node|
    node.kind.assign? && node.children.size == 2 &&
      assignment_entry_text(result, tree.resolve(node.children.first).span) == target_text
  end.not_nil!
end

private def assignment_entry_unsupported!(
  source : String,
  label : String,
  message : String,
  diagnostic_start : Int64,
  diagnostic_text : String,
) : AdamasV2::ParseResult
  result = assignment_entry_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue.message.should eq(message)
  issue.range.validate_for!(result.revision)
  assignment_entry_text(result, issue.range).should eq(diagnostic_text)
  issue.range.start_byte.should eq(diagnostic_start)
  issue.range.end_byte.should eq(diagnostic_start + diagnostic_text.bytesize.to_i64)
  result.root.should be_nil
  result.tree.should be_nil
  result
end

describe "scalar assignment entry preservation" do
  it "keeps root right-association, source spans, and later local reads" do
    source = "outer = inner = 1\nouter\ninner\n"
    result = assignment_entry_complete!(source, "root-right-association")
    tree = result.tree.not_nil!
    outer = assignment_entry_node!(result, AdamasV2::SyntaxNodeKind::Assign, "outer = inner = 1")
    inner = assignment_entry_node!(result, AdamasV2::SyntaxNodeKind::Assign, "inner = 1")
    outer.children.size.should eq(2)
    tree.resolve(outer.children.first).name.should eq("outer")
    tree.resolve(outer.children.last).ref.should eq(inner.ref)
    tree.resolve(inner.children.first).name.should eq("inner")
    assignment_entry_text(result, outer.span).should eq("outer = inner = 1")
    assignment_entry_text(result, inner.span).should eq("inner = 1")

    {"outer", "inner"}.each do |name|
      later_start = source.index("\n#{name}\n").not_nil!.to_i64 + 1
      later_read = tree.nodes.find do |node|
        node.kind.var? && node.name == name && node.span.start_byte == later_start
      end.not_nil!
      assignment_entry_text(result, later_read.span).should eq(name)
    end
  end

  it "rejects a fresh local read while its assignment is initializing" do
    source = "class AssignmentEntrySelfInit\n  def run\n    fresh = fresh\n  end\nend\n"
    result = assignment_entry_parse(source, "self-initialization")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    issue.message.should eq("fresh is read before initialization")
    rhs_start = source.rindex("fresh").not_nil!.to_i64
    issue.range.start_byte.should eq(rhs_start)
    issue.range.end_byte.should eq(rhs_start + "fresh".bytesize.to_i64)
    assignment_entry_text(result, issue.range).should eq("fresh")
    result.root.should be_nil
    result.tree.should be_nil
  end

  it "preserves local, IVar, CVar, and index-write target ownership in a method" do
    source = <<-CRYSTAL
      class AssignmentEntryTargets
        def run(value, items, index)
          local = value
          @field = local
          @@shared = local
          items[index] = @field
          local
        end
      end
      CRYSTAL
    result = assignment_entry_complete!(source, "method-target-kinds")
    tree = result.tree.not_nil!

    local = assignment_entry_node!(result, AdamasV2::SyntaxNodeKind::Assign, "local = value")
    ivar = assignment_entry_node!(result, AdamasV2::SyntaxNodeKind::Assign, "@field = local")
    cvar = assignment_entry_node!(result, AdamasV2::SyntaxNodeKind::Assign, "@@shared = local")
    tree.resolve(local.children.first).kind.var?.should be_true
    tree.resolve(ivar.children.first).kind.instance_variable?.should be_true
    tree.resolve(cvar.children.first).kind.class_variable?.should be_true
    [local, ivar, cvar].each do |assignment|
      assignment.children.size.should eq(2)
      assignment_entry_text(result, assignment.span).should eq(
        assignment_entry_text(result, tree.resolve(assignment.children.first).span) + " = " +
        assignment_entry_text(result, tree.resolve(assignment.children.last).span)
      )
    end

    index_write = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_write?) == true
    end.not_nil!
    index_write.name.should eq("[]=")
    index_write.children.size.should eq(3)
    assignment_entry_text(result, index_write.span).should eq("items[index] = @field")
    final_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "local" && node.span.start_byte > local.span.end_byte
    end.not_nil!
    assignment_entry_text(result, final_read.span).should eq("local")
  end

  it "keeps direct and nested method RHS callbacks distinct" do
    direct_source = <<-CRYSTAL
      class AssignmentEntryDirectBlock
        def run(items)
          result = items.each do |item|
            item
          end
        end
      end
      CRYSTAL
    direct = assignment_entry_complete!(direct_source, "direct-method-block")
    direct_tree = direct.tree.not_nil!
    direct_assignment = assignment_entry_assignment!(direct, "result")
    assignment_entry_text(direct, direct_assignment.span).should start_with("result = items.each do |item|")
    assignment_entry_text(direct, direct_assignment.span).should end_with("end")
    direct_value = direct_tree.resolve(direct_assignment.children.last)
    direct_value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    direct_block = direct_tree.resolve(direct_value.children.last)
    direct_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    direct_block.block_parameters.map(&.name).should eq(["item"])

    nested_local_source = <<-CRYSTAL
      class AssignmentEntryNestedLocal
        def run(items)
          outer = inner = items.each do |item|
            item
          end
        end
      end
      CRYSTAL
    nested_local = assignment_entry_complete!(nested_local_source, "nested-local-method-block")
    nested_local_tree = nested_local.tree.not_nil!
    nested_outer = assignment_entry_assignment!(nested_local, "outer")
    nested_outer.children.size.should eq(2)
    nested_inner = nested_local_tree.resolve(nested_outer.children.last)
    nested_inner.kind.assign?.should be_true
    nested_local_tree.resolve(nested_inner.children.first).name.should eq("inner")
    nested_value = nested_local_tree.resolve(nested_inner.children.last)
    nested_value.kind.call_with_block?.should be_true
    assignment_entry_text(nested_local, nested_outer.span).should start_with("outer = inner = items.each do |item|")
    assignment_entry_text(nested_local, nested_outer.span).should end_with("end")

    nested_ivar_source = <<-CRYSTAL
      class AssignmentEntryNestedIvar
        def run(items)
          outer = @inner = items.each do |item|
            item
          end
        end
      end
      CRYSTAL
    nested_ivar = assignment_entry_complete!(nested_ivar_source, "nested-ivar-method-block")
    nested_tree = nested_ivar.tree.not_nil!
    outer = assignment_entry_assignment!(nested_ivar, "outer")
    assignment_entry_text(nested_ivar, outer.span).should start_with("outer = @inner = items.each do |item|")
    assignment_entry_text(nested_ivar, outer.span).should end_with("end")
    inner = nested_tree.resolve(outer.children.last)
    inner.kind.assign?.should be_true
    nested_tree.resolve(inner.children.first).kind.instance_variable?.should be_true
    nested_tree.resolve(inner.children.last).kind.call_with_block?.should be_true

    nested_local_ivar_source = <<-CRYSTAL
      class AssignmentEntryNestedLocalIvar
        def run(items)
          @outer = inner = items.each do |item|
            item
          end
        end
      end
      CRYSTAL
    nested_local_ivar = assignment_entry_complete!(nested_local_ivar_source, "nested-local-under-ivar-block")
    nested_local_ivar_tree = nested_local_ivar.tree.not_nil!
    ivar_outer = assignment_entry_assignment!(nested_local_ivar, "@outer")
    ivar_outer.children.size.should eq(2)
    nested_local_ivar_tree.resolve(ivar_outer.children.first).kind.instance_variable?.should be_true
    local_inner = nested_local_ivar_tree.resolve(ivar_outer.children.last)
    local_inner.kind.assign?.should be_true
    nested_local_ivar_tree.resolve(local_inner.children.first).name.should eq("inner")
    nested_local_ivar_tree.resolve(local_inner.children.last).kind.call_with_block?.should be_true
    assignment_entry_text(nested_local_ivar, ivar_outer.span).should start_with("@outer = inner = items.each do |item|")
    assignment_entry_text(nested_local_ivar, ivar_outer.span).should end_with("end")
  end

  it "composes Begin/rescue assignment with ordinary method and call-block expressions" do
    proc_source = "->(seed : Int32) { value = begin\nseed\nrescue error : Fault\nseed\nend }"
    proc_result = assignment_entry_complete!(proc_source, "direct-proc-begin")
    proc_tree = proc_result.tree.not_nil!
    proc_assignment = proc_tree.nodes.find(&.kind.assign?).not_nil!
    proc_value = proc_tree.resolve(proc_assignment.children.last)
    proc_value.kind.to_s.should eq("ExceptionHandler")
    assignment_entry_text(proc_result, proc_value.header_span.not_nil!).should eq("begin")

    method_block_source = <<-CRYSTAL
      class AssignmentEntryMethodBegin
        def run
          value = 1
          value.tap do
            result = begin
              value
            rescue error : Fault
              value
            end
            result
          end
        end
      end
      CRYSTAL
    method_block = assignment_entry_complete!(method_block_source, "method-call-block-begin")
    method_tree = method_block.tree.not_nil!
    handler = method_tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    assignment_entry_text(method_block, handler.header_span.not_nil!).should eq("begin")
    assignment_entry_text(method_block, handler.end_span.not_nil!).should eq("end")

    method_source = "class AssignmentEntryMethodBegin\n  def run\n    result = begin\n      work\n    rescue error : Fault\n      work\n    end\n  end\nend\n"
    method_result = assignment_entry_complete!(method_source, "method-begin-assignment")
    method_tree = method_result.tree.not_nil!
    method_assignment = assignment_entry_assignment!(method_result, "result")
    method_handler = method_tree.resolve(method_assignment.children.last)
    method_handler.kind.to_s.should eq("ExceptionHandler")
    assignment_entry_text(method_result, method_handler.span).should eq("begin\n      work\n    rescue error : Fault\n      work\n    end")
    method_assignment.span.start_byte.should eq(method_source.index("result =").not_nil!.to_i64)
    method_assignment.span.end_byte.should eq(method_handler.span.end_byte)
  end

  it "keeps method postfix and method control assignment slots source-owned" do
    source = <<-CRYSTAL
      class AssignmentEntryControls
        def run(value, enabled)
          result = 1 if enabled
          if selected = value
            selected
          else
            0
          end
          while index = next_index
            break
          end
          case item = value
          when 1
            item
          else
            0
          end
        end
      end
      CRYSTAL
    result = assignment_entry_complete!(source, "method-control-assignments")
    tree = result.tree.not_nil!

    postfix_if = tree.nodes.find do |node|
      node.kind.if? && assignment_entry_text(result, node.span) == "result = 1 if enabled"
    end.not_nil!
    postfix_if.children.size.should eq(3)
    assignment_entry_text(result, tree.resolve(postfix_if.children[1]).span).should eq("result = 1")

    block_if = tree.nodes.find do |node|
      node.kind.if? && assignment_entry_text(result, node.span).starts_with?("if selected = value")
    end.not_nil!
    tree.resolve(block_if.children.first).kind.assign?.should be_true
    assignment_entry_text(result, tree.resolve(block_if.children.first).span).should eq("selected = value")

    loop = tree.nodes.find(&.kind.while?).not_nil!
    tree.resolve(loop.children.first).kind.assign?.should be_true
    assignment_entry_text(result, tree.resolve(loop.children.first).span).should eq("index = next_index")

    case_node = tree.nodes.find(&.kind.case?).not_nil!
    subject = tree.resolve(case_node.children.first)
    subject.kind.assign?.should be_true
    assignment_entry_text(result, subject.span).should eq("item = value")
  end

  it "records plain versus grouped Case-subject postfix ownership before refactoring" do
    plain_source = "class AssignmentEntryPlainCaseSubject\n def run(value, enabled)\n  case item = value if enabled\n  when 1\n   item\n  else\n   0\n  end\n end\nend\n"
    plain = assignment_entry_complete!(plain_source, "plain-case-subject-postfix")
    plain_tree = plain.tree.not_nil!
    plain_case = plain_tree.nodes.find(&.kind.case?).not_nil!
    plain_assignment = plain_tree.resolve(plain_case.children.first)
    plain_assignment.kind.assign?.should be_true
    assignment_entry_text(plain, plain_assignment.span).should eq("item = value if enabled")
    plain_rhs = plain_tree.resolve(plain_assignment.children.last)
    plain_rhs.kind.if?.should be_true
    assignment_entry_text(plain, plain_rhs.span).should eq("value if enabled")
    plain_rhs.children.size.should eq(3)
    plain_tree.resolve(plain_rhs.children.first).name.should eq("enabled")
    plain_tree.resolve(plain_rhs.children[1]).name.should eq("value")
    plain_tree.resolve(plain_rhs.children[2]).kind.nop?.should be_true

    grouped_source = "class AssignmentEntryGroupedCaseSubject\n def run(value, enabled)\n  case (item = value) if enabled\n  when 1\n   item\n  else\n   0\n  end\n end\nend\n"
    grouped = assignment_entry_complete!(grouped_source, "grouped-case-subject-postfix")
    grouped_tree = grouped.tree.not_nil!
    grouped_case = grouped_tree.nodes.find(&.kind.case?).not_nil!
    grouped_subject = grouped_tree.resolve(grouped_case.children.first)
    grouped_subject.kind.if?.should be_true
    assignment_entry_text(grouped, grouped_subject.span).should eq("(item = value) if enabled")
    grouped_subject.children.size.should eq(3)
    grouped_tree.resolve(grouped_subject.children.first).name.should eq("enabled")
    grouped_body = grouped_tree.resolve(grouped_subject.children[1])
    grouped_body.kind.expressions_paren?.should be_true
    assignment_entry_text(grouped, grouped_body.span).should eq("(item = value)")
    grouped_assignment = grouped_tree.resolve(grouped_body.children.first)
    grouped_assignment.kind.assign?.should be_true
    assignment_entry_text(grouped, grouped_assignment.span).should eq("item = value")
    grouped_tree.resolve(grouped_subject.children[2]).kind.nop?.should be_true
  end

  it "admits right-associative local assignments in Proc value slots" do
    grouped_source = "->(seed : Int32) { value = (begin\nseed\nrescue error : Fault\nseed\nend) }"
    grouped = assignment_entry_complete!(grouped_source, "grouped-proc-begin-rhs")
    grouped_tree = grouped.tree.not_nil!
    grouped_assignment = assignment_entry_assignment!(grouped, "value")
    grouped_value = grouped_tree.resolve(grouped_assignment.children.last)
    grouped_value.kind.expressions_paren?.should be_true
    assignment_entry_text(grouped, grouped_value.span).should eq("(begin\nseed\nrescue error : Fault\nseed\nend)")
    grouped_handler = grouped_tree.resolve(grouped_value.children.first)
    grouped_handler.kind.to_s.should eq("ExceptionHandler")
    assignment_entry_text(grouped, grouped_handler.header_span.not_nil!).should eq("begin")
    assignment_entry_text(grouped, grouped_handler.end_span.not_nil!).should eq("end")
    grouped_assignment.span.end_byte.should eq(grouped_value.span.end_byte)

    nested_source = "->(seed : Int32) { outer = inner = begin\nseed\nrescue error : Fault\nseed\nend }"
    nested = assignment_entry_complete!(nested_source, "proc-nested-assignment-begin-rhs")
    nested_tree = nested.tree.not_nil!
    outer = assignment_entry_node!(
      nested,
      AdamasV2::SyntaxNodeKind::Assign,
      "outer = inner = begin\nseed\nrescue error : Fault\nseed\nend"
    )
    outer.children.size.should eq(2)
    nested_tree.resolve(outer.children.first).name.should eq("outer")
    inner = nested_tree.resolve(outer.children.last)
    inner.kind.assign?.should be_true
    inner.children.size.should eq(2)
    nested_tree.resolve(inner.children.first).name.should eq("inner")
    handler = nested_tree.resolve(inner.children.last)
    handler.kind.to_s.should eq("ExceptionHandler")
    assignment_entry_text(nested, handler.header_span.not_nil!).should eq("begin")
    assignment_entry_text(nested, handler.end_span.not_nil!).should eq("end")
    assignment_entry_text(nested, outer.span).should eq("outer = inner = begin\nseed\nrescue error : Fault\nseed\nend")

    plain_nested_source = "->(seed : Int32) { outer = inner = seed }"
    plain_nested = assignment_entry_complete!(plain_nested_source, "proc-nested-assignment-control")
    plain_tree = plain_nested.tree.not_nil!
    plain_outer = assignment_entry_node!(
      plain_nested,
      AdamasV2::SyntaxNodeKind::Assign,
      "outer = inner = seed"
    )
    plain_tree.resolve(plain_outer.children.first).name.should eq("outer")
    plain_inner = plain_tree.resolve(plain_outer.children.last)
    plain_inner.kind.assign?.should be_true
    plain_tree.resolve(plain_inner.children.first).name.should eq("inner")
    seed = plain_tree.resolve(plain_inner.children.last)
    seed.kind.var?.should be_true
    seed.name.should eq("seed")
    assignment_entry_text(plain_nested, plain_outer.span).should eq("outer = inner = seed")
  end

  it "refuses the Proc-literal MultiAssign host before parsing its RHS" do
    source = "->(seed : Int32) { left, right = 1, begin\nseed\nrescue error : Fault\nseed\nend }"
    assignment_entry_unsupported!(
      source,
      "proc-multi-assignment-host",
      "same-line Proc literal body syntax is outside the SourceSpan slice",
      source.index("left, right").not_nil!.to_i64 + 4,
      ","
    )
  end

  it "admits a Begin expression as the final method MultiAssign value" do
    source = <<-CRYSTAL
      class AssignmentEntryMethodMultiBegin
        def run(seed : Int32)
          left, right = 1, begin
            seed
          rescue error : Fault
            seed
          end
        end
      end
      CRYSTAL
    result = assignment_entry_complete!(source, "method-multi-assignment-begin-rhs")
    tree = result.tree.not_nil!
    multi = tree.nodes.find(&.kind.multi_assign?).not_nil!
    multi_text = assignment_entry_text(result, multi.span)
    multi_text.starts_with?("left, right = 1, begin").should be_true
    multi_text.ends_with?("end").should be_true
    multi.children.size.should eq(4)
    tree.resolve(multi.children[0]).name.should eq("left")
    tree.resolve(multi.children[1]).name.should eq("right")
    first_value = tree.resolve(multi.children[2])
    first_value.integer_literal.should_not be_nil
    handler = tree.resolve(multi.children[3])
    handler.kind.to_s.should eq("ExceptionHandler")
    assignment_entry_text(result, handler.header_span.not_nil!).should eq("begin")
    assignment_entry_text(result, handler.end_span.not_nil!).should eq("end")
    multi.span.start_byte.should eq(source.index("left, right").not_nil!.to_i64)
    multi.span.end_byte.should eq(handler.span.end_byte)
  end
end
