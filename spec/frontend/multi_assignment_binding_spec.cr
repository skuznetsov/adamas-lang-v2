require "../spec_helper"

private def multi_assignment_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-binding", "mem://multi-assignment/binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multi_assignment_binding_text(result : AdamasV2::ParseResult, node : AdamasV2::SyntaxNode) : String
  span = node.span
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def multi_assignment_binding_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = multi_assignment_binding_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result
end

describe "multi-assignment binding ownership" do
  it "does not read targets and preserves progressive RHS bindings through nominal and callback scopes" do
    source = <<-CRYSTAL
      root_first, root_second = root_first, root_second
      use root_first, root_second
      class Capture
        value = root_first + root_second
      end
      ->(item : Int32) { root_first + root_second }
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "root-progressive-capture")
    tree = result.tree.not_nil!

    multi = tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = multi.multi_assignment_layout.not_nil!
    layout.target_count.should eq(2)
    multi_assignment_binding_text(result, multi).should eq("root_first, root_second = root_first, root_second")
    multi.children.size.should eq(4)

    targets = multi.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
    targets.map(&.name).should eq(["root_first", "root_second"])
    targets.each { |target| target.kind.should eq(AdamasV2::SyntaxNodeKind::Var) }

    rhs = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    rhs.size.should eq(2)
    rhs[0].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rhs[0].call_form.should eq(AdamasV2::CallForm::Implicit)
    rhs[0].name.should eq("root_first")
    rhs[1].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    rhs[1].name.should eq("root_second")

    use_call = tree.nodes.find { |node| node.kind.call? && node.name == "use" }.not_nil!
    use_arguments = use_call.children.map { |ref| tree.resolve(ref) }
    use_arguments.map(&.name).should eq(["root_first", "root_second"])
    use_arguments.each { |argument| argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var) }

    nominal_assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        multi_assignment_binding_text(result, tree.resolve(node.children.first)) == "value"
    end.not_nil!
    nominal_value = tree.resolve(nominal_assignment.children.last)
    nominal_value.name.should eq("+")
    nominal_value.children.map { |ref| tree.resolve(ref) }.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::Var,
    ])

    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    captured_names = tree.nodes.select do |node|
      node.kind.var? && (node.name == "root_first" || node.name == "root_second") &&
        proc_literal.span.start_byte < node.span.start_byte && node.span.end_byte <= proc_literal.span.end_byte
    end.sort_by(&.span.start_byte).map(&.name)
    captured_names.should eq(["root_first", "root_second"])
  end

  it "binds method-local multi-assignment targets for later reads" do
    source = <<-CRYSTAL
      class MethodBindings
        def calculate(receiver : Receiver)
          local_first, local_second = 1, 2
          local_first + local_second
          receiver.each { |item| local_first + local_second }
        end
      end
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "method-local-values")
    tree = result.tree.not_nil!
    multi = tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = multi.multi_assignment_layout.not_nil!
    layout.target_count.should eq(2)
    multi.children[0...layout.target_count].map { |ref| tree.resolve(ref).name }.should eq([
      "local_first",
      "local_second",
    ])

    reads = tree.nodes.select do |node|
      node.kind.var? && (node.name == "local_first" || node.name == "local_second") &&
        node.span.start_byte > multi.span.end_byte
    end.sort_by(&.span.start_byte)
    reads.map(&.name).should eq([
      "local_first",
      "local_second",
      "local_first",
      "local_second",
    ])

    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block_expression = tree.resolve(block.children.first)
    block_expression.name.should eq("+")
    block_reads = block_expression.children.map { |ref| tree.resolve(ref) }
    block_reads.map(&.name).should eq(["local_first", "local_second"])
    block_reads.each { |read| read.kind.should eq(AdamasV2::SyntaxNodeKind::Var) }
  end

  it "keeps root locals out of later method scopes" do
    source = <<-CRYSTAL
      outer_value, other_value = 1, 2
      class IsolatedMethod
        def read
          outer_value
        end
      end
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "method-scope-reset")
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
    body = tree.resolve(method.children.last)
    implicit_read = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "outer_value" &&
        body.span.start_byte <= node.span.start_byte && node.span.end_byte <= body.span.end_byte
    end.not_nil!
    implicit_read.children.should be_empty
  end
end
