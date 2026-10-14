module AdamasV2
  # Compatibility decisions that depend on already scanned token/trivia
  # history. This policy is separate from explicit parser cursor decisions.
  private class LexerLegacyPolicy
    @bytes : Bytes

    def initialize(@bytes : Bytes)
    end

    def colon_annotation_context?(history : LexScanHistory?, position : Int32) : Bool
      previous = previous_token(history)
      return false unless previous
      token = previous.not_nil!.candidate
      kind = token.token_kind.not_nil!

      return enum_base_colon_context?(history) if kind.constant?

      operator_method_name = method_operator_name_token?(kind) && method_definition_name_before?(previous)
      return false unless kind.in?(LexTokenKind::Identifier, LexTokenKind::InstanceVariable, LexTokenKind::ClassVariable, LexTokenKind::RightParen) || operator_method_name

      cursor = position + 1
      while cursor < @bytes.size
        byte = @bytes[cursor]
        if byte.in?(0x20_u8, 0x09_u8, 0x0a_u8)
          cursor += 1
        elsif byte == 0x0d_u8 && cursor + 1 < @bytes.size && @bytes[cursor + 1] == 0x0a_u8
          cursor += 2
        elsif byte == 0x23_u8
          cursor += 1
          while cursor < @bytes.size && @bytes[cursor] != 0x0a_u8
            cursor += 1
          end
        else
          codepoint = codepoint_at(cursor)[0]
          return constant_start?(codepoint) || self_receiver_result_type_context?(cursor, history) ||
            self_method_parameter_type_context?(cursor, history) || missing_method_type_path_context?(cursor, history)
        end
      end
      self_receiver_result_type_context?(cursor, history) || self_method_parameter_type_context?(cursor, history) ||
        missing_method_type_path_context?(cursor, history)
    end

    def compound_assignment_at?(position : Int32, history : LexScanHistory?) : Bool
      return false unless matches_ascii?(position, "+=") || matches_ascii?(position, "-=") || matches_ascii?(position, "*=")

      node = history
      while current = node
        candidate = current.candidate
        case candidate.event_kind
        when LexScanCandidateKind::Trivia
          trivia = candidate.trivia_kind.not_nil!
          return false if trivia.newline?
          return false unless trivia.horizontal_space? || trivia.comment?
        when LexScanCandidateKind::Token
          return candidate.token_kind.not_nil!.in?(LexTokenKind::Identifier, LexTokenKind::ClassVariable)
        else
          return false
        end
        node = current.previous
      end
      false
    end

    private def previous_token(start : LexScanHistory?) : LexScanHistory?
      node = start
      while current = node
        return current if current.candidate.event_kind.token?
        node = current.previous
      end
      nil
    end

    private def self_receiver_result_type_context?(cursor : Int32, history : LexScanHistory?) : Bool
      return false unless matches_ascii?(cursor, "self") && !identifier_part_or_end_at?(cursor + 4)
      previous = previous_header_token(history)
      return false unless previous
      candidate = previous.not_nil!.candidate
      return false unless method_name_token?(candidate.token_kind.not_nil!)
      receiver_method_definition_name_before?(previous)
    end

    private def receiver_method_definition_name_before?(name : LexScanHistory?) : Bool
      return false unless name
      name_candidate = name.not_nil!.candidate
      return false unless name_candidate.event_kind.token? && method_name_token?(name_candidate.token_kind.not_nil!)
      dot = previous_header_token(name.not_nil!.previous)
      return false unless dot && dot.not_nil!.candidate.token_kind.try(&.dot?)
      receiver = previous_header_token(dot.not_nil!.previous)
      return false unless receiver
      receiver_token = receiver.not_nil!.candidate
      return false unless receiver_token.token_kind.try(&.keyword?) && receiver_token.token_value == "self"
      definition = previous_header_token(receiver.not_nil!.previous)
      return false unless definition
      definition_token = definition.not_nil!.candidate
      definition_token.token_kind.try(&.keyword?) == true && definition_token.token_value == "def"
    end

    private def self_method_parameter_type_context?(cursor : Int32, history : LexScanHistory?) : Bool
      return false unless matches_ascii?(cursor, "self") && !identifier_part_or_end_at?(cursor + 4)
      parameter = previous_header_token(history)
      return false unless parameter
      candidate = parameter.not_nil!.candidate
      return false unless candidate.token_kind.try { |kind| kind.in?(LexTokenKind::Identifier, LexTokenKind::InstanceVariable) }
      !method_name_before_parameter_open?(parameter).nil?
    end

    private def missing_method_type_path_context?(cursor : Int32, history : LexScanHistory?) : Bool
      return false unless missing_type_boundary?(cursor)
      previous = previous_header_token(history)
      return false unless previous
      candidate = previous.not_nil!.candidate
      kind = candidate.token_kind.not_nil!

      return true if method_name_token?(kind) && method_definition_name_before?(previous)
      return !method_name_before_signature_paren?(previous).nil? if kind.right_paren?
      return false unless kind.in?(LexTokenKind::Identifier, LexTokenKind::InstanceVariable)
      !method_name_before_parameter_open?(previous).nil?
    end

    private def method_name_before_signature_paren?(last : LexScanHistory?) : LexScanHistory?
      depth = 0
      node = last
      while current = node
        candidate = current.candidate
        if candidate.event_kind.trivia?
          return nil if candidate.trivia_kind.not_nil!.newline?
        elsif candidate.event_kind.token?
          kind = candidate.token_kind.not_nil!
          return nil if kind.semicolon?
          if kind.right_paren?
            depth += 1
          elsif kind.left_paren?
            return nil if depth == 0
            depth -= 1
            if depth == 0
              name = previous_header_token(current.previous)
              return name if name && method_definition_name_before?(name)
              return nil
            end
          end
        end
        node = current.previous
      end
      nil
    end

    private def method_name_before_parameter_open?(last : LexScanHistory?) : LexScanHistory?
      depth = 0
      node = last
      while current = node
        candidate = current.candidate
        if candidate.event_kind.trivia?
          return nil if candidate.trivia_kind.not_nil!.newline?
        elsif candidate.event_kind.token?
          token = candidate.token_kind.not_nil!
          return nil if token.semicolon?
          if token.right_paren?
            depth += 1
          elsif token.left_paren?
            if depth == 0
              name = previous_header_token(current.previous)
              return name if name && method_definition_name_before?(name)
              return nil
            end
            depth -= 1
          end
          return nil if depth == 0 && token.keyword? && candidate.token_value == "def"
        end
        node = current.previous
      end
      nil
    end

    private def method_definition_name_before?(name : LexScanHistory?) : Bool
      return false unless name
      candidate = name.not_nil!.candidate
      return false unless candidate.event_kind.token? && method_name_token?(candidate.token_kind.not_nil!)
      keyword = previous_header_token(name.not_nil!.previous)
      return false unless keyword
      token = keyword.not_nil!.candidate
      return true if token.token_kind.try(&.keyword?) && token.token_value == "def"
      return false unless token.token_kind.try(&.dot?)
      receiver = previous_header_token(keyword.not_nil!.previous)
      return false unless receiver
      receiver_token = receiver.not_nil!.candidate
      return false unless receiver_token.token_kind.try(&.keyword?) && receiver_token.token_value == "self"
      definition = previous_header_token(receiver.not_nil!.previous)
      return false unless definition
      definition_token = definition.not_nil!.candidate
      definition_token.token_kind.try(&.keyword?) == true && definition_token.token_value == "def"
    end

    private def method_name_token?(kind : LexTokenKind) : Bool
      kind.identifier? || method_operator_name_token?(kind)
    end

    private def method_operator_name_token?(kind : LexTokenKind) : Bool
      kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::Less, LexTokenKind::LessEqual,
        LexTokenKind::Greater, LexTokenKind::GreaterEqual)
    end

    private def previous_header_token(start : LexScanHistory?) : LexScanHistory?
      node = start
      while current = node
        candidate = current.candidate
        if candidate.event_kind.token?
          return nil if candidate.token_kind.not_nil!.semicolon?
          return current
        elsif candidate.event_kind.trivia?
          return nil if candidate.trivia_kind.not_nil!.newline?
        else
          return nil
        end
        node = current.previous
      end
      nil
    end

    private def missing_type_boundary?(cursor : Int32) : Bool
      return true if cursor >= @bytes.size
      return true if @bytes[cursor].in?(0x29_u8, 0x2c_u8, 0x3b_u8)
      {"end", "else", "elsif", "then"}.any? do |keyword|
        matches_ascii?(cursor, keyword) && !identifier_part_or_end_at?(cursor + keyword.bytesize)
      end
    end

    private def enum_base_colon_context?(history : LexScanHistory?) : Bool
      node = history
      while current = node
        candidate = current.candidate
        if candidate.event_kind.trivia?
          return false if candidate.trivia_kind.not_nil!.newline?
        elsif candidate.event_kind.token?
          token = candidate.token_kind.not_nil!
          return true if token.keyword? && candidate.token_value == "enum"
          return false unless token.constant? || token.double_colon?
        end
        node = current.previous
      end
      false
    end

    private def identifier_part_or_end_at?(position : Int32) : Bool
      return false if position >= @bytes.size
      byte = @bytes[position]
      return true if byte.in?(0x3f_u8, 0x21_u8)
      identifier_part?(codepoint_at(position)[0])
    end

    private def identifier_part?(codepoint : Int32) : Bool
      identifier_start?(codepoint) || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    private def identifier_start?(codepoint : Int32) : Bool
      ascii_letter?(codepoint) || codepoint == 0x5f || codepoint > 0x9f
    end

    private def constant_start?(codepoint : Int32) : Bool
      char = codepoint.unsafe_chr
      char.uppercase? || char.titlecase?
    end

    private def ascii_letter?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a)
    end

    private def codepoint_at(position : Int32) : Tuple(Int32, Int32)
      first = @bytes[position].to_i32
      if first < 0x80
        {first, 1}
      elsif first < 0xe0
        second = @bytes[position + 1].to_i32
        {((first & 0x1f) << 6) | (second & 0x3f), 2}
      elsif first < 0xf0
        second = @bytes[position + 1].to_i32
        third = @bytes[position + 2].to_i32
        {((first & 0x0f) << 12) | ((second & 0x3f) << 6) | (third & 0x3f), 3}
      else
        second = @bytes[position + 1].to_i32
        third = @bytes[position + 2].to_i32
        fourth = @bytes[position + 3].to_i32
        {((first & 0x07) << 18) | ((second & 0x3f) << 12) | ((third & 0x3f) << 6) | (fourth & 0x3f), 4}
      end
    end

    private def matches_ascii?(start : Int32, text : String) : Bool
      raw = text.to_slice
      return false if start + raw.size > @bytes.size
      raw.size.times do |index|
        return false if @bytes[start + index] != raw[index]
      end
      true
    end
  end
end
