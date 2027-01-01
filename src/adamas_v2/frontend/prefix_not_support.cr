require "set"

module AdamasV2
  # A framed source-origin index for prefix bang tokens. Syntax and precedence
  # remain the parser's responsibility; this index only excludes bangs that
  # occur in literal text, comments, identifier suffixes, member access, or
  # unsupported source regions.
  private class PrefixNotSourceIndex
    private enum PreviousToken
      Start
      Identifier
      PrefixKeyword
      Dot
      PrefixOperator
      OpeningDelimiter
      Comma
      Bang
      Other
      StatementBoundary
    end

    PREFIX_KEYWORDS = {
      "if", "elsif", "else", "unless", "while", "until", "case", "when", "then", "do", "return", "break", "next", "yield",
    }

    @revision : SourceRevision
    @prefix_bang_offsets : Set(Int64)
    @match_openers : Set(Int64)
    @experimental_adamas : Bool

    def initialize(
      @revision : SourceRevision,
      @macro_nodes : Array(SyntaxNode)? = nil,
      @logical_word_starts : Set(Int64)? = nil,
      *,
      @experimental_adamas : Bool = false,
    )
      @prefix_bang_offsets = Set(Int64).new
      @match_openers = SyntaxSourceLayout.match_opener_starts(@macro_nodes, @experimental_adamas)
      index_framed_prefix_tokens
    end

    def prefix_token_at?(offset : Int64) : Bool
      offset >= 0 && offset < @revision.byte_size && @prefix_bang_offsets.includes?(offset)
    end

    private def index_framed_prefix_tokens : Nil
      facts = RevisionLexicalFacts.new(@revision, include_prefix_code_tokens: true, macro_nodes: @macro_nodes)
      source_end = facts.prefix_code_end_byte
      candidates = [] of Int64
      admitted_scopes = Set(Int32).new
      admitted_literal_atoms = {} of Int32 => Set(Int64)

      facts.prefix_code_scopes.each do |scope|
        unless scope.root
          next unless scope.parent_literal_kind.in?("string", "regex", "command", "macro")
          parent_scope_id = scope.parent_scope_id
          parent_literal_start = scope.parent_literal_start_byte
          next unless parent_scope_id && parent_literal_start
          next unless admitted_scopes.includes?(parent_scope_id)
          next unless admitted_literal_atoms[parent_scope_id]?.try(&.includes?(parent_literal_start)) == true
        end
        next if scope.start_byte >= source_end

        scope_candidates = [] of Int64
        scope_context_end = source_end
        atoms_by_span = {} of Tuple(Int64, Int64) => RevisionLexicalPrefixAtom
        macro_atoms = [] of RevisionLexicalPrefixAtom
        scope.atoms.each do |atom|
          atoms_by_span[{atom.start_byte, atom.finish_byte}] = atom
          macro_atoms << atom if atom.kind == "macro"
        end

        previous = PreviousToken::Start
        previous_finish = scope.start_byte
        macro_atom_index = 0
        tokens = scope.tokens
        tokens.each_with_index do |token, index|
          break if token.end_byte > source_end

          # Authenticated MacroDef ranges are opaque atoms without ordinary
          # tokens. Advance over them explicitly so their bytes do not look
          # like an unsupported gap that truncates later prefix facts.
          macro_atom_valid = true
          while macro_atom = macro_atoms[macro_atom_index]?
            break if macro_atom.start_byte >= token.start_byte
            unless macro_atom.start_byte >= previous_finish &&
                   macro_atom.finish_byte > macro_atom.start_byte &&
                   macro_atom.finish_byte <= token.start_byte &&
                   safe_trivia_gap?(previous_finish, macro_atom.start_byte)
              scope_context_end = Math.min(scope_context_end, previous_finish)
              macro_atom_valid = false
              break
            end
            previous = PreviousToken::Other
            previous_finish = macro_atom.finish_byte
            macro_atom_index += 1
          end
          break unless macro_atom_valid

          unless safe_trivia_gap?(previous_finish, token.start_byte)
            scope_context_end = Math.min(scope_context_end, previous_finish)
            break
          end

          atom = atoms_by_span[{token.start_byte, token.end_byte}]?
          if atom && atom.kind == "percent"
            scope_context_end = Math.min(scope_context_end, token.start_byte)
            break
          end

          if token.text == "!" && !following_tilde?(token, tokens, index)
            # `f !a` negates an argument, as the gap separates the sign from `f`.
            if prefix_position?(previous, token.line_before) || (previous.identifier? && previous_finish < token.start_byte)
              scope_candidates << token.start_byte
              previous = PreviousToken::Bang
            else
              previous = PreviousToken::Other
            end
          else
            next_previous = previous_token_after(token, atom, previous)
            unless next_previous
              scope_context_end = Math.min(scope_context_end, token.start_byte)
              break
            end
            previous = next_previous
          end

          previous_finish = token.end_byte
        end

        scope_candidates.each do |offset|
          candidates << offset if offset < scope_context_end
        end

        admitted_scopes << scope.scope_id
        literal_atoms = Set(Int64).new
        scope.atoms.each do |atom|
          if atom.kind.in?("string", "regex", "command", "macro") && atom.finish_byte <= scope_context_end
            literal_atoms << atom.start_byte
          end
        end
        admitted_literal_atoms[scope.scope_id] = literal_atoms
      end

      candidates.each do |offset|
        @prefix_bang_offsets << offset if offset < source_end
      end
    end

    private def previous_token_after(
      token : NamedCallArgumentsInterpolationToken,
      atom : RevisionLexicalPrefixAtom?,
      previous : PreviousToken,
    ) : PreviousToken?
      text = token.text

      if atom
        return PreviousToken::Other if atom.kind.in?("string", "character", "regex", "command")
        return nil
      end

      if text == "<literal>"
        return previous_token_after_literal_placeholder(token)
      end

      if token.identifier
        return PreviousToken::PrefixOperator if @logical_word_starts.try(&.includes?(token.start_byte))
        return PreviousToken::PrefixKeyword if !previous.dot? &&
                                               (PREFIX_KEYWORDS.includes?(text) || @experimental_adamas && text == "try" ||
                                               text == "match" && @match_openers.includes?(token.start_byte))
        return PreviousToken::Identifier
      end

      case text
      when ";"
        PreviousToken::StatementBoundary
      when ","
        PreviousToken::Comma
      when "(", "[", "@[", "{", "{%"
        PreviousToken::OpeningDelimiter
      when ")", "]", "}", "%}", "$~", "$?"
        PreviousToken::Other
      when ".", "..", "...", "&.", "::"
        PreviousToken::Dot
      when "!", "!=", "!~"
        PreviousToken::PrefixOperator
      else
        if prefix_operator_token?(text)
          PreviousToken::PrefixOperator
        else
          nil
        end
      end
    end

    private def previous_token_after_literal_placeholder(token : NamedCallArgumentsInterpolationToken) : PreviousToken?
      first = @revision.byte_at(token.start_byte)
      if first.in?(0x30_u8..0x39_u8)
        PreviousToken::Other
      elsif first == 0x40_u8
        cursor = token.start_byte + 1
        if cursor < token.end_byte && @revision.byte_at(cursor) == 0x40_u8
          cursor += 1
        end
        return nil if cursor >= token.end_byte
        return nil unless identifier_start_byte?(@revision.byte_at(cursor))
        PreviousToken::Identifier
      else
        # Dollar variables and unrecognized opaque tokens were outside the old
        # prefix-origin slice; keep them as a fail-closed boundary.
        nil
      end
    end

    private def prefix_position?(previous : PreviousToken, line_before : Bool) : Bool
      return false if previous.dot?
      return true if line_before

      previous.in?(PreviousToken::Start, PreviousToken::PrefixKeyword,
        PreviousToken::PrefixOperator, PreviousToken::OpeningDelimiter,
        PreviousToken::Comma, PreviousToken::Bang, PreviousToken::StatementBoundary)
    end

    private def following_tilde?(token : NamedCallArgumentsInterpolationToken, tokens : Array(NamedCallArgumentsInterpolationToken), index : Int32) : Bool
      following = tokens[index + 1]?
      !!(following && following.text == "~" && following.start_byte == token.end_byte)
    end

    private def prefix_operator_token?(text : String) : Bool
      return false if text.empty?
      text.starts_with?("=") || text.starts_with?(":") || text.starts_with?("+") ||
        text.starts_with?("-") || text.starts_with?("*") || text.starts_with?("/") ||
        text == "%" || text.starts_with?("&") || text.starts_with?("|") || text.starts_with?("^") ||
        text.starts_with?("~") || text.starts_with?("<") ||
        text.starts_with?(">") || text.starts_with?("?")
    end

    private def safe_trivia_gap?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8
          cursor += 1
        when 0x0d_u8
          return false if cursor + 1 >= end_byte || @revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          return false if ascii_at?(cursor, "#<loc:")
          cursor += 1
          while cursor < end_byte && !@revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
            cursor += 1
          end
          if cursor < end_byte && @revision.byte_at(cursor) == 0x0d_u8
            return false if cursor + 1 >= end_byte || @revision.byte_at(cursor + 1) != 0x0a_u8
            cursor += 2
          elsif cursor < end_byte
            cursor += 1
          end
        else
          # Form feeds, NUL, and unknown bytes are not prefix trivia.
          return false
        end
      end
      true
    end

    private def identifier_start_byte?(byte : UInt8) : Bool
      byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte == 0x5f_u8 || byte >= 0x80_u8
    end

    private def ascii_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end
  end
end
