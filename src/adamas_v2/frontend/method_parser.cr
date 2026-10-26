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
    ) : NodeRef
      @session.with_definition_scope do
        @session.with_bindings(Set(String).new) do
          parse_definition_in_scope(keyword, statements, context, visibility_wrapped)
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
          _header, name, receiver_ref, signature = project_header(
            keyword,
            context,
            visibility_wrapped,
            allow_abstract_receiver: true
          )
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
    ) : NodeRef
      _header, name, receiver_ref, signature = project_header(
        keyword,
        context,
        visibility_wrapped,
        allow_typed_receiver_block_parameter: true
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
    ) : Tuple(DefinitionHeaderParts, ParseToken, NodeRef?, NodeRef)
      header = @definitions.parse_header(keyword, "method name")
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
      refuse_unprojectable_header_parts!(header, context, visibility_wrapped)
      if refusal = @definitions.method_signature_layout_refusal(header)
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
          project_method_parameter(parameter)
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
      signature = @session.append(SyntaxNodeKind::MethodSignature, header.signature_span, children: signature_children)
      {header, name, receiver_ref, signature}
    end

    # The shared header grammar accepts owner-neutral facts. Apply projection
    # policy only once the adapter knows the actual root or wrapper owner.
    private def refuse_unprojectable_header_parts!(
      header : DefinitionHeaderParts,
      context : StatementContext,
      visibility_wrapped : Bool,
    ) : Nil
      if context.top_level?
        if parameter = header.parameters.find { |candidate| root_visibility_projection_excludes?(candidate) }
          evidence = parameter.external_name_token.try(&.span) ||
                     (self_type_parameter?(parameter) ? parameter.restriction.try { |ref| @session.span_for(ref) } : nil) ||
                     parameter.name_token.try(&.span) ||
                     parameter.special_node.try { |ref| @session.span_for(ref) } ||
                     parameter.restriction.try { |ref| @session.span_for(ref) } || @session.eof_span
          @session.unsupported(evidence, "root visibility method header form requires a nominal MethodDef owner")
        end
        if result = header.result_type
          if @session.node_for(result).kind.self_type?
            @session.unsupported(@session.span_for(result), "Self result requires a nominal MethodDef owner")
          end
        end
      elsif context.nominal_body? && visibility_wrapped
        if parameter = header.parameters.find { |candidate| self_type_parameter?(candidate) }
          evidence = @session.span_for(parameter.restriction.not_nil!)
          @session.unsupported(evidence, "Self parameter requires a direct NominalBody MethodDef owner")
        end
      end
    end

    private def root_visibility_projection_excludes?(parameter : DefinitionParameterParts) : Bool
      !parameter.external_name_token.nil? || parameter.instance_variable ||
        !parameter.special_node.nil? || self_type_parameter?(parameter)
    end

    private def self_type_parameter?(parameter : DefinitionParameterParts) : Bool
      if restriction = parameter.restriction
        @session.node_for(restriction).kind.self_type?
      else
        false
      end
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
        !@session.node_for(restriction).kind.self_type? && type_node?(restriction)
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
      name : ParseToken,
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
        super_statement = body_sequence.statements.find do |statement|
          node = @session.node_for(statement)
          node.kind.call? && node.name == "super" && node.call_form.try(&.parenthesized_direct?) == true
        end
        if super_call = super_statement
          unless implicit_handler.nil? && body_sequence.statements.size == 1 && body_sequence.statements.first == super_call
            @session.unsupported(@session.span_for(super_call), "parenthesized super must be the sole MethodBody statement")
          end
        end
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

    private def method_name_token?(token : ParseToken) : Bool
      token.kind.identifier? || ContextualNameGrammar.definition_keyword_name?(token.kind, token.value) ||
        MethodDefinitionNameGrammar.matches_token?(token.kind, token.value)
    end

    private def type_node?(ref : NodeRef) : Bool
      @session.node_for(ref).kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GenericType, SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType,
        SyntaxNodeKind::TupleType)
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
