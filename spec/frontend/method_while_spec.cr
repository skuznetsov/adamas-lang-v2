require "../spec_helper"

private def method_while_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-while", "mem://method-while/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_while_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def method_while_assert_no_tree_inside_call_block!(source : String) : Nil
  result = method_while_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue.range.start_byte.should eq(source.index("while false").not_nil!.to_i64)
  issue.range.end_byte.should eq(issue.range.start_byte + "while".bytesize)
  issue.range.should be_a(AdamasV2::SourceSpan)
  method_while_source_text(result, issue.range.as(AdamasV2::SourceSpan)).should eq("while")
end

describe "method-body while boundary" do
  it "keeps nested method-level if and while nodes source-owned with ordered children" do
    source = <<-CRYSTAL
      class MethodWhileProbe
        def run
          i = 0
          total = 0
          while i < 3
            if i == 1
              j = 0
              while j < 2
                total = total + 1
                j = j + 1
              end
            else
              total = total + i
            end
            i = i + 1
          end
          total
        end
      end
      CRYSTAL

    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loops = tree.nodes.select(&.kind.while?).sort_by(&.span.start_byte)
    loops.size.should eq(2)

    outer = loops.first
    outer.children.size.should eq(2)
    outer_condition = tree.resolve(outer.children[0])
    outer_condition.kind.call?.should be_true
    outer_body = tree.resolve(outer.children[1])
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    outer_body.children.size.should eq(2)
    conditional = tree.resolve(outer_body.children[0])
    conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    conditional.children.size.should eq(3)

    then_body = tree.resolve(conditional.children[1])
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    then_body.children.size.should eq(2)
    then_body.children.last.should eq(loops.last.ref)
    inner = tree.resolve(then_body.children.last)
    inner.children.size.should eq(2)
    tree.resolve(inner.children[0]).kind.call?.should be_true
    inner_body = tree.resolve(inner.children[1])
    inner_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    inner_body.children.size.should eq(2)

    outer_text = "while i < 3\n      if i == 1\n        j = 0\n        while j < 2\n          total = total + 1\n          j = j + 1\n        end\n      else\n        total = total + i\n      end\n      i = i + 1\n    end"
    inner_text = "while j < 2\n          total = total + 1\n          j = j + 1\n        end"
    method_while_source_text(result, outer.span).should eq(outer_text)
    method_while_source_text(result, inner.span).should eq(inner_text)
    outer.span.start_byte.should eq(source.index("while i < 3").not_nil!.to_i64)
    inner.span.start_byte.should eq(source.index("while j < 2").not_nil!.to_i64)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "refuses direct, if-nested, and unless-nested while inside do blocks without publishing a tree" do
    sources = [
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              while false
                1
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              if true
                while false
                  1
                end
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class MethodWhileCallBlockProbe
          def run
            loop do
              unless false
                while false
                  1
                end
              end
            end
            while false
              2
            end
          end
        end
        CRYSTAL
    ]

    sources.each { |source| method_while_assert_no_tree_inside_call_block!(source) }
  end

  it "restores method-level while admission after an ordinary do block" do
    source = <<-CRYSTAL
      class MethodWhileCallBlockResumeProbe
        def run
          loop do
            1
          end
          i = 0
          while i < 1
            i = i + 1
          end
          i
        end
      end
      CRYSTAL

    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.while?).should eq(1)
    call_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    tree.nodes.find(&.kind.while?).not_nil!.span.start_byte.should be > call_block.span.end_byte
  end

  it "accepts a physical semicolon as a method-body while separator" do
    source = "class MethodWhileSemicolonProbe\n  def run\n    while false; 1; end\n    7\n  end\nend\n"
    result = method_while_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop = tree.nodes.find(&.kind.while?).not_nil!
    method_while_source_text(result, loop.span).should eq("while false; 1; end")
    tree.resolve(loop.children[0]).kind.bool_literal?.should be_true
    tree.resolve(loop.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end
end
