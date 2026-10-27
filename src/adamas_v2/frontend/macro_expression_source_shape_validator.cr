module AdamasV2
  # Authenticates the immutable wrapper against the scanner-indexed delimiters
  # and keeps its single expression body inside the exact source corridor.
  private class MacroExpressionSourceShapeValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless (node.kind.macro_expression? || node.kind.macro_output_expression?) &&
             children.size == 1 && node.children.size == 1 && node.children.first == children.first.ref &&
             no_wrapper_metadata?(node)
        raise ArgumentError.new("macro expression wrappers require one child and no unrelated metadata")
      end

      body = children.first
      unless valid_wrapper_source?(node, body) && valid_body_role?(node, body)
        raise ArgumentError.new("macro expression wrapper requires one mode-correct, source-owned body")
      end

      unless valid_body_descendants?(body, node.span.start_byte + 2, node.span.end_byte - 2)
        raise ArgumentError.new("macro expression body contains an unrepresented or out-of-body node")
      end
    end

    # Macro declarations use the same ordinary expression nodes as Crystal
    # expressions. This shape pass checks only the immutable declaration
    # projection; source framing and marker ownership are checked by the
    # existing macro ownership pass after every node shape is known.
    def validate_template!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless no_template_metadata?(node, allow_name: node.kind.in?(SyntaxNodeKind::MacroSignature, SyntaxNodeKind::MacroParameter,
               SyntaxNodeKind::MacroSplatParameter, SyntaxNodeKind::MacroTemplateForVariable, SyntaxNodeKind::MacroVar),
               allow_name_span: node.kind.in?(SyntaxNodeKind::MacroSignature, SyntaxNodeKind::MacroParameter,
                 SyntaxNodeKind::MacroSplatParameter, SyntaxNodeKind::MacroTemplateForVariable, SyntaxNodeKind::MacroVar),
               allow_end_span: node.kind.in?(SyntaxNodeKind::MacroDef, SyntaxNodeKind::MacroTemplateIf,
                 SyntaxNodeKind::MacroTemplateUnless, SyntaxNodeKind::MacroTemplateFor,
                 SyntaxNodeKind::MacroTemplateBegin, SyntaxNodeKind::MacroVar))
        raise ArgumentError.new("macro syntax nodes cannot carry unrelated metadata")
      end

      case node.kind
      when SyntaxNodeKind::MacroDef
        unless children.size == 2 && children[0].kind.macro_signature? && children[1].kind.macro_template_body? &&
               node.children.size == 2 && node.children[0] == children[0].ref && node.children[1] == children[1].ref &&
               node.end_span && node.span.start_byte < node.span.end_byte &&
               children[0].span.start_byte >= node.span.start_byte && children[0].span.end_byte <= children[1].span.start_byte &&
               children[1].span.end_byte == node.end_span.not_nil!.start_byte && node.span.end_byte == node.end_span.not_nil!.end_byte
          raise ArgumentError.new("MacroDef requires an ordered signature, template body, and closing end")
        end
      when SyntaxNodeKind::MacroSignature
        name = node.name
        name_span = node.name_span
        unless name && !name.empty? && name_span && node.children.size == children.size &&
               valid_macro_signature_parameters?(children, name_span.not_nil!) &&
               node.span.start_byte == name_span.not_nil!.start_byte &&
               node.span.end_byte >= name_span.not_nil!.end_byte &&
               children.all? { |child| child.span.end_byte <= node.span.end_byte }
          # The framing pass authenticates the signature endpoint as either
          # the name token or the actual matching parenthesis.
          raise ArgumentError.new("MacroSignature requires a name and ordered ordinary or named-splat parameters")
        end
      when SyntaxNodeKind::MacroParameter
        name = node.name
        name_span = node.name_span
        unless name && !name.empty? && name_span && children.size <= 1 && node.children.size == children.size &&
               node.span.start_byte == name_span.not_nil!.start_byte &&
               (children.empty? ? node.span.end_byte == name_span.not_nil!.end_byte : SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.first.kind) &&
               children.first.span.start_byte >= name_span.not_nil!.end_byte && children.first.span.end_byte == node.span.end_byte)
          raise ArgumentError.new("MacroParameter requires a name and optional source-owned default expression")
        end
      when SyntaxNodeKind::MacroSplatParameter
        name = node.name
        name_span = node.name_span
        unless name && !name.empty? && name_span && children.empty? && node.children.empty? &&
               node.span.end_byte == name_span.not_nil!.end_byte &&
               valid_macro_splat_parameter_source?(node, name_span.not_nil!, name)
          raise ArgumentError.new("MacroSplatParameter requires one source-authenticated named splat without a default")
        end
      when SyntaxNodeKind::MacroTemplateForVariable
        name = node.name
        name_span = node.name_span
        unless name && !name.empty? && name_span && children.empty? && node.children.empty? &&
               node.span.start_byte == name_span.not_nil!.start_byte &&
               node.span.end_byte == name_span.not_nil!.end_byte &&
               @layout.valid_macro_template_for_variable_source?(node)
          raise ArgumentError.new("MacroTemplateForVariable requires one source-authenticated name token")
        end
      when SyntaxNodeKind::MacroVar
        name = node.name
        name_span = node.name_span
        unless name && !name.empty? && name_span && node.children.size == children.size &&
               children.all? { |child| SyntaxNodeExpressionValidator.ordinary_expression_kind?(child.kind) } &&
               @layout.valid_macro_variable_source?(node, children)
          raise ArgumentError.new("MacroVar requires one source-authenticated name and optional ordered index expressions")
        end
      when SyntaxNodeKind::MacroTemplateBody
        template_children = children.all? do |child|
          child.kind.in?(SyntaxNodeKind::MacroTemplateText, SyntaxNodeKind::MacroTemplateOutput,
            SyntaxNodeKind::MacroTemplateExpression, SyntaxNodeKind::MacroTemplateIf,
            SyntaxNodeKind::MacroTemplateUnless, SyntaxNodeKind::MacroTemplateFor,
            SyntaxNodeKind::MacroTemplateBegin, SyntaxNodeKind::MacroVar)
        end
        unless node.children.size == children.size && template_children
          raise ArgumentError.new("MacroTemplateBody contains only ordered template pieces")
        end
        cursor = node.span.start_byte
        children.each do |child|
          unless child.span.start_byte == cursor && child.span.end_byte >= child.span.start_byte && child.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("MacroTemplateBody must preserve every source byte in order")
          end
          cursor = child.span.end_byte
        end
        raise ArgumentError.new("MacroTemplateBody must extend exactly to its closing boundary") unless cursor == node.span.end_byte
      when SyntaxNodeKind::MacroTemplateText
        unless children.empty? && node.children.empty? && node.span.start_byte <= node.span.end_byte &&
               !@layout.contains_macro_variable?(node.span.start_byte, node.span.end_byte)
          raise ArgumentError.new("MacroTemplateText is an exact source leaf")
        end
      when SyntaxNodeKind::MacroTemplateOutput
        unless children.size == 1 && node.children.size == 1 && node.children.first == children.first.ref &&
               (SyntaxNodeExpressionValidator.ordinary_expression_kind?(children.first.kind) ||
               children.first.kind.assign? || children.first.kind.control_transfer?)
          raise ArgumentError.new("MacroTemplateOutput requires one ordinary expression")
        end
      when SyntaxNodeKind::MacroTemplateExpression
        unless children.size == 1 && node.children.size == 1 && node.children.first == children.first.ref &&
               valid_template_expression_body?(children.first)
          raise ArgumentError.new("MacroTemplateExpression requires one ordinary expression body")
        end
      when SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless
        condition = children.first?
        body = children[1]?
        alternate = children[2]?
        unless children.size.in?(2..3) && node.children == children.map(&.ref) && condition && body &&
               SyntaxNodeExpressionValidator.ordinary_expression_kind?(condition.kind) &&
               body.kind.macro_template_body? &&
               (alternate.nil? || alternate.not_nil!.kind.macro_template_else?) &&
               @layout.valid_macro_template_conditional_source?(node, condition, body, alternate)
          label = node.kind.macro_template_unless? ? "MacroTemplateUnless" : "MacroTemplateIf"
          raise ArgumentError.new("#{label} requires a source-authenticated condition, body, optional else, and closing end")
        end
      when SyntaxNodeKind::MacroTemplateFor
        unless children.size >= 3
          raise ArgumentError.new("MacroTemplateFor requires at least one binder, an iterable, a body, and closing end")
        end
        binder_count = children.size - 2
        binders_valid = (0...binder_count).all? { |index| children[index].kind.macro_template_for_variable? }
        iterable = children[binder_count]
        body = children[binder_count + 1]
        unless node.children == children.map(&.ref) && node.end_span && binders_valid &&
               SyntaxNodeExpressionValidator.ordinary_expression_kind?(iterable.kind) && body.kind.macro_template_body? &&
               node.end_span.not_nil!.end_byte == node.span.end_byte && @layout.valid_macro_template_for_source?(node, children)
          raise ArgumentError.new("MacroTemplateFor requires ordered source-authenticated binders, an iterable, body, and closing end")
        end
      when SyntaxNodeKind::MacroTemplateBegin
        body = children.first?
        unless children.size == 1 && node.children.size == 1 && body && body.kind.macro_template_body? &&
               node.children.first == body.ref && node.end_span && node.span.start_byte < node.span.end_byte &&
               body.span.start_byte >= node.span.start_byte && body.span.end_byte <= node.end_span.not_nil!.start_byte &&
               node.end_span.not_nil!.end_byte == node.span.end_byte &&
               @layout.valid_macro_template_begin_source?(node, body)
          raise ArgumentError.new("MacroTemplateBegin requires one source-authenticated body and closing end")
        end
      when SyntaxNodeKind::MacroTemplateElse
        unless children.size == 1 && node.children.size == 1 && node.children.first == children.first.ref &&
               (children.first.kind.macro_template_body? || children.first.kind.macro_template_if?) &&
               children.first.span.end_byte == node.span.end_byte &&
               @layout.valid_macro_template_else_source?(node, children.first)
          raise ArgumentError.new("MacroTemplateElse requires one else body or nested elsif branch")
        end
      else
        raise ArgumentError.new("unknown macro template syntax node kind")
      end
    end

    private def valid_macro_signature_parameters?(children : Array(SyntaxNode), name_span : SourceSpan) : Bool
      previous_end = name_span.end_byte
      splat_seen = false
      children.each do |child|
        return false unless child.kind.in?(SyntaxNodeKind::MacroParameter, SyntaxNodeKind::MacroSplatParameter)
        return false if child.span.start_byte < previous_end
        if child.kind.macro_splat_parameter?
          return false if splat_seen
          splat_seen = true
        end
        previous_end = child.span.end_byte
      end
      true
    end

    private def valid_macro_splat_parameter_source?(node : SyntaxNode, name_span : SourceSpan, name : String) : Bool
      star_end = node.span.start_byte + 1
      node.span.start_byte < name_span.start_byte &&
        @layout.valid_macro_signature_star_token?(node.span.start_byte, star_end, name_span.start_byte, name_span.end_byte) &&
        @layout.skip_horizontal_only(star_end, name_span.start_byte) == name_span.start_byte &&
        @layout.span_matches?(name_span, name)
    end

    private def no_wrapper_metadata?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
        node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.header_span.nil? &&
        node.block_parameters.empty? && node.multi_assignment_layout.nil?
    end

    private def valid_wrapper_source?(node : SyntaxNode, body : SyntaxNode) : Bool
      node.span.validate_for!(@revision)
      body.span.validate_for!(@revision)
      return false unless node.span.start_byte < node.span.end_byte

      open_start = node.span.start_byte
      open_end = open_start + 2
      close_end = node.span.end_byte
      close_start = close_end - 2
      return false unless open_end <= close_start

      open_kind, close_kind = if node.kind.macro_expression?
                                {LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose}
                              else
                                {LexTokenKind::MacroOutputOpen, LexTokenKind::MacroOutputClose}
                              end

      return false unless @layout.valid_macro_marker_token?(open_start, open_end, open_kind) &&
                          @layout.valid_macro_marker_token?(close_start, close_end, close_kind) &&
                          @layout.valid_macro_marker_pair?(open_start, open_end, close_start, close_end, open_kind, close_kind)

      body_start = open_end
      body_end = close_start
      return false if @layout.contains_macro_marker?(body_start, body_end)
      return false unless body.span.start_byte >= body_start && body.span.end_byte <= body_end

      consumed_end = @layout.expression_consumed_end(body, @nodes)
      return false unless consumed_end && body.span.end_byte <= consumed_end && consumed_end <= body_end
      return false unless @layout.skip_complete_syntax_trivia(body_start, body.span.start_byte) == body.span.start_byte

      if node.kind.macro_expression?
        @layout.skip_complete_control_separators(consumed_end, body_end) == body_end
      else
        @layout.skip_complete_syntax_trivia(consumed_end, body_end) == body_end
      end
    end

    private def valid_body_role?(wrapper : SyntaxNode, body : SyntaxNode) : Bool
      if wrapper.kind.macro_output_expression?
        return false if body.kind.nop? || body.kind.expressions?
        return ordinary_expression_body?(body) || body.kind.assign? || body.kind.control_transfer?
      end

      if body.kind.nop?
        return body.span.start_byte == body.span.end_byte &&
          body.span.start_byte == wrapper.span.end_byte - 2
      end

      if body.kind.expressions?
        return false if body.children.size < 2
        return body.children.all? do |child_ref|
          child = node_for(child_ref)
          if child
            ordinary_expression_body?(child) || child.kind.assign? || child.kind.control_transfer?
          else
            false
          end
        end
      end

      ordinary_expression_body?(body) || body.kind.assign? || body.kind.control_transfer?
    end

    private def ordinary_expression_body?(node : SyntaxNode) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(node.kind)
    end

    private def valid_body_descendants?(body : SyntaxNode, body_start : Int64, body_end : Int64) : Bool
      pending = [body.ref.index.to_i32]

      until pending.empty?
        index = pending.pop
        return false unless index >= 0 && index < @nodes.size

        node = @nodes[index]
        return false unless node.ref.index == index.to_i64 &&
                            node.span.start_byte >= body_start && node.span.end_byte <= body_end

        # A real @type atom depends on macro-definition state that this tree
        # does not carry. A receiver field read named @type remains ordinary.
        return false if node.kind.instance_variable? && node.name == "@type"

        if node.kind.call? && node.call_form == CallForm::Implicit && node.children.empty?
          name_span = node.name_span
          return false if name_span && node.span.start_byte == name_span.start_byte &&
                          node.span.end_byte == name_span.end_byte
        end

        node.children.each do |child_ref|
          child = node_for(child_ref)
          return false unless child
          pending << child.ref.index.to_i32
        end
      end

      true
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def no_template_metadata?(node : SyntaxNode, allow_name : Bool = false, allow_name_span : Bool = false, allow_end_span : Bool = false) : Bool
      (allow_name || node.name.nil?) && node.value.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
        node.call_form.nil? && (allow_name_span || node.name_span.nil?) && !node.path_is_absolute &&
        !node.is_struct && !node.is_abstract && node.visibility.nil? && (allow_end_span || node.end_span.nil?) &&
        node.header_span.nil? && node.block_parameters.empty? && node.multi_assignment_layout.nil? &&
        node.external_parameter_name.nil?
    end

    private def valid_template_expression_body?(body : SyntaxNode) : Bool
      return true if body.kind.nop? && body.span.start_byte == body.span.end_byte
      if body.kind.expressions?
        return false if body.children.size < 2
        valid_children = body.children.all? do |ref|
          child = node_for(ref)
          child && (SyntaxNodeExpressionValidator.ordinary_expression_kind?(child.kind) || child.kind.assign? || child.kind.control_transfer?)
        end
        return valid_children
      end
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(body.kind) || body.kind.assign? || body.kind.control_transfer?
    end
  end
end
