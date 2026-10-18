require "spec"
require "../../src/adamas_v2"

private def postfix_return_native_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("postfix-return-while-native", "mem://postfix-return-while/native", "root"),
    source.to_slice
  )
end

private def postfix_return_native_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "postfix Return native scalar boundary" do
  it "refuses the selected Return with its exact source range and no scalar tree" do
    source = <<-CRYSTAL
      class PostfixReturnNativeProbe
        def self.answer(index : Int32) : Int32
          while index > 0
            return 7 if index > 1
          end
          0
        end
      end
      CRYSTAL
    revision = postfix_return_native_revision(source)
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    returned = tree.nodes.find(&.kind.return?).not_nil!
    postfix_return_native_text(revision, returned.span).should eq("return 7")

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [returned.ref], returned.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("syntax node is outside the scalar slice")
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.validate_for!(revision)
    range.start_byte.should eq(returned.span.start_byte)
    range.end_byte.should eq(returned.span.end_byte)
    postfix_return_native_text(revision, range).should eq("return 7")
  end
end
