require "set"

module AdamasV2
  # Authenticates the parser-owned, bodyless `lib` declaration corridor. It
  # also returns the exact type-role subtree whose ProcType nodes may be used
  # by the shared FFI type grammar; shape alone never grants that authority.
  private class LibSourceOwnershipValidator
    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @layout : SyntaxSourceLayout,
    )
    end

    def validate_ownership!(parent_index : Array(Int32)) : Set(NodeRef)
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("lib ownership parent index must cover the complete syntax arena")
      end

      authorized_type_refs = Set(NodeRef).new
      @nodes.each_with_index do |node, index|
        case node.kind
        when .lib_def?
          validate_lib_definition!(node, index, parent_index)
        when .lib_body?
          validate_lib_body_owner!(node, index, parent_index)
        when .lib_function_decl?
          validate_function_declaration_owner!(node, index, parent_index)
        when .lib_function_parameters?
          validate_parameters_owner!(node, index, parent_index)
        when .lib_function_parameter?
          validate_parameter_owner!(node, index, parent_index, authorized_type_refs)
        when .lib_function_varargs?
          validate_varargs_owner!(node, index, parent_index)
        when .lib_function_result?
          validate_result_owner!(node, index, parent_index, authorized_type_refs)
        when .lib_external_name?
          validate_external_name_owner!(node, index, parent_index)
        end
      end
      # Run after LibDef and LibBody so a direct type declaration can rely on
      # their complete source authentication before it admits a ProcType RHS.
      @nodes.each_with_index do |node, index|
        validate_type_definition_owner!(node, index, parent_index) if node.kind.lib_type_def?
      end
      authorized_type_refs
    end

    private def validate_lib_definition!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      children = resolve_children(node)
      path = children[0]?
      body = children[1]?
      ending = node.end_span
      parent = parent_node(index, parent_index)
      valid_parent = valid_lib_direct_parent?(node, parent) && valid_lib_ancestry?(index, parent_index)
      unless clean_metadata?(node, keep_end: true) && valid_parent && children.size == 2 &&
             path && path.kind.path? && body && body.kind.lib_body? && ending &&
             node.span.start_byte < node.span.end_byte &&
             @layout.keyword_matches_at?(node.span.start_byte, "lib") &&
             @layout.keyword_span_matches?(ending, "end") && ending.start_byte >= body.span.end_byte &&
             node.span.end_byte == ending.end_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 3, path.span.start_byte) == path.span.start_byte &&
             @layout.valid_constant_path_layout?(path, resolve_children(path)) &&
             valid_lib_body_layout?(path, body, ending)
        raise ArgumentError.new("LibDef requires one source-owned Path, ordered LibBody, and exact final end")
      end
    end

    private def validate_lib_body_owner!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      parent = parent_node(index, parent_index)
      children = resolve_children(node)
      unless clean_metadata?(node) && parent && parent.kind.lib_def? && parent.children[1]? == node.ref &&
             children.all? { |child| valid_lib_body_member?(child) } &&
             valid_body_members_span?(node, children)
        raise ArgumentError.new("LibBody must be the ordered direct member list of one LibDef")
      end
    end

    private def validate_type_definition_owner!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      parent = parent_node(index, parent_index)
      owner_index = parent ? parent_index[parent.ref.index.to_i32]? : nil
      owner = owner_index && owner_index >= 0 ? @nodes[owner_index]? : nil
      children = resolve_children(node)
      name = children[0]?
      value = children[1]?
      name_segments = name ? resolve_children(name) : [] of SyntaxNode
      unless clean_metadata?(node) && children.size == 2 && name && value &&
             name.kind.path? && !name.path_is_absolute && name.children.size == 1 &&
             name_segments.size == 1 && @layout.valid_constant_path_layout?(name, name_segments) &&
             (value.kind.common_type_root? || value.kind.proc_type?) &&
             @layout.valid_lib_type_def_layout?(node, children, name_segments) &&
             parent && parent.kind.lib_body? && parent.children.includes?(node.ref) &&
             owner && owner.kind.lib_def? && owner.children.size == 2 && owner.children[1]? == parent.ref
        raise ArgumentError.new("LibTypeDef must be a direct member of the source-authenticated final LibBody")
      end
    end

    private def validate_function_declaration_owner!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      parent = parent_node(index, parent_index)
      children = resolve_children(node)
      name = node.name
      name_span = node.name_span
      unless clean_metadata?(node, keep_name: true, keep_name_span: true) && parent && parent.kind.lib_body? &&
             parent.children.includes?(node.ref) && name && name_span &&
             @layout.identifier_token_at?(name_span.start_byte, name_span.end_byte, name) &&
             valid_lib_identifier_spelling?(name) &&
             node.span.start_byte < name_span.start_byte && @layout.keyword_matches_at?(node.span.start_byte, "fun") &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 3, name_span.start_byte) == name_span.start_byte &&
             valid_function_header_children?(node, name_span, children)
        raise ArgumentError.new("LibFunctionDecl must be a source-ordered bodyless fun header in one LibBody")
      end
    end

    private def validate_parameters_owner!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      parent = parent_node(index, parent_index)
      children = resolve_children(node)
      unless clean_metadata?(node) && parent && parent.kind.lib_function_decl? &&
             parent.children.includes?(node.ref) && valid_parameter_list_layout?(node, children)
        raise ArgumentError.new("LibFunctionParameters must own one exact ordered parenthesized FFI argument list")
      end
    end

    private def validate_parameter_owner!(
      node : SyntaxNode,
      index : Int32,
      parent_index : Array(Int32),
      authorized_type_refs : Set(NodeRef),
    ) : Nil
      parent = parent_node(index, parent_index)
      children = resolve_children(node)
      type = children.first?
      name = node.name
      name_span = node.name_span
      unless clean_metadata?(node, keep_name: true, keep_name_span: true) && parent && parent.kind.lib_function_parameters? &&
             parent.children.includes?(node.ref) && children.size == 1 && type &&
             (type.kind.common_type_root? || type.kind.proc_type?) &&
             valid_parameter_layout?(node, name, name_span, type)
        raise ArgumentError.new("LibFunctionParameter must own one exact optional-name and type source slot")
      end

      proc_type_found = collect_type_role_refs!(type, authorized_type_refs)
      if proc_type_found && name.nil? && type.kind.proc_type? &&
         !source_owned_parenthesized_proc_inputs?(type)
        raise ArgumentError.new("anonymous FFI ProcType parameters require explicit grouping")
      end
    end

    # Anonymous FFI callbacks remain closed for the bare `A, B -> C` shape.
    # Admit the direct parenthesized-input form only when its delimiters and
    # arrow are present in the source; ProcType metadata alone grants nothing.
    private def source_owned_parenthesized_proc_inputs?(node : SyntaxNode) : Bool
      children = resolve_children(node)
      inputs = children.first?
      arrow = node.header_span
      return false unless children.size.in?(1, 2) && inputs && inputs.kind.proc_type_inputs? && arrow
      return false unless node.span.start_byte >= 0 && node.span.start_byte < @revision.byte_size &&
                          node.span.start_byte < inputs.span.start_byte &&
                          @revision.byte_at(node.span.start_byte) == '('.ord.to_u8 &&
                          @layout.skip_complete_syntax_trivia(node.span.start_byte + 1, inputs.span.start_byte) == inputs.span.start_byte &&
                          @layout.span_matches?(arrow, "->") && arrow.end_byte == arrow.start_byte + 2

      closing_start = @layout.skip_complete_syntax_trivia(inputs.span.end_byte, arrow.start_byte)
      return false unless closing_start && closing_start < arrow.start_byte &&
                          @revision.byte_at(closing_start) == ')'.ord.to_u8 &&
                          horizontal_only?(closing_start + 1, arrow.start_byte)

      inputs.children.empty? ? inputs.span.start_byte == closing_start && inputs.span.end_byte == closing_start : true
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

    private def validate_varargs_owner!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      parent = parent_node(index, parent_index)
      unless clean_metadata?(node) && node.children.empty? && parent && parent.kind.lib_function_parameters? &&
             parent.children.last? == node.ref && @layout.span_matches?(node.span, "...")
        raise ArgumentError.new("LibFunctionVarargs must be the exact final ellipsis in FFI parameters")
      end
    end

    private def validate_result_owner!(
      node : SyntaxNode,
      index : Int32,
      parent_index : Array(Int32),
      authorized_type_refs : Set(NodeRef),
    ) : Nil
      parent = parent_node(index, parent_index)
      children = resolve_children(node)
      type = children.first?
      unless clean_metadata?(node) && parent && parent.kind.lib_function_decl? && parent.children.includes?(node.ref) &&
             children.size == 1 && type && (type.kind.common_type_root? || type.kind.proc_type?) &&
             node.span.start_byte < type.span.start_byte && @revision.byte_at(node.span.start_byte) == ':'.ord.to_u8 &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 1, type.span.start_byte) == type.span.start_byte &&
             node.span.end_byte == type.span.end_byte
        raise ArgumentError.new("LibFunctionResult must own one exact colon and FFI result type")
      end
      collect_type_role_refs!(type, authorized_type_refs)
    end

    private def validate_external_name_owner!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      parent = parent_node(index, parent_index)
      value = node.value
      valid_token = if value
                      valid_lib_identifier_spelling?(value) &&
                        @layout.identifier_token_at?(node.span.start_byte, node.span.end_byte, value)
                    else
                      false
                    end
      valid_string = value ? @layout.valid_expression_string_span?(node.span, value) : false
      unless clean_metadata?(node, keep_value: true) && node.children.empty? && parent && parent.kind.lib_function_decl? &&
             parent.children.first? == node.ref && (valid_token || valid_string)
        raise ArgumentError.new("LibExternalName must be one exact mapped identifier or plain string token")
      end
    end

    private def valid_lib_body_layout?(path : SyntaxNode, body : SyntaxNode, ending : SourceSpan) : Bool
      members = resolve_children(body)
      return false unless members.all? { |member| valid_lib_body_member?(member) }
      member_start = members.first?.try(&.span.start_byte) || body.span.start_byte
      return false unless valid_lib_header_separator_gap?(path.span.end_byte, member_start)
      return false unless body.span.start_byte <= body.span.end_byte && body.span.end_byte <= ending.start_byte

      if members.empty?
        return false unless body.span.start_byte == body.span.end_byte
        return @layout.skip_complete_control_separators(body.span.end_byte, ending.start_byte) == ending.start_byte
      end

      return false unless body.span.start_byte == members.first.span.start_byte && body.span.end_byte == members.last.span.end_byte
      members.each_cons_pair do |previous, current|
        return false unless @layout.skip_complete_control_separators(previous.span.end_byte, current.span.start_byte) == current.span.start_byte
      end
      @layout.skip_complete_control_separators(members.last.span.end_byte, ending.start_byte) == ending.start_byte
    end

    private def valid_lib_body_member?(member : SyntaxNode) : Bool
      return true if member.kind.annotation? || member.kind.lib_function_decl? || member.kind.type_alias? || member.kind.lib_type_def? ||
                     member.kind.enum_def? || member.kind.lib_aggregate_def? ||
                     member.kind.in?(SyntaxNodeKind::MacroExpression, SyntaxNodeKind::MacroOutputExpression,
                       SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless,
                       SyntaxNodeKind::MacroTemplateFor, SyntaxNodeKind::MacroTemplateBegin)
      return false unless member.kind.assign? && clean_metadata?(member)

      children = resolve_children(member)
      return false unless children.size == 2 && children[0].kind.path?

      target = children[0]
      @layout.valid_constant_path_layout?(target, resolve_children(target))
    end

    private def valid_lib_header_separator_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      start_byte < finish_byte &&
        @layout.skip_complete_control_separators(start_byte, finish_byte) == finish_byte
    end

    private def valid_body_members_span?(body : SyntaxNode, members : Array(SyntaxNode)) : Bool
      return body.span.start_byte == body.span.end_byte if members.empty?
      body.span.start_byte == members.first.span.start_byte && body.span.end_byte == members.last.span.end_byte &&
        members.each_cons_pair.all? do |previous, current|
          @layout.skip_complete_control_separators(previous.span.end_byte, current.span.start_byte) == current.span.start_byte
        end
    end

    private def valid_function_header_children?(node : SyntaxNode, name_span : SourceSpan, children : Array(SyntaxNode)) : Bool
      return false if children.size > 3
      return false unless children.all? { |child| child.kind.in?(SyntaxNodeKind::LibExternalName, SyntaxNodeKind::LibFunctionParameters, SyntaxNodeKind::LibFunctionResult) }
      return false unless children.map(&.kind).uniq.size == children.size
      return false unless children == children.sort_by(&.span.start_byte)
      ranks = children.map do |child|
        case child.kind
        when .lib_external_name?       then 0
        when .lib_function_parameters? then 1
        else                                2
        end
      end
      return false unless ranks == ranks.sort

      cursor = name_span.end_byte
      children.each do |child|
        case child.kind
        when .lib_external_name?
          operator = @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte)
          return false unless operator && operator < child.span.start_byte && @revision.byte_at(operator) == '='.ord.to_u8 &&
                              @layout.skip_complete_syntax_trivia(operator + 1, child.span.start_byte) == child.span.start_byte
        when .lib_function_parameters?
          return false unless @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte) == child.span.start_byte
        when .lib_function_result?
          colon = @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte)
          return false unless colon && colon == child.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
        end
        cursor = child.span.end_byte
      end
      node.span.start_byte < name_span.start_byte && node.span.end_byte == cursor
    end

    private def valid_parameter_list_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      span = node.span
      return false if span.end_byte - span.start_byte < 2 || @revision.byte_at(span.start_byte) != '('.ord.to_u8 ||
                      @revision.byte_at(span.end_byte - 1) != ')'.ord.to_u8
      return @layout.skip_complete_syntax_trivia(span.start_byte + 1, span.end_byte - 1) == span.end_byte - 1 if children.empty?
      return false unless children.all? { |child| child.kind.in?(SyntaxNodeKind::LibFunctionParameter, SyntaxNodeKind::LibFunctionVarargs) }
      return false unless children.count(&.kind.lib_function_varargs?) <= 1
      return false if children.any?(&.kind.lib_function_varargs?) && !children.last.kind.lib_function_varargs?

      names = Set(String).new
      children.each do |child|
        next unless child.kind.lib_function_parameter?
        name = child.name || next
        return false if names.includes?(name)
        names << name
      end

      cursor = span.start_byte + 1
      children.each_with_index do |child, index|
        return false unless @layout.skip_complete_syntax_trivia(cursor, child.span.start_byte) == child.span.start_byte
        cursor = child.span.end_byte
        next if index == children.size - 1

        comma = @layout.skip_complete_syntax_trivia(cursor, span.end_byte - 1)
        return false unless comma && comma < span.end_byte - 1 && @revision.byte_at(comma) == ','.ord.to_u8
        cursor = comma + 1
      end
      close = @layout.skip_complete_syntax_trivia(cursor, span.end_byte - 1)
      return true if close == span.end_byte - 1
      return false unless close && close < span.end_byte - 1 && @revision.byte_at(close) == ','.ord.to_u8
      return false if children.last.kind.lib_function_varargs?

      trailing_gap = @layout.skip_complete_syntax_trivia(close + 1, span.end_byte - 1)
      trailing_gap == span.end_byte - 1
    end

    private def valid_parameter_layout?(node : SyntaxNode, name : String?, name_span : SourceSpan?, type : SyntaxNode) : Bool
      if name.nil?
        return false unless name_span.nil?
        return node.span.start_byte == type.span.start_byte && node.span.end_byte == type.span.end_byte
      end
      parameter_name = name
      parameter_name_span = name_span || return false
      return false unless @layout.valid_identifier_spelling?(parameter_name, allow_suffix: false) &&
                          @layout.span_matches?(parameter_name_span, parameter_name) && node.span.start_byte == parameter_name_span.start_byte
      colon = @layout.skip_complete_syntax_trivia(parameter_name_span.end_byte, type.span.start_byte)
      return false unless colon && colon < type.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
      type_start = @layout.skip_complete_syntax_trivia(colon + 1, type.span.start_byte)
      return false unless type_start == type.span.start_byte
      node.span.end_byte == type.span.end_byte
    end

    # Follows only type-producing child roles. Numeric literals are accepted
    # only as positional generic arguments and never enter the authorized type
    # set. TypeOf's expression child is source-validated separately and is not
    # part of the signature type authority returned by this pass.
    private def collect_type_role_refs!(node : SyntaxNode, refs : Set(NodeRef)) : Bool
      refs.add(node.ref)
      children = resolve_children(node)
      case node.kind
      when .path?, .self_type?
        # Path owns PathSegment nodes, which are authenticated by the shared
        # path validators. They are not type-role children. SelfType is a leaf.
        raise ArgumentError.new("FFI SelfType cannot carry children") if node.kind.self_type? && !children.empty?
        false
      when .type_of?
        false
      when .proc_type?
        inputs = children.first?
        unless children.size.in?(1, 2) && inputs && inputs.kind.proc_type_inputs?
          raise ArgumentError.new("FFI ProcType requires one input list and an optional result type")
        end
        collect_type_role_refs!(inputs, refs)
        if result = children[1]?
          unless result.kind.common_type_root? || result.kind.proc_type?
            raise ArgumentError.new("FFI ProcType result must occupy a type role")
          end
          collect_type_role_refs!(result, refs)
        end
        true
      when .proc_type_inputs?
        children.each do |child|
          unless child.kind.common_type_root? || child.kind.proc_type?
            raise ArgumentError.new("FFI ProcType inputs must occupy type roles")
          end
          collect_type_role_refs!(child, refs)
        end
        false
      when .grouped_type?, .nilable_type?, .pointer_type?
        child = children.first?
        unless children.size == 1 && child && (child.kind.common_type_root? || child.kind.proc_type?)
          raise ArgumentError.new("FFI type wrapper requires one type child")
        end
        collect_type_role_refs!(child, refs)
      when .static_array_type?
        element = children[0]?
        size = children[1]?
        unless children.size == 2 && element && element.kind.common_type_root? &&
               !proc_type_in_type_subtree?(element) && size
          raise ArgumentError.new("FFI StaticArrayType requires one common element and one size argument without ProcType authority")
        end
        collect_type_role_refs!(element, refs)
        if size.kind.number_literal?
          raise ArgumentError.new("FFI StaticArrayType numeric size must be a leaf") unless resolve_children(size).empty?
        elsif size.kind.common_type_root? && !proc_type_in_type_subtree?(size)
          collect_type_role_refs!(size, refs)
        else
          raise ArgumentError.new("FFI StaticArrayType size must be a numeric leaf or recursive common type")
        end
        false
      when .union_type?, .tuple_type?
        raise ArgumentError.new("FFI composite type requires ordered nonempty type children") if children.empty?
        children.each do |child|
          unless child.kind.common_type_root? || child.kind.proc_type?
            raise ArgumentError.new("FFI composite children must occupy type roles")
          end
          collect_type_role_refs!(child, refs)
        end
        false
      when .generic_type?
        base = children.first?
        raise ArgumentError.new("FFI generic type requires a Path base") unless base && base.kind.path?
        collect_type_role_refs!(base, refs)
        children.skip(1).each do |argument|
          if argument.kind.named_type_argument?
            collect_type_role_refs!(argument, refs)
          elsif argument.kind.common_type_root? || argument.kind.proc_type?
            collect_type_role_refs!(argument, refs)
          elsif argument.kind.number_literal?
            raise ArgumentError.new("FFI numeric generic arguments must be leaves") unless resolve_children(argument).empty?
          else
            raise ArgumentError.new("FFI generic arguments must remain in the shared type grammar")
          end
        end
        false
      when .named_type_argument?
        value = children.first?
        unless children.size == 1 && value && (value.kind.common_type_root? || value.kind.proc_type?)
          raise ArgumentError.new("FFI named type argument requires one type value child")
        end
        collect_type_role_refs!(value, refs)
      else
        if node.kind.common_type_root? && children.empty?
          false
        else
          raise ArgumentError.new("FFI type child is outside an authenticated type-role edge")
        end
      end
    end

    private def proc_type_in_type_subtree?(root : SyntaxNode) : Bool
      pending = [root.ref]
      visited = [] of Int32
      until pending.empty?
        ref = pending.pop
        next if visited.includes?(ref.index.to_i32)
        visited << ref.index.to_i32
        node = @nodes[ref.index.to_i32]?
        return true unless node && node.ref == ref
        return true if node.kind.proc_type?
        next if node.kind.type_of?
        node.children.each { |child| pending << child }
      end
      false
    end

    private def valid_lib_direct_parent?(node : SyntaxNode, parent : SyntaxNode?) : Bool
      return true unless parent

      case parent.kind
      when .expressions?, .nominal_body?, .when_body?, .else_arm?, .block?, .proc_literal_body?
        parent.children.includes?(node.ref)
      when .if?, .unless?
        parent.children[1]? == node.ref || parent.children[2]? == node.ref
      when .while?, .until?
        parent.children[1]? == node.ref
      when .begin_expression?, .exception_handler?
        parent.children.first? == node.ref
      when .rescue_arm?, .exception_else_arm?, .exception_ensure_arm?
        parent.children.last? == node.ref
      else
        false
      end
    end

    private def valid_lib_ancestry?(index : Int32, parent_index : Array(Int32)) : Bool
      cursor = parent_index[index]?
      while cursor && cursor >= 0
        ancestor = @nodes[cursor]?
        return false unless ancestor
        return false if ancestor.kind.in?(
                          SyntaxNodeKind::LibDef,
                          SyntaxNodeKind::LibBody,
                          SyntaxNodeKind::FunctionDef,
                          SyntaxNodeKind::FunctionBody,
                          SyntaxNodeKind::MethodDef,
                          SyntaxNodeKind::MethodBody,
                          SyntaxNodeKind::AbstractMethodDef,
                        )
        cursor = parent_index[cursor]?
      end
      true
    end

    private def valid_lib_identifier_spelling?(name : String) : Bool
      return true if @layout.valid_identifier_spelling?(name, allow_suffix: false)
      chars = name.chars
      return false if chars.empty? || !(chars.first.uppercase? || chars.first.titlecase?)
      chars[1..].all? { |character| @layout.valid_identifier_part?(character.ord) }
    end

    private def parent_node(index : Int32, parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]?
      return nil unless parent && parent >= 0
      @nodes[parent]?
    end

    private def resolve_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map do |ref|
        child = @nodes[ref.index.to_i32]?
        raise ArgumentError.new("lib source owner received an unresolved child") unless child && child.ref == ref
        child
      end
    end

    private def resolve(ref : NodeRef) : SyntaxNode
      node = @nodes[ref.index.to_i32]?
      raise ArgumentError.new("lib source owner received an unresolved type child") unless node && node.ref == ref
      node
    end

    private def clean_metadata?(
      node : SyntaxNode,
      keep_name : Bool = false,
      keep_name_span : Bool = false,
      keep_value : Bool = false,
      keep_end : Bool = false,
    ) : Bool
      (keep_name || node.name.nil?) && (keep_name_span || node.name_span.nil?) && (keep_value || node.value.nil?) &&
        node.call_form.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        (keep_end || node.end_span.nil?) && node.header_span.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
        node.block_parameters.empty? && node.multi_assignment_layout.nil? && node.external_parameter_name.nil? && node.regex_options.nil?
    end
  end
end
