module AdamasV2
  # Shared name/equal/RHS production. Each adapter selects a distinct syntax
  # identity and header-trivia policy; ownership is authenticated separately.
  private class TypeBindingParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse(keyword : ParseToken, context : StatementContext = StatementContext::TopLevel) : NodeRef
      parse_binding(keyword, context, SyntaxNodeKind::TypeAlias, false, "type alias RHS")
    end

    def parse_exported_alias(keyword : ParseToken, prefix_start : Int64, context : StatementContext = StatementContext::TopLevel) : NodeRef
      parse_binding(keyword, context, SyntaxNodeKind::TypeAlias, false, "type alias RHS", prefix_start)
    end

    def parse_lib_type_def(keyword : ParseToken, context : StatementContext = StatementContext::TopLevel) : NodeRef
      parse_binding(keyword, context, SyntaxNodeKind::LibTypeDef, true, "lib type RHS")
    end

    private def parse_binding(
      keyword : ParseToken,
      context : StatementContext,
      kind : SyntaxNodeKind,
      allow_complete_header_trivia : Bool,
      description : String,
      prefix_start : Int64? = nil,
    ) : NodeRef
      @session.consume_item
      skip_header_gap(allow_complete_header_trivia)
      name_description = kind.type_alias? ? "type alias name" : "lib type definition name"
      name = @expressions.parse_path(name_description)
      name_node = @session.node_for(name)
      unless !name_node.path_is_absolute && name_node.children.size == 1
        message = kind.type_alias? ? "type-alias names must be one unqualified Path segment" : "lib type-definition names must be one unqualified Path segment"
        @session.unsupported(name_node.span, message)
      end

      skip_header_gap(allow_complete_header_trivia)
      equals = @session.current_token
      unless equals && equals.kind.assign?
        item = @session.current_item
        message = kind.type_alias? ? "type alias requires an exact equals sign" : "lib type definition requires an exact equals sign"
        @session.unsupported(item ? item.span : @session.eof_span, message)
      end
      @session.consume_item
      skip_header_gap(allow_complete_header_trivia)
      value = @expressions.parse_type_alias_rhs(description, context)
      value_node = @session.node_for(value)

      @session.append(
        kind,
        @session.source_span(prefix_start || keyword.span.start_byte, value_node.span.end_byte),
        children: [name, value]
      )
    end

    private def skip_header_gap(allow_complete_syntax_trivia : Bool) : Nil
      unless allow_complete_syntax_trivia
        @session.skip_horizontal_space
        return
      end

      loop do
        trivia = @session.raw_item_at(0).as?(ParseTrivia)
        break unless trivia && (trivia.kind.horizontal_space? || trivia.kind.newline? || trivia.kind.comment?)
        @session.advance_raw(1)
      end
    end
  end

  # Existing aliases retain their horizontal-only header spelling at every
  # owner, including the LibBody adapter.
  private class TypeAliasParser
    @bindings : TypeBindingParser

    def initialize(session : ParseSession, expressions : ExpressionParser)
      @bindings = TypeBindingParser.new(session, expressions)
    end

    def parse(keyword : ParseToken, context : StatementContext = StatementContext::TopLevel, *, prefix_start : Int64? = nil) : NodeRef
      if start = prefix_start
        @bindings.parse_exported_alias(keyword, start, context)
      else
        @bindings.parse(keyword, context)
      end
    end
  end

  # Lib type definitions share the same recursive RHS grammar as aliases,
  # with the token gaps admitted by Crystal's `type` declaration production.
  private class LibTypeDefParser
    @bindings : TypeBindingParser

    def initialize(session : ParseSession, expressions : ExpressionParser)
      @bindings = TypeBindingParser.new(session, expressions)
    end

    def parse(keyword : ParseToken, context : StatementContext = StatementContext::TopLevel) : NodeRef
      @bindings.parse_lib_type_def(keyword, context)
    end
  end
end
