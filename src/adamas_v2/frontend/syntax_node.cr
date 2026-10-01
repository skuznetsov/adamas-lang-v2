module AdamasV2
  enum SyntaxNodeKind
    Nop
    Expressions
    ExpressionsParen
    NumberLiteral
    Var
    Call
    Assign
    BoolLiteral
    If
    While
    FunctionDef
    FunctionSignature
    Parameter
    TypeName
    FunctionBody
    StringLiteral
    Require
    Path
    PathSegment
    TypeParameterList
    TypeParameter
    NominalBody
    EnumBody
    EnumMember
    ModuleDef
    ClassDef
    EnumDef
    VisibilityModifier
    InstanceVariable
    TypeDeclaration
    MethodDef
    MethodSignature
    MethodParameter
    InstanceVariableParameter
    MethodBody
    Unless
    Or
    Return
  end

  enum CallForm
    Operator
    Implicit
    ParenthesizedDirect
    ImplicitArguments
    Receiver
    ReceiverParenthesized
  end

  enum DeclarationVisibility
    Private
    Protected
  end

  # Immutable syntax payload. The tree validates the owner and all child slots
  # before exposing a node through resolve.
  class SyntaxNode
    getter ref : NodeRef
    getter kind : SyntaxNodeKind
    getter span : SourceSpan
    getter name : String?
    getter value : String?
    getter call_form : CallForm?
    getter name_span : SourceSpan?
    getter path_is_absolute : Bool
    getter is_struct : Bool
    getter is_abstract : Bool
    getter visibility : DeclarationVisibility?
    getter end_span : SourceSpan?
    getter integer_literal : IntegerLiteralPayload?

    @children : Array(NodeRef)

    def initialize(
      @ref : NodeRef,
      @kind : SyntaxNodeKind,
      @span : SourceSpan,
      @name : String?,
      @value : String?,
      children : Array(NodeRef),
      @call_form : CallForm? = nil,
      @name_span : SourceSpan? = nil,
      @path_is_absolute : Bool = false,
      @is_struct : Bool = false,
      @is_abstract : Bool = false,
      @visibility : DeclarationVisibility? = nil,
      @end_span : SourceSpan? = nil,
      @integer_literal : IntegerLiteralPayload? = nil,
    )
      @children = children.dup
    end

    def children : Array(NodeRef)
      @children.dup
    end
  end

  # A structurally valid, revision-owned arena. Nodes can only be retrieved
  # with a handle whose owner and index match this arena; Parser.parse owns
  # language admission for its returned trees.
  class SyntaxTree
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter root : NodeRef

    @nodes : Array(SyntaxNode)

    def initialize(@revision : SourceRevision, @arena_id : ArenaId, @root : NodeRef, nodes : Array(SyntaxNode))
      @nodes = nodes.dup
      validate!
    end

    def nodes : Array(SyntaxNode)
      @nodes.dup
    end

    def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    private def validate! : Nil
      raise ArgumentError.new("syntax tree arena belongs to another revision") unless @revision.valid_utf8?
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("syntax tree root must be the final arena node") unless @root.index == @nodes.size.to_i64 - 1

      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        node.name_span.try(&.validate_for!(@revision))
        node.end_span.try(&.validate_for!(@revision))
        raise ArgumentError.new("syntax node ref index must match its arena slot") unless node.ref.index == index.to_i64

        node.children.each { |child| child.validate_for!(@arena_id, index.to_i64) }
        postfix_control = postfix_control_node?(node)

        children = [] of SyntaxNode
        node.children.each do |child|
          child_node = @nodes[child.index.to_i32]
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("syntax child span must be contained in its parent")
          end
          if !postfix_control && (previous = children.last?)
            if child_node.span.start_byte < previous.span.end_byte
              raise ArgumentError.new("syntax child spans must be ordered and non-overlapping")
            end
          end
          children << child_node
        end
        validate_shape!(node, children)
      end

      parent_count = Array(Int32).new(@nodes.size, 0)
      @nodes.each do |node|
        node.children.each do |child|
          child_index = child.index.to_i32
          parent_count[child_index] += 1
          raise ArgumentError.new("syntax nodes cannot have multiple parents") if parent_count[child_index] > 1
        end
      end
      raise ArgumentError.new("syntax tree root cannot have a parent") unless parent_count[@root.index.to_i32] == 0
      @nodes.each_with_index do |_, index|
        next if index == @root.index

        raise ArgumentError.new("every non-root syntax node must have one parent") unless parent_count[index] == 1
      end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [@root.index.to_i32]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |child| pending << child.index.to_i32 }
      end
      raise ArgumentError.new("syntax tree contains unreachable nodes") unless reachable.all?
    end

    private def validate_control_shape!(node : SyntaxNode, children : Array(SyntaxNode), keyword : String) : Nil
      unless children.size == 3 && no_control_metadata?(node) && node.kind.if? == (keyword == "if")
        raise ArgumentError.new("#{keyword.capitalize} requires condition, then, and else slots without unrelated metadata")
      end

      condition, then_body, else_body = children
      if end_span = node.end_span
        unless node.span.start_byte <= condition.span.start_byte && condition.span.end_byte <= then_body.span.start_byte &&
               then_body.span.end_byte <= else_body.span.start_byte && else_body.span.end_byte <= end_span.start_byte &&
               node.span.end_byte == end_span.end_byte && span_matches?(end_span, "end") &&
               span_matches_at?(node.span.start_byte, keyword) &&
               valid_block_control_layout?(node.span, condition.span, then_body.span, else_body.span, end_span, keyword)
          raise ArgumentError.new("block #{keyword} requires ordered branches and its exact owned end; got #{node.span.start_byte}..#{node.span.end_byte}, condition #{condition.span.start_byte}..#{condition.span.end_byte}, then #{then_body.span.start_byte}..#{then_body.span.end_byte}, else #{else_body.span.start_byte}..#{else_body.span.end_byte}, end #{end_span.start_byte}..#{end_span.end_byte}")
        end
      else
        unless valid_postfix_control_layout?(node.span, condition.span, then_body.span, else_body.span, keyword) ||
               valid_legacy_block_control_layout?(node.span, condition.span, then_body.span, else_body.span, keyword)
          raise ArgumentError.new("#{keyword} requires a validated postfix or legacy block layout")
        end
      end
    end

    private def postfix_control_node?(node : SyntaxNode) : Bool
      return false unless (node.kind.if? || node.kind.unless?) && node.end_span.nil? && node.children.size == 3

      condition = @nodes[node.children[0].index.to_i32]
      then_body = @nodes[node.children[1].index.to_i32]
      then_body.span.start_byte == node.span.start_byte && condition.span.start_byte > then_body.span.start_byte
    end

    private def valid_legacy_block_control_layout?(
      span : SourceSpan,
      condition : SourceSpan,
      then_body : SourceSpan,
      else_body : SourceSpan,
      keyword : String,
    ) : Bool
      return false unless span.start_byte < condition.start_byte &&
                          condition.end_byte <= then_body.start_byte &&
                          then_body.end_byte <= else_body.start_byte
      return false unless span_matches_at?(span.start_byte, keyword)
      return false unless skip_syntax_trivia(span.start_byte + keyword.bytesize.to_i64, condition.start_byte) == condition.start_byte

      ending_start = span.end_byte - "end".bytesize.to_i64
      return false if ending_start < else_body.end_byte || !span_matches_at?(ending_start, "end")
      return false unless skip_control_separators(condition.end_byte, then_body.start_byte) == then_body.start_byte

      else_start = skip_control_separators(then_body.end_byte, ending_start)
      return false unless else_start && span_matches_at?(else_start, "else")
      return false unless skip_control_separators(else_start + "else".bytesize.to_i64, else_body.start_byte) == else_body.start_byte
      skip_control_separators(else_body.end_byte, ending_start) == ending_start
    end

    private def no_control_metadata?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil?
    end

    private def valid_block_control_layout?(
      span : SourceSpan,
      condition : SourceSpan,
      then_body : SourceSpan,
      else_body : SourceSpan,
      ending : SourceSpan,
      keyword : String,
    ) : Bool
      return false unless span_matches_at?(ending.start_byte, "end")
      return false unless skip_syntax_trivia(span.start_byte + keyword.bytesize.to_i64, condition.start_byte) == condition.start_byte
      return false unless skip_control_separators(condition.end_byte, then_body.start_byte) == then_body.start_byte
      return false unless else_body.start_byte == ending.start_byte && else_body.end_byte == ending.start_byte
      return false unless skip_control_separators(then_body.end_byte, ending.start_byte) == ending.start_byte

      true
    end

    private def valid_postfix_control_layout?(
      span : SourceSpan,
      condition : SourceSpan,
      then_body : SourceSpan,
      else_body : SourceSpan,
      keyword : String,
    ) : Bool
      return false unless else_body.start_byte == condition.end_byte && else_body.end_byte == condition.end_byte
      return false unless then_body.start_byte == span.start_byte && condition.end_byte == span.end_byte

      marker = skip_syntax_trivia(then_body.end_byte, condition.start_byte)
      return false unless marker && marker > then_body.end_byte && span_matches_at?(marker, keyword)
      marker_end = marker + keyword.bytesize.to_i64
      skip_syntax_trivia(marker_end, condition.start_byte) == condition.start_byte
    end

    private def valid_assignment_layout?(span : SourceSpan, target : SourceSpan, value : SourceSpan) : Bool
      return false unless span.start_byte == target.start_byte && span.end_byte == value.end_byte

      equals = skip_syntax_trivia(target.end_byte, value.start_byte)
      return false unless equals && equals < value.start_byte && @revision.byte_at(equals) == '='.ord.to_u8

      skip_syntax_trivia(equals + 1, value.start_byte) == value.start_byte
    end

    private def valid_type_declaration_layout?(target : SourceSpan, type : SourceSpan) : Bool
      colon = skip_syntax_trivia(target.end_byte, type.start_byte)
      return false unless colon && colon < type.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      skip_syntax_trivia(colon + 1, type.start_byte) == type.start_byte
    end

    private def valid_method_definition_layout?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      name_span : SourceSpan,
      end_span : SourceSpan,
    ) : Bool
      return false unless span_matches_at?(node.span.start_byte, "def") && span_matches?(end_span, "end") &&
                          node.span.end_byte == end_span.end_byte && span_matches_at?(node.span.end_byte - 3, "end")

      method_name_start = skip_syntax_trivia(node.span.start_byte + 3, name_span.start_byte)
      return false unless method_name_start == name_span.start_byte && name_span.end_byte <= children.first.span.start_byte
      signature = children.first.span
      body = children.last
      return false unless signature.start_byte >= name_span.end_byte && signature.end_byte <= body.span.start_byte
      return false unless skip_control_separators(signature.end_byte, body.span.start_byte) == body.span.start_byte

      body_end = body.children.empty? ? body.span.end_byte : body.span.end_byte
      return false unless body_end <= end_span.start_byte
      skip_control_separators(body_end, end_span.start_byte) == end_span.start_byte
    end

    private def valid_method_signature_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      has_result = children.last?.try(&.kind.path?) || false
      parameters = has_result ? children[0...-1] : children
      return false unless parameters.all?(&.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter))
      result = has_result ? children.last : nil

      if span.start_byte == span.end_byte
        return parameters.empty? && result.nil?
      end

      if @revision.byte_at(span.start_byte) == '('.ord.to_u8
        closing = method_parameter_list_end(span, parameters)
        return false unless closing
        if result
          colon = skip_syntax_trivia(closing.end_byte, result.span.start_byte)
          return false unless colon && colon < result.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
          return skip_syntax_trivia(colon + 1, result.span.start_byte) == result.span.start_byte && result.span.end_byte == span.end_byte
        end
        return closing.end_byte == span.end_byte
      end

      return false unless parameters.empty? && result
      return false unless @revision.byte_at(span.start_byte) == ':'.ord.to_u8 && result.span.end_byte == span.end_byte
      skip_syntax_trivia(span.start_byte + 1, result.span.start_byte) == result.span.start_byte
    end

    private def method_parameter_list_end(span : SourceSpan, parameters : Array(SyntaxNode)) : SourceSpan?
      cursor = span.start_byte + 1
      parameters.each_with_index do |parameter, index|
        start = skip_syntax_trivia(cursor, parameter.span.start_byte)
        return nil unless start == parameter.span.start_byte
        cursor = parameter.span.end_byte
        if index < parameters.size - 1
          comma = skip_syntax_trivia(cursor, span.end_byte)
          return nil unless comma && comma < span.end_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        end
      end
      close = skip_syntax_trivia(cursor, span.end_byte)
      return nil unless close && close < span.end_byte && @revision.byte_at(close) == ')'.ord.to_u8

      SourceSpan.new(@revision, close, close + 1)
    end

    private def valid_method_parameter_name_span?(kind : SyntaxNodeKind, name : String, span : SourceSpan) : Bool
      if kind.instance_variable_parameter?
        span_matches?(span, "@#{name}")
      else
        span_matches?(span, name)
      end
    end

    private def valid_return_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      keyword_end = span.start_byte + "return".bytesize
      if children.empty?
        return span.end_byte == keyword_end
      end

      value = children.first.span
      return false unless value.start_byte >= keyword_end && value.end_byte == span.end_byte
      skip_syntax_trivia(keyword_end, value.start_byte) == value.start_byte
    end

    private def valid_instance_variable_spelling?(name : String) : Bool
      return false unless name.starts_with?('@') && name.bytesize > 1
      valid_identifier_spelling?(name.byte_slice(1, name.bytesize - 1), allow_suffix: false)
    end

    private def valid_identifier_spelling?(name : String, allow_suffix : Bool = true) : Bool
      chars = name.chars
      return false if chars.empty?
      suffix = allow_suffix && chars.last.in?('?', '!')
      content = suffix ? chars[0...-1] : chars
      return false if content.empty?
      first = content.first
      return false unless first.lowercase? || first == '_' || first.ord > 0x9f
      content[1..].all? { |char| valid_identifier_part?(char.ord) }
    end

    private def validate_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      if !node.kind.number_literal? && node.integer_literal
        raise ArgumentError.new("only NumberLiteral nodes may carry integer spelling metadata")
      end
      no_payload = node.name.nil? && node.value.nil? && node.integer_literal.nil?
      no_declaration_metadata = !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?
      no_call_metadata = node.call_form.nil? && node.name_span.nil? && no_declaration_metadata
      case node.kind
      when .nop?
        unless children.empty? && no_payload && no_call_metadata && node.span.start_byte == node.span.end_byte
          raise ArgumentError.new("Nop nodes must be payload-free and have a zero-width anchor span")
        end
      when .expressions?
        unless children.size >= 2 && no_payload && no_call_metadata &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("Expressions nodes require multiple children and no payload")
        end
      when .expressions_paren?
        unless children.size == 1 && no_payload && no_call_metadata &&
               node.span.start_byte < children.first.span.start_byte &&
               node.span.end_byte > children.first.span.end_byte &&
               @revision.byte_at(node.span.start_byte) == '('.ord.to_u8 &&
               @revision.byte_at(node.span.end_byte - 1) == ')'.ord.to_u8
          raise ArgumentError.new("parenthesized Expressions nodes require one child and no payload")
        end
      when .number_literal?
        payload = node.integer_literal
        spelling = payload.try(&.raw_spelling)
        valid_literal = if payload && spelling
                          case payload.kind
                          when IntegerLiteralKind::Decimal
                            valid_int64_literal?(node.value) && span_matches?(node.span, spelling) &&
                              spelling == node.value && node.value.try(&.to_i64?) == payload.value
                          when IntegerLiteralKind::HexUInt8
                            node.value == payload.value.to_s && payload.value.in?(0_i64..255_i64) &&
                              hex_uint8_value(spelling) == payload.value && span_matches?(node.span, spelling)
                          else
                            false
                          end
                        else
                          false
                        end
        unless children.empty? && node.name.nil? && no_call_metadata && valid_literal
          raise ArgumentError.new("NumberLiteral nodes require one typed source-matching integer payload and no children/name")
        end
      when .bool_literal?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && value.in?("true", "false") && span_matches?(node.span, value)
          raise ArgumentError.new("BoolLiteral nodes require a source-matching true/false value and no children/name")
        end
      when .var?
        name = node.name
        unless children.empty? && node.value.nil? && no_call_metadata && name && !name.empty?
          raise ArgumentError.new("Var nodes require a nonempty name and no children/value")
        end
      when .call?
        validate_call_shape!(node, children)
      when .assign?
        unless children.size == 2 && no_payload && no_call_metadata &&
               children.first.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable) &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_assignment_layout?(node.span, children.first.span, children.last.span)
          raise ArgumentError.new("Assign nodes require a source-owned variable target, value, and no payload")
        end
      when .if?
        validate_control_shape!(node, children, "if")
      when .while?
        unless children.size == 2 && no_payload && no_call_metadata && span_matches_at?(node.span.start_byte, "while") &&
               span_matches_at?(node.span.end_byte - 3, "end") &&
               children.first.span.start_byte >= node.span.start_byte + 5 &&
               children.last.span.end_byte <= node.span.end_byte - 3
          raise ArgumentError.new("While nodes require condition/body children and complete keyword span")
        end
      when .function_def?
        name = node.name
        name_span = node.name_span
        unless children.size == 2 && node.value.nil? && node.call_form.nil? && no_declaration_metadata && name && !name.empty? && name_span &&
               span_matches?(name_span, name) && span_matches_at?(node.span.start_byte, "def") &&
               span_matches_at?(node.span.end_byte - 3, "end") &&
               children[0].kind.function_signature? && children[1].kind.function_body? &&
               name_span.start_byte >= node.span.start_byte + 3 && name_span.end_byte <= children[0].span.start_byte &&
               children[0].span.end_byte <= children[1].span.start_byte &&
               children[1].span.end_byte <= node.span.end_byte - 3
          raise ArgumentError.new("FunctionDef requires its exact name, signature, body, and complete def/end span")
        end
      when .function_signature?
        unless children.size >= 1 && no_payload && no_call_metadata && children.last.kind.type_name? &&
               children[0...-1].all?(&.kind.parameter?) &&
               @revision.byte_at(node.span.start_byte) == '('.ord.to_u8 &&
               node.span.end_byte == children.last.span.end_byte && valid_function_signature_layout?(node.span, children)
          raise ArgumentError.new("FunctionSignature requires ordered parameters followed by one result TypeName")
        end
        names = children[0...-1].map(&.name.not_nil!)
        raise ArgumentError.new("function parameter names must be unique") unless names.uniq.size == names.size
      when .parameter?
        name = node.name
        name_span = node.name_span
        unless children.size == 1 && children.first.kind.type_name? && node.value.nil? && node.call_form.nil? && no_declaration_metadata &&
               name && !name.empty? && name_span && span_matches?(name_span, name) &&
               node.span.start_byte == name_span.start_byte && name_span.end_byte <= children.first.span.start_byte &&
               node.span.end_byte == children.first.span.end_byte && valid_parameter_layout?(name_span, children.first.span)
          raise ArgumentError.new("Parameter requires its exact name, type, and source span")
        end
      when .type_name?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && !value.empty? && span_matches?(node.span, value)
          raise ArgumentError.new("TypeName requires one source-matching spelling and no children/name")
        end
      when .string_literal?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && valid_plain_string_span?(node.span, value)
          raise ArgumentError.new("StringLiteral requires a source-matching plain quoted value and no children/name")
        end
      when .require?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && valid_require_span?(node.span, value)
          raise ArgumentError.new("Require requires one source-matching plain path and no children/name")
        end
      when .function_body?
        unless children.size <= 1 && no_payload && no_call_metadata && children.none?(&.kind.nop?)
          raise ArgumentError.new("FunctionBody has zero children or one body expression/wrapper")
        end
      when .path?
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
               children.size >= 1 && children.all?(&.kind.path_segment?) && valid_path_layout?(node, children)
          raise ArgumentError.new("Path requires ordered source-owned segments and valid absolute-path metadata")
        end
      when .path_segment?, .type_parameter?, .enum_member?
        name = node.name
        valid_spelling = name ? valid_path_segment_spelling?(name) : false
        unless children.empty? && node.value.nil? && no_call_metadata && name && !name.empty? && valid_spelling && span_matches?(node.span, name)
          raise ArgumentError.new("declaration name leaves require one exact source spelling and no children")
        end
      when .type_parameter_list?
        names = children.map(&.name)
        unless no_payload && no_call_metadata && children.size >= 1 && children.all?(&.kind.type_parameter?) &&
               names.all? { |name| !name.nil? } && names.uniq.size == names.size && valid_delimited_name_list?(node.span, children, '(', ')')
          raise ArgumentError.new("TypeParameterList requires ordered type-parameter leaves in parentheses")
        end
      when .nominal_body?
        unless no_payload && no_call_metadata && children.all?(&.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef, SyntaxNodeKind::VisibilityModifier, SyntaxNodeKind::MethodDef, SyntaxNodeKind::TypeDeclaration, SyntaxNodeKind::Call)) && valid_body_span?(node.span, children, nil)
          raise ArgumentError.new("NominalBody requires ordered nominal declaration children")
        end
      when .enum_body?
        unless no_payload && no_call_metadata && children.all?(&.kind.enum_member?) && valid_body_span?(node.span, children, nil)
          raise ArgumentError.new("EnumBody requires ordered bare enum-member children")
        end
      when .module_def?
        end_span = node.end_span
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && end_span &&
               (children.size == 2 || children.size == 3) && children.first.kind.path? && children.last.kind.nominal_body? &&
               (children.size == 2 || children[1].kind.type_parameter_list?) && span_matches_at?(node.span.start_byte, "module") && valid_nominal_owner_span?(node, children, end_span, "module")
          raise ArgumentError.new("ModuleDef requires a name Path, optional type parameters, a body, and its owned end")
        end
      when .class_def?
        end_span = node.end_span
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && node.visibility.nil? && end_span &&
               valid_class_child_roles?(children) && valid_class_owner_span?(node, children, end_span)
          raise ArgumentError.new("ClassDef requires a name Path, optional type parameters/superclass, a body, and its owned end")
        end
      when .enum_def?
        end_span = node.end_span
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && end_span &&
               (children.size == 2 || children.size == 3) && children.first.kind.path? && children.last.kind.enum_body? &&
               (children.size == 2 || children[1].kind.path?) && span_matches_at?(node.span.start_byte, "enum") && valid_nominal_owner_span?(node, children, end_span, "enum")
          raise ArgumentError.new("EnumDef requires a name Path, optional base Path, a body, and its owned end")
        end
      when .visibility_modifier?
        visibility = node.visibility
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.end_span.nil? && visibility && children.size == 1 &&
               children.first.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef, SyntaxNodeKind::MethodDef) &&
               node.span.end_byte == children.first.span.end_byte && children.first.span.start_byte > node.span.start_byte &&
               span_matches_at?(node.span.start_byte, visibility.private? ? "private" : "protected") &&
               skip_syntax_trivia(node.span.start_byte + (visibility.private? ? "private" : "protected").bytesize, children.first.span.start_byte) == children.first.span.start_byte
          raise ArgumentError.new("VisibilityModifier requires one supported declaration and exact private/protected metadata")
        end
      when .instance_variable?
        name = node.name
        unless children.empty? && node.value.nil? && no_call_metadata && name && valid_instance_variable_spelling?(name) && span_matches?(node.span, name)
          raise ArgumentError.new("InstanceVariable requires one exact source-owned @name spelling and no children")
        end
      when .type_declaration?
        unless children.size == 2 && no_payload && no_call_metadata &&
               children.first.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable) && children.last.kind.path? &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_type_declaration_layout?(children.first.span, children.last.span)
          raise ArgumentError.new("TypeDeclaration requires a variable target, type Path, and exact colon layout")
        end
      when .method_def?
        name = node.name
        name_span = node.name_span
        end_span = node.end_span
        unless children.size == 2 && node.value.nil? && node.call_form.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               name && valid_identifier_spelling?(name) && name_span && end_span && span_matches?(name_span, name) &&
               children[0].kind.method_signature? && children[1].kind.method_body? &&
               valid_method_definition_layout?(node, children, name_span, end_span)
          raise ArgumentError.new("MethodDef requires its exact name, signature, body, and owned end")
        end
      when .method_signature?
        unless no_payload && no_call_metadata && valid_method_signature_layout?(node.span, children)
          raise ArgumentError.new("MethodSignature requires source-ordered typed parameters and an optional result Path")
        end
      when .method_parameter?, .instance_variable_parameter?
        name = node.name
        name_span = node.name_span
        unless children.size == 1 && children.first.kind.path? && node.value.nil? && node.call_form.nil? &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
               name && valid_identifier_spelling?(name) && name_span &&
               valid_method_parameter_name_span?(node.kind, name, name_span) &&
               node.span.start_byte == name_span.start_byte && node.span.end_byte == children.first.span.end_byte &&
               valid_type_declaration_layout?(name_span, children.first.span)
          raise ArgumentError.new("method parameters require an exact name, type Path, and source layout")
        end
      when .method_body?
        unless no_payload && no_call_metadata && children.size <= 1 &&
               (children.empty? ? node.span.start_byte == node.span.end_byte : node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.first.span.end_byte)
          raise ArgumentError.new("MethodBody must own zero or one exact body expression")
        end
      when .unless?
        validate_control_shape!(node, children, "unless")
      when .or?
        unless children.size == 2 && no_payload && no_call_metadata &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
               valid_binary_call_layout?("||", children.first.span, children.last.span)
          raise ArgumentError.new("Or requires two source-ordered operands and an exact || operator")
        end
      when .return?
        unless (children.empty? || children.size == 1) && no_payload && no_call_metadata &&
               span_matches_at?(node.span.start_byte, "return") && valid_return_layout?(node.span, children)
          raise ArgumentError.new("Return requires an optional value and exact return keyword span")
        end
      else
        raise ArgumentError.new("unknown syntax node kind")
      end
    end

    private def valid_class_child_roles?(children : Array(SyntaxNode)) : Bool
      return false unless children.size >= 2 && children.size <= 4 && children.first.kind.path? && children.last.kind.nominal_body?

      middle = children[1...-1]
      case middle.size
      when 0
        true
      when 1
        middle.first.kind.type_parameter_list? || middle.first.kind.path?
      when 2
        middle[0].kind.type_parameter_list? && middle[1].kind.path?
      else
        false
      end
    end

    private def valid_class_owner_span?(node : SyntaxNode, children : Array(SyntaxNode), end_span : SourceSpan) : Bool
      return false if node.is_struct && node.is_abstract

      keyword_start = node.span.start_byte
      if node.is_abstract
        return false unless span_matches_at?(keyword_start, "abstract")
        keyword_start += "abstract".bytesize
        next_keyword = skip_horizontal_only(keyword_start, node.span.end_byte)
        return false unless next_keyword && span_matches_at?(next_keyword, "class")
        keyword_start = next_keyword
      end
      keyword = node.is_struct ? "struct" : "class"
      return false unless span_matches_at?(keyword_start, keyword)
      valid_nominal_owner_span?(node, children, end_span, keyword)
    end

    private def valid_nominal_owner_span?(node : SyntaxNode, children : Array(SyntaxNode), end_span : SourceSpan, keyword : String) : Bool
      return false unless end_span.start_byte >= node.span.start_byte && span_matches?(end_span, "end") &&
                          node.span.end_byte == end_span.end_byte && span_matches_at?(node.span.end_byte - "end".bytesize, "end") &&
                          node.span.start_byte <= children.first.span.start_byte &&
                          children.last.span.end_byte <= end_span.start_byte
      return false unless node.span.start_byte + keyword.bytesize.to_i64 <= children.first.span.start_byte

      body = children.last
      return false unless valid_body_span?(body.span, body.children.map { |ref| @nodes[ref.index.to_i32] }, end_span.start_byte)
      return false unless body.span.start_byte >= children[0...-1].last.span.end_byte

      if body.children.empty?
        return false unless body.span.start_byte == end_span.start_byte
      else
        body_children = body.children.map { |ref| @nodes[ref.index.to_i32] }
        return false unless body.span.end_byte <= end_span.start_byte && body.span.start_byte == body_children.first.span.start_byte && body.span.end_byte == body_children.last.span.end_byte
      end
      true
    end

    private def valid_body_span?(span : SourceSpan, children : Array(SyntaxNode), owner_end : Int64?) : Bool
      if children.empty?
        span.start_byte == span.end_byte && (!owner_end || span.start_byte <= owner_end.not_nil!)
      else
        span.start_byte == children.first.span.start_byte && span.end_byte == children.last.span.end_byte &&
          (!owner_end || span.end_byte <= owner_end.not_nil!)
      end
    end

    private def valid_path_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      cursor = node.span.start_byte
      if node.path_is_absolute
        return false unless span_matches_at?(cursor, "::")
        cursor += 2
        first_start = skip_horizontal_only(cursor, children.first.span.start_byte)
        return false unless first_start == children.first.span.start_byte
      else
        return false unless cursor == children.first.span.start_byte
      end

      children.each_with_index do |segment, index|
        name = segment.name
        return false unless name && valid_path_segment_spelling?(name) && segment.span.start_byte == (index == 0 && node.path_is_absolute ? children.first.span.start_byte : cursor)
        cursor = segment.span.end_byte
        if index < children.size - 1
          return false unless span_matches_at?(cursor, "::")
          cursor += 2
          next_start = skip_horizontal_only(cursor, children[index + 1].span.start_byte)
          return false unless next_start == children[index + 1].span.start_byte
          cursor = next_start
        end
      end
      cursor == node.span.end_byte
    end

    private def valid_path_segment_spelling?(spelling : String) : Bool
      chars = spelling.chars
      return false if chars.empty?
      first = chars.first
      return false unless first.uppercase? || first.titlecase?
      chars[1..].all? { |char| valid_identifier_part?(char.ord) }
    end

    private def valid_delimited_name_list?(span : SourceSpan, children : Array(SyntaxNode), opening : Char, closing : Char) : Bool
      return false unless span.end_byte - span.start_byte >= 2 && @revision.byte_at(span.start_byte) == opening.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == closing.ord.to_u8

      cursor = span.start_byte + 1
      children.each_with_index do |child, index|
        start = skip_horizontal_only(cursor, child.span.start_byte)
        name = child.name
        return false unless start == child.span.start_byte && name && valid_path_segment_spelling?(name)
        cursor = child.span.end_byte
        if index < children.size - 1
          comma = skip_horizontal_only(cursor, span.end_byte - 1)
          return false unless comma && comma < span.end_byte - 1 && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        else
          comma = skip_horizontal_only(cursor, span.end_byte - 1)
          if comma && comma < span.end_byte - 1 && @revision.byte_at(comma) == ','.ord.to_u8
            cursor = comma + 1
          end
        end
      end
      close = skip_horizontal_only(cursor, span.end_byte - 1)
      close == span.end_byte - 1
    end

    private def valid_identifier_start?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) || codepoint == 0x5f || codepoint > 0x9f
    end

    private def valid_identifier_part?(codepoint : Int32) : Bool
      valid_identifier_start?(codepoint) || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    private def skip_horizontal_only(start : Int64, finish : Int64) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    private def validate_call_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      form = node.call_form
      name_span = node.name_span
      unless name && !name.empty? && node.value.nil? && form
        raise ArgumentError.new("Call nodes require a name, form, and exact name span")
      end
      raise ArgumentError.new("Call nodes cannot carry declaration metadata") unless !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?

      operator = name.in?("+", "-", "*", "&", "<", "<=", ">", ">=", "==", "!=")
      unary = name.in?("+", "-") && children.size == 1
      valid_binary = operator && children.size == 2 && form.operator? && valid_operator_span?(name, name_span, children.first.span, children.last.span) &&
                     node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
                     valid_binary_call_layout?(name, children.first.span, children.last.span)
      valid_unary = unary && form.operator? && name_span.nil? && node.span.start_byte < children.first.span.start_byte &&
                    node.span.end_byte == children.first.span.end_byte && span_matches_at?(node.span.start_byte, name) &&
                    skip_syntax_trivia(node.span.start_byte + name.bytesize, children.first.span.start_byte) == children.first.span.start_byte
      valid_named = if name_span
                      name_span.validate_for!(@revision)
                      span_matches?(name_span, name)
                    else
                      false
                    end
      valid_implicit = !operator && valid_named && form.implicit? && children.empty? &&
                       node.span.start_byte == name_span.not_nil!.start_byte && node.span.end_byte == name_span.not_nil!.end_byte
      valid_direct = !operator && valid_named && form.parenthesized_direct? && valid_direct_call_span?(node.span, name_span.not_nil!, children)
      valid_implicit_arguments = !operator && valid_named && form.implicit_arguments? && children.size == 1 &&
                                 node.span.start_byte == name_span.not_nil!.start_byte &&
                                 valid_implicit_arguments_layout?(node.span, name_span.not_nil!, children.first.span)
      valid_receiver = !operator && valid_named && form.receiver? && children.size == 1 &&
                       node.span.start_byte == children.first.span.start_byte && node.span.end_byte == name_span.not_nil!.end_byte &&
                       valid_receiver_name_layout?(children.first.span, name_span.not_nil!)
      valid_receiver_parenthesized = !operator && valid_named && form.receiver_parenthesized? && children.size >= 1 &&
                                     node.span.start_byte == children.first.span.start_byte &&
                                     valid_receiver_name_layout?(children.first.span, name_span.not_nil!) &&
                                     valid_direct_call_tail?(node.span, name_span.not_nil!, children[1..])
      unless valid_binary || valid_unary || valid_implicit || valid_direct || valid_implicit_arguments || valid_receiver || valid_receiver_parenthesized
        raise ArgumentError.new("Call form or arity does not match the bounded grammar")
      end
    end

    private def valid_operator_span?(operator : String, name_span : SourceSpan?, left_span : SourceSpan, right_span : SourceSpan) : Bool
      return true unless name_span
      operator_start = skip_syntax_trivia(left_span.end_byte, right_span.start_byte)
      operator_start == name_span.start_byte && span_matches?(name_span, operator) && name_span.end_byte <= right_span.start_byte
    end

    private def valid_implicit_arguments_layout?(span : SourceSpan, name_span : SourceSpan, argument_span : SourceSpan) : Bool
      return false unless span.start_byte == name_span.start_byte && span.end_byte == argument_span.end_byte &&
                          argument_span.start_byte > name_span.end_byte

      valid_horizontal_gap?(name_span.end_byte, argument_span.start_byte)
    end

    private def valid_horizontal_gap?(start : Int64, finish : Int64) : Bool
      return false if start >= finish
      cursor = start
      while cursor < finish
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def valid_receiver_name_layout?(receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return false unless receiver_span.end_byte < name_span.start_byte

      dot = skip_syntax_trivia(receiver_span.end_byte, name_span.start_byte)
      return false unless dot && @revision.byte_at(dot) == '.'.ord.to_u8
      skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
    end

    private def valid_direct_call_tail?(span : SourceSpan, name_span : SourceSpan, arguments : Array(SyntaxNode)) : Bool
      call_span = SourceSpan.new(@revision, name_span.start_byte, span.end_byte)
      valid_direct_call_span?(call_span, name_span, arguments)
    end

    private def valid_direct_call_span?(span : SourceSpan, name_span : SourceSpan, children : Array(SyntaxNode)) : Bool
      return false unless span.start_byte == name_span.start_byte && name_span.end_byte <= span.end_byte - 2
      return false unless @revision.byte_at(span.end_byte - 1) == ')'.ord.to_u8

      cursor = name_span.end_byte
      opening = nil.as(Int64?)
      while cursor < span.end_byte - 1
        next_nontrivia = skip_syntax_trivia(cursor, span.end_byte - 1)
        return false unless next_nontrivia
        cursor = next_nontrivia
        if cursor < span.end_byte - 1 && @revision.byte_at(cursor) == '('.ord.to_u8
          opening = cursor
          break
        else
          return false
        end
      end
      open_byte = opening
      return false unless open_byte
      close_byte = span.end_byte - 1
      cursor = open_byte + 1
      if children.empty?
        return skip_syntax_trivia(cursor, close_byte) == close_byte
      end

      children.each_with_index do |child, index|
        next_cursor = skip_syntax_trivia(cursor, child.span.start_byte)
        return false unless next_cursor == child.span.start_byte && child.span.start_byte < child.span.end_byte && child.span.end_byte <= close_byte
        cursor = child.span.end_byte
        if index < children.size - 1
          comma = skip_syntax_trivia(cursor, close_byte)
          return false unless comma && comma < close_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        end
      end
      tail = skip_syntax_trivia(cursor, close_byte)
      return true if tail == close_byte
      return false unless tail && tail < close_byte && @revision.byte_at(tail) == ','.ord.to_u8

      skip_syntax_trivia(tail + 1, close_byte) == close_byte
    end

    private def valid_function_signature_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      cursor = span.start_byte + 1
      parameters = children[0...-1]

      parameters.each_with_index do |parameter, index|
        start = skip_syntax_trivia(cursor, parameter.span.start_byte)
        return false unless start == parameter.span.start_byte
        cursor = parameter.span.end_byte
        if index < parameters.size - 1
          comma = skip_syntax_trivia(cursor, span.end_byte)
          return false unless comma && comma < span.end_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        end
      end

      punctuation = skip_syntax_trivia(cursor, children.last.span.start_byte)
      return false unless punctuation
      if punctuation < children.last.span.start_byte && @revision.byte_at(punctuation) == ','.ord.to_u8
        return false if parameters.empty?
        punctuation += 1
        punctuation = skip_syntax_trivia(punctuation, children.last.span.start_byte)
        return false unless punctuation
      end
      return false unless punctuation < children.last.span.start_byte && @revision.byte_at(punctuation) == ')'.ord.to_u8
      colon = skip_syntax_trivia(punctuation + 1, children.last.span.start_byte)
      return false unless colon && colon < children.last.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
      type_start = skip_syntax_trivia(colon + 1, children.last.span.start_byte)
      type_start == children.last.span.start_byte
    end

    private def valid_parameter_layout?(name_span : SourceSpan, type_span : SourceSpan) : Bool
      colon = skip_syntax_trivia(name_span.end_byte, type_span.start_byte)
      return false unless colon && colon < type_span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      skip_syntax_trivia(colon + 1, type_span.start_byte) == type_span.start_byte
    end

    private def valid_binary_call_layout?(operator : String, left_span : SourceSpan, right_span : SourceSpan) : Bool
      operator_start = skip_syntax_trivia(left_span.end_byte, right_span.start_byte)
      return false unless operator_start && operator_start + operator.bytesize.to_i64 <= right_span.start_byte
      return false unless span_matches_at?(operator_start, operator)

      skip_syntax_trivia(operator_start + operator.bytesize.to_i64, right_span.start_byte) == right_span.start_byte
    end

    # Returns the first non-trivia offset in [start, finish), or nil if any byte
    # in that interval is not horizontal/line whitespace or a line comment.
    private def skip_syntax_trivia(start : Int64, finish : Int64) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8
          cursor += 1
        when 0x0d_u8
          return nil if cursor + 1 >= finish || @revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < finish && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
        else
          return cursor
        end
      end
      cursor
    end

    # Control and method statement boundaries admit semicolons as separators;
    # expression, type, and call layouts continue to use syntax trivia only.
    private def skip_control_separators(start : Int64, finish : Int64) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8, ';'.ord.to_u8
          cursor += 1
        when 0x0d_u8
          return nil if cursor + 1 >= finish || @revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < finish && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
        else
          return cursor
        end
      end
      cursor
    end

    private def span_matches?(span : SourceSpan, spelling : String) : Bool
      span.end_byte - span.start_byte == spelling.bytesize && span_matches_at?(span.start_byte, spelling)
    end

    private def valid_plain_string_span?(span : SourceSpan, value : String) : Bool
      return false if span.end_byte - span.start_byte != value.bytesize.to_i64 + 2
      return false unless @revision.byte_at(span.start_byte) == '"'.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == '"'.ord.to_u8

      cursor = span.start_byte + 1
      value.to_slice.each do |byte|
        return false if cursor >= span.end_byte - 1 || @revision.byte_at(cursor) != byte
        return false if byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x22_u8, 0x5c_u8)
        return false if byte == 0x23_u8 && cursor + 1 < span.end_byte - 1 && @revision.byte_at(cursor + 1) == 0x7b_u8

        cursor += 1
      end
      cursor == span.end_byte - 1
    end

    private def valid_require_span?(span : SourceSpan, value : String) : Bool
      return false unless span_matches_at?(span.start_byte, "require")

      cursor = span.start_byte + "require".bytesize
      while cursor < span.end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      string_span = SourceSpan.new(@revision, cursor, span.end_byte)
      valid_plain_string_span?(string_span, value)
    end

    private def span_matches_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end

    private def valid_int64_literal?(value : String?) : Bool
      return false unless value
      return false if value.empty?
      start = value.byte_at(0).in?(0x2b_u8, 0x2d_u8) ? 1 : 0
      return false if start == value.bytesize
      return false if value.byte_at(start) == 0x30_u8 && value.bytesize - start > 1
      return false unless value.byte_slice(start, value.bytesize - start).each_byte.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }

      !value.to_i64?.nil?
    end

    private def hex_uint8_value(spelling : String) : Int64?
      return nil unless spelling.starts_with?("0x") || spelling.starts_with?("0X")
      return nil unless spelling.ends_with?("_u8")

      digits = spelling.byte_slice(2, spelling.bytesize - 5)
      return nil if digits.empty?
      return nil unless digits.each_byte.all? do |byte|
                          (byte >= 0x30_u8 && byte <= 0x39_u8) ||
                          (byte >= 0x41_u8 && byte <= 0x46_u8) ||
                          (byte >= 0x61_u8 && byte <= 0x66_u8)
                        end

      normalized = digits.lstrip('0')
      normalized = "0" if normalized.empty?
      normalized.to_i64?(16)
    end
  end
end
