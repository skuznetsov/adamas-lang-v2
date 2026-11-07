module AdamasV2
  # Proves that the new Property call form and its typed declarations retain
  # the exact nominal owner that local node-shape validation cannot establish.
  private class PropertyMemberOwnershipValidator
    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        if node.kind.call?
          if node.call_form.try(&.nominal_property?) == true
            validate_property_call_owner!(index, parent_index)
          else
            validate_visible_property_command_role!(index, parent_index)
          end
        elsif node.kind.type_declaration?
          validate_property_declaration_owner_if_required!(index, parent_index)
        end
      end
    end

    def validate_property_declaration_owner!(declaration_index : Int32, parent_index : Array(Int32)) : Nil
      declaration = @nodes[declaration_index]
      call_index = parent_index[declaration_index]
      unless call_index >= 0 && nominal_property_call?(@nodes[call_index])
        raise ArgumentError.new("Property TypeDeclaration must be a direct argument of a NominalProperty Call")
      end

      validate_property_declaration_shape!(declaration)
    end

    private def validate_property_declaration_owner_if_required!(declaration_index : Int32, parent_index : Array(Int32)) : Nil
      declaration = @nodes[declaration_index]
      call_index = parent_index[declaration_index]
      direct_property_argument = call_index >= 0 && nominal_property_call?(@nodes[call_index])

      if declaration.children.size == 3
        target_ref = declaration.children.first?
        target = target_ref ? @nodes[target_ref.index.to_i32] : nil
        if target && target.kind.var? && !direct_property_argument
          raise ArgumentError.new("three-child TypeDeclaration must be a direct NominalProperty argument")
        end
      end

      return unless direct_property_argument

      validate_property_declaration_owner!(declaration_index, parent_index)
    end

    private def validate_property_call_owner!(call_index : Int32, parent_index : Array(Int32)) : Nil
      call = @nodes[call_index]
      unless call.kind.call? && call.name == "property" && call.call_form.try(&.nominal_property?) == true
        raise ArgumentError.new("Property ownership requires the exact NominalProperty Call form")
      end

      call.children.each do |argument_ref|
        argument = @nodes[argument_ref.index.to_i32]
        case argument.kind
        when .var?
          validate_property_name_target!(argument.ref.index.to_i32)
        when .call?
          validate_property_name_call!(argument)
        when .assign?
          target = @nodes[argument.children.first.index.to_i32]
          unless target.kind.var?
            raise ArgumentError.new("untyped Property assignment target must be a Var")
          end
          validate_property_name_target!(target.ref.index.to_i32)
          validate_property_operator_gap!(target.span, @nodes[argument.children.last.index.to_i32].span, '='.ord.to_u8)
        when .type_declaration?
          # The tree pass validates each declaration once after confirming its
          # direct Property parent; do not rescan the call's argument list.
          nil
        else
          raise ArgumentError.new("NominalProperty arguments must be source-owned names or declarations")
        end
      end

      call_parent = parent_index[call_index]
      body_index = -1
      if call_parent >= 0 && @nodes[call_parent].kind.nominal_body?
        body_index = call_parent
      elsif call_parent >= 0 && @nodes[call_parent].kind.visibility_modifier?
        wrapper = @nodes[call_parent]
        unless wrapper.children.size == 1 && wrapper.children.first == call.ref &&
               wrapper.visibility && wrapper.span.end_byte == call.span.end_byte
          raise ArgumentError.new("visible NominalProperty requires one exact private/protected wrapper")
        end
        body_index = parent_index[call_parent]
        unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
          raise ArgumentError.new("visible NominalProperty wrapper must be a direct NominalBody member")
        end
      else
        raise ArgumentError.new("NominalProperty Call must be a direct nominal member or its exact visibility wrapper")
      end

      validate_final_nominal_body_owner!(body_index, parent_index)
    end

    private def validate_final_nominal_body_owner!(body_index : Int32, parent_index : Array(Int32)) : Nil
      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             @nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("NominalProperty requires the final NominalBody of a ClassDef or ModuleDef")
      end
    end

    private def validate_property_name_call!(call : SyntaxNode) : Nil
      name = call.name
      name_span = call.name_span
      unless call.call_form.try(&.implicit?) == true && call.children.empty? && name &&
             @layout.valid_identifier_spelling?(name, allow_suffix: false) && name_span &&
             @layout.span_matches?(name_span, name) &&
             call.span.start_byte == name_span.start_byte && call.span.end_byte == name_span.end_byte
        raise ArgumentError.new("bare Property Call argument must retain one exact identifier spelling and span")
      end
    end

    private def validate_property_declaration_shape!(declaration : SyntaxNode) : Nil
      children = declaration.children
      target_ref = children.first?
      type_ref = children[1]?
      unless children.size.in?(2, 3) && target_ref && type_ref &&
             @nodes[target_ref.index.to_i32].kind.var? &&
             @nodes[type_ref.index.to_i32].kind.common_type_root?
        raise ArgumentError.new("Property TypeDeclaration requires Var, type, and an optional initializer")
      end

      target = @nodes[target_ref.index.to_i32]
      type = @nodes[type_ref.index.to_i32]
      validate_property_name_target!(target_ref.index.to_i32)
      validate_property_operator_gap!(target.span, type.span, ':'.ord.to_u8)
      if initializer_ref = children[2]?
        initializer = @nodes[initializer_ref.index.to_i32]
        validate_property_operator_gap!(type.span, initializer.span, '='.ord.to_u8)
      end
    end

    private def validate_property_operator_gap!(left : SourceSpan, right : SourceSpan, operator : UInt8) : Nil
      operator_start = @layout.skip_horizontal_only(left.end_byte, right.start_byte)
      unless operator_start && operator_start < right.start_byte && @revision.byte_at(operator_start) == operator &&
             @layout.skip_horizontal_only(operator_start + 1, right.start_byte) == right.start_byte
        raise ArgumentError.new("Property source gaps must contain horizontal whitespace only")
      end
    end

    private def valid_property_operator_gap?(left : SourceSpan, right : SourceSpan, operator : UInt8) : Bool
      operator_start = @layout.skip_horizontal_only(left.end_byte, right.start_byte)
      return false unless operator_start && operator_start < right.start_byte

      @revision.byte_at(operator_start) == operator &&
        @layout.skip_horizontal_only(operator_start + 1, right.start_byte) == right.start_byte
    end

    private def validate_property_name_target!(target_index : Int32) : Nil
      target = @nodes[target_index]
      unless valid_property_name_target?(target)
        raise ArgumentError.new("Property Var target must match one exact source-owned identifier")
      end
    end

    private def valid_property_name_target?(target : SyntaxNode) : Bool
      return false unless target.kind.var? && target.children.empty?

      name = target.name
      return false unless name

      @layout.valid_identifier_spelling?(name, allow_suffix: false) && @layout.span_matches?(target.span, name)
    end

    private def nominal_property_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.name == "property" && node.call_form.try(&.nominal_property?) == true
    end

    private def validate_visible_property_command_role!(call_index : Int32, parent_index : Array(Int32)) : Nil
      call = @nodes[call_index]
      return unless call.name == "property" && call.call_form.try(&.in?(CallForm::Implicit, CallForm::ImplicitArguments)) == true
      return unless call.children.all? { |argument_ref| valid_visible_property_argument?(@nodes[argument_ref.index.to_i32]) }

      wrapper_index = parent_index[call_index]
      return unless wrapper_index >= 0 && @nodes[wrapper_index].kind.visibility_modifier?

      body_index = parent_index[wrapper_index]
      return unless body_index >= 0 && @nodes[body_index].kind.nominal_body?

      raise ArgumentError.new("visible nominal Property command must retain the NominalProperty Call form")
    end

    private def valid_visible_property_argument?(argument : SyntaxNode) : Bool
      case argument.kind
      when .var?
        valid_property_name_target?(argument)
      when .call?
        name = argument.name
        name_span = argument.name_span
        return false unless argument.call_form.try(&.implicit?) == true && argument.children.empty? && name && name_span

        @layout.valid_identifier_spelling?(name, allow_suffix: false) && @layout.span_matches?(name_span, name) &&
          argument.span.start_byte == name_span.start_byte && argument.span.end_byte == name_span.end_byte
      when .assign?
        target_ref = argument.children.first?
        value_ref = argument.children[1]?
        return false unless argument.children.size == 2 && target_ref && value_ref

        target = @nodes[target_ref.index.to_i32]
        value = @nodes[value_ref.index.to_i32]
        valid_property_name_target?(target) && argument.span.start_byte == target.span.start_byte &&
          argument.span.end_byte == value.span.end_byte &&
          valid_property_operator_gap?(target.span, value.span, '='.ord.to_u8)
      when .type_declaration?
        children = argument.children
        target_ref = children.first?
        type_ref = children[1]?
        return false unless children.size.in?(2, 3) && target_ref && type_ref

        @nodes[target_ref.index.to_i32].kind.var? &&
          @nodes[type_ref.index.to_i32].kind.common_type_root?
      else
        false
      end
    end
  end
end
