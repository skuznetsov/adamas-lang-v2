require "set"
require "./macro_template_for_source_fact"

module AdamasV2
  private enum MacroTemplateControlActionKind
    PushIf
    PushFor
    NextIf
    PopIf
    PopFor
    PushBegin
    PopBegin
  end

  private struct MacroTemplateControlAction
    getter word : String
    getter kind : MacroTemplateControlActionKind

    def initialize(@word : String, @kind : MacroTemplateControlActionKind)
    end
  end

  private struct MacroTemplateMarkerRole
    getter open_kind : LexTokenKind
    getter close_finish : Int32?
    getter action : MacroTemplateControlAction?

    def initialize(@open_kind : LexTokenKind, @close_finish : Int32? = nil, @action : MacroTemplateControlAction? = nil)
    end
  end

  private struct MacroTemplateMarkerFrame
    getter open_start : Int32
    getter open_kind : LexTokenKind
    getter role : MacroTemplateMarkerRole
    getter first_token_kind : LexTokenKind?
    getter first_token_value : String?
    getter first_token_finish_byte : Int32?
    getter header_content_start_byte : Int32?
    getter header_content_end_byte : Int32?

    def initialize(
      @open_start : Int32,
      @open_kind : LexTokenKind,
      @role : MacroTemplateMarkerRole,
      @first_token_kind : LexTokenKind? = nil,
      @first_token_value : String? = nil,
      @first_token_finish_byte : Int32? = nil,
      @header_content_start_byte : Int32? = nil,
      @header_content_end_byte : Int32? = nil,
    )
    end

    def with_first_token(kind : LexTokenKind, value : String, finish_byte : Int32) : self
      MacroTemplateMarkerFrame.new(@open_start, @open_kind, @role, kind, value, finish_byte)
    end

    def with_header_content(start_byte : Int32, finish_byte : Int32) : self
      first = @header_content_start_byte || start_byte
      MacroTemplateMarkerFrame.new(
        @open_start, @open_kind, @role, @first_token_kind, @first_token_value, @first_token_finish_byte,
        first, finish_byte
      )
    end
  end

  # Expected node identity and spans for a Begin control. The scanner replay
  # separately proves the opener, empty header, matching end marker, and body
  # boundary before this fact can be returned to a validator.
  private struct MacroTemplateBeginSourceFact
    getter node_ref : NodeRef
    getter body_ref : NodeRef
    getter node_start : Int64
    getter node_end : Int64
    getter body_start : Int64
    getter body_end : Int64
    getter header_close_start : Int64
    getter header_close_end : Int64
    getter end_open_start : Int64
    getter end_close_start : Int64
    getter end_close_end : Int64

    def initialize(node : SyntaxNode, body : SyntaxNode, ending : SourceSpan)
      @node_ref = node.ref
      @body_ref = body.ref
      @node_start = node.span.start_byte
      @node_end = node.span.end_byte
      @body_start = body.span.start_byte
      @body_end = body.span.end_byte
      @header_close_start = body.span.start_byte - 2
      @header_close_end = body.span.start_byte
      @end_open_start = body.span.end_byte
      @end_close_start = ending.start_byte
      @end_close_end = ending.end_byte
    end

    def valid_shape?(node : SyntaxNode, body : SyntaxNode) : Bool
      ending = node.end_span
      node.kind.macro_template_begin? && node.ref == @node_ref && body.ref == @body_ref &&
        node.children.size == 1 && node.children.first? == body.ref && body.kind.macro_template_body? &&
        node.span.start_byte == @node_start && node.span.end_byte == @node_end &&
        body.span.start_byte == @body_start && body.span.end_byte == @body_end &&
        node.span.start_byte >= 0 && node.span.end_byte > node.span.start_byte &&
        body.span.start_byte >= node.span.start_byte + 4 && body.span.end_byte >= body.span.start_byte &&
        @header_close_start >= node.span.start_byte + 2 && @header_close_end == body.span.start_byte &&
        @end_open_start == body.span.end_byte && @end_close_start >= @end_open_start + 2 &&
        @end_close_end == @end_close_start + 2 &&
        node.span.end_byte == @end_close_end && ending.try(&.start_byte) == @end_close_start &&
        ending.try(&.end_byte) == @end_close_end
    end
  end

  # Scanner-owned header and branch coordinates for one source-authored
  # conditional. Nested `elsif` nodes share their parent Else opener and do
  # not own a closing `end`; root `if` and `unless` nodes do.
  private struct MacroTemplateConditionalSourceFact
    getter node_ref : NodeRef
    getter condition_ref : NodeRef
    getter body_ref : NodeRef
    getter alternate_ref : NodeRef?
    getter word : String
    getter node_start : Int64
    getter node_end : Int64
    getter condition_start : Int64
    getter condition_end : Int64
    getter body_start : Int64
    getter body_end : Int64
    getter header_close_start : Int64
    getter header_close_end : Int64
    getter end_open_start : Int64?
    getter end_close_start : Int64?
    getter end_close_end : Int64?

    def initialize(node : SyntaxNode, condition : SyntaxNode, body : SyntaxNode, alternate : SyntaxNode?, word : String)
      @node_ref = node.ref
      @condition_ref = condition.ref
      @body_ref = body.ref
      @alternate_ref = alternate.try(&.ref)
      @word = word
      @node_start = node.span.start_byte
      @node_end = node.span.end_byte
      @condition_start = condition.span.start_byte
      @condition_end = condition.span.end_byte
      @body_start = body.span.start_byte
      @body_end = body.span.end_byte
      @header_close_start = body.span.start_byte - 2
      @header_close_end = body.span.start_byte
      ending = node.end_span
      branch_end = alternate.try(&.span.end_byte) || body.span.end_byte
      @end_open_start = ending ? branch_end : nil
      @end_close_start = ending.try(&.start_byte)
      @end_close_end = ending.try(&.end_byte)
    end

    def validates?(node : SyntaxNode, condition : SyntaxNode, body : SyntaxNode, alternate : SyntaxNode?, consumed_end : Int64?) : Bool
      return false unless consumed_end
      expected_word = if node.kind.macro_template_unless?
                        "unless"
                      elsif @word == "elsif"
                        "elsif"
                      else
                        "if"
                      end
      return false unless node.kind.in?(SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless) &&
                          node.ref == @node_ref && condition.ref == @condition_ref && body.ref == @body_ref &&
                          alternate.try(&.ref) == @alternate_ref && node.children.size == (alternate ? 3 : 2) &&
                          node.children[0] == condition.ref && node.children[1] == body.ref &&
                          (alternate.nil? || node.children[2]? == alternate.not_nil!.ref) &&
                          node.span.start_byte == @node_start && node.span.end_byte == @node_end &&
                          condition.span.start_byte == @condition_start && condition.span.end_byte == @condition_end &&
                          body.kind.macro_template_body? && body.span.start_byte == @body_start && body.span.end_byte == @body_end &&
                          @word == expected_word && @header_close_start == @body_start - 2 &&
                          @header_close_end == @body_start && consumed_end >= @condition_end &&
                          consumed_end <= @header_close_start

      if @word == "elsif"
        return false if node.kind.macro_template_unless? || node.end_span || @end_open_start || @end_close_start || @end_close_end
      else
        ending = node.end_span || return false
        expected_end_open = alternate.try(&.span.end_byte) || body.span.end_byte
        return false unless @end_open_start == expected_end_open && @end_close_start == ending.start_byte &&
                            @end_close_end == ending.end_byte && node.span.end_byte == ending.end_byte
      end
      true
    end
  end

  # Authenticated source coordinates for the empty `else` header. An `elsif`
  # uses the associated conditional fact for its condition and header close.
  private struct MacroTemplateElseSourceFact
    getter node_ref : NodeRef
    getter child_ref : NodeRef
    getter word : String
    getter node_start : Int64
    getter node_end : Int64
    getter child_start : Int64
    getter child_end : Int64
    getter header_close_start : Int64
    getter header_close_end : Int64

    def initialize(node : SyntaxNode, child : SyntaxNode, word : String, header_close_end : Int64)
      @node_ref = node.ref
      @child_ref = child.ref
      @word = word
      @node_start = node.span.start_byte
      @node_end = node.span.end_byte
      @child_start = child.span.start_byte
      @child_end = child.span.end_byte
      @header_close_start = header_close_end - 2
      @header_close_end = header_close_end
    end

    def validates?(node : SyntaxNode, child : SyntaxNode) : Bool
      return false unless node.kind.macro_template_else? && node.ref == @node_ref && child.ref == @child_ref &&
                          node.children.size == 1 && node.children.first? == child.ref &&
                          node.span.start_byte == @node_start && node.span.end_byte == @node_end &&
                          child.span.start_byte == @child_start && child.span.end_byte == @child_end &&
                          node.span.end_byte == child.span.end_byte

      if @word == "elsif"
        child.kind.macro_template_if? && node.span.start_byte == child.span.start_byte &&
          @header_close_start == @header_close_end - 2 && @header_close_end > node.span.start_byte + 2
      else
        child.kind.macro_template_body? && node.span.start_byte < @header_close_start &&
          @header_close_start >= node.span.start_byte + 2 && @header_close_end == child.span.start_byte
      end
    end
  end

  private struct MacroMarkerSourceInterval
    getter open_kind : LexTokenKind
    getter open_start : Int64
    getter open_end : Int64
    getter close_kind : LexTokenKind
    getter close_start : Int64
    getter close_end : Int64

    def initialize(
      @open_kind : LexTokenKind,
      @open_start : Int64,
      @open_end : Int64,
      @close_kind : LexTokenKind,
      @close_start : Int64,
      @close_end : Int64,
    )
    end
  end

  # Scanner replay facts for one `%name` template event. An indexed variable
  # owns its adjacent `{`, its automatically popped `}`, and only the commas
  # observed at the top level of that Variable frame.
  private struct MacroVariableSourceFact
    getter name : String
    getter event_start : Int32
    getter event_end : Int32
    getter name_start : Int32
    getter name_end : Int32
    getter open_span : Tuple(Int32, Int32)?
    getter close_span : Tuple(Int32, Int32)?
    getter comma_spans : Array(Tuple(Int32, Int32))

    def initialize(
      @name : String,
      @event_start : Int32,
      @event_end : Int32,
      @name_start : Int32,
      @name_end : Int32,
      @open_span : Tuple(Int32, Int32)?,
      @close_span : Tuple(Int32, Int32)?,
      @comma_spans : Array(Tuple(Int32, Int32)),
    )
    end

    def indexed? : Bool
      !@open_span.nil? && !@close_span.nil?
    end

    def overlaps?(start_byte : Int64, end_byte : Int64) : Bool
      @event_start.to_i64 < end_byte && @event_end.to_i64 > start_byte
    end

    def validates?(revision : SourceRevision, node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless node.kind.macro_var? && node.span.start_byte == @event_start.to_i64 &&
                          node.children.size == children.size && node.name == @name
      name_span = node.name_span
      return false unless name_span && name_span.not_nil!.start_byte == @name_start.to_i64 &&
                          name_span.not_nil!.end_byte == @name_end.to_i64
      children.each_with_index do |child, index|
        return false unless node.children[index]? == child.ref && child.span.start_byte < child.span.end_byte
      end

      if open_span = @open_span
        close_span = @close_span || return false
        ending = node.end_span || return false
        return false unless node.span.end_byte == close_span[1].to_i64 &&
                            ending.start_byte == close_span[0].to_i64 && ending.end_byte == close_span[1].to_i64 &&
                            open_span[0] == @name_end && open_span[1] == open_span[0] + 1
        valid_children?(revision, children, open_span[1], close_span[0])
      else
        node.end_span.nil? && children.empty? && @comma_spans.empty? &&
          @event_end == @name_end && node.span.end_byte == @name_end.to_i64
      end
    end

    private def valid_children?(
      revision : SourceRevision,
      children : Array(SyntaxNode),
      open_end : Int32,
      close_start : Int32,
    ) : Bool
      return @comma_spans.empty? && open_end == close_start if children.empty?

      previous_end = open_end.to_i64
      children.each_with_index do |child, index|
        return false unless child.span.start_byte >= previous_end &&
                            child.span.start_byte < child.span.end_byte &&
                            child.span.end_byte <= close_start.to_i64
        return false if index == 0 && child.span.start_byte != open_end.to_i64
        previous_end = child.span.end_byte
      end

      # A command-call child may own a depth-zero comma (`pick 0, 1`). Such
      # commas belong to the child expression, not the MacroVar index list.
      # Keep them only when the complete scanner comma token lies within one
      # already source-authenticated child span; separators are then checked
      # solely in the gaps between siblings and before the matching close.
      separators = [] of Tuple(Int32, Int32)
      child_index = 0
      previous_comma_end = -1_i64
      @comma_spans.each do |comma|
        comma_start = comma[0].to_i64
        comma_end = comma[1].to_i64
        return false unless previous_comma_end <= comma_start && comma_start < comma_end
        previous_comma_end = comma_end

        while child = children[child_index]?
          break unless child.span.end_byte <= comma_start
          child_index += 1
        end

        if child = children[child_index]?
          intersects = child.span.start_byte < comma_end && comma_start < child.span.end_byte
          contained = child.span.start_byte <= comma_start && comma_end <= child.span.end_byte
          return false if intersects && !contained
          next if contained
        end
        separators << comma
      end

      comma_index = 0
      children.each_with_index do |child, index|
        if index > 0
          comma = separators[comma_index]?
          prior_end = children[index - 1].span.end_byte
          return false unless comma && prior_end <= comma[0].to_i64 && comma[0].to_i64 < comma[1].to_i64 &&
                              comma[1].to_i64 <= child.span.start_byte &&
                              syntax_trivia_gap?(revision, prior_end, comma[0].to_i64) &&
                              horizontal_gap?(revision, comma[1].to_i64, child.span.start_byte)
          comma_index += 1
        end
      end

      last_end = children.last.span.end_byte
      if comma = separators[comma_index]?
        return false unless last_end <= comma[0].to_i64 && comma[0].to_i64 < comma[1].to_i64 &&
                            comma[1].to_i64 <= close_start.to_i64 &&
                            syntax_trivia_gap?(revision, last_end, comma[0].to_i64) &&
                            horizontal_gap?(revision, comma[1].to_i64, close_start.to_i64)
        comma_index += 1
      else
        return false unless syntax_trivia_gap?(revision, last_end, close_start.to_i64)
      end

      comma_index == separators.size
    end

    private def horizontal_gap?(revision : SourceRevision, start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    # This recognizes only the permitted trivia gap between already
    # scanner-authenticated expression and delimiter tokens. It does not
    # establish token authority; semicolons and every other source byte fail.
    private def syntax_trivia_gap?(revision : SourceRevision, start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        byte = revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8
          cursor += 1
        when 0x0d_u8
          return false if cursor + 1 >= end_byte || revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < end_byte && revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
        else
          return false
        end
      end
      true
    end
  end

  # A revision-bound index of macro delimiters emitted by the shared scanner.
  # Raw marker-looking bytes in strings/comments are deliberately absent. When
  # the revision has no macro opener byte pair, the macro-marker inventory is
  # complete even if unrelated source syntax is not understood.
  private class MacroMarkerSourceIndex
    @revision : SourceRevision
    @marker_kinds : Hash(Tuple(Int32, Int32), LexTokenKind)
    @matching_closes : Hash(Tuple(Int32, Int32), Tuple(Int32, Int32))
    @marker_spans : Array(Tuple(Int32, Int32))
    @opening_spans : Array(Tuple(Int32, Int32))
    @opening_parent_indices : Array(Int32)
    @opening_ancestor_jumps : Array(Array(Int32))
    @macro_definition_spans : Array(Tuple(Int64, Int64))
    @macro_template_for_spans : Array(Tuple(Int64, Int64))
    @macro_template_spans : Array(Tuple(Int64, Int64))
    @macro_expression_spans : Array(Tuple(Int64, Int64))
    @macro_signature_star_names : Hash(Tuple(Int32, Int32), Tuple(Int32, Int32))
    @macro_variables : Array(MacroVariableSourceFact)
    @macro_template_for_facts : Hash(Int32, MacroTemplateForSourceFact)
    @macro_template_for_variables : Hash(Tuple(Int32, Int32), MacroTemplateForVariableSourceFact)
    @macro_template_begin_facts : Hash(Int32, MacroTemplateBeginSourceFact)
    @macro_template_begin_close_owners : Hash(Int32, Int32)
    @observed_macro_template_begin_starts : Set(Int32)
    @macro_template_begin_end_openers : Hash(Int32, Int32)
    @macro_template_conditional_facts : Hash(Int32, MacroTemplateConditionalSourceFact)
    @macro_template_else_facts : Hash(Int32, MacroTemplateElseSourceFact)
    @macro_template_conditional_close_owners : Hash(Int32, Int32)
    @macro_template_conditional_replay_ends : Hash(Int32, Int64)
    @observed_macro_template_else_starts : Set(Int32)
    @macro_template_conditional_end_openers : Hash(Int32, Int32)
    @multiplicative_operator_starts : Set(Int64)
    @pointer_type_suffix_offsets : Set(Int64)
    @regex_literal_candidates : Hash(Int32, Tuple(Int32, String))
    @opened_regex_literal_starts : Set(Int32)
    @closed_regex_literal_starts : Set(Int32)
    @regex_literal_stack : Array(Int32)
    @regex_replay_valid : Bool
    @complete : Bool

    def initialize(revision : SourceRevision, macro_nodes : Array(SyntaxNode)? = nil)
      @revision = revision
      @marker_kinds = {} of Tuple(Int32, Int32) => LexTokenKind
      @matching_closes = {} of Tuple(Int32, Int32) => Tuple(Int32, Int32)
      @marker_spans = [] of Tuple(Int32, Int32)
      @opening_spans = [] of Tuple(Int32, Int32)
      @opening_parent_indices = [] of Int32
      @opening_ancestor_jumps = [] of Array(Int32)
      @macro_definition_spans = [] of Tuple(Int64, Int64)
      @macro_template_for_spans = [] of Tuple(Int64, Int64)
      @macro_template_spans = [] of Tuple(Int64, Int64)
      @macro_expression_spans = [] of Tuple(Int64, Int64)
      @macro_signature_star_names = {} of Tuple(Int32, Int32) => Tuple(Int32, Int32)
      @macro_variables = [] of MacroVariableSourceFact
      @macro_template_for_facts = {} of Int32 => MacroTemplateForSourceFact
      @macro_template_for_variables = {} of Tuple(Int32, Int32) => MacroTemplateForVariableSourceFact
      @macro_template_begin_facts = {} of Int32 => MacroTemplateBeginSourceFact
      @macro_template_begin_close_owners = {} of Int32 => Int32
      @observed_macro_template_begin_starts = Set(Int32).new
      @macro_template_begin_end_openers = {} of Int32 => Int32
      @macro_template_conditional_facts = {} of Int32 => MacroTemplateConditionalSourceFact
      @macro_template_else_facts = {} of Int32 => MacroTemplateElseSourceFact
      @macro_template_conditional_close_owners = {} of Int32 => Int32
      @macro_template_conditional_replay_ends = {} of Int32 => Int64
      @observed_macro_template_else_starts = Set(Int32).new
      @macro_template_conditional_end_openers = {} of Int32 => Int32
      # Provisional operator spans narrow scanner demand only; each Call must
      # still pass the independent source spelling and layout validators.
      @multiplicative_operator_starts = Set(Int64).new
      @pointer_type_suffix_offsets = Set(Int64).new
      @regex_literal_candidates = {} of Int32 => Tuple(Int32, String)
      @opened_regex_literal_starts = Set(Int32).new
      @closed_regex_literal_starts = Set(Int32).new
      @regex_literal_stack = [] of Int32
      @regex_replay_valid = true
      if nodes = macro_nodes
        nodes.each do |node|
          name = node.name
          next unless node.kind.call? && node.call_form.try(&.operator?) == true && name && name.in?("/", "%")
          next unless span = node.name_span
          next unless span.end_byte - span.start_byte == name.bytesize.to_i64
          next if name == "/" && command_regex_candidate_at?(span.start_byte)
          @multiplicative_operator_starts << span.start_byte
        end
        nodes.each do |node|
          next unless node.kind.pointer_type?
          span = node.span
          next unless span.start_byte >= 0 && span.end_byte > span.start_byte && span.end_byte <= revision.byte_size
          suffix = span.end_byte - 1
          next unless revision.byte_at(suffix) == 0x2a_u8
          @pointer_type_suffix_offsets << suffix
        end
      end
      @complete = false
      return unless revision.valid_utf8?
      if nodes = macro_nodes
        return unless register_regex_literal_nodes!(nodes)
        return unless register_macro_template_begin_nodes!(nodes)
        return unless register_macro_template_conditional_nodes!(nodes)
      end
      macro_template_for_nodes = {} of Int32 => SyntaxNode
      if nodes = macro_nodes
        nodes.each do |node|
          next unless node.kind.macro_template_for?
          start = node.span.start_byte
          return unless start >= 0 && start <= Int32::MAX && node.span.end_byte <= Int32::MAX
          start_byte = start.to_i32
          return if macro_template_for_nodes.has_key?(start_byte)
          macro_template_for_nodes[start_byte] = node
          @macro_template_for_spans << {node.span.start_byte, node.span.end_byte}
        end
      end
      macro_template_for_node_count = macro_template_for_nodes.size
      macro_definitions = macro_nodes.try(&.select(&.kind.macro_def?)) || [] of SyntaxNode
      macro_definitions = macro_definitions.sort_by(&.span.start_byte)
      macro_definitions.each do |macro_node|
        @macro_definition_spans << {macro_node.span.start_byte, macro_node.span.end_byte}
      end
      if macro_nodes
        visited_macro_nodes = Set(Int32).new
        macro_nodes.each do |node|
          if node.kind.macro_def? || node.kind.macro_template_begin? || node.kind.macro_template_for? ||
             node.kind.macro_template_if? || node.kind.macro_template_unless?
            collect_macro_expression_spans(node, macro_nodes, visited_macro_nodes)
          end
        end
      end
      if macro_definitions.empty? && macro_template_for_node_count == 0 &&
         @macro_template_begin_facts.empty? && @macro_template_conditional_facts.empty? &&
         @regex_literal_candidates.empty? &&
         macro_opener_bytes_absent?(revision.bytes)
        @complete = true
        return
      end

      open_markers = [] of Int32
      macro_index = 0
      previous_token : LexScanCandidate? = nil
      previous_token_at_statement_start = false
      statement_start = true

      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(
        LexScanDecision::DelimitedListIndex,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        symbol_literals_enabled: true,
        common_brace_fat_arrow_tokens_enabled: true,
      )

      while candidate = consume_source_candidate(cursor, context)
        candidate_previous_token = previous_token
        candidate_previous_token_at_statement_start = previous_token_at_statement_start
        candidate_statement_start = statement_start
        if candidate.event_kind.token?
          previous_token = candidate
          previous_token_at_statement_start = candidate_statement_start
          statement_start = candidate.token_kind.try(&.semicolon?) == true
        elsif candidate.event_kind.trivia?
          statement_start = true if candidate.trivia_kind.try(&.newline?) == true
        else
          statement_start = false
        end

        if macro_node = macro_definitions[macro_index]?
          if macro_node.span.start_byte < candidate.start_byte.to_i64 ||
             (macro_node.span.start_byte > candidate.start_byte.to_i64 && macro_node.span.start_byte < candidate.finish_byte.to_i64)
            clear_facts!
            return
          end
          if macro_node.span.start_byte == candidate.start_byte.to_i64
            unless scan_macro_definition!(revision, cursor, context, candidate, macro_node, macro_nodes.not_nil!, open_markers)
              clear_facts!
              return
            end
            macro_index += 1
            next
          end
        end

        if unowned_macro_declaration_keyword?(
             candidate,
             candidate_previous_token,
             candidate_previous_token_at_statement_start,
             candidate_statement_start,
           )
          clear_facts!
          return
        end

        if for_node = macro_template_for_nodes[candidate.start_byte]?
          unless scan_standalone_macro_template_for!(
                   revision, cursor, context, candidate, for_node, macro_nodes.not_nil!, open_markers
                 )
            clear_facts!
            return
          end
          next
        end

        if begin_fact = @macro_template_begin_facts[candidate.start_byte]?
          unless scan_standalone_macro_template_begin!(
                   revision, cursor, context, candidate, begin_fact, macro_nodes.not_nil!, open_markers
                 )
            clear_facts!
            return
          end
          next
        end

        if conditional_fact = @macro_template_conditional_facts[candidate.start_byte]?
          # Nested elsif headers are consumed by the enclosing template scan.
          # Seeing one at the revision scan level means its owner was omitted.
          if conditional_fact.word == "elsif" ||
             !scan_standalone_macro_template_conditional!(
               revision, cursor, context, candidate, conditional_fact, macro_nodes.not_nil!, open_markers
             )
            clear_facts!
            return
          end
          next
        end

        next unless candidate.event_kind.token?
        kind = candidate.token_kind
        next unless kind && macro_marker_kind?(kind)
        next unless candidate.finish_byte - candidate.start_byte == 2
        return unless record_marker(candidate, kind, open_markers)
      end

      checkpoint = cursor.checkpoint
      @complete = macro_index == macro_definitions.size && checkpoint.position == revision.byte_size && checkpoint.status.complete? &&
                  checkpoint.string_frames.empty? && checkpoint.macro_frames.empty? &&
                  !checkpoint.terminal_string_error? && open_markers.empty? &&
                  @regex_replay_valid && @regex_literal_stack.empty? &&
                  @closed_regex_literal_starts.size == @regex_literal_candidates.size &&
                  @macro_template_for_facts.size == macro_template_for_node_count &&
                  @observed_macro_template_begin_starts.size == @macro_template_begin_facts.size &&
                  @macro_template_begin_end_openers.size == @macro_template_begin_facts.size &&
                  @macro_template_conditional_replay_ends.size == @macro_template_conditional_facts.size &&
                  @observed_macro_template_else_starts.size == @macro_template_else_facts.size &&
                  @macro_template_conditional_end_openers.size == @macro_template_conditional_close_owners.size
      if @complete
        if ranges = authenticated_macro_template_ranges
          @macro_template_spans = ranges
          build_opening_ancestor_jumps
        else
          @complete = false
        end
      end
    end

    private def consume_source_candidate(cursor : LexScanCursor, context : LexScanContext) : LexScanCandidate?
      position = cursor.checkpoint.position
      scan_context = if @regex_literal_candidates.has_key?(position)
                       # The node selects only the candidate opener. The
                       # scanner and later source-layout validation still
                       # authenticate its full extent and source role.
                       if @revision.byte_at(position.to_i64) == 0x2f_u8
                         context.with_regex_operand
                       else
                         context
                       end
                     elsif @pointer_type_suffix_offsets.includes?(position.to_i64)
                       # TypeParser emits one PointerType node per authored
                       # suffix. The node selects only that exact `*` byte;
                       # source scanning still rejects `**` elsewhere.
                       context.with_base_decision(LexScanDecision::TypeSyntax)
                     elsif @multiplicative_operator_starts.includes?(position.to_i64)
                       context.with_multiplicative_tokens
                     else
                       context
                     end
      candidate = cursor.consume(scan_context) || return nil
      @regex_replay_valid = false unless observe_regex_literal_event!(candidate)
      candidate
    end

    private def register_regex_literal_nodes!(nodes : Array(SyntaxNode)) : Bool
      nodes.each do |node|
        next unless node.kind.regex_literal?
        options = node.regex_options || return false
        begin
          node.span.validate_for!(@revision)
        rescue ArgumentError
          return false
        end
        start_byte = node.span.start_byte
        finish_byte = node.span.end_byte
        return false unless start_byte >= 0 && start_byte < finish_byte &&
                            finish_byte <= Int32::MAX && start_byte <= Int32::MAX
        start = start_byte.to_i32
        finish = finish_byte.to_i32
        return false if @regex_literal_candidates.has_key?(start) ||
                        (@revision.byte_at(start_byte) == 0x2f_u8 && @multiplicative_operator_starts.includes?(start_byte))
        @regex_literal_candidates[start] = {finish, options}
      end
      true
    end

    private def observe_regex_literal_event!(candidate : LexScanCandidate) : Bool
      case candidate.event_kind
      when .regex_open?
        expected = @regex_literal_candidates[candidate.start_byte]?
        return false unless expected && @opened_regex_literal_starts.add?(candidate.start_byte)
        expected_finish, _options = expected
        opener_finish = if @revision.byte_at(candidate.start_byte.to_i64) == 0x2f_u8
                          candidate.start_byte + 1
                        elsif @revision.byte_at(candidate.start_byte.to_i64) == 0x25_u8 &&
                              candidate.start_byte + 2 < expected_finish &&
                              @revision.byte_at(candidate.start_byte.to_i64 + 1) == 0x72_u8
                          candidate.start_byte + 3
                        else
                          return false
                        end
        return false unless candidate.finish_byte == opener_finish && candidate.finish_byte < expected_finish
        if parent_start = @regex_literal_stack.last?
          parent = @regex_literal_candidates[parent_start]? || return false
          return false unless candidate.start_byte > parent_start && expected_finish < parent[0]
        end
        @regex_literal_stack << candidate.start_byte
        true
      when .regex_text?
        opening_start = @regex_literal_stack.last? || return false
        expected = @regex_literal_candidates[opening_start]? || return false
        candidate.start_byte < candidate.finish_byte && candidate.start_byte >= opening_start + 1 &&
          candidate.finish_byte < expected[0]
      when .regex_close?
        opening_start = @regex_literal_stack.pop? || return false
        expected = @regex_literal_candidates[opening_start]? || return false
        options = candidate.token_value || ""
        return false unless candidate.start_byte < candidate.finish_byte &&
                            candidate.finish_byte == expected[0] && options == expected[1] &&
                            @closed_regex_literal_starts.add?(opening_start)
        true
      else
        true
      end
    end

    private def command_regex_candidate_at?(slash_start : Int64) : Bool
      return false if slash_start <= 0 || slash_start + 1 >= @revision.byte_size

      before = @revision.byte_at(slash_start - 1)
      after = @revision.byte_at(slash_start + 1)
      # Tree-seeded operator spans cannot disambiguate Pin's command regex.
      # Fail closed on its immediate source-byte candidate shape.
      before.in?(0x00_u8, 0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8) &&
        !after.in?(0x00_u8, 0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8)
    end

    private def unowned_macro_declaration_keyword?(
      candidate : LexScanCandidate,
      previous_token : LexScanCandidate?,
      previous_token_at_statement_start : Bool,
      statement_start : Bool,
    ) : Bool
      return false unless candidate.event_kind.token? && candidate.token_kind.try(&.keyword?) == true &&
                          candidate.token_value == "macro"

      visibility_prefix = false
      if previous = previous_token
        previous_value = previous.token_value
        visibility_prefix = previous_token_at_statement_start &&
                            previous_value.try(&.in?("private", "protected")) == true &&
                            horizontal_source_gap?(@revision, previous.finish_byte, candidate.start_byte)
      end
      return false unless statement_start || visibility_prefix

      if previous = previous_token
        # The same keyword is admitted as a method/FFI name in these exact
        # source roles. Require the spelling to be adjacent on one line so a
        # keyword from an earlier statement cannot lend it that role.
        same_line_gap = horizontal_source_gap?(@revision, previous.finish_byte, candidate.start_byte)
        return false if same_line_gap && previous.token_value.try(&.in?("def", "fun", ".", "&.", "::")) == true
      end

      # A keyword spelling followed by a named-argument colon is not a
      # declaration. Keep this byte check local to the already-authenticated
      # keyword token; comments, strings, and identifier substrings never
      # reach this branch.
      cursor = candidate.finish_byte
      bytes = @revision.bytes
      while cursor < bytes.size && bytes[cursor].in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return false if cursor < bytes.size && bytes[cursor] == 0x3a_u8

      true
    end

    private def record_marker(candidate : LexScanCandidate, kind : LexTokenKind, open_markers : Array(Int32)) : Bool
      key = {candidate.start_byte, candidate.finish_byte}
      if previous = @marker_kinds[key]?
        return false unless previous == kind
      else
        @marker_kinds[key] = kind
        @marker_spans << key
      end

      case kind
      when .macro_control_open?, .macro_output_open?
        opening_index = @opening_spans.size.to_i32
        @opening_spans << key
        @opening_parent_indices << (open_markers.last? || -1)
        open_markers << opening_index
      when .macro_control_close?, .macro_output_close?
        opening_index = open_markers.pop?
        opening_span = opening_index.try { |index| @opening_spans[index]? }
        opening_kind = opening_span.try { |span| @marker_kinds[span]? }
        return false unless opening_index && opening_span && opening_kind && matching_macro_marker_kinds?(opening_kind, kind)
        @matching_closes[opening_span] = key
      end
      true
    end

    private def clear_facts! : Nil
      @marker_kinds.clear
      @matching_closes.clear
      @marker_spans.clear
      @opening_spans.clear
      @opening_parent_indices.clear
      @opening_ancestor_jumps.clear
      @macro_definition_spans.clear
      @macro_template_for_spans.clear
      @macro_template_spans.clear
      @macro_expression_spans.clear
      @macro_signature_star_names.clear
      @macro_variables.clear
      @macro_template_for_facts.clear
      @macro_template_for_variables.clear
      @macro_template_begin_facts.clear
      @macro_template_begin_close_owners.clear
      @observed_macro_template_begin_starts.clear
      @macro_template_begin_end_openers.clear
      @macro_template_conditional_facts.clear
      @macro_template_else_facts.clear
      @macro_template_conditional_close_owners.clear
      @observed_macro_template_else_starts.clear
      @macro_template_conditional_end_openers.clear
      @macro_template_conditional_replay_ends.clear
      @regex_literal_candidates.clear
      @opened_regex_literal_starts.clear
      @closed_regex_literal_starts.clear
      @regex_literal_stack.clear
      @regex_replay_valid = false
      @complete = false
    end

    private def register_macro_template_begin_nodes!(nodes : Array(SyntaxNode)) : Bool
      nodes.each do |node|
        next unless node.kind.macro_template_begin?
        return false unless node.ref.index >= 0 && node.ref.index < nodes.size &&
                            nodes[node.ref.index.to_i32]?.try(&.ref) == node.ref && node.children.size == 1
        body = source_node(node.children.first, nodes) || return false
        ending = node.end_span || return false
        begin
          node.span.validate_for!(@revision)
          body.span.validate_for!(@revision)
          ending.validate_for!(@revision)
        rescue ArgumentError
          return false
        end
        return false if node.span.start_byte > Int32::MAX || node.span.end_byte > Int32::MAX ||
                        body.span.start_byte > Int32::MAX || body.span.end_byte > Int32::MAX ||
                        ending.start_byte > Int32::MAX || ending.end_byte > Int32::MAX
        fact = MacroTemplateBeginSourceFact.new(node, body, ending)
        return false unless fact.valid_shape?(node, body)
        start = node.span.start_byte.to_i32
        close_start = ending.start_byte.to_i32
        return false if @macro_template_begin_facts.has_key?(start) ||
                        @macro_template_begin_close_owners.has_key?(close_start)
        @macro_template_begin_facts[start] = fact
        @macro_template_begin_close_owners[close_start] = start
      end
      true
    end

    private def register_macro_template_conditional_nodes!(nodes : Array(SyntaxNode)) : Bool
      parent_index = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |parent, parent_id|
        parent.children.each do |child_ref|
          child = nodes[child_ref.index.to_i32]?
          return false unless child && child.ref == child_ref
          child_index = child_ref.index.to_i32
          return false if parent_index[child_index] >= 0
          parent_index[child_index] = parent_id.to_i32
        end
      end

      nodes.each do |node|
        next unless node.kind.in?(SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless)
        return false unless node.ref.index >= 0 && node.ref.index < nodes.size &&
                            nodes[node.ref.index.to_i32]?.try(&.ref) == node.ref && node.children.size.in?(2..3)
        condition = source_node(node.children[0], nodes) || return false
        body = source_node(node.children[1], nodes) || return false
        alternate = node.children.size == 3 ? source_node(node.children[2], nodes) : nil
        return false if node.children.size == 3 && alternate.nil?
        return false unless ExpressionGrammar.macro_template_condition_kind?(condition.kind) && body.kind.macro_template_body? &&
                            (alternate.nil? || alternate.not_nil!.kind.macro_template_else?)
        return false if node.kind.macro_template_unless? &&
                        alternate.try { |branch| branch.children.first?.try { |ref| source_node(ref, nodes) }.try(&.kind.macro_template_if?) } == true

        parent = parent_index[node.ref.index.to_i32]
        is_elsif = node.kind.macro_template_if? && parent >= 0 && nodes[parent].kind.macro_template_else?
        return false if is_elsif && node.end_span
        return false unless is_elsif || node.end_span

        begin
          node.span.validate_for!(@revision)
          condition.span.validate_for!(@revision)
          body.span.validate_for!(@revision)
          alternate.try(&.span.validate_for!(@revision))
          node.end_span.try(&.validate_for!(@revision))
        rescue ArgumentError
          return false
        end
        ending = node.end_span
        word = if is_elsif
                 "elsif"
               elsif node.kind.macro_template_unless?
                 "unless"
               else
                 "if"
               end
        fact = MacroTemplateConditionalSourceFact.new(node, condition, body, alternate, word)
        return false unless fact.validates?(node, condition, body, alternate, condition.span.end_byte)
        start = node.span.start_byte.to_i32
        return false if @macro_template_conditional_facts.has_key?(start)
        @macro_template_conditional_facts[start] = fact
        if ending
          close_start = ending.not_nil!.start_byte.to_i32
          return false if @macro_template_conditional_close_owners.has_key?(close_start) ||
                          @macro_template_begin_close_owners.has_key?(close_start)
          @macro_template_conditional_close_owners[close_start] = start
        end
      end

      nodes.each do |node|
        next unless node.kind.macro_template_else?
        return false unless node.ref.index >= 0 && node.ref.index < nodes.size &&
                            nodes[node.ref.index.to_i32]?.try(&.ref) == node.ref && node.children.size == 1
        child = source_node(node.children.first, nodes) || return false
        word = child.kind.macro_template_if? ? "elsif" : "else"
        header_close_end = if word == "elsif"
                             nested = @macro_template_conditional_facts[child.span.start_byte.to_i32]?
                             return false unless nested && nested.word == "elsif"
                             nested.header_close_end
                           else
                             child.span.start_byte
                           end
        begin
          node.span.validate_for!(@revision)
          child.span.validate_for!(@revision)
        rescue ArgumentError
          return false
        end
        fact = MacroTemplateElseSourceFact.new(node, child, word, header_close_end)
        return false unless fact.validates?(node, child)
        start = node.span.start_byte.to_i32
        return false if @macro_template_else_facts.has_key?(start)
        @macro_template_else_facts[start] = fact
      end
      true
    end

    private def collect_macro_expression_spans(
      macro_node : SyntaxNode,
      nodes : Array(SyntaxNode),
      visited : Set(Int32),
    ) : Nil
      pending = [macro_node.ref.index.to_i32]
      until pending.empty?
        index = pending.pop
        next unless visited.add?(index)
        node = nodes[index]?
        next unless node && node.ref.index == index.to_i64
        node.children.each { |child| pending << child.index.to_i32 }

        expression_refs = if node.kind.macro_var?
                            node.children
                          elsif node.kind.macro_template_for?
                            node.children.size >= 2 ? [node.children[node.children.size - 2]] : [] of NodeRef
                          elsif node.kind.in?(SyntaxNodeKind::MacroParameter, SyntaxNodeKind::MacroTemplateOutput,
                                  SyntaxNodeKind::MacroTemplateExpression, SyntaxNodeKind::MacroTemplateIf,
                                  SyntaxNodeKind::MacroTemplateUnless)
                            node.children.first?.try { |ref| [ref] } || [] of NodeRef
                          else
                            [] of NodeRef
                          end
        expression_refs.each do |expression_ref|
          expression = source_node(expression_ref, nodes)
          next unless expression
          range = {expression.span.start_byte, expression.span.end_byte}
          @macro_expression_spans << range unless @macro_expression_spans.includes?(range)
        end
      end
    end

    private def scan_macro_definition!(
      revision : SourceRevision,
      cursor : LexScanCursor,
      context : LexScanContext,
      keyword : LexScanCandidate,
      macro_node : SyntaxNode,
      nodes : Array(SyntaxNode),
      open_markers : Array(Int32),
    ) : Bool
      return false unless keyword.event_kind.token? && keyword.token_kind.try(&.keyword?) == true &&
                          keyword.token_value == "macro" && keyword.finish_byte - keyword.start_byte == 5
      return false unless macro_node.span.start_byte == keyword.start_byte.to_i64 && macro_node.children.size == 2 && macro_node.end_span

      signature = source_node(macro_node.children[0], nodes)
      body = source_node(macro_node.children[1], nodes)
      return false unless signature && signature.kind.macro_signature? && body && body.kind.macro_template_body?
      return false unless signature.span.end_byte <= body.span.start_byte && macro_node.span.end_byte == macro_node.end_span.not_nil!.end_byte

      name = signature.name
      name_span = signature.name_span
      return false unless name && !name.empty? && name_span && signature.span.start_byte == name_span.not_nil!.start_byte
      name_token = consume_header_token(cursor, context, allow_newlines: true)
      return false unless name_token && name_token.event_kind.token? && name_token.token_value == name &&
                          name_token.start_byte.to_i64 == name_span.not_nil!.start_byte &&
                          name_token.finish_byte.to_i64 == name_span.not_nil!.end_byte

      opening = consume_header_token(cursor, context)
      actual_signature_end = name_token.finish_byte.to_i64
      actual_body_start = actual_signature_end
      if opening && opening.event_kind.token? && opening.token_kind.try(&.left_paren?) == true
        actual_signature_end = matching_parenthesis_end(cursor, context, opening).try(&.to_i64) || return false
        actual_body_start = actual_signature_end
      elsif opening && opening.event_kind.token? && opening.token_kind.try(&.semicolon?) == true
        actual_body_start = opening.finish_byte.to_i64
      elsif opening
        return false
      else
        separator = consume_source_candidate(cursor, context)
        return false unless separator && separator.event_kind.trivia? && separator.trivia_kind.try(&.newline?) == true
        actual_body_start = separator.finish_byte.to_i64
      end
      return false unless signature.span.end_byte == actual_signature_end && body.span.start_byte == actual_body_start

      roles, closing_actions = macro_template_control_facts(body, nodes)
      return false unless roles && closing_actions

      cursor.enter_macro_template
      actual_end = scan_macro_template!(
        revision, cursor, context, body, roles.not_nil!, closing_actions.not_nil!, open_markers,
        macro_node: macro_node
      )
      return false unless actual_end

      macro_end = macro_node.end_span.not_nil!
      actual_end.not_nil! == {macro_end.start_byte, macro_end.end_byte} && body.span.end_byte == macro_end.start_byte
    end

    private def scan_standalone_macro_template_begin!(
      revision : SourceRevision,
      cursor : LexScanCursor,
      context : LexScanContext,
      opening : LexScanCandidate,
      fact : MacroTemplateBeginSourceFact,
      nodes : Array(SyntaxNode),
      open_markers : Array(Int32),
    ) : Bool
      node = source_node(fact.node_ref, nodes) || return false
      body = source_node(fact.body_ref, nodes) || return false
      return false unless fact.valid_shape?(node, body) && opening.event_kind.token? &&
                          opening.token_kind.try(&.macro_control_open?) == true &&
                          opening.start_byte.to_i64 == fact.node_start && opening.finish_byte == opening.start_byte + 2
      return false unless record_marker(opening, LexTokenKind::MacroControlOpen, open_markers)

      first = consume_header_token(cursor, context, allow_newlines: true) || return false
      return false unless first.event_kind.token? && first.token_kind.try(&.keyword?) == true && first.token_value == "begin"

      header_close : LexScanCandidate? = nil
      while candidate = consume_source_candidate(cursor, context)
        if candidate.event_kind.trivia?
          return false unless candidate.trivia_kind.try(&.horizontal_space?) == true
          next
        end
        return false unless candidate.event_kind.token? && candidate.token_kind.try(&.macro_control_close?) == true
        header_close = candidate
        break
      end
      closing_header = header_close || return false
      return false unless closing_header.start_byte.to_i64 == fact.header_close_start &&
                          closing_header.finish_byte.to_i64 == fact.header_close_end &&
                          horizontal_source_gap?(revision, first.finish_byte, closing_header.start_byte) &&
                          record_marker(closing_header, LexTokenKind::MacroControlClose, open_markers) &&
                          @matching_closes[{opening.start_byte, opening.finish_byte}]? ==
                            {closing_header.start_byte, closing_header.finish_byte}

      ending = node.end_span || return false
      expected_end = ending.end_byte.to_i32
      cursor.enter_macro_template(expected_end, expected_end)
      cursor.push_macro_template_control(LexMacroTemplateControlKind::Begin)
      return false unless @observed_macro_template_begin_starts.add?(node.span.start_byte.to_i32)

      roles, closing_actions = macro_template_control_facts(body, nodes)
      return false unless roles && closing_actions
      end_action = MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopBegin)
      return false unless add_close_action(closing_actions.not_nil!, ending, end_action)

      actual_end = scan_macro_template!(
        revision, cursor, context, body, roles.not_nil!, closing_actions.not_nil!, open_markers,
        standalone_begin: fact
      ) || return false
      actual_end == {ending.start_byte, ending.end_byte} && body.span.end_byte == fact.end_open_start
    rescue ArgumentError
      false
    end

    private def scan_standalone_macro_template_conditional!(
      revision : SourceRevision,
      cursor : LexScanCursor,
      context : LexScanContext,
      opening : LexScanCandidate,
      fact : MacroTemplateConditionalSourceFact,
      nodes : Array(SyntaxNode),
      open_markers : Array(Int32),
    ) : Bool
      return false if fact.word == "elsif"
      node = source_node(fact.node_ref, nodes) || return false
      condition = source_node(fact.condition_ref, nodes) || return false
      body = source_node(fact.body_ref, nodes) || return false
      alternate = fact.alternate_ref.try { |ref| source_node(ref, nodes) }
      return false unless fact.validates?(node, condition, body, alternate, condition.span.end_byte) &&
                          opening.event_kind.token? && opening.token_kind.try(&.macro_control_open?) == true &&
                          opening.start_byte.to_i64 == fact.node_start && opening.finish_byte == opening.start_byte + 2
      return false unless record_marker(opening, LexTokenKind::MacroControlOpen, open_markers)

      first = consume_header_token(cursor, context, allow_newlines: true) || return false
      return false unless first.event_kind.token? && first.token_kind.try(&.keyword?) == true && first.token_value == fact.word
      marker_action = MacroTemplateControlAction.new(fact.word, MacroTemplateControlActionKind::PushIf)
      frame = MacroTemplateMarkerFrame.new(
        opening.start_byte, LexTokenKind::MacroControlOpen,
        MacroTemplateMarkerRole.new(LexTokenKind::MacroControlOpen, fact.header_close_end.to_i32, marker_action),
      ).with_first_token(first.token_kind.not_nil!, first.token_value || "", first.finish_byte)

      header_close : LexScanCandidate? = nil
      while candidate = consume_source_candidate(cursor, context)
        if candidate.event_kind.trivia?
          next
        elsif candidate.event_kind.token? && candidate.token_kind.try(&.macro_control_close?) == true &&
              candidate.start_byte.to_i64 == fact.header_close_start
          return false unless record_marker(candidate, LexTokenKind::MacroControlClose, open_markers) &&
                              valid_macro_template_conditional_header?(revision, frame, candidate)
          header_close = candidate
          break
        else
          frame = frame.with_header_content(candidate.start_byte, candidate.finish_byte)
          if candidate.event_kind.token? && candidate.token_kind.try(&.in?(LexTokenKind::MacroControlOpen,
               LexTokenKind::MacroControlClose, LexTokenKind::MacroOutputOpen, LexTokenKind::MacroOutputClose)) == true
            return false unless record_marker(candidate, candidate.token_kind.not_nil!, open_markers)
          elsif candidate.event_kind.macro_variable?
            return false unless record_macro_variable_event!(cursor, context, candidate)
          end
        end
      end
      header = header_close || return false
      return false unless header.finish_byte.to_i64 == fact.header_close_end &&
                          @matching_closes[{opening.start_byte, opening.finish_byte}]? ==
                            {header.start_byte, header.finish_byte}

      ending = node.end_span || return false
      cursor.enter_macro_template(ending.end_byte.to_i32, ending.end_byte.to_i32)
      cursor.push_macro_template_control(LexMacroTemplateControlKind::If)
      additional_roots = alternate ? [alternate.not_nil!.ref] : [] of NodeRef
      roles, closing_actions = macro_template_control_facts(body, nodes, additional_roots)
      return false unless roles && closing_actions
      return false unless add_close_action(
                            closing_actions.not_nil!, ending, MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopIf)
                          )

      actual_end = scan_macro_template!(
        revision, cursor, context, body, roles.not_nil!, closing_actions.not_nil!, open_markers,
        standalone_conditional: fact
      ) || return false
      branch_end = alternate.try(&.span.end_byte) || body.span.end_byte
      actual_end == {ending.start_byte, ending.end_byte} && branch_end == fact.end_open_start
    rescue ArgumentError
      false
    end

    private def scan_standalone_macro_template_for!(
      revision : SourceRevision,
      cursor : LexScanCursor,
      context : LexScanContext,
      opening : LexScanCandidate,
      node : SyntaxNode,
      nodes : Array(SyntaxNode),
      open_markers : Array(Int32),
    ) : Bool
      return false unless node.kind.macro_template_for? && node.span.start_byte == opening.start_byte.to_i64 &&
                          opening.event_kind.token? && opening.token_kind.try(&.macro_control_open?) == true &&
                          opening.finish_byte == opening.start_byte + 2 && node.children.size >= 3

      children = node.children.map do |child_ref|
        source_node(child_ref, nodes) || return false
      end
      body = children.last
      ending = node.end_span
      return false unless body.kind.macro_template_body? && ending &&
                          node.span.end_byte == ending.not_nil!.end_byte &&
                          node.span.start_byte <= Int32::MAX && node.span.end_byte <= Int32::MAX &&
                          ending.not_nil!.start_byte <= Int32::MAX && ending.not_nil!.end_byte <= Int32::MAX
      return false unless record_marker(opening, LexTokenKind::MacroControlOpen, open_markers)

      header = MacroTemplateForHeaderReplay.new(opening.start_byte)
      first = consume_header_token(cursor, context, allow_newlines: true) || return false
      return false unless header.consume(first)

      header_fact : MacroTemplateForSourceFact? = nil
      header_close : LexScanCandidate? = nil
      while candidate = consume_source_candidate(cursor, context)
        if header.complete?
          if candidate.event_kind.token? && candidate.token_kind.try(&.macro_control_close?) == true
            fact = header.source_fact(candidate) || return false
            return false unless fact.validates?(node, children, fact.iterable_end.to_i64) &&
                                record_macro_template_for_fact(fact) &&
                                record_marker(candidate, LexTokenKind::MacroControlClose, open_markers)
            header_fact = fact
            header_close = candidate
            break
          else
            return false unless header.observe_iterable_event(candidate)
          end
        else
          return false unless header.consume(candidate)
        end
      end

      fact = header_fact || return false
      closing_header = header_close || return false
      return false unless fact.open_start.to_i64 == opening.start_byte.to_i64 &&
                          fact.header_close_span == {closing_header.start_byte, closing_header.finish_byte} &&
                          @matching_closes[{opening.start_byte, opening.finish_byte}]? ==
                            {closing_header.start_byte, closing_header.finish_byte}

      cursor.enter_macro_template(ending.not_nil!.end_byte.to_i32, ending.not_nil!.end_byte.to_i32)
      cursor.push_macro_template_control(LexMacroTemplateControlKind::For)
      roles, closing_actions = macro_template_control_facts(body, nodes)
      return false unless roles && closing_actions &&
                          add_close_action(
                            closing_actions.not_nil!, ending.not_nil!,
                            MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopFor)
                          )

      actual_end = scan_macro_template!(
        revision, cursor, context, body, roles.not_nil!, closing_actions.not_nil!, open_markers,
        standalone_for: node
      ) || return false
      actual_end == {ending.not_nil!.start_byte, ending.not_nil!.end_byte} &&
        body.span.end_byte < ending.not_nil!.start_byte
    rescue ArgumentError
      false
    end

    private def consume_header_token(
      cursor : LexScanCursor,
      context : LexScanContext,
      allow_newlines : Bool = false,
    ) : LexScanCandidate?
      loop do
        before_candidate = cursor.checkpoint
        candidate = consume_source_candidate(cursor, context)
        return nil unless candidate
        if candidate.event_kind.trivia?
          if !allow_newlines && candidate.trivia_kind.try(&.newline?) == true
            cursor.restore(before_candidate)
            return nil
          end
          next
        end
        return candidate
      end
    end

    private def matching_parenthesis_end(
      cursor : LexScanCursor,
      context : LexScanContext,
      opening : LexScanCandidate,
    ) : Int32?
      return nil unless opening.token_kind.try(&.left_paren?) == true
      stack = [LexTokenKind::LeftParen]
      interpolation_depth = 0
      formal_start = true
      pending_splat_start : Tuple(Int32, Int32)? = nil
      pending_splat_name_span : Tuple(Int32, Int32)? = nil
      while candidate = consume_source_candidate(cursor, context)
        if candidate.event_kind.interpolation_open?
          if interpolation_depth == 0 && stack.size == 1
            pending_splat_start = nil
            pending_splat_name_span = nil
            formal_start = false
          end
          interpolation_depth += 1
          next
        elsif candidate.event_kind.interpolation_close?
          return nil if interpolation_depth == 0
          interpolation_depth -= 1
          next
        end

        if candidate.event_kind.string_open? || candidate.event_kind.regex_open?
          if interpolation_depth == 0 && stack.size == 1
            pending_splat_start = nil
            pending_splat_name_span = nil
            formal_start = false
          end
          next
        end
        next if candidate.event_kind.trivia? || candidate.event_kind.string_text? || candidate.event_kind.string_close? ||
                candidate.event_kind.regex_text? || candidate.event_kind.regex_close?
        return nil unless candidate.event_kind.token?
        kind = candidate.token_kind || return nil
        return nil if macro_marker_kind?(kind)

        at_formal_level = stack.size == 1 && interpolation_depth == 0
        signature_close = at_formal_level && kind.right_paren?
        if at_formal_level
          if star_start = pending_splat_start
            if name_span = pending_splat_name_span
              if kind.comma?
                @macro_signature_star_names[star_start] = name_span
                pending_splat_start = nil
                pending_splat_name_span = nil
                formal_start = true
              elsif signature_close
                @macro_signature_star_names[star_start] = name_span
                pending_splat_start = nil
                pending_splat_name_span = nil
              else
                pending_splat_start = nil
                pending_splat_name_span = nil
                formal_start = false
              end
            elsif ContextualNameGrammar.parameter_name?(kind, candidate.token_value || "")
              pending_splat_name_span = {candidate.start_byte, candidate.finish_byte}
              formal_start = false
            else
              pending_splat_start = nil
              pending_splat_name_span = nil
              formal_start = kind.comma?
            end
          elsif kind.comma?
            formal_start = true
          elsif formal_start && kind.star? && candidate.finish_byte - candidate.start_byte == 1
            pending_splat_start = {candidate.start_byte, candidate.finish_byte}
            pending_splat_name_span = nil
            formal_start = false
          else
            formal_start = false
          end
        end

        if kind.left_paren? || kind.left_bracket? || kind.left_brace?
          stack << kind
        elsif kind.right_paren? || kind.right_bracket? || kind.right_brace?
          expected = if kind.right_paren?
                       LexTokenKind::LeftParen
                     elsif kind.right_bracket?
                       LexTokenKind::LeftBracket
                     else
                       LexTokenKind::LeftBrace
                     end
          return nil unless stack.last? == expected
          stack.pop
          return candidate.finish_byte if stack.empty?
        end
      end
      nil
    end

    private def source_node(ref : NodeRef, nodes : Array(SyntaxNode)) : SyntaxNode?
      node = nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def macro_template_control_facts(
      body : SyntaxNode,
      nodes : Array(SyntaxNode),
      additional_roots : Array(NodeRef) = [] of NodeRef,
    ) : Tuple(Hash(Int32, MacroTemplateMarkerRole)?, Hash(Int32, MacroTemplateControlAction)?)
      return {nil, nil} unless body.kind.macro_template_body?

      parent_index = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |parent, parent_id|
        parent.children.each do |child_ref|
          child = nodes[child_ref.index.to_i32]?
          return {nil, nil} unless child && child.ref == child_ref
          parent_index[child_ref.index.to_i32] = parent_id.to_i32
        end
      end

      roles = {} of Int32 => MacroTemplateMarkerRole
      closing_actions = {} of Int32 => MacroTemplateControlAction
      pending = [body.ref.index.to_i32] of Int32
      additional_roots.each { |ref| pending << ref.index.to_i32 }
      until pending.empty?
        index = pending.pop
        node = nodes[index]?
        return {nil, nil} unless node && node.ref.index == index.to_i64
        node.children.each { |child| pending << child.index.to_i32 }

        role : MacroTemplateMarkerRole?
        close_action : MacroTemplateControlAction?
        case node.kind
        when SyntaxNodeKind::MacroTemplateOutput
          return {nil, nil} unless node.span.end_byte >= node.span.start_byte + 4
          role = MacroTemplateMarkerRole.new(LexTokenKind::MacroOutputOpen, node.span.end_byte.to_i32)
          close_action = nil
        when SyntaxNodeKind::MacroTemplateExpression
          return {nil, nil} unless node.span.end_byte >= node.span.start_byte + 4
          role = MacroTemplateMarkerRole.new(LexTokenKind::MacroControlOpen, node.span.end_byte.to_i32)
          close_action = nil
        when SyntaxNodeKind::MacroTemplateIf
          parent = parent_index[index]
          if parent >= 0 && nodes[parent].kind.macro_template_else?
            return {nil, nil} if node.end_span
            role = nil
          else
            fact = @macro_template_conditional_facts[node.span.start_byte.to_i32]?
            ending = node.end_span
            return {nil, nil} unless ending && fact && fact.word == "if"
            role = MacroTemplateMarkerRole.new(
              LexTokenKind::MacroControlOpen,
              fact.header_close_end.to_i32,
              action: MacroTemplateControlAction.new("if", MacroTemplateControlActionKind::PushIf),
            )
            close_action = MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopIf)
            return {nil, nil} unless add_close_action(closing_actions, ending.not_nil!, close_action.not_nil!)
          end
        when SyntaxNodeKind::MacroTemplateUnless
          ending = node.end_span
          fact = @macro_template_conditional_facts[node.span.start_byte.to_i32]?
          return {nil, nil} unless ending && fact && fact.word == "unless"
          role = MacroTemplateMarkerRole.new(
            LexTokenKind::MacroControlOpen,
            fact.header_close_end.to_i32,
            MacroTemplateControlAction.new("unless", MacroTemplateControlActionKind::PushIf),
          )
          close_action = MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopIf)
          return {nil, nil} unless add_close_action(closing_actions, ending.not_nil!, close_action.not_nil!)
        when SyntaxNodeKind::MacroTemplateFor
          ending = node.end_span
          return {nil, nil} unless ending
          role = MacroTemplateMarkerRole.new(
            LexTokenKind::MacroControlOpen,
            action: MacroTemplateControlAction.new("for", MacroTemplateControlActionKind::PushFor),
          )
          close_action = MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopFor)
          return {nil, nil} unless add_close_action(closing_actions, ending.not_nil!, close_action.not_nil!)
        when SyntaxNodeKind::MacroTemplateBegin
          ending = node.end_span
          return {nil, nil} unless ending
          fact = @macro_template_begin_facts[node.span.start_byte.to_i32]?
          begin_body = source_node(node.children.first, nodes) || return {nil, nil}
          return {nil, nil} unless fact && fact.valid_shape?(node, begin_body)
          role = MacroTemplateMarkerRole.new(
            LexTokenKind::MacroControlOpen,
            fact.header_close_end.to_i32,
            MacroTemplateControlAction.new("begin", MacroTemplateControlActionKind::PushBegin),
          )
          close_action = MacroTemplateControlAction.new("end", MacroTemplateControlActionKind::PopBegin)
          return {nil, nil} unless add_close_action(closing_actions, ending.not_nil!, close_action.not_nil!)
        when SyntaxNodeKind::MacroTemplateElse
          alternate = node.children.first?.try { |ref| source_node(ref, nodes) }
          return {nil, nil} unless alternate
          fact = @macro_template_else_facts[node.span.start_byte.to_i32]?
          return {nil, nil} unless fact && fact.validates?(node, alternate.not_nil!)
          word = fact.word
          close_finish = if word == "elsif"
                           conditional = @macro_template_conditional_facts[alternate.not_nil!.span.start_byte.to_i32]?
                           return {nil, nil} unless conditional
                           conditional.header_close_end.to_i32
                         else
                           fact.header_close_end.to_i32
                         end
          role = MacroTemplateMarkerRole.new(
            LexTokenKind::MacroControlOpen,
            close_finish,
            action: MacroTemplateControlAction.new(word, MacroTemplateControlActionKind::NextIf),
          )
          close_action = nil
        else
          role = nil
          close_action = nil
        end

        if marker_role = role
          start = node.span.start_byte
          return {nil, nil} unless start >= 0 && start <= Int32::MAX && !roles.has_key?(start.to_i32)
          roles[start.to_i32] = marker_role
        end
      end

      {roles, closing_actions}
    end

    private def add_close_action(
      actions : Hash(Int32, MacroTemplateControlAction),
      span : SourceSpan,
      action : MacroTemplateControlAction,
    ) : Bool
      return false unless span.start_byte >= 0 && span.end_byte == span.start_byte + 2 && span.start_byte <= Int32::MAX
      return false if actions.has_key?(span.start_byte.to_i32)
      actions[span.start_byte.to_i32] = action
      true
    end

    private def scan_macro_template!(
      revision : SourceRevision,
      cursor : LexScanCursor,
      context : LexScanContext,
      body : SyntaxNode,
      roles : Hash(Int32, MacroTemplateMarkerRole),
      closing_actions : Hash(Int32, MacroTemplateControlAction),
      open_markers : Array(Int32),
      macro_node : SyntaxNode? = nil,
      standalone_begin : MacroTemplateBeginSourceFact? = nil,
      standalone_conditional : MacroTemplateConditionalSourceFact? = nil,
      standalone_for : SyntaxNode? = nil,
    ) : Tuple(Int64, Int64)?
      frames = [] of MacroTemplateMarkerFrame
      seen_roles = Set(Int32).new
      seen_closes = Set(Int32).new
      header_replays = {} of Int32 => MacroTemplateForHeaderReplay

      while candidate = consume_source_candidate(cursor, context)
        unless candidate.event_kind.trivia?
          frames.each_with_index do |active, active_index|
            action = active.role.action
            next unless action && action.word.in?("if", "unless", "elsif") && active.first_token_kind
            fact = @macro_template_conditional_facts[active.open_start]?
            next unless fact
            at_header_close = candidate.event_kind.token? &&
                              candidate.token_kind.try(&.macro_control_close?) == true &&
                              candidate.start_byte.to_i64 == fact.header_close_start
            next if at_header_close
            frames[active_index] = active.with_header_content(candidate.start_byte, candidate.finish_byte)
          end
        end

        if frame = frames.last?
          if header = header_replays[frame.open_start]?
            if header.complete?
              if candidate.event_kind.token? && candidate.token_kind.try(&.macro_control_close?) == true
                fact = header.source_fact(candidate) || return nil
                return nil unless record_macro_template_for_fact(fact)
                header_replays.delete(frame.open_start)
              else
                return nil unless header.observe_iterable_event(candidate)
              end
            else
              return nil unless header.consume(candidate)
            end
          end
        end

        case candidate.event_kind
        when .macro_template_text?
          return nil unless frames.empty?
        when .macro_template_end?
          state = cursor.checkpoint.macro_template_state
          macro_end = macro_node.try(&.end_span)
          return nil unless frames.empty? && state && state.controls_empty? &&
                            cursor.checkpoint.macro_frames.empty? && seen_roles.size == roles.size &&
                            seen_closes.size == closing_actions.size && header_replays.empty? &&
                            standalone_begin.nil? && standalone_conditional.nil? && standalone_for.nil? && macro_node && macro_end &&
                            candidate.start_byte.to_i64 == body.span.end_byte &&
                            candidate.finish_byte.to_i64 == macro_end.not_nil!.end_byte
          cursor.leave_macro_template
          return {candidate.start_byte.to_i64, candidate.finish_byte.to_i64}
        when .token?
          kind = candidate.token_kind || return nil
          if macro_marker_kind?(kind)
            return nil unless record_marker(candidate, kind, open_markers)
            if kind.macro_control_open? || kind.macro_output_open?
              role = roles[candidate.start_byte]?
              if role
                return nil unless role.open_kind == kind && seen_roles.add?(candidate.start_byte)
              elsif kind.macro_output_open?
                return nil
              else
                # A control `end` has no dedicated AST node. Its closing
                # marker is identified by the exact end_span on its owner.
                role = MacroTemplateMarkerRole.new(kind)
              end
              frames << MacroTemplateMarkerFrame.new(candidate.start_byte, kind, role)
            else
              frame = frames.pop? || return nil
              return nil unless matching_macro_marker_kinds?(frame.open_kind, kind)
              if expected_finish = frame.role.close_finish
                return nil unless candidate.finish_byte == expected_finish
              end
              applied_action : MacroTemplateControlAction? = nil
              if action = frame.role.action
                return nil unless valid_control_word?(frame, action.word)
                if action.kind.push_begin?
                  return nil unless valid_macro_template_begin_header?(revision, frame, candidate)
                  return nil unless @observed_macro_template_begin_starts.add?(frame.open_start)
                elsif action.kind.push_if? || (action.kind.next_if? && action.word == "elsif")
                  return nil unless valid_macro_template_conditional_header?(revision, frame, candidate)
                elsif action.kind.next_if?
                  return nil unless valid_macro_template_else_header?(revision, frame, candidate)
                end
                applied_action = action
                return nil unless apply_control_action(cursor, action)
              elsif closing_actions.has_key?(candidate.start_byte)
                action = closing_actions[candidate.start_byte]
                return nil unless valid_control_word?(frame, action.word) && seen_closes.add?(candidate.start_byte)
                if action.kind.pop_begin?
                  return nil unless valid_macro_template_begin_end?(revision, frame, candidate)
                elsif action.kind.pop_if?
                  return nil unless valid_macro_template_conditional_end?(revision, frame, candidate)
                end
                applied_action = action
                return nil unless apply_control_action(cursor, action)
              elsif frame.role.close_finish.nil?
                return nil
              end

              if fact = standalone_begin
                if candidate.start_byte.to_i64 == fact.end_close_start
                  return nil unless candidate.finish_byte.to_i64 == fact.end_close_end &&
                                    frame.open_start.to_i64 == fact.end_open_start &&
                                    applied_action.try(&.kind.pop_begin?) == true && frames.empty? &&
                                    seen_roles.size == roles.size && seen_closes.size == closing_actions.size &&
                                    header_replays.empty?
                  state = cursor.checkpoint.macro_template_state || return nil
                  return nil unless state.controls_empty? && frame.open_start.to_i64 == fact.end_open_start &&
                                    @matching_closes[{fact.end_open_start.to_i32, fact.end_open_start.to_i32 + 2}]? ==
                                      {candidate.start_byte, candidate.finish_byte}
                  close_span = SourceSpan.new(revision, candidate.start_byte.to_i64, candidate.finish_byte.to_i64)
                  cursor.leave_macro_template_control(close_span)
                  return {candidate.start_byte.to_i64, candidate.finish_byte.to_i64}
                end
              end
              if fact = standalone_conditional
                if candidate.start_byte.to_i64 == fact.end_close_start
                  end_open_start = fact.end_open_start || return nil
                  return nil unless candidate.finish_byte.to_i64 == fact.end_close_end &&
                                    frame.open_start.to_i64 == end_open_start &&
                                    applied_action.try(&.kind.pop_if?) == true && frames.empty? &&
                                    seen_roles.size == roles.size && seen_closes.size == closing_actions.size &&
                                    header_replays.empty?
                  state = cursor.checkpoint.macro_template_state || return nil
                  return nil unless state.controls_empty? && frame.open_start.to_i64 == end_open_start &&
                                    @matching_closes[{end_open_start.to_i32, end_open_start.to_i32 + 2}]? ==
                                      {candidate.start_byte, candidate.finish_byte}
                  close_span = SourceSpan.new(revision, candidate.start_byte.to_i64, candidate.finish_byte.to_i64)
                  cursor.leave_macro_template_control(close_span)
                  return {candidate.start_byte.to_i64, candidate.finish_byte.to_i64}
                end
              end
              if for_node = standalone_for
                ending = for_node.end_span || return nil
                if candidate.start_byte.to_i64 == ending.start_byte
                  return nil unless candidate.finish_byte.to_i64 == ending.end_byte &&
                                    body.span.end_byte == frame.open_start.to_i64 &&
                                    applied_action.try(&.kind.pop_for?) == true && frames.empty? &&
                                    seen_roles.size == roles.size && seen_closes.size == closing_actions.size &&
                                    header_replays.empty? &&
                                    @matching_closes[{frame.open_start, frame.open_start + 2}]? ==
                                      {candidate.start_byte, candidate.finish_byte}
                  state = cursor.checkpoint.macro_template_state || return nil
                  return nil unless state.controls_empty?
                  close_span = SourceSpan.new(revision, candidate.start_byte.to_i64, candidate.finish_byte.to_i64)
                  cursor.leave_macro_template_control(close_span)
                  return {candidate.start_byte.to_i64, candidate.finish_byte.to_i64}
                end
              end
            end
          elsif frame = frames.last?
            if frame.open_kind.macro_control_open? && frame.first_token_kind.nil?
              token_value = candidate.token_value || ""
              frames[-1] = frame.with_first_token(kind, token_value, candidate.finish_byte)
              if kind.keyword? && token_value == "for"
                header = MacroTemplateForHeaderReplay.new(frame.open_start)
                return nil unless header.consume(candidate)
                header_replays[frame.open_start] = header
              end
            end
          end
        when .macro_variable?
          return nil unless record_macro_variable_event!(cursor, context, candidate)
        when .trivia?
          nil
        when .string_open?, .string_text?, .interpolation_open?, .interpolation_close?, .string_close?,
             .regex_open?, .regex_text?, .regex_close?
          return nil if frames.empty?
        else
          return nil
        end
      end
      nil
    end

    private def valid_macro_template_begin_header?(
      revision : SourceRevision,
      frame : MacroTemplateMarkerFrame,
      close_candidate : LexScanCandidate,
    ) : Bool
      fact = @macro_template_begin_facts[frame.open_start]?
      return false unless fact
      finish = frame.first_token_finish_byte
      return false unless finish
      matching_close = @matching_closes[{frame.open_start, frame.open_start + 2}]?
      return false unless matching_close == {close_candidate.start_byte, close_candidate.finish_byte}
      return false unless frame.first_token_kind.try(&.keyword?) == true &&
                          frame.first_token_value == "begin" &&
                          frame.open_start.to_i64 == fact.node_start &&
                          close_candidate.start_byte.to_i64 == fact.header_close_start &&
                          close_candidate.finish_byte.to_i64 == fact.header_close_end &&
                          close_candidate.finish_byte.to_i64 == fact.body_start &&
                          horizontal_source_gap?(revision, finish, close_candidate.start_byte)
      true
    end

    private def valid_macro_template_begin_end?(
      revision : SourceRevision,
      frame : MacroTemplateMarkerFrame,
      close_candidate : LexScanCandidate,
    ) : Bool
      owner = @macro_template_begin_close_owners[close_candidate.start_byte]?
      fact = owner.try { |start| @macro_template_begin_facts[start]? }
      return false unless fact
      finish = frame.first_token_finish_byte
      return false unless finish
      return false unless frame.first_token_kind.try(&.keyword?) == true &&
                          frame.first_token_value == "end" &&
                          frame.open_start.to_i64 == fact.end_open_start &&
                          close_candidate.start_byte.to_i64 == fact.end_close_start &&
                          close_candidate.finish_byte.to_i64 == fact.end_close_end &&
                          horizontal_source_gap?(revision, finish, close_candidate.start_byte) &&
                          @matching_closes[{frame.open_start, frame.open_start + 2}]? ==
                            {close_candidate.start_byte, close_candidate.finish_byte}
      existing = @macro_template_begin_end_openers[fact.end_open_start.to_i32]?
      return false if existing
      @macro_template_begin_end_openers[fact.end_open_start.to_i32] = fact.node_start.to_i32
      true
    end

    private def valid_macro_template_conditional_header?(
      revision : SourceRevision,
      frame : MacroTemplateMarkerFrame,
      close_candidate : LexScanCandidate,
    ) : Bool
      fact = @macro_template_conditional_facts[frame.open_start]?
      return false unless fact
      keyword_end = frame.first_token_finish_byte
      content_start = frame.header_content_start_byte
      content_end = frame.header_content_end_byte
      return false unless keyword_end && content_start && content_end
      return false unless frame.first_token_kind.try(&.keyword?) == true && frame.first_token_value == fact.word &&
                          frame.open_start.to_i64 == fact.node_start && content_start.to_i64 == fact.condition_start &&
                          close_candidate.start_byte.to_i64 == fact.header_close_start &&
                          close_candidate.finish_byte.to_i64 == fact.header_close_end &&
                          template_header_gap?(revision, keyword_end.to_i64, content_start.to_i64) &&
                          template_header_gap?(revision, content_end.to_i64, close_candidate.start_byte.to_i64) &&
                          @matching_closes[{frame.open_start, frame.open_start + 2}]? ==
                            {close_candidate.start_byte, close_candidate.finish_byte}
      existing = @macro_template_conditional_replay_ends[frame.open_start]?
      return false if existing
      if fact.word == "elsif"
        alternate = @macro_template_else_facts[frame.open_start]?
        return false unless alternate && alternate.word == "elsif" &&
                            @observed_macro_template_else_starts.add?(frame.open_start)
      end
      @macro_template_conditional_replay_ends[frame.open_start] = content_end.to_i64
      true
    end

    private def valid_macro_template_else_header?(
      revision : SourceRevision,
      frame : MacroTemplateMarkerFrame,
      close_candidate : LexScanCandidate,
    ) : Bool
      fact = @macro_template_else_facts[frame.open_start]?
      return false unless fact && fact.word == "else"
      keyword_end = frame.first_token_finish_byte
      return false unless keyword_end && frame.first_token_kind.try(&.keyword?) == true &&
                          frame.first_token_value == "else" && frame.open_start.to_i64 == fact.node_start &&
                          close_candidate.start_byte.to_i64 == fact.header_close_start &&
                          close_candidate.finish_byte.to_i64 == fact.header_close_end &&
                          template_header_gap?(revision, keyword_end.to_i64, close_candidate.start_byte.to_i64) &&
                          @matching_closes[{frame.open_start, frame.open_start + 2}]? ==
                            {close_candidate.start_byte, close_candidate.finish_byte}
      @observed_macro_template_else_starts.add?(frame.open_start) == true
    end

    private def valid_macro_template_conditional_end?(
      revision : SourceRevision,
      frame : MacroTemplateMarkerFrame,
      close_candidate : LexScanCandidate,
    ) : Bool
      owner = @macro_template_conditional_close_owners[close_candidate.start_byte]?
      fact = owner.try { |start| @macro_template_conditional_facts[start]? }
      return false unless fact && fact.word != "elsif"
      keyword_end = frame.first_token_finish_byte
      return false unless keyword_end && frame.first_token_kind.try(&.keyword?) == true &&
                          frame.first_token_value == "end" && frame.open_start.to_i64 == fact.end_open_start &&
                          close_candidate.start_byte.to_i64 == fact.end_close_start &&
                          close_candidate.finish_byte.to_i64 == fact.end_close_end &&
                          template_header_gap?(revision, keyword_end.to_i64, close_candidate.start_byte.to_i64) &&
                          @matching_closes[{frame.open_start, frame.open_start + 2}]? ==
                            {close_candidate.start_byte, close_candidate.finish_byte}
      return false if @macro_template_conditional_end_openers.has_key?(frame.open_start)
      @macro_template_conditional_end_openers[frame.open_start] = owner.not_nil!
      true
    end

    private def template_header_gap?(revision : SourceRevision, start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || end_byte < start_byte || end_byte > revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = revision.byte_at(cursor)
        if byte.in?(0x20_u8, 0x09_u8)
          cursor += 1
        elsif byte == 0x5c_u8 && cursor + 1 < end_byte && revision.byte_at(cursor + 1) == 0x0a_u8
          cursor += 2
        elsif byte == 0x5c_u8 && cursor + 2 < end_byte && revision.byte_at(cursor + 1) == 0x0d_u8 &&
              revision.byte_at(cursor + 2) == 0x0a_u8
          cursor += 3
        else
          return false
        end
      end
      true
    end

    private def horizontal_source_gap?(revision : SourceRevision, start_byte : Int32, end_byte : Int32) : Bool
      return false if start_byte > end_byte
      cursor = start_byte.to_i64
      finish = end_byte.to_i64
      while cursor < finish
        return false unless revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def record_macro_template_for_fact(fact : MacroTemplateForSourceFact) : Bool
      return false if @macro_template_for_facts.has_key?(fact.open_start)
      fact.variables.each do |variable|
        return false if @macro_template_for_variables.has_key?({variable.start_byte, variable.end_byte})
      end
      @macro_template_for_facts[fact.open_start] = fact
      fact.variables.each do |variable|
        @macro_template_for_variables[{variable.start_byte, variable.end_byte}] = variable
      end
      true
    end

    private def record_macro_variable_event!(
      cursor : LexScanCursor,
      context : LexScanContext,
      candidate : LexScanCandidate,
    ) : Bool
      name = candidate.token_value
      return false unless name && !name.empty? && candidate.start_byte >= 0

      name_start = candidate.start_byte + 1
      name_end = name_start + name.not_nil!.bytesize
      return false unless candidate.finish_byte == name_end || candidate.finish_byte == name_end + 1

      if candidate.finish_byte == name_end
        fact = MacroVariableSourceFact.new(
          name.not_nil!, candidate.start_byte, candidate.finish_byte,
          name_start, name_end, nil, nil, [] of Tuple(Int32, Int32)
        )
        return record_macro_variable_fact(fact)
      end

      open_span = {name_end, candidate.finish_byte}
      return false unless open_span[1] == open_span[0] + 1
      begin
        cursor.push_macro_template_variable(candidate.finish_byte - 1)
      rescue ArgumentError
        return false
      end

      replay = scan_macro_variable_index!(cursor, context)
      return false unless replay
      close_span, commas = replay.not_nil!
      fact = MacroVariableSourceFact.new(
        name.not_nil!, candidate.start_byte, close_span[1],
        name_start, name_end, open_span, close_span, commas
      )
      record_macro_variable_fact(fact)
    end

    private def record_macro_variable_fact(fact : MacroVariableSourceFact) : Bool
      previous = @macro_variables.last?
      return false if previous && previous.event_start >= fact.event_start
      @macro_variables << fact
      true
    end

    # Replays only the source inside an already scanner-emitted indexed
    # Variable frame. The shared cursor owns nested delimiters and the
    # auto-popped close; multiplicative token admission is scoped to this
    # frame. Commas are recorded only at delimiter depth zero and outside
    # nested string interpolation, then classified against child spans so a
    # command-call comma remains owned by its expression.
    private def scan_macro_variable_index!(
      cursor : LexScanCursor,
      context : LexScanContext,
    ) : Tuple(Tuple(Int32, Int32), Array(Tuple(Int32, Int32)))?
      commas = [] of Tuple(Int32, Int32)
      interpolation_depth = 0

      loop do
        before = cursor.checkpoint
        frame = before.macro_frames.top?
        return nil unless frame && frame.kind.variable?

        candidate = consume_source_candidate(cursor, context.with_multiplicative_tokens) || return nil
        case candidate.event_kind
        when .interpolation_open?
          interpolation_depth += 1
        when .interpolation_close?
          return nil if interpolation_depth == 0
          interpolation_depth -= 1
        when .token?
          kind = candidate.token_kind || return nil
          if kind.right_brace? && frame.delimiters_empty? && interpolation_depth == 0
            return { {candidate.start_byte, candidate.finish_byte}, commas }
          end
          if kind.comma? && frame.delimiters_empty? && interpolation_depth == 0
            commas << {candidate.start_byte, candidate.finish_byte}
          end
        when .trivia?, .string_open?, .string_text?, .string_close?, .regex_open?, .regex_text?, .regex_close?
          nil
        else
          return nil
        end
      end
    end

    private def valid_control_word?(frame : MacroTemplateMarkerFrame, word : String) : Bool
      frame.first_token_kind.try(&.keyword?) == true && frame.first_token_value == word
    end

    private def apply_control_action(cursor : LexScanCursor, action : MacroTemplateControlAction) : Bool
      case action.kind
      when .push_if?
        cursor.push_macro_template_control(LexMacroTemplateControlKind::If)
      when .push_for?
        cursor.push_macro_template_control(LexMacroTemplateControlKind::For)
      when .next_if?
        cursor.next_macro_template_arm(LexMacroTemplateControlKind::If)
      when .pop_if?
        cursor.pop_macro_template_control(LexMacroTemplateControlKind::If)
      when .pop_for?
        cursor.pop_macro_template_control(LexMacroTemplateControlKind::For)
      when .push_begin?
        cursor.push_macro_template_control(LexMacroTemplateControlKind::Begin)
      when .pop_begin?
        cursor.pop_macro_template_control(LexMacroTemplateControlKind::Begin)
      end
      true
    rescue ArgumentError
      false
    end

    def complete? : Bool
      @complete
    end

    def valid_macro_template_begin_source?(node : SyntaxNode, body : SyntaxNode) : Bool
      return false unless @complete && node.kind.macro_template_begin? &&
                          node.span.start_byte >= 0 && node.span.start_byte <= Int32::MAX &&
                          body.span.start_byte >= 0 && body.span.start_byte <= Int32::MAX
      fact = @macro_template_begin_facts[node.span.start_byte.to_i32]?
      return false unless fact && fact.valid_shape?(node, body)
      return false unless @observed_macro_template_begin_starts.includes?(node.span.start_byte.to_i32) &&
                          @macro_template_begin_end_openers[fact.end_open_start.to_i32]? == node.span.start_byte.to_i32

      matching_macro_pair?(
        node.span.start_byte,
        node.span.start_byte + 2,
        fact.header_close_start,
        fact.header_close_end,
        LexTokenKind::MacroControlOpen,
        LexTokenKind::MacroControlClose,
      ) && matching_macro_pair?(
        fact.end_open_start,
        fact.end_open_start + 2,
        fact.end_close_start,
        fact.end_close_end,
        LexTokenKind::MacroControlOpen,
        LexTokenKind::MacroControlClose,
      )
    end

    # Source ranges for the macro declarations authenticated by the ordinary
    # source scan. Consumers use these only as opaque literal atoms; the
    # scanner still owns macro header and template framing.
    def macro_definition_ranges : Array(Tuple(Int64, Int64))
      @complete ? @macro_definition_spans.dup : [] of Tuple(Int64, Int64)
    end

    # Complete, source-authenticated opaque macro/template wrappers. Nested
    # wrappers are represented by their outer owner; crossing or duplicate
    # ranges make the whole index incomplete instead of hiding source bytes.
    def macro_template_ranges : Array(Tuple(Int64, Int64))
      @complete ? @macro_template_spans.dup : [] of Tuple(Int64, Int64)
    end

    # Ordinary expressions admitted by the macro wrapper nodes. These become
    # child lexical scopes of the opaque template wrapper atom.
    def macro_expression_ranges : Array(Tuple(Int64, Int64))
      @complete ? @macro_expression_spans.dup : [] of Tuple(Int64, Int64)
    end

    private def authenticated_macro_template_ranges : Array(Tuple(Int64, Int64))?
      ranges = @macro_definition_spans.dup
      @macro_template_for_spans.each do |range|
        start_byte, end_byte = range
        return nil unless start_byte >= 0 && start_byte <= Int32::MAX && end_byte > start_byte &&
                          end_byte <= Int32::MAX && @macro_template_for_facts.has_key?(start_byte.to_i32)
        ranges << range
      end
      @macro_template_begin_facts.each_value do |fact|
        ranges << {fact.node_start, fact.node_end}
      end
      @macro_template_conditional_facts.each_value do |fact|
        ranges << {fact.node_start, fact.node_end} unless fact.word == "elsif"
      end
      ranges.sort_by! { |range| {range[0], -range[1]} }

      outermost = [] of Tuple(Int64, Int64)
      nesting = [] of Tuple(Int64, Int64)
      ranges.each do |range|
        start_byte, end_byte = range
        return nil unless start_byte >= 0 && end_byte > start_byte

        while parent = nesting.last?
          if start_byte >= parent[1]
            nesting.pop
          else
            break
          end
        end

        if parent = nesting.last?
          # Proper containment is required. Equal starts/ends and partial
          # overlaps can otherwise make one candidate silently hide another.
          return nil unless start_byte > parent[0] && end_byte < parent[1]
        else
          outermost << range
        end
        nesting << range
      end
      outermost
    end

    def token_at(start_byte : Int64, end_byte : Int64) : LexTokenKind?
      return nil unless @complete && start_byte >= 0 && end_byte > start_byte
      return nil if start_byte > Int32::MAX || end_byte > Int32::MAX

      @marker_kinds[{start_byte.to_i32, end_byte.to_i32}]?
    end

    # Macro declarations are opaque atoms in ordinary code-token facts. Bind
    # each exact single-star span to its full scanner-emitted name token so a
    # forged source span cannot borrow only a prefix of a longer identifier.
    def signature_star_token_at?(
      start_byte : Int64,
      end_byte : Int64,
      name_start_byte : Int64,
      name_end_byte : Int64,
    ) : Bool
      return false unless @complete && start_byte >= 0 && end_byte > start_byte &&
                          name_start_byte >= 0 && name_end_byte > name_start_byte
      return false if start_byte > Int32::MAX || end_byte > Int32::MAX ||
                      name_start_byte > Int32::MAX || name_end_byte > Int32::MAX

      @macro_signature_star_names[{start_byte.to_i32, end_byte.to_i32}]? ==
        {name_start_byte.to_i32, name_end_byte.to_i32}
    end

    def valid_macro_variable_source?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless @complete && node.kind.macro_var? && node.span.start_byte >= 0 &&
                          node.span.start_byte <= Int32::MAX && node.children.size == children.size

      fact = macro_variable_fact_at(node.span.start_byte.to_i32)
      fact.try(&.validates?(@revision, node, children)) == true
    end

    def valid_macro_template_for_variable_source?(node : SyntaxNode) : Bool
      return false unless @complete && node.kind.macro_template_for_variable? &&
                          node.span.start_byte >= 0 && node.span.end_byte > node.span.start_byte &&
                          node.span.end_byte <= Int32::MAX
      fact = @macro_template_for_variables[{node.span.start_byte.to_i32, node.span.end_byte.to_i32}]?
      fact.try(&.validates?(node)) == true
    end

    def valid_macro_template_for_source?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      iterable_consumed_end : Int64?,
    ) : Bool
      return false unless @complete && node.kind.macro_template_for? && node.span.start_byte >= 0 &&
                          node.span.start_byte <= Int32::MAX && node.children.size == children.size
      fact = @macro_template_for_facts[node.span.start_byte.to_i32]?
      fact.try { |source_fact| source_fact.validates?(node, children, iterable_consumed_end) } == true
    end

    def valid_macro_template_conditional_source?(
      node : SyntaxNode,
      condition : SyntaxNode,
      body : SyntaxNode,
      alternate : SyntaxNode?,
      condition_consumed_end : Int64?,
    ) : Bool
      return false unless @complete && node.kind.in?(SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless) &&
                          node.span.start_byte >= 0 && node.span.start_byte <= Int32::MAX
      fact = @macro_template_conditional_facts[node.span.start_byte.to_i32]?
      return false unless fact && fact.validates?(node, condition, body, alternate, condition_consumed_end) &&
                          @macro_template_conditional_replay_ends[node.span.start_byte.to_i32]? == condition_consumed_end

      if fact.word == "elsif"
        else_fact = @macro_template_else_facts[node.span.start_byte.to_i32]?
        return false unless else_fact && else_fact.word == "elsif" &&
                            @observed_macro_template_else_starts.includes?(node.span.start_byte.to_i32)
      else
        ending = node.end_span || return false
        return false unless @macro_template_conditional_end_openers[fact.end_open_start.not_nil!.to_i32]? ==
                              node.span.start_byte.to_i32 &&
                            matching_macro_pair?(
                              node.span.start_byte,
                              node.span.start_byte + 2,
                              fact.header_close_start,
                              fact.header_close_end,
                              LexTokenKind::MacroControlOpen,
                              LexTokenKind::MacroControlClose,
                            ) && matching_macro_pair?(
                              fact.end_open_start.not_nil!,
                              fact.end_open_start.not_nil! + 2,
                              ending.start_byte,
                              ending.end_byte,
                              LexTokenKind::MacroControlOpen,
                              LexTokenKind::MacroControlClose,
                            )
      end
      true
    end

    def valid_macro_template_else_source?(node : SyntaxNode, child : SyntaxNode, nodes : Array(SyntaxNode)) : Bool
      return false unless @complete && node.kind.macro_template_else? && node.span.start_byte >= 0 &&
                          node.span.start_byte <= Int32::MAX
      fact = @macro_template_else_facts[node.span.start_byte.to_i32]?
      return false unless fact && fact.validates?(node, child)
      if fact.word == "elsif"
        condition = child.children[0]?.try { |ref| source_node(ref, nodes) }
        body = child.children[1]?.try { |ref| source_node(ref, nodes) }
        alternate = child.children[2]?.try { |ref| source_node(ref, nodes) }
        consumed_end = @macro_template_conditional_replay_ends[child.span.start_byte.to_i32]?
        return false unless condition && body && valid_macro_template_conditional_source?(child, condition, body, alternate, consumed_end)
      else
        return false unless @observed_macro_template_else_starts.includes?(node.span.start_byte.to_i32)
      end
      matching_macro_pair?(
        node.span.start_byte,
        node.span.start_byte + 2,
        fact.header_close_start,
        fact.header_close_end,
        LexTokenKind::MacroControlOpen,
        LexTokenKind::MacroControlClose,
      )
    end

    def contains_macro_variable?(start_byte : Int64, end_byte : Int64) : Bool
      return true unless @complete
      return false unless start_byte < end_byte

      low = 0
      high = @macro_variables.size
      while low < high
        middle = low + (high - low) // 2
        if @macro_variables[middle].event_start.to_i64 < start_byte
          low = middle + 1
        else
          high = middle
        end
      end

      if fact = @macro_variables[low]?
        return true if fact.overlaps?(start_byte, end_byte)
      end
      if low > 0
        fact = @macro_variables[low - 1]
        return true if fact.overlaps?(start_byte, end_byte)
      end
      false
    end

    private def macro_variable_fact_at(start_byte : Int32) : MacroVariableSourceFact?
      low = 0
      high = @macro_variables.size
      while low < high
        middle = low + (high - low) // 2
        current = @macro_variables[middle].event_start
        if current < start_byte
          low = middle + 1
        else
          high = middle
        end
      end
      fact = @macro_variables[low]?
      fact if fact && fact.event_start == start_byte
    end

    def matching_macro_pair?(
      open_start : Int64,
      open_end : Int64,
      close_start : Int64,
      close_end : Int64,
      open_kind : LexTokenKind,
      close_kind : LexTokenKind,
    ) : Bool
      return false unless @complete && open_start >= 0 && close_start >= 0 &&
                          open_start <= Int32::MAX && open_end <= Int32::MAX &&
                          close_start <= Int32::MAX && close_end <= Int32::MAX

      open_key = {open_start.to_i32, open_end.to_i32}
      close_key = {close_start.to_i32, close_end.to_i32}
      @marker_kinds[open_key]? == open_kind && @marker_kinds[close_key]? == close_kind &&
        @matching_closes[open_key]? == close_key
    end

    # Returns the innermost scanner-authenticated macro pair whose body fully
    # contains the requested span. Incomplete scans authorize no enclosure
    # result; callers must inspect complete? before treating nil as "outside".
    def enclosing_macro_interval(start_byte : Int64, end_byte : Int64) : MacroMarkerSourceInterval?
      return nil unless @complete && start_byte >= 0 && end_byte >= start_byte &&
                        start_byte <= Int32::MAX && end_byte <= Int32::MAX

      low = 0
      high = @opening_spans.size
      while low < high
        middle = low + (high - low) // 2
        if @opening_spans[middle][0] < start_byte
          low = middle + 1
        else
          high = middle
        end
      end

      opening_index = low - 1
      return nil if opening_index < 0

      # A span beginning inside an opener token is not part of that macro's
      # body. A containing outer macro may still own it.
      if @opening_spans[opening_index][1].to_i64 > start_byte
        opening_index = @opening_parent_indices[opening_index]
      end
      return nil if opening_index < 0

      if closing_start = close_start_at(opening_index)
        return macro_interval_at(opening_index) if closing_start.to_i64 >= end_byte
      end

      # Ancestors close in strictly increasing source order. Binary lifting
      # skips completed sibling/inner intervals without a per-node scan of all
      # marker pairs or a depth-proportional parent walk.
      (@opening_ancestor_jumps.size - 1).downto(0) do |level|
        ancestor_index = @opening_ancestor_jumps[level][opening_index]
        next if ancestor_index < 0
        ancestor_close_start = close_start_at(ancestor_index)
        next unless ancestor_close_start && ancestor_close_start.to_i64 < end_byte

        opening_index = ancestor_index
      end

      enclosing_index = @opening_parent_indices[opening_index]
      return nil if enclosing_index < 0
      enclosing_close_start = close_start_at(enclosing_index)
      return nil unless enclosing_close_start && enclosing_close_start.to_i64 >= end_byte

      macro_interval_at(enclosing_index)
    end

    def contains_marker?(start_byte : Int64, end_byte : Int64) : Bool
      return true unless @complete
      return false unless start_byte < end_byte

      low = 0
      high = @marker_spans.size
      while low < high
        middle = low + (high - low) // 2
        if @marker_spans[middle][0] < start_byte
          low = middle + 1
        else
          high = middle
        end
      end

      low < @marker_spans.size && @marker_spans[low][0] < end_byte
    end

    private def macro_marker_kind?(kind : LexTokenKind) : Bool
      kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose,
        LexTokenKind::MacroOutputOpen, LexTokenKind::MacroOutputClose)
    end

    # Exact raw absence is a necessary-condition proof only: a typed macro
    # opener cannot exist unless one of these byte pairs occurs in the source.
    # Presence never authenticates a token; it falls through to the typed
    # scanner pass below.
    private def macro_opener_bytes_absent?(bytes : Bytes) : Bool
      cursor = 0
      while cursor + 1 < bytes.size
        next_byte = bytes[cursor + 1]
        return false if bytes[cursor] == 0x7b_u8 &&
                        (next_byte == 0x7b_u8 || next_byte == 0x25_u8)

        cursor += 1
      end
      true
    end

    private def matching_macro_marker_kinds?(open_kind : LexTokenKind, close_kind : LexTokenKind) : Bool
      (open_kind.macro_control_open? && close_kind.macro_control_close?) ||
        (open_kind.macro_output_open? && close_kind.macro_output_close?)
    end

    private def close_start_at(opening_index : Int32) : Int32?
      opening_span = @opening_spans[opening_index]?
      close_span = opening_span.try { |span| @matching_closes[span]? }
      close_span.try { |span| span[0] }
    end

    private def macro_interval_at(opening_index : Int32) : MacroMarkerSourceInterval?
      opening_span = @opening_spans[opening_index]?
      close_span = opening_span.try { |span| @matching_closes[span]? }
      open_kind = opening_span.try { |span| @marker_kinds[span]? }
      close_kind = close_span.try { |span| @marker_kinds[span]? }
      return nil unless opening_span && close_span && open_kind && close_kind

      MacroMarkerSourceInterval.new(
        open_kind,
        opening_span[0].to_i64,
        opening_span[1].to_i64,
        close_kind,
        close_span[0].to_i64,
        close_span[1].to_i64,
      )
    end

    private def build_opening_ancestor_jumps : Nil
      count = @opening_spans.size
      return if count == 0

      @opening_ancestor_jumps << @opening_parent_indices.dup
      distance = 2_i64
      while distance <= count.to_i64
        previous = @opening_ancestor_jumps.last
        current = Array(Int32).new(count, -1)
        count.times do |index|
          parent = previous[index]
          current[index] = previous[parent] if parent >= 0
        end
        @opening_ancestor_jumps << current
        distance *= 2
      end
    end
  end
end
