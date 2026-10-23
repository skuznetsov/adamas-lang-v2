require "../spec_helper"

private def common_break_next_integrity_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-break-next-integrity", "mem://common-break-next-integrity/#{label}", "root"),
    source.to_slice
  )
end

private def common_break_next_integrity_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = common_break_next_integrity_revision(source, label)
  AdamasV2::Parser.new(revision).parse
end

private def common_break_next_integrity_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32])
end

private def common_break_next_integrity_expect_signed_postfix_carrier(
  source : String,
  label : String,
  expected_kind : AdamasV2::SyntaxNodeKind,
  expected_call_form : AdamasV2::CallForm? = nil,
  expected_receiver_call_name : String? = nil,
) : Nil
  result = common_break_next_integrity_parse(source, label)
  failure_message = result.issue.try do |issue|
    "#{label}: #{source.inspect}: #{issue.message} [#{issue.range.start_byte}, #{issue.range.end_byte})"
  end
  result.status.should eq(AdamasV2::ParseStatus::Complete), failure_message
  tree = result.tree.not_nil!
  signed_call = tree.nodes.find do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+" &&
      node.children.any? { |child| tree.nodes[child.index.to_i32]?.try(&.kind.break?) == true }
  end.not_nil!
  signed_call.children.size.should eq(2)
  carrier_ref = signed_call.children.last
  carrier = tree.nodes[carrier_ref.index.to_i32].not_nil!
  carrier.ref.should eq(carrier_ref)
  carrier.kind.should eq(expected_kind)
  if expected_call_form
    carrier.call_form.should eq(expected_call_form)
  end
  head_ref = carrier.children.first
  head = tree.nodes[head_ref.index.to_i32].not_nil!
  if receiver_call_name = expected_receiver_call_name
    carrier.children.size.should eq(1)
    head.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    head.name.should eq(receiver_call_name)
    head.children.size.should eq(1)
    number_ref = head.children.first
    number = tree.nodes[number_ref.index.to_i32].not_nil!
    number.ref.should eq(number_ref)
    number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    head.span.start_byte.should eq(number.span.start_byte)
    number.span.start_byte.should eq(signed_call.name_span.not_nil!.end_byte)
    carrier.span.start_byte.should eq(number.span.start_byte)
  else
    head.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    carrier.span.start_byte.should eq(head.span.start_byte)
    head.span.start_byte.should eq(signed_call.name_span.not_nil!.end_byte)
  end
  head.ref.should eq(head_ref)
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes).root.should eq(tree.root)
end

private def common_break_next_integrity_expect_signed_association_forgery_rejected(
  source : String,
  label : String,
  transfer_value_span : Tuple(Int64, Int64)? = nil,
  keyword : String = "break",
) : Nil
  revision = common_break_next_integrity_revision(source, label)
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  transfer_end = if value_span = transfer_value_span
                   value_span[1]
                 else
                   keyword.bytesize.to_i64
                 end
  children = [] of AdamasV2::NodeRef
  if value_span = transfer_value_span
    value_start, value_end = value_span
    value_spelling = source.byte_slice(value_start.to_i32, (value_end - value_start).to_i32)
    value = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, value_start, value_end),
      integer_literal: AdamasV2::IntegerLiteralPayload.new(
        value_spelling,
        value_spelling.to_i64,
        AdamasV2::IntegerLiteralKind::Decimal
      )
    )
    children << value
  end
  transfer = builder.append(
    keyword == "break" ? AdamasV2::SyntaxNodeKind::Break : AdamasV2::SyntaxNodeKind::Next,
    AdamasV2::SourceSpan.new(revision, 0_i64, transfer_end),
    children: children
  )
  operator_start = source.index('+').not_nil!.to_i64
  number_start = operator_start + 1
  number_end = number_start + 1
  number = builder.append(
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    AdamasV2::SourceSpan.new(revision, number_start, number_end),
    integer_literal: AdamasV2::IntegerLiteralPayload.new(
      source.byte_slice(number_start.to_i32, 1),
      source.byte_slice(number_start.to_i32, 1).to_i64,
      AdamasV2::IntegerLiteralKind::Decimal
    )
  )
  call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    name: "+",
    children: [transfer, number],
    call_form: AdamasV2::CallForm::Operator,
    name_span: AdamasV2::SourceSpan.new(revision, operator_start, operator_start + 1)
  )

  expect_raises(ArgumentError) { builder.finish(call) }
