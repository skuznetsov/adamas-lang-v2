require "../spec_helper"

private def direct_self_while_transfer_parse(source : String, label : String = "root") : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("direct-self-while-transfer-spec", "mem://direct-self-while-transfer/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def direct_self_while_transfer_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def direct_self_while_transfer_rebase(
  result : AdamasV2::ParseResult,
  label : String,
  original : String,
  replacement : String,
) : AdamasV2::SyntaxTree
  original.bytesize.should eq(replacement.bytesize)
  source = String.new(result.revision.bytes)
  offset = source.index(original).not_nil!
  bytes = result.revision.bytes.dup
  replacement.to_slice.each_with_index do |byte, index|
    bytes[offset + index] = byte
  end
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("direct-self-while-transfer-spec", "mem://direct-self-while-transfer/#{label}", "root"),
    bytes
  )

  tree = result.tree.not_nil!
  arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  refs = [] of AdamasV2::NodeRef
  tree.nodes.each do |node|
    children = node.children.map { |child| refs[child.index.to_i] }
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    name_span = node.name_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    end_span = node.end_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    header_span = node.header_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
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
  arena.finish(refs[tree.root.index.to_i])
end

private def direct_self_while_transfer_assert_rejected(source : String, label : String) : Nil
  result = direct_self_while_transfer_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete)
  result.tree.should be_nil
  result.root.should be_nil
end

private def direct_self_while_simple_branch_fixture(branch : String, label : String) : AdamasV2::ParseResult
  transfer = branch == "if" ? "break" : "next"
  source = "module LoopTransferSimpleBranchSeparatorProbe\n" +
           "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
           "    while true\n" +
           "      #{branch} 1\n" +
           "        #{transfer}\n" +
           "      end\n" +
           "    end\n" +
           "    0\n" +
           "  end\n" +
           "end\n"
  result = direct_self_while_transfer_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result
end

