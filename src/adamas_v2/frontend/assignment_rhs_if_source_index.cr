require "set"

module AdamasV2
  # One complete source-authenticated assignment whose complete RHS is a
  # prefix If. Incomplete candidates remain visible with complete? == false so
  # an immutable tree cannot erase or repair an authored candidate by changing
  # its tags.
  private struct AssignmentRhsIfSourceFact
    getter assignment_span : SourceSpan
    getter target_name : String
    getter target_span : SourceSpan
    getter equals_span : SourceSpan
    getter root_if_start_byte : Int64
    getter controls : Array(AssignmentRhsIfControlFact)

    def complete? : Bool
      @complete
    end

    def initialize(
      @assignment_span : SourceSpan,
      @target_name : String,
      @target_span : SourceSpan,
      @equals_span : SourceSpan,
      @root_if_start_byte : Int64,
      controls : Array(AssignmentRhsIfControlFact),
      complete : Bool,
    )
      @controls = controls.dup
      @complete = complete
    end
  end

  # Source ranges for one value-If and its whole-arm nesting relation. All
  # spans are half-open byte ranges from the captured source revision.
  private struct AssignmentRhsIfControlFact
    getter if_span : SourceSpan
    getter condition_span : SourceSpan
    getter then_span : SourceSpan
    getter else_keyword_span : SourceSpan
    getter else_span : SourceSpan
    getter end_span : SourceSpan
    getter parent_if_start_byte : Int64?
    getter parent_arm_slot : Int32?

    def initialize(
      @if_span : SourceSpan,
      @condition_span : SourceSpan,
      @then_span : SourceSpan,
      @else_keyword_span : SourceSpan,
      @else_span : SourceSpan,
      @end_span : SourceSpan,
      @parent_if_start_byte : Int64?,
      @parent_arm_slot : Int32?,
    )
    end
  end

  # A source-authenticated generic assignment RHS whose value begins with an
  # explicit-else prefix If. These facts preserve the parser's historical
  # root/typed-FunctionDef expression route; they never grant feature
  # membership and do not impose the nominal feature's one-expression arms.
  private struct AssignmentRhsIfLegacySourceFact
    getter assignment_span : SourceSpan
    getter target_name : String
    getter target_span : SourceSpan
    getter equals_span : SourceSpan
    getter root_if_span : SourceSpan
    getter if_keyword_span : SourceSpan
    getter else_keyword_span : SourceSpan
    getter end_span : SourceSpan
    getter function_body : Bool

    def initialize(
      @assignment_span : SourceSpan,
      @target_name : String,
      @target_span : SourceSpan,
      @equals_span : SourceSpan,
      @root_if_span : SourceSpan,
      @if_keyword_span : SourceSpan,
      @else_keyword_span : SourceSpan,
      @end_span : SourceSpan,
      @function_body : Bool,
    )
    end
  end

  private struct AssignmentRhsIfToken
    getter text : String
    getter start_byte : Int64
    getter end_byte : Int64
    getter line_before : Bool
    getter member : Bool

    def initialize(@text : String, @start_byte : Int64, @end_byte : Int64, @line_before : Bool, @member : Bool)
    end
  end

  private class AssignmentRhsIfControlDraft
    getter kind : String
    getter token_index : Int32
    property else_token_index : Int32?
    property end_token_index : Int32?
    property has_elsif : Bool
    property invalid_else : Bool

    def initialize(@kind : String, @token_index : Int32)
      @else_token_index = nil
      @end_token_index = nil
      @has_elsif = false
      @invalid_else = false
    end
  end

  private struct AssignmentRhsIfFrame
    getter kind : String
    getter control_index : Int32?
    getter token_index : Int32

    def initialize(@kind : String, @control_index : Int32?, @token_index : Int32)
    end
  end

  # Finds assignment-RHS If families from bytes only. The scan is iterative;
  # its token, frame, and pending-control storage is bounded by source length.
  # It intentionally does not grant parser admission or consult syntax nodes.
  private class AssignmentRhsIfSourceIndex
    KEYWORDS = {
      "abstract", "alias", "as", "asm", "begin", "break", "case", "class",
      "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "true", "then", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    OPENERS                    = {"unless", "while", "until", "case", "begin", "def", "class", "module", "struct", "enum", "lib", "macro", "select", "for", "fun"}
    DECLARATION_PREFIXES       = {"private", "protected", "public", "abstract"}
    LINE_CONTINUATIONS         = {".", "::", ",", "=", "+", "-", "*", "/", "//", "%", "&", "|", "^", "~", "<", ">", "!", "?", "(", "[", "{"}
    ASSIGNMENT_OPERATORS       = {"=", "+=", "-=", "*=", "/=", "//=", "%=", "&=", "|=", "^=", "<<=", ">>=", "&&=", "||="}
    FORBIDDEN_EXPRESSION_WORDS = {
      "if", "unless", "elsif", "else", "end", "then", "while", "until", "case", "when",
      "begin", "rescue", "ensure", "for", "select", "return", "break", "next", "def",
      "class", "module", "struct", "enum", "lib", "macro", "do", "yield", "with",
    }
    PAIRS = {"::", "=>", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "&&=", "||=", "//="}

    private class Candidate
      getter target_index : Int32
      getter equals_index : Int32
      getter if_index : Int32
      getter target_name : String

      def initialize(@target_index : Int32, @equals_index : Int32, @if_index : Int32, @target_name : String)
      end
    end

    private class ArmRange
      getter start_byte : Int64
      getter end_byte : Int64
      getter first_token : Int32
      getter after_token : Int32

      def initialize(@start_byte : Int64, @end_byte : Int64, @first_token : Int32, @after_token : Int32)
      end
    end

    @revision : SourceRevision
    @tokens : Array(AssignmentRhsIfToken)
    @controls : Array(AssignmentRhsIfControlDraft)
    @control_by_token : Hash(Int32, Int32)
    @candidate_ancestor_kinds : Hash(Int32, Array(String))
    @occurrences : Array(AssignmentRhsIfSourceFact)
    @by_assignment_start : Hash(Int64, AssignmentRhsIfSourceFact)
    @by_rhs_start : Hash(Int64, AssignmentRhsIfSourceFact)
    @legacy_occurrences : Array(AssignmentRhsIfLegacySourceFact)
    @legacy_by_assignment_start : Hash(Int64, AssignmentRhsIfLegacySourceFact)

    def initialize(@revision : SourceRevision)
      @tokens = [] of AssignmentRhsIfToken
      @controls = [] of AssignmentRhsIfControlDraft
      @control_by_token = {} of Int32 => Int32
      @candidate_ancestor_kinds = {} of Int32 => Array(String)
      @occurrences = [] of AssignmentRhsIfSourceFact
      @by_assignment_start = {} of Int64 => AssignmentRhsIfSourceFact
      @by_rhs_start = {} of Int64 => AssignmentRhsIfSourceFact
      @legacy_occurrences = [] of AssignmentRhsIfLegacySourceFact
      @legacy_by_assignment_start = {} of Int64 => AssignmentRhsIfLegacySourceFact
      return unless @revision.valid_utf8?

      lex_source
      candidates = find_candidates
      index_controls(candidates)
      candidates.each { |candidate| build_occurrence(candidate) }
    end

    def occurrences : Array(AssignmentRhsIfSourceFact)
      @occurrences.dup
    end

    def occurrence_at(assignment_start_byte : Int64) : AssignmentRhsIfSourceFact?
      @by_assignment_start[assignment_start_byte]?
    end

    def fact_for_rhs_start(if_start_byte : Int64) : AssignmentRhsIfSourceFact?
      @by_rhs_start[if_start_byte]?
    end

    def legacy_occurrences : Array(AssignmentRhsIfLegacySourceFact)
      @legacy_occurrences.dup
    end

    def legacy_occurrence_at(assignment_start_byte : Int64) : AssignmentRhsIfLegacySourceFact?
      @legacy_by_assignment_start[assignment_start_byte]?
    end

    private def lex_source : Nil
      bytes = @revision.bytes
      cursor = 0_i64
      line_before = true

      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8)
          cursor += 1
          next
        end
        if byte.in?(0x0a_u8, 0x0d_u8)
          cursor += if byte == 0x0d_u8 && cursor + 1 < bytes.size && bytes[(cursor + 1).to_i32] == 0x0a_u8
                      2
                    else
                      1
                    end
          line_before = true
          next
        end
        if byte == 0x23_u8
          cursor = skip_comment(bytes, cursor)
          next
        end

        start = cursor
        text : String
        if byte == 0x22_u8
          cursor = skip_quoted(bytes, cursor, byte)
          text = "<literal>"
        elsif byte == 0x27_u8
          if literal = character_literal(bytes, cursor)
            cursor = literal.finish_byte.to_i64
          else
            cursor = malformed_character_finish(bytes, cursor)
          end
          text = "<literal>"
        elsif byte == 0x40_u8
          cursor = skip_instance_or_class_variable(bytes, cursor)
          text = "<literal>"
        elsif identifier_start_byte?(byte)
          cursor = skip_identifier(bytes, cursor)
          text = String.new(bytes[start.to_i32...cursor.to_i32])
        elsif byte.in?(0x30_u8..0x39_u8)
          cursor = skip_number(bytes, cursor)
          text = "<literal>"
        elsif byte == 0x25_u8 && !can_end_expression?(@tokens.last?)
          if ending = skip_percent_literal(bytes, cursor)
            cursor = ending
            text = "<literal>"
          else
            cursor += 1
            text = "%"
          end
        elsif byte == 0x2f_u8 && !pair_at?(bytes, cursor, "//") && !can_end_expression?(@tokens.last?)
          if ending = skip_regex(bytes, cursor)
            cursor = ending
            text = "<literal>"
          else
            cursor += 1
            text = "/"
          end
        else
          if pair = pair_token(bytes, cursor)
            text = pair
            cursor += pair.bytesize
          else
            text = String.new(bytes[cursor.to_i32, 1])
            cursor += 1
          end
        end

        previous = @tokens.last?
        member = previous ? previous.text.in?(".", "::", ":") : false
        @tokens << AssignmentRhsIfToken.new(text, start, cursor, line_before, member)
        line_before = false
      end
    end

    private def find_candidates : Array(Candidate)
      candidates = [] of Candidate
      return candidates if @tokens.size < 3

      @tokens.each_with_index do |token, index|
        next unless token.text == "if" && !token.member && index >= 2
        equals = @tokens[index - 1]
        target = @tokens[index - 2]
        next unless equals.text == "=" && local_name?(target)
        next unless only_trivia_between?(target.end_byte, equals.start_byte)
        next unless only_trivia_between?(equals.end_byte, token.start_byte)
        next if equals.start_byte > 0 && @revision.byte_at(equals.start_byte - 1).in?(0x3d_u8, 0x21_u8, 0x3c_u8, 0x3e_u8, 0x3a_u8)
        next if equals.end_byte < @revision.byte_size && @revision.byte_at(equals.end_byte).in?(0x3d_u8, 0x3e_u8)
        candidates << Candidate.new((index - 2).to_i32, (index - 1).to_i32, index.to_i32, target.text)
      end
      candidates
    end

    private def index_controls(candidates : Array(Candidate)) : Nil
      candidate_if_indices = Set(Int32).new
      candidates.each { |candidate| candidate_if_indices << candidate.if_index }
      stack = [] of AssignmentRhsIfFrame

      @tokens.each_with_index do |token, index|
        next if token.member
        word = token.text
        if word == "if" && (candidate_if_indices.includes?(index.to_i32) || statement_position?(index.to_i32) || prefix_expression_position?(index.to_i32))
          if candidate_if_indices.includes?(index.to_i32)
            @candidate_ancestor_kinds[index.to_i32] = stack.map(&.kind)
          end
          control_index = @controls.size.to_i32
          @controls << AssignmentRhsIfControlDraft.new("if", index.to_i32)
          @control_by_token[index.to_i32] = control_index
          stack << AssignmentRhsIfFrame.new("if", control_index, index.to_i32)
          next
        end

        next if word == "def" && index > 0 && @tokens[index - 1].text == "abstract" && !@tokens[index - 1].member
        if word.in?(OPENERS) &&
           (statement_position?(index.to_i32) || (word == "while" && prefix_expression_position?(index.to_i32)))
          stack << AssignmentRhsIfFrame.new(word, nil, index.to_i32)
          next
        end
        if word == "do"
          stack << AssignmentRhsIfFrame.new(word, nil, index.to_i32) unless while_header_do?(index.to_i32, stack)
          next
        end
        if word == "elsif"
          if frame = stack.last?
            if frame.kind == "if" && (control_index = frame.control_index)
              @controls[control_index].has_elsif = true
            end
          end
          next
        end
        if word == "else"
          if frame = stack.last?
            if frame.kind == "if" && (control_index = frame.control_index)
              draft = @controls[control_index]
              if draft.else_token_index.nil?
                draft.else_token_index = index.to_i32
              else
                draft.invalid_else = true
              end
            end
          end
          next
        end
        if word == "end"
          if frame = stack.pop?
            if control_index = frame.control_index
              @controls[control_index].end_token_index = index.to_i32
            end
          end
        end
      end
    end

    private def build_occurrence(candidate : Candidate) : Nil
      target = @tokens[candidate.target_index]
      equals = @tokens[candidate.equals_index]
      root_token = @tokens[candidate.if_index]
      root_control_index = @control_by_token[candidate.if_index]?
      complete = false
      control_facts = [] of AssignmentRhsIfControlFact
      assignment_end = root_token.end_byte

      if root_control_index
        root = @controls[root_control_index]
        if end_index = root.end_token_index
          assignment_end = @tokens[end_index].end_byte
        end
        if root.end_token_index && root.else_token_index && !root.has_elsif && !root.invalid_else
          complete, control_facts = build_value_if_controls(root_control_index)
          if control_facts.any?
            assignment_end = control_facts.find { |fact| fact.if_span.start_byte == root_token.start_byte }.not_nil!.end_span.end_byte
          end
        end
      end

      assignment_span = SourceSpan.new(@revision, target.start_byte, assignment_end)
      target_span = SourceSpan.new(@revision, target.start_byte, target.end_byte)
      equals_span = SourceSpan.new(@revision, equals.start_byte, equals.end_byte)
      fact = AssignmentRhsIfSourceFact.new(
        assignment_span,
        candidate.target_name,
        target_span,
        equals_span,
        root_token.start_byte,
        control_facts,
        complete,
      )
      @occurrences << fact
      @by_assignment_start[target.start_byte] = fact
      @by_rhs_start[root_token.start_byte] = fact
      build_legacy_occurrence(candidate, root_control_index)
    end

    private def build_legacy_occurrence(candidate : Candidate, root_control_index : Int32?) : Nil
      return unless root_control_index
      ancestor_kinds = @candidate_ancestor_kinds[candidate.if_index]?
      return unless ancestor_kinds

      function_body = false
      if ancestor_kinds.empty? || ancestor_kinds.all? { |kind| kind.in?("if", "while") }
        function_body = false
      elsif ancestor_kinds.first? == "def" &&
            ancestor_kinds.each_with_index.all? { |kind, index| index == 0 || kind.in?("if", "while") }
        function_body = true
      else
        return
      end

      control = @controls[root_control_index]
      return if control.has_elsif || control.invalid_else
      else_index = control.else_token_index
      end_index = control.end_token_index
      return unless else_index && end_index
      target = @tokens[candidate.target_index]
      equals = @tokens[candidate.equals_index]
      opener = @tokens[candidate.if_index]
      else_token = @tokens[else_index.not_nil!]
      ending = @tokens[end_index.not_nil!]
      assignment_span = SourceSpan.new(@revision, target.start_byte, ending.end_byte)
      target_span = SourceSpan.new(@revision, target.start_byte, target.end_byte)
      equals_span = SourceSpan.new(@revision, equals.start_byte, equals.end_byte)
      if_keyword_span = SourceSpan.new(@revision, opener.start_byte, opener.end_byte)
      root_if_span = SourceSpan.new(@revision, opener.start_byte, ending.end_byte)
      else_span = SourceSpan.new(@revision, else_token.start_byte, else_token.end_byte)
      end_span = SourceSpan.new(@revision, ending.start_byte, ending.end_byte)
      fact = AssignmentRhsIfLegacySourceFact.new(
        assignment_span,
        candidate.target_name,
        target_span,
        equals_span,
        root_if_span,
        if_keyword_span,
        else_span,
        end_span,
        function_body,
      )
      @legacy_occurrences << fact
      @legacy_by_assignment_start[target.start_byte] = fact
    end

    private def build_value_if_controls(root_control_index : Int32) : {Bool, Array(AssignmentRhsIfControlFact)}
      root = @controls[root_control_index]
      pending = [{root_control_index, nil.as(Int64?), nil.as(Int32?)}]
      seen = Set(Int32).new
      facts = [] of AssignmentRhsIfControlFact
      valid = true

      until pending.empty?
        control_index, parent_start, parent_slot = pending.pop
        unless seen.add?(control_index)
          valid = false
          next
        end
        control = @controls[control_index]
        if control.has_elsif || control.invalid_else || !control.else_token_index || !control.end_token_index
          valid = false
          next
        end
        else_index = control.else_token_index.not_nil!
        end_index = control.end_token_index.not_nil!
        ranges = control_ranges(control.token_index, else_index, end_index)
        unless ranges
          valid = false
          next
        end
        condition_range, then_arm, else_arm = ranges
        opener = @tokens[control.token_index]
        else_token = @tokens[else_index]
        ending = @tokens[end_index]
        facts << AssignmentRhsIfControlFact.new(
          SourceSpan.new(@revision, opener.start_byte, opener.end_byte),
          SourceSpan.new(@revision, condition_range.start_byte, condition_range.end_byte),
          SourceSpan.new(@revision, then_arm.start_byte, then_arm.end_byte),
          SourceSpan.new(@revision, else_token.start_byte, else_token.end_byte),
          SourceSpan.new(@revision, else_arm.start_byte, else_arm.end_byte),
          SourceSpan.new(@revision, ending.start_byte, ending.end_byte),
          parent_start,
          parent_slot,
        )

        # Keep exact control geometry even when an ordinary condition or arm
        # contains a forbidden assignment/control token. The occurrence stays
        # incomplete, but immutable-tree validation can still inspect the
        # corresponding source-authenticated If before rejecting it.
        unless expression_range_valid?(condition_range, allow_if_root: false) &&
               arm_range_valid?(then_arm) && arm_range_valid?(else_arm)
          valid = false
          next
        end

        [{1_i32, then_arm}, {2_i32, else_arm}].each do |slot, arm|
          if child_index = complete_nested_if_at(arm)
            child = @control_by_token[child_index]?
            if child
              pending << {child, opener.start_byte, slot}
            else
              valid = false
            end
          elsif contains_control_or_assignment?(arm)
            valid = false
          end
        end
      end

      facts.sort_by!(&.if_span.start_byte)
      valid = false unless facts.size == seen.size && facts.any? { |fact| fact.if_span.start_byte == @tokens[root.token_index].start_byte }
      {valid, facts}
    end

    private def control_ranges(opener_index : Int32, else_index : Int32, end_index : Int32) : {ArmRange, ArmRange, ArmRange}?
      depth = 0_i32
      separator_index : Int32? = nil
      body_index : Int32? = nil
      cursor = opener_index + 1
      while cursor < else_index
        token = @tokens[cursor]
        previous = @tokens[cursor - 1]
        if depth == 0 && token.text == "then" && !token.member
          separator_index = cursor.to_i32
          body_index = (cursor + 1).to_i32
          break
        end
        if depth == 0 && token.text == ";"
          separator_index = cursor.to_i32
          body_index = (cursor + 1).to_i32
          break
        end
        if depth == 0 && cursor > opener_index + 1 && token.line_before && !LINE_CONTINUATIONS.includes?(previous.text)
          separator_index = cursor.to_i32
          body_index = cursor.to_i32
          break
        end
        depth = delimiter_step(token.text, depth)
        return nil if depth < 0
        cursor += 1
      end
      unless separator_index && body_index
        boundary = @tokens[else_index]
        previous = @tokens[else_index - 1]?
        if boundary.line_before && previous && !LINE_CONTINUATIONS.includes?(previous.text)
          separator_index = else_index
          body_index = else_index
        end
      end
      return nil unless separator_index && body_index
      return nil if depth != 0
      return nil if opener_index + 1 >= separator_index

      condition_first = opener_index + 1
      condition_after = separator_index.not_nil!
      condition = token_range(condition_first, condition_after)
      then_arm = expression_arm(body_index.not_nil!, else_index)
      else_arm = expression_arm(else_index + 1, end_index)
      return nil unless condition && then_arm && else_arm
      {condition, then_arm, else_arm}
    end

    private def token_range(first : Int32, after : Int32) : ArmRange?
      return nil if first >= after || first < 0 || after > @tokens.size
      start = @tokens[first].start_byte
      finish = @tokens[after - 1].end_byte
      ArmRange.new(start, finish, first, after)
    end

    private def expression_arm(first : Int32, after : Int32) : ArmRange?
      while first < after && @tokens[first].text == ";"
        first += 1
      end
      while after > first && @tokens[after - 1].text == ";"
        after -= 1
      end
      range = token_range(first, after)
      return nil unless range
      # A nested value-If is one expression only when its matching explicit
      # end is the final token in this arm. Its internal newlines and branch
      # separators are part of that expression, not sibling arm expressions.
      return range if complete_nested_if_at(range) == range.first_token

      depth = delimiter_step(@tokens[first].text, 0_i32)
      return nil if depth < 0
      index = first + 1
      while index < after
        token = @tokens[index]
        previous = @tokens[index - 1]
        return nil if depth == 0 && token.text == ";"
        return nil if depth == 0 && token.line_before && !LINE_CONTINUATIONS.includes?(previous.text)
        depth = delimiter_step(token.text, depth)
        return nil if depth < 0
        index += 1
      end
      return nil unless depth == 0
      range
    end

    private def arm_range_valid?(range : ArmRange) : Bool
      return false if range.first_token >= range.after_token
      return false if contains_assignment?(range)
      if child_index = complete_nested_if_at(range)
        return false unless child_index == range.first_token
        control_index = @control_by_token[child_index]?
        return false unless control_index
        child = @controls[control_index]
        return false unless child.else_token_index && child.end_token_index && !child.has_elsif && !child.invalid_else
        return true
      end
      !contains_control_or_assignment?(range)
    end

    private def expression_range_valid?(range : ArmRange, allow_if_root : Bool) : Bool
      return false if range.first_token >= range.after_token
      return false if contains_assignment?(range)
      range.first_token.upto(range.after_token - 1) do |index|
        token = @tokens[index]
        return false if token.text == "if" && !token.member && !allow_if_root
        return false if FORBIDDEN_EXPRESSION_WORDS.includes?(token.text) && !token.member
      end
      true
    end

    private def complete_nested_if_at(range : ArmRange) : Int32?
      return nil if range.first_token >= range.after_token
      token = @tokens[range.first_token]
      return nil unless token.text == "if" && !token.member
      control_index = @control_by_token[range.first_token]?
      return nil unless control_index
      control = @controls[control_index]
      ending = control.end_token_index
      return nil unless ending && control.else_token_index && !control.has_elsif && !control.invalid_else
      return nil unless @tokens[ending].end_byte == range.end_byte
      range.first_token
    end

    private def contains_control_or_assignment?(range : ArmRange) : Bool
      range.first_token.upto(range.after_token - 1) do |index|
        token = @tokens[index]
        return true if !token.member && FORBIDDEN_EXPRESSION_WORDS.includes?(token.text)
        return true if ASSIGNMENT_OPERATORS.includes?(token.text)
      end
      false
    end

    private def contains_assignment?(range : ArmRange) : Bool
      range.first_token.upto(range.after_token - 1) do |index|
        return true if ASSIGNMENT_OPERATORS.includes?(@tokens[index].text)
      end
      false
    end

    private def delimiter_step(text : String, depth : Int32) : Int32
      case text
      when "(", "[", "{" then depth + 1
      when ")", "]", "}" then depth - 1
      else                    depth
      end
    end

    private def statement_position?(index : Int32) : Bool
      return true if index == 0
      token = @tokens[index]
      previous = @tokens[index - 1]
      return true if {";", "then", "else", "elsif", "do"}.includes?(previous.text)
      if DECLARATION_PREFIXES.includes?(previous.text) && !previous.member && (OPENERS.includes?(token.text) || token.text == "if")
        cursor = index - 2
        while cursor >= 0 && DECLARATION_PREFIXES.includes?(@tokens[cursor].text) && !@tokens[cursor].member
          cursor -= 1
        end
        return token.line_before || cursor < 0 || {";", "then", "else"}.includes?(@tokens[cursor].text)
      end
      token.line_before && !LINE_CONTINUATIONS.includes?(previous.text)
    end

    private def prefix_expression_position?(index : Int32) : Bool
      return true if index == 0
      previous = @tokens[index - 1]
      return true if previous.text.in?("return", "break", "next")
      !can_end_expression?(previous)
    end

    private def while_header_do?(index : Int32, stack : Array(AssignmentRhsIfFrame)) : Bool
      frame = stack.last?
      return false unless frame && frame.kind.in?("while", "until", "for")
      cursor = frame.token_index + 1
      while cursor < index
        token = @tokens[cursor]
        previous = @tokens[cursor - 1]
        return false if token.text.in?(";", "then")
        if cursor > frame.token_index + 1 && token.line_before && !LINE_CONTINUATIONS.includes?(previous.text)
          return false
        end
        cursor += 1
      end
      true
    end

    private def local_name?(token : AssignmentRhsIfToken) : Bool
      return false if token.member || token.text.empty? || token.text == "_" || token.text.ends_with?('?') || token.text.ends_with?('!')
      return false if KEYWORDS.includes?(token.text)
      chars = token.text.chars
      return false if chars.empty? || chars.first.uppercase? || chars.first.titlecase?
      chars.all? do |char|
        value = char.ord
        char == '_' || value.in?('0'.ord..'9'.ord) || value.in?('A'.ord..'Z'.ord) ||
          value.in?('a'.ord..'z'.ord) || value > 0x9f
      end
    end

    private def only_trivia_between?(start_byte : Int64, end_byte : Int64) : Bool
      cursor = start_byte
      bytes = @revision.bytes
      while cursor < end_byte
        byte = bytes[cursor.to_i32]
        if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8, 0x0a_u8)
          cursor += 1
        elsif byte == 0x0d_u8 && cursor + 1 < end_byte && bytes[(cursor + 1).to_i32] == 0x0a_u8
          cursor += 2
        elsif byte == 0x23_u8
          cursor = skip_comment(bytes, cursor)
        else
          return false
        end
      end
      cursor == end_byte
    end

    private def identifier_start_byte?(byte : UInt8) : Bool
      byte == 0x5f_u8 || byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte >= 0x80_u8
    end

    private def identifier_part_byte?(byte : UInt8) : Bool
      identifier_start_byte?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def skip_identifier(bytes : Bytes, start : Int64) : Int64
      cursor = start + codepoint_width(bytes, start.to_i32)
      while cursor < bytes.size && identifier_part_byte?(bytes[cursor.to_i32])
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      if cursor < bytes.size && bytes[cursor.to_i32].in?(0x3f_u8, 0x21_u8) &&
         !(bytes[cursor.to_i32] == 0x21_u8 && cursor + 1 < bytes.size && bytes[(cursor + 1).to_i32] == 0x3d_u8)
        cursor += 1
      end
      cursor
    end

    private def codepoint_width(bytes : Bytes, offset : Int32) : Int64
      first = bytes[offset]
      first < 0x80_u8 ? 1_i64 : first < 0xe0_u8 ? 2_i64 : first < 0xf0_u8 ? 3_i64 : 4_i64
    end

    private def skip_comment(bytes : Bytes, start : Int64) : Int64
      cursor = start
      while cursor < bytes.size && !bytes[cursor.to_i32].in?(0x0a_u8, 0x0d_u8)
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      cursor
    end

    private def skip_quoted(bytes : Bytes, start : Int64, quote : UInt8) : Int64
      triple = quote == 0x22_u8 && start + 2 < bytes.size && bytes[(start + 1).to_i32] == quote && bytes[(start + 2).to_i32] == quote
      delimiter = triple ? 3_i64 : 1_i64
      cursor = start + delimiter
      while cursor < bytes.size
        if triple
          if cursor + 2 < bytes.size && bytes[cursor.to_i32] == quote && bytes[(cursor + 1).to_i32] == quote && bytes[(cursor + 2).to_i32] == quote
            return cursor + 3
          end
        elsif bytes[cursor.to_i32] == quote
          return cursor + 1
        end
        if bytes[cursor.to_i32] == 0x5c_u8
          cursor += 1
          cursor += codepoint_width(bytes, cursor.to_i32) if cursor < bytes.size
        else
          cursor += codepoint_width(bytes, cursor.to_i32)
        end
      end
      cursor
    end

    private def malformed_character_finish(bytes : Bytes, start : Int64) : Int64
      return bytes.size.to_i64 if start > Int32::MAX.to_i64
      CharacterLiteralSourceShape.malformed_finish_byte(bytes, start.to_i32).to_i64
    end

    private def character_literal(bytes : Bytes, start : Int64) : RawCharacterLiteralLexeme?
      return nil if start > Int32::MAX.to_i64
      return nil if CharacterLiteralSourceShape.deferred_escape?(bytes, start.to_i32)
      CharacterLiteralSourceShape.read(bytes, start.to_i32)
    end

    private def skip_instance_or_class_variable(bytes : Bytes, start : Int64) : Int64
      cursor = start + 1
      cursor += 1 if cursor < bytes.size && bytes[cursor.to_i32] == 0x40_u8
      return cursor unless cursor < bytes.size && identifier_start_byte?(bytes[cursor.to_i32])
      skip_identifier(bytes, cursor)
    end

    private def skip_number(bytes : Bytes, start : Int64) : Int64
      cursor = start
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        break unless identifier_part_byte?(byte) || byte.in?(0x2e_u8, 0x5f_u8)
        cursor += byte >= 0x80_u8 ? codepoint_width(bytes, cursor.to_i32) : 1_i64
      end
      cursor
    end

    private def pair_at?(bytes : Bytes, start : Int64, value : String) : Bool
      return false if start + value.bytesize > bytes.size
      value.bytes.each_with_index.all? { |byte, offset| bytes[(start + offset).to_i32] == byte }
    end

    private def pair_token(bytes : Bytes, start : Int64) : String?
      # Longest forms first; this keeps compound assignments from exposing a
      # false standalone '=' candidate.
      {"&&=", "||=", "//=", "<<=", ">>=", "::", "=>", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^="}.each do |candidate|
        return candidate if pair_at?(bytes, start, candidate)
      end
      nil
    end

    private def can_end_expression?(token : AssignmentRhsIfToken?) : Bool
      return false unless token
      token = token.not_nil!
      return true if token.text == "<literal>" || token.text.in?(")", "]", "}", "return", "break", "next")
      chars = token.text.chars
      return false if chars.empty?
      first = chars.first
      (first.lowercase? || first == '_' || first.ord > 0x9f) && !KEYWORDS.includes?(token.text)
    end

    private def skip_percent_literal(bytes : Bytes, start : Int64) : Int64?
      cursor = start + 1
      if cursor < bytes.size && bytes[cursor.to_i32].in?(0x71_u8, 0x51_u8, 0x77_u8, 0x57_u8, 0x69_u8, 0x49_u8, 0x78_u8, 0x72_u8)
        cursor += 1
      end
      return nil if cursor >= bytes.size
      opener = bytes[cursor.to_i32]
      return nil if opener.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8) || identifier_part_byte?(opener)
      close = case opener
              when 0x28_u8 then 0x29_u8
              when 0x5b_u8 then 0x5d_u8
              when 0x7b_u8 then 0x7d_u8
              when 0x3c_u8 then 0x3e_u8
              else              opener
              end
      depth = 1_i32
      cursor += 1
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte == 0x5c_u8
          cursor += 2
          next
        elsif opener != close && byte == opener
          depth += 1
        elsif byte == close
          depth -= 1
          return cursor + 1 if depth == 0
        end
        cursor += 1
      end
      bytes.size.to_i64
    end

    private def skip_regex(bytes : Bytes, start : Int64) : Int64?
      cursor = start + 1
      in_class = false
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte == 0x5c_u8
          cursor += 2
          next
        elsif byte == 0x5b_u8
          in_class = true
        elsif byte == 0x5d_u8
          in_class = false
        elsif byte == 0x2f_u8 && !in_class
          cursor += 1
          while cursor < bytes.size && bytes[cursor.to_i32].in?(0x69_u8, 0x6d_u8, 0x78_u8)
            cursor += 1
          end
          return cursor
        end
        cursor += 1
      end
      nil
    end
  end
end
