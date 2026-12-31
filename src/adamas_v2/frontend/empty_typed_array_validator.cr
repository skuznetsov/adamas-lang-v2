module AdamasV2
  # This index authenticates opening brackets and braces against the shared
  # code tokens. Text inside literals, comments and macro bodies has no such
  # token. In a source that does not scan to its end, only tokens before the
  # first incomplete literal count. A macro marker without its node in the tree
  # ends the scope that contains it, and so does a `<<` that starts a line: it
  # has no left operand, and what follows may be meant as heredoc text.
  private class TypedLiteralSourceIndex
    @openings : Hash(Int64, String)?

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode) = [] of SyntaxNode)
    end

    def authored_open_bracket?(offset : Int64) : Bool
      openings[offset]? == "["
    end

    def authored_open_brace?(offset : Int64) : Bool
      openings[offset]? == "{"
    end

    private def openings : Hash(Int64, String)
      @openings ||= begin
        facts = RevisionLexicalFacts.new(@revision, include_prefix_code_tokens: true, macro_nodes: @nodes)
        owned_markers = @nodes.compact_map do |node|
          node.span.start_byte if node.kind.macro_expression? || node.kind.macro_output_expression?
        end.to_set
        facts.prefix_code_scopes.each_with_object({} of Int64 => String) do |scope, starts|
          tokens = scope.tokens
          tokens.each_with_index do |token, index|
            break if macro_marker?(token, tokens[index + 1]?) && !owned_markers.includes?(token.start_byte)
            break if token.text == "<<" && (index == 0 || token.line_before)
            next if index_symbol?(tokens, index)
            starts[token.start_byte] = token.text if token.text.in?("[", "{")
          end
        end
      end
    end

    # In `call :[]` the brackets name a symbol. A label keeps its colon next to
    # the name, as in `call(items:[] of T)`.
    private def index_symbol?(tokens : Array(NamedCallArgumentsInterpolationToken), index : Int32) : Bool
      token = tokens[index]
      return false unless index > 0 && token.text == "[" && tokens[index - 1].text == ":" &&
                          tokens[index - 1].end_byte == token.start_byte
      closing = tokens[index + 1]?
      return false unless closing && closing.text == "]" && closing.start_byte == token.end_byte

      index == 1 || tokens[index - 2].end_byte != tokens[index - 1].start_byte
    end

    private def macro_marker?(
      token : NamedCallArgumentsInterpolationToken,
      following : NamedCallArgumentsInterpolationToken?,
    ) : Bool
      token.text == "{%" ||
        token.text == "{" && !!(following && following.text == "{" && following.start_byte == token.end_byte)
    end
  end
end