describe "direct-self nominal While Break and Next" do
  it "admits a module self method Break with typed parameters and a generic result" do
    source = <<-CRYSTAL
      module LoopTransferMinimalBreakProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            break
          end
          0
        end
      end
      CRYSTAL

    result = direct_self_while_transfer_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    tree.nodes.count(&.kind.method_def?).should eq(1)
    tree.nodes.count(&.kind.while?).should eq(1)
    tree.nodes.select(&.kind.break?).map { |node| direct_self_while_transfer_text(result, node.span) }.should eq(["break"])
  end

  it "admits a module self method Next with typed parameters and a generic result" do
    source = <<-CRYSTAL
      module LoopTransferMinimalNextProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            next
          end
          0
        end
      end
      CRYSTAL

    result = direct_self_while_transfer_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    tree.nodes.count(&.kind.method_def?).should eq(1)
    tree.nodes.count(&.kind.while?).should eq(1)
    tree.nodes.select(&.kind.next?).map { |node| direct_self_while_transfer_text(result, node.span) }.should eq(["next"])
  end

  it "admits a module self method with typed parameters and a generic result through nested control bodies" do
    source = <<-CRYSTAL
      module LoopTransferModuleProbe
        def self.walk(index : Int32, limit : Int32) : Tuple(Int32, Int32)?
          while index < limit
            if index == 0
              index = index + 1
              next
            elsif index == 1
              index = 2
              break index
            else
              unless index < 0
                break
              end
            end
          end
          0
        end
      end
      CRYSTAL

    result = direct_self_while_transfer_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    methods = tree.nodes.select(&.kind.method_def?)
    methods.size.should eq(1)
    methods.first.name.should eq("walk")
    methods.first.children.size.should eq(3)
    self_receiver = tree.resolve(methods.first.children[0])
    self_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    String.new(result.revision.bytes[self_receiver.span.start_byte.to_i...self_receiver.span.end_byte.to_i]).should eq("self")
    signature = tree.resolve(methods.first.children[1])
    signature.kind.method_signature?.should be_true
    signature.children.size.should eq(3)
    return_type = tree.resolve(signature.children.last)
    return_type.kind.nilable_type?.should be_true
    tree.resolve(return_type.children.first).kind.generic_type?.should be_true

    transfers = tree.nodes.select { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next) }
    transfers.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Next,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Break,
    ])
    transfers.map { |node| direct_self_while_transfer_text(result, node.span) }.should eq([
      "next",
      "break index",
      "break",
    ])
    tree.nodes.count(&.kind.while?).should eq(1)
    tree.nodes.count(&.kind.if?).should eq(2)
    tree.nodes.count(&.kind.unless?).should eq(1)
  end

  it "keeps direct-self transfers outside the While body owner route" do
    outside_while = <<-CRYSTAL
      module LoopTransferOutsideWhileProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          break
        end
      end
      CRYSTAL
    direct_self_while_transfer_assert_rejected(outside_while, "outside-while")

    while_condition = <<-CRYSTAL
      module LoopTransferConditionProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while break
            0
          end
        end
      end
      CRYSTAL
    direct_self_while_transfer_assert_rejected(while_condition, "while-condition")

    assignment_rhs = <<-CRYSTAL
      module LoopTransferAssignmentProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            value = break
            value
          end
          0
        end
      end
      CRYSTAL
    direct_self_while_transfer_assert_rejected(assignment_rhs, "assignment-rhs")
  end

  it "authenticates direct-self method and While source separators and the matching end" do
    source = "module LoopTransferSeparatorProbe\n" +
             "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
             "    while true\n" +
             "      break\n" +
             "    end\n" +
             "    0\n" +
             "  end\n" +
             "end\n"
    result = direct_self_while_transfer_parse(source, "separator-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    {
      {"signature-body-gap", ")?\n    while true", ")?     while true"},
      {"condition-body-gap", "while true\n      break", "while true       break"},
      {"body-end-gap", "break\n    end\n    0", "break     end\n    0"},
      {"end-token", "break\n    end\n    0", "break\n    bad\n    0"},
    }.each do |label, original, replacement|
      expect_raises(ArgumentError) do
        direct_self_while_transfer_rebase(result, label, original, replacement)
      end
    end
  end

  it "keeps class and module self methods with LF, CRLF, semicolon, and comment separators" do
    class_semicolon = "class LoopTransferClassSeparatorProbe\n" +
                      "  def self.walk(index : Int32) : Tuple(Int32, Int32)?; while true; break; end; 0; end\n" +
                      "end\n"
    class_crlf_comments = [
      "class LoopTransferClassCommentProbe\r\n",
      "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\r\n",
      "    # method body starts after a real CRLF separator\r\n",
      "    while true # condition ends at this CRLF\r\n",
      "      # the transfer follows a comment separator\r\n",
      "      break\r\n",
      "    end\r\n",
      "    0\r\n",
      "  end\r\n",
      "end\r\n",
    ].join

    {class_semicolon, class_crlf_comments}.each_with_index do |source, index|
      result = direct_self_while_transfer_parse(source, "separator-positive-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      tree.nodes.count(&.kind.method_def?).should eq(1)
      tree.nodes.count(&.kind.while?).should eq(1)
      tree.nodes.count(&.kind.break?).should eq(1)
      tree.nodes.count(&.kind.method_self_receiver?).should eq(1)
      tree.nodes.count(&.kind.method_signature?).should eq(1)
      tree.nodes.count(&.kind.nilable_type?).should eq(1)
      tree.nodes.count(&.kind.generic_type?).should eq(1)
    end
  end

  it "requires source separators between every traversed While body expression" do
    source = "module LoopTransferSiblingGapProbe\n" +
             "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
             "    while true\n" +
             "      before = 1\n" +
             "      break\n" +
             "      after = before\n" +
             "    end\n" +
             "    0\n" +
             "  end\n" +
             "end\n"
    result = direct_self_while_transfer_parse(source, "expressions-sibling-gaps")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    {
      {"first-sibling-gap", "before = 1\n      break", "before = 1       break"},
      {"second-sibling-gap", "break\n      after = before", "break       after = before"},
    }.each do |label, original, replacement|
      expect_raises(ArgumentError) do
        direct_self_while_transfer_rebase(result, label, original, replacement)
      end
    end
  end

  it "requires separators through simple If and Unless transfer bodies" do
    if_source = "module LoopTransferSimpleIfSeparatorProbe\n" +
                "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
                "    while true\n" +
                "      if index > 0\n" +
                "        break\n" +
                "      end\n" +
                "    end\n" +
                "    0\n" +
                "  end\n" +
                "end\n"
    if_result = direct_self_while_transfer_parse(if_source, "simple-if-separators")
    if_result.status.should eq(AdamasV2::ParseStatus::Complete), if_result.issue.try(&.message)

    unless_source = "module LoopTransferSimpleUnlessSeparatorProbe\n" +
                    "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
                    "    while true\n" +
                    "      unless index > 0\n" +
                    "        next\n" +
                    "      end\n" +
                    "    end\n" +
                    "    0\n" +
                    "  end\n" +
                    "end\n"
    unless_result = direct_self_while_transfer_parse(unless_source, "simple-unless-separators")
    unless_result.status.should eq(AdamasV2::ParseStatus::Complete), unless_result.issue.try(&.message)
  end

  it "rejects an If condition-to-body gap changed from LF to spaces under a direct While" do
    result = direct_self_while_simple_branch_fixture("if", "if-condition-gap")
    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "if-condition-gap", "if 1\n        break", "if 1         break")
    end
  end

  it "rejects an If body-to-end gap changed from LF to spaces under a direct While" do
    result = direct_self_while_simple_branch_fixture("if", "if-body-end-gap")
    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "if-body-end-gap", "break\n      end", "break       end")
    end
  end

  it "rejects an If opener comment that consumes its original condition" do
    result = direct_self_while_simple_branch_fixture("if", "if-opener-comment")
    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "if-opener-comment", "if 1", "if#1")
    end
  end

  it "rejects an Unless condition-to-body gap changed from LF to spaces under a direct While" do
    result = direct_self_while_simple_branch_fixture("unless", "unless-condition-gap")
    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "unless-condition-gap", "unless 1\n        next", "unless 1         next")
    end
  end

  it "rejects an Unless body-to-end gap changed from LF to spaces under a direct While" do
    result = direct_self_while_simple_branch_fixture("unless", "unless-body-end-gap")
    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "unless-body-end-gap", "next\n      end", "next       end")
    end
  end

  it "rejects an Unless opener comment that consumes its original condition" do
    result = direct_self_while_simple_branch_fixture("unless", "unless-opener-comment")
    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "unless-opener-comment", "unless 1", "unless#1")
    end
  end

  it "authenticates a postfix If condition attached to a direct While transfer" do
    source = <<-CRYSTAL
      module LoopTransferPostfixIfProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            break if 1
          end
          0
        end
      end
      CRYSTAL
    result = direct_self_while_transfer_parse(source, "postfix-if")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "postfix-if-comment", "break if 1", "break if#1")
    end
  end

  it "authenticates a postfix Unless condition attached to a direct While transfer" do
    source = <<-CRYSTAL
      module LoopTransferPostfixUnlessProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            next unless 1
          end
          0
        end
      end
      CRYSTAL
    result = direct_self_while_transfer_parse(source, "postfix-unless")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "postfix-unless-comment", "next unless 1", "next unless#1")
    end
  end

  it "requires horizontal separation before a postfix If condition" do
    source = <<-CRYSTAL
      module LoopTransferPostfixIfNewlineProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            break if 1
          end
          0
        end
      end
      CRYSTAL
    result = direct_self_while_transfer_parse(source, "postfix-if-newline")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "postfix-if-newline-gap", "break if 1", "break\nif 1")
    end
  end

  it "requires horizontal separation before a postfix Unless condition" do
    source = <<-CRYSTAL
      module LoopTransferPostfixUnlessNewlineProbe
        def self.walk(index : Int32) : Tuple(Int32, Int32)?
          while true
            next unless 1
          end
          0
        end
      end
      CRYSTAL
    result = direct_self_while_transfer_parse(source, "postfix-unless-newline")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    expect_raises(ArgumentError) do
      direct_self_while_transfer_rebase(result, "postfix-unless-newline-gap", "next unless 1", "next\nunless 1")
    end
  end

  it "admits callback While transfers while retaining outer-control and Proc refusals" do
    outer_if = "module LoopTransferOuterIfProbe\n" +
               "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
               "    if index > 0\n" +
               "      while true\n" +
               "        break\n" +
               "      end\n" +
               "    end\n" +
               "    0\n" +
               "  end\n" +
               "end\n"
    case_owner = "module LoopTransferCaseOwnerProbe\n" +
                 "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
                 "    case index\n" +
                 "    when 0\n" +
                 "      while true\n" +
                 "        break\n" +
                 "      end\n" +
                 "    else\n" +
                 "      0\n" +
                 "    end\n" +
                 "    0\n" +
                 "  end\n" +
                 "end\n"
    callback_owner = "module LoopTransferCallbackOwnerProbe\n" +
                     "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
                     "    consume do\n" +
                     "      while true\n" +
                     "        break\n" +
                     "      end\n" +
                     "    end\n" +
                     "    0\n" +
                     "  end\n" +
                     "end\n"
    proc_owner = "module LoopTransferProcOwnerProbe\n" +
                 "  def self.walk(index : Int32) : Tuple(Int32, Int32)?\n" +
                 "    transfer = -> { while true; break; end }\n" +
                 "    0\n" +
                 "  end\n" +
                 "end\n"

    {
      {"outer-if", outer_if},
      {"case", case_owner},
      {"proc", proc_owner},
    }.each do |label, source|
      direct_self_while_transfer_assert_rejected(source, "wrong-owner-#{label}")
    end

    callback_result = direct_self_while_transfer_parse(callback_owner, "callback-while-transfer")
    callback_result.status.should eq(AdamasV2::ParseStatus::Complete), callback_result.issue.try(&.message)
    callback_result.issue.should be_nil
    callback_tree = callback_result.tree.not_nil!
    callback_tree.nodes.count(&.kind.while?).should eq(1)
    callback_tree.nodes.count(&.kind.break?).should eq(1)
    call_block = callback_tree.nodes.find(&.kind.call_with_block?).not_nil!
    callback_block = callback_tree.resolve(call_block.children.last)
    callback_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    callback_block.children.size.should eq(1)
    callback_while = callback_tree.resolve(callback_block.children.first)
    callback_while.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    callback_while.children.size.should eq(2)
    callback_body = callback_tree.resolve(callback_while.children.last)
    callback_body.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    (callback_while.span.start_byte >= callback_block.span.start_byte).should be_true
    (callback_while.span.end_byte <= callback_block.span.end_byte).should be_true
    direct_self_while_transfer_text(callback_result, callback_block.end_span.not_nil!).should eq("end")
    callback_loop_end_start = callback_while.span.end_byte - "end".bytesize.to_i64
    callback_loop_end = AdamasV2::SourceSpan.new(callback_result.revision, callback_loop_end_start, callback_while.span.end_byte)
    direct_self_while_transfer_text(callback_result, callback_loop_end).should eq("end")
  end
end
