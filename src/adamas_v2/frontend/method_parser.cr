module AdamasV2
  # Projects the shared method header into either a concrete MethodDef with a
  # body or a bodyless AbstractMethodDef header.
  private class MethodParser
    @session : ParseSession
    @expressions : ExpressionParser
    @definitions : DefinitionGrammarParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
      @definitions = DefinitionGrammarParser.new(@session, @expressions)
    end

    def parse_definition(
      keyword : ParseToken,
      statements : StatementContinuation,
      context : StatementContext,
      visibility_wrapped : Bool = false,
      concrete_class_instance : Bool = false,
    ) : NodeRef
      @session.with_definition_scope do
        @session.with_bindings(Set(String).new) do
          parse_definition_in_scope(keyword, statements, context, visibility_wrapped, concrete_class_instance)
        end
      end
    end

    def parse_abstract_definition(
      abstract_keyword : ParseToken,
      keyword : ParseToken,
      context : StatementContext,
      visibility_wrapped : Bool = false,
    ) : NodeRef
      @session.with_definition_scope do
        @session.with_bindings(Set(String).new) do
          header, name, receiver_ref, signature = project_header(
            keyword,
            context,
            visibility_wrapped,
            allow_abstract_receiver: true
          )
          refuse_unowned_abstract_parameters!(header)
          signature_node = @session.node_for(signature)
          children = [] of NodeRef
          children << receiver_ref.not_nil! if receiver_ref
          children << signature
          @session.append(
            SyntaxNodeKind::AbstractMethodDef,
            @session.source_span(abstract_keyword.span.start_byte, signature_node.span.end_byte),
            name: name.value,
            children: children,
            name_span: name.span,
            is_abstract: true
          )
        end
      end
    end

    private def parse_definition_in_scope(
      keyword : ParseToken,
      statements : StatementContinuation,
      context : StatementContext,
      visibility_wrapped : Bool,
      concrete_class_instance : Bool,
    ) : NodeRef
      _header, name, receiver_ref, signature = project_header(
        keyword,
        context,
        visibility_wrapped,
        allow_typed_receiver_block_parameter: true,
        concrete_class_instance: concrete_class_instance
      )
      @session.with_empty_typed_hash_preflight do
        @definitions.consume_body_separator!("method", StatementContext::MethodBody)
        self_case_candidate = if receiver_ref
                                signature_node = @session.node_for(signature)
                                DirectSelfNominalMethodSignaturePolicy.valid_for_case?(signature_node) do |ref|
                                  @session.node_for(ref)
                                end
                              else
                                false
                              end
        statement_slot = receiver_ref ? StatementSlot::DirectReceiverMethodBody : StatementSlot::DirectMethodBody
        parse_method_definition(keyword, name, receiver_ref, signature, statements, statement_slot, self_case_candidate, context)
      end
    end

    private def project_header(
      keyword : ParseToken,
      context : StatementContext,
      visibility_wrapped : Bool,
      allow_abstract_receiver : Bool = false,
      allow_typed_receiver_block_parameter : Bool = false,
      concrete_class_instance : Bool = false,
    ) : Tuple(DefinitionHeaderParts, DefinitionNameParts, NodeRef?, NodeRef)
      header = @definitions.parse_header(keyword, "method name", concrete_class_instance: concrete_class_instance)
      prefix = header.prefix
      name = prefix.name
      unless method_name_token?(name)
        if name.kind.integer_literal? || name.kind.float_literal? || name.kind.char_literal?
          @session.reject(name.span, ParseIssueCode::UnexpectedToken, "expected a method name after 'def'")
        end
        @session.unsupported(name.span, "method name form is outside the SourceSpan slice")
      end

      if prefix.receiver && context.top_level? && !allow_abstract_receiver
        @session.unsupported(prefix.receiver.not_nil!.span, "root receiver-qualified definitions are outside the parser slice")
      end
      refuse_unprojectable_header_parts!(header, context)
      if refusal = @definitions.method_signature_layout_refusal(header) ||
                   (context.top_level? ? @definitions.root_multiline_default_refusal(header) : nil)
        @session.unsupported(refusal[0], refusal[1])
      end

      receiver_ref = prefix.receiver.try do |receiver_token|
        @session.append(SyntaxNodeKind::MethodSelfReceiver, receiver_token.span, value: "self")
      end
      parameter_nodes = header.parameters.map do |parameter|
        if special = parameter.special_node
          if receiver_ref && !(allow_typed_receiver_block_parameter && typed_method_block_parameter?(parameter))
            @session.unsupported(@session.span_for(special), "receiver-qualified methods do not admit this special parameter form")
          end
          special
        else
          formal = project_method_parameter(parameter)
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
      end
      result_type = header.result_type

      if receiver_ref
        unless header.parameters.all? { |parameter| receiver_method_parameter?(parameter) ||
               (allow_typed_receiver_block_parameter && typed_method_block_parameter?(parameter)) }
          evidence = header.parameters.find do |parameter|
            !receiver_method_parameter?(parameter) &&
              !(allow_typed_receiver_block_parameter && typed_method_block_parameter?(parameter))
          end
            .try(&.name_token).try(&.span) || name.span
          @session.unsupported(evidence, "receiver-qualified methods require ordinary parameters with supported restrictions")
        end
      end

      signature_children = parameter_nodes
      signature_children << result_type.not_nil! if result_type
      signature_children << header.forall_type_parameters.not_nil! if header.forall_type_parameters
      signature_children << header.failure_restriction.not_nil! if header.failure_restriction
      signature_children << header.no_alloc_restriction.not_nil! if header.no_alloc_restriction
      signature_children << header.no_raise_restriction.not_nil! if header.no_raise_restriction
      signature = @session.append(SyntaxNodeKind::MethodSignature, header.signature_span, children: signature_children)
      {header, name, receiver_ref, signature}
    end

    # The shared header grammar accepts owner-neutral facts. Apply projection
    # policy only once the adapter knows the actual root or wrapper owner.
    private def refuse_unprojectable_header_parts!(
      header : DefinitionHeaderParts,
      context : StatementContext,
    ) : Nil
      if context.top_level?
        if parameter = header.parameters.find { |candidate| root_visibility_projection_excludes?(candidate) }
          evidence = parameter.external_name_token.try(&.span) ||
                     parameter.name_token.try(&.span) ||
                     parameter.special_node.try { |ref| @session.span_for(ref) } ||
                     parameter.restriction.try { |ref| @session.span_for(ref) } || @session.eof_span
          @session.unsupported(evidence, "root visibility method header form requires a nominal MethodDef owner")
        end
      end
    end

    # Block parameters, keyword-only separators and defaults on a later line
    # belong to a method with a body; no abstract owner is proven for them.
    private def refuse_unowned_abstract_parameters!(header : DefinitionHeaderParts) : Nil
      header.parameters.each do |parameter|
        next unless formal = parameter.special_node
        construct = @session.node_for(formal).kind.method_keyword_separator? ? "keyword-only separators" : "block parameters"
        @session.unsupported(@session.span_for(formal), "#{construct} in abstract methods are outside the parser slice")
      end
      return unless header.parameters.any? { |parameter| parameter.has_default || parameter.instance_variable }
      layout = SyntaxSourceLayout.new(@session.revision)
      return if layout.line_terminator_free?(header.signature_span.start_byte, header.signature_span.end_byte)

      @session.unsupported(header.signature_span, "multiline abstract method signatures with defaults are outside the parser slice")
    end

    private def root_visibility_projection_excludes?(parameter : DefinitionParameterParts) : Bool
      !parameter.external_name_token.nil? || parameter.instance_variable ||
        !parameter.special_node.nil?
    end

    private def project_method_parameter(parameter : DefinitionParameterParts) : NodeRef
      token = parameter.name_token.not_nil!
      if parameter.external_name_token && parameter.restriction.nil?
        @session.unsupported(parameter.external_name_token.not_nil!.span, "untyped external method parameter names are outside the SourceSpan slice")
      end
      if parameter.instance_variable && parameter.restriction.nil?
        @session.unsupported(token.span, "untyped instance-variable method parameters are outside the SourceSpan slice")
      end

      restriction = parameter.restriction
      default = parameter.default_value
      children = [] of NodeRef
      children << restriction.not_nil! if restriction
      children << default.not_nil! if default
      external_metadata = parameter.external_name_token.try do |external|
        ExternalParameterNameMetadata.new(external.value, external.span)
      end
      start_byte = external_metadata.try(&.span.start_byte) || token.span.start_byte
      end_byte = default.try { |ref| @session.span_for(ref).end_byte } ||
                 restriction.try { |ref| @session.span_for(ref).end_byte } || token.span.end_byte
      kind = parameter.instance_variable ? SyntaxNodeKind::InstanceVariableParameter : SyntaxNodeKind::MethodParameter
      @session.append(
        kind,
        @session.source_span(start_byte, end_byte),
        name: parameter.name.not_nil!,
        children: children,
        name_span: token.span,
        external_parameter_name: external_metadata
      )
    end

    private def receiver_method_parameter?(parameter : DefinitionParameterParts) : Bool
      return false if parameter.special_node || parameter.instance_variable

      if restriction = parameter.restriction
        type_node?(restriction)
      else
        true
      end
    end

    private def typed_method_block_parameter?(parameter : DefinitionParameterParts) : Bool
      formal_ref = parameter.special_node
      return false unless formal_ref
      formal = @session.node_for(formal_ref)
      return false unless formal.kind.method_block_parameter? && formal.children.size == 1

      restriction = @session.node_for(formal.children.first)
      restriction.kind.proc_type? || restriction.kind.common_type_root?
    end

    private def parse_method_definition(
      keyword : ParseToken,
      name : DefinitionNameParts,
      receiver : NodeRef?,
      signature : NodeRef,
      statements : StatementContinuation,
      statement_slot : StatementSlot,
      self_case_candidate : Bool,
      source_context : StatementContext,
    ) : NodeRef
      @session.with_loop_transfer_method_scope(
        direct_root: receiver.nil?,
        owner_static_candidate: loop_transfer_owner_static_candidate?(receiver, signature),
        self_case_candidate: self_case_candidate
      ) do
        body_sequence = parse_method_body(statements, statement_slot)
        clauses = ExceptionClauseParser.new(@session)
        implicit_handler = if clauses.clause_starts?(body_sequence)
                             clauses.parse_implicit(body_sequence, statements, StatementContext::MethodBody)
                           end
        body_statements = implicit_handler ? [implicit_handler.not_nil!] : body_sequence.statements
        ending = @definitions.consume_end!("method definition")
        body_ref = implicit_handler || body_node(body_statements)
        body_span = body_ref ? @session.span_for(body_ref.not_nil!) : @session.source_span(ending.span.start_byte, ending.span.start_byte)
        body = @session.append(SyntaxNodeKind::MethodBody, body_span, children: body_ref ? [body_ref.not_nil!] : [] of NodeRef)
        method_children = receiver ? [receiver, signature, body] : [signature, body]
        @session.append(
          SyntaxNodeKind::MethodDef,
          @session.source_span(keyword.span.start_byte, ending.span.end_byte),
          name: name.value,
          children: method_children,
          name_span: name.span,
          end_span: ending.span
        )
      end
    end

    private def loop_transfer_owner_static_candidate?(receiver : NodeRef?, signature_ref : NodeRef) : Bool
      return false unless receiver
      signature = @session.node_for(signature_ref)
      return false unless signature.kind.method_signature? && signature.children.size == 1
      result = @session.node_for(signature.children.first)
      return false unless type_node?(signature.children.first)
      return false unless result.kind.path? && result.children.size == 1 && !result.path_is_absolute
      segment = @session.node_for(result.children.first)
      segment.kind.path_segment? && segment.name == "Int32"
    end

    private def method_name_token?(name : DefinitionNameParts) : Bool
      return MethodDefinitionNameGrammar.valid_composite_spelling?(name.value) if name.composite?
      return true if MethodDefinitionNameGrammar.setter_spelling?(name.kind, name.value)

      name.kind.identifier? || ContextualNameGrammar.definition_keyword_name?(name.kind, name.value) ||
        MethodDefinitionNameGrammar.matches_token?(name.kind, name.value)
    end

    private def type_node?(ref : NodeRef) : Bool
      @session.node_for(ref).kind.common_type_root?
    end

    private def parse_method_body(statements : StatementContinuation, slot : StatementSlot) : StatementSequence
      StatementBodyParser.new(@session).parse_until_exception_boundary(
        statements,
        "method",
        StatementContext::MethodBody,
        slot
      )
    end

    private def body_node(statements : Array(NodeRef)) : NodeRef?
      return nil if statements.empty?
      return statements.first if statements.size == 1
      @session.append(
        SyntaxNodeKind::Expressions,
        @session.source_span(@session.span_for(statements.first).start_byte, @session.span_for(statements.last).end_byte),
        children: statements
      )
    end
  end
end
