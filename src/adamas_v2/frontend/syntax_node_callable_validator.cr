module AdamasV2
  private class SyntaxNodeCallableValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(input : SyntaxNodeShapeInput, facts : SyntaxNodeShapeFacts) : Nil
      node = input.node
      children = input.children
      no_payload = facts.no_payload
      no_declaration_metadata = facts.no_declaration_metadata
      no_call_metadata = facts.no_call_metadata
      case node.kind
      when .function_def?
        name = node.name
        name_span = node.name_span
        ending_start = node.span.end_byte - 3
        opener = @layout.export_def_keyword_start(node.span.start_byte, ending_start) ||
                 @layout.async_def_keyword_start(node.span.start_byte, ending_start) ||
                 node.span.start_byte
        opener_end = opener + "def".bytesize.to_i64
        legacy_def_opener = @layout.span_matches_at?(opener, "def")
        fun_opener = !legacy_def_opener && @layout.experimental_adamas? &&
                     @layout.keyword_token_at?(opener, opener_end, "fun")
        valid_opener = legacy_def_opener || fun_opener
        ending_start = node.span.end_byte - 3
        valid_ending = @layout.span_matches_at?(ending_start, "end") &&
                       (legacy_def_opener || @layout.keyword_token_at?(ending_start, node.span.end_byte, "end"))
        unless children.size == 2 && node.value.nil? && node.call_form.nil? && no_declaration_metadata && name && !name.empty? && !name.ends_with?('=') && name_span &&
               @layout.span_matches?(name_span, name) && valid_opener &&
               valid_ending &&
               children[0].kind.function_signature? && children[1].kind.function_body? &&
               name_span.start_byte >= opener_end && name_span.end_byte <= children[0].span.start_byte &&
               children[0].span.end_byte <= children[1].span.start_byte &&
               children[1].span.end_byte <= node.span.end_byte - 3
          raise ArgumentError.new("FunctionDef requires its exact name, signature, body, and complete def/end span")
        end
      when .function_signature?
        raise_marker = children.last?.try { |child| child if child.kind.no_raise_restriction? }
        count = children.size - (raise_marker ? 1 : 0)
        alloc_marker = count > 0 ? (children[count - 1] if children[count - 1].kind.no_alloc_restriction?) : nil
        count -= 1 if alloc_marker
        core = children[0...count]
        result = core.last?
        valid_marker = result && valid_effect_suffix?(node.span, result.span.end_byte, alloc_marker, raise_marker)
        unless result && no_payload && no_call_metadata && type_node?(result.kind) &&
               core[0...-1].all?(&.kind.parameter?) && valid_marker && valid_function_signature_layout?(node.span, core)
          raise ArgumentError.new("FunctionSignature requires ordered parameters, one result type, and optional effect restrictions")
        end
        names = core[0...-1].map(&.name.not_nil!)
        raise ArgumentError.new("function parameter names must be unique") unless names.uniq.size == names.size
      when .parameter?
        name = node.name
        name_span = node.name_span
        unless children.size == 1 && type_node?(children.first.kind) && node.value.nil? && node.call_form.nil? && no_declaration_metadata &&
               name && !name.empty? && name_span && @layout.span_matches?(name_span, name) &&
               node.span.start_byte == name_span.start_byte && name_span.end_byte <= children.first.span.start_byte &&
               node.span.end_byte == children.first.span.end_byte && valid_parameter_layout?(name_span, children.first.span)
          raise ArgumentError.new("Parameter requires its exact name, type, and source span")
        end
      when .function_body?
        unless children.size <= 1 && no_payload && no_call_metadata && children.none?(&.kind.nop?)
          raise ArgumentError.new("FunctionBody has zero children or one body expression/wrapper")
        end
      when .method_def?
        name = node.name
        name_span = node.name_span
        end_span = node.end_span
        has_receiver = children.first?.try(&.kind.method_self_receiver?) || false
        expected_size = has_receiver ? 3 : 2
        signature_index = has_receiver ? 1 : 0
        unless children.size == expected_size && node.value.nil? && node.call_form.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               name && valid_method_definition_name?(name) && name_span && end_span && @layout.span_matches?(name_span, name) &&
               children[signature_index].kind.method_signature? && children.last.kind.method_body? &&
               valid_method_definition_layout?(node, children, name_span, end_span, has_receiver)
          raise ArgumentError.new("MethodDef requires its exact name, signature, body, and owned end")
        end
      when .abstract_method_def?
        name = node.name
        name_span = node.name_span
        has_receiver = children.first?.try(&.kind.method_self_receiver?) || false
        signature_index = has_receiver ? 1 : 0
        unless children.size == signature_index + 1 && node.value.nil? && node.call_form.nil? &&
               !node.path_is_absolute && !node.is_struct && node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
               name && valid_method_definition_name?(name) && name_span && @layout.span_matches?(name_span, name) &&
               children[signature_index].kind.method_signature? &&
               node.value.nil? && node.integer_literal.nil? &&
               valid_abstract_method_definition_layout?(node, children, name_span, signature_index, has_receiver)
          raise ArgumentError.new("AbstractMethodDef requires its exact bodyless abstract header and shared MethodSignature")
        end
      when .method_signature?
        unless no_payload && no_call_metadata && valid_method_signature_layout?(node.span, children, input.method_parameters)
          raise ArgumentError.new("MethodSignature requires source-ordered parameters and an optional result type")
        end
      when .method_splat_parameter?
        child = children.first?
        unless children.size == 1 && child &&
               child.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter) &&
               child.external_parameter_name.nil? && child.children.none? { |ref| @nodes[ref.index.to_i32].kind.parameter_default? } &&
               no_payload && no_call_metadata &&
               node.span.start_byte < child.span.start_byte && node.span.end_byte == child.span.end_byte &&
               @layout.span_matches_at?(node.span.start_byte, "*") &&
               @layout.skip_horizontal_only(node.span.start_byte + 1, child.span.start_byte) == child.span.start_byte
          raise ArgumentError.new("MethodSplatParameter requires one exact leading '*', horizontal gap, and source-owned formal")
        end
      when .method_parameter?, .instance_variable_parameter?
        name = node.name
        name_span = node.name_span
        external_name = node.external_parameter_name
        first = children.first?
        restriction = first unless first.try(&.kind.parameter_default?)
        default = children.find { |child| child.kind.parameter_default? }
        inline_binder = CallableTypeFormals.inline_binder?(node)
        valid_restriction = if restriction
                              type_node?(restriction.kind) || @layout.experimental_adamas? && restriction.kind.proc_type?
                            else
                              node.kind.method_parameter?
                            end
        valid_children = if restriction
                           if default
                             children.size == 2 && children[0].ref == restriction.ref && children[1].ref == default.ref
                           else
                             children.size == 1 && children.first.ref == restriction.ref
                           end
                         elsif node.kind.method_parameter?
                           children.empty? && default.nil? ||
                             children.size == 1 && !default.nil? && first.try(&.ref) == default.not_nil!.ref
                         else
                           false
                         end
        parameter_end = if default
                          default.span.end_byte
                        elsif restriction
                          restriction.span.end_byte
                        else
                          name_span.try(&.end_byte)
                        end
        parameter_start = external_name.try(&.span.start_byte) || name_span.try(&.start_byte)
        external_name_is_valid = if metadata = external_name
                                   metadata.span.validate_for!(@revision)
                                   valid_external_parameter_metadata?(node, name, name_span, restriction, metadata)
                                 else
                                   true
                                 end
        source_gap_is_valid = if inline_binder
                                name_span && restriction && default.nil? && external_name.nil? &&
                                  !AdamasGenericHeader.binder_marker_start(@layout, name_span.end_byte, restriction.span.start_byte).nil?
                              elsif name_span && restriction
                                valid_method_parameter_colon_gap?(name_span, restriction.span) &&
                                  (!external_name || valid_external_parameter_colon_prefix?(name_span, restriction.span)) &&
                                  (!default || valid_parameter_default_gap?(restriction.span, default.span))
                              elsif name_span && default && node.kind.method_parameter?
                                valid_parameter_default_gap?(name_span, default.span)
                              elsif name_span && node.kind.method_parameter? && children.empty?
                                true
                              else
                                false
                              end
        unless valid_children && valid_restriction &&
               (node.value.nil? || inline_binder) && node.call_form.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
               name && @layout.valid_identifier_spelling?(name) && name_span && external_name_is_valid &&
               valid_method_parameter_name_span?(node.kind, name, name_span) &&
               parameter_start == node.span.start_byte && parameter_end == node.span.end_byte && source_gap_is_valid &&
               (!restriction.nil? || !default.nil? || node.span.end_byte == name_span.end_byte)
          raise ArgumentError.new("method parameters require an exact name, restriction, optional source-owned default, and source layout")
        end
      when .parameter_default?
        expression = children.first?
        unless children.size == 1 && expression && self.class.parameter_default_expression_kind?(expression.kind) && no_payload && no_call_metadata &&
               @layout.valid_parameter_default_layout?(node.span, expression.span)
          raise ArgumentError.new("ParameterDefault requires one exact same-line source-owned expression and no payload")
        end
      when .method_body?
        unless no_payload && no_call_metadata && children.size <= 1 &&
               (children.empty? ? node.span.start_byte == node.span.end_byte : node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.first.span.end_byte)
          raise ArgumentError.new("MethodBody must own zero or one exact body expression")
        end
      when .method_self_receiver?, .self_type?
        unless children.empty? && node.name.nil? && node.value == "self" && no_call_metadata && @layout.span_matches?(node.span, "self")
          raise ArgumentError.new("MethodSelfReceiver and SelfType must own one exact self token and no children")
        end
      end
    end

    private def valid_method_definition_name?(name : String) : Bool
      MethodDefinitionNameGrammar.valid_operator_spelling?(name) ||
        MethodDefinitionNameGrammar.valid_composite_spelling?(name) || @layout.valid_identifier_spelling?(name) ||
        valid_method_setter_name?(name)
    end

    private def valid_method_setter_name?(name : String) : Bool
      return false unless name.ends_with?('=') && name.bytesize > 1

      base = name.byte_slice(0, name.bytesize - 1)
      if Lexer::KEYWORDS.includes?(base)
        ContextualNameGrammar.definition_keyword_spelling?(base)
      else
        @layout.valid_identifier_spelling?(base, allow_suffix: false)
      end
    end

    private def valid_abstract_method_definition_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      name_span : SourceSpan,
      signature_index : Int32,
      has_receiver : Bool,
    ) : Bool
      signature = children[signature_index]
      header_end = node.span.end_byte
      return false unless @layout.keyword_matches_at?(node.span.start_byte, "abstract") &&
                          node.span.start_byte <= header_end && signature.span.end_byte == header_end &&
                          node.span.start_byte < name_span.start_byte && name_span.end_byte <= signature.span.start_byte

      def_start = @layout.skip_complete_syntax_trivia(node.span.start_byte + "abstract".bytesize, header_end)
      return false unless def_start && @layout.keyword_matches_at?(def_start, "def")
      def_end = def_start + "def".bytesize

      if has_receiver
        receiver = children.first
        return false unless @layout.span_matches?(receiver.span, "self") &&
                            @layout.skip_complete_syntax_trivia(def_end, receiver.span.start_byte) == receiver.span.start_byte
        dot = @layout.skip_syntax_trivia(receiver.span.end_byte, name_span.start_byte)
        return false unless dot && dot < name_span.start_byte && @revision.byte_at(dot) == '.'.ord.to_u8 &&
                            @layout.skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
      else
        return false unless @layout.skip_complete_syntax_trivia(def_end, name_span.start_byte) == name_span.start_byte
      end

      @layout.skip_complete_syntax_trivia(name_span.end_byte, signature.span.start_byte) == signature.span.start_byte
    end

    private def type_node?(kind : SyntaxNodeKind) : Bool
      kind.common_type_root?
    end

    private def valid_method_definition_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      name_span : SourceSpan,
      end_span : SourceSpan,
      has_receiver : Bool,
    ) : Bool
      opener = @layout.export_def_keyword_start(node.span.start_byte, name_span.start_byte) ||
               @layout.async_def_keyword_start(node.span.start_byte, name_span.start_byte) || node.span.start_byte
      return false unless @layout.span_matches_at?(opener, "def") && @layout.span_matches?(end_span, "end") &&
                          node.span.end_byte == end_span.end_byte && @layout.span_matches_at?(node.span.end_byte - 3, "end")

      signature_index = has_receiver ? 1 : 0
      if has_receiver
        receiver = children.first
        return false unless @layout.span_matches?(receiver.span, "self")
        receiver_start = @layout.skip_syntax_trivia(node.span.start_byte + 3, receiver.span.start_byte)
        return false unless receiver_start == receiver.span.start_byte
        dot = @layout.skip_syntax_trivia(receiver.span.end_byte, name_span.start_byte)
        return false unless dot && dot < name_span.start_byte && @revision.byte_at(dot) == '.'.ord.to_u8
        return false unless @layout.skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
      else
        method_name_start = @layout.skip_syntax_trivia(opener + 3, name_span.start_byte)
        return false unless method_name_start == name_span.start_byte
        signature = children[signature_index].span
        return false unless @layout.skip_syntax_trivia(name_span.end_byte, signature.start_byte) == signature.start_byte
      end
      return false unless name_span.end_byte <= children[signature_index].span.start_byte
      if has_receiver
        receiver_signature = children[signature_index]
        return false unless horizontal_only?(name_span.end_byte, receiver_signature.span.start_byte)
        if receiver_signature.span.start_byte == receiver_signature.span.end_byte
          return false unless receiver_signature.children.empty?
        elsif @revision.byte_at(receiver_signature.span.start_byte) == '('.ord.to_u8
          # Empty parenthesized signatures are valid ordinary headers too.
        else
          return false unless receiver_signature.children.size == 1 &&
                              @revision.byte_at(receiver_signature.span.start_byte) == ':'.ord.to_u8
        end
      end
      signature = children[signature_index].span
      body = children.last
      return false unless signature.start_byte >= name_span.end_byte && signature.end_byte <= body.span.start_byte
      return false unless @layout.skip_control_separators(signature.end_byte, body.span.start_byte) == body.span.start_byte

      body_end = method_body_consumed_end(body)
      return false unless body_end
      return false unless body_end <= end_span.start_byte
      @layout.skip_control_separators(body_end, end_span.start_byte) == end_span.start_byte
    end

    private def method_body_consumed_end(body : SyntaxNode) : Int64?
      return body.span.end_byte if body.children.empty?
      return nil unless body.children.size == 1

      expression = node_for(body.children.first)
      return nil unless expression && expression.span.start_byte == body.span.start_byte &&
                        expression.span.end_byte == body.span.end_byte
      consumed_end = @layout.expression_consumed_end(expression, @nodes)
      return nil unless consumed_end && expression.span.end_byte <= consumed_end && consumed_end <= @revision.byte_size
      consumed_end
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      index = ref.index.to_i32
      return nil if index < 0 || index >= @nodes.size
      node = @nodes[index]?
      node if node && node.ref == ref
    end

    private def valid_method_signature_layout?(
      span : SourceSpan,
      children : Array(SyntaxNode),
      parameter_facts : Array(MethodParameterFact),
    ) : Bool
      if (last = children.last?) && last.kind.named_constraint?
        return false unless @layout.experimental_adamas? && children.size >= 3 && last.span.end_byte == span.end_byte &&
                            method_result_type?(children[-2].kind) &&
                            AdamasGenericHeader.constraint_gap?(@layout, children[-2].span.end_byte, last.span.start_byte)
        constraint = last
        children = children[0...-1]
        span = SourceSpan.new(@revision, span.start_byte, children.last.span.end_byte)
      end

      raise_marker = children.last?.try { |child| child if child.kind.no_raise_restriction? }
      alloc_index = children.size - (raise_marker ? 2 : 1)
      alloc_marker = alloc_index >= 0 ? (children[alloc_index] if children[alloc_index].kind.no_alloc_restriction?) : nil
      suffix_index = children.size - (raise_marker ? 1 : 0) - (alloc_marker ? 1 : 0) - 1
      suffix = suffix_index >= 0 ? children[suffix_index] : nil
      forall = suffix.try { |child| child if child.kind.forall_type_parameter_list? }
      failure = suffix.try { |child| child if child.kind.failure_restriction? }
      return false if (alloc_marker || raise_marker) && (forall || !@layout.experimental_adamas?)
      content_count = children.size - (raise_marker ? 1 : 0) - (alloc_marker ? 1 : 0) - (forall || failure ? 1 : 0)
      result_index = if content_count > 0 && method_result_type?(children[content_count - 1].kind)
                       content_count - 1
                     end
      result = result_index.try { |index| children[index] }
      return false if (failure || alloc_marker || raise_marker) && result.nil?
      previous_end = failure.try(&.span.end_byte) || result.try(&.span.end_byte)
      if previous_end && !alloc_marker && !raise_marker && @layout.experimental_adamas? &&
         (AdamasFailureSyntax.no_alloc_follows?(@layout, @revision, previous_end) ||
         AdamasFailureSyntax.no_raise_follows?(@layout, @revision, previous_end))
        return false
      end
      parameter_count = content_count - (result ? 1 : 0)
      elements = children[0...parameter_count]
      return false unless elements.all?(&.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter,
                            SyntaxNodeKind::MethodSplatParameter, SyntaxNodeKind::MethodKeywordSeparator,
                            SyntaxNodeKind::MethodBlockParameter))
      block_parameters = elements.select(&.kind.method_block_parameter?)
      return false if block_parameters.size > 1
      return false if block_parameters.size == 1 && elements.last.ref != block_parameters.first.ref
      parameters = [] of SyntaxNode
      elements.each do |element|
        if element.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)
          parameters << element
        elsif element.kind.method_splat_parameter?
          formal_ref = element.children.first?
          return false unless element.children.size == 1 && formal_ref
          formal = @nodes[formal_ref.index.to_i32]?
          return false unless formal && formal.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)
          parameters << formal
        end
      end
      return false unless parameter_facts.size == parameters.size &&
                          parameter_facts.map(&.node.ref) == parameters.map(&.ref)
      internal_names = parameters.map { |parameter| parameter.name.not_nil! }
      external_names = parameters.map do |parameter|
        parameter.external_parameter_name.try(&.name) || parameter.name.not_nil!
      end
      return false unless internal_names.uniq.size == internal_names.size &&
                          external_names.uniq.size == external_names.size &&
                          parameters.all? do |parameter|
                            metadata = parameter.external_parameter_name
                            metadata.nil? || metadata.name != parameter.name
                          end
      if block_parameter = block_parameters.first?
        block_name = block_parameter.name
        if block_name
          return false unless block_parameter.name_span && parameter_facts.none? { |fact| fact.node.name == block_name }
        else
          return false unless block_parameter.name_span.nil?
        end
      end

      separators = elements.each_index.select { |index| elements[index].kind.method_keyword_separator? }.to_a
      return false if separators.size > 1
      splats = elements.count(&.kind.method_splat_parameter?)
      return false if splats > 1 || splats > 0 && !separators.empty?
      return false if !separators.empty? && !block_parameters.empty?
      if separator_index = separators.first?
        return false if separator_index >= elements.size - 1
        return false if parameters.empty? || parameter_facts.any?(&.untyped?)
        positional_parameter_count = elements[0...separator_index].count do |element|
          !element.kind.method_keyword_separator?
        end
        return false unless valid_required_default_order?(parameter_facts[0...positional_parameter_count])
      else
        return false unless valid_required_default_order?(parameter_facts)
      end
      extension = @layout.experimental_adamas? && elements.any? { |parameter| adamas_input_extension?(parameter) }
      return false if constraint && !extension
      has_untyped = parameter_facts.any?(&.untyped?)
      return false if has_untyped && !@layout.line_terminator_free?(span.start_byte, span.end_byte)

      if span.start_byte == span.end_byte
        return parameters.empty? && result.nil? && forall.nil?
      end

      if @revision.byte_at(span.start_byte) == '('.ord.to_u8
        closing = method_parameter_list_end(span, elements)
        return false unless closing
        if extension
          return forall.nil? && failure.nil? && alloc_marker.nil? && raise_marker.nil? && !result.nil? && result.span.end_byte == span.end_byte &&
            AdamasGenericHeader.result_gap?(@layout, closing.end_byte, result.span.start_byte) &&
            valid_adamas_binder_scope?(elements, result, constraint)
        end
        if result
          if @layout.experimental_adamas? && failure &&
             AdamasGenericHeader.result_gap?(@layout, closing.end_byte, result.span.start_byte)
            return valid_method_result_suffix?(span, result.span.end_byte, forall, failure, alloc_marker, raise_marker)
          end
          colon = skip_method_header_horizontal(closing.end_byte, result.span.start_byte)
          return false unless colon && colon < result.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
          return false unless horizontal_only?(colon + 1, result.span.start_byte)
          return valid_method_result_suffix?(span, result.span.end_byte, forall, failure, alloc_marker, raise_marker)
        end
        return forall ? valid_method_forall_suffix?(span, closing.end_byte, forall) : closing.end_byte == span.end_byte
      end

      return false unless parameters.empty?
      if result
        if @layout.experimental_adamas? && failure &&
           AdamasGenericHeader.result_gap?(@layout, span.start_byte, result.span.start_byte)
          return valid_method_result_suffix?(span, result.span.end_byte, forall, failure, alloc_marker, raise_marker)
        end
        return false unless @revision.byte_at(span.start_byte) == ':'.ord.to_u8
        return false unless horizontal_only?(span.start_byte + 1, result.span.start_byte)
        valid_method_result_suffix?(span, result.span.end_byte, forall, failure, alloc_marker, raise_marker)
      elsif forall
        span.start_byte == forall.span.start_byte && forall.span.end_byte == span.end_byte
      else
        false
      end
    end

    private def adamas_input_extension?(parameter : SyntaxNode) : Bool
      return true if CallableTypeFormals.inline_binder?(parameter)
      return false unless parameter.kind.method_parameter? && (restriction = parameter.children.first?)
      type = @nodes[restriction.index.to_i32]
      nodes = AdamasGenericHeader.input_nodes(type) { |ref| @nodes[ref.index.to_i32] }
      nodes.any? { |node| AdamasGenericHeader.input_extension?(node) }
    end

    private def valid_adamas_binder_scope?(parameters : Array(SyntaxNode), result : SyntaxNode, constraint : SyntaxNode?) : Bool
      return false unless result.value.nil?
      uses = [] of AdamasGenericHeader::Use
      parameters.each do |parameter|
        return false unless parameter.kind.method_parameter? && parameter.children.size == 1 &&
                            parameter.external_parameter_name.nil?
        type = @nodes[parameter.children.first.index.to_i32]
        input_uses = AdamasGenericHeader.input_uses(type, CallableTypeFormals.inline_binder?(parameter)) do |ref|
          @nodes[ref.index.to_i32]
        end
        return false unless input_uses
        uses.concat(input_uses)
      end
      result_name = AdamasGenericHeader.result_segment(result) { |ref| @nodes[ref.index.to_i32] }
      return false unless result_name
      AdamasGenericHeader.binding_error(uses, result_name, constraint) { |ref| @nodes[ref.index.to_i32] }.nil?
    end

    private def valid_method_result_suffix?(span : SourceSpan, previous_end : Int64, forall : SyntaxNode?, failure : SyntaxNode?, alloc_marker : SyntaxNode?, raise_marker : SyntaxNode?) : Bool
      if failure
        return false unless previous_end < failure.span.start_byte && horizontal_only?(previous_end, failure.span.start_byte)
        previous_end = failure.span.end_byte
      end
      if alloc_marker || raise_marker
        return valid_effect_suffix?(span, previous_end, alloc_marker, raise_marker)
      end
      return previous_end == span.end_byte if failure
      valid_method_forall_suffix?(span, previous_end, forall)
    end

    private def valid_effect_suffix?(span : SourceSpan, previous_end : Int64, alloc_marker : SyntaxNode?, raise_marker : SyntaxNode?) : Bool
      return false if (alloc_marker || raise_marker) && !@layout.experimental_adamas?
      [alloc_marker, raise_marker].each do |marker|
        next unless marker
        return false unless previous_end < marker.span.start_byte && horizontal_only?(previous_end, marker.span.start_byte)
        previous_end = marker.span.end_byte
      end
      if @layout.experimental_adamas? &&
         (AdamasFailureSyntax.no_alloc_follows?(@layout, @revision, previous_end) ||
         AdamasFailureSyntax.no_raise_follows?(@layout, @revision, previous_end) ||
         ((alloc_marker || raise_marker) &&
         (AdamasFailureSyntax.keyword_follows?(@layout, @revision, previous_end, "fails") ||
         AdamasFailureSyntax.keyword_follows?(@layout, @revision, previous_end, "forall"))))
        return false
      end
      previous_end == span.end_byte
    end

    private def valid_method_forall_suffix?(span : SourceSpan, previous_end : Int64, forall : SyntaxNode?) : Bool
      return previous_end == span.end_byte unless forall
      if @layout.experimental_adamas? &&
         (AdamasFailureSyntax.no_alloc_follows?(@layout, @revision, forall.span.end_byte) ||
         AdamasFailureSyntax.no_raise_follows?(@layout, @revision, forall.span.end_byte))
        return false
      end
      @layout.line_terminator_free?(previous_end, forall.span.start_byte) &&
        horizontal_only?(previous_end, forall.span.start_byte) && forall.span.end_byte == span.end_byte
    end

    private def method_result_type?(kind : SyntaxNodeKind) : Bool
      type_node?(kind)
    end

    private def valid_required_default_order?(parameters : Array(MethodParameterFact)) : Bool
      seen_default = false
      splat_seen = false
      parameters.each do |parameter|
        if parameter.splat?
          seen_default = false
          splat_seen = true
          next
        end
        next if splat_seen
        has_default = parameter.has_default?
        return false if seen_default && !has_default
        seen_default ||= has_default
      end
      true
    end

    private def valid_parameter_default_gap?(restriction_span : SourceSpan, default_span : SourceSpan) : Bool
      restriction_span.end_byte <= default_span.start_byte && horizontal_only?(restriction_span.end_byte, default_span.start_byte)
    end

    private def horizontal_only?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    def self.parameter_default_expression_kind?(kind : SyntaxNodeKind) : Bool
      kind.control_transfer? || kind.in?(SyntaxNodeKind::Nop, SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::Block, SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::SpecialVariable,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::If, SyntaxNodeKind::While,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::RegexLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::Require, SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::Unless, SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary,
        SyntaxNodeKind::Not, SyntaxNodeKind::TryPropagation, SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::TypedHashLiteral,
        SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral, SyntaxNodeKind::CustomCollectionLiteral, SyntaxNodeKind::Annotation, SyntaxNodeKind::AnnotationDef)
    end

    private def method_parameter_list_end(span : SourceSpan, elements : Array(SyntaxNode)) : SourceSpan?
      return nil unless @revision.byte_at(span.start_byte) == '('.ord.to_u8
      cursor = span.start_byte + 1
      if elements.empty?
        close = skip_method_header_horizontal(cursor, span.end_byte)
        return nil unless close && close < span.end_byte && @revision.byte_at(close) == ')'.ord.to_u8
        return SourceSpan.new(@revision, close, close + 1)
      end
      elements.each_with_index do |element, index|
        return nil unless method_header_gap_only?(cursor, element.span.start_byte, true)
        element_end = method_header_element_end(element)
        return nil unless element_end
        cursor = element_end
        if index < elements.size - 1
          comma = skip_method_header_horizontal(cursor, span.end_byte)
          return nil unless comma && comma < span.end_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        else
          comma = skip_method_header_horizontal(cursor, span.end_byte)
          if comma && comma < span.end_byte && @revision.byte_at(comma) == ','.ord.to_u8
            close = skip_method_header_horizontal_lf(comma + 1, span.end_byte)
            return nil unless close && close < span.end_byte && @revision.byte_at(close) == ')'.ord.to_u8
            return SourceSpan.new(@revision, close, close + 1)
          end
          close = skip_method_header_horizontal_lf(cursor, span.end_byte)
          return nil unless close && close < span.end_byte && @revision.byte_at(close) == ')'.ord.to_u8
          return SourceSpan.new(@revision, close, close + 1)
        end
      end
      nil
    end

    # A direct transfer with an adjacent parenthesized payload owns its close
    # delimiter even though the raw expression span ends at the payload.
    # Advance over that authenticated extent before looking for the formal-list
    # comma or close; otherwise `return(1)` inside a default makes its payload
    # close look like the method's list delimiter.
    private def method_header_element_end(element : SyntaxNode) : Int64?
      element.children.each do |ref|
        child = node_for(ref)
        next unless child && child.kind.parameter_default?
        return @layout.expression_consumed_end(child, @nodes)
      end
      element.span.end_byte
    end

    private def valid_method_parameter_name_span?(kind : SyntaxNodeKind, name : String, span : SourceSpan) : Bool
      if kind.instance_variable_parameter?
        @layout.span_matches?(span, "@#{name}")
      else
        @layout.span_matches?(span, name)
      end
    end

    private def valid_external_parameter_metadata?(
      node : SyntaxNode,
      name : String?,
      name_span : SourceSpan?,
      restriction : SyntaxNode?,
      metadata : ExternalParameterNameMetadata,
    ) : Bool
      return false unless name && name_span && restriction &&
                          node.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)

      external_name = metadata.name
      internal_name = name.not_nil!
      internal_span = name_span.not_nil!
      @layout.valid_identifier_spelling?(external_name, false) &&
        !Lexer::KEYWORDS.includes?(external_name) && external_name != internal_name &&
        @layout.span_matches?(metadata.span, external_name) &&
        metadata.span.end_byte < internal_span.start_byte &&
        horizontal_only?(metadata.span.end_byte, internal_span.start_byte)
    end

    private def valid_method_parameter_colon_gap?(name_span : SourceSpan, type_span : SourceSpan) : Bool
      colon = skip_method_header_space_and_comments(name_span.end_byte, type_span.start_byte)
      return false unless colon && colon < type_span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      method_header_gap_only?(colon + 1, type_span.start_byte, true)
    end

    private def valid_external_parameter_colon_prefix?(name_span : SourceSpan, type_span : SourceSpan) : Bool
      colon = skip_method_header_horizontal(name_span.end_byte, type_span.start_byte)
      return false unless colon && colon > name_span.end_byte && colon < type_span.start_byte

      @revision.byte_at(colon) == ':'.ord.to_u8
    end

    private def skip_method_header_horizontal(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    private def skip_method_header_horizontal_lf(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8, 0x0a_u8)
        cursor += 1
      end
      cursor
    end

    private def method_header_gap_only?(start_byte : Int64, end_byte : Int64, allow_line_feed : Bool) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        return false unless byte.in?(0x20_u8, 0x09_u8) || (allow_line_feed && byte == 0x0a_u8)
        cursor += 1
      end
      true
    end

    private def skip_method_header_space_and_comments(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x23_u8
          cursor += 1
          while cursor < end_byte && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return nil if cursor == end_byte && end_byte < @revision.byte_size
        else
          return cursor
        end
      end
      cursor
    end

    private def valid_function_signature_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      opening = @revision.byte_at(span.start_byte)
      cursor = span.start_byte + 1
      if opening == ':'.ord.to_u8
        type_start = children.last.span.start_byte
        return @layout.experimental_adamas? && children.size == 1 &&
          @layout.skip_horizontal_only(cursor, type_start) == type_start
      end
      return false unless opening == '('.ord.to_u8

      parameters = children[0...-1]

      parameters.each_with_index do |parameter, index|
        start = @layout.skip_syntax_trivia(cursor, parameter.span.start_byte)
        return false unless start == parameter.span.start_byte
        cursor = parameter.span.end_byte
        if index < parameters.size - 1
          comma = @layout.skip_syntax_trivia(cursor, span.end_byte)
          return false unless comma && comma < span.end_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        end
      end

      punctuation = @layout.skip_syntax_trivia(cursor, children.last.span.start_byte)
      return false unless punctuation
      if punctuation < children.last.span.start_byte && @revision.byte_at(punctuation) == ','.ord.to_u8
        return false if parameters.empty?
        punctuation += 1
        punctuation = @layout.skip_syntax_trivia(punctuation, children.last.span.start_byte)
        return false unless punctuation
      end
      return false unless punctuation < children.last.span.start_byte && @revision.byte_at(punctuation) == ')'.ord.to_u8
      colon = @layout.skip_syntax_trivia(punctuation + 1, children.last.span.start_byte)
      return false unless colon && colon < children.last.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
      type_start = @layout.skip_syntax_trivia(colon + 1, children.last.span.start_byte)
      type_start == children.last.span.start_byte
    end

    private def valid_parameter_layout?(name_span : SourceSpan, type_span : SourceSpan) : Bool
      colon = @layout.skip_syntax_trivia(name_span.end_byte, type_span.start_byte)
      return false unless colon && colon < type_span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      @layout.skip_syntax_trivia(colon + 1, type_span.start_byte) == type_span.start_byte
    end
  end
end
