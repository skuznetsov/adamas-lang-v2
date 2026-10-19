module AdamasV2
  # Rechecks tuple child order and separator ownership against scanner events
  # from the exact source revision used by the syntax tree.
  private class TupleLiteralValidator
    def initialize(@revision : SourceRevision)
      @source_index = TupleLiteralSourceIndex.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.tuple_literal? && valid_metadata_absence?(node) &&
             !children.empty? && children.size == refs.size &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] && tuple_element_kind?(child.kind) }
        raise ArgumentError.new("TupleLiteral requires one or more ordered expression children and no metadata")
      end

      previous_end = node.span.start_byte
      children.each do |child|
        child.span.validate_for!(@revision)
        unless child.span.start_byte >= previous_end && child.span.start_byte < child.span.end_byte &&
               child.span.end_byte < node.span.end_byte
          raise ArgumentError.new("TupleLiteral children must be nonempty, source ordered, and contained by its braces")
        end
        previous_end = child.span.end_byte
      end

      first = children.first
      last = children.last
      closing_start = node.span.end_byte - 1
      valid_span = node.span.start_byte < closing_start
      valid_braces = valid_span && @source_index.valid_brace_pair?(node.span.start_byte, closing_start)
      valid_leading_gap = valid_braces && @source_index.trivia_corridor?(node.span.start_byte + 1, first.span.start_byte)
      valid_child_gaps = valid_leading_gap && valid_child_gaps?(children)
      valid_trailing_gap = valid_child_gaps && valid_trailing_gap?(last.span.end_byte, closing_start)
      unless valid_trailing_gap
        raise ArgumentError.new("TupleLiteral requires source-owned braces and exact comma/trivia gaps")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def tuple_element_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary, SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::ShorthandBlock,
        SyntaxNodeKind::ImplicitBlockReceiver, SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::OpAssign
      )
    end

    private def valid_child_gaps?(children : Array(SyntaxNode)) : Bool
      return true if children.size == 1

      children.each_cons(2).all? do |pair|
        @source_index.comma_gap?(pair[0].span.end_byte, pair[1].span.start_byte, trailing: false)
      end
    end

    private def valid_trailing_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      @source_index.comma_gap?(start_byte, finish_byte, trailing: true)
    end
  end

  # Source-origin cache scoped to one revision and one tree-validation pass.
  # It asks the production scanner for events and stops on its first opaque
  # event; it never guesses token boundaries by scanning raw delimiters.
  private class TupleLiteralSourceIndex
    @revision : SourceRevision
    @cursor : LexScanCursor
    @events_by_start : Hash(Int64, LexScanCandidate)
    @matching_braces : Hash(Int64, Int64)
    @opening_by_close : Hash(Int64, Int64)
    @brace_stack : Array(Int64)
    @recent_tokens : Array(LexScanCandidate)
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @cursor = LexScanCursor.new(@revision)
      @events_by_start = {} of Int64 => LexScanCandidate
      @matching_braces = {} of Int64 => Int64
      @opening_by_close = {} of Int64 => Int64
      @brace_stack = [] of Int64
      @recent_tokens = [] of LexScanCandidate
      @stopped = !@revision.valid_utf8?
    end

    def valid_brace_pair?(open_byte : Int64, close_byte : Int64) : Bool
      return false if macro_brace_position?(open_byte)
      index_through(close_byte + 1)
      opening = @events_by_start[open_byte]?
      closing = @events_by_start[close_byte]?
      !!(opening && closing && opening.event_kind.token? && closing.event_kind.token? &&
        opening.token_kind.try(&.left_brace?) == true && closing.token_kind.try(&.right_brace?) == true &&
        @matching_braces[open_byte]? == close_byte)
    end

    private def macro_brace_position?(open_byte : Int64) : Bool
      return false if open_byte < 0 || open_byte >= @revision.byte_size
      following_open = open_byte + 1 < @revision.byte_size && @revision.byte_at(open_byte + 1) == '{'.ord.to_u8
      preceding_open = open_byte > 0 && @revision.byte_at(open_byte - 1) == '{'.ord.to_u8
      following_open || preceding_open
    end

    def trivia_corridor?(start_byte : Int64, finish_byte : Int64) : Bool
      return false if start_byte > finish_byte
      return true if start_byte == finish_byte
      index_through(finish_byte)
      corridor_events(start_byte, finish_byte).try do |events|
        events.all?(&.event_kind.trivia?)
      end || false
    end

    # For child gaps, admit horizontal/comment trivia before a comma but no
    # newline. After the comma, accept the pinned newline/trailing-comma form.
    # For the final child, a trailing comma is optional.
    def comma_gap?(start_byte : Int64, finish_byte : Int64, trailing : Bool) : Bool
      return false if start_byte > finish_byte
      index_through(finish_byte)
      events = corridor_events(start_byte, finish_byte)
      return false unless events
      comma_count = 0
      comma_index = -1
      events.each_with_index do |candidate, index|
        if candidate.event_kind.token? && candidate.token_kind.try(&.comma?) == true
          comma_count += 1
          comma_index = index
        end
      end
      if comma_count == 0
        return trailing && events.all?(&.event_kind.trivia?)
      end
      return false unless comma_count == 1

      events.each_with_index.all? do |candidate, index|
        if index < comma_index
          candidate.event_kind.trivia? && candidate.trivia_kind.try(&.newline?) != true
        elsif index > comma_index
          candidate.event_kind.trivia?
        else
          true
        end
      end
    end

    private def corridor_events(start_byte : Int64, finish_byte : Int64) : Array(LexScanCandidate)?
      return [] of LexScanCandidate if start_byte == finish_byte
      selected = [] of LexScanCandidate
      cursor = start_byte
      while cursor < finish_byte
        candidate = @events_by_start[cursor]?
        return nil unless candidate
        candidate_finish = candidate.finish_byte.to_i64
        return nil unless candidate_finish > cursor && candidate_finish <= finish_byte
        selected << candidate
        cursor = candidate_finish
      end
      cursor == finish_byte ? selected : nil
    end

    private def index_through(finish_byte : Int64) : Nil
      return if @stopped || finish_byte <= 0
      while @cursor.checkpoint.position.to_i64 < finish_byte && @cursor.checkpoint.position < @revision.byte_size
        position = @cursor.checkpoint.position
        context = context_at(position)
        candidate = consume_typed_hash_arrow(context, position) || @cursor.consume(context)
        break unless candidate
        @events_by_start[candidate.start_byte.to_i64] = candidate
        if candidate.event_kind.token?
          if token_kind = candidate.token_kind
            case token_kind
            when .left_brace?
              @brace_stack << candidate.start_byte.to_i64
              if macro_body_opening_follows?(candidate)
                # The scanner exposes both raw brace tokens, but Crystal owns
                # contiguous `{{` as a macro opener. Stop before indexing its
                # body, including spaced tuple-shaped text inside the macro.
                @stopped = true
                break
              end
            when .right_brace?
              if opening = @brace_stack.pop?
                @matching_braces[opening] = candidate.start_byte.to_i64
                @opening_by_close[candidate.start_byte.to_i64] = opening
              end
            end
            @recent_tokens << candidate
            @recent_tokens.shift if @recent_tokens.size > 3
          else
            @stopped = true
          end
        elsif candidate.event_kind.unsupported? || candidate.event_kind.error?
          @stopped = true
          # LexScanCursor commits the opaque event. Do not continue consuming
          # later source from a prefix whose lexical ownership is unknown.
          break
        end
      end
    end

    # The production scanner only exposes `=>` in its existing typed-hash
    # context. Select that context at this scanner boundary only when the
    # already-indexed token history has the typed-hash prefix shape, then
    # require the alternate production scan to return FatArrow at this exact
    # byte before committing it. All other bytes continue under Legacy.
    private def consume_typed_hash_arrow(context : LexScanContext, position : Int32) : LexScanCandidate?
      return nil unless arrow_spelling_at?(position) && empty_typed_hash_prefix?

      hash_context = context.with_base_decision(LexScanDecision::EmptyTypedHash)
      candidate = @cursor.peek(hash_context)
      return nil unless candidate && candidate.start_byte == position && candidate.event_kind.token? &&
                        candidate.token_kind.try(&.fat_arrow?) == true

      @cursor.consume(hash_context)
    end

    private def arrow_spelling_at?(position : Int32) : Bool
      position >= 0 && position + 1 < @revision.byte_size &&
        @revision.byte_at(position.to_i64) == '='.ord.to_u8 &&
        @revision.byte_at(position.to_i64 + 1) == '>'.ord.to_u8
    end

    private def empty_typed_hash_prefix? : Bool
      return false unless @recent_tokens.size == 3

      close, of_token, key = @recent_tokens
      return false unless key.token_kind.try(&.constant?) == true &&
                          of_token.token_kind.try(&.keyword?) == true && of_token.token_value == "of" &&
                          close.token_kind.try(&.right_brace?) == true

      opening_start = @opening_by_close[close.start_byte.to_i64]?
      return false unless opening_start
      opening = @events_by_start[opening_start]?
      return false unless opening && opening.token_kind.try(&.left_brace?) == true

      events = corridor_events(opening.finish_byte.to_i64, close.start_byte.to_i64)
      !!(events && events.all?(&.event_kind.trivia?))
    end

    private def macro_body_opening_follows?(candidate : LexScanCandidate) : Bool
      following = @cursor.peek(context_at(candidate.finish_byte))
      !!(following && following.start_byte == candidate.finish_byte && following.event_kind.token? &&
        following.token_kind.try(&.left_brace?) == true)
    end

    private def context_at(position : Int32) : LexScanContext
      base = if position < @revision.byte_size && @revision.byte_at(position.to_i64).in?(0x5b_u8, 0x5d_u8)
               LexScanDecision::IndexRead
             else
               # Keep Legacy as the base everywhere else so source-history
               # annotation-colon recognition remains equivalent to scanning.
               LexScanDecision::Legacy
             end
      LexScanContext.new(
        base,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        exclusive_index_range_delimiter_tokens_enabled: true,
        symbol_literals_enabled: true
      )
    end
  end
end
