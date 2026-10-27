module AdamasV2
  # Macro templates have a raw-text mode between embedded {{...}} / {%...%}
  # fragments. Control ownership is changed by the parser, because only the
  # parser knows whether a wrapper is an if/for/else/end production.
  private enum LexMacroTemplateControlKind
    If
    For
    Begin
    Case
    Definition
    TypeDeclaration
    Macro
    Block
  end

  private enum LexMacroTemplateLexicalMode
    Code
    DoubleQuoted
    SingleQuoted
    Comment
    PercentLiteral
    Heredoc
  end

  # A raw host literal is suspended while its `#{...}` body is scanned as code.
  # The previous link makes nested host interpolation checkpoint-safe without
  # mutating an array shared by speculative cursors.
  private class LexMacroTemplateHostInterpolationFrame
    getter mode : LexMacroTemplateLexicalMode
    getter delimiter : UInt8?
    getter closing_delimiter : UInt8?
    getter delimiter_depth : Int32
    getter percent_allow_escapes : Bool
    getter heredoc_terminator : String?
    getter heredoc_allow_indent : Bool
    getter pending_heredoc_terminator : String?
    getter pending_heredoc_allow_indent : Bool
    getter brace_depth : Int32
    getter previous : LexMacroTemplateHostInterpolationFrame?

    def initialize(
      @mode : LexMacroTemplateLexicalMode,
      @delimiter : UInt8?,
      @closing_delimiter : UInt8?,
      @delimiter_depth : Int32,
      @percent_allow_escapes : Bool,
      @heredoc_terminator : String?,
      @heredoc_allow_indent : Bool,
      @pending_heredoc_terminator : String?,
      @pending_heredoc_allow_indent : Bool,
      @brace_depth : Int32,
      @previous : LexMacroTemplateHostInterpolationFrame?,
    )
    end

    def with_brace_depth(depth : Int32) : self
      LexMacroTemplateHostInterpolationFrame.new(
        @mode, @delimiter, @closing_delimiter, @delimiter_depth, @percent_allow_escapes,
        @heredoc_terminator, @heredoc_allow_indent, @pending_heredoc_terminator,
        @pending_heredoc_allow_indent, depth, @previous
      )
    end

    def same_frame?(other : LexMacroTemplateHostInterpolationFrame) : Bool
      @mode == other.mode && @delimiter == other.delimiter &&
        @closing_delimiter == other.closing_delimiter && @delimiter_depth == other.delimiter_depth &&
        @percent_allow_escapes == other.percent_allow_escapes &&
        @heredoc_terminator == other.heredoc_terminator &&
        @heredoc_allow_indent == other.heredoc_allow_indent &&
        @pending_heredoc_terminator == other.pending_heredoc_terminator &&
        @pending_heredoc_allow_indent == other.pending_heredoc_allow_indent &&
        @brace_depth == other.brace_depth
    end
  end

  # Small lexical carry used only to decide which bare `end` can close a
  # macro declaration. The existing scanner remains the token source for
  # embedded wrapper bodies; this state only spans opaque template text.
  private struct LexMacroTemplateLexicalState
    getter mode : LexMacroTemplateLexicalMode
    getter escaped : Bool
    getter delimiter : UInt8?
    getter closing_delimiter : UInt8?
    getter delimiter_depth : Int32
    getter percent_allow_escapes : Bool
    getter heredoc_terminator : String?
    getter heredoc_allow_indent : Bool
    getter pending_heredoc_terminator : String?
    getter pending_heredoc_allow_indent : Bool
    getter nest_depth : Int32
    getter line_prefix_is_space : Bool
    getter whitespace : Bool
    getter beginning_of_line : Bool
    getter host_interpolations : LexMacroTemplateHostInterpolationFrame?

    def initialize(
      @mode : LexMacroTemplateLexicalMode = LexMacroTemplateLexicalMode::Code,
      @escaped : Bool = false,
      @delimiter : UInt8? = nil,
      @closing_delimiter : UInt8? = nil,
      @delimiter_depth : Int32 = 0,
      @percent_allow_escapes : Bool = false,
      @heredoc_terminator : String? = nil,
      @heredoc_allow_indent : Bool = false,
      @pending_heredoc_terminator : String? = nil,
      @pending_heredoc_allow_indent : Bool = false,
      @nest_depth : Int32 = 0,
      @line_prefix_is_space : Bool = true,
      @whitespace : Bool = true,
      @beginning_of_line : Bool = true,
      @host_interpolations : LexMacroTemplateHostInterpolationFrame? = nil,
    )
    end

    def same?(other : LexMacroTemplateLexicalState) : Bool
      @mode == other.mode && @escaped == other.escaped &&
        @delimiter == other.delimiter && @closing_delimiter == other.closing_delimiter &&
        @delimiter_depth == other.delimiter_depth && @percent_allow_escapes == other.percent_allow_escapes &&
        @heredoc_terminator == other.heredoc_terminator &&
        @heredoc_allow_indent == other.heredoc_allow_indent &&
        @pending_heredoc_terminator == other.pending_heredoc_terminator &&
        @pending_heredoc_allow_indent == other.pending_heredoc_allow_indent &&
        @nest_depth == other.nest_depth && @line_prefix_is_space == other.line_prefix_is_space &&
        @whitespace == other.whitespace && @beginning_of_line == other.beginning_of_line &&
        same_host_interpolations?(@host_interpolations, other.host_interpolations)
    end

    def with(
      mode : LexMacroTemplateLexicalMode = @mode,
      escaped : Bool = @escaped,
      delimiter : UInt8? = @delimiter,
      closing_delimiter : UInt8? = @closing_delimiter,
      delimiter_depth : Int32 = @delimiter_depth,
      percent_allow_escapes : Bool = @percent_allow_escapes,
      heredoc_terminator : String? = @heredoc_terminator,
      heredoc_allow_indent : Bool = @heredoc_allow_indent,
      pending_heredoc_terminator : String? = @pending_heredoc_terminator,
      pending_heredoc_allow_indent : Bool = @pending_heredoc_allow_indent,
      nest_depth : Int32 = @nest_depth,
      line_prefix_is_space : Bool = @line_prefix_is_space,
      whitespace : Bool = @whitespace,
      beginning_of_line : Bool = @beginning_of_line,
      host_interpolations : LexMacroTemplateHostInterpolationFrame? = @host_interpolations,
    ) : self
      LexMacroTemplateLexicalState.new(
        mode, escaped, delimiter, closing_delimiter, delimiter_depth, percent_allow_escapes,
        heredoc_terminator, heredoc_allow_indent, pending_heredoc_terminator,
        pending_heredoc_allow_indent, nest_depth, line_prefix_is_space,
        whitespace, beginning_of_line, host_interpolations
      )
    end

    def host_interpolation_active? : Bool
      !@host_interpolations.nil?
    end

    def host_interpolation_brace_depth : Int32
      (@host_interpolations || raise ArgumentError.new("macro host interpolation stack is empty")).brace_depth
    end

    def push_host_interpolation : self
      frame = LexMacroTemplateHostInterpolationFrame.new(
        @mode, @delimiter, @closing_delimiter, @delimiter_depth, @percent_allow_escapes,
        @heredoc_terminator, @heredoc_allow_indent, @pending_heredoc_terminator,
        @pending_heredoc_allow_indent, 0, @host_interpolations
      )
      # `#` consumes any preceding escape in Pin's macro lexer. Keep global
      # nesting and line/trivia carry live while switching only literal state.
      self.with(mode: LexMacroTemplateLexicalMode::Code, escaped: false,
        delimiter: nil, closing_delimiter: nil, delimiter_depth: 0,
        percent_allow_escapes: false, heredoc_terminator: nil, heredoc_allow_indent: false,
        pending_heredoc_terminator: nil, pending_heredoc_allow_indent: false,
        line_prefix_is_space: false, whitespace: true, beginning_of_line: false,
        host_interpolations: frame)
    end

    def with_host_interpolation_brace_depth(depth : Int32) : self
      frame = @host_interpolations || raise ArgumentError.new("macro host interpolation stack is empty")
      self.with(host_interpolations: frame.with_brace_depth(depth))
    end

    def pop_host_interpolation : self
      frame = @host_interpolations || raise ArgumentError.new("macro host interpolation stack is empty")
      # Preserve global code/line bookkeeping from the interpolation body.
      self.with(mode: frame.mode, escaped: false, delimiter: frame.delimiter,
        closing_delimiter: frame.closing_delimiter, delimiter_depth: frame.delimiter_depth,
        percent_allow_escapes: frame.percent_allow_escapes,
        heredoc_terminator: frame.heredoc_terminator,
        heredoc_allow_indent: frame.heredoc_allow_indent,
        pending_heredoc_terminator: frame.pending_heredoc_terminator,
        pending_heredoc_allow_indent: frame.pending_heredoc_allow_indent,
        host_interpolations: frame.previous)
    end

    private def same_host_interpolations?(
      left : LexMacroTemplateHostInterpolationFrame?,
      right : LexMacroTemplateHostInterpolationFrame?,
    ) : Bool
      loop do
        return left.nil? && right.nil? if left.nil? || right.nil?
        return true if left.not_nil!.same?(right.not_nil!)
        return false unless left.not_nil!.same_frame?(right.not_nil!)
        left = left.not_nil!.previous
        right = right.not_nil!.previous
      end
    end
  end
end
