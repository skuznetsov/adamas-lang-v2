require "../spec_helper"

private def boundary_parse(label : String, source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-keyword-boundary", "mem://break-next-keyword-boundary/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def boundary_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def boundary_clone_with_identifier_forgery(
  source_result : AdamasV2::ParseResult,
  label : String,
  transfer_kind : AdamasV2::SyntaxNodeKind,
  has_value : Bool,
) : AdamasV2::SyntaxTree
  tree = source_result.tree.not_nil!
  old_revision = source_result.revision
  old_nodes = tree.nodes
  transfer_index = old_nodes.index! { |node| node.kind == transfer_kind }
  transfer = old_nodes[transfer_index]
  keyword = transfer_kind.break? ? "break" : "next"
  keyword_end = transfer.span.start_byte + keyword.bytesize.to_i64
  bytes = old_revision.bytes
  parents = Array.new(old_nodes.size, -1)
  old_nodes.each_with_index do |node, parent_index|
    node.children.each { |child| parents[child.index.to_i] = parent_index }
  end
  shifted_value_index = -1
  shortened_ancestor_indices = [] of Int32

  if has_value
    value = tree.resolve(transfer.children.first)
    (value.span.start_byte - keyword_end).should eq(1)
    (value.span.end_byte - value.span.start_byte).should eq(1)
    bytes[keyword_end.to_i] = '1'.ord.to_u8
    bytes[value.span.start_byte.to_i] = ' '.ord.to_u8
    shifted_value_index = value.ref.index.to_i32

    old_end = transfer.span.end_byte
    cursor = transfer_index
    loop do
      shortened_ancestor_indices << cursor
      parent_index = parents[cursor]
      break if parent_index < 0 || old_nodes[parent_index].span.end_byte != old_end
      cursor = parent_index
    end
  else
    bytes[keyword_end.to_i].should eq('\n'.ord.to_u8)
    next_indent = bytes[keyword_end.to_i + 1]
    next_indent.in?(' '.ord.to_u8, '\t'.ord.to_u8).should be_true
    bytes[keyword_end.to_i] = '1'.ord.to_u8
    bytes[keyword_end.to_i + 1] = '\n'.ord.to_u8
  end

  source = String.new(bytes)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-keyword-boundary", "mem://break-next-keyword-boundary/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  refs = [] of AdamasV2::NodeRef

  old_nodes.each_with_index do |node, node_index|
    children = node.children.map { |child| refs[child.index.to_i] }
    start_byte = node.span.start_byte
    end_byte = node.span.end_byte
    if node_index == shifted_value_index
      start_byte -= 1
      end_byte -= 1
    elsif shortened_ancestor_indices.includes?(node_index)
      end_byte -= 1
    end
    span = AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
    name_span = node.name_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    end_span = node.end_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    header_span = node.header_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    block_parameters = node.block_parameters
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
      block_parameters: block_parameters,
      header_span: header_span
    )
  end
  unless has_value
    revision.byte_at(keyword_end).should eq('1'.ord.to_u8)
  end
  arena.finish(refs[tree.root.index.to_i])
end

private def boundary_zero_value_identifier_forgery(
  source_result : AdamasV2::ParseResult,
  label : String,
  transfer_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxTree
  tree = source_result.tree.not_nil!
  old_revision = source_result.revision
  old_nodes = tree.nodes
  keyword = transfer_kind.break? ? "break" : "next"
  forged_index = old_nodes.index! { |node| node.kind.call? && node.name == "#{keyword}1" }
  forged = old_nodes[forged_index]
  source = String.new(old_revision.bytes)
  source[forged.span.start_byte.to_i...forged.span.end_byte.to_i].should eq("#{keyword}1")
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-keyword-boundary", "mem://break-next-keyword-boundary/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  refs = [] of AdamasV2::NodeRef
  old_nodes.each_with_index do |node, node_index|
    children = node.children.map { |child| refs[child.index.to_i] }
    if node_index == forged_index
      refs << arena.append(
        transfer_kind,
        AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte - 1),
        children: children
      )
    else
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
  end
  arena.finish(refs[tree.root.index.to_i])
end

