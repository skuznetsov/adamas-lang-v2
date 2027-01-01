module AdamasV2
  # One source-authenticated, bare elsif token. owner_if_start_byte is
  # present only when the token occurs as a branch marker of the innermost
  # source-level if before its final else.
  private struct IfChainSourceMarker
    getter start_byte : Int64
    getter end_byte : Int64
    getter owner_if_start_byte : Int64?

    def initialize(@start_byte : Int64, @end_byte : Int64, @owner_if_start_byte : Int64?)
    end
  end

  # Immutable facts for one source-level If/elsif member. These positions are
  # discovered from source structure, never copied from a SyntaxNode.
  private struct IfChainSourceMember
    getter control_start_byte : Int64
    getter member_index : Int32
    getter start_byte : Int64
    getter keyword_end_byte : Int64
    getter incoming_marker_start_byte : Int64?
    getter incoming_marker_end_byte : Int64?
    getter outgoing_marker_start_byte : Int64?
    getter outgoing_marker_end_byte : Int64?
    getter final_else_marker_start_byte : Int64?
    getter final_else_marker_end_byte : Int64?
    getter end_start_byte : Int64
    getter end_end_byte : Int64

    def initialize(
      @control_start_byte : Int64,
      @member_index : Int32,
      @start_byte : Int64,
      @keyword_end_byte : Int64,
      @incoming_marker_start_byte : Int64?,
      @incoming_marker_end_byte : Int64?,
      @outgoing_marker_start_byte : Int64?,
      @outgoing_marker_end_byte : Int64?,
      @final_else_marker_start_byte : Int64?,
      @final_else_marker_end_byte : Int64?,
      @end_start_byte : Int64,
      @end_end_byte : Int64,
    )
    end

    def root? : Bool
      @member_index == 0
    end

    def terminal? : Bool
      @outgoing_marker_start_byte.nil?
    end

    def incoming? : Bool
      !@incoming_marker_start_byte.nil?
    end

    def outgoing? : Bool
      !@outgoing_marker_start_byte.nil?
    end

    def explicit_else? : Bool
      @final_else_marker_start_byte != nil
    end
  end

  # A complete source If/elsif corridor whose closing end was found by the
  # source-only control stack. A control is exported only after a matching end
  # closes an if frame that owns at least one bare elsif marker.
  private class IfChainSourceControl
    getter start_byte : Int64
    getter keyword_end_byte : Int64
    getter end_start_byte : Int64
    getter end_end_byte : Int64

    @markers : Array(IfChainSourceMarker)
    @members : Array(IfChainSourceMember)
    @else_marker_start_byte : Int64?
    @else_marker_end_byte : Int64?

    def initialize(
      @start_byte : Int64,
      @keyword_end_byte : Int64,
      markers : Array(IfChainSourceMarker),
      @else_marker_start_byte : Int64?,
      @else_marker_end_byte : Int64?,
      @end_start_byte : Int64,
      @end_end_byte : Int64,
    )
      @markers = markers.dup
      @members = [] of IfChainSourceMember
      build_members
    end

    def markers : Array(IfChainSourceMarker)
      @markers.dup
    end

    def members : Array(IfChainSourceMember)
      @members.dup
    end

    def member_at(start_byte : Int64) : IfChainSourceMember?
      @members.find { |member| member.start_byte == start_byte }
    end

    def marker_at(start_byte : Int64) : IfChainSourceMarker?
      @markers.find { |marker| marker.start_byte == start_byte }
    end

    def else_marker_start_byte : Int64?
      @else_marker_start_byte
    end

    def else_marker_end_byte : Int64?
      @else_marker_end_byte
    end

    private def build_members : Nil
      total = @markers.size
      (0..total).each do |member_index|
        incoming = member_index > 0 ? @markers[member_index - 1] : nil
        outgoing = member_index < total ? @markers[member_index] : nil
        member_start = incoming ? incoming.start_byte : @start_byte
        member_end = incoming ? incoming.end_byte : @keyword_end_byte
        @members << IfChainSourceMember.new(
          @start_byte,
          member_index.to_i32,
          member_start,
          member_end,
          incoming.try(&.start_byte),
          incoming.try(&.end_byte),
          outgoing.try(&.start_byte),
          outgoing.try(&.end_byte),
          member_index == total ? @else_marker_start_byte : nil,
          member_index == total ? @else_marker_end_byte : nil,
          @end_start_byte,
          @end_end_byte,
        )
      end
    end
  end

  # One complete prefix-loop frame discovered by the same source-only stack
  # that tracks If chains. Scope bounds keep an interpolation's loop/end pair
  # separate from its enclosing expression scope.
  private struct PrefixLoopSourceFact
    getter kind : String
    getter start_byte : Int64
    getter keyword_end_byte : Int64
    getter end_start_byte : Int64
    getter end_end_byte : Int64
    getter code_scope_id : Tuple(Int64, Int64)

    def initialize(
      @kind : String,
      @start_byte : Int64,
      @keyword_end_byte : Int64,
      @end_start_byte : Int64,
      @end_end_byte : Int64,
      scope_start_byte : Int64,
      scope_end_byte : Int64,
    )
      @code_scope_id = {scope_start_byte, scope_end_byte}
    end
  end

  private class IfChainSourceIndex
    # Every spelling that owns a later bare `end` when it opens a statement.
    BLOCK_OPENERS = {
      "if", "unless", "while", "until", "case", "begin", "def", "class", "module", "struct", "enum", "lib", "annotation",
    }

    private class ControlFrame
      getter kind : String
      getter start_byte : Int64
      getter keyword_end_byte : Int64
      getter scope_start_byte : Int64
      getter scope_end_byte : Int64
      getter markers : Array(IfChainSourceMarker)
      property else_marker_start_byte : Int64?
      property else_marker_end_byte : Int64?

      def initialize(
        @kind : String,
        @start_byte : Int64,
        @keyword_end_byte : Int64,
        @scope_start_byte : Int64,
        @scope_end_byte : Int64,
      )
        @markers = [] of IfChainSourceMarker
        @else_marker_start_byte = nil
        @else_marker_end_byte = nil
      end

      def if? : Bool
        @kind == "if"
      end

      def unless? : Bool
        @kind == "unless"
      end

      def prefix_loop? : Bool
        @kind.in?("while", "until")
      end
    end

    @revision : SourceRevision
    @markers : Array(IfChainSourceMarker)
    @controls : Array(IfChainSourceControl)
    @members_by_start : Hash(Int64, IfChainSourceMember)
    @controls_by_marker_start : Hash(Int64, IfChainSourceControl)
    @prefix_loops : Array(PrefixLoopSourceFact)
    @prefix_loops_by_start : Hash(Int64, PrefixLoopSourceFact)
    @declaration_parameter_names : ContextualDeclarationParameterNameSourceIndex
    @prefix_loop_facts_complete : Bool
    @prefix_loop_fact_conflict : Bool
    @match_openers : Set(Int64)

    def initialize(
      @revision : SourceRevision,
      @macro_nodes : Array(SyntaxNode)? = nil,
      @logical_word_starts : Set(Int64)? = nil,
      *,
      @experimental_adamas : Bool = false,
    )
      @markers = [] of IfChainSourceMarker
      @controls = [] of IfChainSourceControl
      @members_by_start = {} of Int64 => IfChainSourceMember
      @controls_by_marker_start = {} of Int64 => IfChainSourceControl
      @prefix_loops = [] of PrefixLoopSourceFact
      @prefix_loops_by_start = {} of Int64 => PrefixLoopSourceFact
      @declaration_parameter_names = ContextualDeclarationParameterNameSourceIndex.new(@revision, @macro_nodes)
      @prefix_loop_facts_complete = false
      @prefix_loop_fact_conflict = false
      @match_openers = SyntaxSourceLayout.match_opener_starts(@macro_nodes, @experimental_adamas)
      scan if @revision.valid_utf8?
    end

    # Every bare statement-position elsif candidate, including one that lacks
    # a valid source If owner. This makes orphaned or erased source markers
    # visible to the later family validator.
    def markers : Array(IfChainSourceMarker)
      @markers.dup
    end

    def controls : Array(IfChainSourceControl)
      @controls.dup
    end

    def member_at(start_byte : Int64) : IfChainSourceMember?
      @members_by_start[start_byte]?
    end

    def control_for_marker(marker_start_byte : Int64) : IfChainSourceControl?
      @controls_by_marker_start[marker_start_byte]?
    end

    def control_at(start_byte : Int64) : IfChainSourceControl?
      @controls.find { |control| control.start_byte == start_byte }
    end

    def prefix_loop_at(start_byte : Int64) : PrefixLoopSourceFact?
      return nil unless @prefix_loop_facts_complete
      @prefix_loops_by_start[start_byte]?
    end

    def prefix_loops : Array(PrefixLoopSourceFact)
      return [] of PrefixLoopSourceFact unless @prefix_loop_facts_complete
      @prefix_loops.dup
    end

    private def scan : Nil
      return unless @declaration_parameter_names.complete?
      facts = RevisionLexicalFacts.new(@revision, macro_nodes: @macro_nodes)
      return unless facts.complete

      facts.scopes.each do |scope|
        unless scan_scope(scope, @declaration_parameter_names)
          @markers.clear
          @controls.clear
          @members_by_start.clear
          @controls_by_marker_start.clear
          @prefix_loops.clear
          @prefix_loops_by_start.clear
          @prefix_loop_facts_complete = false
          return
        end
      end
      @prefix_loop_facts_complete = !@prefix_loop_fact_conflict
      unless @prefix_loop_facts_complete
        @prefix_loops.clear
        @prefix_loops_by_start.clear
      end
      @markers.sort_by!(&.start_byte)
      @controls.sort_by!(&.start_byte)
    end

    private def scan_scope(scope : RevisionLexicalScope, parameter_names : ContextualDeclarationParameterNameSourceIndex) : Bool
      stack = [] of ControlFrame
      bytes = @revision.bytes
      atoms_by_start = {} of Int64 => NamedCallArgumentsLexicalAtomFact
      scope.atoms.each { |atom| atoms_by_start[atom.start_byte] = atom }
      cursor = scope.start_byte
      statement_start = true
      previous_member_dot = false
      previous_symbol_colon = false
      expects_expression = true
      statement_open_kind : String? = nil
      declaration_prefix : String? = nil
      definition_name_pending = false

      while cursor < scope.end_byte
        if atom = atoms_by_start[cursor]?
          cursor = atom.finish_byte
          statement_start = false
          expects_expression = false
          previous_member_dot = false
          previous_symbol_colon = false
          declaration_prefix = nil
          next
        end

        byte = bytes[cursor.to_i32]
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8
          statement_start = true
          expects_expression = true
          statement_open_kind = nil
          definition_name_pending = false
          cursor += 1
        when 0x0d_u8
          if cursor + 1 < scope.end_byte && bytes[(cursor + 1).to_i32] == 0x0a_u8
            statement_start = true
            expects_expression = true
            statement_open_kind = nil
            definition_name_pending = false
            cursor += 2
          else
            # A lone carriage return is outside the parser's source slice. Do
            # not let a later token inherit a fabricated statement boundary.
            statement_start = false
            expects_expression = false
            statement_open_kind = nil
            definition_name_pending = false
            cursor += 1
          end
        when 0x23_u8
          cursor = skip_comment(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
        when 0x22_u8
          # Every authenticated quoted literal is represented by an opaque
          # lexical atom. Reaching an unindexed quote means framing was
          # incomplete, so stop this scope rather than scan its contents.
          return false
        when 0x27_u8
          if literal = character_literal(bytes, cursor, scope.end_byte)
            cursor = literal.finish_byte.to_i64
          else
            return false
          end
          statement_start = false
          expects_expression = false
          previous_member_dot = false
          previous_symbol_colon = false
          declaration_prefix = nil
        when 0x3b_u8
          statement_start = true
          expects_expression = true
          statement_open_kind = nil
          definition_name_pending = false
          previous_member_dot = false
          previous_symbol_colon = false
          declaration_prefix = nil
          cursor += 1
        when 0x2e_u8
          statement_start = false
          expects_expression = false
          previous_member_dot = true
          previous_symbol_colon = false
          declaration_prefix = nil
          cursor += 1
        when 0x3a_u8
          statement_start = false
          previous_member_dot = false
          declaration_prefix = nil
          symbol_prefix = expects_expression || spaced_symbol_at?(bytes, cursor, scope.start_byte, scope.end_byte)
          expects_expression = true
          if cursor + 1 < scope.end_byte && bytes[(cursor + 1).to_i32] == 0x3a_u8
            cursor += 2
            previous_member_dot = true
            previous_symbol_colon = false
          else
            cursor += 1
            previous_symbol_colon = symbol_prefix
          end
        when 0x40_u8
          cursor = skip_instance_or_class_variable(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          statement_start = false
          expects_expression = false
          previous_member_dot = false
          previous_symbol_colon = false
          declaration_prefix = nil
        when 0x30_u8..0x39_u8
          cursor = skip_number(bytes, cursor, scope.end_byte)
          return false if cursor > scope.end_byte
          statement_start = false
          expects_expression = false
          previous_member_dot = false
          previous_symbol_colon = false
          declaration_prefix = nil
        else
          if identifier_start?(byte)
            word_start = cursor
            cursor = skip_identifier(bytes, cursor, scope.end_byte)
            return false if cursor > scope.end_byte
            word = String.new(bytes[word_start.to_i32...cursor.to_i32])
            match_opener = word == "match" && @match_openers.includes?(word_start)
            word = "case" if match_opener
            label_suffix = cursor < scope.end_byte && bytes[cursor.to_i32] == 0x3a_u8 &&
                           !(cursor + 1 < scope.end_byte && bytes[(cursor + 1).to_i32] == 0x3a_u8)
            bare_keyword = !previous_member_dot && !previous_symbol_colon && !label_suffix
            parameter_name_token = parameter_names.includes?(word_start, cursor)
            definition_receiver = definition_name_pending && word == "self" && horizontal_dot_after?(bytes, cursor, scope.end_byte)
            definition_name_token = definition_name_pending && !definition_receiver &&
                                    ContextualNameGrammar.definition_keyword_spelling?(word)
            definition_name_pending = false unless definition_receiver
            prefix_target = if bare_keyword && (prefix = declaration_prefix)
                              prefix_opener?(prefix, word)
                            else
                              false
                            end
            special_control_word = !definition_name_token && !parameter_name_token && word.in?("do", "elsif", "else", "end")
            expression_control = !definition_name_token && !parameter_name_token && bare_keyword && expects_expression && expression_control_keyword?(word)
            if bare_keyword && !definition_name_token && !parameter_name_token && (match_opener || statement_start || special_control_word || prefix_target || expression_control)
              process_statement_keyword(word, word_start, cursor, stack, statement_open_kind, scope.start_byte, scope.end_byte)
              if BLOCK_OPENERS.includes?(word)
                statement_open_kind = word
                definition_name_pending = word == "def"
              elsif word == "fun"
                definition_name_pending = true
              elsif word == "do"
                statement_open_kind = "do"
              elsif word.in?("elsif", "else", "end")
                statement_open_kind = nil
              end

              if declaration_prefix == "visibility" && word == "abstract"
                declaration_prefix = "visibility_abstract"
              elsif prefix_target
                declaration_prefix = nil
              elsif statement_start && word.in?("private", "protected")
                declaration_prefix = "visibility"
              elsif statement_start && word == "abstract"
                declaration_prefix = "abstract"
              else
                declaration_prefix = nil
              end
            else
              declaration_prefix = nil
            end
            statement_start = false
            expects_expression = !parameter_name_token && bare_keyword &&
                                 (expression_control_keyword?(word) || expression_prefix_keyword?(word) ||
                                  (@experimental_adamas && word == "try") ||
                                  @logical_word_starts.try(&.includes?(word_start)) == true)
            previous_member_dot = false
            previous_symbol_colon = false
          else
            case byte
            when 0x7b_u8
              # Opening braces may contain a call-block body; keep a following
              # token eligible as a statement inside that body.
              statement_start = true
              expects_expression = true
              statement_open_kind = nil
              declaration_prefix = nil
              definition_name_pending = false
            when 0x28_u8, 0x5b_u8
              statement_start = false
              expects_expression = true
              declaration_prefix = nil
              statement_open_kind = nil
              definition_name_pending = false
            when 0x7d_u8, 0x29_u8, 0x5d_u8
              statement_start = false
              expects_expression = false
              declaration_prefix = nil
              definition_name_pending = false
            when 0x2c_u8
              statement_start = false
              expects_expression = true
              declaration_prefix = nil
            else
              statement_start = false
              expects_expression = expression_operator_byte?(byte)
              declaration_prefix = nil
              definition_name_pending = false
            end
            previous_member_dot = false
            previous_symbol_colon = false
            cursor += 1
          end
        end
      end
      cursor == scope.end_byte
    end

    private def process_statement_keyword(
      word : String,
      start_byte : Int64,
      end_byte : Int64,
      stack : Array(ControlFrame),
      statement_open_kind : String?,
      scope_start_byte : Int64,
      scope_end_byte : Int64,
    ) : Nil
      case word
      when .in?(BLOCK_OPENERS)
        stack << ControlFrame.new(word, start_byte, end_byte, scope_start_byte, scope_end_byte)
      when "union"
        # An ordinary name everywhere except directly inside a library.
        stack << ControlFrame.new(word, start_byte, end_byte, scope_start_byte, scope_end_byte) if stack.last?.try(&.kind) == "lib"
      when "do"
        # Crystal's while ... do shares the While frame and has one final end.
        stack << ControlFrame.new("do", start_byte, end_byte, scope_start_byte, scope_end_byte) unless statement_open_kind == "while"
      when "elsif"
        owner = stack.last?
        owner_start = nil.as(Int64?)
        if owner && owner.if? && owner.else_marker_start_byte.nil?
          owner_start = owner.start_byte
        end
        marker = IfChainSourceMarker.new(start_byte, end_byte, owner_start)
        @markers << marker
        if owner && owner.if? && owner.else_marker_start_byte.nil?
          owner.markers << marker
        end
      when "else"
        if owner = stack.last?
          if (owner.if? || owner.unless?) && owner.else_marker_start_byte.nil?
            owner.else_marker_start_byte = start_byte
            owner.else_marker_end_byte = end_byte
          end
        end
      when "end"
        if frame = stack.pop?
          if frame.prefix_loop?
            fact = PrefixLoopSourceFact.new(
              frame.kind,
              frame.start_byte,
              frame.keyword_end_byte,
              start_byte,
              end_byte,
              frame.scope_start_byte,
              frame.scope_end_byte,
            )
            if @prefix_loop_fact_conflict || @prefix_loops_by_start.has_key?(fact.start_byte)
              @prefix_loops.clear
              @prefix_loops_by_start.clear
              @prefix_loop_fact_conflict = true
              return
            end
            @prefix_loops << fact
            @prefix_loops_by_start[fact.start_byte] = fact
          end
          return unless frame.if? && !frame.markers.empty?

          control = IfChainSourceControl.new(
            frame.start_byte,
            frame.keyword_end_byte,
            frame.markers,
            frame.else_marker_start_byte,
            frame.else_marker_end_byte,
            start_byte,
            end_byte,
          )
          @controls << control
          control.members.each do |member|
            @members_by_start[member.start_byte] = member
          end
          control.markers.each do |marker|
            @controls_by_marker_start[marker.start_byte] = control
          end
        end
      end
    end

    # Prefix control words open source frames only where Crystal expects an
    # operand. This lets chain ownership follow the shared expression grammar
    # through calls, groups, Case subjects and nested conditions, while a
    # completed expression followed by postfix `if` remains a value suffix.
    private def expression_control_keyword?(word : String) : Bool
      word.in?("if", "unless", "while", "until", "case", "begin")
    end

    private def expression_prefix_keyword?(word : String) : Bool
      word.in?("elsif", "else", "do", "when", "then")
    end

    private def horizontal_dot_after?(bytes : Bytes, start_byte : Int64, limit : Int64) : Bool
      cursor = start_byte
      while cursor < limit && bytes[cursor.to_i32].in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor < limit && bytes[cursor.to_i32] == 0x2e_u8
    end

    # `f :end` passes a symbol: the colon stands apart from the word before it
    # and touches the name behind it.
    private def spaced_symbol_at?(bytes : Bytes, colon : Int64, start_byte : Int64, end_byte : Int64) : Bool
      colon > start_byte && bytes[(colon - 1).to_i32].in?(0x20_u8, 0x09_u8) &&
        colon + 1 < end_byte && identifier_start?(bytes[(colon + 1).to_i32])
    end

    private def expression_operator_byte?(byte : UInt8) : Bool
      byte.in?(0x21_u8, 0x25_u8, 0x26_u8, 0x2a_u8, 0x2b_u8, 0x2d_u8, 0x2f_u8,
        0x3c_u8, 0x3d_u8, 0x3e_u8, 0x3f_u8, 0x5e_u8, 0x7c_u8, 0x7e_u8)
    end

    private def identifier_start?(byte : UInt8) : Bool
      byte == 0x5f_u8 || byte >= 0x80_u8 || byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8)
    end

    private def identifier_part?(byte : UInt8) : Bool
      identifier_start?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def prefix_opener?(prefix : String, word : String) : Bool
      case prefix
      when "visibility"
        word.in?("def", "module", "class", "struct", "enum", "lib", "annotation", "abstract")
      when "abstract", "visibility_abstract"
        word == "class"
      else
        false
      end
    end

    private def skip_identifier(bytes : Bytes, start_byte : Int64, limit : Int64) : Int64
      cursor = start_byte + codepoint_width(bytes, start_byte)
      return limit + 1 if cursor > limit
      while cursor < limit && identifier_part?(bytes[cursor.to_i32])
        cursor += codepoint_width(bytes, cursor)
        return limit + 1 if cursor > limit
      end
      # Crystal identifiers may end in ? or !. Consume that authored suffix
      # before comparing the lexeme to a control keyword, while preserving !=
      # as an operator rather than an identifier suffix.
      if cursor < limit && bytes[cursor.to_i32].in?(0x3f_u8, 0x21_u8) &&
         !(bytes[cursor.to_i32] == 0x21_u8 && cursor + 1 < limit && bytes[(cursor + 1).to_i32] == 0x3d_u8)
        cursor += 1
      end
      cursor
    end

    private def codepoint_width(bytes : Bytes, offset : Int64) : Int64
      first = bytes[offset.to_i32]
      if first < 0x80_u8
        1_i64
      elsif first < 0xe0_u8
        2_i64
      elsif first < 0xf0_u8
        3_i64
      else
        4_i64
      end
    end

    private def skip_comment(bytes : Bytes, start_byte : Int64, limit : Int64) : Int64
      cursor = start_byte
      while cursor < limit && bytes[cursor.to_i32] != 0x0a_u8
        cursor += codepoint_width(bytes, cursor)
        return limit + 1 if cursor > limit
      end
      cursor
    end

    private def character_literal(bytes : Bytes, start_byte : Int64, limit : Int64) : CharacterLiteralLexeme?
      return nil if start_byte > Int32::MAX.to_i64
      return nil if CharacterLiteralSourceShape.deferred_escape?(bytes, start_byte.to_i32)

      literal = CharacterLiteralSourceShape.read(bytes, start_byte.to_i32) || return nil
      literal.finish_byte.to_i64 <= limit ? literal : nil
    end

    private def skip_instance_or_class_variable(bytes : Bytes, start_byte : Int64, limit : Int64) : Int64
      cursor = start_byte + 1
      cursor += 1 if cursor < limit && bytes[cursor.to_i32] == 0x40_u8
      return cursor unless cursor < limit && identifier_start?(bytes[cursor.to_i32])

      skip_identifier(bytes, cursor, limit)
    end

    private def skip_number(bytes : Bytes, start_byte : Int64, limit : Int64) : Int64
      cursor = start_byte
      while cursor < limit
        byte = bytes[cursor.to_i32]
        break unless identifier_part?(byte) || byte == 0x2e_u8
        cursor += byte >= 0x80_u8 ? codepoint_width(bytes, cursor) : 1_i64
        return limit + 1 if cursor > limit
      end
      cursor
    end
  end
end
