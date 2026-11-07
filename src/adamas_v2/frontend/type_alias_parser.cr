module AdamasV2
  # Parses the shared name/equal/type production independently of its owner.
  # Root, nominal, and lib adapters decide whether the resulting TypeAlias
  # has a representable source-authenticated owner.
  private class TypeAliasParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse(keyword : ParseToken, context : StatementContext = StatementContext::TopLevel) : NodeRef
      @session.consume_item
      @session.skip_horizontal_space
      name = @expressions.parse_path("type alias name")
      name_node = @session.node_for(name)
      unless !name_node.path_is_absolute && name_node.children.size == 1
        @session.unsupported(name_node.span, "type-alias names must be one unqualified Path segment")
      end

      @session.skip_horizontal_space
      equals = @session.current_token
      unless equals && equals.kind.assign?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "type alias requires an exact equals sign")
      end
      @session.consume_item
      @session.skip_horizontal_space
      value = @expressions.parse_type_alias_rhs("type alias RHS", context)
      value_node = @session.node_for(value)

      @session.append(
        SyntaxNodeKind::TypeAlias,
        @session.source_span(keyword.span.start_byte, value_node.span.end_byte),
        children: [name, value]
      )
    end
  end
end
