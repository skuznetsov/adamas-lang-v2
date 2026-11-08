require "../spec_helper"
require "../../src/adamas_v2"

private def symbol_literal_guard_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("symbol-literal-guard-#{label}", "mem://symbol-literal/guard/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def symbol_literal_guard_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  header_span : AdamasV2::SourceSpan? = node.header_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    name,
    value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    block_parameters,
    header_span
  )
end

private def symbol_literal_guard_rebuild(
  tree : AdamasV2::SyntaxTree,
  target : AdamasV2::SyntaxNode,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == target.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def symbol_literal_guard_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def symbol_literal_guard_standalone_tree(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
  value : String,
  name : String? = nil,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = [] of AdamasV2::BlockParameterMetadata,
  header_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(revision, "symbol-literal-standalone-forgery")
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  node = AdamasV2::SyntaxNode.new(
    ref,
    AdamasV2::SyntaxNodeKind::SymbolLiteral,
    span,
    name,
    value,
    [] of AdamasV2::NodeRef,
    block_parameters: block_parameters,
    header_span: header_span
  )
  AdamasV2::SyntaxTree.new(revision, arena, ref, [node])
end

describe "symbol literal source guards" do
  it "refuses quoted, operator-shaped, Unicode, and malformed symbol spellings" do
    # Refusal here records this bounded Adamas slice, not Crystal validity.
    [
      ":\"checked with space\"",
      ":+",
      ":[]",
      ":λ",
      ":readyλ",
      ":9bad",
    ].each_with_index do |spelling, index|
      source = "class DeferredSymbol#{index}\n  def value\n    consume(#{spelling})\n  end\nend\n"
      result = symbol_literal_guard_parse(source, "deferred-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), spelling
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "authenticates the value and full source span of terminal suffix symbols" do
    source = "class SymbolSuffixGuard\n  def value\n    consume(:ready?, :ready!, :writer=)\n  end\nend\n"
    result = symbol_literal_guard_parse(source, "suffix-source")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbols = tree.nodes.select { |node| node.kind.to_s == "SymbolLiteral" }
    symbols.map(&.value).should eq(["ready?", "ready!", "writer="])
    symbols.each do |symbol|
      symbol_literal_guard_text(result, symbol.span).should eq(":" + symbol.value.not_nil!)
    end

    question = symbols.first
    expect_raises(ArgumentError) do
      forged = symbol_literal_guard_copy(question, value: "ready")
      symbol_literal_guard_rebuild(tree, question, forged)
    end

    expect_raises(ArgumentError) do
      truncated = AdamasV2::SourceSpan.new(
        result.revision,
        question.span.start_byte,
        question.span.end_byte - 1
      )
      symbol_literal_guard_standalone_tree(result.revision, truncated, "ready")
    end
  end

  it "rejects forged payload, span, and unrelated metadata on a symbol leaf" do
    source = "class SymbolForgeryProbe\n  def value\n    consume(mode: :checked)\n  end\nend\n"
    result = symbol_literal_guard_parse(source, "source-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbol = tree.nodes.find { |node| node.kind.to_s == "SymbolLiteral" }.not_nil!

    expect_raises(ArgumentError) do
      forged = symbol_literal_guard_copy(symbol, value: "different")
      symbol_literal_guard_rebuild(tree, symbol, forged)
    end

    expect_raises(ArgumentError) do
      colonless_span = AdamasV2::SourceSpan.new(
        result.revision,
        symbol.span.start_byte + 1,
        symbol.span.end_byte
      )
      forged = symbol_literal_guard_copy(symbol, span: colonless_span)
      symbol_literal_guard_rebuild(tree, symbol, forged)
    end

    expect_raises(ArgumentError) do
      key_start = source.index("mode").not_nil!.to_i64
      key_span = AdamasV2::SourceSpan.new(result.revision, key_start, key_start + "mode".bytesize.to_i64)
      forged = symbol_literal_guard_copy(symbol, span: key_span, value: "mode")
      symbol_literal_guard_rebuild(tree, symbol, forged)
    end

    expect_raises(ArgumentError) do
      forged = symbol_literal_guard_copy(symbol, name: "unrelated")
      symbol_literal_guard_rebuild(tree, symbol, forged)
    end

    expect_raises(ArgumentError) do
      header = AdamasV2::SourceSpan.new(result.revision, symbol.span.start_byte, symbol.span.end_byte)
      forged = symbol_literal_guard_copy(symbol, header_span: header)
      symbol_literal_guard_rebuild(tree, symbol, forged)
    end

    expect_raises(ArgumentError) do
      parameter = AdamasV2::BlockParameterMetadata.new("forged", symbol.span)
      forged = symbol_literal_guard_copy(symbol, block_parameters: [parameter])
      symbol_literal_guard_rebuild(tree, symbol, forged)
    end

    symbol_literal_guard_text(result, symbol.span).should eq(":checked")
  end

  it "rejects a truncated prefix even when it is a standalone root leaf" do
    source = "class SymbolPrefixForgery\n  def value\n    consume(:checked)\n  end\nend\n"
    result = symbol_literal_guard_parse(source, "prefix-root")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbol = tree.nodes.find { |node| node.kind.to_s == "SymbolLiteral" }.not_nil!
    truncated = AdamasV2::SourceSpan.new(
      result.revision,
      symbol.span.start_byte,
      symbol.span.start_byte + ":check".bytesize.to_i64
    )

    expect_raises(ArgumentError) do
      symbol_literal_guard_standalone_tree(result.revision, truncated, "check")
    end
  end

  it "rejects spans that expand beyond the symbol token into whitespace or a delimiter" do
    source = "class SymbolExpandedSpan\n  def value\n    consume(mode: :checked )\n  end\nend\n"
    result = symbol_literal_guard_parse(source, "expanded-span")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    symbol = tree.nodes.find { |node| node.kind.to_s == "SymbolLiteral" }.not_nil!

    {
      symbol.span.end_byte + 1, # trailing horizontal whitespace
      symbol.span.end_byte + 2, # whitespace and the closing parenthesis
    }.each do |expanded_end|
      expect_raises(ArgumentError) do
        span = AdamasV2::SourceSpan.new(result.revision, symbol.span.start_byte, expanded_end)
        forged = symbol_literal_guard_copy(symbol, span: span)
        symbol_literal_guard_rebuild(tree, symbol, forged)
      end
    end
  end

  it "keeps the keyword-spelled value distinct from the real Include owner token" do
    source = "class IncludeBoundaryProbe\n  include Lockable\n  def value\n    consume(member: :include, terminator: :end)\n  end\nend\n"
    result = symbol_literal_guard_parse(source, "keyword-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    includes = tree.nodes.select { |node| node.kind.to_s == "Include" }
    includes.size.should eq(1)
    symbols = tree.nodes.select { |node| node.kind.to_s == "SymbolLiteral" }
    symbols.map(&.value).should eq(["include", "end"])
    symbols.each do |symbol|
      symbol_literal_guard_text(result, symbol.span).should eq(":" + symbol.value.not_nil!)
    end
  end

  it "refuses a selected SymbolLiteral before producing native scalar output" do
    parsed = symbol_literal_guard_parse(
      "class SymbolNativeBoundary\n  def value\n    :checked\n  end\nend\n",
      "native-selected-root"
    )
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    symbol = tree.nodes.find { |node| node.kind.to_s == "SymbolLiteral" }.not_nil!

    lowered = AdamasV2::ScalarLowerer.new(tree.revision).lower_roots(tree, [symbol.ref], symbol.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(symbol.span.start_byte)
    range.end_byte.should eq(symbol.span.end_byte)
  end
end