private def boundary_clone_without_transfer_gap(
  source_result : AdamasV2::ParseResult,
  label : String,
  transfer_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxTree
  tree = source_result.tree.not_nil!
  old_revision = source_result.revision
  old_nodes = tree.nodes
  transfer = old_nodes.find { |node| node.kind == transfer_kind }.not_nil!
  keyword = transfer_kind.break? ? "break" : "next"
  keyword_end = transfer.span.start_byte + keyword.bytesize.to_i64
  value = tree.resolve(transfer.children.first)
  value.span.start_byte.should eq(keyword_end + 1)
  boundary_text(old_revision, value.span).should eq("+1")

  source = String.new(old_revision.bytes[0_i64...keyword_end]) +
           String.new(old_revision.bytes[(keyword_end + 1)...old_revision.byte_size])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-keyword-boundary", "mem://break-next-keyword-boundary/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  refs = [] of AdamasV2::NodeRef
  shift = ->(span : AdamasV2::SourceSpan?) do
    span.try do |candidate|
      start_byte = candidate.start_byte >= keyword_end + 1 ? candidate.start_byte - 1 : candidate.start_byte
      end_byte = candidate.end_byte >= keyword_end + 1 ? candidate.end_byte - 1 : candidate.end_byte
      AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
    end
  end

  old_nodes.each do |node|
    children = node.children.map { |child| refs[child.index.to_i] }
    refs << arena.append(
      node.kind,
      shift.call(node.span).not_nil!,
      name: node.name,
      value: node.value,
      children: children,
      call_form: node.call_form,
      name_span: shift.call(node.name_span),
      path_is_absolute: node.path_is_absolute,
      is_struct: node.is_struct,
      is_abstract: node.is_abstract,
      visibility: node.visibility,
      end_span: shift.call(node.end_span),
      integer_literal: node.integer_literal,
      block_parameters: node.block_parameters,
      header_span: shift.call(node.header_span)
    )
  end
  arena.finish(refs[tree.root.index.to_i])
end

private def boundary_clone_while_condition_transfer(source_result : AdamasV2::ParseResult) : AdamasV2::SyntaxTree
  tree = source_result.tree.not_nil!
  old_revision = source_result.revision
  old_nodes = tree.nodes
  while_node = old_nodes.find(&.kind.while?).not_nil!
  condition = tree.resolve(while_node.children[0])
  body = tree.resolve(while_node.children[1])
  condition.kind.bool_literal?.should be_true
  body.kind.break?.should be_true
  condition_text = boundary_text(old_revision, condition.span)
  body_text = boundary_text(old_revision, body.span)
  condition_text.should eq("true")
  body_text.should eq("break")

  source = String.new(old_revision.bytes[0_i64...condition.span.start_byte]) +
           "break" +
           String.new(old_revision.bytes[condition.span.end_byte.to_i...body.span.start_byte.to_i]) +
           "true" +
           String.new(old_revision.bytes[body.span.end_byte.to_i...old_revision.byte_size.to_i])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-keyword-boundary", "mem://break-next-keyword-boundary/while-condition-transfer", "root"),
    source.to_slice
  )
  arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  refs = [] of AdamasV2::NodeRef
  old_nodes.each do |node|
    children = node.children.map { |child| refs[child.index.to_i] }
    replacement = if node.ref == condition.ref
                    {AdamasV2::SyntaxNodeKind::Break, AdamasV2::SourceSpan.new(revision, condition.span.start_byte, condition.span.end_byte + 1), nil}
                  elsif node.ref == body.ref
                    {AdamasV2::SyntaxNodeKind::BoolLiteral, AdamasV2::SourceSpan.new(revision, body.span.start_byte + 1, body.span.end_byte), "true"}
                  else
                    {node.kind, AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte), node.value}
                  end
    kind, span, value = replacement
    name_span = node.name_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    end_span = node.end_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    header_span = node.header_span.try { |candidate| AdamasV2::SourceSpan.new(revision, candidate.start_byte, candidate.end_byte) }
    refs << arena.append(
      kind,
      span,
      name: node.ref == condition.ref || node.ref == body.ref ? nil : node.name,
      value: value,
      children: children,
      call_form: node.ref == condition.ref || node.ref == body.ref ? nil : node.call_form,
      name_span: node.ref == condition.ref || node.ref == body.ref ? nil : name_span,
      path_is_absolute: node.ref == condition.ref || node.ref == body.ref ? false : node.path_is_absolute,
      is_struct: node.ref == condition.ref || node.ref == body.ref ? false : node.is_struct,
      is_abstract: node.ref == condition.ref || node.ref == body.ref ? false : node.is_abstract,
      visibility: node.ref == condition.ref || node.ref == body.ref ? nil : node.visibility,
      end_span: node.ref == condition.ref || node.ref == body.ref ? nil : end_span,
      integer_literal: node.ref == condition.ref || node.ref == body.ref ? nil : node.integer_literal,
      block_parameters: node.ref == condition.ref || node.ref == body.ref ? [] of AdamasV2::BlockParameterMetadata : node.block_parameters,
      header_span: node.ref == condition.ref || node.ref == body.ref ? nil : header_span
    )
  end
  arena.finish(refs[tree.root.index.to_i])
end

private def assert_transfer_shape_rejection(kind : AdamasV2::SyntaxNodeKind, &block : -> AdamasV2::SyntaxTree) : Nil
  error = expect_raises(ArgumentError) { yield }
  error.message.not_nil!.should contain("#{kind} requires an optional value and exact keyword-through-value span")
end

