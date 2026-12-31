module AdamasV2
  # Projects the shared def header into the legacy scalar FunctionDef profile
  # when exact, and into a syntax-only root MethodDef for other representable
  # ordinary signatures. Every root profile uses one MethodBody statement
  # grammar; the wrapper is selected only by the projection.
  private class FunctionDefinitionParser
    @session : ParseSession
    @expressions : ExpressionParser
    @definitions : DefinitionGrammarParser
    @parse_body : Proc(StatementSlot, NodeRef?)

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @parse_body : Proc(StatementSlot, NodeRef?),
    )
      @definitions = DefinitionGrammarParser.new(@session, @expressions)
    end

    def parse(
      open : ParseToken,
      context : StatementContext,
      *,
      root_c_export : Bool = false,
      async_prefix : ParseToken? = nil,
      export_prefix : ParseToken? = nil,
    ) : NodeRef
      unless context.top_level?
        @session.unsupported(open.span, "nested function definition is outside the parser slice")
      end
      if export_prefix && (!@session.language_profile.experimental_adamas? || root_c_export)
        @session.unsupported(export_prefix.span, "export def is only supported for experimental Adamas root declarations")
      end
      if root_c_export && !@session.language_profile.experimental_adamas?
        @session.unsupported(open.span, "root C exports require the experimental Adamas source profile")
      end
      @session.with_definition_scope do
        @session.with_bindings(Set(String).new) do
          parse_definition(open, root_c_export, async_prefix, export_prefix)
        end
      end
    end

    private def parse_definition(
      open : ParseToken,
      root_c_export : Bool,
      async_prefix : ParseToken?,
      export_prefix : ParseToken?,
    ) : NodeRef
      header = @definitions.parse_header(open, "function name", root: true)
      prefix = header.prefix
      if receiver = prefix.receiver
        @session.unsupported(receiver.span, "root receiver-qualified definitions are outside the parser slice")
      end
      name = prefix.name
      if !root_c_export && name.kind.bang? && name.value == "!"
        @session.reject(
          name.span,
          ParseIssueCode::UnexpectedToken,
          "'!' is a pseudo-method and can't be redefined",
        )
      end
      if !root_c_export &&
         (MethodDefinitionNameGrammar.matches_token?(name.kind, name.value) ||
         MethodDefinitionNameGrammar.valid_composite_spelling?(name.value))
        @session.unsupported(name.span, "method name '#{name.value}' is outside the parser slice")
      end
      unless ContextualNameGrammar.function_name?(name.kind, name.value)
        @session.unsupported(name.span, "function name form is outside the parser slice")
      end
      if name.value.ends_with?('?') || name.value.ends_with?('!')
        @session.unsupported(name.span, "function name form is outside the parser slice")
      end

      bare_adamas_def = !root_c_export && @session.language_profile.experimental_adamas? &&
                        header.opening.nil? && !header.result_colon.nil?
      typed_signature = !MethodDefinitionNameGrammar.setter_spelling?(name.kind, name.value) &&
                        header.forall_type_parameters.nil? && header.result_arrow.nil? &&
                        (header.opening || bare_adamas_def) && !header.result_type.nil? &&
                        header.parameters.all? do |parameter|
                          parameter.restriction && type_node?(parameter.restriction.not_nil!) &&
                            parameter.default_value.nil? && parameter.special_node.nil? &&
                            parameter.external_name_token.nil? && !parameter.instance_variable && parameter.splat_token.nil? &&
                            parameter.type_binder.nil?
                        end && type_node?(header.result_type.not_nil!)
      typed_profile = typed_signature && header.failure_restriction.nil?
      typed_failure_export_profile = typed_signature && header.opening && header.failure_restriction

      if root_c_export
        unless typed_profile
          @session.unsupported(name.span, "root C exports require parenthesized typed positional parameters and a result type")
        end
        return build_typed_function(open, name, header, "fun")
      end

      if export_prefix
        unless typed_profile || typed_failure_export_profile
          @session.unsupported(name.span, "export def requires a supported typed root function signature")
        end
      end

      if async_prefix
        unless typed_profile || header.failure_restriction
          @session.unsupported(name.span, "async def requires a typed root worker signature")
        end
      end

      # The declaration node owns every contextual token in source order,
      # while the shared definition grammar remains anchored at `def`.
      open = export_prefix || async_prefix || open

      if header.no_alloc_restriction && !typed_profile && !header.failure_restriction
        @session.unsupported(@session.span_for(header.no_alloc_restriction.not_nil!),
          "'no alloc' requires a supported scalar root def signature")
      end
      if header.no_raise_restriction && !typed_profile && !header.failure_restriction
        @session.unsupported(@session.span_for(header.no_raise_restriction.not_nil!),
          "'no raise' requires a supported scalar root def signature")
      end

      if typed_profile
        build_typed_function(open, name, header, "def")
      elsif refusal = @definitions.method_signature_layout_refusal(header) || root_method_projection_refusal(header)
        @session.unsupported(refusal[0], refusal[1])
      else
        build_root_method(open, name, header)
      end
    end

    private def root_method_projection_refusal(header : DefinitionHeaderParts) : Tuple(SourceSpan, String)?
      header.parameters.each do |parameter|
        if external = parameter.external_name_token
          return {external.span, "external parameter names are outside the root def slice"}
        end
        if parameter.instance_variable
          return {parameter.name_token.not_nil!.span, "instance variable parameters are outside the root def slice"}
        end
        if formal = parameter.special_node
          construct = @session.node_for(formal).kind.method_keyword_separator? ? "keyword-only separators" : "block parameters"
          return {@session.span_for(formal), "#{construct} are outside the root def slice"}
        end
      end

      layout = SyntaxSourceLayout.new(@session.revision)
      if !layout.line_terminator_free?(header.signature_span.start_byte, header.signature_span.end_byte) &&
         header.parameters.any? { |parameter| parameter.has_default }
        return {header.signature_span, "multiline root def signatures with defaults are outside the parser slice"}
      end
      nil
    end

    private def build_typed_function(
      open : ParseToken,
      name : DefinitionNameParts,
      header : DefinitionHeaderParts,
      opener_spelling : String,
    ) : NodeRef
      return_type = header.result_type.not_nil!
      parameter_nodes = header.parameters.map do |parameter|
        name_token = parameter.name_token.not_nil!
        type = parameter.restriction.not_nil!
        @session.append(
          SyntaxNodeKind::Parameter,
          @session.source_span(name_token.span.start_byte, @session.span_for(type).end_byte),
          name: name_token.value,
          children: [type],
          name_span: name_token.span
        )
      end
      signature = @session.append(
        SyntaxNodeKind::FunctionSignature,
        header.signature_span,
        children: parameter_nodes + [return_type] +
                  (header.no_alloc_restriction.try { |ref| [ref] } || [] of NodeRef) +
                  (header.no_raise_restriction.try { |ref| [ref] } || [] of NodeRef)
      )
      finish_root_callable(
        open, name, signature, SyntaxNodeKind::FunctionBody,
        function_definition: true,
        opener_spelling: opener_spelling,
        require_body_separator: header.opening.nil?,
      )
    end

    private def build_root_method(open : ParseToken, name : DefinitionNameParts, header : DefinitionHeaderParts) : NodeRef
      parameters = header.parameters.map do |parameter|
        name_token = parameter.name_token.not_nil!
        parameter_end = if default = parameter.default_value
                          @session.span_for(default).end_byte
                        elsif restriction = parameter.restriction
                          @session.span_for(restriction).end_byte
                        else
                          name_token.span.end_byte
                        end
        metadata = parameter.external_name_token.try do |external|
          ExternalParameterNameMetadata.new(external.value, external.span)
        end
        children = [] of NodeRef
        children << parameter.restriction.not_nil! if parameter.restriction
        children << parameter.default_value.not_nil! if parameter.default_value
        formal = @session.append(
          SyntaxNodeKind::MethodParameter,
          @session.source_span(metadata.try(&.span.start_byte) || name_token.span.start_byte, parameter_end),
          name: parameter.name.not_nil!,
          value: parameter.type_binder.try(&.value),
          children: children,
          name_span: name_token.span,
          external_parameter_name: metadata
        )
        if splat = parameter.splat_token
          @session.append(
            SyntaxNodeKind::MethodSplatParameter,
            @session.source_span(splat.span.start_byte, @session.span_for(formal).end_byte),
            children: [formal]
          )
        else
          formal
        end
      end
      signature_children = parameters
      signature_children << header.result_type.not_nil! if header.result_type
      signature_children << header.forall_type_parameters.not_nil! if header.forall_type_parameters
      signature_children << header.failure_restriction.not_nil! if header.failure_restriction
      signature_children << header.no_alloc_restriction.not_nil! if header.no_alloc_restriction
      signature_children << header.no_raise_restriction.not_nil! if header.no_raise_restriction
      signature_children << header.named_constraint.not_nil! if header.named_constraint
      signature = @session.append(SyntaxNodeKind::MethodSignature, header.signature_span, children: signature_children)
      finish_root_callable(
        open, name, signature, SyntaxNodeKind::MethodBody,
        function_definition: false,
        opener_spelling: "def",
        require_body_separator: true,
      )
    end

    private def finish_root_callable(
      open : ParseToken,
      name : DefinitionNameParts,
      signature : NodeRef,
      body_kind : SyntaxNodeKind,
      function_definition : Bool,
      opener_spelling : String,
      require_body_separator : Bool,
    ) : NodeRef
      construct = function_definition ? "function" : "method"
      @definitions.consume_body_separator!(
        construct,
        StatementContext::MethodBody,
        required: require_body_separator
      )
      @session.with_empty_typed_hash_preflight do
        @session.with_loop_transfer_method_scope(
          direct_root: true,
          owner_static_candidate: false,
          self_case_candidate: false
        ) do
          body_statement_slot = if function_definition
                                  StatementSlot::Disabled
                                else
                                  StatementSlot::DirectMethodBody
                                end
          body_expression = @parse_body.call(body_statement_slot)
          ending = @definitions.consume_end!(opener_spelling)
          body_span = body_expression.try { |ref| @session.span_for(ref) } || @session.source_span(ending.span.start_byte, ending.span.start_byte)
          body = @session.append(
            body_kind,
            body_span,
            children: body_expression ? [body_expression.not_nil!] : [] of NodeRef
          )
          if function_definition
            @session.append(
              SyntaxNodeKind::FunctionDef,
              @session.source_span(open.span.start_byte, ending.span.end_byte),
              name: name.value,
              children: [signature, body],
              name_span: name.span
            )
          else
            @session.append(
              SyntaxNodeKind::MethodDef,
              @session.source_span(open.span.start_byte, ending.span.end_byte),
              name: name.value,
              children: [signature, body],
              name_span: name.span,
              end_span: ending.span
            )
          end
        end
      end
    end

    private def type_node?(ref : NodeRef) : Bool
      @session.node_for(ref).kind.common_type_root?
    end
  end
end
