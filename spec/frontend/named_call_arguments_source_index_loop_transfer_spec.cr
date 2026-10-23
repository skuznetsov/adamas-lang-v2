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

    it "does not treat bare return-if or return-unless modifiers as block openers" do
      source = "def run\n  return if ready\n  return unless stopped\n  decode(after: 1)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/bare-return-postfix-forms", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["after"])
    end

    it "parses the current SourceSpan source through public validation" do
      source = File.read("src/adamas_v2/frontend/source_span.cr")
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/source-span-parser", "root"),
        source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      result.tree.should_not be_nil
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

    it "keeps self as the source-authenticated payload of a postfix Return" do
      parser_source = "class NamedCallLoopTransferSelfValueRefusal\n  def run(ready)\n    return self if ready\n  end\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/self-parser-refusal", "root"),
        parser_source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      return_node = tree.nodes.find(&.kind.return?).not_nil!
      return_node.children.size.should eq(1)
      self_value = tree.resolve(return_node.children.first)
      self_value.kind.should eq(SyntaxNodeKind::Var)
      self_value.name.should eq("self")
      self_value.span.validate_for!(revision)
      String.new(revision.bytes[self_value.span.start_byte.to_i...self_value.span.end_byte.to_i]).should eq("self")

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

    it "keeps an abstract method declaration balanced without inventing a method body" do
      source = "abstract class NamedCallLoopTransferAbstract\n  abstract def value(key : Int32) : Int32\nend\ndecode(after: 1)\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/abstract-method-declaration", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["after"])
    end

    it "keeps a lib function declaration under its lib owner without an extra end" do
      source = "lib NamedCallLoopTransferLib\n  fun puts(value : Int32) : Int32\nend\ndecode(after: 1)\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/lib-function-declaration", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["after"])
    end

    it "balances a top-level body-bearing fun and nested controls" do
      source = "fun named_call_loop_transfer_top_level_fun(flag : Bool) : Bool\n  if flag\n    decode(inside: 1)\n  end\n  decode(after: 2)\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/top-level-fun-body", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["inside", "after"])
    end

    it "keeps raw carriage returns inside comments while balancing authentic control scopes" do
      sources = [] of Tuple(String, String, Array(String))
      elsif_source = String.build do |io|
        io << "class NamedCallLoopTransferRawCrIf\n"
        io << "  def choose(first : Bool, second : Bool)\n"
        io << "    decode(before: 1)\n"
        io << "    if first\n"
        io << "      decode(first_arm: 2)\n"
        io << "    elsif second # comment lookalikes\r end elsif false\n"
        io << "      decode(elsif_arm: 3)\n"
        io << "    else # CRLF comment\r\n"
        io << "      decode(else_arm: 4)\n"
        io << "    end\n"
        io << "    decode(after: 5)\n"
        io << "  end\n"
        io << "end\n"
      end
      sources << {"elsif-chain", elsif_source, ["before", "first_arm", "elsif_arm", "else_arm", "after"]}

      while_source = String.build do |io|
        io << "class NamedCallLoopTransferRawCrWhile\n"
        io << "  def run\n"
        io << "    while true\n"
        io << "      decode(before_return: 1)\n"
        io << "      return 2\n"
        io << "    end\n"
        io << "    # raw carriage return keeps the fake end in this comment\r end\n"
        io << "    decode(after: 3)\n"
        io << "  end\n"
        io << "end\n"
      end
      sources << {"while-return", while_source, ["before_return", "after"]}

      sources.each do |label, source, expected_names|
        revision = SourceRevision.capture(
          SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/raw-cr-comment-#{label}", "root"),
          source.to_slice
        )
        index = NamedCallArgumentsSourceIndex.new(revision)

        index.complete?.should be_true, label
        index.occurrences.map(&.name).should eq(expected_names), label
      end
    end

    it "does not treat contextual keyword receiver members as block delimiters" do
      protected_suffixes = {"as", "as?", "is_a?", "responds_to?", "nil?"}
      members = [] of String
      Lexer::KEYWORDS.each do |keyword|
        members << keyword unless protected_suffixes.includes?(keyword)
      end
      discrepancies = [] of String
      members.each do |member|
        source = "class NamedCallLoopTransferKeywordMember\n  def self.probe_#{member}(receiver : NamedCallLoopTransferKeywordMember) : NamedCallLoopTransferKeywordMember\n    receiver.#{member}\n  end\nend\n"
        revision = SourceRevision.capture(
          SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/keyword-member-#{member}", "root"),
          source.to_slice
        )
        index = NamedCallArgumentsSourceIndex.new(revision)
        unless index.complete? && index.occurrences.empty?
          discrepancies << "#{member}: complete=#{index.complete?}, occurrences=#{index.occurrences.map(&.name).inspect}"
        end
      end

      discrepancies.should be_empty, discrepancies.join("\n")
    end

    it "does not treat a trailing :def symbol as a declaration before the real method end" do
      source = "def value\n  :def\nend\ndecode(after: 1)\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/trailing-def-symbol-index", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.occurrences.map(&.name).should eq(["after"])
    end

    it "publishes a trailing :def symbol before the real method end" do
      source = "class SymbolDefTerminatorProbe\n  def value\n    :def\n  end\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-loop-transfer-spec", "mem://named-call-loop-transfer/trailing-def-symbol-parser", "root"),
        source.to_slice
      )
      result = Parser.new(revision).parse

      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      symbols = tree.nodes.select { |node| node.kind.to_s == "SymbolLiteral" }
      symbols.size.should eq(1)
      symbol = symbols.first
      symbol.value.should eq("def")
      String.new(revision.bytes[symbol.span.start_byte.to_i...symbol.span.end_byte.to_i]).should eq(":def")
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
