require "../spec_helper"
require "digest/sha256"

private LEFT_SHIFT_SOURCE_REPLAY_FIXTURE_DIR = File.join(
  __DIR__,
  "fixtures/left_shift_source_replay"
)

private def parse_left_shift_source_replay(stem : String)
  source = File.read(File.join(LEFT_SHIFT_SOURCE_REPLAY_FIXTURE_DIR, "#{stem}.cr"))
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("left-shift-source-replay-#{stem}", "mem://left-shift-source-replay/#{stem}", "root"),
    source.to_slice
  )
  {source, AdamasV2::Parser.new(revision).parse}
end

private def left_shift_source_replay_operator(
  result : AdamasV2::ParseResult,
  name : String,
) : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  operators = tree.nodes.select do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == name
  end
  operators.size.should eq(1)
  operators.first
end

describe "left-shift source-faithful replay" do
  it "retains the neighboring addition control from the measured source wrapper" do
    source, result = parse_left_shift_source_replay("control")
    source.bytesize.should eq(128)
    Digest::SHA256.hexdigest(source).should eq("8fd520319a4abe8509c6b1bf7d6ca49ef28d0e8f00383d0fda8c38021fec9bfc")
    source.should contain("      components = path_value.parents\n")
    source.should contain("      components + path_value\n")

    addition = left_shift_source_replay_operator(result, "+")
    tree = result.tree.not_nil!
    tree.resolve(addition.children[0]).name.should eq("components")
    tree.resolve(addition.children[1]).name.should eq("path_value")
    source.byte_slice(addition.span.start_byte.to_i32, (addition.span.end_byte - addition.span.start_byte).to_i32).should eq(
      "components + path_value"
    )
    tree.nodes.none? { |node| node.kind.call? && node.name == "<<" }.should be_true
  end

  it "parses the exact source-faithful left-shift witness as a source-owned binary call" do
    source, result = parse_left_shift_source_replay("witness")
    source.bytesize.should eq(129)
    Digest::SHA256.hexdigest(source).should eq("a5849686e70593e3f8570304daeb2acbf06026354df2789079712a715edb0a1e")
    source.should contain("      components = path_value.parents\n")
    source.should contain("      components << path_value\n")

    shift = left_shift_source_replay_operator(result, "<<")
    shift.children.size.should eq(2)
    tree = result.tree.not_nil!
    tree.resolve(shift.children[0]).name.should eq("components")
    tree.resolve(shift.children[1]).name.should eq("path_value")
    source.byte_slice(shift.span.start_byte.to_i32, (shift.span.end_byte - shift.span.start_byte).to_i32).should eq(
      "components << path_value"
    )
    operator_span = shift.name_span.not_nil!
    source.byte_slice(operator_span.start_byte.to_i32, (operator_span.end_byte - operator_span.start_byte).to_i32).should eq("<<")
    operator_span.end_byte.should eq(operator_span.start_byte + 2_i64)
  end
end
