module AdamasV2
  private enum TypeNotationOwner
    Default
    RootCExport
    CBinding
  end

  # Shared recursive annotation syntax. Paths share the expression
  # recognizer; nullable suffixes are iterated so AST depth, rather than host
  # recursion, remains the limiting resource.
  private class TypeParser
    @session : ParseSession
    @paths : PathParser
    @type_of : TypeOfParser
    @numeric_literals : NumericLiteralParser
    @statement_context_provider : Proc(StatementContext)
    @expression_context_provider : Proc(ExpressionParseContext)
    @active_statement_context : StatementContext?
    @active_expression_parse_context : ExpressionParseContext?
    @parsing_static_array_size = false
    @type_notation_owner = TypeNotationOwner::Default
    @layout : SyntaxSourceLayout
    @bare_proc_types : BareProcTypeParser

    def initialize(
      @session : ParseSession,
      @paths : PathParser,
      @type_of : TypeOfParser,
      @statement_context_provider : Proc(StatementContext),
      @expression_context_provider : Proc(ExpressionParseContext),
    )
      @active_statement_context = nil
      @active_expression_parse_context = nil
      @layout = SyntaxSourceLayout.new(@session.revision)
      @numeric_literals = NumericLiteralParser.new(@session)
      @bare_proc_types = BareProcTypeParser.new(@session)
    end

    def parse(
      description : String,
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
      *,
      allow_trailing_proc_arrow : Bool = false,
      root_c_export : Bool = false,
    ) : NodeRef
      notation_owner = root_c_export ? TypeNotationOwner::RootCExport : TypeNotationOwner::Default
      with_type_context(context, expression_parse_context, notation_owner: notation_owner) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          parse_scoped(description, allow_trailing_proc_arrow: allow_trailing_proc_arrow)
        end
      end
    end

    def parse_adamas_input(
      description : String,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      with_type_context(context, expression_context) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          input = parse_scoped(description, adamas_input: true, allow_trailing_proc_arrow: true)
          arrow = @session.current_token
          if arrow && arrow.kind.proc_arrow?
            @session.consume_item
            output = parse_scoped("callback result", adamas_input: true)
            unless horizontal_gap_fills?(@session.span_for(input).end_byte, arrow.span.start_byte) &&
                   horizontal_gap_fills?(arrow.span.end_byte, @session.span_for(output).start_byte)
              @session.reject(arrow.span, ParseIssueCode::UnexpectedToken, "callback types must keep both sides of '->' on the same line")
            end
            @bare_proc_types.build([input], arrow, output)
          else
            input
          end
        end
      end
    end

    # TypeAlias RHSs share the ordinary recursive type atoms and the common
    # BareProcType grammar. The alias owner is validated separately; this
    # entry admits direct bare or parenthesized arrow ProcTypes with
    # common-type inputs and an optional common-type output.
    def parse_type_alias_rhs(
      description : String,
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
    ) : NodeRef
      with_type_context(context, expression_parse_context) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          policy = ProcTypePolicy.new(true, false, -> { false }, allow_parenthesized_proc_inputs: true)
          parse_scoped(description, proc_type_policy: policy)
        end
      end
    end

    # Expression-owned type prefixes may end at a logical-or operator and, when
    # the enclosing expression has a live ternary delimiter, at its colon.
    # Nested and annotation types continue to use the strict parse entry above.
    def parse_expression_owned_type(description : String) : NodeRef
      with_type_context(nil, nil) do
        @session.with_scan_decision(LexScanDecision::ExpressionTypeSyntax) do
          parse_scoped(description, allow_expression_or: true)
        end
      end
    end

    # FFI and C aggregate slots share the ordinary type atoms and recursive
    # syntax while opting into arrow Proc forms only at selected declaration
    # slots.
    def parse_lib_function_type(
      description : String,
      allow_bare_proc : Bool,
      allow_grouped_proc : Bool,
      comma_boundary : Proc(Bool),
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
      allow_parenthesized_proc_inputs : Bool = false,
    ) : NodeRef
      with_type_context(context, expression_parse_context, notation_owner: TypeNotationOwner::CBinding) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          policy = ProcTypePolicy.new(
            allow_bare_proc,
            allow_grouped_proc,
            comma_boundary,
            allow_parenthesized_proc_inputs
          )
          parse_scoped(description, proc_type_policy: policy)
        end
      end
    end

    # Include accepts one Path or adjacent generic application as its root
    # target. Keep this narrower than annotation parsing: no grouped,
    # nullable, or union root can enter through this shared atom production.
    def parse_path_or_generic_target(
      description : String,
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
    ) : NodeRef
      with_type_context(context, expression_parse_context) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          item = @session.current_item
          token = item.as?(ParseToken)
          unless token && (token.kind.constant? || token.kind.double_colon?)
            @session.unsupported(item ? item.span : @session.eof_span,
              "#{description} must begin with a constant path")
          end

          target = parse_atom(description)
          unless @session.node_for(target).kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType)
            @session.unsupported(@session.span_for(target), "#{description} must be a Path or GenericType")
          end
          target
        end
      end
    end

    # Value expressions retain a distinct root kind while sharing recursive
    # type-argument syntax.
    def parse_expression_path_application(
      base : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      with_type_context(context, expression_parse_context) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          opener = @session.current_token
          unless opener && opener.kind.left_paren?
            return base
          end

          base_span = @session.span_for(base)
          unless base_span.end_byte == opener.span.start_byte
            @session.reject(
              opener.span,
              ParseIssueCode::UnexpectedToken,
              "generic value opener must be adjacent to its path"
            )
          end

          parse_generic(
            base,
            opener,
            SyntaxNodeKind::GenericApplication,
            expression_path_candidate: true
          )
        end
      end
    end

    def horizontal_gap_fills?(start_byte : Int64, end_byte : Int64) : Bool
      @layout.skip_horizontal_only(start_byte, end_byte) == end_byte
    end

    # IsAPredicate reuses the recursive type productions while keeping the
    # parenthesized and bare outer-expression terminators distinct. Once a
    # grouped or generic type opens its own delimiter, that delimiter owns
    # whitespace inside it in either call form.
    def parse_is_a_target(parenthesized : Bool = false) : NodeRef
      with_type_context(nil, nil) do
        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          skip_scoped_type_trivia(parenthesized)
          first = @session.current_item
          token = first.as?(ParseToken)
          refuse_proc_type(token) if token && token.kind.proc_arrow?
          unless token && (token.kind.constant? || token.kind.double_colon? || token.kind.left_paren?)
            if first
              @session.unsupported(first.span, "IsA target must begin with a measured constant type")
            end
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected an IsA target type")
          end

          target = parse_scoped("IsA target", is_a_parenthesized: parenthesized)
          unless IsAPredicateTypeTreeValidator.new(@session.revision, [] of SyntaxNode)
                   .valid?(target) { |ref| @session.node_for(ref) }
            @session.unsupported(@session.span_for(target), "IsA target is outside the recursive constant-type profile")
          end
          target
        end
      end
    end

    private def parse_scoped(
      description : String,
      allow_expression_or : Bool = false,
      is_a_parenthesized : Bool? = nil,
      proc_type_policy : ProcTypePolicy? = nil,
      adamas_input : Bool = false,
      allow_trailing_proc_arrow : Bool = false,
    ) : NodeRef
      skip_scoped_type_trivia(is_a_parenthesized)
      if proc_type_policy && proc_type_policy.allow_bare_proc
        if arrow = @session.current_token
          if arrow.kind.proc_arrow?
            return parse_bare_proc_type(nil, description, proc_type_policy).type_ref
          end
        end
      end

      first = if (policy = proc_type_policy) && policy.allow_parenthesized_proc_inputs &&
                 (opener = @session.current_token) && opener.kind.left_paren?
                first_ref, is_proc_type = parse_parenthesized_proc_type_or_group(opener, description, policy)
                return first_ref if is_proc_type
                apply_type_suffixes(first_ref)
              else
                parse_suffixed(
                  description,
                  is_a_parenthesized,
                  proc_type_policy,
                  adamas_input: adamas_input
                )
              end
      arms = [first]

      loop do
        skip_scoped_type_trivia(is_a_parenthesized)
        separator = @session.current_token
        break unless separator && separator.kind.pipe?

        @session.consume_item
        skip_union_continuation_trivia(is_a_parenthesized)
        arms << parse_suffixed(
          description,
          is_a_parenthesized,
          proc_type_policy,
          adamas_input: adamas_input
        )
      end

      if suffix = @session.current_token
        # Only a callback owner can use a trailing arrow as its delimiter.
        if suffix.kind.proc_arrow? && !@parsing_static_array_size && !allow_trailing_proc_arrow && proc_type_policy.nil?
          refuse_proc_type(suffix)
        elsif suffix.kind.or? && !allow_expression_or
          @session.reject(suffix.span, ParseIssueCode::UnexpectedToken, "expected a single '|' in a type union")
        elsif suffix.kind.left_paren?
          @session.unsupported(suffix.span, "generic type syntax is outside the parser slice")
        end
      end

      type_ref = if arms.size == 1
                   first
                 else
                   first_span = @session.span_for(arms.first)
                   last_span = @session.span_for(arms.last)
                   @session.append(
                     SyntaxNodeKind::UnionType,
                     @session.source_span(first_span.start_byte, last_span.end_byte),
                     children: arms
                   )
                 end
      return type_ref unless proc_type_policy && proc_type_policy.allow_bare_proc

      parse_bare_proc_type(type_ref, description, proc_type_policy).type_ref
    end

    private def refuse_proc_type(arrow : ParseToken) : NoReturn
      if @type_notation_owner.c_binding?
        @session.unsupported(arrow.span, "callback type notation is outside the C binding ABI slice in this type position")
      end
      refuse_type_notation(arrow, "callback type notation", "Proc types are outside the parser slice in this type position")
    end

    private def refuse_type_notation(marker : ParseToken, notation : String, message : String) : NoReturn
      case @type_notation_owner
      when TypeNotationOwner::RootCExport
        message = "#{notation} is outside the root C export slice. Use concrete ABI types"
      when TypeNotationOwner::CBinding
        message = "#{notation} is outside the C binding ABI slice. Use concrete ABI types"
      end
      @session.unsupported(marker.span, message)
    end

    # At a caller-authorized direct RHS only, parse the contents of a leading
    # pair of parentheses as a possible Proc input list. Parsing the list
    # before checking the following arrow keeps typeof inputs in their normal
    # parser context and avoids speculative lexer lookahead. A single input
    # without an arrow retains ordinary grouped-type behavior.
    private def parse_parenthesized_proc_type_or_group(
      opener : ParseToken,
      description : String,
      policy : ProcTypePolicy,
    ) : Tuple(NodeRef, Bool)
      @session.with_nesting(opener.span, "parenthesized Proc input list") do
        @session.consume_item
        skip_scoped_type_trivia(true)

        inputs = [] of NodeRef
        first = @session.current_token
        closing : ParseToken? = nil
        first_comma : ParseToken? = nil
        trailing_comma : ParseToken? = nil

        if first && first.kind.proc_arrow?
          unless policy.allow_grouped_proc
            @session.reject(first.span, ParseIssueCode::UnexpectedToken,
              "expected a type inside grouped type")
          end
          grouped_proc = parse_bare_proc_type(nil, description, policy.grouped_child).type_ref
          grouped_close = @session.current_token
          unless grouped_close && grouped_close.kind.right_paren?
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
              "expected ')' to close grouped type")
          end
          @session.consume_item
          grouped = @session.append(
            SyntaxNodeKind::GroupedType,
            @session.source_span(opener.span.start_byte, grouped_close.span.end_byte),
            children: [grouped_proc]
          )
          return {grouped, false}
        end

        if first && first.kind.right_paren?
          closing = first
          @session.consume_item
        else
          loop do
            inputs << parse_scoped(description, is_a_parenthesized: true, proc_type_policy: policy.proc_input)
            skip_scoped_type_trivia(true)
            delimiter = @session.current_token
            unless delimiter
              item = @session.current_item
              @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
                "expected ',' or ')' after parenthesized Proc input")
            end

            if delimiter.kind.comma?
              first_comma ||= delimiter
              @session.consume_item
              skip_scoped_type_trivia(true)
              following = @session.current_token
              unless following
                item = @session.current_item
                @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
                  "expected a Proc input after ','")
              end
              if following.kind.right_paren?
                trailing_comma = delimiter
                closing = following
                @session.consume_item
                break
              end
              next
            elsif delimiter.kind.proc_arrow?
              unless policy.allow_grouped_proc
                @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken,
                  "expected ',' or ')' after parenthesized Proc input")
              end
              @session.consume_item
              output = parse_proc_output(description, policy.grouped_child)
              grouped_close = @session.current_token
              unless grouped_close && grouped_close.kind.right_paren?
                item = @session.current_item
                @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
                  "expected ')' to close grouped type")
              end
              @session.consume_item
              grouped_proc = @bare_proc_types.build_grouped(
                inputs,
                opener,
                grouped_close,
                delimiter,
                output
              )
              return {grouped_proc, false}
            elsif delimiter.kind.right_paren?
              closing = delimiter
              @session.consume_item
              break
            else
              @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken,
                "expected ',' or ')' after parenthesized Proc input")
            end
          end
        end

        close = closing.not_nil!
        @session.skip_horizontal_space
        arrow = @session.raw_item_at(0).as?(ParseToken)
        if arrow && arrow.kind.proc_arrow?
          if trailing_comma
            @session.unsupported(trailing_comma.span,
              "trailing commas in parenthesized Proc inputs are outside the parser slice")
          end
          @session.consume_item
          output = parse_proc_output(description, policy)
          return {@bare_proc_types.build_parenthesized(inputs, opener, close, arrow, output), true}
        end

        if trailing_comma
          @session.reject(trailing_comma.not_nil!.span, ParseIssueCode::UnexpectedToken,
            "expected ')' to close grouped type")
        end

        if inputs.size == 1
          grouped = @session.append(
            SyntaxNodeKind::GroupedType,
            @session.source_span(opener.span.start_byte, close.span.end_byte),
            children: inputs
          )
          return {grouped, false}
        end

        if inputs.empty?
          @session.reject(close.span, ParseIssueCode::UnexpectedToken, "expected a type inside grouped type")
        end

        @session.reject(first_comma.not_nil!.span, ParseIssueCode::UnexpectedToken,
          "expected ')' to close grouped type")
      end
    end

    # A union arm may continue after its pipe. Newlines are admitted only on
    # this side of the separator; the required next type still owns any
    # missing-arm or non-trivia token error.
    private def skip_union_continuation_trivia(is_a_parenthesized : Bool?) : Nil
      return if is_a_parenthesized == false

      while item = @session.current_item
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end

    private def parse_suffixed(
      description : String,
      is_a_parenthesized : Bool? = nil,
      proc_type_policy : ProcTypePolicy? = nil,
      *,
      adamas_input : Bool = false,
    ) : NodeRef
      apply_type_suffixes(
        parse_atom(
          description,
          is_a_parenthesized,
          proc_type_policy,
          adamas_input: adamas_input
        )
      )
    end

    private def apply_type_suffixes(type_ref : NodeRef) : NodeRef
      node = type_ref
      loop do
        suffix = @session.current_token
        break unless suffix

        if suffix.kind.left_bracket?
          if contains_proc_type_in_type_tree?(node)
            @session.unsupported(suffix.span,
              "static array suffixes on ProcType elements are outside the shared type slice")
          end
          node = parse_static_array_suffix(node, suffix)
          next
        end

        break unless suffix.kind.question? || suffix.kind.star?

        @session.consume_item
        child_span = @session.span_for(node)
        kind = suffix.kind.star? ? SyntaxNodeKind::PointerType : SyntaxNodeKind::NilableType
        node = @session.append(
          kind,
          @session.source_span(child_span.start_byte, suffix.span.end_byte),
          children: [node]
        )
      end

      node
    end

    private def parse_static_array_suffix(element_ref : NodeRef, opener : ParseToken) : NodeRef
      @session.with_nesting(opener.span, "static array type") do
        @session.consume_item
        skip_complete_type_trivia

        size_start = @session.current_token
        unless size_start
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
            "expected a static array size argument")
        end
        if size_start.kind.right_bracket?
          @session.reject(size_start.span, ParseIssueCode::UnexpectedToken,
            "static array type suffix requires a size argument")
        end
        if static_array_size_intrinsic?(size_start)
          @session.unsupported(size_start.span,
            "sizeof, alignment, and offset static array sizes are outside the supported type slice")
        end

        size_ref = if size_start.kind.integer_literal?
                     @session.consume_item
                     @numeric_literals.parse_integer(size_start)
                   elsif size_start.kind.float_literal?
                     @session.consume_item
                     @numeric_literals.parse_float(size_start)
                   else
                     parse_static_array_size_type
                   end

        if contains_proc_type_in_type_tree?(size_ref)
          @session.unsupported(@session.span_for(size_ref),
            "ProcType static array sizes are outside the shared type slice")
        end
        size_node = @session.node_for(size_ref)
        unless size_node.kind.common_type_root? || size_node.kind.number_literal?
          @session.unsupported(@session.span_for(size_ref),
            "static array size must be a numeric literal or recursive common type")
        end

        skip_complete_type_trivia
        closing = @session.current_token
        unless closing && closing.kind.right_bracket?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
            "expected ']' after static array size argument")
        end
        @session.consume_item

        element_span = @session.span_for(element_ref)
        @session.append(
          SyntaxNodeKind::StaticArrayType,
          @session.source_span(element_span.start_byte, closing.span.end_byte),
          children: [element_ref, size_ref]
        )
      end
    end

    # The size owner rejects misplaced arrows as syntax instead of treating
    # them as unsupported Proc types in ordinary type positions.
    private def parse_static_array_size_type : NodeRef
      previous_size_context = @parsing_static_array_size
      begin
        @parsing_static_array_size = true
        parse_scoped("static array size argument", is_a_parenthesized: true)
      ensure
        @parsing_static_array_size = previous_size_context
      end
    end

    private def static_array_size_intrinsic?(token : ParseToken) : Bool
      token.kind.keyword? && token.value.in?(
        "sizeof", "instance_sizeof", "alignof", "instance_alignof", "offsetof"
      )
    end

    private def skip_complete_type_trivia : Nil
      while item = @session.current_item
        break unless item.is_a?(ParseTrivia)
        @session.consume_item
      end
    end

    # ProcType authority is granted by specific FFI/aggregate/type-alias
    # owners. The shared array suffix does not extend that authority to either
    # the element or size role, including a grouped ProcType wrapper.
    private def contains_proc_type_in_type_tree?(root : NodeRef) : Bool
      pending = [root]
      visited = [] of Int32
      until pending.empty?
        ref = pending.pop
        next if visited.includes?(ref.index.to_i32)
        visited << ref.index.to_i32
        node = @session.node_for(ref)
        return true if node.kind.proc_type?
        next if node.kind.type_of?
        node.children.each { |child| pending << child }
      end
      false
    end

    private def parse_atom(
      description : String,
      is_a_parenthesized : Bool? = nil,
      proc_type_policy : ProcTypePolicy? = nil,
      *,
      adamas_input : Bool = false,
    ) : NodeRef
      if atom = @session.current_token
        refuse_proc_type(atom) if atom.kind.proc_arrow? && !@parsing_static_array_size
        if atom.kind.keyword? && atom.value == "type" && @session.language_profile.experimental_adamas?
          return parse_nested_type_binder(atom) if adamas_input
          refuse_type_notation(atom, "explicit type binder notation", "explicit type binders require an ungrouped root Adamas def input")
        end
        if typeof_keyword?(atom)
          return @type_of.parse(atom, typeof_statement_context, typeof_expression_context)
        end
        if atom.kind.keyword? && atom.value == "self"
          @session.consume_item
          return @session.append(SyntaxNodeKind::SelfType, atom.span, value: "self")
        end
        if atom.kind.underscore?
          @session.consume_item
          return @session.append(SyntaxNodeKind::WildcardType, atom.span)
        end
        if atom.kind.left_brace?
          return @session.with_scan_decision(LexScanDecision::TypeSyntax) do
            parse_tuple_type(atom)
          end
        end
      end
      atom = @session.current_token
      if atom && atom.kind.left_paren?
        return @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          parse_group(atom, is_a_parenthesized, proc_type_policy)
        end
      end

      base = @paths.parse(description)
      if @session.language_profile.experimental_adamas? && (marker = @session.peek_after_ignored(0).as?(ParseToken)) &&
         marker.kind.keyword? && marker.value == "of"
        return parse_adamas_array_type(base, marker) if adamas_input
        refuse_type_notation(marker, "'of' type notation", "'of' type applications are only supported in input restrictions of a root Adamas def")
      end
      opener = @session.current_token
      return base unless opener && opener.kind.left_paren?

      base_span = @session.span_for(base)
      unless base_span.end_byte == opener.span.start_byte
        @session.reject(
          opener.span,
          ParseIssueCode::UnexpectedToken,
          "generic type opener must be adjacent to its path"
        )
      end

      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_generic(base, opener, is_a_parenthesized: is_a_parenthesized, adamas_input: adamas_input)
      end
    end

    private def parse_nested_type_binder(marker : ParseToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_space
      name = @session.current_token
      unless name && name.kind.constant? && marker.span.end_byte < name.span.start_byte
        @session.reject(name.try(&.span) || marker.span, ParseIssueCode::UnexpectedToken, "expected a constant identifier after 'type'")
      end
      @session.consume_item
      segment = @session.append(SyntaxNodeKind::PathSegment, name.span, name: name.value)
      @session.append(
        SyntaxNodeKind::Path,
        @session.source_span(marker.span.start_byte, name.span.end_byte),
        value: "type",
        children: [segment]
      )
    end

    private def parse_adamas_array_type(base : NodeRef, marker : ParseToken) : NodeRef
      base_node = @session.node_for(base)
      segment = CallableTypeFormals.bare_segment(base_node) { |ref| @session.node_for(ref) }
      unless segment.try(&.name) == "Array"
        @session.unsupported(marker.span, "'of' type application is admitted for Array input restrictions")
      end
      @session.skip_horizontal_space
      @session.consume_item
      @session.skip_horizontal_space
      argument_start = @session.current_token
      unless argument_start && AdamasGenericHeader.array_application_gap?(@layout, base_node.span.end_byte, argument_start.span.start_byte)
        @session.reject(marker.span, ParseIssueCode::UnexpectedToken, "Array type application requires a horizontal gap on each side of 'of'")
      end
      @session.with_nesting(marker.span, "Array type") do
        argument = parse_atom("Array element type", adamas_input: true)
        @session.append(
          SyntaxNodeKind::GenericType,
          @session.source_span(base_node.span.start_byte, @session.span_for(argument).end_byte),
          value: "of",
          children: [base, argument]
        )
      end
    end

    private def parse_tuple_type(opener : ParseToken) : NodeRef
      @session.with_nesting(opener.span, "tuple type") do
        @session.consume_item
        skip_tuple_continuation_trivia
        first = @session.current_token
        unless first
          item = @session.current_item
          span = item ? item.span : @session.eof_span
          @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a tuple type element")
        end
        if first.kind.right_brace?
          @session.reject(first.span, ParseIssueCode::UnexpectedToken, "tuple types require at least one element")
        end

        children = [] of NodeRef
        closing : ParseToken? = nil
        loop do
          if named_type_argument_ahead?
            key = @session.current_token.not_nil!
            @session.unsupported(key.span, "NamedTuple type syntax is outside the common type slice")
          end
          children << parse_scoped("tuple type element")
          delimiter = @session.current_token
          unless delimiter
            item = @session.current_item
            span = item ? item.span : @session.eof_span
            @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ',' or '}' after tuple type element")
          end

          if delimiter.kind.comma?
            @session.consume_item
            skip_tuple_continuation_trivia
            next_item = @session.current_token
            unless next_item
              item = @session.current_item
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a tuple type element or '}'")
            end
            if next_item.kind.right_brace?
              closing = next_item
              @session.consume_item
              break
            elsif next_item.kind.comma?
              @session.reject(next_item.span, ParseIssueCode::UnexpectedToken, "expected a tuple type element")
            end
          elsif delimiter.kind.right_brace?
            closing = delimiter
            @session.consume_item
            break
          elsif delimiter.kind.colon?
            @session.unsupported(delimiter.span, "NamedTuple type syntax is outside the common type slice")
          else
            @session.refuse_metaclass_type!(delimiter)
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or '}' after tuple type element")
          end
        end

        close = closing.not_nil!
        @session.append(
          SyntaxNodeKind::TupleType,
          @session.source_span(opener.span.start_byte, close.span.end_byte),
          children: children
        )
      end
    end

    private def skip_tuple_continuation_trivia : Nil
      while item = @session.current_item
        break unless item.is_a?(ParseTrivia)
        @session.consume_item
      end
    end

    private def typeof_keyword?(token : ParseToken) : Bool
      token.kind.keyword? && token.value == "typeof"
    end

    private def typeof_statement_context : StatementContext
      @active_statement_context || @statement_context_provider.call
    end

    private def typeof_expression_context : ExpressionParseContext
      @active_expression_parse_context || @expression_context_provider.call
    end

    private def with_type_context(
      context : StatementContext?,
      expression_parse_context : ExpressionParseContext?,
      *,
      notation_owner : TypeNotationOwner = TypeNotationOwner::Default,
      &block : -> T
    ) : T forall T
      previous_statement_context = @active_statement_context
      previous_expression_parse_context = @active_expression_parse_context
      previous_size_context = @parsing_static_array_size
      previous_notation_owner = @type_notation_owner
      # A new type entry, including one inside typeof, has its own owner.
      @parsing_static_array_size = false
      @type_notation_owner = notation_owner
      @active_statement_context = context || previous_statement_context || @statement_context_provider.call
      @active_expression_parse_context = expression_parse_context || previous_expression_parse_context || @expression_context_provider.call
      begin
        yield
      ensure
        @active_statement_context = previous_statement_context
        @active_expression_parse_context = previous_expression_parse_context
        @parsing_static_array_size = previous_size_context
        @type_notation_owner = previous_notation_owner
      end
    end

    private def parse_bare_proc_type(
      first_input : NodeRef?,
      description : String,
      policy : ProcTypePolicy,
    ) : BareProcTypeResult
      @bare_proc_types.parse(
        first_input,
        policy.comma_boundary,
        ->(input : NodeRef, count : Int32) { proc_input_delimiter },
        ->(comma_end : Int64, count : Int32) { proc_input_after_comma(description, policy) },
        ->(arrow : ParseToken) { parse_proc_output(description, policy) },
        "expected '->' after Proc inputs"
      )
    end

    private def proc_input_delimiter : ParseToken?
      skip_scoped_type_trivia(nil)
      item = @session.current_item
      token = item.as?(ParseToken)
      if token
        token
      elsif item.nil? || item.as?(ParseTrivia).try(&.kind.newline?)
        nil
      else
        @session.reject(item.span, ParseIssueCode::ExpectedExpression,
          "expected '->' after Proc input")
      end
    end

    private def proc_input_after_comma(description : String, policy : ProcTypePolicy) : NodeRef
      skip_scoped_type_trivia(nil)
      item = @session.current_item
      following = item.as?(ParseToken)
      unless following
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedExpression,
          "expected a Proc input or '->' after ','")
      end
      if following.kind.proc_arrow? || following.kind.right_paren?
        @session.reject(following.span, ParseIssueCode::ExpectedExpression, "expected a Proc input after ','")
      end
      parse_scoped(description, proc_type_policy: policy.proc_input)
    end

    private def parse_proc_output(description : String, policy : ProcTypePolicy) : NodeRef?
      skip_scoped_type_trivia(nil)
      item = @session.current_item
      token = item.as?(ParseToken)
      return nil unless token
      return nil if token.kind.right_paren?
      return nil if token.kind.comma? && policy.comma_boundary.call

      parse_scoped(description, proc_type_policy: policy.proc_output)
    end

    private def parse_group(
      opener : ParseToken,
      is_a_parenthesized : Bool? = nil,
      proc_type_policy : ProcTypePolicy? = nil,
    ) : NodeRef
      @session.with_nesting(opener.span, "grouped type") do
        @session.consume_item
        grouped_policy = if policy = proc_type_policy
                           policy.allow_grouped_proc ? policy.grouped_child : nil
                         end
        child = parse_scoped(
          "grouped type",
          is_a_parenthesized: delimited_type_trivia_policy(is_a_parenthesized),
          proc_type_policy: grouped_policy
        )
        closing = @session.current_token
        unless closing && closing.kind.right_paren?
          @session.unsupported(closing.span, "type lists in parentheses are outside the parser slice here") if closing && closing.kind.comma?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ')' to close grouped type")
        end
        @session.consume_item

        @session.append(
          SyntaxNodeKind::GroupedType,
          @session.source_span(opener.span.start_byte, closing.span.end_byte),
          children: [child]
        )
      end
    end

    private def parse_generic(
      base : NodeRef,
      opener : ParseToken,
      root_kind : SyntaxNodeKind = SyntaxNodeKind::GenericType,
      is_a_parenthesized : Bool? = nil,
      expression_path_candidate : Bool = false,
      adamas_input : Bool = false,
    ) : NodeRef
      @session.with_nesting(opener.span, "generic type") do
        @session.consume_item
        type_trivia = delimited_type_trivia_policy(is_a_parenthesized)
        children = [base]
        skip_generic_trivia(type_trivia)
        reject_nonplain_string_generic_argument

        if first_argument = @session.current_token
          if first_argument.kind.right_paren?
            @session.unsupported(first_argument.span, "empty generic argument lists are outside the parser slice")
          elsif first_argument.kind.comma?
            @session.reject(first_argument.span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
          elsif first_argument.kind.star?
            @session.unsupported(first_argument.span, "splat generic arguments are outside the parser slice")
          end
        else
          item = @session.current_item
          span = item ? item.span : @session.eof_span
          @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
        end

        closing : ParseToken? = nil
        named_arguments = named_type_argument_ahead?
        if named_arguments && expression_path_candidate
          key = @session.current_token.not_nil!
          @session.unsupported(key.span, "named GenericApplication arguments are outside this parser slice")
        end
        if named_arguments && root_kind.generic_application? && !expression_path_candidate
          key = @session.current_token.not_nil!
          @session.unsupported(key.span, "named GenericApplication arguments are outside this parser slice")
        end
        named_names = [] of String
        loop do
          if argument_start = @session.current_token
            if argument_start.kind.star?
              # Only the measured trailing bare-splat form is rejected here.
              # Keep other splat forms outside this slice until pin behavior is
              # captured rather than extrapolating from one malformed row.
              following = @session.peek_after_ignored(1).as?(ParseToken)
              if children.size > 1 && following && following.kind.right_paren?
                @session.reject(argument_start.span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
              else
                @session.unsupported(argument_start.span, "splat generic arguments are outside the parser slice")
              end
            end
          end
          if named_arguments
            unless named_type_argument_ahead?
              item = @session.current_item
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "cannot mix named and positional generic type arguments")
            end
            argument, argument_name = parse_named_type_argument(type_trivia)
            if named_names.includes?(argument_name)
              @session.reject(@session.span_for(argument), ParseIssueCode::UnexpectedToken, "duplicate named generic type argument")
            end
            named_names << argument_name
          else
            if named_type_argument_ahead?
              key = @session.current_token.not_nil!
              @session.reject(key.span, ParseIssueCode::UnexpectedToken, "cannot mix positional and named generic type arguments")
            end
            if argument_start = @session.current_token
              if argument_start.kind.integer_literal?
                @session.consume_item
                argument = @numeric_literals.parse_integer(argument_start)
              elsif argument_start.kind.float_literal?
                @session.consume_item
                argument = @numeric_literals.parse_float(argument_start)
              else
                argument = parse_scoped("generic type argument", is_a_parenthesized: type_trivia, adamas_input: adamas_input)
              end
            else
              argument = parse_scoped("generic type argument", is_a_parenthesized: type_trivia, adamas_input: adamas_input)
            end
          end
          children << argument
          @session.refuse_line_continuation_after!(0, "named generic arguments") if named_arguments
          skip_generic_trivia(type_trivia)

          delimiter = @session.current_token
          unless delimiter
            item = @session.current_item
            span = item ? item.span : @session.eof_span
            @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after generic type argument")
          end

          if delimiter.kind.comma?
            unless same_line_gap?(@session.span_for(argument).end_byte, delimiter.span.start_byte)
              @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "',' must stay on the line of the generic type argument before it")
            end
            @session.consume_item
            skip_generic_trivia(type_trivia)
            reject_nonplain_string_generic_argument
            next_item = @session.current_token
            unless next_item
              item = @session.current_item
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a generic type argument or ')'")
            end
            if next_item.kind.comma?
              @session.reject(next_item.span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
            end
            if next_item.kind.right_paren?
              closing = next_item
              @session.consume_item
              break
            end
            next
          elsif delimiter.kind.right_paren?
            closing = delimiter
            @session.consume_item
            break
          elsif delimiter.kind.colon?
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "named generic argument key must immediately precede ':'")
          else
            @session.refuse_metaclass_type!(delimiter)
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after generic type argument")
          end
        end

        close = closing.not_nil!
        base_span = @session.span_for(base)
        selected_root_kind = root_kind
        if expression_path_candidate
          if custom_collection_body_follows?(close)
            selected_root_kind = SyntaxNodeKind::GenericType
          else
            base_node = @session.node_for(base)
            unless base_node.kind.path? && !base_node.path_is_absolute
              @session.unsupported(base_node.span, "generic value applications require a relative constant Path base")
            end
          end
        end
        ref = @session.append(
          selected_root_kind,
          @session.source_span(base_span.start_byte, close.span.end_byte),
          children: children
        )
        ref
      end
    end

    private def custom_collection_body_follows?(close : ParseToken) : Bool
      following = @session.peek_after_ignored(0).as?(ParseToken)
      return false unless following && following.kind.left_brace?

      horizontal_gap_fills?(close.span.end_byte, following.span.start_byte)
    end

    private def same_line_gap?(start_byte : Int64, end_byte : Int64) : Bool
      SyntaxSourceLayout.new(@session.revision).skip_same_line_trivia(start_byte, end_byte) == end_byte
    end

    private def skip_generic_trivia(is_a_parenthesized : Bool?) : Nil
      if is_a_parenthesized == false
        @session.skip_horizontal_and_comments
        return
      end

      while item = @session.current_item
        break unless item.is_a?(ParseTrivia)
        @session.consume_item
      end
    end

    # A caller with an explicit IsA layout mode is already inside a type
    # grammar. Each grouped/generic delimiter owns trivia within its bounds,
    # even when the outer IsA call is bare. Nil preserves existing behavior
    # for unrelated annotation and application callers.
    private def delimited_type_trivia_policy(is_a_parenthesized : Bool?) : Bool?
      is_a_parenthesized.nil? ? nil : true
    end

    private def skip_scoped_type_trivia(is_a_parenthesized : Bool?) : Nil
      if is_a_parenthesized == true
        while item = @session.current_item
          break unless item.is_a?(ParseTrivia)
          @session.consume_item
        end
      else
        @session.skip_horizontal_and_comments
      end
    end

    private def reject_nonplain_string_generic_argument : Nil
      if string_open = @session.current_item.as?(ParseStringOpen)
        @session.unsupported(
          string_open.span,
          "non-plain string generic arguments are outside the supported type grammar"
        )
      end
    end

    private def named_type_argument_ahead? : Bool
      key = @session.current_token
      return false unless key &&
                          key.kind.in?(LexTokenKind::Identifier, LexTokenKind::Constant, LexTokenKind::StringLiteral)

      colon_candidate = @session.peek_after_ignored(1)
      colon_start = case colon_candidate
                    when ParseUnsupported
                      colon_candidate.span.start_byte
                    when ParseToken
                      return false unless colon_candidate.kind.colon?
                      colon_candidate.span.start_byte
                    else
                      return false
                    end

      return false if colon_start >= @session.revision.byte_size
      return false unless @session.revision.byte_at(colon_start) == ':'.ord.to_u8
      return false if colon_start + 1 < @session.revision.byte_size &&
                      @session.revision.byte_at(colon_start + 1) == ':'.ord.to_u8

      true
    end

    private def parse_named_type_argument(type_trivia : Bool? = nil) : Tuple(NodeRef, String)
      key = @session.current_token
      unless key && key.kind.in?(LexTokenKind::Identifier, LexTokenKind::Constant, LexTokenKind::StringLiteral)
        item = @session.current_item
        span = item ? item.span : @session.eof_span
        @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a named generic type argument key")
      end

      key = key.not_nil!
      name = key.value
      if name.empty?
        @session.reject(key.span, ParseIssueCode::UnexpectedToken, "named generic type argument key cannot be empty")
      end

      colon_token = @session.with_scan_decision(LexScanDecision::TypeColon) do
        rescanned_key = @session.current_token
        unless rescanned_key && rescanned_key.kind == key.kind && rescanned_key.same_occurrence?(key)
          @session.reject(key.span, ParseIssueCode::UnexpectedToken, "named generic type argument key changed while selecting its colon")
        end
        @session.consume_item

        colon_item = @session.current_token
        unless colon_item && colon_item.kind.colon? &&
               colon_item.span.start_byte < @session.revision.byte_size &&
               @session.revision.byte_at(colon_item.span.start_byte) == ':'.ord.to_u8 &&
               (colon_item.span.start_byte + 1 >= @session.revision.byte_size ||
               @session.revision.byte_at(colon_item.span.start_byte + 1) != ':'.ord.to_u8)
          item = @session.current_item
          span = item ? item.span : key.span
          @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ':' after named generic type argument key")
        end
        @session.consume_item
        colon_item
      end

      unless key.span.end_byte == colon_token.span.start_byte
        @session.reject(colon_token.span, ParseIssueCode::UnexpectedToken, "named generic type argument key must immediately precede ':'")
      end
      skip_generic_trivia(type_trivia)

      value = parse_scoped(
        "named generic type argument value",
        is_a_parenthesized: type_trivia
      )
      value_span = @session.span_for(value)
      wrapper = @session.append(
        SyntaxNodeKind::NamedTypeArgument,
        @session.source_span(key.span.start_byte, value_span.end_byte),
        name: name,
        children: [value],
        name_span: key.span
      )
      {wrapper, name}
    end
  end
end
