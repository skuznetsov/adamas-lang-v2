require "set"

module AdamasV2
  # Authenticates the new method-formal nodes against their exact source
  # delimiters. Cross-node owner routes are checked separately below.
  private class MethodBlockParameterShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout
    @authorized_ffi_type_refs : Set(NodeRef)

    def initialize(@revision : SourceRevision, @authorized_ffi_type_refs : Set(NodeRef) = Set(NodeRef).new)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      unless input.revision.id == @revision.id
        raise ArgumentError.new("method block parameter shape input belongs to another source revision")
      end
      node.span.validate_for!(@revision)

      case node.kind
      when .method_block_parameter?
        validate_formal!(node, input.children)
      when .proc_type?
        validate_proc_type!(node, input.children)
      when .proc_type_inputs?
        validate_inputs!(node, input.children)
      when .wildcard_type?
        validate_wildcard!(node, input.children)
      else
        raise ArgumentError.new("method block parameter validator received another node kind")
      end
    end

    private def validate_formal!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      name_span = node.name_span
      marker = node.header_span
      restriction = children.first?
      exact_marker = false
      if marker
        marker.validate_for!(@revision)
        exact_marker = marker.end_byte == marker.start_byte + 1 && @layout.span_matches?(marker, "&") &&
                       marker.start_byte == node.span.start_byte
      end
      bare_formal_valid = exact_marker && children.empty? && name.nil? && name_span.nil? && marker &&
                          marker.start_byte == node.span.start_byte && marker.end_byte == node.span.end_byte
      typed_formal_valid = false
      if exact_marker && marker && restriction && children.size == 1 &&
         (restriction.kind.proc_type? || restriction.kind.common_type_root?)
        name_shape_valid = false
        colon_gap_start = marker.end_byte
        if name && name_span
          name_shape_valid = @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
                             @layout.span_matches?(name_span, name) && name_span.start_byte == marker.end_byte
          colon_gap_start = name_span.end_byte
        elsif name.nil? && name_span.nil?
          name_shape_valid = true
        end
        typed_formal_valid = name_shape_valid &&
                             valid_colon_gap?(colon_gap_start, restriction.span.start_byte, require_gap: name.nil?) &&
                             node.span.end_byte == restriction.span.end_byte
      end
      unless clean_metadata?(node, keep_name: true, keep_name_span: true, keep_header: true) &&
             (bare_formal_valid || typed_formal_valid)
        message = if children.empty?
                    "Bare MethodBlockParameter requires an exact '&' source shape"
                  else
                    "MethodBlockParameter requires an exact named or anonymous typed Proc source shape"
                  end
        raise ArgumentError.new(message)
      end
    end

    private def validate_proc_type!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      inputs = children.first?
      output = children[1]?
      arrow = node.header_span
      valid_inputs_layout = false
      if inputs && arrow
        valid_inputs_layout = valid_bare_proc_inputs_layout?(node, inputs, arrow) ||
                              valid_parenthesized_proc_inputs_layout?(node, inputs, arrow)
      end
      valid_output = true
      if output
        valid_output = output.kind.common_type_root? || output.kind.wildcard_type? || ffi_type_ref?(output)
      end
      unless clean_metadata?(node, keep_header: true) && children.size.in?(1, 2) && inputs && inputs.kind.proc_type_inputs? &&
             valid_output && arrow && @layout.span_matches?(arrow, "->") &&
             arrow.end_byte == arrow.start_byte + 2 && valid_inputs_layout &&
             (output ? horizontal_only?(arrow.end_byte, output.span.start_byte) && node.span.end_byte == output.span.end_byte : node.span.end_byte == arrow.end_byte)
        raise ArgumentError.new("ProcType requires ordered common-type inputs, an exact arrow, and an optional common-type or WildcardType output")
      end
    end

    private def valid_bare_proc_inputs_layout?(node : SyntaxNode, inputs : SyntaxNode, arrow : SourceSpan) : Bool
      node.span.start_byte == inputs.span.start_byte && inputs.span.end_byte <= arrow.start_byte &&
        horizontal_only?(inputs.span.end_byte, arrow.start_byte) &&
        (!inputs.children.empty? || inputs.span.start_byte == arrow.start_byte && inputs.span.end_byte == arrow.start_byte)
    end

    private def valid_parenthesized_proc_inputs_layout?(node : SyntaxNode, inputs : SyntaxNode, arrow : SourceSpan) : Bool
      return false unless node.span.start_byte < inputs.span.start_byte && node.span.start_byte < arrow.start_byte &&
                          @revision.byte_at(node.span.start_byte) == '('.ord.to_u8 &&
                          @layout.skip_complete_syntax_trivia(node.span.start_byte + 1, inputs.span.start_byte) == inputs.span.start_byte

      closing_start = @layout.skip_complete_syntax_trivia(inputs.span.end_byte, arrow.start_byte)
      return false unless closing_start && closing_start < arrow.start_byte &&
                          @revision.byte_at(closing_start) == ')'.ord.to_u8 &&
                          horizontal_only?(closing_start + 1, arrow.start_byte)

      inputs.children.empty? ? inputs.span.start_byte == closing_start && inputs.span.end_byte == closing_start : true
    end

    private def validate_wildcard!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless clean_metadata?(node) && children.empty? && node.span.end_byte == node.span.start_byte + 1 &&
             @revision.byte_at(node.span.start_byte) == '_'.ord.to_u8 && exact_underscore_token?(node.span)
        raise ArgumentError.new("WildcardType requires one exact underscore token and no metadata")
      end
    end

    private def exact_underscore_token?(span : SourceSpan) : Bool
      return false if span.start_byte < 0 || span.end_byte > @revision.byte_size
      return false if span.start_byte > 0 && identifier_part_before?(span.start_byte)
      return false if identifier_part_or_suffix_after?(span.end_byte)

      true
    end

    private def identifier_part_before?(offset : Int64) : Bool
      return false if offset <= 0

      codepoint_before(offset).try { |codepoint| identifier_part_codepoint?(codepoint) } || false
    end

    private def identifier_part_or_suffix_after?(offset : Int64) : Bool
      return false if offset >= @revision.byte_size

      byte = @revision.byte_at(offset)
      return true if byte == '?'.ord.to_u8
      return true if byte == '!'.ord.to_u8 && !(offset + 1 < @revision.byte_size && @revision.byte_at(offset + 1) == '='.ord.to_u8)

      codepoint_at(offset).try { |codepoint| identifier_part_codepoint?(codepoint) } || false
    end

    private def identifier_part_codepoint?(codepoint : Int32) : Bool
      codepoint == '_'.ord ||
        (codepoint >= 'a'.ord && codepoint <= 'z'.ord) ||
        (codepoint >= 'A'.ord && codepoint <= 'Z'.ord) ||
        (codepoint >= '0'.ord && codepoint <= '9'.ord) ||
        codepoint > 0x9f
    end

    private def codepoint_before(offset : Int64) : Int32?
      return nil if offset <= 0 || offset > @revision.byte_size

      start = offset - 1
      while start > 0 && (@revision.byte_at(start) & 0xc0_u8) == 0x80_u8
        start -= 1
      end
      codepoint_at(start)
    end

    private def codepoint_at(offset : Int64) : Int32?
      return nil if offset < 0 || offset >= @revision.byte_size

      first = @revision.byte_at(offset).to_i32
      return first if first < 0x80
      if first < 0xe0
        return nil if offset + 1 >= @revision.byte_size
        second = @revision.byte_at(offset + 1).to_i32
        return ((first & 0x1f) << 6) | (second & 0x3f)
      end
      if first < 0xf0
        return nil if offset + 2 >= @revision.byte_size
        second = @revision.byte_at(offset + 1).to_i32
        third = @revision.byte_at(offset + 2).to_i32
        return ((first & 0x0f) << 12) | ((second & 0x3f) << 6) | (third & 0x3f)
      end
      return nil if offset + 3 >= @revision.byte_size
      second = @revision.byte_at(offset + 1).to_i32
      third = @revision.byte_at(offset + 2).to_i32
      fourth = @revision.byte_at(offset + 3).to_i32
      ((first & 0x07) << 18) | ((second & 0x3f) << 12) | ((third & 0x3f) << 6) | (fourth & 0x3f)
    end

    private def validate_inputs!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless clean_metadata?(node) && children.all? { |child| child.kind.common_type_root? || ffi_type_ref?(child) } &&
             (children.empty? ? node.span.start_byte == node.span.end_byte : node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte && valid_input_commas?(children))
        raise ArgumentError.new("ProcTypeInputs requires ordered common-type children")
      end
    end

    private def ffi_type_ref?(node : SyntaxNode) : Bool
      @authorized_ffi_type_refs.includes?(node.ref)
    end

    private def valid_input_commas?(children : Array(SyntaxNode)) : Bool
      index = 1
      while index < children.size
        previous = children[index - 1]
        current = children[index]
        comma = skip_horizontal(previous.span.end_byte, current.span.start_byte)
        return false unless comma && comma < current.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8 &&
                            horizontal_only?(comma + 1, current.span.start_byte)
        index += 1
      end
      true
    end

    private def valid_colon_gap?(start_byte : Int64, end_byte : Int64, require_gap : Bool = false) : Bool
      colon = skip_horizontal(start_byte, end_byte)
      return false unless colon
      return false if require_gap && colon == start_byte
      colon < end_byte && @revision.byte_at(colon) == ':'.ord.to_u8 && horizontal_only?(colon + 1, end_byte)
    end

    private def skip_horizontal(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    private def horizontal_only?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def clean_metadata?(node : SyntaxNode, keep_name : Bool = false, keep_name_span : Bool = false, keep_header : Bool = false) : Bool
      (keep_name || node.name.nil?) && (keep_name_span || node.name_span.nil?) && (keep_header || node.header_span.nil?) &&
        node.value.nil? && node.call_form.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty?
    end
  end

  # Local formal shape alone cannot grant a binding: receiver-free methods use
  # their existing owner route, while typed receiver formals require a
  # source-authenticated direct-self nominal method owner.
  private class MethodBlockParameterOwnershipValidator
    def initialize(
      @nodes : Array(SyntaxNode),
      @layout : SyntaxSourceLayout,
      @authorized_ffi_type_refs : Set(NodeRef) = Set(NodeRef).new,
      @authorized_lib_aggregate_type_refs : Set(NodeRef) = Set(NodeRef).new,
    )
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      owner = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        parent_index_for_node = parent_index[index]?
        case node.kind
        when .method_block_parameter?
          unless parent_index_for_node && parent_index_for_node >= 0 &&
                 @nodes[parent_index_for_node].kind.method_signature? &&
                 @nodes[parent_index_for_node].children.includes?(node.ref)
            raise ArgumentError.new("MethodBlockParameter must be a direct MethodSignature child")
          end
          method_index = parent_index[parent_index_for_node]?
          unless method_index && method_index >= 0 &&
                 (owner.valid?(method_index, parent_index, allow_visibility_wrapper: true) ||
                 valid_typed_receiver_method_owner?(node, parent_index_for_node, method_index, parent_index))
            raise ArgumentError.new("MethodBlockParameter requires an authenticated nominal MethodDef owner")
          end
        when .proc_type?
          if parenthesized_proc_type_inputs?(node)
            unless authorized_ffi_type_ref?(node) ||
                   (parent_index_for_node && parent_index_for_node >= 0 &&
                   (valid_type_alias_proc_type_parent?(node, parent_index_for_node) ||
                   valid_lib_type_def_proc_type_parent?(node, parent_index_for_node, parent_index) ||
                   valid_lib_aggregate_proc_type_parent?(node, index.to_i32, parent_index)))
              raise ArgumentError.new("Parenthesized ProcType inputs require a direct TypeAlias/LibTypeDef RHS, authenticated LibAggregateField RHS, or authenticated FFI parameter/result slot")
            end
            next
          end
          next if @authorized_ffi_type_refs.includes?(node.ref)
          unless parent_index_for_node && parent_index_for_node >= 0 &&
                 (valid_method_block_proc_type_parent?(node, parent_index_for_node) ||
                 valid_type_alias_proc_type_parent?(node, parent_index_for_node) ||
                 valid_lib_type_def_proc_type_parent?(node, parent_index_for_node, parent_index))
            raise ArgumentError.new("ProcType must be owned by MethodBlockParameter or a validated alias/type-definition value slot")
          end
        when .proc_type_inputs?
          next if @authorized_ffi_type_refs.includes?(node.ref)
          unless parent_index_for_node && parent_index_for_node >= 0 && @nodes[parent_index_for_node].kind.proc_type? &&
                 @nodes[parent_index_for_node].children.first? == node.ref
            raise ArgumentError.new("ProcTypeInputs must be the first child of ProcType")
          end
        when .wildcard_type?
          next if @authorized_ffi_type_refs.includes?(node.ref)
          unless parent_index_for_node && parent_index_for_node >= 0
            raise ArgumentError.new("WildcardType must be the output child of a ProcType")
          end
          proc_type = @nodes[parent_index_for_node]
          inputs_ref = proc_type.children.first?
          inputs_node = inputs_ref.try { |ref| @nodes[ref.index.to_i32]? }
          unless proc_type.kind.proc_type? && proc_type.children.size == 2 && proc_type.children.last == node.ref &&
                 inputs_node && inputs_node.kind.proc_type_inputs?
            raise ArgumentError.new("WildcardType must be the output child of a ProcType")
          end
          formal_index = parent_index[parent_index_for_node]?
          unless formal_index && formal_index >= 0
            raise ArgumentError.new("WildcardType ProcType must belong to a MethodBlockParameter")
          end
          formal = @nodes[formal_index]
          unless formal.kind.method_block_parameter? && formal.children.first? == proc_type.ref
            raise ArgumentError.new("WildcardType ProcType must belong to a MethodBlockParameter")
          end
        end
      end
    end

    private def parenthesized_proc_type_inputs?(node : SyntaxNode) : Bool
      inputs = node.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
      inputs ? node.span.start_byte < inputs.span.start_byte : false
    end

    # SyntaxTreeValidator combines the authenticated FFI and Lib aggregate
    # type-role sets for shared type validation. Keep their owner policies
    # distinct here: only a LibSource-owned FFI slot admits this Proc layout.
    private def authorized_ffi_type_ref?(node : SyntaxNode) : Bool
      @authorized_ffi_type_refs.includes?(node.ref) && !@authorized_lib_aggregate_type_refs.includes?(node.ref)
    end

    private def valid_method_block_proc_type_parent?(node : SyntaxNode, parent_index : Int32) : Bool
      parent = @nodes[parent_index]?
      parent ? parent.kind.method_block_parameter? && parent.children.first? == node.ref : false
    end

    # TypeAliasOwnershipValidator runs earlier in SyntaxTreeValidator and
    # authenticates the alias owner/source slot before this shared ProcType
    # route can admit its direct value child.
    private def valid_type_alias_proc_type_parent?(node : SyntaxNode, parent_index : Int32) : Bool
      parent = @nodes[parent_index]?
      parent ? parent.kind.type_alias? && parent.children.size == 2 && parent.children[1]? == node.ref : false
    end

    # LibSourceOwnershipValidator has already authenticated the declaration's
    # exact `type` source shape and its direct slot in the final LibBody.
    private def valid_lib_type_def_proc_type_parent?(
      node : SyntaxNode,
      parent_index_for_proc : Int32,
      parent_index : Array(Int32),
    ) : Bool
      declaration = @nodes[parent_index_for_proc]?
      return false unless declaration && declaration.kind.lib_type_def? &&
                          declaration.children.size == 2 && declaration.children[1]? == node.ref
      body_index = parent_index[parent_index_for_proc]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.lib_body? && body.children.includes?(declaration.ref)
      lib_index = parent_index[body_index]?
      return false unless lib_index && lib_index >= 0
      lib_owner = @nodes[lib_index]?
      lib_owner ? lib_owner.kind.lib_def? && lib_owner.children.size == 2 && lib_owner.children[1]? == body.ref : false
    end

    # LibAggregateOwnershipValidator authenticates every ref in this set as
    # part of a recursive field type or Include target. Parenthesized ProcType
    # inputs are allowed only when the ancestor chain reaches that type's final
    # child slot in a source-owned LibAggregateField.
    private def valid_lib_aggregate_proc_type_parent?(
      node : SyntaxNode,
      node_index : Int32,
      parent_index : Array(Int32),
    ) : Bool
      return false unless @authorized_lib_aggregate_type_refs.includes?(node.ref)

      child_ref = node.ref
      cursor = node_index
      loop do
        owner_index = parent_index[cursor]?
        return false unless owner_index && owner_index >= 0
        owner = @nodes[owner_index]?
        return false unless owner && owner.children.includes?(child_ref)
        if owner.kind.lib_aggregate_field?
          return owner.children.last? == child_ref
        end
        child_ref = owner.ref
        cursor = owner_index
      end
    end

    private def valid_typed_receiver_method_owner?(
      formal : SyntaxNode,
      signature_index : Int32,
      method_index : Int32,
      parent_index : Array(Int32),
    ) : Bool
      return false unless formal.children.size == 1
      restriction = node_for(formal.children.first)
      return false unless restriction && (restriction.kind.proc_type? || restriction.kind.common_type_root?)

      method = @nodes[method_index]?
      signature = @nodes[signature_index]?
      return false unless method && signature && method.kind.method_def? && method.children.size == 3 &&
                          method.children[1]? == signature.ref && method.children[2]? &&
                          signature.kind.method_signature? && parent_index[signature_index]? == method_index

      formal_slot = signature.children.index(formal.ref)
      return false unless formal_slot
      return false if signature.children[(formal_slot + 1)..].any? do |ref|
                        child = node_for(ref)
                        child && child.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::MethodSplatParameter, SyntaxNodeKind::InstanceVariableParameter,
                          SyntaxNodeKind::MethodKeywordSeparator, SyntaxNodeKind::MethodBlockParameter)
                      end

      receiver = method.children.first?.try { |ref| node_for(ref) }
      return false unless receiver && receiver.kind.method_self_receiver?

      member_index = parent_index[method_index]?
      return false unless member_index && member_index >= 0
      member = @nodes[member_index]?
      return false unless member

      if member.kind.nominal_body?
        !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parent_index).nil?
      elsif member.kind.visibility_modifier?
        ownership = VisibilityReceiverMethodOwnershipValidator.new(@nodes, @layout)
        ownership.validate!(method_index, member_index, parent_index)
        true
      else
        false
      end
    rescue ArgumentError
      false
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      index = ref.index.to_i32
      return nil if index < 0 || index >= @nodes.size
      node = @nodes[index]?
      node if node && node.ref == ref
    end
  end
end
