require "../spec_helper"

private def postfix_return_while_parse(source : String, label : String = "root") : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("postfix-return-while-spec", "mem://postfix-return-while/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def postfix_return_while_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def postfix_return_while_fixture(owner : String, control : String, result_type : String = "Tuple(Int32, Int32)?") : String
  method = if owner.in?("class-self", "module-self")
             "  def self.run(index : Int32) : #{result_type}\n"
           else
             "  def run(index : Int32) : #{result_type}\n"
           end
  prefix = owner == "module-self" ? "module" : "class"
  "#{prefix} PostfixReturnProbe\n" +
    method +
    "    while index > 0\n" +
    "      return 7 #{control} index > 1\n" +
    "    end\n" +
    "    0\n" +
    "  end\n" +
    "end\n"
end

private def postfix_return_while_assert_postfix_return(result : AdamasV2::ParseResult, keyword : String) : Nil
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  controls = tree.nodes.select { |node| node.kind.if? || node.kind.unless? }
  controls.size.should eq(1)
  control = controls.first
  control.kind.if?.should eq(keyword == "if")
  control.kind.unless?.should eq(keyword == "unless")
  control.end_span.should be_nil
  control.children.size.should eq(3)
  returned = tree.resolve(control.children[1])
  returned.kind.return?.should be_true
  postfix_return_while_text(result, returned.span).should eq("return 7")
  condition = tree.resolve(control.children[0])
  postfix_return_while_text(result, condition.span).should eq("index > 1")
  postfix_return_while_text(result, control.span).should eq("return 7 #{keyword} index > 1")
end

private def postfix_return_while_rebase(
  result : AdamasV2::ParseResult,
  label : String,
  original : String,
  replacement : String,
) : AdamasV2::SyntaxTree
  original.bytesize.should eq(replacement.bytesize)
  offset = String.new(result.revision.bytes).index(original).not_nil!
  bytes = result.revision.bytes.dup
  replacement.to_slice.each_with_index { |byte, index| bytes[offset + index] = byte }
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("postfix-return-while-spec", "mem://postfix-return-while/#{label}", "root"),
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

describe "Return with postfix If/Unless inside While" do
  it "admits an ordinary method postfix-if Return inside While" do
    source = postfix_return_while_fixture("ordinary", "if")
    result = postfix_return_while_parse(source, "red-ordinary-postfix-if")
    postfix_return_while_assert_postfix_return(result, "if")
  end

  it "preserves postfix Return across ordinary, class-self, and module-self owners" do
    {
      {"ordinary-unless", "ordinary", "unless"},
      {"class-self-if", "class-self", "if"},
      {"class-self-unless", "class-self", "unless"},
      {"module-self-unless", "module-self", "unless"},
    }.each do |label, owner, keyword|
      result = postfix_return_while_parse(postfix_return_while_fixture(owner, keyword), label)
      postfix_return_while_assert_postfix_return(result, keyword)
    end
  end

  it "preserves plain and block Return routes with a nilable generic result" do
    sources = {
      "ordinary-plain" => <<-CRYSTAL,
        class PostfixReturnPlainProbe
          def run(index : Int32) : Tuple(Int32, Int32)?
            while index > 0
              return 7
            end
            0
          end
        end
        CRYSTAL
      "self-block-if" => <<-CRYSTAL,
        class PostfixReturnBlockProbe
          def self.run(index : Int32) : Tuple(Int32, Int32)?
            while index > 0
              if index > 1
                return 7
              end
            end
            0
          end
        end
        CRYSTAL
    }
    sources.each do |label, source|
      result = postfix_return_while_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      signature = tree.nodes.find!(&.kind.method_signature?)
      return_type = tree.resolve(signature.children.last)
      return_type.kind.nilable_type?.should be_true
      tree.resolve(return_type.children.first).kind.generic_type?.should be_true
      tree.nodes.count(&.kind.return?).should eq(1)
    end
  end

  it "authenticates the postfix marker against comments and line boundaries" do
    source = postfix_return_while_fixture("ordinary", "if")
    result = postfix_return_while_parse(source, "postfix-marker-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    comment_error = expect_raises(ArgumentError) do
      postfix_return_while_rebase(result, "comment-mask", "if index", "if#index")
    end
    comment_error.message.not_nil!.should eq("if requires a validated postfix or legacy block layout")

    newline_error = expect_raises(ArgumentError) do
      postfix_return_while_rebase(result, "newline-separator", "return 7 if index", "return 7\nif index")
    end
    newline_error.message.not_nil!.should eq("if requires a validated postfix or legacy block layout")
  end

  it "admits the Pin-accepted postfix Return in a callback under While" do
    source = <<-CRYSTAL
      class PostfixReturnCallbackProbe
        def run(index : Int32) : Tuple(Int32, Int32)?
          while index > 0
            each do
              return 7 if index > 1
            end
          end
          0
        end
      end
      CRYSTAL
    result = postfix_return_while_parse(source, "callback-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    postfix_return_while_assert_postfix_return(result, "if")

    tree = result.tree.not_nil!
    returned = tree.nodes.find!(&.kind.return?)
    control = tree.nodes.find! do |node|
      node.kind.if? && node.children.includes?(returned.ref)
    end
    block = tree.nodes.find! do |node|
      node.kind.block? && node.children.includes?(control.ref)
    end
    call_block = tree.nodes.find! do |node|
      node.kind.call_with_block? && node.children.includes?(block.ref)
    end
    postfix_return_while_text(result, call_block.span).should eq("each do
        return 7 if index > 1
      end")

    cursor = call_block
    reached_while = false
    tree.nodes.size.times do
      break if cursor.ref == tree.root
      cursor = tree.nodes.find! { |node| node.children.includes?(cursor.ref) }
      if cursor.kind.while?
        reached_while = true
        postfix_return_while_text(result, cursor.span).should eq("while index > 0
      each do
        return 7 if index > 1
      end
    end")
        break
      end
    end
    reached_while.should be_true
  end
end
