require "../spec_helper"

private def elsif_chain_parse(source : String, label : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("elsif-chain-#{label}", "mem://elsif-chain/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def elsif_chain_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def elsif_chain_following_arms(tree : AdamasV2::SyntaxTree, first : AdamasV2::SyntaxNode) : Array(AdamasV2::SyntaxNode)
  arms = [first]
  current = first
  loop do
    break unless current.children.size == 3
    following = tree.resolve(current.children[2])
    break unless following.kind.if?
    following_text = String.new(tree.revision.bytes[following.span.start_byte.to_i...following.span.end_byte.to_i])
    break unless following_text.starts_with?("elsif ")
    current_end = current.end_span
    following_end = following.end_span
    break unless current_end && following_end &&
                 current_end.start_byte == following_end.start_byte &&
                 current_end.end_byte == following_end.end_byte
    arms << following
    current = following
  end
  arms
end

private def elsif_chain_has_descendant?(tree : AdamasV2::SyntaxTree, ancestor : AdamasV2::NodeRef, target : AdamasV2::NodeRef) : Bool
  pending = [ancestor]
  until pending.empty?
    ref = pending.pop
    return true if ref == target
    tree.resolve(ref).children.each { |child| pending << child }
  end
  false
end

private def elsif_chain_depth(tree : AdamasV2::SyntaxTree) : Int32
  depths = Array(Int32).new(tree.nodes.size, 1)
  tree.nodes.each_with_index do |node, index|
    child_depth = node.children.map { |child| depths[child.index.to_i] }.max? || 0
    depths[index] = child_depth + 1
  end
  depths[tree.root.index.to_i]
end

private def elsif_chain_source_for(arms : Int32) : String
  lines = [
    "class IfChainBudgetProbe",
    "  def self.answer(flag : Bool) : Int32",
    "    if flag",
    "      0",
  ]
  (1...arms).each do |index|
    lines << "    elsif flag"
    lines << "      #{index}"
  end
  lines << "    else"
  lines << "      99"
  lines << "    end"
  lines << "  end"
  lines << "end"
  String.build { |io| lines.each { |line| io << line << '\n' } }
end

private def elsif_chain_callback_budget_source : String
  <<-CRYSTAL
    class CallbackIfProbe
      def self.run(body : String) : Int32
        total = 0
        body.to_slice.each_with_index do |byte, index|
          if byte == 0x00_u8
            total = index
          elsif byte == 0x01_u8
            total = index + 1
          else
            total = index + 2
          end
        end
        total
      end
    end
    CRYSTAL
end

private def elsif_chain_nested_owner_budget_source : String
  <<-CRYSTAL
    class IfChainNestedOwners
      def choose(flag : Bool, value : Int32) : Int32
        total = 0
        while flag
          if flag
            total = 1
          elsif value == 2
            total = 2
          else
            total = 3
          end
          flag = false
        end
        case value
        when 0
          if flag
            total = 4
          elsif value == 1
            total = 5
          else
            total = 6
          end
        else
          total = 7
        end
        total
      end
    end
    CRYSTAL
end

private def elsif_chain_assert_full_tree_budget_boundaries(source : String, label : String) : Nil
  baseline = elsif_chain_parse(source, "#{label}-budget-baseline")
  baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)
  tree = baseline.tree.not_nil!
  depth = elsif_chain_depth(tree)
  node_count = tree.node_count.to_i32

  exact = elsif_chain_parse(
    source,
    "#{label}-budget-exact",
    AdamasV2::ParseBudget.new(max_nodes: node_count, max_ast_depth: depth)
  )
  exact.status.should eq(AdamasV2::ParseStatus::Complete), exact.issue.try(&.message)
  exact.tree.not_nil!.node_count.should eq(node_count.to_i64)

  depth_short = elsif_chain_parse(
    source,
    "#{label}-budget-depth-short",
    AdamasV2::ParseBudget.new(max_nodes: node_count, max_ast_depth: depth - 1)
  )
  depth_short.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
  depth_short.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
  depth_short.tree.should be_nil
  depth_short.root.should be_nil

  nodes_short = elsif_chain_parse(
    source,
    "#{label}-budget-nodes-short",
    AdamasV2::ParseBudget.new(max_nodes: node_count - 1, max_ast_depth: depth)
  )
  nodes_short.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
  nodes_short.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
  nodes_short.tree.should be_nil
  nodes_short.root.should be_nil
end

describe "method-body elsif chains" do
  it "preserves direct If child-two links and the shared source end from the pinned single-else capture" do
    source = <<-CRYSTAL
      class IfChainSingleElsePin
        def classify(flag : Bool) : Int32
          if flag
            1
          elsif !flag
            2
          else
            3
          end
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "single-pin-capture")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if flag") }.not_nil!
    arms = elsif_chain_following_arms(tree, root)
    arms.size.should eq(2)
    arms.each do |arm|
      arm.end_span.should_not be_nil
      arm.end_span.not_nil!.start_byte.should eq(root.end_span.not_nil!.start_byte)
      arm.end_span.not_nil!.end_byte.should eq(root.end_span.not_nil!.end_byte)
      arm.children.size.should eq(3)
    end
    elsif_chain_text(result, root.end_span.not_nil!).should eq("end")
    elsif_chain_text(result, arms.last.span).should start_with("elsif !flag")
  end

  it "keeps multi-statement arms as Expressions and anchors a candidate missing-final-else Nop" do
    source = <<-CRYSTAL
      class IfChainMultipleElsePin
        def classify(first : Bool, second : Bool) : Int32
          if first
            1
            2
          elsif second
            3
            4
          else
            5
            6
          end
        end
      end
      CRYSTAL
    parsed = elsif_chain_parse(source, "multi-statement-arms")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(parsed, node.span).starts_with?("if first") }.not_nil!
    arms = elsif_chain_following_arms(tree, root)
    arms.size.should eq(2)
    arms.each do |arm|
      tree.resolve(arm.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    end
    tree.resolve(arms.last.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)

    no_else_source = <<-CRYSTAL
      class IfChainNoFinalElsePin
        def classify(first : Bool, second : Bool) : Int32
          if first
            1
          elsif second
            2
          end
        end
      end
      CRYSTAL
    no_else = elsif_chain_parse(no_else_source, "candidate-no-final-else")
    no_else.status.should eq(AdamasV2::ParseStatus::Complete), no_else.issue.try(&.message)
    no_else_tree = no_else.tree.not_nil!
    no_else_root = no_else_tree.nodes.find { |node| node.kind.if? && elsif_chain_text(no_else, node.span).starts_with?("if first") }.not_nil!
    no_else_arms = elsif_chain_following_arms(no_else_tree, no_else_root)
    no_else_arms.size.should eq(2)
    terminal_else = no_else_tree.resolve(no_else_arms.last.children[2])
    terminal_else.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    terminal_else.span.start_byte.should eq(terminal_else.span.end_byte)
    terminal_else.span.start_byte.should eq(no_else_arms.last.end_span.not_nil!.start_byte)
  end

  it "anchors empty then and elsif bodies at the next marker without requiring a separator after the zero-width Nop" do
    source = <<-CRYSTAL
      class IfChainEmptyArmPin
        def classify(first : Bool, second : Bool, third : Bool) : Int32
          if first
          elsif second
          elsif third
            3
          end
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "empty-arms")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if first") }.not_nil!
    arms = elsif_chain_following_arms(tree, root)
    arms.size.should eq(3)
    arms[0].span.start_byte.should eq(source.index("if first").not_nil!.to_i64)
    arms.each_cons(2) do |pair|
      empty_body = tree.resolve(pair[0].children[1])
      empty_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
      empty_body.span.start_byte.should eq(empty_body.span.end_byte)
      empty_body.span.start_byte.should eq(pair[1].span.start_byte)
      condition = tree.resolve(pair[0].children[0])
      condition.span.end_byte.should be <= empty_body.span.start_byte
      elsif_chain_text(result, AdamasV2::SourceSpan.new(result.revision, condition.span.end_byte, empty_body.span.start_byte)).should contain("\n")
    end
  end

  it "admits the captured each_with_index callback chain under its CallWithBlock owner" do
    source = <<-CRYSTAL
      class CallbackIfProbe
        def self.run(body : String) : Int32
          total = 0
          body.to_slice.each_with_index do |byte, index|
            if byte == 0x00_u8
              total = index
            elsif byte == 0x01_u8
              total = index + 1
            else
              total = index + 2
            end
          end
          total
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "callback-captured-pin-witness")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    chain = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if byte == 0x00_u8") }.not_nil!
    call_block = tree.nodes.find do |node|
      node.kind.call_with_block? && elsif_chain_has_descendant?(tree, node.ref, chain.ref)
    end.not_nil!
    block = tree.resolve(call_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    elsif_chain_has_descendant?(tree, block.ref, chain.ref).should be_true
    elsif_chain_following_arms(tree, chain).size.should eq(2)
  end

  it "admits an independent nested chain inside an elsif arm" do
    source = <<-CRYSTAL
      class IfChainNestedInsideElsif
        def classify(outer : Bool, branch : Bool, first : Bool, second : Bool) : Int32
          if outer
            0
          elsif branch
            if first
              1
            elsif second
              2
            else
              3
            end
          else
            4
          end
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "nested-chain-inside-elsif")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    outer = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if outer") }.not_nil!
    outer_arms = elsif_chain_following_arms(tree, outer)
    outer_arms.size.should eq(2)
    outer_elsif = outer_arms.last
    elsif_chain_text(result, outer_elsif.span).should start_with("elsif branch")

    nested = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if first") }.not_nil!
    elsif_chain_has_descendant?(tree, outer_elsif.children[1], nested.ref).should be_true
    nested_arms = elsif_chain_following_arms(tree, nested)
    nested_arms.size.should eq(2)

    {outer_arms, nested_arms}.each do |arms|
      arms.each_cons(2) do |pair|
        tree.resolve(pair[0].children[2]).ref.should eq(pair[1].ref)
        pair[0].end_span.not_nil!.should eq(pair[1].end_span.not_nil!)
      end
      arms.each do |arm|
        arm.end_span.should_not be_nil
        elsif_chain_text(result, arm.end_span.not_nil!).should eq("end")
      end
    end
    outer.end_span.not_nil!.should_not eq(nested.end_span.not_nil!)
  end

  it "admits chain statements below existing ControlBody and CaseArm routes" do
    source = <<-CRYSTAL
      class IfChainNestedOwners
        def choose(flag : Bool, value : Int32) : Int32
          total = 0
          while flag
            if flag
              total = 1
            elsif value == 2
              total = 2
            else
              total = 3
            end
            flag = false
          end
          case value
          when 0
            if flag
              total = 4
            elsif value == 1
              total = 5
            else
              total = 6
            end
          else
            total = 7
          end
          total
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "control-and-case-owner-routes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    chains = tree.nodes.select { |node| node.kind.if? && elsif_chain_following_arms(tree, node).size > 1 }
    chains.size.should eq(2)
    chains.any? { |node| tree.nodes.any? { |owner| owner.kind.while? && elsif_chain_has_descendant?(tree, owner.ref, node.ref) } }.should be_true
    chains.any? { |node| tree.nodes.any? { |owner| owner.kind.when_body? && elsif_chain_has_descendant?(tree, owner.ref, node.ref) } }.should be_true
  end

  it "keeps an ordinary If nested after else on its own end instead of treating it as elsif" do
    source = <<-CRYSTAL
      class IfChainOrdinaryNested
        def choose(outer : Bool, inner : Bool) : Int32
          if outer
            1
          else
            if inner
              2
            else
              3
            end
          end
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "ordinary-nested-after-else")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if outer") }.not_nil!
    inner = tree.resolve(outer.children[2])
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    inner.end_span.should_not be_nil
    outer.end_span.should_not be_nil
    inner.end_span.not_nil!.start_byte.should_not eq(outer.end_span.not_nil!.start_byte)
    inner.end_span.not_nil!.end_byte.should_not eq(outer.end_span.not_nil!.end_byte)
    elsif_chain_following_arms(tree, outer).size.should eq(1)
  end

  it "admits an assignment-RHS If/elsif chain with exact shared-end links" do
    source = "class IfChainExpressionPosition\n  def run(flag : Bool) : Int32\n    value = if flag\n      1\n    elsif false\n      2\n    end\n    value\n  end\nend\n"
    result = elsif_chain_parse(source, "assignment-rhs-elsif")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.nodes.find do |node|
      node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if flag")
    end.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children[1]).ref == root.ref
    end.not_nil!
    assignment.children.last.should eq(root.ref)
    chain = elsif_chain_following_arms(tree, root)
    chain.size.should eq(2)
    nested = tree.resolve(root.children[2])
    nested.ref.should eq(chain[1].ref)
    nested.kind.if?.should be_true
    elsif_chain_text(result, nested.span).should start_with("elsif false")
    chain.each do |member|
      tree.if_chain_member?(member.ref).should be_true
      tree.assignment_rhs_if_member?(member.ref).should be_false
      member_end = member.end_span.not_nil!
      root_end = root.end_span.not_nil!
      member_end.start_byte.should eq(root_end.start_byte)
      member_end.end_byte.should eq(root_end.end_byte)
      elsif_chain_text(result, member_end).should eq("end")
    end
    tree.resolve(root.children[0]).name.should eq("flag")
    tree.resolve(root.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(nested.children[1]).integer_literal.not_nil!.value.should eq(2_i64)
  end

  it "admits a source-authentic root If/elsif chain with a shared end" do
    source = "if true\n  1\nelsif false\n  2\nend\n"
    result = elsif_chain_parse(source, "root-if-elsif")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.if?.should be_true
    root.children.size.should eq(3)
    elsif_chain_text(result, root.span).should eq(source.chomp('\n'))

    following = tree.resolve(root.children[2])
    following.kind.if?.should be_true
    following.children.size.should eq(3)
    tree.if_chain_member?(root.ref).should be_true
    tree.if_chain_member?(following.ref).should be_true
    tree.assignment_rhs_if_member?(root.ref).should be_false
    tree.assignment_rhs_if_member?(following.ref).should be_false
    elsif_chain_text(result, following.span).should start_with("elsif false")
    tree.resolve(root.children[0]).value.should eq("true")
    tree.resolve(root.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(following.children[0]).value.should eq("false")
    tree.resolve(following.children[1]).integer_literal.not_nil!.value.should eq(2_i64)
    tree.resolve(following.children[2]).kind.nop?.should be_true
    root_end = root.end_span.not_nil!
    following_end = following.end_span.not_nil!
    following_end.start_byte.should eq(root_end.start_byte)
    following_end.end_byte.should eq(root_end.end_byte)
    elsif_chain_text(result, root_end).should eq("end")
  end

  it "keeps Unless, malformed, and typed-fun chains tree-free" do
    sources = [
      "class IfChainUnlessControl\n  def run(flag : Bool) : Int32\n    unless flag\n      1\n    elsif true\n      2\n    end\n  end\nend\n",
      "class IfChainMalformed\n  def run(flag : Bool) : Int32\n    if flag\n      1\n    elsif\n    end\n  end\nend\n",
      "fun choose(flag : Bool) : Int32\n  if flag\n    1\n  elsif false\n    2\n  end\nend\n",
    ]
    sources.each_with_index do |source, index|
      result = elsif_chain_parse(source, "refusal-#{index}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "keeps source-keyword receiver members as Calls before authentic and ordinary If nodes" do
    source = <<-CRYSTAL
      class IfChainMarkerLookalikes
        def self.choose(outer : Bool, inner : Bool, secondary : Bool, receiver : IfChainMarkerLookalikes) : Int32
          text = "elsif false"
          # elsif true
          elsif_marker = 1
          member_elsif = receiver.elsif
          member_if = receiver.if
          member_else = receiver.else
          member_end = receiver.end
          member_def = receiver.def
          member_do = receiver.do
          member_while = receiver.while
          if outer
            1
          elsif inner
            2
          else
            3
          end
          if secondary
            4
          else
            if inner
              5
            else
              6
            end
          end
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "marker-lookalikes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    source.should contain("text = \"elsif false\"")
    source.should contain("# elsif true")
    source.should contain("elsif_marker = 1")

    tree = result.tree.not_nil!
    ["elsif", "if", "else", "end", "def", "do", "while"].each do |keyword|
      calls = tree.nodes.select { |node| node.kind.call? && node.name == keyword }
      calls.size.should eq(1), "expected exactly one receiver Call for #{keyword}"
      call = calls.first
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
      call.children.size.should eq(1)
      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      receiver.name.should eq("receiver")
      elsif_chain_text(result, call.span).should eq("receiver.#{keyword}")
      elsif_chain_text(result, call.name_span.not_nil!).should eq(keyword)
    end

    chain = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if outer") }.not_nil!
    chain_arms = elsif_chain_following_arms(tree, chain)
    chain_arms.size.should eq(2)
    chain_arms.each do |arm|
      arm.end_span.not_nil!.start_byte.should eq(chain.end_span.not_nil!.start_byte)
      arm.end_span.not_nil!.end_byte.should eq(chain.end_span.not_nil!.end_byte)
    end

    ordinary_outer = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if secondary") }.not_nil!
    ordinary_inner = tree.resolve(ordinary_outer.children[2])
    ordinary_inner.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    elsif_chain_text(result, ordinary_inner.span).should start_with("if inner")
    elsif_chain_following_arms(tree, ordinary_outer).size.should eq(1)
    ordinary_inner.end_span.should_not be_nil
    ordinary_outer.end_span.should_not be_nil
    ordinary_inner.end_span.not_nil!.start_byte.should_not eq(ordinary_outer.end_span.not_nil!.start_byte)
    ordinary_inner.end_span.not_nil!.end_byte.should_not eq(ordinary_outer.end_span.not_nil!.end_byte)
  end

  it "keeps suffixed keyword-like names as Calls before and inside an authentic chain" do
    source = <<-CRYSTAL
      class IfChainSuffixedLookalikes
        def self.choose(outer : Bool, inner : Bool) : Int32
          end?
          if?
          do?
          if outer
            end?
            1
          elsif inner
            if?
            2
          else
            do?
            3
          end
        end
      end
      CRYSTAL
    result = elsif_chain_parse(source, "suffixed-marker-lookalikes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    chain = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if outer") }.not_nil!
    arms = elsif_chain_following_arms(tree, chain)
    arms.size.should eq(2)
    arms.each do |arm|
      arm.end_span.not_nil!.start_byte.should eq(chain.end_span.not_nil!.start_byte)
      arm.end_span.not_nil!.end_byte.should eq(chain.end_span.not_nil!.end_byte)
    end
    elsif_chain_text(result, chain.end_span.not_nil!).should eq("end")

    {"end?", "if?", "do?"}.each do |name|
      calls = tree.nodes.select { |node| node.kind.call? && node.name == name }
      calls.size.should eq(2), "expected one pre-chain and one in-chain Call for #{name}"
      calls.each do |call|
        call.call_form.should eq(AdamasV2::CallForm::Implicit)
        call.children.should be_empty
        elsif_chain_text(result, call.span).should eq(name)
        elsif_chain_text(result, call.name_span.not_nil!).should eq(name)
      end
      calls.count { |call| call.span.start_byte < chain.span.start_byte }.should eq(1)
      calls.count do |call|
        call.span.start_byte > chain.span.start_byte &&
          call.span.start_byte < chain.end_span.not_nil!.start_byte
      end.should eq(1)
    end
  end

  it "keeps raw-CR comment contents opaque and preserves CRLF comments in an authentic chain" do
    source = String.build do |io|
      io << "class IfChainCrCommentProbe\n"
      io << "  def self.choose(first : Bool, second : Bool) : Int32\n"
      io << "    if first\n"
      io << "      1\n"
      io << "    elsif second # comment lookalikes\r end elsif false\n"
      io << "      2\n"
      io << "    else # CRLF comment\r\n"
      io << "      3\n"
      io << "    end\n"
      io << "  end\n"
      io << "end\n"
    end
    source.should contain("lookalikes\r end elsif false\n")
    source.should contain("CRLF comment\r\n")

    result = elsif_chain_parse(source, "raw-cr-comments")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    chain = tree.nodes.find { |node| node.kind.if? && elsif_chain_text(result, node.span).starts_with?("if first") }.not_nil!
    arms = elsif_chain_following_arms(tree, chain)
    arms.size.should eq(2)
    arms.each do |arm|
      arm.end_span.not_nil!.start_byte.should eq(chain.end_span.not_nil!.start_byte)
      arm.end_span.not_nil!.end_byte.should eq(chain.end_span.not_nil!.end_byte)
    end
    elsif_chain_text(result, chain.end_span.not_nil!).should eq("end")
  end

  it "keeps a bare carriage return outside comments tree-free" do
    source = "class IfChainBareCrProbe\n  def self.choose(first : Bool, second : Bool) : Int32\n    if first\n      1\r    elsif second\n      2\n    end\n  end\nend\n"
    source.should contain("1\r    elsif")
    result = elsif_chain_parse(source, "bare-cr-outside-comment")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
  end

  it "charges owner-inclusive AST depth independently of parser nesting and enforces both exact boundaries" do
    source = elsif_chain_source_for(5)
    baseline = elsif_chain_parse(source, "budget-baseline")
    baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)
    tree = baseline.tree.not_nil!
    depth = elsif_chain_depth(tree)
    node_count = tree.node_count.to_i32

    exact_depth = elsif_chain_parse(
      source,
      "ast-depth-exact",
      AdamasV2::ParseBudget.new(max_nesting: 256, max_nodes: node_count, max_ast_depth: depth)
    )
    exact_depth.status.should eq(AdamasV2::ParseStatus::Complete), exact_depth.issue.try(&.message)
    exact_depth.tree.not_nil!.node_count.should eq(node_count.to_i64)

    shallow = elsif_chain_parse(
      source,
      "ast-depth-minus-one",
      AdamasV2::ParseBudget.new(max_nesting: 256, max_nodes: node_count, max_ast_depth: depth - 1)
    )
    shallow.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    shallow.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    shallow.tree.should be_nil
    shallow.root.should be_nil

    exact_nodes = elsif_chain_parse(
      source,
      "node-count-exact",
      AdamasV2::ParseBudget.new(max_nesting: 256, max_nodes: node_count, max_ast_depth: 256)
    )
    exact_nodes.status.should eq(AdamasV2::ParseStatus::Complete), exact_nodes.issue.try(&.message)
    exact_nodes.tree.not_nil!.node_count.should eq(node_count.to_i64)

    one_short = elsif_chain_parse(
      source,
      "node-count-minus-one",
      AdamasV2::ParseBudget.new(max_nesting: 256, max_nodes: node_count - 1, max_ast_depth: 256)
    )
    one_short.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    one_short.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    one_short.tree.should be_nil
    one_short.root.should be_nil
  end

  it "enforces exact full-tree depth and node boundaries across method, callback, control, and case owners" do
    elsif_chain_assert_full_tree_budget_boundaries(elsif_chain_source_for(5), "direct-method")
    elsif_chain_assert_full_tree_budget_boundaries(elsif_chain_callback_budget_source, "call-block-callback")
    elsif_chain_assert_full_tree_budget_boundaries(elsif_chain_nested_owner_budget_source, "control-and-case")
  end

  it "keeps flat chain length distinct from parser nesting while charging structural AST depth" do
    AdamasV2::ParseBudget.new.max_nesting.should eq(128)
    AdamasV2::ParseBudget.new.max_ast_depth.should eq(256)
    flat_source = elsif_chain_source_for(129)
    flat_chain = elsif_chain_parse(
      flat_source,
      "flat-chain-below-ast-depth",
      AdamasV2::ParseBudget.new(max_nesting: 16, max_nodes: 100_000, max_ast_depth: 256)
    )
    flat_chain.status.should eq(AdamasV2::ParseStatus::Complete), flat_chain.issue.try(&.message)

    too_deep_source = elsif_chain_source_for(260)
    too_deep = elsif_chain_parse(
      too_deep_source,
      "structural-chain-over-ast-depth",
      AdamasV2::ParseBudget.new(max_nesting: 512, max_nodes: 100_000, max_ast_depth: 256)
    )
    too_deep.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    too_deep.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    too_deep.tree.should be_nil
    too_deep.root.should be_nil
  end
end
