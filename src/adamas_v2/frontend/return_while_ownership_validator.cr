module AdamasV2
  # Authenticates the exact root FunctionDef/MethodDef source owner used by
  # shared signature and type-slot validation. Return placement is checked by
  # ordinary syntax structure and source guards, not an ancestry policy.
  private class ReturnWhileOwnershipValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @layout : SyntaxSourceLayout
    @language_profile : SourceLanguageProfile

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
      layout : SyntaxSourceLayout? = nil,
    )
      @layout = layout || SyntaxSourceLayout.new(@revision, @nodes, language_profile: @language_profile)
    end

    def valid_root_c_export?(callable_index : Int32, parents : Array(Int32)) : Bool
      return false unless @language_profile.experimental_adamas?
      callable = @nodes[callable_index]?
      return false unless callable && callable.kind.function_def?

      @layout.span_matches_at?(callable.span.start_byte, "fun") &&
        valid_root_callable_owner?(callable_index, parents)
    rescue ArgumentError
      false
    end

    # Root callables use the existing FunctionDef/MethodDef AST shapes. This
    # authenticates the precise source owner for signature/type-slot checks; it
    # grants no nominal method capabilities.
    def valid_root_callable_owner?(callable_index : Int32, parents : Array(Int32)) : Bool
      return false unless valid_parent_index?(parents)
      return false if callable_index < 0 || callable_index >= @nodes.size
      callable = @nodes[callable_index]?
      return false unless callable && callable.kind.in?(SyntaxNodeKind::FunctionDef, SyntaxNodeKind::MethodDef)
      return false unless current_revision_spans?(callable)

      signature_kind = callable.kind.function_def? ? SyntaxNodeKind::FunctionSignature : SyntaxNodeKind::MethodSignature
      body_kind = callable.kind.function_def? ? SyntaxNodeKind::FunctionBody : SyntaxNodeKind::MethodBody
      return false unless callable.children.size == 2
      signature = @nodes[callable.children[0].index.to_i32]?
      body = @nodes[callable.children[1].index.to_i32]?
      return false unless signature && body && signature.kind == signature_kind && body.kind == body_kind &&
                          parents[signature.ref.index.to_i32]? == callable_index &&
                          parents[body.ref.index.to_i32]? == callable_index && body.children.size <= 1 &&
                          current_revision_spans?(signature) && current_revision_spans?(body)

      member_index = callable_index
      callable_parent = parents[callable_index]?
      return false unless callable_parent
      if callable_parent >= 0 && @nodes[callable_parent].kind.visibility_modifier?
        return false unless callable.kind.method_def? && valid_root_visibility_wrapper?(@nodes[callable_parent], callable)
        member_index = callable_parent
      elsif callable.kind.method_def? && callable_parent >= 0
        # A root MethodDef may be a direct root statement, but a nominal body
        # or any other source owner must use its established owner validator.
        return false unless @nodes[callable_parent].kind.expressions?
      end

      root_index = @root.index.to_i32
      root = @nodes[root_index]?
      return false unless root
      rooted = member_index == root_index ||
               (root.kind.expressions? && parents[member_index]? == root_index)
      return false unless rooted

      ending_start = callable.span.end_byte - "end".bytesize.to_i64
      export_def = @layout.export_def_keyword_start(callable.span.start_byte, ending_start)
      async_def = @layout.async_def_keyword_start(callable.span.start_byte, ending_start)
      return false if export_def && (async_def || callable.kind.method_def?)
      return false if async_def && (member_index != callable_index ||
                      (callable.kind.method_def? && !AdamasFailureSyntax.failure_child(signature, @nodes)))
      opener = export_def || async_def || callable.span.start_byte
      legacy_def_opener = callable.kind.function_def? && @layout.keyword_matches_at?(opener, "def")
      fun_opener = callable.kind.function_def? && !legacy_def_opener && @language_profile.experimental_adamas? &&
                   @layout.root_keyword_token_at?(callable.span.start_byte, callable.span.start_byte + "fun".bytesize, "fun")
      definition_keyword = fun_opener ? "fun" : "def"
      opener_valid = if callable.kind.function_def?
                       legacy_def_opener || fun_opener
                     else
                       @layout.keyword_matches_at?(opener, "def")
                     end
      ending_valid = if fun_opener || async_def || export_def
                       @layout.root_keyword_token_at?(ending_start, callable.span.end_byte, "end")
                     else
                       @layout.keyword_matches_at?(ending_start, "end")
                     end
      return false unless ending_start >= callable.span.start_byte &&
                          opener_valid &&
                          exact_source_text?(ending_start, callable.span.end_byte, "end") &&
                          ending_valid
      if callable.kind.method_def?
        ending_span = callable.end_span
        return false unless ending_span && ending_span.start_byte == ending_start &&
                            ending_span.end_byte == callable.span.end_byte &&
                            @layout.keyword_span_matches?(ending_span, "end")
      else
        return false if callable.end_span
      end

      name = callable.name
      name_span = callable.name_span
      definition_keyword_end = opener + definition_keyword.bytesize.to_i64
      return false unless name && name_span && current_revision_span?(name_span) &&
                          @layout.span_matches?(name_span, name) &&
                          @layout.skip_complete_syntax_trivia(definition_keyword_end, name_span.start_byte) == name_span.start_byte &&
                          callable.span.start_byte < name_span.start_byte &&
                          name_span.end_byte <= signature.span.start_byte

      signature_start = signature.span.start_byte
      signature_end = signature.span.end_byte
      body_start = body.span.start_byte
      body_end = body.span.end_byte
      bare_typed_def = callable.kind.function_def? && @layout.span_matches_at?(signature_start, ":")
      if bare_typed_def
        return false unless legacy_def_opener &&
                            @layout.skip_horizontal_only(name_span.end_byte, signature_start) == signature_start
      end
      valid_body_gap = if callable.kind.function_def? && !bare_typed_def
                         # FunctionDefinitionParser consumes this gap with an optional
                         # separator; authenticate the consumed bytes without requiring
                         # a newline/semicolon that its scalar FunctionDef grammar lacks.
                         @layout.skip_complete_control_separators(signature_end, body_start) == body_start
                       else
                         @layout.complete_statement_separator_gap?(signature_end, body_start)
                       end
      failure_arrow = @language_profile.experimental_adamas? && callable.kind.method_def? &&
                      !AdamasFailureSyntax.failure_child(signature, @nodes).nil?
      return false unless signature_start >= name_span.end_byte && signature_end >= signature_start &&
                          signature_end <= body_start && body_end <= ending_start &&
                          valid_signature_opening?(name_span.end_byte, signature_start, failure_arrow) && valid_body_gap

      if body_ref = body.children.first?
        body_expression = @nodes[body_ref.index.to_i32]?
        return false unless body_expression && body_expression.span.start_byte == body_start &&
                            body_expression.span.end_byte == body_end
      else
        return false unless body_start == ending_start && body_end == ending_start
      end
      true
    rescue ArgumentError
      false
    end

    private def valid_parent_index?(parents : Array(Int32)) : Bool
      parents.size == @nodes.size && @root.index >= 0 && @root.index < @nodes.size && parents[@root.index.to_i32] == -1
    end

    private def current_revision_span?(span : SourceSpan) : Bool
      span.validate_for!(@revision)
      span.start_byte >= 0 && span.start_byte <= span.end_byte && span.end_byte <= @revision.byte_size
    rescue ArgumentError
      false
    end

    private def current_revision_spans?(node : SyntaxNode) : Bool
      return false unless current_revision_span?(node.span)
      return false if node.name_span && !current_revision_span?(node.name_span.not_nil!)
      return false if node.end_span && !current_revision_span?(node.end_span.not_nil!)
      true
    end

    private def valid_signature_opening?(name_end : Int64, signature_start : Int64, failure_arrow : Bool) : Bool
      return false if name_end > signature_start
      return false unless @layout.skip_complete_syntax_trivia(name_end, signature_start) == signature_start
      return true if name_end == signature_start

      byte = @revision.byte_at(signature_start)
      byte.in?('('.ord.to_u8, ':'.ord.to_u8) || failure_arrow && @layout.span_matches_at?(signature_start, "->")
    end

    private def exact_source_text?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      return false unless start_byte >= 0 && end_byte >= start_byte && end_byte <= @revision.byte_size &&
                          end_byte - start_byte == spelling.bytesize
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(start_byte + index.to_i64) == byte
      end
    end

    private def valid_root_visibility_wrapper?(wrapper : SyntaxNode, callable : SyntaxNode) : Bool
      return false unless wrapper.kind.visibility_modifier? && wrapper.children.size == 1 &&
                          wrapper.children.first == callable.ref && wrapper.span.end_byte == callable.span.end_byte &&
                          current_revision_spans?(wrapper)
      visibility = wrapper.visibility
      return false unless visibility && (visibility.private? || visibility.protected?)
      keyword = visibility.private? ? "private" : "protected"
      return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)
      keyword_end = wrapper.span.start_byte + keyword.bytesize.to_i64
      callable.span.start_byte > keyword_end &&
        @layout.skip_horizontal_only(keyword_end, callable.span.start_byte) == callable.span.start_byte
    end
  end
end
