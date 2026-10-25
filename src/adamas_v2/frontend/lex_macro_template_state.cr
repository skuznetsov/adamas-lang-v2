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
    getter percent_allow_interpolation : Bool
    getter heredoc_terminator : String?
    getter heredoc_allow_indent : Bool
    getter pending_heredoc_terminator : String?
    getter pending_heredoc_allow_indent : Bool
    getter nest_depth : Int32
    getter line_prefix_is_space : Bool
    getter whitespace : Bool
    getter beginning_of_line : Bool

    def initialize(
      @mode : LexMacroTemplateLexicalMode = LexMacroTemplateLexicalMode::Code,
      @escaped : Bool = false,
      @delimiter : UInt8? = nil,
      @closing_delimiter : UInt8? = nil,
      @delimiter_depth : Int32 = 0,
      @percent_allow_escapes : Bool = false,
      @percent_allow_interpolation : Bool = false,
      @heredoc_terminator : String? = nil,
      @heredoc_allow_indent : Bool = false,
      @pending_heredoc_terminator : String? = nil,
      @pending_heredoc_allow_indent : Bool = false,
      @nest_depth : Int32 = 0,
      @line_prefix_is_space : Bool = true,
      @whitespace : Bool = true,
      @beginning_of_line : Bool = true,
    )
    end

    def same?(other : LexMacroTemplateLexicalState) : Bool
      @mode == other.mode && @escaped == other.escaped &&
        @delimiter == other.delimiter && @closing_delimiter == other.closing_delimiter &&
        @delimiter_depth == other.delimiter_depth && @percent_allow_escapes == other.percent_allow_escapes &&
        @percent_allow_interpolation == other.percent_allow_interpolation &&
        @heredoc_terminator == other.heredoc_terminator &&
        @heredoc_allow_indent == other.heredoc_allow_indent &&
        @pending_heredoc_terminator == other.pending_heredoc_terminator &&
        @pending_heredoc_allow_indent == other.pending_heredoc_allow_indent &&
        @nest_depth == other.nest_depth && @line_prefix_is_space == other.line_prefix_is_space &&
        @whitespace == other.whitespace && @beginning_of_line == other.beginning_of_line
    end

    def with(
      mode : LexMacroTemplateLexicalMode = @mode,
      escaped : Bool = @escaped,
      delimiter : UInt8? = @delimiter,
      closing_delimiter : UInt8? = @closing_delimiter,
      delimiter_depth : Int32 = @delimiter_depth,
      percent_allow_escapes : Bool = @percent_allow_escapes,
      percent_allow_interpolation : Bool = @percent_allow_interpolation,
      heredoc_terminator : String? = @heredoc_terminator,
      heredoc_allow_indent : Bool = @heredoc_allow_indent,
      pending_heredoc_terminator : String? = @pending_heredoc_terminator,
      pending_heredoc_allow_indent : Bool = @pending_heredoc_allow_indent,
      nest_depth : Int32 = @nest_depth,
      line_prefix_is_space : Bool = @line_prefix_is_space,
      whitespace : Bool = @whitespace,
      beginning_of_line : Bool = @beginning_of_line,
    ) : self
      LexMacroTemplateLexicalState.new(
        mode, escaped, delimiter, closing_delimiter, delimiter_depth, percent_allow_escapes,
        percent_allow_interpolation,
        heredoc_terminator, heredoc_allow_indent, pending_heredoc_terminator,
        pending_heredoc_allow_indent, nest_depth, line_prefix_is_space,
        whitespace, beginning_of_line
      )
    end
  end
end
