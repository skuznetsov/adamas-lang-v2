require "../spec_helper"

private def class_variable_op_preflight_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("class-variable-op-preflight", "mem://class-variable-op-preflight/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def class_variable_op_preflight_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "ClassVariable OpAssign parser preflight" do
  it "returns a tree-free UnsupportedSyntax result for a class-variable compound write in a Case arm" do
    source = "class Box\n  @@count = 0\n\n  def f(value : Int32) : Int32\n    if value > 0\n      case value\n      when 1\n        @@count += 1\n      else\n        0\n      end\n    end\n    @@count\n  end\nend\n"
    result = class_variable_op_preflight_parse(source, "case-arm-write")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor")
    expected = "@@count += 1"
    expected_start = source.index(expected).not_nil!.to_i64
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(expected_start)
    range.end_byte.should eq(expected_start + expected.bytesize)
    class_variable_op_preflight_text(result.revision, range).should eq(expected)
  end

  it "retains the visibility-wrapped receiver-method corridor through public tree validation" do
    source = "class Box\n  private def self.bump : UInt64\n    @@counter += 1_u64\n  end\nend\n"
    result = class_variable_op_preflight_parse(source, "visibility-method-write")

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    writes = tree.nodes.select(&.kind.op_assign?)
    writes.size.should eq(1)
    write = writes.first
    tree.resolve(write.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    tree.resolve(write.children.first).name.should eq("@@counter")
    class_variable_op_preflight_text(tree.revision, write.span).should eq("@@counter += 1_u64")

    revalidated = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    revalidated.node_count.should eq(tree.node_count)
    revalidated.nodes.find(&.kind.op_assign?).not_nil!.ref.should eq(write.ref)
  end

  it "returns a typed refusal for a visibility-wrapped receiver-free method" do
    source = "class Box\n  @@count = 0\n\n  private def bump\n    @@count += 1\n  end\nend\n"
    result = class_variable_op_preflight_parse(source, "visibility-free-method-write")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("ClassVariable OpAssign is only admitted at a method statement or local-assignment RHS entry")
    expected = "+="
    expected_start = source.index(expected).not_nil!.to_i64
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(expected_start)
    range.end_byte.should eq(expected_start + expected.bytesize)
    class_variable_op_preflight_text(result.revision, range).should eq(expected)
  end
end
