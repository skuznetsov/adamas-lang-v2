require "set"

module AdamasV2
  # Canonicalizes symbolic Boolean operators in an experimental source revision.
  # Publication requires the candidate to reparse with the same source roles.
  class AdamasBooleanFormatter
    def self.format(
      revision : SourceRevision,
      language_profile : SourceLanguageProfile,
      budget : ParseBudget = ParseBudget.new,
    ) : SourceRevision
      return revision unless language_profile.experimental_adamas?

      original = Parser.new(revision, budget, language_profile: language_profile).parse.tree
      return revision unless original

      edits = operator_edits(original)
      return revision if edits.empty?

      bytes = revision.bytes
      offsets = [] of Tuple(Int64, Int64)
      text = String.build do |output|
        cursor = 0_i64
        shift = 0_i64
        edits.each do |start, replacement|
          output.write(bytes[cursor.to_i32, (start - cursor).to_i32])
          output << replacement
          cursor = start + 2
          shift += replacement.bytesize.to_i64 - 2
          offsets << {cursor, shift}
        end
        output.write(bytes[cursor.to_i32, bytes.size - cursor.to_i32])
      end

      candidate = SourceRevision.capture(revision.unit, text.to_slice)
      formatted = Parser.new(candidate, budget, language_profile: language_profile).parse.tree
      if formatted && AdamasBooleanFormatGuard.new(offsets).equivalent?(original, formatted) &&
         operator_edits(formatted).empty?
        candidate
      else
        revision
      end
    end

    private def self.operator_edits(tree : SyntaxTree) : Array(Tuple(Int64, String))
      nodes = tree.nodes
      revision = tree.revision
      layout = SyntaxSourceLayout.new(revision, nodes, language_profile: tree.language_profile)
      exposed = exposed_logic(tree, nodes)
      edits = [] of Tuple(Int64, String)
      nodes.each do |node|
        next if exposed.includes?(node.ref)

        case node.kind
        when .and?
          symbol = "&&"
          word = "and"
        when .or?
          symbol = "||"
          word = "or"
        else
          next
        end
        left = tree.resolve(node.children.first)
        right_start = tree.resolve(node.children.last).span.start_byte
        left_end = layout.expression_consumed_end(left, nodes)
        next unless left_end
        start = layout.skip_horizontal_only(left_end, right_start)
        next unless start && start + 2 <= right_start && layout.span_matches_at?(start, symbol) &&
                    layout.operator_token_at?(start, start + 2, symbol)

        prefix = start == left_end ? " " : ""
        next_byte = revision.byte_at(start + 2)
        suffix = next_byte.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8) ? "" : " "
        edits << {start, "#{prefix}#{word}#{suffix}"}
      end
      edits.sort_by!(&.first)
    end

    private def self.exposed_logic(tree : SyntaxTree, nodes : Array(SyntaxNode)) : Set(NodeRef)
      pending = [] of NodeRef
      nodes.each do |node|
        case node.kind
        when .ternary?, .range_literal?
          pending.concat(node.children)
        when .op_assign?
          pending << node.children.last
        end
        case node.call_form
        when CallForm::ImplicitArguments
          pending.concat(node.children)
        when CallForm::ReceiverCommandArguments
          if roles = node.receiver_argument_children
            pending.concat(roles.last)
          end
        end
      end

      exposed = Set(NodeRef).new
      # These forms leave their children exposed to the surrounding expression.
      # Groups and independently delimited expressions end that exposure.
      while ref = pending.pop?
        node = tree.resolve(ref)
        case node.kind
        when .and?, .or?
          exposed << ref
          pending.concat(node.children)
        when .named_argument?, .call_argument_splat?, .out_argument?, .block_argument?, .assign?, .multi_assign?
          pending.concat(node.children)
        end
      end
      exposed
    end
  end
end
