module AdamasV2
  private class SyntaxSourceLayout
    @prefix_not_source_index : PrefixNotSourceIndex?
    @range_lexical_facts : RevisionLexicalFacts?
    @macro_marker_source_index : MacroMarkerSourceIndex?
    @named_call_arguments_source_index : NamedCallArgumentsSourceIndex?
    @logical_word_starts : Set(Int64)? = nil

    def initialize(
      @revision : SourceRevision,
      @macro_nodes : Array(SyntaxNode)? = nil,
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @prefix_not_source_index = nil
      @range_lexical_facts = nil
      @macro_marker_source_index = nil
      @named_call_arguments_source_index = nil
    end

    def named_call_arguments_source_index : NamedCallArgumentsSourceIndex
      @named_call_arguments_source_index ||= NamedCallArgumentsSourceIndex.new(@revision, @macro_nodes, self)
    end

    def experimental_adamas? : Bool
      @language_profile.experimental_adamas?
    end

    # Only parser-selected match expressions own an end or introduce a
    # prefix operand. A local, method or member named match does neither.
    def self.match_opener_starts(nodes : Array(SyntaxNode)?, experimental_adamas : Bool) : Set(Int64)
      starts = Set(Int64).new
      if experimental_adamas && nodes
        nodes.each do |node|
          starts << node.span.start_byte if node.kind.case? && node.value == "match"
        end
      end
      starts
    end

    def adamas_type_syntax_marker_starts : Set(Int64)?
      if @language_profile.experimental_adamas? && (nodes = @macro_nodes)
        AdamasGenericHeader.type_syntax_marker_starts(self, nodes)
      end
    end

    def annotation_node_matches?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      named_call_arguments_source_index.annotation_node_matches?(node, children)
    end

    def annotation_definition_node_matches?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      named_call_arguments_source_index.annotation_definition_node_matches?(node, children)
    end

    # The returned fact is revision-wide and scanner-authenticated. Incomplete
    # scans authorize no marker lookup, even for an earlier valid-looking pair.
    def valid_macro_marker_token?(start_byte : Int64, end_byte : Int64, expected_kind : LexTokenKind) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.complete? && index.token_at(start_byte, end_byte) == expected_kind
    end

    def valid_macro_signature_star_token?(
      start_byte : Int64,
      end_byte : Int64,
      name_start_byte : Int64,
      name_end_byte : Int64,
    ) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.signature_star_token_at?(start_byte, end_byte, name_start_byte, name_end_byte)
    end

    def valid_macro_marker_pair?(
      open_start : Int64,
      open_end : Int64,
      close_start : Int64,
      close_end : Int64,
      open_kind : LexTokenKind,
      close_kind : LexTokenKind,
    ) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.matching_macro_pair?(open_start, open_end, close_start, close_end, open_kind, close_kind)
    end

    def contains_macro_marker?(start_byte : Int64, end_byte : Int64) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.contains_marker?(start_byte, end_byte)
    end

    def macro_marker_scan_complete? : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.complete?
    end

    # Authenticates a MacroVar against the complete macro-template replay,
    # including its exact name event and (when indexed) scanner-popped brace
    # pair and top-level index separators.
    def valid_macro_variable_source?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.valid_macro_variable_source?(node, children)
    end

    # A raw template-text node cannot borrow bytes from an authenticated
    # MacroVar, including the contents of its indexed expression frame.
    def contains_macro_variable?(start_byte : Int64, end_byte : Int64) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.contains_macro_variable?(start_byte, end_byte)
    end

    # Authenticates each MacroTemplateFor binder and the complete ordered
    # header against the same finished macro-template scanner replay.
    def valid_macro_template_for_variable_source?(node : SyntaxNode) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.valid_macro_template_for_variable_source?(node)
    end

    def valid_macro_template_for_source?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      return false unless children.size >= 3
      nodes = @macro_nodes || return false
      iterable = children[children.size - 2]
      body = children[children.size - 1]
      consumed_end = expression_consumed_end(iterable, nodes)
      return false unless index.valid_macro_template_for_source?(node, children, consumed_end)

      ending = node.end_span || return false
      index.matching_macro_pair?(
        body.span.end_byte,
        body.span.end_byte + 2,
        ending.start_byte,
        ending.end_byte,
        LexTokenKind::MacroControlOpen,
        LexTokenKind::MacroControlClose,
      )
    end

    def valid_macro_template_begin_source?(node : SyntaxNode, body : SyntaxNode) : Bool
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.valid_macro_template_begin_source?(node, body)
    end

    def valid_macro_template_conditional_source?(
      node : SyntaxNode,
      condition : SyntaxNode,
      body : SyntaxNode,
      alternate : SyntaxNode?,
    ) : Bool
      nodes = @macro_nodes || return false
      consumed_end = expression_consumed_end(condition, nodes)
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, nodes)
      index.valid_macro_template_conditional_source?(node, condition, body, alternate, consumed_end)
    end

    def valid_macro_template_else_source?(node : SyntaxNode, child : SyntaxNode) : Bool
      nodes = @macro_nodes || return false
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, nodes)
      index.valid_macro_template_else_source?(node, child, nodes)
    end

    def enclosing_macro_marker_interval(start_byte : Int64, end_byte : Int64) : MacroMarkerSourceInterval?
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      index.enclosing_macro_interval(start_byte, end_byte)
    end

    # Authenticates the byte at +bang_start+ as an authored prefix token.
    # This is only a source-origin check; parser cursors establish syntax and
    # precedence. The byte index is created on first demand and reused for all
    # Not nodes validated against this layout instance.
    def valid_prefix_not_token?(bang_start : Int64) : Bool
      index = @prefix_not_source_index ||= PrefixNotSourceIndex.new(
        @revision,
        @macro_nodes,
        logical_word_starts,
        experimental_adamas: @language_profile.experimental_adamas?
      )
      index.prefix_token_at?(bang_start)
    end

    # Authenticates a range delimiter as one code token in a completely
    # framed source revision. Literal text and comments are opaque in these
    # facts, and nested interpolation scopes are admitted only after their
    # enclosing literal has been authenticated.
    def range_operator_token_at?(start_byte : Int64, end_byte : Int64, expected_kind : LexTokenKind) : Bool
      expected_text = case expected_kind
                      when .inclusive_range_delimiter?
                        ".."
                      when .exclusive_range_delimiter?
                        "..."
                      else
                        return false
                      end
      return false unless end_byte > start_byte && end_byte - start_byte == expected_text.bytesize.to_i64

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      token = facts.code_token_at(start_byte, end_byte)
      token.try(&.text) == expected_text
    end

    # Authenticates one exact operator token in executable source. This keeps
    # operator source-shape checks on the shared lexical facts path, so text in
    # comments/strings and prefixes of longer operators cannot mint authority.
    def operator_token_at?(start_byte : Int64, end_byte : Int64, expected_text : String) : Bool
      return false unless end_byte > start_byte && end_byte - start_byte == expected_text.bytesize.to_i64

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.code_token_at(start_byte, end_byte).try(&.text) == expected_text
    end

    # Authenticates a complete identifier token in executable source. This is
    # used by syntax forms whose AST name is not itself the token spelling.
    def identifier_token_at?(start_byte : Int64, end_byte : Int64, expected_text : String) : Bool
      return false unless end_byte > start_byte && end_byte - start_byte == expected_text.bytesize.to_i64

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.code_token_at(start_byte, end_byte).try { |token| token.identifier && token.text == expected_text } == true
    end

    # The contextual prefix and def must both be real tokens in root code.
    # Keep the ordinary def layout checks relative to the second token.
    def async_def_keyword_start(start : Int64, limit : Int64) : Int64?
      return unless experimental_adamas? && span_matches_at?(start, "async")
      after = start + "async".bytesize
      keyword = skip_horizontal_only(after, limit)
      return unless keyword && keyword > after && keyword + 3 <= limit
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      keyword if facts.root_code_token_at?(start, after, "async") &&
                 facts.root_code_token_at?(keyword, keyword + 3, "def")
    end

    # The contextual export prefix and def must both be actual root-code
    # tokens. The returned offset points at def so the shared callable layout
    # checks can continue relative to that keyword.
    def export_def_keyword_start(start : Int64, limit : Int64) : Int64?
      export_declaration_keyword_start(start, limit, "def") || export_async_def_keyword_start(start, limit)
    end

    # Authenticates the complete root-only `export async def` prefix and
    # returns the shared definition keyword offset.
    def export_async_def_keyword_start(start : Int64, limit : Int64) : Int64?
      return unless experimental_adamas? && span_matches_at?(start, "export")
      after_export = start + "export".bytesize
      async_start = skip_horizontal_only(after_export, limit)
      return unless async_start && async_start > after_export && async_start + "async".bytesize <= limit
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      async_def_keyword_start(async_start, limit) if facts.root_code_token_at?(start, after_export, "export")
    end

    # Exported declarations own the contextual prefix and their exact keyword
    # as one source span. The accepted declaration set is deliberately small.
    def export_declaration_keyword_start(start : Int64, limit : Int64, keyword_text : String) : Int64?
      return unless keyword_text.in?("def", "struct", "enum", "alias")
      return unless experimental_adamas? && span_matches_at?(start, "export")
      after = start + "export".bytesize
      keyword_start = skip_horizontal_only(after, limit)
      return unless keyword_start && keyword_start > after && keyword_start + keyword_text.bytesize <= limit
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      keyword_start if facts.root_code_token_at?(start, after, "export") &&
                       facts.root_code_token_at?(keyword_start, keyword_start + keyword_text.bytesize, keyword_text)
    end

    # A reconstructed declaration must own the authenticated export
    # prefix even if its span was moved forward to the opening keyword.
    def detached_export_prefix?(opener : Int64) : Bool
      return false unless experimental_adamas?
      previous = opener
      while previous > 0 && @revision.byte_at(previous - 1).in?(0x20_u8, 0x09_u8)
        previous -= 1
      end
      return false unless previous < opener && previous >= "export".bytesize

      if span_matches_at?(opener, "async")
        return !export_async_def_keyword_start(previous - "export".bytesize, @revision.byte_size).nil?
      end
      {"def", "struct", "enum", "alias"}.any? do |keyword|
        span_matches_at?(opener, keyword) &&
          export_declaration_keyword_start(previous - "export".bytesize, opener + keyword.bytesize, keyword) == opener
      end
    end

    # A reconstructed tree cannot drop a real prefix by moving its start
    # forward to def, even when there is no exported fun in the same file.
    def detached_async_prefix?(opener : Int64) : Bool
      return false unless experimental_adamas? && span_matches_at?(opener, "def")
      previous = opener
      while previous > 0 && @revision.byte_at(previous - 1).in?(0x20_u8, 0x09_u8)
        previous -= 1
      end
      previous < opener && async_def_keyword_start(previous - "async".bytesize, opener + 3) == opener
    end

    # A receiver-free prefix keyword cannot reuse a method selector token.
    # Check its predecessor in the same executable lexical scope.
    def receiver_free_identifier_token_at?(start_byte : Int64, end_byte : Int64, expected_text : String) : Bool
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      token = facts.code_token_at(start_byte, end_byte)
      return false unless token && token.identifier && token.text == expected_text

      previous = facts.previous_code_token_at(start_byte, end_byte)
      previous.nil? || !previous.text.in?(".", "&.", "::")
    end

    def logical_word_start(word : String, left_end : Int64, right_start : Int64) : Int64?
      return nil unless @language_profile.experimental_adamas?
      start_byte = skip_horizontal_only(left_end, right_start)
      return nil unless start_byte && start_byte > left_end

      finish = start_byte + word.bytesize
      if finish < right_start && span_matches_at?(start_byte, word) &&
         LogicalWordGrammar.separated?(@revision, start_byte, finish) &&
         skip_complete_syntax_trivia(finish, right_start) == right_start &&
         identifier_token_at?(start_byte, finish, word)
        start_byte
      end
    end

    def logical_word_starts : Set(Int64)?
      if @language_profile.experimental_adamas? && (nodes = @macro_nodes)
        @logical_word_starts ||= LogicalWordGrammar.source_starts(self, nodes)
      end
    end

    # Authenticates one exact special-variable token in executable source.
    # The shared inventory keeps quoted/comment text opaque and records these
    # two sigils as one token, so an interior byte span cannot borrow authority.
    def special_variable_token_at?(span : SourceSpan, spelling : String) : Bool
      return false unless spelling.in?("$~", "$?") && span.end_byte > span.start_byte &&
                          span.end_byte - span.start_byte == spelling.bytesize.to_i64 && span_matches?(span, spelling)

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.code_token_at(span.start_byte, span.end_byte).try(&.text) == spelling
    end

    def valid_discard_target_token?(span : SourceSpan) : Bool
      return false unless span_matches?(span, "_")

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      token = facts.code_token_at(span.start_byte, span.end_byte)
      token.try { |value| value.identifier && value.text == "_" } == true
    end

    # The parser's TypeSyntax scanner separates `_?` into a wildcard atom and
    # the shared nilable suffix. The revision-wide lexical inventory keeps the
    # whole source spelling as one identifier token, so authenticate that
    # exact token here and let the type-owner chain prove the NilableType role.
    def valid_wildcard_type_atom_token?(span : SourceSpan) : Bool
      return false unless span.end_byte == span.start_byte + 1 && span_matches?(span, "_")

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      token = facts.code_token_at(span.start_byte, span.end_byte)
      return true if token && token.identifier && token.text == "_"

      return false if span.end_byte >= @revision.byte_size
      suffix_token = facts.code_token_at(span.start_byte, span.end_byte + 1)
      suffix_token.try { |value| value.identifier && value.text == "_?" } == true
    end

    def valid_nilable_wildcard_type_layout?(child_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless valid_nilable_type_layout?(child_span, node_span)
      return false unless child_span.end_byte == child_span.start_byte + 1 && node_span.end_byte == child_span.end_byte + 1

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      token = facts.code_token_at(node_span.start_byte, node_span.end_byte)
      token.try { |value| value.identifier && value.text == "_?" } == true
    end

    def valid_instance_variable_spelling?(name : String) : Bool
      return false unless name.starts_with?('@') && name.bytesize > 1
      valid_identifier_spelling?(name.byte_slice(1, name.bytesize - 1), allow_suffix: false)
    end

    def valid_class_variable_spelling?(name : String) : Bool
      return false unless name.starts_with?("@@") && name.bytesize > 2

      characters = name.byte_slice(2, name.bytesize - 2).chars
      return false if characters.empty? || !valid_identifier_start?(characters.first.ord)

      characters[1...characters.size].all? { |character| valid_identifier_part?(character.ord) }
    end

    def valid_identifier_spelling?(name : String, allow_suffix : Bool = true) : Bool
      chars = name.chars
      return false if chars.empty?
      suffix = allow_suffix && chars.last.in?('?', '!')
      content = suffix ? chars[0...-1] : chars
      return false if content.empty?
      first = content.first
      return false unless first.lowercase? || first == '_' || first.ord > 0x9f
      content[1..].all? { |char| valid_identifier_part?(char.ord) }
    end

    def valid_identifier_start?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) || codepoint == 0x5f || codepoint > 0x9f
    end

    def valid_identifier_part?(codepoint : Int32) : Bool
      valid_identifier_start?(codepoint) || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    def skip_horizontal_only(start : Int64, finish : Int64) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    # A direct transfer atom may consume an adjacent parenthesized payload
    # while keeping its SyntaxNode span on the historical keyword/value
    # boundary. Recover that consumed delimiter only from the exact token and
    # child geometry; callers can then authenticate the following separator
    # without treating arbitrary closing parentheses as trivia.
    def transfer_consumed_end(node : SyntaxNode, children : Array(SyntaxNode), nodes : Array(SyntaxNode)) : Int64?
      transfer_consumed_end(node, children) do |ref|
        candidate = nodes[ref.index.to_i32]?
        candidate if candidate && candidate.ref == ref
      end
    end

    def transfer_consumed_end(node : SyntaxNode, children : Array(SyntaxNode), &node_for : NodeRef -> SyntaxNode?) : Int64?
      return nil unless node.kind.control_transfer?
      return nil unless children.size <= 1

      keyword = node.kind.control_transfer_keyword.not_nil!
      keyword_end = node.span.start_byte + keyword.bytesize.to_i64
      return nil unless keyword_matches_at?(node.span.start_byte, keyword)

      adjacent_parentheses = keyword_end < @revision.byte_size && @revision.byte_at(keyword_end) == '('.ord.to_u8
      unless adjacent_parentheses
        return keyword_end if children.empty? && node.span.end_byte == keyword_end
        return nil if children.empty?

        child = children.first
        return nil unless child.span.start_byte > keyword_end && node.span.end_byte == child.span.end_byte
        return nil unless line_terminator_free?(keyword_end, child.span.start_byte) &&
                          skip_horizontal_only(keyword_end, child.span.start_byte) == child.span.start_byte
        child_end = expression_consumed_end(child, &node_for)
        return nil unless child_end
        return child_end > node.span.end_byte ? child_end : node.span.end_byte
      end

      expected_end = if child = children.first?
                       return nil unless child.span.start_byte > keyword_end &&
                                         node.span.end_byte == child.span.end_byte &&
                                         skip_complete_syntax_trivia(keyword_end + 1, child.span.start_byte) == child.span.start_byte
                       child_end = expression_consumed_end(child, &node_for)
                       return nil unless child_end
                       child_end
                     else
                       return nil unless node.span.end_byte == keyword_end
                       keyword_end + 1
                     end

      close = skip_complete_syntax_trivia(expected_end, @revision.byte_size)
      return nil unless close && close >= expected_end && close < @revision.byte_size &&
                        @revision.byte_at(close) == ')'.ord.to_u8
      close + 1
    end

    # The parser's direct transfer payload form intentionally excludes an
    # adjacent call-style closing parenthesis from the transfer node span.
    # Propagate that consumed extent through source-owned parent nodes whose
    # raw span ends at a child's raw span. Parents with their own delimiters
    # end beyond their final child and therefore retain their own endpoint.
    def expression_consumed_end(node : SyntaxNode, nodes : Array(SyntaxNode)) : Int64?
      expression_consumed_end(node) do |ref|
        candidate = nodes[ref.index.to_i32]?
        candidate if candidate && candidate.ref == ref
      end
    end

    def expression_consumed_end(node : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Int64?
      if node.kind.control_transfer?
        children = resolved_children(node, &node_for)
        return transfer_consumed_end(node, children, &node_for)
      end

      consumed_end = node.span.end_byte
      tail_child_seen = false
      node.children.each do |child_ref|
        child = node_for.call(child_ref)
        return nil unless child && child.ref == child_ref
        next if child.kind.nop? && child.span.start_byte == child.span.end_byte
        next unless child.span.end_byte == node.span.end_byte
        return nil if tail_child_seen

        tail_child_seen = true
        child_end = expression_consumed_end(child, &node_for)
        return nil unless child_end
        consumed_end = child_end if child_end > consumed_end
      end
      consumed_end
    end

    # Pin's signed-number branch represents the leading +/- as the name span
    # of an operator Call while the following numeric token becomes its
    # unsigned NumberLiteral operand. It is the sole binary form that may use
    # a direct control transfer as its left edge. Keep this exception
    # source-bound and separate from ordinary operator layout validation.
    def valid_signed_transfer_binary_call?(node : SyntaxNode, children : Array(SyntaxNode), nodes : Array(SyntaxNode)) : Bool
      name = node.name
      return false unless node.kind.call? && children.size == 2 &&
                          node.call_form == CallForm::Operator && name && name.in?("+", "-")

      left, right = children
      return false unless left.kind.control_transfer? && node.span.start_byte == left.span.start_byte
      name_span = node.name_span
      return false unless name_span && name_span.end_byte - name_span.start_byte == 1 &&
                          span_matches?(name_span, name)

      consumed_left_end = expression_consumed_end(left, nodes)
      return false unless consumed_left_end && consumed_left_end <= name_span.start_byte &&
                          line_terminator_free?(consumed_left_end, name_span.start_byte) &&
                          skip_syntax_trivia(consumed_left_end, name_span.start_byte) == name_span.start_byte

      # Without adjacent call-style parentheses, the transfer parser owns a
      # following signed literal as the transfer's payload. Only a
      # keyword-adjacent signed literal may be split into an operator Call
      # with a payload-free transfer on its left.
      keyword = left.kind.control_transfer_keyword.not_nil!
      keyword_end = left.span.start_byte + keyword.bytesize.to_i64
      adjacent_parentheses = keyword_end < @revision.byte_size &&
                             @revision.byte_at(keyword_end) == '('.ord.to_u8
      return false unless adjacent_parentheses ||
                          (left.children.empty? && consumed_left_end == keyword_end && name_span.start_byte == keyword_end)

      numeric_head = signed_transfer_numeric_head(right, nodes)
      return false unless numeric_head
      float_payload = numeric_head.float_literal
      integer_payload = numeric_head.integer_literal
      spelling = float_payload.try(&.raw_spelling) || integer_payload.try(&.raw_spelling)
      return false unless spelling

      return false unless numeric_head.span.start_byte == name_span.end_byte &&
                          span_matches_at?(numeric_head.span.start_byte, spelling)
      lexical_facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      sign_token = lexical_facts.code_token_at(name_span.start_byte, name_span.end_byte)
      return false unless sign_token && sign_token.text == name
      if float_payload
        decoded = DecimalFloatLiteral.inspect(spelling)
        return false unless decoded.status.valid? && decoded.finish_byte == spelling.bytesize &&
                            decoded.kind == float_payload.kind && decoded.normalized_value == numeric_head.value &&
                            numeric_head.span.end_byte == numeric_head.span.start_byte + spelling.bytesize.to_i64
        return false if numeric_head.span.end_byte < @revision.byte_size &&
                        identifier_boundary_byte?(@revision.byte_at(numeric_head.span.end_byte))
      else
        return false unless integer_payload
        numeric_token = lexical_facts.code_token_at(numeric_head.span.start_byte, numeric_head.span.end_byte)
        return false unless numeric_token && numeric_token.text == "<literal>"
      end

      right_end = expression_consumed_end(right, nodes)
      !!right_end && node.span.end_byte == right.span.end_byte
    end

    private def resolved_children(node : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Array(SyntaxNode)
      children = [] of SyntaxNode
      node.children.each do |ref|
        child = node_for.call(ref)
        return [] of SyntaxNode unless child && child.ref == ref
        children << child
      end
      children
    end

    private def signed_transfer_numeric_head(node : SyntaxNode, nodes : Array(SyntaxNode)) : SyntaxNode?
      return node if node.kind.number_literal?
      return nil unless signed_transfer_numeric_carrier?(node)

      first_ref = node.children.first?
      return nil unless first_ref
      first = nodes[first_ref.index.to_i32]?
      return nil unless first && first.ref == first_ref && node.span.start_byte == first.span.start_byte
      numeric_head = signed_transfer_numeric_head(first, nodes)
      numeric_head if numeric_head && numeric_head.span.start_byte == first.span.start_byte
    end

    private def signed_transfer_numeric_carrier?(node : SyntaxNode) : Bool
      if node.kind.call?
        form = node.call_form
        return false unless form

        if form.operator?
          return node.name.in?("*", "/", "//", "%") && node.children.size == 2
        end

        return node.children.size == 1 if form.receiver?
        return node.children.size >= 1 if form.receiver_parenthesized?
        return node.children.size >= 1 if form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments?
        return node.children.size >= 1 if form.index_read? || form.index_read_safe?
        return false
      end

      case node.kind
      when .nil_predicate?, .read_instance_var?
        node.children.size == 1
      when .cast?, .nilable_cast?
        node.children.size == 2
      else
        false
      end
    end

    def valid_horizontal_operator_gap?(left_end : Int64, right_start : Int64, operator : Char) : Bool
      return false if left_end < 0 || left_end >= right_start || right_start > @revision.byte_size
      cursor = skip_horizontal_only(left_end, right_start)
      return false unless cursor && cursor < right_start && @revision.byte_at(cursor) == operator.ord.to_u8
      after_operator = skip_horizontal_only(cursor + 1, right_start)
      after_operator == right_start
    end

    def valid_typed_local_post_colon_space?(colon_start : Int64) : Bool
      return false if colon_start < 0 || colon_start + 1 >= @revision.byte_size
      return false unless @revision.byte_at(colon_start) == ':'.ord.to_u8

      ascii_whitespace?(@revision.byte_at(colon_start + 1))
    end

    def valid_typed_local_colon_gap?(left_end : Int64, right_start : Int64) : Bool
      return false if left_end < 0 || left_end >= right_start || right_start > @revision.byte_size

      colon = skip_horizontal_only(left_end, right_start)
      return false unless colon && colon < right_start && @revision.byte_at(colon) == ':'.ord.to_u8
      return false unless valid_typed_local_post_colon_space?(colon)

      skip_ascii_whitespace_only(colon + 1, right_start) == right_start
    end

    def valid_typed_local_initializer_gap?(type_end : Int64, initializer_start : Int64) : Bool
      return false if type_end < 0 || type_end >= initializer_start || initializer_start > @revision.byte_size

      equals = skip_horizontal_only(type_end, initializer_start)
      return false unless equals && equals < initializer_start && @revision.byte_at(equals) == '='.ord.to_u8
      return false if equals + 1 < @revision.byte_size && @revision.byte_at(equals + 1).in?('='.ord.to_u8, '>'.ord.to_u8)

      skip_ascii_whitespace_only(equals + 1, initializer_start) == initializer_start
    end

    def valid_typed_local_absent_initializer?(type_end : Int64) : Bool
      return false if type_end < 0 || type_end > @revision.byte_size

      candidate = skip_horizontal_only(type_end, @revision.byte_size)
      return false unless candidate
      return true if candidate == @revision.byte_size
      return true unless @revision.byte_at(candidate) == '='.ord.to_u8

      next_byte = candidate + 1
      return true if next_byte < @revision.byte_size && @revision.byte_at(next_byte).in?('='.ord.to_u8, '>'.ord.to_u8, '~'.ord.to_u8)

      false
    end

    private def ascii_whitespace?(byte : UInt8) : Bool
      byte == 0x20_u8 || byte.in?(0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8)
    end

    private def skip_ascii_whitespace_only(start : Int64, finish : Int64) : Int64?
      return nil if start > finish

      cursor = start
      while cursor < finish && ascii_whitespace?(@revision.byte_at(cursor))
        cursor += 1
      end
      cursor
    end

    # Shared source geometry for Path nodes. The parser can use this before it
    # publishes a Path into a larger construct, while tree validation uses the
    # same rule for every completed Path.
    def valid_constant_path_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false if children.empty?

      cursor = node.span.start_byte
      if node.path_is_absolute
        return false unless span_matches_at?(cursor, "::")
        cursor += 2
        first_start = skip_horizontal_only(cursor, children.first.span.start_byte)
        return false unless first_start == children.first.span.start_byte
        cursor = first_start
      else
        return false unless cursor == children.first.span.start_byte
      end

      children.each_with_index do |segment, index|
        name = segment.name
        return false unless name && valid_constant_segment_spelling?(name) && segment.span.start_byte == cursor
        cursor = segment.span.end_byte
        if index < children.size - 1
          return false unless span_matches_at?(cursor, "::")
          cursor += 2
          next_start = skip_horizontal_only(cursor, children[index + 1].span.start_byte)
          return false unless next_start == children[index + 1].span.start_byte
          cursor = next_start
        end
      end
      cursor == node.span.end_byte
    end

    # TypeAlias is intentionally narrower than Crystal Alias syntax: one
    # unqualified name Path, a shared type or direct ProcType value, and exact
    # source roles.
    def valid_type_alias_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless children.size == 2
      name, value = children
      alias_start = export_declaration_keyword_start(node.span.start_byte, name.span.start_byte, "alias") || node.span.start_byte
      return false unless node.span.start_byte < name.span.start_byte &&
                          name.span.end_byte < value.span.start_byte &&
                          node.span.end_byte == value.span.end_byte &&
                          keyword_matches_at?(alias_start, "alias")
      return false unless name.kind.path? && !name.path_is_absolute && name.children.size == 1
      return false unless value.kind.common_type_root? || value.kind.proc_type?

      keyword_end = alias_start + "alias".bytesize
      name_start = skip_horizontal_only(keyword_end, name.span.start_byte)
      return false unless name_start == name.span.start_byte && name.span.start_byte > keyword_end

      equals = skip_horizontal_only(name.span.end_byte, value.span.start_byte)
      return false unless equals && equals < value.span.start_byte && @revision.byte_at(equals) == '='.ord.to_u8
      return false if equals + 1 < @revision.byte_size && @revision.byte_at(equals + 1).in?('='.ord.to_u8, '>'.ord.to_u8)
      skip_horizontal_only(equals + 1, value.span.start_byte) == value.span.start_byte
    end

    # Lib TypeDef has a distinct source identity from Alias and variable type
    # declarations. Its name and shared recursive/Proc RHS occupy exact direct
    # slots, while Crystal permits complete syntax trivia at each header gap.
    def valid_lib_type_def_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      name_segments : Array(SyntaxNode),
    ) : Bool
      return false unless children.size == 2
      name, value = children
      return false unless node.span.start_byte < name.span.start_byte &&
                          name.span.end_byte <= value.span.start_byte &&
                          node.span.end_byte == value.span.end_byte &&
                          keyword_matches_at?(node.span.start_byte, "type")
      return false unless name.kind.path? && !name.path_is_absolute && name.children.size == 1 &&
                          valid_constant_path_layout?(name, name_segments)
      return false unless value.kind.common_type_root? || value.kind.proc_type?

      keyword_end = node.span.start_byte + "type".bytesize
      name_start = skip_complete_syntax_trivia(keyword_end, name.span.start_byte)
      return false unless name_start == name.span.start_byte && name.span.start_byte > keyword_end

      equals = skip_complete_syntax_trivia(name.span.end_byte, value.span.start_byte)
      return false unless equals && equals < value.span.start_byte && @revision.byte_at(equals) == '='.ord.to_u8
      return false if equals + 1 < @revision.byte_size && @revision.byte_at(equals + 1).in?('='.ord.to_u8, '>'.ord.to_u8)
      skip_complete_syntax_trivia(equals + 1, value.span.start_byte) == value.span.start_byte
    end

    def valid_horizontal_assignment_layout?(span : SourceSpan, target : SourceSpan, value : SourceSpan) : Bool
      return false unless span.start_byte == target.start_byte && span.end_byte == value.end_byte

      equals = skip_horizontal_only(target.end_byte, value.start_byte)
      return false unless equals && equals < value.start_byte && @revision.byte_at(equals) == '='.ord.to_u8

      skip_horizontal_only(equals + 1, value.start_byte) == value.start_byte
    end

    # Shared shape for Path-target assignments. Owner validation narrows this
    # to the historical horizontal-only nominal form or the measured Lib form.
    def valid_path_assignment_layout?(span : SourceSpan, target : SourceSpan, value : SourceSpan) : Bool
      return false unless span.start_byte == target.start_byte && span.end_byte == value.end_byte

      equals = skip_horizontal_only(target.end_byte, value.start_byte)
      return false unless equals && equals < value.start_byte && @revision.byte_at(equals) == '='.ord.to_u8

      skip_complete_syntax_trivia(equals + 1, value.start_byte) == value.start_byte
    end

    def valid_enum_member_layout?(
      node : SyntaxNode,
      name : String,
      name_span : SourceSpan,
      value : SyntaxNode,
    ) : Bool
      return false unless node.span.start_byte == name_span.start_byte &&
                          node.span.end_byte == value.span.end_byte &&
                          name_span.end_byte > name_span.start_byte &&
                          name_span.end_byte <= value.span.start_byte &&
                          identifier_token_at?(name_span.start_byte, name_span.end_byte, name)

      equals = skip_horizontal_only(name_span.end_byte, value.span.start_byte)
      return false unless equals && equals < value.span.start_byte &&
                          operator_token_at?(equals, equals + 1, "=")

      skip_complete_syntax_trivia(equals + 1, value.span.start_byte) == value.span.start_byte
    end

    private def valid_constant_segment_spelling?(spelling : String) : Bool
      chars = spelling.chars
      return false if chars.empty?
      first = chars.first
      return false unless first.uppercase? || first.titlecase?
      chars[1..].all? { |char| valid_identifier_part?(char.ord) }
    end

    def valid_receiver_instance_variable_layout?(receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return false unless receiver_span.end_byte < name_span.start_byte

      dot = skip_horizontal_only(receiver_span.end_byte, name_span.start_byte)
      return false unless dot && dot < name_span.start_byte && @revision.byte_at(dot) == '.'.ord.to_u8
      skip_horizontal_only(dot + 1, name_span.start_byte) == name_span.start_byte
    end

    def valid_nil_predicate_layout?(receiver_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte < node_span.end_byte

      dot = skip_complete_syntax_trivia(receiver_span.end_byte, node_span.end_byte)
      return false unless dot && dot < node_span.end_byte && @revision.byte_at(dot) == '.'.ord.to_u8

      keyword = skip_complete_syntax_trivia(dot + 1, node_span.end_byte)
      return false unless keyword && keyword + 4 <= node_span.end_byte && keyword_matches_at?(keyword, "nil?")

      suffix_end = keyword + 4
      if suffix_end == node_span.end_byte
        return false if horizontal_call_opener_after?(suffix_end)
        return true
      end
      return false unless suffix_end < node_span.end_byte && @revision.byte_at(suffix_end) == '('.ord.to_u8 &&
                          @revision.byte_at(node_span.end_byte - 1) == ')'.ord.to_u8

      close = skip_complete_syntax_trivia(suffix_end + 1, node_span.end_byte - 1)
      close == node_span.end_byte - 1
    end

    def valid_type_cast_layout?(receiver_span : SourceSpan, target_span : SourceSpan, node_span : SourceSpan, keyword_spelling : String) : Bool
      return false unless keyword_spelling.in?("as", "as?")
      return false unless node_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte < target_span.start_byte &&
                          target_span.end_byte < node_span.end_byte &&
                          @revision.byte_at(node_span.end_byte - 1) == ')'.ord.to_u8

      dot = skip_complete_syntax_trivia(receiver_span.end_byte, node_span.end_byte)
      return false unless dot && dot < node_span.end_byte && @revision.byte_at(dot) == '.'.ord.to_u8

      keyword = skip_complete_syntax_trivia(dot + 1, node_span.end_byte)
      return false unless keyword && keyword + keyword_spelling.bytesize.to_i64 < node_span.end_byte &&
                          keyword_matches_at?(keyword, keyword_spelling)

      opening = skip_horizontal_only(keyword + keyword_spelling.bytesize.to_i64, target_span.start_byte)
      return false unless opening && opening < target_span.start_byte && @revision.byte_at(opening) == '('.ord.to_u8

      closing = node_span.end_byte - 1
      target_start = skip_complete_syntax_trivia(opening + 1, target_span.start_byte)
      target_end = skip_complete_syntax_trivia(target_span.end_byte, closing)
      target_start == target_span.start_byte && target_end == closing
    end

    def valid_pointer_of_layout?(node : SyntaxNode, operand : SyntaxNode, nodes : Array(SyntaxNode)) : Bool
      return false unless node.kind.pointer_of? && node.span.start_byte >= 0 &&
                          node.span.end_byte > node.span.start_byte && node.span.end_byte <= @revision.byte_size &&
                          keyword_matches_at?(node.span.start_byte, "pointerof")
      # The language rejects the immediate keyword operand `self`; grouping
      # changes the operand shape and remains governed by the regular grammar.
      return false if operand.kind.var? && operand.name == "self"

      keyword_end = node.span.start_byte + "pointerof".bytesize.to_i64
      closing = node.span.end_byte - 1
      return false unless @revision.byte_at(closing) == ')'.ord.to_u8

      opening = skip_horizontal_only(keyword_end, closing)
      return false unless opening && opening < closing && @revision.byte_at(opening) == '('.ord.to_u8 &&
                          operand.span.start_byte >= opening + 1 && operand.span.end_byte <= closing &&
                          skip_complete_syntax_trivia(opening + 1, operand.span.start_byte) == operand.span.start_byte

      consumed_end = expression_consumed_end(operand, nodes)
      !!(consumed_end && consumed_end <= closing && skip_complete_syntax_trivia(consumed_end, closing) == closing)
    end

    def valid_index_read_layout?(
      receiver : SyntaxNode,
      argument_nodes : Array(SyntaxNode),
      name_span : SourceSpan?,
      node_span : SourceSpan,
      safe : Bool,
      nodes : Array(SyntaxNode),
    ) : Bool
      return false unless name_span

      name_span.validate_for!(@revision)
      receiver_span = receiver.span
      marker_receiver = receiver.kind.implicit_block_receiver?
      receiver_layout = if marker_receiver
                          receiver_span.start_byte == node_span.start_byte &&
                            receiver_span.end_byte == receiver_span.start_byte &&
                            valid_shorthand_index_dot_corridor?(receiver_span, name_span.start_byte)
                        else
                          receiver_span.start_byte == node_span.start_byte &&
                            receiver_span.end_byte == name_span.start_byte
                        end
      return false unless name_span.start_byte == name_span.end_byte && receiver_layout &&
                          span_matches_at?(name_span.start_byte, "[") &&
                          node_span.end_byte <= @revision.byte_size

      closing = node_span.end_byte - (safe ? 2 : 1)
      return false unless closing >= name_span.start_byte + 1 &&
                          node_span.end_byte > closing &&
                          @revision.byte_at(closing) == ']'.ord.to_u8

      cursor = name_span.end_byte + 1
      argument_ends = [] of Int64
      argument_nodes.each_with_index do |argument, index|
        argument_ref = argument.ref
        resolved = nodes[argument_ref.index.to_i32]?
        return false unless resolved && resolved.ref == argument_ref && resolved.span == argument.span
        argument_span = argument.span
        argument_end = expression_consumed_end(argument, nodes)
        return false unless argument_end && argument_span.end_byte <= argument_end && argument_end <= closing
        argument_ends << argument_end
      end
      if argument_nodes.empty?
        # Fused `[]?` is a distinct operator token, not empty `[]` plus `?`.
        return false if safe && cursor == closing && !marker_receiver
        return false unless skip_complete_syntax_trivia(cursor, closing) == closing
      else
        argument_nodes.each_with_index do |argument, index|
          argument_span = argument.span
          argument_span.validate_for!(@revision)
          return false unless argument_span.start_byte < argument_span.end_byte &&
                              argument_span.start_byte >= cursor &&
                              argument_span.end_byte <= closing

          if index == 0
            return false unless skip_complete_syntax_trivia(cursor, argument_span.start_byte) == argument_span.start_byte
          else
            comma_start = skip_horizontal_only(cursor, argument_span.start_byte)
            return false unless comma_start && comma_start < argument_span.start_byte &&
                                @revision.byte_at(comma_start) == ','.ord.to_u8 &&
                                skip_complete_syntax_trivia(comma_start + 1, argument_span.start_byte) == argument_span.start_byte
          end
          cursor = argument_ends[index]
        end

        trailing_marker = skip_horizontal_only(cursor, closing)
        return false unless trailing_marker
        trailing_marker_byte = trailing_marker.not_nil!
        unless trailing_marker_byte == closing
          if @revision.byte_at(trailing_marker_byte) == ','.ord.to_u8
            return false unless skip_complete_syntax_trivia(trailing_marker_byte + 1, closing) == closing
          else
            return false unless skip_complete_syntax_trivia(cursor, closing) == closing
          end
        end
      end

      if safe
        @revision.byte_at(closing + 1) == '?'.ord.to_u8 && node_span.end_byte == closing + 2
      else
        node_span.end_byte == closing + 1 &&
          (closing + 1 >= @revision.byte_size || @revision.byte_at(closing + 1) != '?'.ord.to_u8)
      end
    end

    def valid_shorthand_index_dot_corridor?(receiver_span : SourceSpan, opening_start : Int64) : Bool
      receiver_span.validate_for!(@revision)
      point = receiver_span.start_byte
      receiver_span.end_byte == point &&
        point < @revision.byte_size &&
        opening_start < @revision.byte_size &&
        @revision.byte_at(point) == '.'.ord.to_u8 &&
        @revision.byte_at(opening_start) == '['.ord.to_u8 &&
        skip_horizontal_only(point + 1, opening_start) == opening_start
    end

    # The range node owns two parse_or endpoint slots and one contiguous
    # delimiter token. Pin admits horizontal whitespace around that token;
    # comments and line separators terminate the endpoint expression instead.
    def valid_range_literal_layout?(
      node : SyntaxNode,
      lower : SyntaxNode,
      upper : SyntaxNode,
      operator : String,
      nodes : Array(SyntaxNode)? = nil,
    ) : Bool
      return false unless operator.in?("..", "...")

      lower_missing = lower.kind.nop?
      upper_missing = upper.kind.nop?
      return false unless (lower_missing || lower.span.start_byte < lower.span.end_byte) &&
                          (upper_missing || upper.span.start_byte < upper.span.end_byte)

      expected_kind = operator == ".." ? LexTokenKind::InclusiveRangeDelimiter : LexTokenKind::ExclusiveRangeDelimiter

      lower_end = if lower_missing
                    lower.span.end_byte
                  elsif source_nodes = nodes
                    expression_consumed_end(lower, source_nodes)
                  else
                    lower.span.end_byte
                  end
      return false unless lower_end

      operator_start = if lower_missing
                         lower.span.start_byte
                       elsif upper_missing
                         upper.span.start_byte - operator.bytesize.to_i64
                       else
                         skip_horizontal_only(lower_end, upper.span.start_byte)
                       end
      return false unless operator_start && operator_start >= 0
      operator_start_value = operator_start.not_nil!
      operator_end = operator_start_value + operator.bytesize.to_i64

      lower_gap_valid = if lower_missing
                          lower.span.start_byte == operator_start_value && lower.span.end_byte == operator_start_value
                        else
                          skip_horizontal_only(lower_end, operator_start_value) == operator_start_value
                        end
      upper_gap_valid = if upper_missing
                          upper.span.start_byte == operator_end && upper.span.end_byte == operator_end
                        else
                          skip_horizontal_only(operator_end, upper.span.start_byte) == upper.span.start_byte
                        end

      return false unless node.span.start_byte == lower.span.start_byte && node.span.end_byte == upper.span.end_byte &&
                          lower_gap_valid && upper_gap_valid &&
                          range_operator_token_at?(operator_start_value, operator_end, expected_kind)

      true
    end

    def valid_index_write_layout?(
      receiver_span : SourceSpan,
      index_span : SourceSpan,
      name_span : SourceSpan?,
      node_span : SourceSpan,
      value_span : SourceSpan,
      index_node : SyntaxNode? = nil,
      nodes : Array(SyntaxNode)? = nil,
    ) : Bool
      return false unless name_span

      name_span.validate_for!(@revision)
      return false unless name_span.start_byte == name_span.end_byte &&
                          node_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte == name_span.start_byte &&
                          span_matches_at?(name_span.start_byte, "[") &&
                          index_span.start_byte < index_span.end_byte &&
                          value_span.start_byte < value_span.end_byte &&
                          node_span.end_byte == value_span.end_byte

      index_end = if source_index = index_node
                    source_nodes = nodes
                    return false unless source_nodes
                    expression_consumed_end(source_index, source_nodes)
                  else
                    index_span.end_byte
                  end
      return false unless index_end && index_end >= index_span.end_byte
      close = skip_complete_syntax_trivia(index_end, node_span.end_byte)
      return false unless close && close < node_span.end_byte && @revision.byte_at(close) == ']'.ord.to_u8

      equals = skip_horizontal_only(close + 1, node_span.end_byte)
      return false unless equals && equals < value_span.start_byte && @revision.byte_at(equals) == '='.ord.to_u8
      return false if equals + 1 < @revision.byte_size && @revision.byte_at(equals + 1) == '='.ord.to_u8

      index_span.start_byte > name_span.start_byte &&
        skip_complete_syntax_trivia(name_span.end_byte + 1, index_span.start_byte) == index_span.start_byte &&
        skip_complete_syntax_trivia(index_end, close) == close &&
        skip_horizontal_only(close + 1, equals) == equals &&
        skip_complete_syntax_trivia(equals + 1, value_span.start_byte) == value_span.start_byte
    end

    private def horizontal_call_opener_after?(offset : Int64) : Bool
      cursor = offset
      while cursor < @revision.byte_size && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor < @revision.byte_size && @revision.byte_at(cursor) == '('.ord.to_u8
    end

    def valid_nilable_type_layout?(child_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == child_span.start_byte && node_span.end_byte > child_span.end_byte
      question = node_span.end_byte - 1
      return false unless @revision.byte_at(question) == '?'.ord.to_u8

      cursor = child_span.end_byte
      while cursor < question
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor == question
    end

    def valid_pointer_type_layout?(child_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == child_span.start_byte && node_span.end_byte > child_span.end_byte

      star = node_span.end_byte - 1
      gap = skip_horizontal_only(child_span.end_byte, star)
      return false unless gap == star

      single_star = operator_token_at?(star, node_span.end_byte, "*")
      double_star_starts = star + 2 <= @revision.byte_size && operator_token_at?(star, star + 2, "**")
      double_star_ends = star > 0 && operator_token_at?(star - 1, node_span.end_byte, "**")
      single_star || double_star_starts || double_star_ends
    end

    # StaticArrayType preserves the authored bracket suffix instead of
    # synthesizing a `StaticArray(...)` GenericType. Only horizontal trivia may
    # separate the element from `[`, while the bracket's interior owns complete
    # syntax trivia (including line breaks and comments).
    def valid_static_array_type_layout?(
      element_span : SourceSpan,
      size_span : SourceSpan,
      node_span : SourceSpan,
    ) : Bool
      return false unless node_span.start_byte == element_span.start_byte &&
                          element_span.start_byte < element_span.end_byte &&
                          element_span.end_byte <= size_span.start_byte &&
                          size_span.start_byte < size_span.end_byte &&
                          size_span.end_byte < node_span.end_byte

      close = node_span.end_byte - 1
      return false unless @revision.byte_at(close) == ']'.ord.to_u8

      opener = skip_horizontal_only(element_span.end_byte, close)
      return false unless opener && opener < close && @revision.byte_at(opener) == '['.ord.to_u8

      skip_complete_syntax_trivia(opener + 1, size_span.start_byte) == size_span.start_byte &&
        skip_complete_syntax_trivia(size_span.end_byte, close) == close
    end

    def valid_generic_type_layout?(base_span : SourceSpan, argument_spans : Array(SourceSpan), node_span : SourceSpan) : Bool
      return false if argument_spans.empty? || node_span.start_byte != base_span.start_byte ||
                      base_span.end_byte >= node_span.end_byte - 1 ||
                      @revision.byte_at(base_span.end_byte) != '('.ord.to_u8 ||
                      @revision.byte_at(node_span.end_byte - 1) != ')'.ord.to_u8

      closing = node_span.end_byte - 1
      cursor = base_span.end_byte + 1
      argument_spans.each_with_index do |argument, index|
        start = skip_complete_syntax_trivia(cursor, argument.start_byte)
        return false unless start == argument.start_byte && argument.start_byte < argument.end_byte &&
                            argument.end_byte <= closing

        cursor = argument.end_byte
        next if index == argument_spans.size - 1

        comma = skip_complete_syntax_trivia(cursor, closing)
        return false unless comma && comma < closing && @revision.byte_at(comma) == ','.ord.to_u8
        cursor = comma + 1
      end

      separator = skip_complete_syntax_trivia(cursor, closing)
      return true if separator == closing
      return false unless separator && separator < closing && @revision.byte_at(separator) == ','.ord.to_u8

      trailing_end = skip_complete_syntax_trivia(separator + 1, closing)
      trailing_end == closing
    end

    # A union is one flat ordered chain. Each arm is source-owned and exactly
    # one single-pipe token separates adjacent arms; `||` and reassociated
    # nested UnionType nodes are rejected by the caller's shape check.
    def valid_union_type_layout?(children : Array(SyntaxNode), node_span : SourceSpan) : Bool
      return false if children.size < 2 || node_span.start_byte != children.first.span.start_byte ||
                      node_span.end_byte != children.last.span.end_byte

      children.each_with_index do |child, index|
        return false if child.span.start_byte >= child.span.end_byte
        next if index == children.size - 1

        following = children[index + 1]
        return false if child.span.end_byte > following.span.start_byte
        pipe = skip_complete_syntax_trivia(child.span.end_byte, following.span.start_byte)
        return false unless pipe && pipe < following.span.start_byte && @revision.byte_at(pipe) == '|'.ord.to_u8
        return false if pipe + 1 < following.span.start_byte && @revision.byte_at(pipe + 1) == '|'.ord.to_u8
        return false unless skip_complete_syntax_trivia(pipe + 1, following.span.start_byte) == following.span.start_byte
      end

      true
    end

    # Common type unions permit line breaks after the separator, but not
    # before it. Check each side of the source-owned pipe independently so
    # multiline syntax contained within an arm remains independent.
    def valid_common_type_union_separator_gaps?(children : Array(SyntaxNode)) : Bool
      return false if children.size < 2

      children.each_with_index do |child, index|
        next if index == children.size - 1

        following = children[index + 1]
        pipe = skip_complete_syntax_trivia(child.span.end_byte, following.span.start_byte)
        return false unless pipe && pipe < following.span.start_byte && @revision.byte_at(pipe) == '|'.ord.to_u8
        return false if pipe + 1 < following.span.start_byte && @revision.byte_at(pipe + 1) == '|'.ord.to_u8
        return false unless line_terminator_free?(child.span.end_byte, pipe)
        return false unless skip_complete_syntax_trivia(pipe + 1, following.span.start_byte) == following.span.start_byte
      end

      true
    end

    # Preserve every source group, including singleton groups around an
    # already-parenthesized Union. The child span excludes both delimiters.
    def valid_grouped_type_layout?(child_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte < child_span.start_byte && child_span.start_byte < child_span.end_byte &&
                          child_span.end_byte < node_span.end_byte &&
                          @revision.byte_at(node_span.start_byte) == '('.ord.to_u8 &&
                          @revision.byte_at(node_span.end_byte - 1) == ')'.ord.to_u8

      skip_complete_syntax_trivia(node_span.start_byte + 1, child_span.start_byte) == child_span.start_byte &&
        skip_complete_syntax_trivia(child_span.end_byte, node_span.end_byte - 1) == node_span.end_byte - 1
    end

    def valid_tuple_type_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      node_span = node.span
      return false if children.empty? || node_span.end_byte - node_span.start_byte < 2 ||
                      @revision.byte_at(node_span.start_byte) != '{'.ord.to_u8 ||
                      @revision.byte_at(node_span.end_byte - 1) != '}'.ord.to_u8

      closing = node_span.end_byte - 1
      cursor = node_span.start_byte + 1
      children.each_with_index do |child, index|
        return false unless child.span.start_byte < child.span.end_byte && child.span.end_byte <= closing &&
                            skip_complete_syntax_trivia(cursor, child.span.start_byte) == child.span.start_byte

        cursor = child.span.end_byte
        next if index == children.size - 1

        following = children[index + 1]
        comma = skip_horizontal_only(cursor, following.span.start_byte)
        return false unless comma && comma < following.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8 &&
                            skip_complete_syntax_trivia(comma + 1, following.span.start_byte) == following.span.start_byte
        cursor = following.span.start_byte
      end

      separator = skip_horizontal_only(cursor, closing)
      return horizontal_gap_only?(cursor, closing) if separator == closing
      return false unless separator && separator < closing && @revision.byte_at(separator) == ','.ord.to_u8

      skip_complete_syntax_trivia(separator + 1, closing) == closing
    end

    def valid_custom_collection_literal_layout?(
      node : SyntaxNode,
      head : SyntaxNode,
      body : SyntaxNode,
    ) : Bool
      node.span.start_byte == head.span.start_byte && node.span.end_byte == body.span.end_byte &&
        head.span.end_byte <= body.span.start_byte &&
        skip_horizontal_only(head.span.end_byte, body.span.start_byte) == body.span.start_byte
    end

    def valid_parameter_default_layout?(wrapper_span : SourceSpan, expression_span : SourceSpan) : Bool
      return false unless wrapper_span.start_byte < expression_span.start_byte &&
                          wrapper_span.end_byte == expression_span.end_byte &&
                          @revision.byte_at(wrapper_span.start_byte) == '='.ord.to_u8 &&
                          horizontal_gap_only?(wrapper_span.start_byte + 1, expression_span.start_byte) &&
                          line_terminator_free?(wrapper_span.start_byte, wrapper_span.end_byte)

      expression_span.start_byte < expression_span.end_byte
    end

    def line_terminator_free?(start : Int64, finish : Int64) : Bool
      return false if start < 0 || start > finish || finish > @revision.byte_size
      cursor = start
      while cursor < finish
        return false if @revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      true
    end

    private def horizontal_gap_only?(start : Int64, finish : Int64) : Bool
      return false if start > finish
      cursor = start
      while cursor < finish
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    def skip_syntax_trivia(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: false, require_complete_comments: false)
    end

    def skip_complete_syntax_trivia(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: false, require_complete_comments: true)
    end

    def skip_control_separators(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: true, require_complete_comments: false)
    end

    def skip_complete_control_separators(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: true, require_complete_comments: true)
    end

    def complete_statement_separator_gap?(start : Int64, finish : Int64) : Bool
      return false unless skip_complete_control_separators(start, finish) == finish

      cursor = start
      while cursor < finish
        return true if @revision.byte_at(cursor).in?(0x0a_u8, ';'.ord.to_u8)
        cursor += 1
      end
      false
    end

    private def skip_bounded_trivia(
      start : Int64,
      finish : Int64,
      allow_semicolon : Bool,
      require_complete_comments : Bool,
    ) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8
          cursor += 1
        when ';'.ord.to_u8
          return cursor unless allow_semicolon
          cursor += 1
        when 0x0d_u8
          return nil if cursor + 1 >= finish || @revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < finish && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return nil if require_complete_comments && cursor == finish
        else
          return cursor
        end
      end
      cursor
    end

    def span_matches?(span : SourceSpan, spelling : String) : Bool
      span.end_byte - span.start_byte == spelling.bytesize && span_matches_at?(span.start_byte, spelling)
    end

    def keyword_span_matches?(span : SourceSpan, spelling : String) : Bool
      span.end_byte - span.start_byte == spelling.bytesize && keyword_matches_at?(span.start_byte, spelling)
    end

    def bare_decimal_span_matches?(span : SourceSpan, spelling : String) : Bool
      return false unless span_matches?(span, spelling)

      start = span.start_byte
      finish = span.end_byte
      signed_spelling = !spelling.empty? && spelling.byte_at(0).in?(0x2b_u8, 0x2d_u8)
      if start > 0
        before = @revision.byte_at(start - 1)
        if identifier_boundary_byte?(before)
          # An adjacent signed token may follow a prefix-only keyword such as
          # `else`; reject it after an identifier/keyword that can end an
          # expression, where the sign belongs to binary subtraction.
          return false unless signed_spelling
          return false if expression_ending_before_sign?(start)
        end

        if before == 0x2e_u8
          return false unless start > 1 && @revision.byte_at(start - 2) == 0x2e_u8
        elsif before.in?(0x2b_u8, 0x2d_u8)
          # A signed token owns its sign inside the literal span. Only inspect
          # the preceding operator when the span begins at unsigned digits.
          wrapping_operator = start >= 2 &&
                              (operator_token_at?(start - 2, start, "&+") ||
                               operator_token_at?(start - 2, start, "&-"))
          return false unless signed_spelling || wrapping_operator || expression_ending_before_sign?(start - 1)
        end
      end

      if finish < @revision.byte_size
        after = @revision.byte_at(finish)
        if after == 0x21_u8 && finish + 1 < @revision.byte_size && @revision.byte_at(finish + 1) == 0x3d_u8
          # `!=` is an operator following the integer, not an integer suffix.
        else
          return false if identifier_part_or_suffix_byte?(after)
        end

        if after == 0x2e_u8
          return false unless finish + 1 < @revision.byte_size
          following = @revision.byte_at(finish + 1)
          return false unless following == 0x2e_u8 || following == 0x7e_u8 ||
                              identifier_start_at?(finish + 1) || instance_variable_start_at?(finish + 1)
        end
      end

      true
    end

    def nil_predicate_identifier_extension?(span : SourceSpan) : Bool
      continuation = span.start_byte + "nil?".bytesize
      return false unless span.end_byte >= continuation && span_matches_at?(span.start_byte, "nil?")
      continuation < @revision.byte_size && identifier_boundary_byte?(@revision.byte_at(continuation))
    end

    # Visibility wrappers are source-authenticated only by a complete code
    # token. A raw substring check could borrow `private` or `protected` from
    # quoted text or another opaque source region.
    def visibility_keyword_token_at?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      return false unless spelling.in?("private", "protected") && end_byte > start_byte &&
                          end_byte - start_byte == spelling.bytesize.to_i64 && span_matches_at?(start_byte, spelling)

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.code_token_at(start_byte, end_byte).try(&.text) == spelling
    end

    def keyword_matches_at?(offset : Int64, spelling : String) : Bool
      return false unless span_matches_at?(offset, spelling)

      finish = offset + spelling.bytesize.to_i64
      before_is_identifier_part = offset > 0 && identifier_boundary_byte?(@revision.byte_at(offset - 1))
      after_is_identifier_continuation = finish < @revision.byte_size && identifier_part_or_suffix_byte?(@revision.byte_at(finish))
      !before_is_identifier_part && !after_is_identifier_continuation
    end

    # Authenticates one complete lexer token in executable source as a keyword.
    # Textual boundary checks alone can borrow a spelling from a comment or
    # literal when validating a source-owned definition opener.
    def keyword_token_at?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      return false unless LexerKeywords::KEYWORDS.includes?(spelling) && end_byte > start_byte &&
                          end_byte - start_byte == spelling.bytesize.to_i64 && span_matches_at?(start_byte, spelling)

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.code_token_at(start_byte, end_byte).try(&.text) == spelling
    end

    # The direct root callable ABI is sealed from the root lexer scope only;
    # code-looking tokens nested in literal interpolation cannot borrow it.
    def root_keyword_token_at?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      return false unless LexerKeywords::KEYWORDS.includes?(spelling) && end_byte > start_byte &&
                          end_byte - start_byte == spelling.bytesize.to_i64 && span_matches_at?(start_byte, spelling)

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.root_code_token_at?(start_byte, end_byte, spelling)
    end

    def valid_plain_string_span?(span : SourceSpan, value : String) : Bool
      return false if span.end_byte - span.start_byte != value.bytesize.to_i64 + 2
      return false unless @revision.byte_at(span.start_byte) == '"'.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == '"'.ord.to_u8

      cursor = span.start_byte + 1
      value.to_slice.each do |byte|
        return false if cursor >= span.end_byte - 1 || @revision.byte_at(cursor) != byte
        return false if byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x22_u8, 0x5c_u8)
        return false if byte == 0x23_u8 && cursor + 1 < span.end_byte - 1 && @revision.byte_at(cursor + 1) == 0x7b_u8

        cursor += 1
      end
      cursor == span.end_byte - 1
    end

    # Ordinary expression strings use the shared string kernel so escaped
    # delimiters and decoded values are authenticated without widening the
    # stricter require/type-key source rule above.
    def valid_expression_string_span?(span : SourceSpan, value : String) : Bool
      return false if span.start_byte < 0 || span.end_byte - span.start_byte < 2 || span.end_byte > @revision.byte_size
      return false unless @revision.byte_at(span.start_byte) == '"'.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == '"'.ord.to_u8

      run = LexStringInterpolationKernel.scan_text_run(@revision, (span.start_byte + 1).to_i32)
      return false unless run.boundary.string_close? && run.finish_byte.to_i64 == span.end_byte - 1

      raw = SourceSpan.new(@revision, span.start_byte + 1, span.end_byte - 1)
      decoded = LexStringInterpolationKernel.decode_string_text(@revision, raw)
      decoded.complete? && decoded.value == value
    end

    def valid_interpolated_string_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      valid_interpolated_literal_layout?(span, children, '"'.ord.to_u8, require_expression: true)
    end

    # Backtick commands share the ordered interpolation-piece layout, but
    # their source root is additionally required to be a complete scanner
    # atom of the command-literal role. Empty commands have no text piece.
    def valid_command_literal_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      return false if span.start_byte < 0 || span.end_byte - span.start_byte < 2 || span.end_byte > @revision.byte_size
      return false unless @revision.byte_at(span.start_byte) == '`'.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == '`'.ord.to_u8 &&
                          command_literal_atom?(span.start_byte, span.end_byte)
      return span.end_byte - span.start_byte == 2 if children.empty?

      valid_interpolated_literal_layout?(span, children, '`'.ord.to_u8, require_expression: false)
    end

    # Regex literals use the same ordered interpolation pieces, but derive
    # their delimiter, paired-nesting and option suffix from the shared regex
    # scanner and require one complete revision-wide regex atom.
    def valid_regex_literal_layout?(node : SyntaxNode, children : Array(SyntaxNode), nodes : Array(SyntaxNode)) : Bool
      span = node.span
      options = node.regex_options
      return false unless options && span.start_byte >= 0 && span.start_byte < span.end_byte &&
                          span.end_byte <= @revision.byte_size && regex_literal_atom?(span.start_byte, span.end_byte)

      opening_byte : UInt8? = nil
      if @revision.byte_at(span.start_byte) == '/'.ord.to_u8
        delimiter_byte = '/'.ord.to_u8
        content_start = span.start_byte + 1
      elsif span.start_byte + 2 < span.end_byte && @revision.byte_at(span.start_byte) == '%'.ord.to_u8 &&
            @revision.byte_at(span.start_byte + 1) == 'r'.ord.to_u8
        opening_byte = @revision.byte_at(span.start_byte + 2)
        return false unless LexStringInterpolationKernel.regex_opening_delimiter?(opening_byte.not_nil!)
        delimiter_byte = LexStringInterpolationKernel.regex_closing_delimiter(opening_byte.not_nil!)
        content_start = span.start_byte + 3
      else
        return false
      end

      paired_opening = opening_byte == delimiter_byte ? nil : opening_byte
      nesting_depth = paired_opening ? 1 : 0
      cursor = content_start
      child_index = 0

      loop do
        run = LexStringInterpolationKernel.scan_regex_text_run(
          @revision,
          cursor.to_i32,
          delimiter_byte,
          paired_opening,
          nesting_depth,
        )
        return false if run.boundary.in?(LexStringTextBoundaryKind::Guarded, LexStringTextBoundaryKind::EndOfInput)

        if run.finish_byte.to_i64 > cursor
          piece = children[child_index]?
          return false unless piece && piece.kind.string_interpolation_text? &&
                              piece.span.start_byte == cursor && piece.span.end_byte == run.finish_byte
          value = piece.value
          return false unless value && regex_text_piece_metadata?(piece) &&
                              valid_regex_literal_text_source?(piece.span, value)
          child_index += 1
        end

        case run.boundary
        when .interpolation_open?
          expression_piece = children[child_index]?
          return false unless expression_piece && expression_piece.kind.string_interpolation_expression? &&
                              expression_piece.span.start_byte == run.finish_byte
          piece_children = expression_piece.children.map { |ref| nodes[ref.index.to_i32] }
          return false unless valid_string_interpolation_expression_layout?(expression_piece, piece_children, nodes)
          child_index += 1
          cursor = expression_piece.span.end_byte
          nesting_depth = run.nesting_depth
        when .string_close?
          return false unless child_index == children.size
          suffix = LexStringInterpolationKernel.scan_regex_options(@revision, (run.finish_byte + 1).to_i32)
          return suffix.valid? && suffix.options == options && suffix.finish_byte.to_i64 == span.end_byte
        else
          return false
        end
      end
    rescue ArgumentError
      false
    end

    def valid_regex_literal_text_source?(span : SourceSpan, value : String) : Bool
      return false if span.start_byte >= span.end_byte

      decoded = LexStringInterpolationKernel.decode_regex_text(@revision, span)
      decoded.complete? && decoded.value == value
    end

    private def regex_literal_atom?(start_byte : Int64, end_byte : Int64) : Bool
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.regex_literal_atom?(start_byte, end_byte)
    end

    private def regex_text_piece_metadata?(piece : SyntaxNode) : Bool
      piece.name.nil? && piece.children.empty? && piece.call_form.nil? && piece.name_span.nil? &&
        !piece.path_is_absolute && !piece.is_struct && !piece.is_abstract && piece.visibility.nil? &&
        piece.end_span.nil? && piece.header_span.nil? && piece.integer_literal.nil? &&
        piece.multi_assignment_layout.nil? && piece.external_parameter_name.nil? && piece.block_parameters.empty?
    end

    private def valid_interpolated_literal_layout?(
      span : SourceSpan,
      children : Array(SyntaxNode),
      delimiter_byte : UInt8,
      require_expression : Bool,
    ) : Bool
      return false if children.empty? || span.end_byte - span.start_byte < 2 ||
                      @revision.byte_at(span.start_byte) != delimiter_byte ||
                      @revision.byte_at(span.end_byte - 1) != delimiter_byte

      cursor = span.start_byte + 1
      close_delimiter = span.end_byte - 1
      has_expression = false
      children.each_with_index do |piece, index|
        return false unless piece.span.start_byte == cursor && piece.span.end_byte > cursor && piece.span.end_byte <= close_delimiter

        case piece.kind
        when .string_interpolation_text?
          value = piece.value
          return false unless value && piece.name.nil? && piece.children.empty? &&
                              piece.call_form.nil? && piece.name_span.nil? && !piece.path_is_absolute &&
                              !piece.is_struct && !piece.is_abstract && piece.visibility.nil? &&
                              piece.end_span.nil? && piece.header_span.nil? && piece.integer_literal.nil?

          boundary = if index + 1 < children.size && children[index + 1].kind.string_interpolation_expression?
                       LexStringTextBoundaryKind::InterpolationOpen
                     elsif index + 1 == children.size
                       LexStringTextBoundaryKind::StringClose
                     else
                       return false
                     end
          return false unless valid_string_text_run?(piece.span, value, boundary, delimiter_byte)
        when .string_interpolation_expression?
          has_expression = true
          return false unless valid_string_interpolation_piece_layout?(piece)
        else
          return false
        end
        cursor = piece.span.end_byte
      end

      (!require_expression || has_expression) && cursor == close_delimiter
    end

    def valid_command_literal_text_source?(span : SourceSpan, value : String) : Bool
      valid_string_interpolation_text_source?(span, value, '`'.ord.to_u8)
    end

    private def command_literal_atom?(start_byte : Int64, end_byte : Int64) : Bool
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      facts.command_literal_atom?(start_byte, end_byte)
    end

    def valid_string_interpolation_expression_layout?(node : SyntaxNode, children : Array(SyntaxNode), nodes : Array(SyntaxNode)) : Bool
      opening = node.header_span
      closing = node.end_span
      expression_end = children.first?.try { |child| expression_consumed_end(child, nodes) }
      return false unless children.size == 1 && opening && closing &&
                          expression_end &&
                          node.name.nil? && node.value.nil? && node.integer_literal.nil? &&
                          node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute &&
                          !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.span.start_byte == opening.start_byte && node.span.end_byte == closing.end_byte &&
                          opening.start_byte < opening.end_byte && opening.end_byte <= children.first.span.start_byte &&
                          children.first.span.start_byte < children.first.span.end_byte &&
                          expression_end <= closing.start_byte && closing.start_byte < closing.end_byte &&
                          span_matches?(opening, "#" + "{") && span_matches?(closing, "}") &&
                          skip_complete_syntax_trivia(opening.end_byte, children.first.span.start_byte) == children.first.span.start_byte &&
                          skip_complete_syntax_trivia(expression_end, closing.start_byte) == closing.start_byte

      true
    end

    private def valid_string_interpolation_piece_layout?(node : SyntaxNode) : Bool
      opening = node.header_span
      return false unless opening
      closing = node.end_span
      return false unless closing

      node.span.start_byte == opening.start_byte && node.span.end_byte == closing.end_byte &&
        span_matches?(opening, "#" + "{") && span_matches?(closing, "}")
    end

    private def valid_string_text_run?(
      span : SourceSpan,
      value : String,
      expected_boundary : LexStringTextBoundaryKind,
      delimiter_byte : UInt8 = '"'.ord.to_u8,
    ) : Bool
      return false if span.start_byte >= span.end_byte

      run = LexStringInterpolationKernel.scan_text_run(@revision, span.start_byte.to_i32, delimiter_byte)
      return false unless run.finish_byte.to_i64 == span.end_byte && run.boundary == expected_boundary

      decoded = LexStringInterpolationKernel.decode_string_text(@revision, span, delimiter_byte)
      decoded.complete? && decoded.value == value
    end

    def valid_string_interpolation_text_source?(
      span : SourceSpan,
      value : String,
      delimiter_byte : UInt8 = '"'.ord.to_u8,
    ) : Bool
      return false if span.start_byte >= span.end_byte

      run = LexStringInterpolationKernel.scan_text_run(@revision, span.start_byte.to_i32, delimiter_byte)
      return false unless run.finish_byte.to_i64 == span.end_byte &&
                          run.boundary.in?(LexStringTextBoundaryKind::InterpolationOpen, LexStringTextBoundaryKind::StringClose)

      decoded = LexStringInterpolationKernel.decode_string_text(@revision, span, delimiter_byte)
      decoded.complete? && decoded.value == value
    end

    def valid_named_type_argument_key?(span : SourceSpan, name : String) : Bool
      return false if name.empty? || span.start_byte >= span.end_byte || span.end_byte > @revision.byte_size
      if @revision.byte_at(span.start_byte) == '"'.ord.to_u8
        valid_plain_string_span?(span, name)
      else
        name != "_" && !Lexer::KEYWORDS.includes?(name) && span_matches?(span, name) &&
          (valid_identifier_spelling?(name, allow_suffix: false) || valid_constant_segment_spelling?(name))
      end
    end

    def valid_named_type_argument_layout?(key_span : SourceSpan, value_span : SourceSpan,
                                          node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == key_span.start_byte && node_span.end_byte == value_span.end_byte &&
                          key_span.start_byte < key_span.end_byte && key_span.end_byte < value_span.start_byte

      colon = key_span.end_byte
      return false if colon >= @revision.byte_size
      return false unless @revision.byte_at(colon) == ':'.ord.to_u8
      return false if colon + 1 < @revision.byte_size && @revision.byte_at(colon + 1) == ':'.ord.to_u8

      skip_complete_syntax_trivia(colon + 1, value_span.start_byte) == value_span.start_byte
    end

    def valid_require_span?(span : SourceSpan, value : String) : Bool
      return import_span?(span, value) if experimental_adamas? && span_matches_at?(span.start_byte, "import")
      return false unless span_matches_at?(span.start_byte, "require")

      cursor = span.start_byte + "require".bytesize
      while cursor < span.end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      string_span = SourceSpan.new(@revision, cursor, span.end_byte)
      valid_plain_string_span?(string_span, value)
    end

    # Authenticates the exact `import "plain/path"` source atom. The keyword
    # must be in root code and the remainder must be one plain, unescaped
    # string literal with only horizontal space between the two tokens.
    def import_span?(span : SourceSpan, value : String) : Bool
      return false unless experimental_adamas?
      span.validate_for!(@revision)
      return false unless span.start_byte >= 0 && span.end_byte > span.start_byte && span.end_byte <= @revision.byte_size
      keyword_end = span.start_byte + "import".bytesize
      return false unless keyword_end <= span.end_byte
      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @macro_nodes)
      return false unless facts.root_code_token_at?(span.start_byte, keyword_end, "import")
      string_start = skip_horizontal_only(keyword_end, span.end_byte)
      return false unless string_start && string_start > keyword_end
      string_span = SourceSpan.new(@revision, string_start, span.end_byte)
      valid_plain_string_span?(string_span, value)
    rescue ArgumentError
      false
    end

    def span_matches_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end

    private def identifier_boundary_byte?(byte : UInt8) : Bool
      byte >= 0x80_u8 || byte == 0x5f_u8 ||
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
        (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
        (byte >= 0x30_u8 && byte <= 0x39_u8)
    end

    private def identifier_part_or_suffix_byte?(byte : UInt8) : Bool
      identifier_boundary_byte?(byte) || byte.in?(0x3f_u8, 0x21_u8)
    end

    private def identifier_start_at?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size

      first = @revision.byte_at(offset).to_i32
      codepoint = if first < 0x80
                    first
                  elsif first < 0xe0
                    return false if offset + 1 >= @revision.byte_size
                    second = @revision.byte_at(offset + 1).to_i32
                    ((first & 0x1f) << 6) | (second & 0x3f)
                  elsif first < 0xf0
                    return false if offset + 2 >= @revision.byte_size
                    second = @revision.byte_at(offset + 1).to_i32
                    third = @revision.byte_at(offset + 2).to_i32
                    ((first & 0x0f) << 12) | ((second & 0x3f) << 6) | (third & 0x3f)
                  else
                    return false if offset + 3 >= @revision.byte_size
                    second = @revision.byte_at(offset + 1).to_i32
                    third = @revision.byte_at(offset + 2).to_i32
                    fourth = @revision.byte_at(offset + 3).to_i32
                    ((first & 0x07) << 18) | ((second & 0x3f) << 12) | ((third & 0x3f) << 6) | (fourth & 0x3f)
                  end
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) || codepoint == 0x5f || codepoint > 0x9f
    end

    private def instance_variable_start_at?(offset : Int64) : Bool
      return false if offset < 0 || offset + 1 >= @revision.byte_size
      return false unless @revision.byte_at(offset) == 0x40_u8
      return false if @revision.byte_at(offset + 1).in?(0x40_u8, 0x5f_u8)

      identifier_start_at?(offset + 1)
    end

    private def expression_ending_before_sign?(sign_start : Int64) : Bool
      cursor = sign_start - 1
      while cursor >= 0 && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor -= 1
      end
      return false if cursor < 0

      byte = @revision.byte_at(cursor)
      if identifier_boundary_byte?(byte)
        token_end = cursor + 1
        token_start = cursor
        while token_start > 0 && identifier_boundary_byte?(@revision.byte_at(token_start - 1))
          token_start -= 1
        end
        token = String.new(@revision.bytes[token_start.to_i32...token_end.to_i32])
        if token.in?("break", "next", "return")
          # Only an adjacent sign is a binary operator after a bare transfer;
          # a spaced sign belongs to the transfer's signed payload.
          return token_end == sign_start
        end
        return true if token == "super" && macro_super_binary_operator_at?(token_start, token_end, sign_start)
        return token.in?("true", "false", "nil", "self", "end") if Lexer::KEYWORDS.includes?(token)
        return true
      end

      byte.in?(0x29_u8, 0x5d_u8, 0x7d_u8, 0x22_u8, 0x27_u8)
    end

    private def macro_super_binary_operator_at?(token_start : Int64, token_end : Int64, sign_start : Int64) : Bool
      return false if sign_start < token_end || sign_start >= @revision.byte_size
      sign = @revision.byte_at(sign_start)
      sign_text = case sign
                  when 0x2b_u8 then "+"
                  when 0x2d_u8 then "-"
                  else              return false
                  end

      lexical_facts = @range_lexical_facts ||= RevisionLexicalFacts.new(
        @revision,
        include_code_tokens: true,
        macro_nodes: @macro_nodes,
      )
      return false unless lexical_facts.code_token_at(token_start, token_end).try(&.text) == "super" &&
                          lexical_facts.code_token_at(sign_start, sign_start + 1).try(&.text) == sign_text

      macro_index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      macro_index.complete? && macro_index.macro_expression_ranges.any? do |range|
        range[0] <= token_start && range[1] >= sign_start + 1
      end
    end

    def valid_int64_literal?(value : String?) : Bool
      return false unless value
      return false if value.empty?
      start = value.byte_at(0).in?(0x2b_u8, 0x2d_u8) ? 1 : 0
      return false if start == value.bytesize
      return false if value.byte_at(start) == 0x30_u8 && value.bytesize - start > 1
      return false unless value.byte_slice(start, value.bytesize - start).each_byte.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }

      !value.to_i64?.nil?
    end

    def hex_uint8_value(spelling : String) : Int64?
      return nil unless spelling.starts_with?("0x") || spelling.starts_with?("0X")
      return nil unless spelling.ends_with?("_u8")

      digits = spelling.byte_slice(2, spelling.bytesize - 5)
      return nil if digits.empty?
      return nil unless digits.each_byte.all? do |byte|
                          (byte >= 0x30_u8 && byte <= 0x39_u8) ||
                          (byte >= 0x41_u8 && byte <= 0x46_u8) ||
                          (byte >= 0x61_u8 && byte <= 0x66_u8)
                        end

      normalized = digits.lstrip('0')
      normalized = "0" if normalized.empty?
      normalized.to_i64?(16)
    end

    def valid_colon_gap?(target : SourceSpan, type : SourceSpan) : Bool
      colon = skip_syntax_trivia(target.end_byte, type.start_byte)
      return false unless colon && colon < type.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      skip_syntax_trivia(colon + 1, type.start_byte) == type.start_byte
    end
  end
end
