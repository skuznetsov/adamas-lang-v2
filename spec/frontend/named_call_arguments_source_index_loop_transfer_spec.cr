require "../spec_helper"

module AdamasV2
  describe "named-call source-index loop-transfer modifiers" do
    it "does not treat next-if as a block opener" do
      source = "def run\n  next if keep_going\n  decode(after: 1)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/next-if", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["after"])
    end

    it "does not treat break-if, break-unless, or next-unless as block openers" do
      source = "def run\n  break if done\n  break unless done\n  next unless keep_going\n  decode(after: 1)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/bare-postfix-forms", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["after"])
    end

    it "treats true as an expression-ending value before same-line if and unless" do
      source = "def run\n  return true if ready\n  return true unless ready\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/true-postfix-value", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.should be_empty
    end

    it "treats false as an expression-ending value before same-line if and unless" do
      source = "def run\n  return false if ready\n  return false unless ready\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/false-postfix-value", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.should be_empty
    end

    it "treats nil as an expression-ending value before same-line if and unless" do
      source = "def run\n  return nil if ready\n  return nil unless ready\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/nil-postfix-value", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.should be_empty
    end

    it "keeps newline if and unless scopes after standalone false values" do
      source = "def run\n  false\n  if ready\n    receiver.run(inside_if: 1)\n  end\n  false\n  unless ready\n    receiver.run(inside_unless: 2)\n  end\n  receiver.run(after: 3)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/false-before-newline-scopes", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["inside_if", "inside_unless", "after"])
    end

    it "treats self as an expression-ending source token without admitting it to Adamas values" do
      parser_source = "class NamedCallLoopTransferSelfValueRefusal\n  def run(ready)\n    return self if ready\n  end\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/self-parser-refusal", "root"),
        parser_source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil

      source = "def run\n  self if ready\n  self unless ready\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/self-postfix-source-token", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.should be_empty
    end

    it "keeps a line-start if after bare next as a real opener" do
      source = "def run\n  while ready\n    next\n    if enabled\n      decode(inside: 1)\n    end\n  end\n  decode(after: 2)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/next-before-block-if", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["inside", "after"])
    end

    it "keeps the next-line block and following call under a complete method owner" do
      source = "class NamedCallLoopTransferNextBlockProbe\n  def run()\n    while ready\n      next\n      if enabled\n        decode(inside: 1)\n      end\n    end\n    decode(after: 2)\n  end\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/parser-owner-next-block-if", "root"),
        source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      named_arguments = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
      named_arguments.map { |node| node.name.not_nil! }.should eq(["inside", "after"])
    end

    it "seals a method with no named arguments after two loop postfix modifiers" do
      parser_source = "class NamedCallLoopTransferEmptyOwnerProbe\n  def run()\n    while true\n      next if false\n      next unless true\n    end\n    1\n  end\nend\n"
      parser_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/parser-owner-no-named-arguments", "root"),
        parser_source.to_slice
      )
      result = Parser.new(parser_revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      result.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "NamedArgument" }.should be_false
    end

    it "seals boolean-valued postfix returns under the real parser owner" do
      source = <<-CRYSTAL
        class NamedCallLoopTransferBooleanReturnOwnerProbe
          def run(condition)
            decode(before: 1)
            return false if condition
            return true unless condition
            decode(after: 2)
          end
        end
        CRYSTAL
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/parser-owner-boolean-returns", "root"),
        source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      named_arguments = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
      named_arguments.map { |node| node.name.not_nil! }.should eq(["before", "after"])
    end

    it "keeps an actually unbalanced block incomplete" do
      source = "def run\n  if enabled\n    decode(inside: 1)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/unbalanced-block-if", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_false
      index.occurrences.should be_empty
    end

    it "validates named calls around admitted loop-transfer modifiers through the real parser owner" do
      source = <<-CRYSTAL
        class NamedCallLoopTransferOwnerProbe
          def run(condition)
            decode(before: 1)
            while condition
              break if condition
              break unless condition
              break 4 if true
              next if condition
              next unless condition
              next
              if condition
                decode(inside: 3)
              end
            end
            decode(after: 4)
          end
        end
        CRYSTAL
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/parser-owner", "root"),
        source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      named_arguments = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }
      named_arguments.map { |node| node.name.not_nil! }.should eq(["before", "inside", "after"])
    end
  end
end