end

private def common_break_next_integrity_remap_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan?,
) : AdamasV2::SourceSpan?
  return nil unless span

  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def common_break_next_integrity_rewrite_tree(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  replaced_ref : AdamasV2::NodeRef,
  replacement_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxTree
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  refs = Hash(Int64, AdamasV2::NodeRef).new

  tree.nodes.each do |node|
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    ref = if node.ref == replaced_ref
            builder.append(replacement_kind, span)
          else
            children = node.children.map do |child|
              refs.fetch(child.index) { raise ArgumentError.new("forged-tree copy lost a child") }
            end
            block_parameters = node.block_parameters.map do |parameter|
              AdamasV2::BlockParameterMetadata.new(
                parameter.name,
                AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
              )
            end
            layout = node.multi_assignment_layout.try do |value|
              AdamasV2::MultiAssignmentLayout.new(
                value.target_count,
                AdamasV2::SourceSpan.new(revision, value.assignment_span.start_byte, value.assignment_span.end_byte)
              )
            end
            builder.append(
              node.kind,
              span,
              name: node.name,
              value: node.value,
              children: children,
              call_form: node.call_form,
              name_span: common_break_next_integrity_remap_span(revision, node.name_span),
              path_is_absolute: node.path_is_absolute,
              is_struct: node.is_struct,
              is_abstract: node.is_abstract,
              visibility: node.visibility,
              end_span: common_break_next_integrity_remap_span(revision, node.end_span),
              integer_literal: node.integer_literal,
              block_parameters: block_parameters,
              header_span: common_break_next_integrity_remap_span(revision, node.header_span),
              multi_assignment_layout: layout
            )
          end
    refs[node.ref.index] = ref
  end

  root = refs.fetch(tree.root.index) { raise ArgumentError.new("forged-tree copy lost its root") }
  builder.finish(root)
end

private def common_break_next_integrity_expect_forged_context_rejected(
  source : String,
  local_name : String,
  keyword : String,
  label : String,
) : Nil
  base_revision = common_break_next_integrity_revision(source, "base-#{label}")
  parsed = AdamasV2::Parser.new(base_revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!

  target_start = source.rindex(local_name).not_nil!.to_i64
  target = tree.nodes.find do |node|
    exact_span = node.span.start_byte == target_start &&
                 node.span.end_byte == target_start + local_name.bytesize.to_i64
    local = node.kind.var? && node.name == local_name
    implicit_call = node.kind.call? && node.name == local_name &&
                    node.call_form == AdamasV2::CallForm::Implicit && node.children.empty?
    exact_span && (local || implicit_call)
  end.not_nil!

  prefix = source.byte_slice(0, target_start.to_i32)
  suffix_start = target_start.to_i32 + local_name.bytesize
  suffix = source.byte_slice(suffix_start, source.bytesize - suffix_start)
  rewritten_source = prefix + keyword + suffix
  revision = common_break_next_integrity_revision(rewritten_source, "forged-#{label}")
  replacement_kind = keyword == "break" ? AdamasV2::SyntaxNodeKind::Break : AdamasV2::SyntaxNodeKind::Next

  expect_raises(ArgumentError) do
    common_break_next_integrity_rewrite_tree(tree, revision, target.ref, replacement_kind)
  end
end

describe "common Break/Next tree integrity" do
  it "rejects transfer nodes with a forged child ref, excess values, or a shifted keyword span" do
    bad_ref_source = "break"
    bad_ref_revision = common_break_next_integrity_revision(bad_ref_source, "bad-child-ref")
    bad_ref_arena = AdamasV2::ArenaId.create(bad_ref_revision, "bad-child-ref")
    bad_ref = AdamasV2::NodeRef.new(bad_ref_arena, 0_i64)
    bad_ref_node = AdamasV2::SyntaxNode.new(
      bad_ref,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SourceSpan.new(bad_ref_revision, 0_i64, 5_i64),
      nil,
      nil,
      [bad_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(bad_ref_revision, bad_ref_arena, bad_ref, [bad_ref_node])
    end

    arity_source = "break left, right"
    arity_revision = common_break_next_integrity_revision(arity_source, "excess-values")
    arity_builder = AdamasV2::SyntaxArenaBuilder.new(arity_revision, AdamasV2::ParseBudget.new)
    left_start = arity_source.index("left").not_nil!.to_i64
    right_start = arity_source.index("right").not_nil!.to_i64
    left = arity_builder.append(
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(arity_revision, left_start, left_start + 4),
      "left"
    )
    right = arity_builder.append(
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(arity_revision, right_start, right_start + 5),
      "right"
    )
    transfer = arity_builder.append(
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SourceSpan.new(arity_revision, 0_i64, arity_source.bytesize.to_i64),
      children: [left, right]
    )
    arity_error = expect_raises(ArgumentError) { arity_builder.finish(transfer) }
    arity_error.message.should eq("Break requires an optional value and exact keyword-through-value span")

    shifted_source = "break"
    shifted_revision = common_break_next_integrity_revision(shifted_source, "shifted-keyword")
    shifted_builder = AdamasV2::SyntaxArenaBuilder.new(shifted_revision, AdamasV2::ParseBudget.new)
    shifted = shifted_builder.append(
      AdamasV2::SyntaxNodeKind::Next,
      AdamasV2::SourceSpan.new(shifted_revision, 1_i64, 5_i64)
    )
    shifted_error = expect_raises(ArgumentError) { shifted_builder.finish(shifted) }
    shifted_error.message.should eq("Next requires an optional value and exact keyword-through-value span")
  end

  it "rejects source-authenticated leading transfers in ordinary call, assignment, index, array, property, receiver, and hash-key slots" do
    cases = [
      {"call-argument", <<-CRYSTAL, "brkxx", "break"
        class BreakNextCallArgumentForgery
          def run() : Int32
            brkxx = 1
            consume(brkxx)
            0
          end
        end
        CRYSTAL
      },
      {"signed-call-argument", <<-CRYSTAL, "brkxx", "break"
        class BreakNextSignedCallArgumentForgery
          def run() : Int32
            brkxx = 1
            consume(brkxx+1)
            0
          end
        end
        CRYSTAL
      },
      {"plain-assignment-rhs", <<-CRYSTAL, "nxtx", "next"
        class BreakNextPlainAssignmentForgery
          def run() : Int32
            nxtx = 1
            result = 0
            result = nxtx
            result
          end
        end
        CRYSTAL
      },
      {"signed-assignment-rhs", <<-CRYSTAL, "brkxx", "break"
        class BreakNextSignedAssignmentForgery
          def run() : Int32
            brkxx = 1
            result = brkxx+1
            result
          end
        end
        CRYSTAL
      },
      {"typed-local-initializer", <<-CRYSTAL, "brkxx", "break"
        class BreakNextTypedLocalForgery
          def run() : Int32
            brkxx = 1
            result : Int32 = brkxx+1
            result
          end
        end
        CRYSTAL
      },
      {"typed-property-initializer", <<-CRYSTAL, "brkxx", "break"
        class BreakNextTypedPropertyForgery
          property count : Int32 = brkxx+1
        end
        CRYSTAL
      },
      {"multi-assignment-rhs", <<-CRYSTAL, "brkxx", "break"
        class BreakNextMultiAssignmentForgery
          def run() : Int32
            brkxx = 1
            left, right = brkxx+1, 0
            left
          end
        end
        CRYSTAL
      },
      {"compound-assignment-rhs", <<-CRYSTAL, "nxtx", "next"
        class BreakNextCompoundAssignmentForgery
          def run() : Int32
            nxtx = 1
            counter = 0
            counter += nxtx
            counter
          end
        end
        CRYSTAL
      },
      {"index-argument", <<-CRYSTAL, "nxtx", "next"
        class BreakNextIndexArgumentForgery
          def run() : Int32
            items = 1
            nxtx = 0
            items[nxtx]
          end
        end
        CRYSTAL
      },
      {"array-element", <<-CRYSTAL, "nxtx", "next"
        class BreakNextArrayElementForgery
          def run() : Int32
            nxtx = 1
            [nxtx]
          end
        end
        CRYSTAL
      },
      {"direct-receiver", <<-CRYSTAL, "brkxx", "break"
        class BreakNextReceiverForgery
          def run() : Int32
            brkxx = 1
            brkxx.inspect
            0
          end
        end
        CRYSTAL
      },
      {"hash-key", <<-CRYSTAL, "brkxx", "break"
        class BreakNextHashKeyForgery
          def run() : Int32
            brkxx = 1
            {brkxx => 2}
            0
          end
        end
        CRYSTAL
      },
      {"unary-prefix-operand", <<-CRYSTAL, "brkxx", "break"
        class BreakNextUnaryPrefixForgery
          def run() : Int32
            brkxx = 1
            -brkxx
            0
          end
        end
        CRYSTAL
      },
      {"range-right-endpoint", <<-CRYSTAL, "nxtx", "next"
        class BreakNextRangeEndpointForgery
          def run() : Int32
            nxtx = 2
            1..nxtx
            0
          end
        end
        CRYSTAL
      },
      {"if-condition", <<-CRYSTAL, "nxtx", "next"
        class BreakNextIfConditionForgery
          def run() : Int32
            nxtx = true
            if nxtx
              1
            else
              0
            end
          end
        end
        CRYSTAL
      },
    ]

    cases.each do |label, source, local_name, keyword|
      common_break_next_integrity_expect_forged_context_rejected(source, local_name, keyword, label)
    end
  end

  it "reconstructs grouped, infix-RHS, and hash-value transfers through the public tree validator" do
    grouped_source = "(break)\n"
    grouped_result = common_break_next_integrity_parse(grouped_source, "grouped-positive")
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    grouped_transfer = grouped_tree.nodes.find(&.kind.break?).not_nil!
    common_break_next_integrity_text(grouped_result.revision, grouped_transfer.span).should eq("break")
    grouped_parent = grouped_tree.nodes.find { |node| node.children.includes?(grouped_transfer.ref) }.not_nil!
    grouped_parent.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    AdamasV2::SyntaxTree.new(grouped_tree.revision, grouped_tree.arena_id, grouped_tree.root, grouped_tree.nodes).root.should eq(grouped_tree.root)

    infix_source = "def run() : Int32\n  result = 1 + break 2\n  0\nend\n"
    infix_result = common_break_next_integrity_parse(infix_source, "infix-positive")
    infix_result.status.should eq(AdamasV2::ParseStatus::Complete), infix_result.issue.try(&.message)
    infix_tree = infix_result.tree.not_nil!
    infix_transfer = infix_tree.nodes.find(&.kind.break?).not_nil!
    common_break_next_integrity_text(infix_result.revision, infix_transfer.span).should eq("break 2")
    infix_parent = infix_tree.nodes.find { |node| node.children.includes?(infix_transfer.ref) }.not_nil!
    infix_parent.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    infix_parent.name.should eq("+")
    infix_parent.call_form.should eq(AdamasV2::CallForm::Operator)
    infix_parent.children.last.should eq(infix_transfer.ref)
    AdamasV2::SyntaxTree.new(infix_tree.revision, infix_tree.arena_id, infix_tree.root, infix_tree.nodes).root.should eq(infix_tree.root)

    hash_source = "def run() : Int32\n  {\"key\" => break 1}\n  0\nend\n"
    hash_result = common_break_next_integrity_parse(hash_source, "hash-value-positive")
    hash_result.status.should eq(AdamasV2::ParseStatus::Complete), hash_result.issue.try(&.message)
    hash_tree = hash_result.tree.not_nil!
    hash_transfer = hash_tree.nodes.find(&.kind.break?).not_nil!
    common_break_next_integrity_text(hash_result.revision, hash_transfer.span).should eq("break 1")
    hash_parent = hash_tree.nodes.find { |node| node.children.includes?(hash_transfer.ref) }.not_nil!
    hash_parent.kind.in?(AdamasV2::SyntaxNodeKind::HashLiteral, AdamasV2::SyntaxNodeKind::NonemptyHashLiteral).should be_true
    hash_parent.children.last.should eq(hash_transfer.ref)
    AdamasV2::SyntaxTree.new(hash_tree.revision, hash_tree.arena_id, hash_tree.root, hash_tree.nodes).root.should eq(hash_tree.root)

    signed_source = "break()+2.to_i32*3\n"
    signed_result = common_break_next_integrity_parse(signed_source, "signed-number-suffix")
    signed_result.status.should eq(AdamasV2::ParseStatus::Complete), signed_result.issue.try(&.message)
    signed_tree = signed_result.tree.not_nil!
    signed_call = signed_tree.nodes.find { |node| node.kind.call? && node.name == "+" && node.call_form == AdamasV2::CallForm::Operator }.not_nil!
    signed_transfer = signed_tree.nodes.find(&.kind.break?).not_nil!
    signed_call.children.first.should eq(signed_transfer.ref)
    AdamasV2::SyntaxTree.new(signed_tree.revision, signed_tree.arena_id, signed_tree.root, signed_tree.nodes).root.should eq(signed_tree.root)

    hash_key_source = "def run() : Int32\n  {1 + break(2) => 3}\n  0\nend\n"
    hash_key_result = common_break_next_integrity_parse(hash_key_source, "hash-key-consumed-close")
    hash_key_result.status.should eq(AdamasV2::ParseStatus::Complete), hash_key_result.issue.try(&.message)
    hash_key_tree = hash_key_result.tree.not_nil!
    hash_key_transfer = hash_key_tree.nodes.find(&.kind.break?).not_nil!
    hash_key_parent = hash_key_tree.nodes.find { |node| node.kind.call? && node.name == "+" && node.children.includes?(hash_key_transfer.ref) }.not_nil!
    hash_key = hash_key_tree.nodes.find(&.kind.nonempty_hash_literal?).not_nil!
    hash_key.children.first.should eq(hash_key_parent.ref)
    AdamasV2::SyntaxTree.new(hash_key_tree.revision, hash_key_tree.arena_id, hash_key_tree.root, hash_key_tree.nodes).root.should eq(hash_key_tree.root)
  end

  it "preserves Pin's source association between signed operators and transfer payloads" do
    adjacent_source = "break+1\n"
    adjacent_result = common_break_next_integrity_parse(adjacent_source, "adjacent-transfer-operator")
    adjacent_result.status.should eq(AdamasV2::ParseStatus::Complete), adjacent_result.issue.try(&.message)
    adjacent_tree = adjacent_result.tree.not_nil!
    adjacent_call = adjacent_tree.nodes.find do |node|
      node.kind.call? && node.name == "+" && node.call_form == AdamasV2::CallForm::Operator &&
        node.children.any? { |ref| adjacent_tree.nodes[ref.index.to_i32]?.try(&.kind.break?) == true }
    end.not_nil!
    adjacent_transfer = adjacent_tree.nodes[adjacent_call.children.first.index.to_i32].not_nil!
    adjacent_transfer.children.should be_empty

    spaced_source = "break +1\n"
    spaced_result = common_break_next_integrity_parse(spaced_source, "spaced-transfer-payload")
    spaced_result.status.should eq(AdamasV2::ParseStatus::Complete), spaced_result.issue.try(&.message)
    spaced_tree = spaced_result.tree.not_nil!
    spaced_transfer = spaced_tree.nodes.find(&.kind.break?).not_nil!
    spaced_transfer.children.size.should eq(1)
    spaced_payload = spaced_tree.nodes[spaced_transfer.children.first.index.to_i32].not_nil!
    spaced_payload.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    common_break_next_integrity_text(spaced_result.revision, spaced_transfer.span).should eq("break +1")

    payload_source = "break 1+2\n"
    payload_result = common_break_next_integrity_parse(payload_source, "transfer-payload-infix")
    payload_result.status.should eq(AdamasV2::ParseStatus::Complete), payload_result.issue.try(&.message)
    payload_tree = payload_result.tree.not_nil!
    payload_transfer = payload_tree.nodes.find(&.kind.break?).not_nil!
    payload_transfer.children.size.should eq(1)
    payload_expression = payload_tree.nodes[payload_transfer.children.first.index.to_i32].not_nil!
    payload_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    payload_expression.name.should eq("+")
    common_break_next_integrity_text(payload_result.revision, payload_transfer.span).should eq("break 1+2")

    adjacent_payload_source = "break(1)+2\n"
    adjacent_payload_result = common_break_next_integrity_parse(adjacent_payload_source, "adjacent-parenthesized-transfer-payload")
    adjacent_payload_result.status.should eq(AdamasV2::ParseStatus::Complete), adjacent_payload_result.issue.try(&.message)
    adjacent_payload_tree = adjacent_payload_result.tree.not_nil!
    adjacent_payload_transfer = adjacent_payload_tree.nodes.find(&.kind.break?).not_nil!
    adjacent_payload_call = adjacent_payload_tree.nodes.find do |node|
      node.kind.call? && node.name == "+" && node.children.includes?(adjacent_payload_transfer.ref)
    end.not_nil!
    adjacent_payload_transfer.children.size.should eq(1)
    common_break_next_integrity_text(adjacent_payload_result.revision, adjacent_payload_transfer.span).should eq("break(1")
    adjacent_payload_call.children.first.should eq(adjacent_payload_transfer.ref)

    spaced_parenthesized_source = "break (1)+2\n"
    spaced_parenthesized_result = common_break_next_integrity_parse(spaced_parenthesized_source, "spaced-parenthesized-transfer-payload")
    spaced_parenthesized_result.status.should eq(AdamasV2::ParseStatus::Complete), spaced_parenthesized_result.issue.try(&.message)
    spaced_parenthesized_tree = spaced_parenthesized_result.tree.not_nil!
    spaced_parenthesized_transfer = spaced_parenthesized_tree.nodes.find(&.kind.break?).not_nil!
    spaced_parenthesized_expression = spaced_parenthesized_tree.nodes[spaced_parenthesized_transfer.children.first.index.to_i32].not_nil!
    spaced_parenthesized_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    common_break_next_integrity_text(spaced_parenthesized_result.revision, spaced_parenthesized_transfer.span).should eq("break (1)+2")

    common_break_next_integrity_expect_signed_association_forgery_rejected(
      "break +1",
      "spaced-payload-forged-as-outer-operator"
    )
    common_break_next_integrity_expect_signed_association_forgery_rejected(
      "break 1+2",
      "unparenthesized-payload-forged-as-outer-operator",
      {6_i64, 7_i64}
    )
    common_break_next_integrity_expect_signed_association_forgery_rejected(
      "next +1",
      "spaced-next-payload-forged-as-outer-operator",
      keyword: "next"
    )
    common_break_next_integrity_expect_signed_association_forgery_rejected(
      "next 1+2",
      "unparenthesized-next-payload-forged-as-outer-operator",
      {5_i64, 6_i64},
      "next"
    )
  end

  it "authenticates signed-transfer numeric heads through admitted atomic postfix carriers" do
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.foo(1)\n",
      "signed-parenthesized-receiver",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::ReceiverParenthesized
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2[0]\n",
      "signed-index-read",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::IndexRead
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.to_i32.nil?\n",
      "signed-nil-predicate",
      AdamasV2::SyntaxNodeKind::NilPredicate,
      nil,
      "to_i32"
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.as(Int32)\n",
      "signed-cast",
      AdamasV2::SyntaxNodeKind::Cast
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.as?(Int32)\n",
      "signed-nilable-cast",
      AdamasV2::SyntaxNodeKind::NilableCast
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.@value\n",
      "signed-read-instance-variable",
      AdamasV2::SyntaxNodeKind::ReadInstanceVar
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.foo(&.bar)\n",
      "signed-receiver-shorthand",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::ReceiverParenthesizedShorthand
    )
    common_break_next_integrity_expect_signed_postfix_carrier(
      "break+2.foo(1, &.bar)\n",
      "signed-receiver-shorthand-with-arguments",
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    )
  end

  it "keeps direct numeric nil predicates unsupported despite Pin syntax acceptance" do
    sources = {
      {"2.nil?\n", "plain-direct-numeric-nil-predicate"},
      {"break+2.nil?\n", "break-direct-numeric-nil-predicate"},
      {"next+2.nil?\n", "next-direct-numeric-nil-predicate"},
    }

    sources.each do |source, label|
      result = common_break_next_integrity_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      result.issue.not_nil!.message.should eq("numeric receiver nil? predicate is outside the nominal method expression slice")
    end
  end

  it "rejects a signed transfer operator whose numeric operand is relocated after the authenticated token" do
    source = "break+1+1"
    revision = common_break_next_integrity_revision(source, "relocated-signed-number")
    builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    transfer = builder.append(
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SourceSpan.new(revision, 0_i64, 5_i64)
    )
    digit_start = 8_i64
    number = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, digit_start, digit_start + 1),
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    forged_call = builder.append(
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, 9_i64),
      name: "+",
      children: [transfer, number],
      call_form: AdamasV2::CallForm::Operator,
      name_span: AdamasV2::SourceSpan.new(revision, 5_i64, 6_i64)
    )
    expect_raises(ArgumentError) { builder.finish(forged_call) }
  end
end
