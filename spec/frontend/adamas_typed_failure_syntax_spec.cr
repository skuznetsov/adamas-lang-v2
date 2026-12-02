require "../spec_helper"

private def adamas_failure_parse(
  source : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-failure-syntax", "mem://typed-failure-syntax", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def adamas_failure_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def adamas_failure_tree(source : String) : AdamasV2::SyntaxTree
  result = adamas_failure_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

describe "Experimental Adamas typed failure syntax" do
  it "preserves the success type, error type, and explicit failure operand separately" do
    source = <<-ADM
      # UTF-8 offset π
      def read(ready : Bool) : FrameError fails FrameError
        if ready
          FrameError::Truncated
        else
          fail => FrameError::Truncated
        end
      end
      ADM
    tree = adamas_failure_tree(source)
    method = tree.resolve(tree.root)
    method.kind.method_def?.should be_true
    signature = tree.resolve(method.children.first)
    signature.kind.method_signature?.should be_true
    signature.children.size.should eq(3)
    success_type = tree.resolve(signature.children[1])
    adamas_failure_text(tree.revision, success_type.span).should eq("FrameError")
    failure = tree.resolve(signature.children.last)
    failure.kind.failure_restriction?.should be_true
    adamas_failure_text(tree.revision, failure.span).should eq("fails FrameError")
    failure.children.size.should eq(1)
    adamas_failure_text(tree.revision, tree.resolve(failure.children.first).span).should eq("FrameError")

    body = tree.resolve(method.children.last)
    conditional = tree.resolve(body.children.first)
    conditional.kind.if?.should be_true
    success = tree.resolve(conditional.children[1])
    returned_failure = tree.resolve(conditional.children[2])
    returned_failure.kind.failure_return?.should be_true
    adamas_failure_text(tree.revision, returned_failure.span).should eq("fail => FrameError::Truncated")
    returned_failure.children.size.should eq(1)
    operand = tree.resolve(returned_failure.children.first)
    adamas_failure_text(tree.revision, operand.span).should eq(adamas_failure_text(tree.revision, success.span))
  end

  it "admits elsif branches and refuses postfix control of a failure statement" do
    tree = adamas_failure_tree(<<-ADM)
      def read(first : Bool, second : Bool) : Int32 fails FrameError
        if first
          1
        elsif second
          fail => FrameError::Truncated
        else
          2
        end
      end
      ADM
    tree.nodes.count(&.kind.failure_return?).should eq(1)

    source = "def read(ready : Bool) : Int32 fails FrameError\n  fail => FrameError::Truncated if ready\nend"
    result = adamas_failure_parse(source)
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
  end

  it "uses the common type and grouped value grammars" do
    source = <<-ADM
      def read : Int32 | Bool fails (FrameError | ReadError)
        1
        fail => (
          make_error(1)
        )
      end
      ADM
    tree = adamas_failure_tree(source)
    restriction = tree.nodes.find(&.kind.failure_restriction?).not_nil!
    type = tree.resolve(restriction.children.first)
    type.kind.grouped_type?.should be_true
    tree.resolve(type.children.first).kind.union_type?.should be_true
    transfer = tree.nodes.find(&.kind.failure_return?).not_nil!
    group = tree.resolve(transfer.children.first)
    group.kind.expressions_paren?.should be_true
    tree.resolve(group.children.first).name.should eq("make_error")
  end

  it "admits failure in a loop body and preserves an ordinary return" do
    tree = adamas_failure_tree(<<-ADM)
      def read(ready : Bool) : Int32 fails FrameError
        while ready
          fail=>FrameError::Truncated
        end
        return 1
      end
      ADM
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    tree.resolve(loop_node.children[1]).kind.failure_return?.should be_true
    tree.nodes.count(&.kind.return?).should eq(1)
  end

  it "keeps fail, fails, and the hash rocket contextual in both profiles" do
    source = <<-ADM
      def read() : Int32; fails(FrameError); 1; end
      def read_again() : Int32
        fails(FrameError)
        1
      end
      fail(7)
      self.fail(7)
      log(fail: 7)
      {fail => 7}
      ADM
    AdamasV2::SourceLanguageProfile.each do |profile|
      result = adamas_failure_parse(source, profile)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      tree.nodes.count { |node| node.kind.call? && node.name == "fail" }.should eq(3)
      tree.nodes.count { |node| node.kind.call? && node.name == "fails" }.should eq(2)
      tree.nodes.any?(&.kind.nonempty_hash_literal?).should be_true
      tree.nodes.any? { |node| node.kind.failure_restriction? || node.kind.failure_return? }.should be_false
    end
  end

  it "rejects a hand-built failure statement with no callable owner" do
    revision = adamas_failure_parse("fail => nil").revision
    arena = AdamasV2::ArenaId.create(revision, "unowned-failure")
    value = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 0_i64),
      AdamasV2::SyntaxNodeKind::NilLiteral,
      AdamasV2::SourceSpan.new(revision, 8_i64, 11_i64),
      nil, nil, [] of AdamasV2::NodeRef,
    )
    transfer = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 1_i64),
      AdamasV2::SyntaxNodeKind::FailureReturn,
      AdamasV2::SourceSpan.new(revision, 0_i64, 11_i64),
      nil, nil, [value.ref],
    )
    expect_raises(ArgumentError, /requires a root 'def' with a 'fails' clause/) do
      AdamasV2::SyntaxTree.new(
        revision, arena, transfer.ref, [value, transfer],
        language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
      )
    end
  end

  it "requires failure statements to have a source-owned fallible body" do
    [
      "fail => FrameError::Truncated",
      "def read() : Int32\n  fail => FrameError::Truncated\nend",
      "def read() : Int32 fails FrameError\n  1\nend\nfail => FrameError::Truncated",
      "def read() : Int32 fails FrameError\n  each() do\n    fail => FrameError::Truncated\n  end\nend",
    ].each do |source|
      result = adamas_failure_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.message.should contain("requires a root 'def' with a 'fails' clause")
      adamas_failure_text(result.revision, issue.range.as(AdamasV2::SourceSpan)).should eq("fail")
    end
  end

  it "refuses a header clause outside the admitted owner" do
    [
      "def read() fails FrameError\n  1\nend",
      "class Reader\n  def read() : Int32 fails FrameError\n    1\n  end\nend",
      "fun read() : Int32 fails FrameError\n  1\nend",
      "def read(x : type T) -> T fails FrameError\n  x\nend",
    ].each do |source|
      result = adamas_failure_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.message.should contain("requires a concrete root 'def'")
      adamas_failure_text(result.revision, issue.range.as(AdamasV2::SourceSpan)).should eq("fails")
    end
  end

  it "checks missing operands, repeated clauses, and the profile boundary" do
    {
      "def read() : Int32 fails\n  1\nend"                            => "expected an error type",
      "def read() : Int32 fails FrameError fails ReadError\n  1\nend" => "only one 'fails' clause",
      "def read() : Int32 fails FrameError\n  fail =>\r\n  1\nend"    => "expected a failure value",
      "def read() : Int32 fails FrameError\n  fail =>; end"           => "expected a failure value",
    }.each do |source, message|
      result = adamas_failure_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.issue.not_nil!.message.should contain(message)
      result.tree.should be_nil
    end

    result = adamas_failure_parse(
      "def read() : Int32 fails FrameError\n  fail => FrameError::Truncated\nend",
      AdamasV2::SourceLanguageProfile::Crystal,
    )
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
  end
end
