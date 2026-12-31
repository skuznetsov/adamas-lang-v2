require "./definition_parameter_parser"

module AdamasV2
  # A definition name may be one lexer token or a parser-authenticated
  # contiguous composite spelling such as `[]?`.
  private struct DefinitionNameParts
    getter kind : LexTokenKind
    getter value : String
    getter span : SourceSpan
    getter composite : Bool

    def initialize(@kind : LexTokenKind, @value : String, @span : SourceSpan, @composite : Bool = false)
    end

    def composite? : Bool
      @composite
    end
  end

  # The unprojected source facts for a complete `def` header. Both root and
  # nominal adapters consume this same header before applying owner policy.
  private struct DefinitionPrefixParts
    getter keyword : ParseToken
    getter receiver : ParseToken?
    getter name : DefinitionNameParts

    def initialize(@keyword : ParseToken, @receiver : ParseToken?, @name : DefinitionNameParts)
    end
  end

  private struct DefinitionHeaderParts
    getter prefix : DefinitionPrefixParts
    getter opening : ParseToken?
    getter closing : ParseToken?
    getter parameters : Array(DefinitionParameterParts)
    getter result_colon : ParseToken?
    getter result_arrow : ParseToken?
    getter result_type : NodeRef?
    getter failure_restriction : NodeRef?
    getter no_alloc_restriction : NodeRef?
    getter no_raise_restriction : NodeRef?
    getter forall_type_parameters : NodeRef?
    getter named_constraint : NodeRef?
    getter signature_span : SourceSpan

    def initialize(
      @prefix : DefinitionPrefixParts,
      @opening : ParseToken?,
      @closing : ParseToken?,
      @parameters : Array(DefinitionParameterParts),
      @result_colon : ParseToken?,
      @result_type : NodeRef?,
      @forall_type_parameters : NodeRef?,
      @signature_span : SourceSpan,
      @result_arrow : ParseToken? = nil,
      @failure_restriction : NodeRef? = nil,
      @no_alloc_restriction : NodeRef? = nil,
      @no_raise_restriction : NodeRef? = nil,
      @named_constraint : NodeRef? = nil,
    )
    end
  end

  # Owns the complete context-neutral ordinary definition header. Type and
  # default expressions are parsed here; root and nominal adapters only choose
  # a representable AST projection and body wrapper afterward.
  private class DefinitionGrammarParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse_header(keyword : ParseToken, name_description : String, *, root : Bool = false, concrete_class_instance : Bool = false) : DefinitionHeaderParts
      root_c_export = root && keyword.value == "fun"
      adamas_binders = root && !root_c_export && @session.language_profile.experimental_adamas?
      prefix = @session.with_floor_division_tokens do
        parse_prefix(keyword, name_description)
      end
      name = prefix.name
      @session.skip_horizontal_and_comments

      opening = consume_optional_opening_paren
      parameters = [] of DefinitionParameterParts
      closing : ParseToken? = nil
      if opening
        close, parameters = DefinitionParameterParser.new(
          @session,
          @expressions,
          adamas_binders: adamas_binders,
          root_c_export: root_c_export
        ).parse!(opening.not_nil!)
        closing = close
        @session.skip_horizontal_and_comments
      end

      extension = require_adamas_input_binder!(parameters) if adamas_binders
      result_colon = consume_type_colon?
      @session.reject_compact_crystal_result_type_symbol!(result_colon) if result_colon
      result_arrow = nil
      if (adamas_binders || root_c_export) && result_colon.nil? && (token = @session.current_token) && token.kind.proc_arrow?
        @session.unsupported(token.span, "root C exports use ':' to introduce the result type") if root_c_export
        result_arrow = @session.consume_item.as(ParseToken)
      end
      result_type : NodeRef? = nil
      if result_colon || result_arrow
        @session.skip_horizontal_and_comments
        if item = @session.raw_item_at(0)
          if trivia = item.as?(ParseTrivia)
            if trivia.kind.newline?
              @session.reject(
                trivia.span,
                ParseIssueCode::UnexpectedToken,
                result_arrow ? "unexpected newline after definition result arrow" : "unexpected newline after definition result colon",
              )
            end
          end
        end
        if adamas_binders && (token = @session.raw_item_at(0).as?(ParseToken)) && token.kind.keyword? && token.value == "type"
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "a type binder must be introduced in an input restriction")
        end
        result_type = @expressions.parse_type(
          "definition result",
          StatementContext::MethodBody,
          root_c_export: root_c_export
        )
        if result_arrow
          layout = SyntaxSourceLayout.new(@session.revision)
          list_end = closing.try(&.span.end_byte) || name.span.end_byte
          unless AdamasGenericHeader.result_gap?(layout, list_end, @session.span_for(result_type).start_byte)
            @session.reject(result_arrow.span, ParseIssueCode::UnexpectedToken, "result arrow and restriction must follow the parameter list on the same line")
          end
        end
        @session.skip_horizontal_and_comments
        reject_ambiguous_result_or!(result_type) if @session.language_profile.experimental_adamas?
      end
      if extension && result_arrow.nil?
        @session.reject(result_colon.try(&.span) || extension, ParseIssueCode::UnexpectedToken, "an explicit type binder requires a '->' result restriction")
      end

      header_end = result_type.try { |ref| @session.span_for(ref).end_byte } ||
                   closing.try(&.span.end_byte) || name.span.end_byte
      failure_restriction = parse_failure_restriction(
        header_end,
        allowed: adamas_binders && prefix.receiver.nil? && (!result_colon.nil? || !result_arrow.nil?) && extension.nil?,
      )
      restriction_end = failure_restriction.try { |ref| @session.span_for(ref).end_byte } || header_end
      effects_allowed = @session.language_profile.experimental_adamas? &&
                        prefix.receiver.nil? && !result_type.nil? && extension.nil? &&
                        ((root && (result_arrow.nil? || !failure_restriction.nil?)) ||
                         (concrete_class_instance && name.value != "initialize" && !result_colon.nil? &&
                          failure_restriction.nil? &&
                          result_type.try { |ref| @session.node_for(ref).kind.common_type_root? } == true &&
                          parameters.all? do |parameter|
                            parameter.restriction.try { |ref| @session.node_for(ref).kind.common_type_root? } == true &&
                              parameter.default_value.nil? && parameter.special_node.nil? &&
                              parameter.external_name_token.nil? && parameter.splat_token.nil? &&
                              !parameter.instance_variable && parameter.type_binder.nil?
                          end))
      no_alloc_restriction = parse_no_restriction(restriction_end, "alloc", allowed: effects_allowed)
      effect_end = no_alloc_restriction.try { |ref| @session.span_for(ref).end_byte } || restriction_end
      no_raise_restriction = parse_no_restriction(effect_end, "raise", allowed: effects_allowed)
      effect_end = @session.span_for(no_raise_restriction).end_byte if no_raise_restriction
      if no_alloc_restriction || no_raise_restriction
        if duplicate = no_keyword(effect_end, "alloc") || no_keyword(effect_end, "raise")
          @session.reject(duplicate[0].span, ParseIssueCode::UnexpectedToken, "effect clauses must appear once in 'no alloc', 'no raise' order")
        end
        parse_failure_restriction(effect_end, allowed: false)
      end
      if result_arrow && extension.nil? && failure_restriction.nil?
        @session.unsupported(result_arrow.span, "a definition result arrow requires an input type binder or a 'fails' clause")
      end
      named_constraint = if extension && adamas_binders && prefix.receiver.nil?
                           parse_named_constraint(effect_end)
                         end
      forall_type_parameters : NodeRef? = nil
      if forall_keyword = @session.current_token
        if forall_keyword.kind.identifier? && forall_keyword.value == "forall"
          header_end = effect_end
          if SyntaxSourceLayout.new(@session.revision).line_terminator_free?(header_end, forall_keyword.span.start_byte)
            if extension
              @session.reject(forall_keyword.span, ParseIssueCode::UnexpectedToken, "cannot mix an explicit type binder with 'forall'")
            end
            if no_alloc_restriction || no_raise_restriction
              @session.unsupported(forall_keyword.span, "effect clauses cannot be combined with 'forall'")
            elsif failure_restriction
              @session.unsupported(forall_keyword.span, "'fails' cannot be combined with 'forall'")
            end
            forall_type_parameters = parse_forall_type_parameter_list!(forall_keyword)
            @session.skip_horizontal_and_comments
            parse_failure_restriction(@session.span_for(forall_type_parameters).end_byte, allowed: false)
            parse_no_restriction(@session.span_for(forall_type_parameters).end_byte, "alloc", allowed: false)
            parse_no_restriction(@session.span_for(forall_type_parameters).end_byte, "raise", allowed: false)
          end
        end
      end
      validate_adamas_binders!(parameters, result_type.not_nil!, named_constraint) if extension

      signature_start = opening.try(&.span.start_byte) || result_colon.try(&.span.start_byte) || result_arrow.try(&.span.start_byte) ||
                        forall_type_parameters.try { |ref| @session.span_for(ref).start_byte } || name.span.end_byte
      signature_end = forall_type_parameters.try { |ref| @session.span_for(ref).end_byte } ||
                      named_constraint.try { |ref| @session.span_for(ref).end_byte } ||
                      no_raise_restriction.try { |ref| @session.span_for(ref).end_byte } ||
                      no_alloc_restriction.try { |ref| @session.span_for(ref).end_byte } ||
                      failure_restriction.try { |ref| @session.span_for(ref).end_byte } ||
                      result_type.try { |ref| @session.span_for(ref).end_byte } || closing.try(&.span.end_byte) || signature_start
      DefinitionHeaderParts.new(
        prefix,
        opening,
        closing,
        parameters,
        result_colon,
        result_type,
        forall_type_parameters,
        @session.source_span(signature_start, signature_end),
        result_arrow: result_arrow,
        failure_restriction: failure_restriction,
        no_alloc_restriction: no_alloc_restriction,
        no_raise_restriction: no_raise_restriction,
        named_constraint: named_constraint,
      )
    end

    private def parse_named_constraint(previous_end : Int64) : NodeRef?
      candidate = named_constraint_keyword_after(previous_end)
      return nil unless candidate
      keyword, next_line = candidate

      if next_line
        newline = @session.current_item
        unless newline.is_a?(ParseTrivia) && newline.kind.newline?
          @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "named constraint continuation changed during parsing")
        end
        @session.consume_item
      end
      @session.skip_horizontal_space
      current_keyword = @session.current_token
      unless current_keyword && current_keyword.same_occurrence?(keyword)
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "named constraint keyword changed during parsing")
      end
      @session.consume_item
      @session.skip_horizontal_space

      formal = @session.current_token
      unless formal && formal.kind.constant? && horizontal_gap?(keyword.span.end_byte, formal.span.start_byte)
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
          "expected an existing generic formal after 'where'")
      end
      @session.consume_item
      @session.skip_horizontal_space

      relation = @session.current_token
      unless relation && relation.kind.identifier? && relation.value == "is" &&
             horizontal_gap?(formal.span.end_byte, relation.span.start_byte)
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
          "expected 'is' after named constraint formal")
      end
      @session.consume_item
      @session.skip_horizontal_space

      contract = @session.current_token
      unless contract && contract.kind.constant? && horizontal_gap?(relation.span.end_byte, contract.span.start_byte)
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
          "expected a bare upper type name after 'is'")
      end
      @session.consume_item

      formal_path = bare_constraint_path(formal)
      contract_path = bare_constraint_path(contract)
      named = @session.append(
        SyntaxNodeKind::NamedConstraint,
        @session.source_span(keyword.span.start_byte, contract.span.end_byte),
        children: [formal_path, contract_path]
      )

      if duplicate = named_constraint_keyword_after(@session.span_for(named).end_byte)
        @session.reject(duplicate[0].span, ParseIssueCode::UnexpectedToken,
          "an explicit generic definition admits only one named constraint")
      end
      named
    end

    private def named_constraint_keyword_after(previous_end : Int64) : Tuple(ParseToken, Bool)?
      layout = SyntaxSourceLayout.new(@session.revision)
      offset = 0
      while item = @session.raw_item_at(offset)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.horizontal_space?
        offset += 1
      end

      next_line = false
      item = @session.raw_item_at(offset)
      if trivia = item.as?(ParseTrivia)
        return nil unless trivia.kind.newline?
        next_line = true
        offset += 1
        while item = @session.raw_item_at(offset)
          trivia = item.as?(ParseTrivia)
          break unless trivia && trivia.kind.horizontal_space?
          offset += 1
        end
      end
      keyword = @session.raw_item_at(offset).as?(ParseToken) || return nil
      return nil unless keyword.kind.identifier? && keyword.value == "where"
      return nil unless AdamasGenericHeader.constraint_gap?(layout, previous_end, keyword.span.start_byte)

      # `where(...)` and other ordinary contextual uses remain body syntax.
      # A constant after `where` begins the reserved named-constraint shape;
      # malformed `where T is ...` continuations are rejected by its parser.
      next_offset = offset + 1
      while item = @session.raw_item_at(next_offset)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.horizontal_space?
        next_offset += 1
      end
      formal = @session.raw_item_at(next_offset).as?(ParseToken)
      return nil unless formal && formal.kind.constant?
      {keyword, next_line}
    end

    private def horizontal_gap?(start_byte : Int64, end_byte : Int64) : Bool
      end_byte > start_byte && SyntaxSourceLayout.new(@session.revision).skip_horizontal_only(start_byte, end_byte) == end_byte
    end

    private def bare_constraint_path(token : ParseToken) : NodeRef
      segment = @session.append(SyntaxNodeKind::PathSegment, token.span, name: token.value)
      @session.append(SyntaxNodeKind::Path, token.span, children: [segment])
    end

    # Both words must be complete tokens on the same line, separated only by
    # horizontal whitespace. A single contextual word remains ordinary syntax.
    private def no_keyword(previous_end : Int64, effect : String) : Tuple(ParseToken, ParseToken)?
      keyword = @session.current_token
      return nil unless keyword && keyword.kind.identifier? && keyword.value == "no" &&
                        keyword.span.start_byte > previous_end
      layout = SyntaxSourceLayout.new(@session.revision)
      return nil unless layout.skip_horizontal_only(previous_end, keyword.span.start_byte) == keyword.span.start_byte

      offset = 1
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space?
            offset += 1
            next
          end
        end
        break
      end
      word = @session.raw_item_at(offset).as?(ParseToken)
      return nil unless word && word.kind.identifier? && word.value == effect &&
                        word.span.start_byte > keyword.span.end_byte &&
                        layout.skip_horizontal_only(keyword.span.end_byte, word.span.start_byte) == word.span.start_byte
      {keyword, word}
    end

    private def parse_no_restriction(previous_end : Int64, effect : String, *, allowed : Bool) : NodeRef?
      return unless @session.language_profile.experimental_adamas?
      return unless words = no_keyword(previous_end, effect)
      keyword, word = words
      unless allowed
        @session.unsupported(keyword.span, "'no #{effect}' requires a concrete root callable or supported class instance method")
      end
      @session.consume_item
      @session.skip_horizontal_space
      @session.consume_item
      @session.skip_horizontal_and_comments
      kind = effect == "alloc" ? SyntaxNodeKind::NoAllocRestriction : SyntaxNodeKind::NoRaiseRestriction
      @session.append(kind,
        @session.source_span(keyword.span.start_byte, word.span.end_byte))
    end

    private def parse_failure_restriction(previous_end : Int64, *, allowed : Bool) : NodeRef?
      return unless @session.language_profile.experimental_adamas?
      return unless keyword = failure_restriction_keyword(previous_end)
      unless allowed
        @session.unsupported(keyword.span, "'fails' requires a concrete root 'def' with a result restriction")
      end

      @session.consume_item
      @session.skip_horizontal_space
      start = @session.raw_item_at(0)
      layout = SyntaxSourceLayout.new(@session.revision)
      unless start && start.span.start_byte > keyword.span.end_byte &&
             layout.skip_horizontal_only(keyword.span.end_byte, start.span.start_byte) == start.span.start_byte &&
             !start.is_a?(ParseTrivia) && !start.as?(ParseToken).try(&.kind.semicolon?)
        @session.reject(keyword.span, ParseIssueCode::ExpectedExpression, "expected an error type after 'fails' on the same line")
      end
      error_type = @expressions.parse_type("declared failure", StatementContext::MethodBody)
      error_end = @session.span_for(error_type).end_byte
      @session.skip_horizontal_and_comments
      if duplicate = failure_restriction_keyword(error_end)
        @session.reject(duplicate.span, ParseIssueCode::UnexpectedToken, "a definition admits only one 'fails' clause")
      end
      @session.append(
        SyntaxNodeKind::FailureRestriction,
        @session.source_span(keyword.span.start_byte, error_end),
        children: [error_type],
      )
    end

    private def failure_restriction_keyword(previous_end : Int64) : ParseToken?
      keyword = @session.current_token
      if keyword && keyword.kind.identifier? && keyword.value == "fails" && keyword.span.start_byte > previous_end &&
         SyntaxSourceLayout.new(@session.revision).skip_horizontal_only(previous_end, keyword.span.start_byte) == keyword.span.start_byte
        keyword
      end
    end

    private def reject_ambiguous_result_or!(result_type : NodeRef) : Nil
      word = @session.current_token
      return unless word && word.kind.identifier? && word.value == "or"
      return unless LogicalWordGrammar.separated?(@session.revision, word.span.start_byte, word.span.end_byte)

      layout = SyntaxSourceLayout.new(@session.revision)
      return unless layout.line_terminator_free?(@session.span_for(result_type).end_byte, word.span.start_byte)

      @session.reject(word.span, ParseIssueCode::UnexpectedToken, "use '|' for a type union or a statement separator before an 'or' call")
    end

    private def require_adamas_input_binder!(parameters : Array(DefinitionParameterParts)) : SourceSpan?
      first_extension : SyntaxNode? = nil
      parameters.each do |parameter|
        # Only ordinary input formals select the binder corridor. A typed
        # block formal may carry a ProcType without introducing a method
        # generic signature.
        next if parameter.special_node

        if binder = parameter.type_binder
          return first_extension.try(&.span) || binder.span
        end
        if restriction = parameter.restriction
          type = @session.node_for(restriction)
          nodes = AdamasGenericHeader.input_nodes(type) { |ref| @session.node_for(ref) }
          if extension = nodes.find { |node| AdamasGenericHeader.input_extension?(node) }
            first_extension ||= extension
            return first_extension.not_nil!.span if nodes.any? { |node| AdamasGenericHeader.type_binder?(node) }
          end
        end
      end
      if first_extension
        notation, example = if first_extension.kind.proc_type?
                              {"callback input notation", "f : type T -> T"}
                            else
                              {"'Array of' input notation", "items : Array of type T"}
                            end
        @session.reject(
          first_extension.span,
          ParseIssueCode::UnexpectedToken,
          "#{notation} requires an explicit generic signature. Use bound type variables in place of concrete types, as in '#{example}'",
        )
      end
      nil
    end

    private def validate_adamas_binders!(
      parameters : Array(DefinitionParameterParts), result_type : NodeRef, named_constraint : NodeRef?,
    ) : Nil
      uses = [] of AdamasGenericHeader::Use
      parameters.each do |parameter|
        type = parameter.restriction.try { |ref| @session.node_for(ref) }
        unless type && parameter.special_node.nil? && parameter.external_name_token.nil? &&
               parameter.default_value.nil? && parameter.splat_token.nil? && !parameter.instance_variable
          evidence = parameter.name_token.try(&.span) || parameter.special_node.try { |ref| @session.span_for(ref) } || @session.span_for(result_type)
          @session.unsupported(evidence, "explicit type binders require simple typed positional parameters")
        end
        input_uses = AdamasGenericHeader.input_uses(type, !parameter.type_binder.nil?) { |ref| @session.node_for(ref) }
        unless input_uses
          @session.unsupported(type.span, "explicit binders require bare formals, Array applications, or unary callbacks between bare formals")
        end
        uses.concat(input_uses)
      end
      result_type_node = @session.node_for(result_type)
      result = AdamasGenericHeader.result_segment(result_type_node) { |ref| @session.node_for(ref) }
      unless result
        @session.unsupported(result_type_node.span, "a generic result must name an input type variable, optionally inside Array(T)")
      end
      constraint = named_constraint.try { |ref| @session.node_for(ref) }
      if error = AdamasGenericHeader.binding_error(uses, result, constraint) { |ref| @session.node_for(ref) }
        @session.reject(error[0], ParseIssueCode::UnexpectedToken, error[1])
      end
    end

    private def reject_bare_indexer_result_name_ahead! : Nil
      start_byte = @session.committed_cursor_position
      return if start_byte + 1 >= @session.revision.byte_size
      return unless @session.revision.byte_at(start_byte) == '['.ord.to_u8 &&
                    @session.revision.byte_at(start_byte + 1) == ']'.ord.to_u8

      cursor = start_byte + 2
      while cursor < @session.revision.byte_size && @session.revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      return if cursor >= @session.revision.byte_size || @session.revision.byte_at(cursor) != ':'.ord.to_u8
      return if cursor + 1 < @session.revision.byte_size && @session.revision.byte_at(cursor + 1) == ':'.ord.to_u8

      @session.unsupported(
        @session.source_span(start_byte, start_byte + 2),
        "method name '[]' is outside the parser slice",
      )
    end

    private def current_definition_name_token : ParseToken?
      @session.with_scan_decision(LexScanDecision::MethodDefinitionName) do
        reject_unrepresented_method_name!
        @session.current_token
      end
    end

    private def reject_unrepresented_method_name! : Nil
      item = @session.raw_item_at(0).as?(ParseUnsupported)
      return unless item

      start_byte = item.span.start_byte
      revision = @session.revision
      return if start_byte >= item.span.end_byte

      name = if revision.byte_at(start_byte) == '`'.ord.to_u8
               "`"
             elsif start_byte + 3 <= item.span.end_byte &&
                   revision.byte_at(start_byte) == '<'.ord.to_u8 &&
                   revision.byte_at(start_byte + 1) == '='.ord.to_u8 &&
                   revision.byte_at(start_byte + 2) == '>'.ord.to_u8
               "<=>"
             else
               return
             end

      @session.unsupported(
        @session.source_span(start_byte, start_byte + name.bytesize),
        "method name '#{name}' is outside the parser slice",
      )
    end

    private def parse_forall_type_parameter_list!(keyword : ParseToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_space
      parameters = [] of NodeRef
      names = Set(String).new

      loop do
        token = @session.current_token
        unless token
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a type parameter after 'forall'")
        end
        unless token.kind.constant?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "forall parameters must be constant identifiers")
        end
        unless names.add?(token.value)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "duplicate forall type parameter #{token.value}")
        end
        @session.consume_item
        parameters << @session.append(SyntaxNodeKind::TypeParameter, token.span, name: token.value)
        @session.skip_horizontal_space
        following = @session.current_item
        if comma = following.as?(ParseToken)
          break unless comma.kind.comma?
          @session.consume_item
          @session.skip_horizontal_space
        else
          break
        end
      end

      last = parameters.last? || raise ArgumentError.new("forall type-parameter list cannot be empty")
      @session.append(
        SyntaxNodeKind::ForallTypeParameterList,
        @session.source_span(keyword.span.start_byte, @session.span_for(last).end_byte),
        children: parameters
      )
    end

    # These source shapes are parsed by the shared grammar but cannot be
    # projected into the current MethodSignature layout. Keep this fact common
    # to nominal and root MethodDef adapters.
    def method_signature_layout_refusal(header : DefinitionHeaderParts) : Tuple(SourceSpan, String)?
      layout = SyntaxSourceLayout.new(@session.revision)
      has_untyped_parameter = header.parameters.any? do |parameter|
        parameter.special_node.nil? && !parameter.name_token.nil? && parameter.restriction.nil?
      end
      if has_untyped_parameter &&
         !layout.line_terminator_free?(header.signature_span.start_byte, header.signature_span.end_byte)
        return {
          header.signature_span,
          "multiline method signatures are outside the SourceSpan slice",
        }
      end

      nil
    end

    def parse_prefix(keyword : ParseToken, name_description : String) : DefinitionPrefixParts
      @session.consume_item
      skip_header_trivia
      reject_bare_indexer_result_name_ahead!
      receiver : ParseToken? = nil
      name = current_definition_name_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{name_description} after '#{keyword.value}'")
      end

      if name.kind.keyword? && name.value == "self"
        if following_ignoring_all_trivia = peek_after_header_trivia(1).as?(ParseToken)
          if following_ignoring_all_trivia.kind.dot?
            following_ignoring_horizontal = @session.peek_after_ignored(1).as?(ParseToken)
            unless following_ignoring_horizontal && following_ignoring_horizontal.same_occurrence?(following_ignoring_all_trivia)
              @session.reject(
                following_ignoring_all_trivia.span,
                ParseIssueCode::UnexpectedToken,
                "unexpected token: '.'",
              )
            end
          end
        end
      end

      if name.kind.keyword? && name.value == "self" &&
         @session.peek_after_ignored(1).as?(ParseToken).try(&.kind.dot?) == true
        receiver = name
        @session.consume_item
        dot = @session.current_token
        unless dot && dot.kind.dot?
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "self receiver requires '.' before the #{name_description}")
        end
        @session.consume_item
        skip_header_trivia
        reject_bare_indexer_result_name_ahead!
        name = current_definition_name_token
        unless name
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{name_description} after 'self.'")
        end
      end

      parsed_name = parse_definition_name!(name_description, allow_setter: keyword.value == "def")
      if parsed_name.kind.compound_assignment?
        @session.reject(parsed_name.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment operator cannot be a method name")
      end
      DefinitionPrefixParts.new(keyword, receiver, parsed_name)
    end

    private def parse_definition_name!(name_description : String, allow_setter : Bool) : DefinitionNameParts
      first = current_definition_name_token
      unless first
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{name_description} after 'def'")
      end

      unless first.kind.left_bracket?
        @session.consume_item
        reject_suffixed_setter_name!(first) if allow_setter
        reject_spaced_setter_name!(first) if allow_setter
        if allow_setter && MethodDefinitionNameGrammar.setter_base_name_token?(first.kind, first.value) &&
           first.span.end_byte < @session.revision.byte_size &&
           @session.revision.byte_at(first.span.end_byte) == '='.ord.to_u8
          suffix = @session.current_token
          if suffix && suffix.kind.assign? && first.span.end_byte == suffix.span.start_byte
            @session.consume_item
            return DefinitionNameParts.new(
              first.kind,
              first.value + suffix.value,
              @session.source_span(first.span.start_byte, suffix.span.end_byte)
            )
          end
        end
        return DefinitionNameParts.new(first.kind, first.value, first.span)
      end

      @session.with_scan_decision(LexScanDecision::MethodDefinitionName) do
        @session.consume_item
        closing = @session.current_token
        unless closing && closing.kind.right_bracket? && first.span.end_byte == closing.span.start_byte
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "method indexer brackets must be contiguous")
        end
        @session.consume_item
        name_end = closing.span.end_byte
        spelling = "[]"

        if suffix = @session.current_token
          if suffix.span.start_byte == closing.span.end_byte && suffix.kind.in?(LexTokenKind::Assign, LexTokenKind::Question)
            @session.consume_item
            spelling += suffix.value
            name_end = suffix.span.end_byte
          end
        end

        unless MethodDefinitionNameGrammar.valid_composite_spelling?(spelling)
          @session.reject(first.span, ParseIssueCode::UnexpectedToken, "unsupported composite method name")
        end
        DefinitionNameParts.new(
          first.kind,
          spelling,
          @session.source_span(first.span.start_byte, name_end),
          composite: true
        )
      end
    end

    private def reject_suffixed_setter_name!(name : ParseToken) : Nil
      suffix_start = name.span.end_byte
      return if suffix_start >= @session.revision.byte_size

      first_suffix = @session.revision.byte_at(suffix_start)
      invalid_end = if (name.value.ends_with?('?') || name.value.ends_with?('!')) && first_suffix == '='.ord.to_u8
                      suffix_start + 1
                    elsif first_suffix.in?('!'.ord.to_u8, '?'.ord.to_u8) &&
                          suffix_start + 1 < @session.revision.byte_size &&
                          @session.revision.byte_at(suffix_start + 1) == '='.ord.to_u8
                      suffix_start + 2
                    else
                      nil
                    end
      return unless invalid_end

      @session.reject(
        @session.source_span(name.span.start_byte, invalid_end),
        ParseIssueCode::UnexpectedToken,
        "setter method names cannot end in '?' or '!'",
      )
    end

    private def reject_spaced_setter_name!(name : ParseToken) : Nil
      return unless MethodDefinitionNameGrammar.setter_base_name_token?(name.kind, name.value)

      byte = name.span.end_byte
      return if byte >= @session.revision.byte_size
      return unless @session.revision.byte_at(byte).in?(0x20_u8, 0x09_u8)

      while byte < @session.revision.byte_size && @session.revision.byte_at(byte).in?(0x20_u8, 0x09_u8)
        byte += 1
      end
      return if byte >= @session.revision.byte_size || @session.revision.byte_at(byte) != '='.ord.to_u8

      @session.reject(
        @session.source_span(name.span.start_byte, byte + 1),
        ParseIssueCode::UnexpectedToken,
        "setter method names must place '=' directly after the name",
      )
    end

    def consume_optional_opening_paren : ParseToken?
      token = @session.with_scan_decision(LexScanDecision::TypeColon) do
        @session.current_token
      end
      return nil unless token && token.kind.left_paren?
      @session.consume_item.as(ParseToken)
    end

    def consume_type_colon? : ParseToken?
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        token = @session.current_token
        if token && token.kind.colon?
          @session.consume_item.as(ParseToken)
        else
          nil
        end
      end
    end

    def consume_body_separator!(construct : String, expression_context : StatementContext? = nil, required : Bool = true) : Nil
      separated = false
      loop do
        item = if separated && expression_context
                 @session.expression_start_item(expression_context.not_nil!)
               else
                 @session.current_item
               end
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
            separated = true
          else
            break
          end
        else
          break
        end
        @session.skip_horizontal_and_comments
      end
      @session.unsupported(@session.current_item.try(&.span) || @session.eof_span, "#{construct} header requires a statement separator") if required && !separated
    end

    def consume_end!(construct : String) : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end

    private def skip_header_trivia : Nil
      offset = 0
      while item = @session.raw_item_at(offset)
        break unless item.is_a?(ParseTrivia)
        offset += 1
      end
      @session.advance_raw(offset) if offset > 0
    end

    private def peek_after_header_trivia(offset : Int32) : ParseEvent?
      position = offset
      while item = @session.raw_item_at(position)
        return item unless item.is_a?(ParseTrivia)
        position += 1
      end
      nil
    end
  end
end