private def assert_transfer_value_boundary_rejection(kind : AdamasV2::SyntaxNodeKind, &block : -> AdamasV2::SyntaxTree) : Nil
  error = expect_raises(ArgumentError) { yield }
  # A forged child can fail whole-token authentication before the parent
  # transfer-layout guard runs. Both refusals preserve the source boundary.
  {
    "#{kind} requires an optional value and exact keyword-through-value span",
    "NumberLiteral nodes require exactly one typed source-matching integer or float payload and no children/name",
  }.should contain(error.message.not_nil!)
end

describe "Break/Next keyword source boundaries" do
  it "preserves ordinary identifier spellings and admits only measured whitespace values" do
    source = <<-CRYSTAL
      class BreakNextBoundaryProbe
        def run
          break 1
          next 1
          break
          next
          break1
          next1
        end
      end
      CRYSTAL
    result = boundary_parse("admitted-and-identifiers", source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    transfers = tree.nodes.select { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next) }
    transfers.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
    ])
    transfers.map { |node| boundary_text(result.revision, node.span) }.should eq(["break 1", "next 1", "break", "next"])
    tree.nodes.count { |node| node.kind.call? && node.name.try(&.in?("break1", "next1")) == true }.should eq(2)
  end

  it "admits adjacent parenthesized values with Pin's keyword-through-argument span" do
    {
      {"break(1)", AdamasV2::SyntaxNodeKind::Break},
      {"next(1)", AdamasV2::SyntaxNodeKind::Next},
    }.each_with_index do |(snippet, kind), index|
      source = "class BreakNextParenBoundaryProbe#{index}\n  def run\n    #{snippet}\n  end\nend\n"
      result = boundary_parse("paren-#{index}", source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      transfer = tree.nodes.find { |node| node.kind == kind }.not_nil!
      transfer.children.size.should eq(1)
      keyword = kind.break? ? "break" : "next"
      boundary_text(result.revision, transfer.span).should eq("#{keyword}(1")
      value = tree.resolve(transfer.children.first)
      value.kind.number_literal?.should be_true
      value.value.should eq("1")
      boundary_text(result.revision, value.span).should eq("1")
      transfer.name.should be_nil
      transfer.name_span.should be_nil
      transfer.call_form.should be_nil
    end
  end

  it "rejects fully source-owned Break/Next value graphs whose keyword is only an identifier prefix" do
    {
      {"break", AdamasV2::SyntaxNodeKind::Break},
      {"next", AdamasV2::SyntaxNodeKind::Next},
    }.each do |keyword, kind|
      source = "class Boundary#{keyword.capitalize}\n  def run\n    #{keyword} 1\n  end\nend\n"
      parsed = boundary_parse("valid-#{keyword}-value", source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      transfer = parsed.tree.not_nil!.nodes.find { |node| node.kind == kind }.not_nil!
      keyword_end = transfer.span.start_byte + keyword.bytesize.to_i64
      value = parsed.tree.not_nil!.resolve(transfer.children.first)
      gap = value.span.start_byte - keyword_end
      gap.should eq(1)
      assert_transfer_value_boundary_rejection(kind) do
        boundary_clone_with_identifier_forgery(parsed, "forged-#{keyword}-value", kind, true)
      end
    end
  end

  it "rejects zero-value Break/Next nodes over identifier prefixes" do
    {
      {"break", AdamasV2::SyntaxNodeKind::Break},
      {"next", AdamasV2::SyntaxNodeKind::Next},
    }.each do |keyword, kind|
      source = "class Boundary#{keyword.capitalize}\n  def run\n    #{keyword}1; 0\n  end\nend\n"
      parsed = boundary_parse("valid-#{keyword}-zero", source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      assert_transfer_shape_rejection(kind) do
        boundary_zero_value_identifier_forgery(parsed, "forged-#{keyword}-zero", kind)
      end
    end
  end

  it "rejects source-owned valued transfers whose payload starts without a separator" do
    {
      {"break", AdamasV2::SyntaxNodeKind::Break},
      {"next", AdamasV2::SyntaxNodeKind::Next},
    }.each do |keyword, kind|
      source = "class Boundary#{keyword.capitalize}AdjacentValue\n  def run\n    #{keyword} +1\n  end\nend\n"
      parsed = boundary_parse("valid-#{keyword}-separated-value", source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      assert_transfer_value_boundary_rejection(kind) do
        boundary_clone_without_transfer_gap(parsed, "forged-#{keyword}-adjacent-value", kind)
      end
    end
  end

  it "rejects a source-owned Break grafted into a While condition" do
    source = "class WhileConditionTransferProbe\n  def run\n    while true\n      break\n    end\n  end\nend\n"
    parsed = boundary_parse("while-condition-source", source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    expect_raises(ArgumentError) { boundary_clone_while_condition_transfer(parsed) }
  end
end
