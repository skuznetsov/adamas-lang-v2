module AdamasV2
  # Byte-derived facts for the supported postfix-control receiver brace form.
  # No candidate SyntaxNode field participates in this scan.
  private struct ReceiverBracePostfixControlSourceFact
    getter keyword : String
    getter keyword_start_byte : Int64
    getter keyword_end_byte : Int64
    getter condition_start_byte : Int64
    getter condition_end_byte : Int64
    getter receiver_start_byte : Int64
    getter method_name_start_byte : Int64
    getter method_name_end_byte : Int64
    getter brace_start_byte : Int64
    getter brace_end_byte : Int64
    getter header_start_byte : Int64
    getter header_end_byte : Int64
    getter parameter_name : String
    getter parameter_start_byte : Int64
    getter parameter_end_byte : Int64
    getter body_start_byte : Int64
    getter body_end_byte : Int64

    def initialize(
      @keyword : String,
      @keyword_start_byte : Int64,
      @keyword_end_byte : Int64,
      @condition_start_byte : Int64,
      @condition_end_byte : Int64,
      @receiver_start_byte : Int64,
      @method_name_start_byte : Int64,
      @method_name_end_byte : Int64,
      @brace_start_byte : Int64,
      @brace_end_byte : Int64,
      @header_start_byte : Int64,
      @header_end_byte : Int64,
      @parameter_name : String,
      @parameter_start_byte : Int64,
      @parameter_end_byte : Int64,
      @body_start_byte : Int64,
      @body_end_byte : Int64,
    )
    end
  end

  private class ReceiverBracePostfixControlSourceIndex
    @revision : SourceRevision
    @facts : Array(ReceiverBracePostfixControlSourceFact)

    def initialize(@revision : SourceRevision)
      @facts = [] of ReceiverBracePostfixControlSourceFact
      scan if @revision.valid_utf8?
    end

    def facts : Array(ReceiverBracePostfixControlSourceFact)
      @facts.sort_by { |fact| {fact.keyword_start_byte, fact.brace_start_byte} }
    end

    private def scan : Nil
      bytes = @revision.bytes
      cursor = 0_i64
      previous_token = ""
      line_has_token = false

      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8
          cursor += 1
          previous_token = ""
          line_has_token = false
        when 0x0d_u8
          if cursor + 1 < bytes.size && bytes[(cursor + 1).to_i32] == 0x0a_u8
            cursor += 2
            previous_token = ""
            line_has_token = false
          else
            cursor += 1
            previous_token = ""
            line_has_token = false
          end
        when '#'.ord.to_u8
          cursor = skip_comment(bytes, cursor)
        when '"'.ord.to_u8, '\''.ord.to_u8
          cursor = skip_quoted(bytes, cursor, byte)
          previous_token = "literal"
          line_has_token = true
        when ';'.ord.to_u8
          cursor += 1
          previous_token = ""
          line_has_token = false
        else
          if identifier_start?(byte)
            start = cursor
            cursor = scan_identifier(bytes, cursor)
            if cursor < bytes.size && bytes[cursor.to_i32].in?('?'.ord.to_u8, '!'.ord.to_u8)
              cursor += 1
            end
            token = String.new(bytes[start.to_i32...cursor.to_i32])
            if token.in?("if", "unless") && line_has_token && postfix_predecessor?(previous_token) &&
               !receiver_or_suffix_context?(bytes, start, cursor)
              if facts = source_facts_after_control(bytes, token, start, cursor)
                @facts.concat(facts)
                cursor = facts.first.condition_end_byte
                previous_token = "}"
                line_has_token = true
                next
              end
            end
            previous_token = token
            line_has_token = true
          elsif byte.in?(0x30_u8..0x39_u8)
            cursor = scan_number(bytes, cursor)
            previous_token = "number"
            line_has_token = true
          else
            previous_token = byte_token(byte)
            line_has_token = true
            cursor += 1
          end
        end
      end
    end

    private def source_facts_after_control(
      bytes : Bytes,
      keyword : String,
      keyword_start : Int64,
      keyword_end : Int64,
    ) : Array(ReceiverBracePostfixControlSourceFact)?
      condition_start_option = skip_horizontal(bytes, keyword_end)
      return nil unless condition_start_option && condition_start_option < bytes.size.to_i64
      condition_start = condition_start_option.to_i64
      condition_end = source_condition_end(bytes, condition_start)
      return nil unless condition_end && condition_end > condition_start

      cursor = condition_start
      facts = [] of ReceiverBracePostfixControlSourceFact
      while cursor < condition_end
        byte = bytes[cursor.to_i32]
        case byte
        when '"'.ord.to_u8, '\''.ord.to_u8
          cursor = skip_quoted(bytes, cursor, byte)
        when '{'.ord.to_u8
          header = simple_parameter_header(bytes, cursor) || return nil
          call = receiver_call_before_brace(bytes, condition_start, cursor) || return nil
          brace_end = matching_brace(bytes, cursor) || return nil
          body_start = skip_horizontal(bytes, header[1])
          body_end = skip_horizontal_backward(bytes, brace_end - 1, body_start || header[1])
          return nil unless brace_end > cursor && body_start && body_start < body_end &&
                            line_terminator_free?(bytes, header[1], body_end)

          facts << ReceiverBracePostfixControlSourceFact.new(
            keyword,
            keyword_start,
            keyword_end,
            condition_start,
            condition_end,
            call[0],
            call[1],
            call[2],
            cursor,
            brace_end,
            header[0],
            header[1],
            String.new(bytes[header[2].to_i32...header[3].to_i32]),
            header[2],
            header[3],
            body_start,
            body_end
          )
          cursor = brace_end
        else
          cursor += 1
        end
      end
      facts.empty? ? nil : facts
    end

    private def source_condition_end(bytes : Bytes, start : Int64) : Int64?
      cursor = start
      last_significant = start
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        case byte
        when 0x0a_u8, 0x0d_u8, ';'.ord.to_u8, '#'.ord.to_u8
          break
        when '"'.ord.to_u8, '\''.ord.to_u8
          cursor = skip_quoted(bytes, cursor, byte)
          last_significant = cursor
        when '{'.ord.to_u8
          cursor = matching_brace(bytes, cursor) || return nil
          last_significant = cursor
        when 0x20_u8, 0x09_u8
          cursor += 1
        else
          cursor += 1
          last_significant = cursor
        end
      end
      last_significant
    end

    # Returns header start, header end, parameter start, and parameter end.
    private def simple_parameter_header(bytes : Bytes, brace_start : Int64) : Tuple(Int64, Int64, Int64, Int64)?
      cursor = brace_start + 1
      cursor = skip_horizontal(bytes, cursor) || return nil
      return nil unless cursor < bytes.size && bytes[cursor.to_i32] == '|'.ord.to_u8
      header_start = cursor
      cursor += 1
      cursor = skip_horizontal(bytes, cursor) || return nil
      return nil unless cursor < bytes.size && identifier_start?(bytes[cursor.to_i32])
      parameter_start = cursor
      cursor = scan_identifier(bytes, cursor)
      parameter_end = cursor
      cursor = skip_horizontal(bytes, cursor) || return nil
      return nil unless cursor < bytes.size && bytes[cursor.to_i32] == '|'.ord.to_u8
      {header_start, cursor + 1, parameter_start, parameter_end}
    end

    private def receiver_call_before_brace(bytes : Bytes, condition_start : Int64, brace_start : Int64) : Tuple(Int64, Int64, Int64)?
      cursor = brace_start
      cursor = skip_horizontal_backward(bytes, cursor, condition_start)
      name_end = cursor
      if name_end > condition_start && bytes[(name_end - 1).to_i32].in?('?'.ord.to_u8, '!'.ord.to_u8)
        name_end -= 1
      end
      name_start = name_end
      while name_start > condition_start && identifier_part?(bytes[(name_start - 1).to_i32])
        name_start -= 1
      end
      return nil if name_start == name_end

      dot = skip_horizontal_backward(bytes, name_start, condition_start)
      return nil unless dot > condition_start && bytes[(dot - 1).to_i32] == '.'.ord.to_u8
      receiver_end = dot - 1
      receiver_end = skip_horizontal_backward(bytes, receiver_end, condition_start)
      return nil unless receiver_end > condition_start

      receiver_start = source_logical_operand_start(bytes, condition_start, receiver_end) || return nil

      {receiver_start, name_start, cursor}
    end

    private def source_logical_operand_start(bytes : Bytes, start : Int64, finish : Int64) : Int64?
      cursor = start
      operand_start = start
      expected_closers = [] of UInt8

      while cursor < finish
        byte = bytes[cursor.to_i32]
        case byte
        when '"'.ord.to_u8, '\''.ord.to_u8
          quoted_end = skip_quoted(bytes, cursor, byte)
          return nil if quoted_end > finish
          cursor = quoted_end
        when '#'.ord.to_u8
          return nil
        when '('.ord.to_u8
          expected_closers << ')'.ord.to_u8
          cursor += 1
        when '['.ord.to_u8
          expected_closers << ']'.ord.to_u8
          cursor += 1
        when '{'.ord.to_u8
          expected_closers << '}'.ord.to_u8
          cursor += 1
        when ')'.ord.to_u8, ']'.ord.to_u8, '}'.ord.to_u8
          return nil if expected_closers.pop? != byte
          cursor += 1
        when '&'.ord.to_u8, '|'.ord.to_u8
          if expected_closers.empty? && logical_operator_at?(bytes, cursor, finish, byte)
            after_operator = cursor + 2
            operand_start = skip_horizontal(bytes, after_operator) || return nil
            return nil if operand_start >= finish
            cursor = after_operator
          else
            cursor += 1
          end
        else
          cursor += 1
        end
      end

      expected_closers.empty? ? operand_start : nil
    end

    private def logical_operator_at?(bytes : Bytes, cursor : Int64, finish : Int64, operator : UInt8) : Bool
      return false if cursor + 1 >= finish || bytes[(cursor + 1).to_i32] != operator
      return false if cursor + 2 < finish && bytes[(cursor + 2).to_i32] == '='.ord.to_u8

      previous = previous_nonhorizontal(bytes, cursor)
      previous != '.'.ord.to_u8
    end

    private def line_terminator_free?(bytes : Bytes, start : Int64, finish : Int64) : Bool
      cursor = start
      while cursor < finish
        return false if bytes[cursor.to_i32].in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      true
    end

    private def matching_brace(bytes : Bytes, opening : Int64) : Int64?
      depth = 0_i32
      cursor = opening
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        case byte
        when '"'.ord.to_u8, '\''.ord.to_u8
          cursor = skip_quoted(bytes, cursor, byte)
        when '#'.ord.to_u8
          cursor = skip_comment(bytes, cursor)
        when '{'.ord.to_u8
          depth += 1
          cursor += 1
        when '}'.ord.to_u8
          depth -= 1
          cursor += 1
          return cursor if depth == 0
        else
          cursor += 1
        end
      end
      nil
    end

    private def postfix_predecessor?(token : String) : Bool
      return false if token.empty? || token.in?(".", "::", "(", "[", "{", ",", "=", "=>", "|", "&", "&&", "||", "+", "-", "*", "/")
      true
    end

    private def receiver_or_suffix_context?(bytes : Bytes, start : Int64, finish : Int64) : Bool
      before = previous_nonhorizontal(bytes, start)
      after = finish < bytes.size ? bytes[finish.to_i32] : 0_u8
      (before && before.in?('.'.ord.to_u8, ':'.ord.to_u8)) || after.in?('?'.ord.to_u8, '!'.ord.to_u8)
    end

    private def skip_quoted(bytes : Bytes, opening : Int64, quote : UInt8) : Int64
      cursor = opening + 1
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte == '\\'.ord.to_u8
          cursor += 2
        elsif byte == quote
          return cursor + 1
        else
          cursor += 1
        end
      end
      bytes.size.to_i64
    end

    private def skip_comment(bytes : Bytes, opening : Int64) : Int64
      cursor = opening + 1
      while cursor < bytes.size && !bytes[cursor.to_i32].in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      cursor
    end

    private def scan_identifier(bytes : Bytes, start : Int64) : Int64
      cursor = start + 1
      while cursor < bytes.size && identifier_part?(bytes[cursor.to_i32])
        cursor += 1
      end
      cursor
    end

    private def scan_number(bytes : Bytes, start : Int64) : Int64
      cursor = start + 1
      while cursor < bytes.size && (identifier_part?(bytes[cursor.to_i32]) || bytes[cursor.to_i32] == '_'.ord.to_u8)
        cursor += 1
      end
      cursor
    end

    private def skip_horizontal(bytes : Bytes, start : Int64) : Int64?
      cursor = start
      while cursor < bytes.size && bytes[cursor.to_i32].in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    private def skip_horizontal_backward(bytes : Bytes, start : Int64, floor : Int64) : Int64
      cursor = start
      while cursor > floor && bytes[(cursor - 1).to_i32].in?(0x20_u8, 0x09_u8)
        cursor -= 1
      end
      cursor
    end

    private def previous_nonhorizontal(bytes : Bytes, start : Int64) : UInt8?
      cursor = start
      while cursor > 0 && bytes[(cursor - 1).to_i32].in?(0x20_u8, 0x09_u8)
        cursor -= 1
      end
      cursor > 0 ? bytes[(cursor - 1).to_i32] : nil
    end

    private def identifier_start?(byte : UInt8) : Bool
      byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte == '_'.ord.to_u8 || byte >= 0x80_u8
    end

    private def identifier_part?(byte : UInt8) : Bool
      identifier_start?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def byte_token(byte : UInt8) : String
      String.new(Bytes[byte])
    end
  end
end
